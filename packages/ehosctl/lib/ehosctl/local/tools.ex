defmodule Ehosctl.Local.Tools do
  @moduledoc """
  The programs `ehosctl local` runs at the versions `ehos_platform` pins: k3d, kubectl and Helm
  (eh-os D-268). `ehosctl local up` installs the ones mise has not installed, after the person's
  yes, as `ehosctl` installs age (T-45): from their aqua backends, named in full
  (`Ehosctl.PlatformRunner.backend/1`), from a private directory where no configuration of the
  person's chooses anything. It installs neither Docker nor mise: it says how, and stops.
  """

  alias Ehosctl.Failure
  alias Ehosctl.Output
  alias Ehosctl.PlatformRunner
  alias EhosPlatform.Tools

  @doc "The pins `ehosctl local` runs: k3d, kubectl and Helm."
  @spec pins() :: [Tools.t()]
  def pins, do: [Tools.k3d() | Enum.filter(Tools.all(), &(&1.program in ["kubectl", "helm"]))]

  @doc "The path of mise, or the refusal that says how to install it, before anything changes."
  @spec mise() :: {:ok, Path.t()} | {:error, :failed, Failure.message()}
  def mise do
    case Ehosctl.OS.current().find_executable("mise") do
      nil ->
        {:error, :failed,
         Failure.new("ehosctl cannot find mise. ehosctl changed nothing.",
           reason:
             "`ehosctl local` installs k3d, kubectl and Helm with mise, at the versions EHOS is " <>
               "tested with.",
           advice:
             "Install mise, then run the command again: https://mise.jdx.dev/installing-mise.html"
         )}

      mise ->
        {:ok, mise}
    end
  end

  @doc "The pins of `pins/0` that mise has not installed, which `install/2` installs."
  @spec missing(Path.t()) :: [Tools.t()]
  def missing(mise),
    do: Enum.reject(pins(), &match?({:ok, _path}, PlatformRunner.resolve(&1.program, mise: mise)))

  @doc "Whether mise has installed the pinned k3d, without which there is no cluster of `ehosctl`'s."
  @spec k3d?(Path.t()) :: boolean()
  def k3d?(mise), do: match?({:ok, _path}, PlatformRunner.resolve("k3d", mise: mise))

  @doc """
  Installs `missing` with mise, one at a time, each by its backend, and checks that mise finds
  it after.
  """
  @spec install([Tools.t()], Path.t()) :: :ok | {:error, :failed, Failure.message()}
  def install(missing, mise) do
    Enum.reduce_while(missing, :ok, fn pin, :ok ->
      case installed(pin, mise) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp installed(pin, mise) do
    Output.progress("Installing #{pin.tool} #{pin.version} with mise")
    backend = PlatformRunner.backend(pin)

    with :ok <- mise_installed(PlatformRunner.install(backend, mise), pin),
         do: found(PlatformRunner.located(pin.program, backend, mise), pin, backend)
  end

  # What to do is the person's own choice: mise's variable that turns its check of the download
  # off is not suggested (ehos-tools#1409).
  defp mise_installed(:ok, _pin), do: :ok

  defp mise_installed({:error, printed}, pin),
    do:
      {:error, :failed,
       Failure.new("mise could not install #{pin.tool} #{pin.version}.",
         tool_output: [{"mise", printed}],
         advice:
           "Read what mise printed. If it could not reach a server, try again from another " <>
             "network. If mise is old, update it. Then run the command again."
       )}

  defp found({:ok, _path}, _pin, _backend), do: :ok

  defp found({:error, printed}, pin, backend),
    do:
      {:error, :failed,
       Failure.new(
         "mise installed #{pin.tool} #{pin.version}, but `mise which` does not find it.",
         tool_output: [{"mise", printed}],
         advice: "Check it with this command, then run the command again:",
         to_do: ["mise which #{pin.program} --tool #{backend}"]
       )}
end
