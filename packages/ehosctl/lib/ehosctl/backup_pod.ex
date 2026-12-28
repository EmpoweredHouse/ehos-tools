defmodule Ehosctl.BackupPod do
  @moduledoc """
  The pod `ehosctl server backup` dumps EHOS's database in: a Job in `ehos-system`, with a network
  policy that lets it reach DNS and the database alone, both removed when the work ends.

  The container only waits. `pg_dump` runs through `kubectl exec` (`dump/2`), so the database's
  content goes to `ehosctl` and never to the pod's log. It runs the image of the database itself
  (`image/1`), whose `pg_dump` is never older than the server, and connects as the database's
  owner, as EHOS's migrations do.

  `ehosctl` gives the pod a sign of life every 30 seconds (`with_pod/5`), while it holds the Lease.
  A pod without one for 2 minutes ends, and with it a `pg_dump` that holds locks the next upgrade
  would wait for: that is what ends it when `ehosctl` was killed, or lost the Lease to that
  upgrade. What such a run left is removed before the next pod.

  Only the database that EHOS's chart makes is copied: `own_database/1` refuses another one. The
  caller holds the installation's Lease (`Ehosctl.InstallLease`). Each run has a Job of its own
  name, so one that lost the Lease never reaches the pod of the backup that took it.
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
  # The CloudNativePG Cluster of EHOS's chart, and the Secrets CloudNativePG makes for it.
  @cluster "ehos-governance-db"
  @owner_secret "ehos-governance-db-app"
  @url_secret %{"name" => @owner_secret, "key" => "uri"}
  # The variables of libpq, and the key of the owner's Secret that each one holds. The address of
  # `@url_secret` is not used: as an argument of `pg_dump` it would show the password to each user
  # of the server, in `/proc/<pid>/cmdline`, and libpq takes no address in `PGDATABASE`.
  @connection [
    {"PGHOST", "host"},
    {"PGPORT", "port"},
    {"PGDATABASE", "dbname"},
    {"PGUSER", "username"},
    {"PGPASSWORD", "password"}
  ]
  @ca_secret "ehos-governance-db-ca"
  @ca_dir "/etc/ehos/database-ca"

  # What the clean-up finds the Job and the network policy by: the first is on those of every
  # backup, and the second names the run that made them. The pod has both, and goes with its Job.
  @label "ehos.empowered.house/backup"
  @run_label "ehos.empowered.house/backup-run"

  # `--request-timeout` bounds a request, not a command that `kubectl exec` runs, so the program
  # has a limit too: a query that waits for a lock would keep the installation's Lease.
  @request_timeout "--request-timeout=10s"
  @limit 30_000
  # The waits of 10 seconds for a pod that gets ready.
  @ready_tries 18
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
  pg_dump --format=custom | tee "$dir/tap"
  codes=("${PIPESTATUS[@]}"); wait "$sum"; summed=$?
  echo "ehos-sha256 $(cut -d' ' -f1 "$dir/sum")" >&2; rm -rf "$dir"
  [ "${codes[0]}" = 0 ] && [ "${codes[1]}" = 0 ] && [ "$summed" = 0 ]
  """

  @migration "psql --no-psqlrc --tuples-only --no-align " <>
               "--command='SELECT max(version) FROM schema_migrations'"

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

  @typedoc "The Job of one run, as `kubectl exec` takes it: its pod is the only one the run uses."
  @type job :: String.t()

  @doc """
  Removes what an earlier backup left, makes the pod with `image`, waits until the database
  answers it, and returns what `fun` returns for its Job, while it gives the pod its sign of life.
  `held` says whether this run still holds the Lease, and may go on. It is asked before the
  clean-up, again after one that removed something, and every 10 seconds while the pod gets ready:
  what it answers other than `:ok` is returned, `fun` does not run, and no pod of a later run is
  removed. It is asked before each sign of life too, in another process:
  a pod whose run lost the Lease gets none, and ends 2 minutes after its last one. The pod and its
  network policy are removed after it, also when `fun` raises: when that fails, a warning says so,
  and what `fun` returned stands. `opts` may name `:sign_every`, the milliseconds between two signs.
  """
  @spec with_pod(keyword(), String.t(), (-> :ok | refused), (job() -> result), keyword()) ::
          result | refused
        when result: term(),
             refused: {:error, Output.kind(), Failure.message()} | non_neg_integer()
  def with_pod(platform, image, held, fun, opts \\ []) do
    run = 8 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)
    signs = {held, Keyword.get(opts, :sign_every, @sign_every)}
    with :ok <- earlier_removed(platform, held), do: in_pod(platform, image, run, signs, fun)
  end

  # Listed before the Lease is asked: while this run held it, no backup that took it later had made
  # anything, so none of its objects is among these names, however late the delete arrives.
  defp earlier_removed(platform, held) do
    list = ["get", "job,networkpolicy", "--selector=#{@label}=true", "-o", "name"]

    with {:ok, output} <- kubectl(platform, list),
         :ok <- held.(),
         do: output |> earlier() |> names_removed(platform, held)
  end

  # The name of each run, whichever of its two objects is listed.
  defp earlier(output) do
    ~r{^(?:job|networkpolicy)\S*/(\S+)$}m
    |> Regex.scan(output, capture: :all_but_first)
    |> List.flatten()
    |> Enum.uniq()
  end

  defp names_removed([], _platform, _held), do: :ok

  # The Lease is asked again, since the wait can be long enough to lose it.
  defp names_removed(names, platform, held) do
    with :ok <- pods_removed(platform, names), do: held.()
  end

  defp in_pod(platform, image, run, {held, _every} = signs, fun) do
    job = "job/#{name(run)}"

    with :ok <- made(platform, image, run),
         do: signed(platform, job, signs, fn -> once_ready(platform, job, {run, held}, fun) end)
  after
    platform |> pods_removed([name(run)]) |> warned(run)
  end

  # Under the signs of life: a database that is slow to answer would use up the 2 minutes the pod
  # lives without one.
  defp once_ready(platform, job, {run, held}, fun) do
    with :ok <- ready(platform, job, {run, held}, @ready_tries), do: fun.(job)
  end

  defp warned(:ok, _run), do: :ok

  defp warned({:error, _kind, _message}, run),
    do:
      Output.warn(
        "ehosctl could not remove the pod of the backup, #{@namespace}/#{name(run)}.",
        "The pod ends by itself in about 2 minutes. The next backup removes what is left of it."
      )

  # The pods first, and until they are gone: the policy of each is what bounds it.
  defp pods_removed(platform, names) do
    with :ok <- removed(platform, "job", names), do: removed(platform, "networkpolicy", names)
  end

  defp removed(platform, kind, names) do
    args =
      ["delete" | Enum.map(names, &"#{kind}/#{&1}")] ++
        ["--ignore-not-found", "--cascade=foreground", "--wait", "--timeout=60s"]

    with {:ok, _output} <- waiting(platform, args, 90_000), do: :ok
  end

  defp name(run), do: "#{@name}-#{run}"

  defp made(platform, image, run) do
    TmpDir.with_tmp_dir("ehos-backup", fn dir ->
      path = Path.join(dir, "backup.json")
      :ok = File.write(path, JSON.encode!(manifest(image, run)), [:exclusive])
      with {:ok, _output} <- kubectl(platform, ["create", "-f", path]), do: :ok
    end)
  end

  # In short waits, so that a run that may not go on learns it soon.
  defp ready(platform, job, {run, _held} = asked, tries) do
    wait = ["wait", job, "--for=jsonpath={.status.ready}=1", "--timeout=10s"]

    case waiting(platform, wait, @limit) do
      {:ok, _output} ->
        :ok

      {:error, kind, message} ->
        if tries > 1 and timed_out?(message),
          do: ready_yet(platform, job, asked, tries - 1),
          else: {:error, kind, not_ready(platform, run, message)}
    end
  end

  defp ready_yet(platform, job, {_run, held} = asked, tries),
    do: with(:ok <- held.(), do: ready(platform, job, asked, tries))

  defp timed_out?(message),
    do: Enum.any?(printed(message), fn {_tool, said} -> said =~ "timed out waiting" end)

  defp not_ready(platform, run, message),
    do:
      Failure.new("The pod of the backup did not get ready, so ehosctl made no backup.",
        reason: "The pod did not start, or EHOS's database did not answer it.",
        tool_output: printed(message) ++ pods(platform, run)
      )

  defp printed(%Failure{tool_output: printed}), do: printed
  defp printed(_sentence), do: []

  # Why it is not ready, as far as the list of pods says it, such as `ImagePullBackOff`. A pod that
  # runs and is not ready does not reach the database.
  defp pods(platform, run) do
    case kubectl(platform, ["get", "pods", "--selector=#{@run_label}=#{run}"]) do
      {:ok, output} -> [{"kubectl get pods", output}]
      {:error, _kind, _message} -> []
    end
  end

  # The signs come from a process of their own, which ends with this one, however it ends.
  defp signed(platform, job, signs, fun) do
    caller = self()

    {:ok, signing} =
      Task.start(fn ->
        Process.monitor(caller)
        signing(platform, job, signs)
      end)

    try do
      fun.()
    after
      ended = Process.monitor(signing)
      Process.exit(signing, :kill)

      receive do
        {:DOWN, ^ended, :process, _signing, _reason} -> :ok
      end
    end
  end

  # A sign that does not arrive is not an error of its own: the next one may, and a pod that ended
  # ends the dump, which says so. Without the Lease, a sign would keep the dump's locks in the way
  # of the run that took it. A late renewal can still pass, so the Lease is asked each time.
  defp signing(platform, job, {held, every} = signs) do
    receive do
      {:DOWN, _ref, :process, _caller, _reason} -> :ok
    after
      every ->
        with :ok <- held.(),
             {:ok, target} <- Install.lease_target(platform) do
          args = in_namespace(target, ["exec", job, "--", "bash", "-c", @sign])
          target.runner.run_bounded("kubectl", args, @sign_timeout)
        end

        signing(platform, job, signs)
    end
  end

  @doc """
  The last migration EHOS applied to the database, read in the pod of `job`: what tells one
  state of the schema from another.
  """
  @spec migration(keyword(), job()) ::
          {:ok, String.t()} | {:error, Output.kind(), Failure.message()}
  def migration(platform, job) do
    with {:ok, output} <- kubectl(platform, ["exec", job, "--", "bash", "-c", @migration]),
         do: ~r/^\d+$/m |> Regex.run(output) |> migrated()
  end

  defp migrated([version]), do: {:ok, version}

  defp migrated(nil),
    do: {:error, :failed, "EHOS's database names no migration, so there is no copy to make."}

  @doc """
  The program and arguments that write a dump of the database in PostgreSQL's custom format on
  stdout, in the pod of `job`, for `c:Ehosctl.Runner.piped/4`, and on stderr the line `sum/1` reads.
  """
  @spec dump(keyword(), job()) ::
          {:ok, [String.t(), ...]} | {:error, Output.kind(), Failure.message()}
  def dump(platform, job) do
    with {:ok, target} <- target(platform),
         {:ok, kubectl} <- executable() do
      {:ok, [kubectl | in_namespace(target, ["exec", job, "--", "bash", "-c", @dump])]}
    end
  end

  defp executable do
    with {:error, :not_found} <- PlatformRunner.resolve("kubectl"), do: no_kubectl()
  end

  @doc """
  The SHA-256 the pod made of its dump, from what `dump/2`'s program printed on stderr, or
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
  the pod is. `run` is the id of the backup that makes them.
  """
  @spec manifest(String.t(), String.t()) :: map()
  def manifest(image, run),
    do: %{"apiVersion" => "v1", "kind" => "List", "items" => [policy(run), job(image, run)]}

  defp policy(run),
    do: %{
      "apiVersion" => "networking.k8s.io/v1",
      "kind" => "NetworkPolicy",
      "metadata" => metadata(run),
      "spec" => %{
        "podSelector" => %{"matchLabels" => %{@run_label => run}},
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

  defp job(image, run),
    do: %{
      "apiVersion" => "batch/v1",
      "kind" => "Job",
      "metadata" => metadata(run),
      "spec" => %{
        "backoffLimit" => 0,
        "template" => %{"metadata" => %{"labels" => pod_labels(run)}, "spec" => pod(image)}
      }
    }

  defp metadata(run),
    do: %{
      "name" => name(run),
      "namespace" => @namespace,
      "labels" => %{@label => "true", @run_label => run}
    }

  # The database's network policy admits a pod by the first two. `app.kubernetes.io/name` is left
  # out, since the Service and the other policies of EHOS's console select their pods by it.
  defp pod_labels(run),
    do: %{
      "app.kubernetes.io/instance" => "ehos",
      "app.kubernetes.io/component" => "governance",
      @label => "true",
      @run_label => run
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
          "env" => environment(),
          # Ready once the database answers: a cluster can admit a new pod to the database only
          # some seconds after the pod started.
          "readinessProbe" => %{
            "exec" => %{"command" => ["pg_isready", "--quiet"]},
            "periodSeconds" => 5,
            "timeoutSeconds" => 5
          },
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

  defp environment do
    connection =
      for {variable, key} <- @connection do
        reference = %{"name" => @owner_secret, "key" => key}
        %{"name" => variable, "valueFrom" => %{"secretKeyRef" => reference}}
      end

    connection ++
      [
        # The server is held to the CA, and to its name.
        %{"name" => "PGSSLMODE", "value" => "verify-full"},
        %{"name" => "PGSSLROOTCERT", "value" => @ca_dir <> "/ca.crt"},
        # The server looks for a client only when it writes to it. A dump that waits for a lock
        # would keep the locks it already holds, long after its pod ended.
        %{"name" => "PGOPTIONS", "value" => "-c client_connection_check_interval=10s"}
      ]
  end

  defp kubectl(platform, args), do: waiting(platform, [@request_timeout | args], @limit)

  # A `kubectl` that waits for the cluster, which `--request-timeout` would cut, for `limit`
  # milliseconds at most.
  defp waiting(platform, args, limit) do
    with {:ok, target} <- target(platform) do
      "kubectl"
      |> target.runner.run_bounded(in_namespace(target, args), limit)
      |> answered()
    end
  end

  defp target(platform) do
    with {:error, message} <- Install.lease_target(platform),
         do: {:error, :failed, PlatformReport.failure(message)}
  end

  defp in_namespace(target, args),
    do: Install.kubectl_args(target, ["--namespace", @namespace | args])

  defp answered({output, 0}), do: {:ok, output}
  defp answered({:error, :not_found}), do: no_kubectl()

  defp answered({:error, :timeout}),
    do:
      {:error, :failed,
       Failure.new("The cluster or EHOS's database gave no answer in time.",
         reason: "ehosctl stopped waiting, so that it does not block other ehosctl commands.",
         advice: "Make sure that ehosctl server tunnel is open, then run the command again."
       )}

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
