defmodule Ehosctl.Local.Up do
  @moduledoc """
  `ehosctl local up`: starts a released EHOS on this computer (eh-os D-268).

  Before it changes anything, it checks Docker (`Ehosctl.Local.Docker`), that the name `local` is
  free for it, that mise is there, the release (`Ehosctl.Local.Release`), that ports 443 and
  5111 are free, and that no other Docker network holds a part of the cluster's subnet
  (`Ehosctl.Local.subnet_free/1`); it warns where Docker has less memory, CPUs or disk than EHOS
  needs. Then it lists what it adds to the computer and asks once; `--yes` answers. After a yes,
  it installs k3d, kubectl and Helm with mise (`Ehosctl.Local.Tools`), makes the cluster
  `ehos-local`, and installs the release (`Ehosctl.Local.Installing`).

  On a cluster that exists, it does what `ehosctl local start` does and keeps the release that
  runs. Where no release was ever deployed, as after a first run that stopped halfway, it installs
  the one asked for, and `EhosPlatform.Install.server/1` ends what Helm left pending.

  The link that signs in the administrator, `--email`, is printed only at a terminal, and never
  with `--yes` (`Ehosctl.Local.Invite`).
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Failure
  alias Ehosctl.Local
  alias Ehosctl.Local.Docker
  alias Ehosctl.Local.Installing
  alias Ehosctl.Local.Invite
  alias Ehosctl.Local.Release
  alias Ehosctl.Local.Tools
  alias Ehosctl.Output
  alias EhosPlatform.K3d.Cluster
  alias EhosPlatform.K3d.Definition

  @url Local.url()

  @impl Ehosctl.Command
  def name, do: :up

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Start a released EHOS on this computer."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Start a released EHOS on this computer, in Docker, at https://ehos.localhost. It " <>
          "checks Docker and the ports, lists what it adds and asks once. Then it installs " <>
          "k3d, kubectl and Helm with mise, makes the cluster ehos-local and installs the " <>
          "newest release of EHOS. On a cluster that exists, it starts it and keeps its " <>
          "release. Run it again after it stopped halfway.",
      flags: [
        yes: [
          long: "--yes",
          help:
            "Answer yes to the questions, for a script or an AI agent. The link that signs in " <>
              "the administrator is then not printed: run ehosctl local invite in a terminal."
        ]
      ],
      options: [
        version: [
          long: "--version",
          value_name: "VERSION",
          help: "The release of EHOS to install, such as 0.51.0. By default, the newest."
        ],
        email: [
          long: "--email",
          value_name: "EMAIL",
          help:
            "The email address of the administrator. At a terminal, up prints the link that " <>
              "signs them in."
        ]
      ]
    ]

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    opts = Local.local_opts(opts)

    with {:ok, email} <- email(parsed.options[:email]),
         {:ok, docker} <- Docker.check(opts),
         :ok <- name_free(opts),
         {:ok, mise} <- Tools.mise() do
      parsed
      |> up(Local.presence(opts), {docker, mise, email}, opts)
      |> finished(opts)
    end
  end

  defp email(nil), do: {:ok, nil}
  defp email(email), do: Invite.email(email)

  defp up(parsed, :absent, {docker, mise, email}, opts) do
    with {:ok, wanted} <- Release.find(parsed.options[:version], opts),
         :ok <- Local.ports_free(opts),
         :ok <- Local.subnet_free(opts),
         :ok <- warn_room(docker, opts),
         missing = Tools.missing(mise),
         :ok <- consent(adds(missing, wanted, opts), parsed),
         :ok <- Tools.install(missing, mise),
         :ok <- created(opts),
         {:ok, done} <- Installing.install(wanted, parsed, opts) do
      {:ok, done.text, email, parsed}
    end
  end

  defp up(parsed, :present, {_docker, mise, email}, opts) do
    with :ok <- tools_kept(Tools.missing(mise), mise, parsed),
         do: started_up(parsed, email, opts)
  end

  defp up(_parsed, {:error, _kind, _message} = error, _checked, _opts), do: error

  defp started_up(parsed, email, opts) do
    with :ok <- Local.warn_definition(opts),
         {:ok, started} <- Local.Start.started(opts),
         {:ok, what} <- Local.Start.what_runs(opts),
         {:ok, text} <- on_cluster(what, started, parsed, opts) do
      {:ok, text, email, parsed}
    else
      # The cluster runs now: what was declined after its start is only the install.
      :not_confirmed -> :started_only
      error -> error
    end
  end

  # The release that runs stays; one was never deployed after a run that stopped halfway.
  defp on_cluster(%{running: %{"version" => version}} = what, started, parsed, opts) do
    with {:ok, stopped} <- Local.Start.stopped(what, opts) do
      kept_said(Local.Start.ending(stopped, what), version, parsed.options[:version])
      Local.Start.ended(stopped, what, started, parsed, opts)
    end
  end

  defp on_cluster(what, _started, parsed, opts) do
    with {:ok, wanted} <- Release.find(parsed.options[:version], opts),
         {:ok, running} <- Local.Start.kubernetes(opts),
         :ok <- Release.cluster_fits(running, wanted),
         {:ok, done} <-
           Installing.install(wanted, parsed, Keyword.put(opts, :history, what.history)),
         do: {:ok, done.text}
  end

  # A change that stopped is ended with its own release, which `Local.Start.ended/5` names.
  defp kept_said(%{running: %{"version" => version}}, _deployed, asked)
       when asked in [nil, version],
       do: :ok

  defp kept_said(%{running: %{"version" => version}}, _deployed, asked),
    do:
      Output.warn(
        "An earlier change to EHOS on this computer stopped before it ended, and " <>
          "`ehosctl local up` ends it, with EHOS #{version}.",
        "It does not install #{asked}."
      )

  # One that records no release is refused next.
  defp kept_said(%{running: :unknown}, _deployed, _asked), do: :ok

  defp kept_said(nil, version, asked) when asked in [nil, version], do: :ok

  defp kept_said(nil, version, asked),
    do:
      Output.warn(
        "EHOS #{version} runs on this computer, and `ehosctl local up` keeps it.",
        "It does not install #{asked} over it."
      )

  # A cluster that exists was agreed to; a tool removed since is installed again, after a yes.
  defp tools_kept([], _mise, _parsed), do: :ok

  defp tools_kept(missing, mise, parsed) do
    with :ok <-
           consent(
             ["`ehosctl local up` installs again, with mise: #{named(missing)}."],
             parsed
           ),
         do: Tools.install(missing, mise)
  end

  defp finished({:ok, text, email, parsed}, opts),
    do:
      {:ok, %{text: Output.lines([text, "", notes() | invited(email, parsed, opts)]), json: nil}}

  defp finished(:not_confirmed, _opts), do: unchanged()

  defp finished(:started_only, _opts),
    do:
      {:ok,
       %{
         text:
           Output.outcome(
             :unchanged,
             "The cluster ehos-local runs, and ehosctl installed nothing on it."
           ),
         json: nil
       }}

  defp finished(error, _opts), do: error

  defp unchanged,
    do: {:ok, %{text: Output.outcome(:unchanged, "ehosctl changed nothing."), json: nil}}

  defp notes,
    do:
      Output.lines([
        "EHOS runs until you stop it. After a restart of this computer or of Docker, it waits " <>
          "for `ehosctl local start`.",
        "An ephemeral environment ends at its time, also while EHOS is stopped, and EHOS " <>
          "removes it with its data after the next start.",
        "Real data belongs on a server: `ehosctl local down` deletes everything here."
      ])

  # The link only at a terminal, and never with --yes (eh-os D-268).
  defp invited(email, parsed, opts) do
    if email != nil and parsed.flags[:yes] != true and Invite.terminal?() do
      invitation(email, opts)
    else
      ["", Output.next([Invite.command(email)]), "", in_terminal(email, parsed)]
    end
  end

  defp invitation(email, opts) do
    case Invite.invited(email, opts) do
      {:ok, text} -> ["", text]
      {:error, _kind, message} -> ["", invitation_failed(message, email)]
    end
  end

  defp invitation_failed(message, email),
    do:
      Output.lines([
        Output.outcome(:failed, "ehosctl could not invite #{email}.", failure_text(message)),
        "",
        Output.next([Invite.command(email)])
      ])

  defp failure_text(%Failure{said: said}), do: said
  defp failure_text(message), do: message

  defp in_terminal(email, parsed) do
    why =
      cond do
        parsed.flags[:yes] == true -> "With --yes, ehosctl prints no link."
        email == nil -> "Without --email, ehosctl prints no link."
        true -> "ehosctl prints the link only in a terminal."
      end

    who = if email, do: "", else: " Put the administrator's email address in place of EMAIL."

    "#{why} Run the command in a terminal of your own: whoever opens the link first is the " <>
      "administrator.#{who}"
  end

  # `local` is the EHOS of `ehosctl local` (eh-os D-268): another address, or a server, under the
  # name is refused.
  defp name_free(opts) do
    with {:ok, config} <- Ehosctl.Config.read(Local.config_dir(opts)),
         :ok <- address_free(config.installations[Local.installation()]) do
      Local.server_free(opts)
    end
  end

  defp address_free(%{"url" => url}) when url != @url,
    do:
      {:error, :invalid,
       Failure.new("The name local is taken.",
         reason:
           "ehosctl knows the installation local at #{Ehosctl.Refusal.shown(url)}, and " <>
             "`ehosctl local up` gives that name to the EHOS on this computer. ehosctl changed " <>
             "nothing.",
         advice:
           "End its sign-in and forget it, then run the command again. " <>
             Output.mentioned(
               [
                 "To keep it, sign in to it again under another name first, with ",
                 {:command, "ehosctl login #{EhosPlatform.Shell.word(url)} --installation NAME"},
                 "."
               ],
               "To keep it, sign in to it again under another name first."
             ),
         to_do: ["ehosctl logout --installation local", "ehosctl installations remove local"]
       )}

  defp address_free(_none_or_ours), do: :ok

  defp warn_room(docker, opts) do
    for {head, explanation} <- Docker.room(docker, opts), do: Output.warn(head, explanation)
    :ok
  end

  defp created(opts) do
    case Local.k3d(opts).create(Local.cluster(opts), Local.k3d_options(opts)) do
      {:ok, _created_or_kept} -> :ok
      {:error, message} -> {:error, :failed, Ehosctl.PlatformReport.failure(message)}
    end
  end

  @doc """
  What `up` adds to this computer for `wanted`, a release as `Ehosctl.Local.Release.find/2` gives
  it, with `missing`, the tools mise has not installed, one sentence each, as the person reads them
  before the one question. `opts` as `call/3`'s.
  """
  @spec adds([EhosPlatform.Tools.t()], map(), keyword()) :: [String.t()]
  def adds(missing, wanted, opts) do
    cluster = Local.cluster(opts)

    tools_added(missing) ++
      [
        "The images of k3s #{Definition.k3s()}, and of k3d's load balancer, tools and " <>
          "registry, in Docker.",
        "The k3d cluster ehos-local in Docker: the containers #{Cluster.server(cluster)}, " <>
          "#{Cluster.load_balancer(cluster)} and #{cluster.registry}, the network " <>
          "k3d-ehos-local (#{cluster.subnet}) and a volume of images.",
        "EHOS #{wanted["version"]} at #{Local.url()}, with its databases. It uses about 5 GB of " <>
          "memory while it runs.",
        "Ports 443 and 5111, and one that k3d chooses for the Kubernetes API, on 127.0.0.1 alone.",
        "Its files in #{Local.dir(opts)}: the k3d configuration, the kubeconfig, which only " <>
          "your account reads, and the CA of EHOS.",
        "The installation local in #{Ehosctl.Config.path(Local.config_dir(opts))}. It never " <>
          "becomes the current installation."
      ]
  end

  defp tools_added([]), do: []
  defp tools_added(missing), do: ["The tools #{named(missing)}, installed with mise."]

  defp named(missing), do: Enum.map_join(missing, ", ", &"#{&1.tool} #{&1.version}")

  defp consent(adds, parsed) do
    Output.before_question(
      Output.outcome(
        :warning,
        "This adds to this computer:",
        Output.lines([
          Output.list(adds),
          "",
          "`ehosctl local down` removes the cluster, EHOS and its files. The tools and the " <>
            "images stay. A local EHOS is for trying an application: real data belongs on a " <>
            "server."
        ])
      )
    )

    Ehosctl.Install.confirmed("Add them and start EHOS?", parsed)
  end
end
