defmodule Ehosctl.Age do
  @moduledoc """
  The `age` that `ehosctl server export` and `import` run, at the version `EhosPlatform.Tools`
  pins (T-45). When mise has not installed it, `executable/1` installs it with mise, as
  `ehosctl init` installs the Erlang and Elixir it pins, so that a person who has `ehosctl` and
  mise needs nothing more.
  """

  alias Ehosctl.Failure
  alias Ehosctl.Output
  alias Ehosctl.PlatformRunner
  alias EhosPlatform.Tools

  @doc """
  The path of the pinned `age`, installed with mise first when it is not there. `purpose` ends
  the sentence of a failure: "ehosctl needs age 1.3.2, through mise, to `purpose`."
  """
  @spec executable(String.t()) :: {:ok, Path.t()} | {:error, :failed, Failure.message()}
  def executable(purpose) do
    case PlatformRunner.resolve("age") do
      {:ok, age} -> {:ok, age}
      {:error, :not_found} -> installed(Ehosctl.OS.current().find_executable("mise"), purpose)
    end
  end

  defp installed(nil, purpose) do
    %{version: version} = Tools.age()

    {:error, :failed,
     Failure.new("ehosctl needs age #{version}, through mise, to #{purpose}.",
       reason: "ehosctl cannot find mise, which installs it.",
       advice:
         "Install mise, then run the command again: https://mise.jdx.dev/installing-mise.html"
     )}
  end

  defp installed(mise, purpose) do
    %{version: version} = age = Tools.age()
    Output.progress("Installing age #{version} with mise")

    with :ok <- mise_installed(PlatformRunner.install(age, mise), purpose),
         do: found(PlatformRunner.resolve("age", mise: mise), purpose)
  end

  # What to do is the person's own choice: mise's variable that turns its check of the download
  # off is not suggested (ehos-tools#1409).
  defp mise_installed(:ok, _purpose), do: :ok

  defp mise_installed({:error, printed}, purpose) do
    %{version: version} = Tools.age()

    {:error, :failed,
     Failure.new("ehosctl needs age #{version}, through mise, to #{purpose}.",
       reason: "mise could not install it.",
       tool_output: [{"mise", printed}],
       advice:
         "Read what mise printed. If it could not reach a server, try again from another " <>
           "network. If mise is old, update it. Then run the command again."
     )}
  end

  defp found({:ok, age}, _purpose), do: {:ok, age}

  defp found({:error, :not_found}, purpose) do
    %{tool: tool, version: version} = Tools.age()

    {:error, :failed,
     Failure.new("ehosctl needs age #{version}, through mise, to #{purpose}.",
       reason: "mise installed it, but `mise which` does not find it.",
       advice: "Check it with this command, then run the command again:",
       to_do: ["mise which age --tool #{tool}@#{version}"]
     )}
  end
end
