defmodule Ehosctl.Local.Upgrade do
  @moduledoc """
  `ehosctl local upgrade`: moves the EHOS on this computer to a later release, `--to` or the
  newest, with its data (eh-os D-268), through `EhosPlatform.Install.server/1`, the path of a
  server, under the installation's Lease (`Ehosctl.Local.Installing`).

  Before anything changes, it refuses:

    * an earlier release than the one that runs, or than that of a later move that stopped
      before it ended: migrations do not run backwards;
    * a release that names no oldest Kubernetes, or one that needs a newer Kubernetes than the k3s
      this `ehosctl` pins, which says to update `ehosctl` (`Ehosctl.Local.Release`);
    * a cluster whose Kubernetes is older than the release names, which says to make the cluster
      again with `down` and `up`, since k3d cannot move a cluster to another Kubernetes.

  It warns about a cluster made with an older definition than this `ehosctl`'s, and refuses
  nothing for it. The release that runs already changes nothing. An upgrade that stopped is
  ended by the install of its release or a later one, with a rollback to the revision Helm left,
  never to an older one.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Failure
  alias Ehosctl.Local
  alias Ehosctl.Local.Installing
  alias Ehosctl.Local.Release
  alias Ehosctl.Local.Start
  alias Ehosctl.Output

  @impl Ehosctl.Command
  def name, do: :upgrade

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Move the EHOS on this computer to a later release."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Move the EHOS on this computer to a later release, the newest by default. The data " <>
          "stays. An earlier release is refused, since migrations do not run backwards, and so " <>
          "is a release that needs a newer Kubernetes than the cluster has.",
      flags: [
        yes: [
          long: "--yes",
          help: "Answer yes to the questions, for a script or an AI agent."
        ]
      ],
      options: [
        to: [
          long: "--to",
          value_name: "VERSION",
          help: "The release of EHOS to move to, such as 0.52.0. By default, the newest."
        ]
      ]
    ]

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    opts = Local.local_opts(opts)

    with {:ok, _docker} <- Local.Docker.check(opts),
         :ok <- Local.server_free(opts),
         :ok <- Local.present(opts),
         :ok <- Local.warn_definition(opts),
         {:ok, what} <- Start.what_runs(opts),
         {:ok, running} <- running(what.running),
         {:ok, stopped} <- Start.stopped(what.last, opts),
         {:ok, from, stopped} <- from(running, stopped),
         {:ok, wanted} <- Release.find(parsed.options[:to], opts),
         {:ok, move} <- move(from, wanted, stopped),
         {:ok, nodes} <- Start.kubernetes(opts),
         :ok <- Release.cluster_fits(nodes, wanted) do
      upgrade(
        move,
        from,
        wanted,
        parsed,
        Keyword.put(opts, :before_install, fn -> current(wanted, opts) end)
      )
    end
  end

  # Read again once the Lease is held: another command may have moved EHOS to a later release
  # since this one decided, and migrations do not run backwards.
  defp current(wanted, opts) do
    with {:ok, what} <- Start.what_runs(opts),
         {:ok, running} <- running(what.running),
         do: later_since(Start.older?(wanted, running), running, wanted)
  end

  defp later_since(false, _running, _wanted), do: :ok

  defp later_since(true, running, wanted),
    do:
      {:error, :invalid,
       Failure.new(
         "Another command moved the EHOS on this computer to #{running["version"]} since this " <>
           "one read it, and #{wanted["version"]} is an earlier release.",
         reason:
           "Migrations do not run backwards: the older code would meet the database that the " <>
             "newer one left. ehosctl changed nothing.",
         advice: "Move it to #{running["version"]} or a later release:",
         to_do: ["ehosctl local upgrade"]
       )}

  defp running(%{"version" => _version} = running), do: {:ok, running}

  defp running(_none_or_unknown),
    do:
      {:error, :failed,
       Failure.new("No release of EHOS runs on the cluster ehos-local.",
         advice: "Install one: `ehosctl local up` ends what a run that stopped halfway left.",
         to_do: ["ehosctl local up"]
       )}

  # The database may be at the release of a move that stopped, when that release is the later
  # one: a rollback by hand to an older release that stopped left it at the deployed one.
  defp from(running, nil), do: {:ok, running, :none}

  defp from(running, %{running: %{"version" => _version} = stopped}) do
    if Start.older?(stopped, running), do: {:ok, running, :behind}, else: {:ok, stopped, :from}
  end

  defp from(_running, stopped), do: {:error, :failed, Start.no_release(stopped)}

  @doc """
  What moving from `from` to `wanted` is. `stopped` says whether a move stopped before it ended:
  `:none`; `:from`, where `from` is that move's release; or `:behind`, where it is older than
  `from`, the release that runs. The answer is `:later`, `:same` when `wanted` runs already, or
  `:finish` when a move stopped and `wanted` is `from` or a later release, which the install
  ends. An earlier release is refused.
  """
  @spec move(%{String.t() => term()}, %{String.t() => term()}, :none | :from | :behind) ::
          {:ok, :later | :same | :finish} | {:error, :invalid, Failure.message()}
  def move(%{"version" => from}, %{"version" => to}, stopped) do
    case {Version.parse(from), Version.parse(to)} do
      {{:ok, running}, {:ok, wanted}} ->
        compared(Version.compare(wanted, running), stopped, from, to)

      _unread ->
        {:error, :invalid, unread(from)}
    end
  end

  defp compared(:lt, stopped, from, to),
    do: {:error, :invalid, earlier(stopped == :from, from, to)}

  defp compared(:gt, :none, _from, _to), do: {:ok, :later}
  defp compared(:eq, :none, _from, _to), do: {:ok, :same}
  defp compared(_eq_or_gt, _stopped, _from, _to), do: {:ok, :finish}

  defp unread(from),
    do:
      Failure.new(
        "EHOS on this computer records #{Ehosctl.Refusal.shown(from)} as its release, which " <>
          "is no version. ehosctl changed nothing."
      )

  defp earlier(stopped?, from, to),
    do:
      Failure.new(earlier_head(stopped?, from, to),
        reason:
          "Migrations do not run backwards: the older code would meet the database that the " <>
            "newer one left. ehosctl changed nothing.",
        advice:
          "Move to #{from} or a later release. To start again from #{to}, with no data, make " <>
            "EHOS on this computer again:",
        to_do: ["ehosctl local down", "ehosctl local up --version #{to}"]
      )

  defp earlier_head(false, from, to),
    do: "EHOS #{from} runs on this computer, and #{to} is an earlier release."

  defp earlier_head(true, from, to),
    do:
      "A move of the EHOS on this computer to #{from} stopped before it ended, and #{to} is " <>
        "an earlier release."

  defp upgrade(:same, running, _wanted, _parsed, _opts),
    do:
      {:ok,
       %{
         text:
           Output.outcome(
             :unchanged,
             "EHOS #{running["version"]} runs on this computer already. ehosctl changed nothing."
           ),
         json: nil
       }}

  defp upgrade(move, running, wanted, parsed, opts) do
    Output.before_question(
      Output.outcome(
        :warning,
        question_head(move, running, wanted),
        "Its data stays. A migration of its databases cannot be undone: EHOS cannot go back to " <>
          "#{back_to(move, running)} afterwards."
      )
    )

    with :ok <- Ehosctl.Install.confirmed("Move EHOS?", parsed),
         {:ok, done} <- Installing.install(wanted, parsed, opts) do
      {:ok, %{text: done.text, json: nil}}
    else
      :not_confirmed ->
        {:ok, %{text: Output.outcome(:unchanged, "ehosctl changed nothing."), json: nil}}

      error ->
        error
    end
  end

  defp back_to(:later, running), do: running["version"]
  defp back_to(:finish, _running), do: "an earlier release"

  defp question_head(:later, running, wanted),
    do: "This moves the EHOS on this computer from #{running["version"]} to #{wanted["version"]}."

  defp question_head(:finish, _running, wanted),
    do:
      "An earlier move of the EHOS on this computer stopped before it ended. This ends it, " <>
        "with EHOS #{wanted["version"]}."
end
