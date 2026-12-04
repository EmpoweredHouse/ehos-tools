defmodule Ehosctl.Age do
  @moduledoc """
  The `age` that `ehosctl server export` and `import` run, at the version `EhosPlatform.Tools`
  pins (T-45). When mise has not installed it, `executable/1` installs it with mise, as
  `ehosctl init` installs the Erlang and Elixir it pins, so that a person who has `ehosctl` and
  mise needs nothing more.

  It installs age from its aqua backend, named in full: mise checks that backend's download
  against the attestations of age's release, and the name `age` alone could let an older mise
  choose a plugin of another author's instead. An `age@1.3.2` that the person installed
  themselves is used too.
  """

  alias Ehosctl.Failure
  alias Ehosctl.Output
  alias Ehosctl.PlatformRunner
  alias EhosPlatform.Tools

  @backend "aqua:FiloSottile/age"

  @doc "The tool that `executable/1` gives mise to install: age's aqua backend, at its pin."
  @spec tool() :: String.t()
  def tool, do: "#{@backend}@#{Tools.age().version}"

  @doc """
  The path of the pinned `age` that `mise`, the path of mise or `nil`, installed, by its name or
  by its backend, or `{:error, :not_found}`. It installs nothing.
  """
  @spec find(Path.t() | nil) :: {:ok, Path.t()} | {:error, :not_found}
  def find(nil), do: {:error, :not_found}

  def find(mise) do
    case PlatformRunner.resolve("age", mise: mise) do
      {:ok, age} -> {:ok, age}
      {:error, :not_found} -> PlatformRunner.which("age", tool(), mise)
    end
  end

  @doc """
  The path of the pinned `age`, installed with mise first when it is not there. `purpose` ends
  the sentence of a failure: "ehosctl needs age 1.3.2, through mise, to `purpose`."
  """
  @spec executable(String.t()) :: {:ok, Path.t()} | {:error, :failed, Failure.message()}
  def executable(purpose) do
    mise = Ehosctl.OS.current().find_executable("mise")

    case find(mise) do
      {:ok, age} -> {:ok, age}
      {:error, :not_found} -> installed(mise, purpose)
    end
  end

  defp installed(nil, purpose),
    do:
      {:error, :failed,
       Failure.new(needs(purpose),
         reason: "ehosctl cannot find mise, which installs it.",
         advice:
           "Install mise, then run the command again: https://mise.jdx.dev/installing-mise.html"
       )}

  defp installed(mise, purpose) do
    Output.progress("Installing age #{Tools.age().version} with mise")

    # The age just installed, by its backend: an `age@1.3.2` that appeared meanwhile is not it.
    with :ok <- mise_installed(PlatformRunner.install(tool(), mise), purpose),
         do: found(PlatformRunner.located("age", tool(), mise), purpose)
  end

  # What to do is the person's own choice: mise's variable that turns its check of the download
  # off is not suggested (ehos-tools#1409).
  defp mise_installed(:ok, _purpose), do: :ok

  defp mise_installed({:error, printed}, purpose),
    do:
      {:error, :failed,
       Failure.new(needs(purpose),
         reason: "mise could not install it.",
         tool_output: [{"mise", printed}],
         advice:
           "Read what mise printed. If it could not reach a server, try again from another " <>
             "network. If mise is old, update it. Then run the command again."
       )}

  defp found({:ok, age}, _purpose), do: {:ok, age}

  defp found({:error, printed}, purpose),
    do:
      {:error, :failed,
       Failure.new(needs(purpose),
         reason: "mise installed it, but `mise which` does not find it.",
         tool_output: [{"mise", printed}],
         advice: "Check it with this command, then run the command again:",
         to_do: ["mise which age --tool #{tool()}"]
       )}

  defp needs(purpose),
    do: "ehosctl needs age #{Tools.age().version}, through mise, to #{purpose}."
end
