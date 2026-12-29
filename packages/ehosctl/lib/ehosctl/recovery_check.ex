defmodule Ehosctl.RecoveryCheck do
  @moduledoc """
  Whether the keys that an installation uses are those of its last recovery kit (T-64), as
  `ehosctl install` and `upgrade` ask once they are done: a way out, since it reads the cluster
  (T-20). The implementation is `EhosPlatform.RecoveryCheck`'s; tests mock it. `ehosctl server
  status` gets the same answer from the server, through `EhosPlatform.Server.status/1`.

  `reminder/2` is what the commands that change the state of the server say: a kit holds a copy
  of that state, and no comparison of keys sees that it is old.
  """

  alias Ehosctl.Output
  alias EhosPlatform.RecoveryCheck, as: Platform
  alias EhosPlatform.Report
  alias EhosPlatform.Shell

  @doc "Reads the record of the last kit and the keys, with the options of `EhosPlatform.Install`."
  @callback read(opts :: keyword()) :: Platform.t()

  @holds "A kit holds a copy of the state of the server, which this command can change."

  @impl_module Application.compile_env!(:ehosctl, [__MODULE__, :impl])

  @doc "The implementation the configuration chose."
  @spec current() :: module()
  def current, do: @impl_module

  @doc """
  Warns on stderr when the keys of the installation `name` are not those of the last kit, when no
  kit is recorded, and when the keys were not compared. It says nothing when they are the same,
  and never fails the command. `opts` are `Ehosctl.Install.platform_options/2`'s. Always `:ok`.
  """
  @spec warn(String.t(), keyword()) :: :ok
  def warn(name, opts) do
    for {head, explanation} <- opts |> current().read() |> Platform.warnings(name),
        do: Output.warn(head, explanation)

    :ok
  end

  @doc """
  `result`, what an install gave, after `warn/2` when it succeeded. Called once the installation's
  Lease is free (T-58): the comparison can take a minute, and finding kubectl and Helm with mise has
  no limit, so it must not hold up another run.
  """
  @spec compared(Ehosctl.Command.result(), String.t(), keyword()) :: Ehosctl.Command.result()
  def compared({:ok, _done} = result, name, opts) do
    warn(name, opts)
    result
  end

  def compared(failed, _name, _opts), do: failed

  @doc """
  `result`, what a command that changed the server of the installation `name` gave, with a
  warning to write a new kit when it succeeded. `:copy` when this computer does not own the state:
  a kit from here would hold an old one, so the owner writes it.
  """
  @spec reminded({:ok, Report.t()} | failed, String.t(), :owner | :copy) ::
          {:ok, Report.t()} | failed
        when failed: tuple()
  def reminded(result, name, owns \\ :owner)

  def reminded({:ok, %Report{} = report}, name, owns),
    do: {:ok, %{report | warnings: report.warnings ++ [reminder(name, owns)]}}

  def reminded(failed, _name, _owns), do: failed

  @doc "The warning of `reminded/3`, a head and its explanation."
  @spec reminder(String.t(), :owner | :copy) :: {String.t(), String.t()}
  def reminder(name, owns),
    do:
      {"A recovery kit of the installation #{name} from before this command can be old.",
       advice(name, owns)}

  # A kit needs an EHOS that has the key of second factors, and a person with an earlier one must
  # not upgrade it before OpenBao's key is safe.
  defp advice(name, :owner),
    do:
      @holds <>
        " Keep the old kit while you keep a snapshot of OpenBao or a copy of the governance " <>
        "database from before the new kit. The command that writes a kit needs an open " <>
        "tunnel, and EHOS 0.48.0 or later on the server. If an earlier EHOS runs, first back up " <>
        "OpenBao's key by hand, as the installation guide of EHOS says in \"Backing up and " <>
        "restoring OpenBao\", and then upgrade EHOS. If EHOS runs on the server, write a new " <>
        "kit on the computer that owns the state of the server, and give it to the company that owns the installation:\n  " <>
        "ehosctl server recovery-kit --installation #{Shell.word(name)}"

  defp advice(_name, :copy),
    do:
      @holds <>
        " This computer does not own the state of the " <>
        "server: ask the person who owns it to write a new kit."
end

defmodule Ehosctl.RecoveryCheckImpl do
  @moduledoc "The `Ehosctl.RecoveryCheck` that reads the cluster, through `EhosPlatform.RecoveryCheck`."

  @behaviour Ehosctl.RecoveryCheck

  @impl true
  defdelegate read(opts), to: EhosPlatform.RecoveryCheck
end
