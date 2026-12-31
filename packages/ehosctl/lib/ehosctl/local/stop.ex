defmodule Ehosctl.Local.Stop do
  @moduledoc """
  `ehosctl local stop`: stops the cluster `ehos-local`, which gives its memory back. The data
  stays, and `ehosctl local start` starts it again (eh-os D-268).
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Local
  alias Ehosctl.Output

  @impl Ehosctl.Command
  def name, do: :stop

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Stop the EHOS on this computer, and keep its data."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Stop the cluster ehos-local, which gives its memory back. The data stays: " <>
          "ehosctl local start starts it again."
    ]

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], _parsed, opts) do
    opts = Local.local_opts(opts)

    with {:ok, _docker} <- Local.Docker.check(opts) do
      opts |> Local.presence() |> stopped(opts)
    end
  end

  defp stopped(:absent, _opts),
    do:
      {:ok, %{text: Output.outcome(:unchanged, "There is no EHOS on this computer."), json: nil}}

  defp stopped(:present, opts) do
    case Local.k3d(opts).stop(Local.cluster(opts), Local.k3d_options(opts)) do
      {:ok, _stopped_or_absent} -> {:ok, %{text: text(), json: nil}}
      {:error, message} -> {:error, :failed, Ehosctl.PlatformReport.failure(message)}
    end
  end

  defp stopped({:error, _kind, _message} = error, _opts), do: error

  defp text,
    do:
      Output.lines([
        Output.outcome(
          :done,
          "EHOS on this computer is stopped. Its data stays.",
          "An ephemeral environment ends at its time, also while EHOS is stopped, and EHOS " <>
            "removes it with its data after the next start."
        ),
        "",
        Output.next(["ehosctl local start"])
      ])
end
