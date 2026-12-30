defmodule Ehosctl.Local.Upgrade do
  @moduledoc """
  `ehosctl local upgrade`: moves the EHOS on this computer to a later release, `--to` or the
  newest, with its data (eh-os D-268), through `EhosPlatform.Install.server/1`, the path of a
  server, under the installation's Lease (`Ehosctl.Local.Installing`).

  Before anything changes, it refuses:

    * an earlier release than the one that runs: migrations do not run backwards;
    * a release that names no oldest Kubernetes, or one that needs a newer Kubernetes than the k3s
      this `ehosctl` pins, which says to update `ehosctl` (`Ehosctl.Local.Release`);
    * a cluster whose Kubernetes is older than the release names, which says to make the cluster
      again with `down` and `up`, since k3d cannot move a cluster to another Kubernetes.

  It warns about a cluster made with an older definition than this `ehosctl`'s, and refuses
  nothing for it. The release that runs already changes nothing. An upgrade that stopped is
  ended by the install, with a rollback to the revision Helm left, never to an older one.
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
         :ok <- present(Local.presence(opts)),
         :ok <- Local.warn_definition(opts),
         {:ok, what} <- Start.what_runs(opts),
         {:ok, running} <- running(what.running),
         {:ok, wanted} <- Release.find(parsed.options[:to], opts),
         {:ok, move} <- move(running, wanted, what.last),
         {:ok, nodes} <- Start.kubernetes(opts),
         :ok <- Release.cluster_fits(nodes, wanted) do
      upgrade(move, running, wanted, parsed, opts)
    end
  end

  defp present(:present), do: :ok
  defp present({:error, _kind, _message} = error), do: error

  defp present(:absent),
    do:
      {:error, :failed,
       Failure.new("There is no EHOS on this computer.",
         advice: "Start one with:",
         to_do: ["ehosctl local up"]
       )}

  defp running(%{"version" => _version} = running), do: {:ok, running}

  defp running(_none_or_unknown),
    do:
      {:error, :failed,
       Failure.new("No release of EHOS runs on the cluster ehos-local.",
         advice: "Install one: `ehosctl local up` ends what a run that stopped halfway left.",
         to_do: ["ehosctl local up"]
       )}

  @doc """
  What moving from `running`, the release that runs, to `wanted` is: `:later`, `:same` when it
  runs already and no change since stopped, `:finish` when it runs and a later change stopped,
  which the install ends; or the refusal of an earlier release. `last` is Helm's last revision
  when it is not the one that runs (`EhosPlatform.Install.what_runs/1`).
  """
  @spec move(%{String.t() => term()}, %{String.t() => term()}, map() | nil) ::
          {:ok, :later | :same | :finish} | {:error, :invalid, Failure.message()}
  def move(%{"version" => from}, %{"version" => to}, last) do
    case {Version.parse(from), Version.parse(to)} do
      {{:ok, running}, {:ok, wanted}} ->
        compared(Version.compare(wanted, running), last, from, to)

      _unread ->
        {:error, :invalid, unread(from)}
    end
  end

  defp compared(:gt, _last, _from, _to), do: {:ok, :later}
  defp compared(:eq, last, _from, _to), do: {:ok, if(stopped?(last), do: :finish, else: :same)}
  defp compared(:lt, _last, from, to), do: {:error, :invalid, earlier(from, to)}

  defp unread(from),
    do:
      Failure.new(
        "EHOS on this computer records #{Ehosctl.Refusal.shown(from)} as its release, which " <>
          "is no version. ehosctl changed nothing."
      )

  defp stopped?(%{status: status}), do: status in Start.stopped_statuses()
  defp stopped?(_none), do: false

  defp earlier(from, to),
    do:
      Failure.new("EHOS #{from} runs on this computer, and #{to} is an earlier release.",
        reason:
          "Migrations do not run backwards: the older code would meet the database that the " <>
            "newer one left. ehosctl changed nothing.",
        advice:
          "Move to #{from} or a later release. To start again from #{to}, with no data, make " <>
            "EHOS on this computer again:",
        to_do: ["ehosctl local down", "ehosctl local up --version #{to}"]
      )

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
          "#{running["version"]} afterwards."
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

  defp question_head(:later, running, wanted),
    do: "This moves the EHOS on this computer from #{running["version"]} to #{wanted["version"]}."

  defp question_head(:finish, _running, wanted),
    do:
      "An earlier move of the EHOS on this computer stopped before it ended. This ends it, " <>
        "with EHOS #{wanted["version"]}."
end
