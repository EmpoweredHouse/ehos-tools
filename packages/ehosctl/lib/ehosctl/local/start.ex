defmodule Ehosctl.Local.Start do
  @moduledoc """
  `ehosctl local start`: starts the cluster `ehos-local` again, after `ehosctl local stop`, or
  after a restart of the computer or of Docker, which leaves it stopped (eh-os D-268).

  The node can come back at another address than EHOS's network policies name, and EHOS and its
  databases then do not answer. So `start` checks the address each time, also on a cluster that
  runs, and repairs it by installing again the release that ran
  (`Ehosctl.Local.Installing`), under the installation's Lease. A cluster made with an older
  definition is warned about, and nothing is refused for it.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.EhosRelease
  alias Ehosctl.Local
  alias Ehosctl.Local.Docker
  alias Ehosctl.Local.Installing
  alias Ehosctl.Output
  alias Ehosctl.PlatformReport

  @impl Ehosctl.Command
  def name, do: :start

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Start the EHOS on this computer again."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Start the cluster ehos-local again, after ehosctl local stop or a restart of the " <>
          "computer or of Docker. If its node came back at another address, it installs the " <>
          "release that ran again, so that EHOS answers. The data stays.",
      flags: [
        yes: [
          long: "--yes",
          help: "Answer yes to the questions, for a script or an AI agent."
        ]
      ]
    ]

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    opts = Local.local_opts(opts)

    with {:ok, _docker} <- Docker.check(opts),
         :ok <- Local.server_free(opts),
         :ok <- Local.present(opts),
         :ok <- Local.warn_definition(opts),
         {:ok, started} <- started(opts),
         {:ok, what} <- what_runs(opts) do
      what |> after_start(started, parsed, opts) |> result()
    end
  end

  defp after_start(%{running: %{}} = what, started, parsed, opts),
    do: finished(what, started, parsed, opts)

  defp after_start(_none_or_unknown, _started, _parsed, _opts),
    do:
      {:error, :failed,
       Ehosctl.Failure.new("The cluster ehos-local runs, but no release of EHOS runs on it.",
         advice: "Install one: `ehosctl local up` ends what a run that stopped halfway left.",
         to_do: ["ehosctl local up"]
       )}

  defp result({:ok, text}), do: {:ok, %{text: text, json: nil}}

  defp result(:not_confirmed),
    do: {:ok, %{text: Output.outcome(:unchanged, "EHOS was not repaired."), json: nil}}

  defp result(error), do: error

  @doc """
  Starts the cluster once no other holds its ports (`Ehosctl.Local.ports_free/1`) or its node's
  address (`Ehosctl.Local.address_free/1`), which
  `EhosPlatform.K3d.start/2` also checks when it runs: `{:ok, :current}`,
  or `{:ok, {:moved, addresses}}` when EHOS's network policies do not name the node's address.
  """
  @spec started(keyword()) ::
          {:ok, :current | {:moved, [String.t()]}}
          | {:error, :failed, Ehosctl.Failure.message()}
  def started(opts) do
    with :ok <- Local.ports_free(opts),
         :ok <- Local.address_free(opts),
         do: k3d_started(opts)
  end

  defp k3d_started(opts) do
    case Local.k3d(opts).start(Local.cluster(opts), Local.k3d_options(opts)) do
      {:ok, started} -> {:ok, started}
      {:error, message} -> {:error, :failed, PlatformReport.failure(message)}
    end
  end

  @doc "What runs on the cluster (`EhosPlatform.Install.what_runs/1`)."
  @spec what_runs(keyword()) ::
          {:ok, EhosPlatform.Install.what_runs()} | {:error, :failed, Ehosctl.Failure.message()}
  def what_runs(opts) do
    case Local.install(opts).what_runs(Local.platform_options(opts)) do
      {:ok, what} -> {:ok, what}
      {:error, message} -> {:error, :failed, PlatformReport.failure(message)}
    end
  end

  @doc "The k3s the cluster's nodes run, as they report it (`EhosPlatform.K3d.kubernetes/2`)."
  @spec kubernetes(keyword()) ::
          {:ok, [String.t()]} | {:error, :failed, Ehosctl.Failure.message()}
  def kubernetes(opts) do
    case Local.k3d(opts).kubernetes(Local.cluster(opts), Local.k3d_options(opts)) do
      {:ok, running} -> {:ok, running}
      {:error, message} -> {:error, :failed, PlatformReport.failure(message)}
    end
  end

  @doc """
  The outcome for `what`, as `what_runs/1` reads it, once the cluster `started`. Where Helm's last
  revision stopped or failed, as after an upgrade that was killed, its release is installed again,
  which ends that change, and not the one that runs: its EHOS may have migrated the database
  (eh-os D-268). Else as `repaired_when_moved/4`. `parsed`'s `--yes` answers the questions.
  `opts` as `call/3`'s.
  """
  @spec finished(
          EhosPlatform.Install.what_runs(),
          :current | {:moved, [String.t()]},
          Optimus.ParseResult.t(),
          keyword()
        ) ::
          {:ok, Output.text()}
          | :not_confirmed
          | {:error, Output.kind(), Ehosctl.Failure.message()}
  def finished(what, started, parsed, opts) do
    with {:ok, stopped} <- stopped(what, opts),
         do: ended(stopped, what, started, parsed, opts)
  end

  @doc """
  `finished/4` once `stopped/2` read `stopped`, for a caller that says something of it first.
  The install reads no history of Helm again before it holds the Lease: it takes `what`'s.
  """
  @spec ended(
          EhosPlatform.Install.stopped() | nil,
          EhosPlatform.Install.what_runs(),
          :current | {:moved, [String.t()]},
          Optimus.ParseResult.t(),
          keyword()
        ) ::
          {:ok, Output.text()}
          | :not_confirmed
          | {:error, Output.kind(), Ehosctl.Failure.message()}
  def ended(stopped, what, started, parsed, opts) do
    opts = Keyword.put(opts, :history, what.history)
    finished_with(stopped, ending(stopped, what), what.running, started, {parsed, opts})
  end

  @doc """
  The release that `ended/5` installs for `stopped`, as `stopped/2` reads it, beside `what`: the
  release of the change that stopped, or the deployed one where that change is to an older
  release, such as a rollback by hand, since the deployed EHOS may have migrated the database
  (eh-os D-268). As `stopped`, with its `:running` and `:digest` of the release installed.
  """
  @spec ending(EhosPlatform.Install.stopped() | nil, EhosPlatform.Install.what_runs()) ::
          EhosPlatform.Install.stopped() | nil
  def ending(%{running: %{"version" => _version} = stopped} = last, %{
        running: %{"version" => _deployed} = deployed,
        digest: digest
      }) do
    if older?(stopped, deployed),
      do: %{last | running: deployed, digest: digest || EhosRelease.image_digest(deployed)},
      else: last
  end

  def ending(stopped, _what), do: stopped

  @doc """
  Whether the release `stopped` is older than `deployed`, each a map with its `"version"`; a
  version that does not parse is not older.

      iex> Ehosctl.Local.Start.older?(%{"version" => "0.51.0"}, %{"version" => "0.52.0"})
      true
      iex> Ehosctl.Local.Start.older?(%{"version" => "0.52.0"}, %{"version" => "0.51.0"})
      false
      iex> Ehosctl.Local.Start.older?(%{"version" => "next"}, %{"version" => "0.51.0"})
      false
  """
  @spec older?(%{String.t() => String.t()}, %{String.t() => String.t()}) :: boolean()
  def older?(%{"version" => stopped}, %{"version" => deployed}) do
    with {:ok, stopped} <- Version.parse(stopped),
         {:ok, deployed} <- Version.parse(deployed),
         do: Version.compare(stopped, deployed) == :lt,
         else: (_unread -> false)
  end

  @doc """
  The release of `what`'s `:last`, Helm's last revision as `what_runs/1` reads it, where that
  revision is pending or failed, as `EhosPlatform.Install.stopped_release/1` reads it from
  `what`'s history, with no read of it again; else `nil`, with no read. `opts` as `call/3`'s.
  """
  @spec stopped(EhosPlatform.Install.what_runs(), keyword()) ::
          {:ok, EhosPlatform.Install.stopped() | nil}
          | {:error, :failed, Ehosctl.Failure.message()}
  def stopped(what, opts) do
    if EhosPlatform.Install.stopped?(what.last),
      do: stopped_release(what.history, opts),
      else: {:ok, nil}
  end

  defp stopped_release(history, opts) do
    case Local.install(opts).stopped_release(Local.platform_options(opts) ++ [history: history]) do
      {:ok, stopped} -> {:ok, stopped}
      {:error, message} -> {:error, :failed, PlatformReport.failure(message)}
    end
  end

  defp finished_with(nil, _ending, running, started, {parsed, opts}),
    do: repaired_when_moved(running, started, parsed, opts)

  defp finished_with(
         %{running: %{} = stopped} = last,
         %{running: release} = ending,
         _running,
         _started,
         {parsed, opts}
       ) do
    Output.progress(installing(last, stopped, release))
    wanted = Map.put(release, "digest", ending.digest || EhosRelease.image_digest(release))
    still = fn -> still_not_behind(wanted, opts) end

    with {:ok, done} <-
           Installing.install(wanted, parsed, Keyword.put(opts, :before_install, still)),
         :ok <- served(opts),
         do: {:ok, done.text}
  end

  defp finished_with(%{running: :unknown} = last, _ending, _running, _started, _parsed_opts),
    do: {:error, :failed, no_release(last)}

  # Read again once the Lease is held: another command may have moved EHOS to a later release
  # since this one read it. The history read here is the install's (`Installing.install/3`).
  defp still_not_behind(wanted, opts) do
    with {:ok, what} <- what_runs(opts),
         :ok <- not_behind(wanted, what.running),
         do: {:ok, what.history}
  end

  @doc """
  `:ok` unless `wanted` is older than `running`, the release that runs as `what_runs/1` reads it
  once the installation's Lease is held: then another command moved EHOS to a later release
  since the caller read it, and an earlier EHOS can fail on the database that one left. A
  `running` that is no release, or none ehosctl can read, is refused too, as is a version of
  either that does not parse. A later change that stopped is the platform's to refuse
  (`EhosPlatform.Install.server/1`).
  """
  @spec not_behind(%{String.t() => term()}, term()) ::
          :ok | {:error, :invalid, Ehosctl.Failure.t()}
  def not_behind(%{"version" => wanted_version} = wanted, %{"version" => version} = running),
    do: compared(Version.parse(wanted_version), Version.parse(version), wanted, running)

  def not_behind(_wanted, _none_or_unknown),
    do:
      {:error, :failed,
       Ehosctl.Failure.new(
         "Another command changed the EHOS on this computer since this one read it, and no " <>
           "release of it that ehosctl can read runs now.",
         reason: "ehosctl changed nothing on EHOS.",
         advice: "Run the command again, which reads what runs now."
       )}

  defp compared({:ok, wanted_version}, {:ok, version}, wanted, running) do
    if Version.compare(wanted_version, version) == :lt,
      do: {:error, :invalid, moved_past(wanted, running)},
      else: :ok
  end

  defp compared(_wanted_read, _running_read, wanted, _running), do: not_behind(wanted, :unknown)

  defp moved_past(wanted, running),
    do:
      Ehosctl.Failure.new(
        "Another command moved the EHOS on this computer to #{running["version"]} since this " <>
          "one read it, and #{wanted["version"]} is an earlier release.",
        reason:
          "Migrations do not run backwards: the older code would meet the database that the " <>
            "newer one left. ehosctl changed nothing on EHOS.",
        advice:
          "Run the command again, which reads what runs now, or move EHOS to " <>
            "#{running["version"]} or a later release:",
        to_do: ["ehosctl local upgrade"]
      )

  defp installing(last, stopped, stopped),
    do:
      "The last change to EHOS, revision #{last.revision} of Helm, is #{last.status}. " <>
        "Installing EHOS #{stopped["version"]}, its release, again"

  defp installing(last, stopped, deployed),
    do:
      "The last change to EHOS, revision #{last.revision} of Helm, is #{last.status}. Its " <>
        "release, EHOS #{stopped["version"]}, is older than #{deployed["version"]}, which may " <>
        "have changed the database. Installing EHOS #{deployed["version"]} again"

  @doc """
  The refusal where `stopped`, as `stopped/2` reads it, records no release: which EHOS ran on the
  database since cannot be told, so none is installed.
  """
  @spec no_release(EhosPlatform.Install.stopped()) :: Ehosctl.Failure.t()
  def no_release(stopped),
    do:
      Ehosctl.Failure.new(
        "The last change to EHOS, revision #{stopped.revision} of Helm, is #{stopped.status}, " <>
          "and it records no release.",
        reason:
          "ehosctl cannot tell which EHOS ran on the database since, so it installs none. " <>
            "ehosctl changed nothing on EHOS.",
        advice: "Make EHOS on this computer again, which deletes its data on this computer:",
        to_do: ["ehosctl local down", "ehosctl local up"]
      )

  @doc """
  The outcome for `running`, the release that runs, once the cluster `started`: when its node
  moved, EHOS is installed again from that release, the chart and the image it ran, and not a
  newer one. Either way, `local` and its CA are kept for `ehosctl login`. `parsed`'s `--yes`
  answers the questions. `opts` as `call/3`'s.
  """
  @spec repaired_when_moved(
          %{String.t() => String.t()},
          :current | {:moved, [String.t()]},
          Optimus.ParseResult.t(),
          keyword()
        ) ::
          {:ok, Output.text()}
          | :not_confirmed
          | {:error, Output.kind(), Ehosctl.Failure.message()}
  # A run killed after Helm and before it kept local, as `Installing.install/3` does, leaves EHOS
  # running with no CA for `login` once `down` forgot the last cluster's: it is kept here too.
  def repaired_when_moved(%{"version" => version}, :current, _parsed, opts) do
    with :ok <- answering(opts),
         :ok <- served(opts),
         :ok <- Installing.keep(opts),
         do: {:ok, Output.outcome(:done, "EHOS #{version} runs at #{Local.url()}.")}
  end

  def repaired_when_moved(running, {:moved, addresses}, parsed, opts) do
    Output.progress(
      "The node is at #{Enum.join(addresses, ", ")} now, which EHOS's network policies do not " <>
        "name. Installing EHOS #{running["version"]} again"
    )

    with {:ok, done} <- Installing.install(release(running), parsed, opts),
         :ok <- served(opts),
         do: {:ok, done.text}
  end

  # The API server answers before EHOS's pods are ready again, and before Traefik's, which
  # serves EHOS's address: EHOS runs once each of their Deployments is available. Their
  # namespaces alone, so that an application deployed here that does not start never holds the
  # start. kubectl's timeout counts for each Deployment.
  @namespaces ~w(ehos-ingress ehos-system)
  @ready_timeout "5m"

  defp answering(opts) do
    Output.progress("Waiting until EHOS is ready")
    Enum.reduce_while(@namespaces, :ok, fn namespace, :ok -> ready(namespace, opts) end)
  end

  defp ready(namespace, opts) do
    args =
      EhosPlatform.K3d.kubectl_args(Local.cluster(opts), [
        "wait",
        "--for=condition=Available",
        "deployment",
        "--all",
        "--namespace",
        namespace,
        "--timeout=#{@ready_timeout}"
      ])

    case Local.runner(opts).run("kubectl", args) do
      {_output, 0} -> {:cont, :ok}
      {output, _status} when is_binary(output) -> {:halt, {:error, :failed, not_ready(output)}}
      {:error, :not_found} -> {:halt, {:error, :failed, not_ready(nil)}}
    end
  end

  # Ready pods are not yet EHOS at its address: k3d's load balancer and k3s's own one for Traefik
  # start after them, and e2e-local found https://ehos.localhost closing the connection after
  # the Deployments were available. EHOS runs once it answers there, with the CA `up` kept.
  # A TLS handshake that fails is not retried: the CA `up` kept is not this cluster's.
  @served_for 120_000
  @served_wait 2_000

  defp served(opts) do
    path = Path.join(Local.dir(opts), "ca.crt")

    # `up` writes ca.crt with the cluster: without it, nothing says the address is EHOS's.
    with true <- File.exists?(path),
         {:ok, ca} when is_binary(ca) <- Ehosctl.TLS.ca_file_pem(%{"EHOSCTL_CA_FILE" => path}) do
      clock = Ehosctl.Clock.current()
      served(ca, clock, clock.monotonic() + @served_for)
    else
      false -> {:error, :failed, no_ca(path)}
      _unread -> {:error, :failed, unread_ca(path)}
    end
  end

  defp no_ca(path),
    do:
      Ehosctl.Failure.new("#{path} is not there, so ehosctl cannot check EHOS's address.",
        advice: "Make EHOS on this computer again, which deletes its data:",
        to_do: ["ehosctl local down", "ehosctl local up"]
      )

  defp unread_ca(path),
    do:
      Ehosctl.Failure.new("ehosctl cannot read the CA of EHOS in #{path}.",
        reason: "The file is not one that ehosctl can read, or holds no certificate.",
        advice: "Make sure that you can read the file, then run the command again."
      )

  defp served(ca, clock, deadline) do
    url = Local.url() <> "/.well-known/openid-configuration"

    case Ehosctl.HTTP.current().request(:get, url, nil, :none,
           ca: {Local.installation(), ca},
           public: true,
           timeout: 5_000
         ) do
      {:ok, %{status: 200}} ->
        :ok

      {:error, :failed, message} ->
        {:error, :failed, message}

      _not_yet ->
        again(ca, clock, deadline)
    end
  end

  defp again(ca, clock, deadline) do
    if clock.monotonic() + @served_wait < deadline do
      :ok = clock.sleep(@served_wait)
      served(ca, clock, deadline)
    else
      {:error, :failed,
       Ehosctl.Failure.new(
         "The cluster ehos-local started, but EHOS did not answer at #{Local.url()} " <>
           "within 2 minutes.",
         advice: "See which of EHOS's pods do not run:",
         to_do: ["ehosctl local status"]
       )}
    end
  end

  defp not_ready(output),
    do:
      Ehosctl.Failure.new("The cluster ehos-local started, but EHOS did not become ready.",
        tool_output: if(output, do: [{"kubectl", output}], else: []),
        advice: "See which of EHOS's pods do not run:",
        to_do: ["ehosctl local status"]
      )

  defp release(running), do: Map.put(running, "digest", EhosRelease.image_digest(running))
end
