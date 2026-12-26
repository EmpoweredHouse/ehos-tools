defmodule Ehosctl.BackupPod do
  @moduledoc """
  The pod `ehosctl server backup` dumps EHOS's database in: a Job in `ehos-system`, with a network
  policy that lets it reach DNS and the database alone, both removed when the work ends.

  The container only waits. `pg_dump` runs through `kubectl exec` (`dump/1`), so the database's
  content goes to `ehosctl` and never to the pod's log. It runs the image of the database itself
  (`image/1`), whose `pg_dump` is never older than the server, and connects as the database's
  owner, as EHOS's migrations do.

  `ehosctl` gives the pod a sign of life every 30 seconds (`with_pod/3`). A pod without one for 2
  minutes ends, and with it a `pg_dump` that holds locks the next upgrade would wait for: that is
  what ends it when `ehosctl` was killed. What such a run left is removed before the next pod.

  Only the database that EHOS's chart makes is copied: `own_database/1` refuses another one. The
  caller holds the installation's Lease (`Ehosctl.InstallLease`), so there is one pod at a time.
  `platform` is `Ehosctl.Install.platform_options/2`'s.
  """

  alias Ehosctl.Failure
  alias Ehosctl.Output
  alias Ehosctl.PlatformReport
  alias Ehosctl.PlatformRunner
  alias EhosPlatform.Install
  alias EhosPlatform.TmpDir

  @namespace "ehos-system"
  @name "ehosctl-backup"
  @job "job/#{@name}"
  # The CloudNativePG Cluster of EHOS's chart, and the Secrets CloudNativePG makes for it.
  @cluster "ehos-governance-db"
  @url_secret %{"name" => "ehos-governance-db-app", "key" => "uri"}
  @ca_secret "ehos-governance-db-ca"
  @ca_dir "/etc/ehos/database-ca"

  # On the Job, its pod and the network policy: what the clean-up finds them by.
  @label "ehos.empowered.house/backup"

  @request_timeout "--request-timeout=10s"
  @sign_every 30_000
  @silence_seconds 120
  # One sign, over a connection that may be gone: it is given up before the next is due.
  @sign_timeout 20_000

  @sign "touch /tmp/alive"

  # The first process of the container ignores SIGTERM unless it traps it, and the others end with
  # it. It prints nothing.
  @wait """
  trap 'exit 0' TERM; #{@sign}
  while [ $(( $(date +%s) - $(stat -c %Y /tmp/alive) )) -lt #{@silence_seconds} ]; do sleep 1; done
  """

  # The dump on stdout and its SHA-256 on stderr, made here, before the bytes travel: `kubectl`
  # can end with 0 on a stream it cut.
  @dump """
  set -u; dir=$(mktemp -d) && mkfifo -m 600 "$dir/tap" || exit 1
  sha256sum <"$dir/tap" >"$dir/sum" & sum=$!
  pg_dump --format=custom "$DATABASE_URL" | tee "$dir/tap"
  codes=("${PIPESTATUS[@]}"); wait "$sum"; summed=$?
  echo "ehos-sha256 $(cut -d' ' -f1 "$dir/sum")" >&2; rm -rf "$dir"
  [ "${codes[0]}" = 0 ] && [ "${codes[1]}" = 0 ] && [ "$summed" = 0 ]
  """

  @migration ~s(psql --no-psqlrc --tuples-only --no-align "$DATABASE_URL" ) <>
               ~s(--command='SELECT max(version\) FROM schema_migrations')

  @doc """
  The image of EHOS that runs, when it uses the database its chart makes; refused when it uses
  another one, which `ehosctl` cannot copy, or when `ehosctl` cannot tell. It reads what runs, the Secret that the
  migrations of the Deployment `ehos-governance` take the database's address from, not the
  values of an install, which can differ from it.
  """
  @spec own_database(keyword()) ::
          {:ok, image :: String.t()} | {:error, Output.kind(), Failure.message()}
  def own_database(platform) do
    with {:ok, output} <-
           kubectl(platform, ~w(get deployment ehos-governance --ignore-not-found -o json)),
         do: output |> object() |> owned()
  end

  defp owned(nil),
    do:
      {:error, :refused,
       Failure.new("ehosctl made no backup.",
         reason:
           "The cluster has no Deployment ehos-governance, so ehosctl cannot tell which " <>
             "database EHOS uses.",
         advice: "If EHOS is not installed there, install it first with ehosctl install."
       )}

  defp owned(deployment) do
    migrate =
      deployment
      |> get_in(["spec", "template", "spec", "initContainers"])
      |> List.wrap()
      |> Enum.find(%{}, &(&1["name"] == "migrate"))

    url = migrate["env"] |> List.wrap() |> Enum.find(%{}, &(&1["name"] == "DATABASE_URL"))

    if url |> get_in(["valueFrom", "secretKeyRef"]) |> chart_made?(),
      do: {:ok, migrate["image"]},
      else:
        {:error, :refused,
         Failure.new("ehosctl made no backup.",
           reason:
             "This installation keeps EHOS's data in a database that EHOS's chart did not " <>
               "make, and ehosctl copies only the one that it makes.",
           advice: "Make the backup with the tools of the server that holds the database."
         )}
  end

  defp chart_made?(%{} = reference), do: Map.take(reference, ["name", "key"]) == @url_secret
  defp chart_made?(_none), do: false

  @doc """
  The image the database runs now: that of the container `postgres` of CloudNativePG's primary.
  """
  @spec image(keyword()) :: {:ok, String.t()} | {:error, Output.kind(), Failure.message()}
  def image(platform) do
    selector = "--selector=cnpg.io/cluster=#{@cluster},cnpg.io/instanceRole=primary"

    with {:ok, output} <- kubectl(platform, ["get", "pods", selector, "-o", "json"]),
         do: output |> object() |> primary_image()
  end

  # During a switch to another instance there can be no primary, or two.
  defp primary_image(%{"items" => [%{"spec" => %{"containers" => containers}}]}) do
    case Enum.find(containers, &(&1["name"] == "postgres")) do
      %{"image" => image} -> {:ok, image}
      _none -> no_primary()
    end
  end

  defp primary_image(_none_or_more), do: no_primary()

  defp no_primary,
    do:
      {:error, :failed,
       Failure.new("ehosctl made no backup.",
         reason: "EHOS's database has no single primary instance now.",
         advice: "Wait until the database is ready, then run the command again."
       )}

  @doc """
  Removes what an earlier backup left, makes the pod with `image`, waits until it runs, and
  returns what `fun` returns, while it gives the pod its sign of life. The pod and its network
  policy are removed after it, also when `fun` raises: when that fails, a warning says so, and
  what `fun` returned stands.
  """
  @spec with_pod(keyword(), String.t(), (-> result)) ::
          result | {:error, Output.kind(), Failure.message()}
        when result: term()
  def with_pod(platform, image, fun) do
    with :ok <- cleared(platform) do
      try do
        with :ok <- made(platform, image), :ok <- running(platform), do: signed(platform, fun)
      after
        platform |> cleared() |> warned()
      end
    end
  end

  defp warned(:ok), do: :ok

  defp warned({:error, _kind, _message}),
    do:
      Output.warn(
        "ehosctl could not remove the pod of the backup, #{@namespace}/#{@name}.",
        "The pod ends by itself in about 2 minutes. The next backup removes what is left of it."
      )

  # The pod first, and until it is gone: the policy is what bounds it.
  defp cleared(platform) do
    with {:ok, _output} <- removed(platform, "job"),
         {:ok, _output} <- removed(platform, "networkpolicy"),
         do: :ok
  end

  defp removed(platform, kind) do
    kubectl(
      platform,
      ["delete", kind, "--selector=#{@label}=true", "--cascade=foreground"] ++
        ["--wait", "--timeout=60s"],
      # `--request-timeout` would cut the wait.
      []
    )
  end

  defp made(platform, image) do
    TmpDir.with_tmp_dir("ehos-backup", fn dir ->
      path = Path.join(dir, "backup.json")
      :ok = File.write(path, JSON.encode!(manifest(image)), [:exclusive])
      with {:ok, _output} <- kubectl(platform, ["create", "-f", path]), do: :ok
    end)
  end

  defp running(platform) do
    wait = ["wait", @job, "--for=jsonpath={.status.ready}=1", "--timeout=180s"]

    case kubectl(platform, wait, []) do
      {:ok, _output} ->
        :ok

      {:error, kind, message} ->
        {:error, kind,
         Failure.new("The pod of the backup did not start, so ehosctl made no backup.",
           tool_output: printed(message) ++ pods(platform)
         )}
    end
  end

  defp printed(%Failure{tool_output: printed}), do: printed
  defp printed(_sentence), do: []

  # Why it did not start, as far as the list of pods says it, such as `ImagePullBackOff`.
  defp pods(platform) do
    case kubectl(platform, ["get", "pods", "--selector=#{@label}=true"]) do
      {:ok, output} -> [{"kubectl get pods", output}]
      {:error, _kind, _message} -> []
    end
  end

  # The signs come from a process of their own, which ends with this one, however it ends.
  defp signed(platform, fun) do
    caller = self()

    {:ok, signs} =
      Task.start(fn ->
        Process.monitor(caller)
        signing(platform)
      end)

    try do
      fun.()
    after
      ended = Process.monitor(signs)
      Process.exit(signs, :kill)

      receive do
        {:DOWN, ^ended, :process, _signs, _reason} -> :ok
      end
    end
  end

  # A sign that does not arrive is not an error of its own: the next one may, and a pod that ended
  # ends the dump, which says so.
  defp signing(platform) do
    receive do
      {:DOWN, _ref, :process, _caller, _reason} -> :ok
    after
      @sign_every ->
        with {:ok, target} <- Install.lease_target(platform) do
          args = in_namespace(target, ["exec", @job, "--", "bash", "-c", @sign])
          target.runner.run_bounded("kubectl", args, @sign_timeout)
        end

        signing(platform)
    end
  end

  @doc """
  The last migration EHOS applied to the database, read in the pod: what tells one state of the
  schema from another.
  """
  @spec migration(keyword()) :: {:ok, String.t()} | {:error, Output.kind(), Failure.message()}
  def migration(platform) do
    with {:ok, output} <- kubectl(platform, ["exec", @job, "--", "bash", "-c", @migration]),
         do: ~r/^\d+$/m |> Regex.run(output) |> migrated()
  end

  defp migrated([version]), do: {:ok, version}

  defp migrated(nil),
    do: {:error, :failed, "EHOS's database names no migration, so there is no copy to make."}

  @doc """
  The program and arguments that write a dump of the database in PostgreSQL's custom format on
  stdout, for `c:Ehosctl.Runner.piped/4`, and on stderr the line `sum/1` reads.
  """
  @spec dump(keyword()) ::
          {:ok, [String.t(), ...]} | {:error, Output.kind(), Failure.message()}
  def dump(platform) do
    with {:ok, target} <- target(platform),
         {:ok, kubectl} <- executable() do
      {:ok, [kubectl | in_namespace(target, ["exec", @job, "--", "bash", "-c", @dump])]}
    end
  end

  defp executable do
    with {:error, :not_found} <- PlatformRunner.resolve("kubectl"), do: no_kubectl()
  end

  @doc """
  The SHA-256 the pod made of its dump, from what `dump/1`'s program printed on stderr, or
  `:error` unless exactly one line holds it.

      iex> sum = String.duplicate("0a", 32)
      iex> Ehosctl.BackupPod.sum("Warning: a line of kubectl\\nehos-sha256 " <> sum <> "\\n")
      {:ok, "0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a"}

      iex> Ehosctl.BackupPod.sum("command terminated with exit code 137\\n")
      :error
  """
  @spec sum(String.t()) :: {:ok, String.t()} | :error
  def sum(stderr) do
    case Regex.scan(~r/^ehos-sha256 (\S*)$/m, stderr) do
      [[_line, <<sum::binary-size(64)>>]] -> {:ok, sum}
      _none_or_more -> :error
    end
  end

  @doc """
  The network policy and the Job, in the order they are made, so that the policy is there before
  the pod is.
  """
  @spec manifest(String.t()) :: map()
  def manifest(image),
    do: %{"apiVersion" => "v1", "kind" => "List", "items" => [policy(), job(image)]}

  defp policy,
    do: %{
      "apiVersion" => "networking.k8s.io/v1",
      "kind" => "NetworkPolicy",
      "metadata" => metadata(),
      "spec" => %{
        "podSelector" => %{"matchLabels" => %{@label => "true"}},
        "policyTypes" => ["Ingress", "Egress"],
        "egress" => [
          %{
            "to" => [
              %{
                "namespaceSelector" => %{
                  "matchLabels" => %{"kubernetes.io/metadata.name" => "kube-system"}
                },
                "podSelector" => %{"matchLabels" => %{"k8s-app" => "kube-dns"}}
              }
            ],
            "ports" => [
              %{"port" => 53, "protocol" => "UDP"},
              %{"port" => 53, "protocol" => "TCP"}
            ]
          },
          %{
            "to" => [%{"podSelector" => %{"matchLabels" => %{"cnpg.io/cluster" => @cluster}}}],
            "ports" => [%{"port" => 5432, "protocol" => "TCP"}]
          }
        ]
      }
    }

  defp job(image),
    do: %{
      "apiVersion" => "batch/v1",
      "kind" => "Job",
      "metadata" => metadata(),
      "spec" => %{
        "backoffLimit" => 0,
        "template" => %{"metadata" => %{"labels" => pod_labels()}, "spec" => pod(image)}
      }
    }

  defp metadata,
    do: %{"name" => @name, "namespace" => @namespace, "labels" => %{@label => "true"}}

  # The database's network policy admits a pod by the first two. `app.kubernetes.io/name` is left
  # out, since the Service and the other policies of EHOS's console select their pods by it.
  defp pod_labels,
    do: %{
      "app.kubernetes.io/instance" => "ehos",
      "app.kubernetes.io/component" => "governance",
      @label => "true"
    }

  # As EHOS's own pods run: as nobody, with nothing to write to but `/tmp`, and no token of the
  # cluster's API.
  defp pod(image),
    do: %{
      "restartPolicy" => "Never",
      "automountServiceAccountToken" => false,
      "terminationGracePeriodSeconds" => 5,
      "securityContext" => %{
        "runAsNonRoot" => true,
        "runAsUser" => 65_534,
        "runAsGroup" => 65_534,
        "fsGroup" => 65_534,
        "seccompProfile" => %{"type" => "RuntimeDefault"}
      },
      "containers" => [
        %{
          "name" => "backup",
          "image" => image,
          "imagePullPolicy" => "IfNotPresent",
          "command" => ["bash", "-c", @wait],
          "env" => [
            %{"name" => "DATABASE_URL", "valueFrom" => %{"secretKeyRef" => @url_secret}},
            # For libpq: the server is held to the CA, and to its name.
            %{"name" => "PGSSLMODE", "value" => "verify-full"},
            %{"name" => "PGSSLROOTCERT", "value" => @ca_dir <> "/ca.crt"},
            # The server looks for a client only when it writes to it. A dump that waits for a
            # lock would keep the locks it already holds, long after its pod ended.
            %{"name" => "PGOPTIONS", "value" => "-c client_connection_check_interval=10s"}
          ],
          "resources" => %{
            "requests" => %{"cpu" => "50m", "memory" => "64Mi"},
            "limits" => %{"memory" => "512Mi", "ephemeral-storage" => "64Mi"}
          },
          "securityContext" => %{
            "allowPrivilegeEscalation" => false,
            "readOnlyRootFilesystem" => true,
            "capabilities" => %{"drop" => ["ALL"]}
          },
          "volumeMounts" => [
            %{"name" => "tmp", "mountPath" => "/tmp"},
            %{"name" => "database-ca", "mountPath" => @ca_dir, "readOnly" => true}
          ]
        }
      ],
      "volumes" => [
        %{"name" => "tmp", "emptyDir" => %{"sizeLimit" => "64Mi"}},
        # The certificate alone: the Secret holds the CA's private key too.
        %{
          "name" => "database-ca",
          "secret" => %{
            "secretName" => @ca_secret,
            "items" => [%{"key" => "ca.crt", "path" => "ca.crt"}]
          }
        }
      ]
    }

  defp kubectl(platform, args, timeout \\ [@request_timeout]) do
    with {:ok, target} <- target(platform),
         do: "kubectl" |> target.runner.run(in_namespace(target, timeout ++ args)) |> answered()
  end

  defp target(platform) do
    with {:error, message} <- Install.lease_target(platform),
         do: {:error, :failed, PlatformReport.failure(message)}
  end

  defp in_namespace(target, args),
    do: Install.kubectl_args(target, ["--namespace", @namespace | args])

  defp answered({output, 0}), do: {:ok, output}
  defp answered({:error, :not_found}), do: no_kubectl()

  defp answered({output, status}),
    do:
      {:error, :failed,
       "kubectl"
       |> EhosPlatform.Failure.exited(status, output)
       |> PlatformReport.failure()}

  defp no_kubectl,
    do:
      {:error, :failed,
       Failure.new("ehosctl did not find kubectl at the version it needs.",
         advice: "This command says what is missing:",
         to_do: ["ehosctl doctor"]
       )}

  # The JSON kubectl printed, after any warning, which shares its output; `nil` for none.
  defp object(output) do
    with [json] <- Regex.run(~r/^\{.*\}$/ms, output), {:ok, object} <- JSON.decode(json) do
      object
    else
      _none -> nil
    end
  end
end
