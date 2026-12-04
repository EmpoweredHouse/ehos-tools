defmodule Ehosctl.PlatformRunner do
  @moduledoc """
  How the platform plane runs the programs `ehos_platform` asks for (T-13): an
  `EhosPlatform.CommandRunner`.

  A program `EhosPlatform.Tools` pins, `tofu`, `helm` or `kubectl`, runs as the binary mise
  installed for its pin, found with `mise which <program> --tool <tool>@<version>` and then run
  directly. mise is asked from a private, empty directory, `MISE_CEILING_PATHS` stops it there, and
  `MISE_PARANOID` refuses any configuration it was not told to trust, so a `mise.toml` or
  `.tool-versions` where the operator stands, or above it, chooses no binary, sets no variable and
  runs no hook of its own. The tool's process gets no environment from mise at all. A pin not
  installed is a program not found, which `ehosctl doctor` says how to install; nothing is
  downloaded on the way, and no other version runs in its place. Only `install/2` downloads one,
  when a command asks for it, as `ehosctl server export` and `import` do for `age`.

  Every other program, `ssh` first, is the system's, from the `PATH`.
  """

  @behaviour EhosPlatform.CommandRunner

  alias Ehosctl.OS
  alias Ehosctl.Runner
  alias EhosPlatform.CommandRunnerImpl, as: Machine
  alias EhosPlatform.TmpDir
  alias EhosPlatform.Tools

  @doc """
  The executable `program` runs as: the binary of its pin for a pinned one, found through mise,
  else the program's own name. `opts[:mise]` is mise's path, when the caller has found it; else
  the one on the `PATH`.
  """
  @spec resolve(String.t(), keyword()) :: {:ok, String.t()} | {:error, :not_found}
  def resolve(program, opts \\ []) do
    case Tools.for_program(program) do
      nil ->
        {:ok, program}

      tool ->
        pinned(
          tool,
          Keyword.get_lazy(opts, :mise, fn -> OS.current().find_executable("mise") end)
        )
    end
  end

  defp pinned(_tool, nil), do: {:error, :not_found}

  defp pinned(%{tool: tool, program: program, version: version}, mise),
    do: which(program, "#{tool}@#{version}", mise)

  @doc """
  The binary of `program` that mise installed for `tool`, such as `age@1.3.2` or
  `aqua:FiloSottile/age@1.3.2`, found from the private directory `resolve/2` asks from, or
  `{:error, :not_found}`.
  """
  @spec which(String.t(), String.t(), Path.t()) :: {:ok, Path.t()} | {:error, :not_found}
  def which(program, tool, mise) do
    case located(program, tool, mise) do
      {:ok, path} -> {:ok, path}
      {:error, _printed} -> {:error, :not_found}
    end
  end

  @doc """
  As `which/3`, with what mise printed when it does not find the binary, for a message that
  shows it.
  """
  @spec located(String.t(), String.t(), Path.t()) :: {:ok, Path.t()} | {:error, String.t()}
  def located(program, tool, mise) do
    case mise_run(mise, ["which", program, "--tool", tool]) do
      {output, 0} -> with {:error, :not_found} <- executable(output), do: {:error, output}
      {output, _status} -> {:error, output}
    end
  end

  @doc """
  Installs `tool`, such as `aqua:FiloSottile/age@1.3.2`, with `mise install --quiet`, asked from
  the private directory `resolve/2` asks from, so that no configuration where the operator stands
  chooses or runs anything. `--quiet` drops mise's advice to `mise use` the tool, which would
  write a pin into the operator's configuration. `{:error, printed}` gives what mise printed.
  """
  @spec install(String.t(), Path.t()) :: :ok | {:error, String.t()}
  def install(tool, mise) do
    case mise_run(mise, ["install", "--quiet", tool]) do
      {_output, 0} -> :ok
      {output, _status} -> {:error, output}
    end
  end

  # sobelow_skip ["CI.System"]
  defp mise_run(mise, args) do
    TmpDir.with_tmp_dir("ehosctl-mise", fn tmp ->
      # The directory as the process sees it, links resolved (macOS's /var is /private/var), so
      # the ceiling mise compares against is the directory it stands in.
      dir = OS.current().physical(tmp)

      env = [
        {"MISE_CEILING_PATHS", dir},
        {"MISE_PARANOID", "1"},
        {"MISE_QUIET", "1"},
        {"MISE_EXEC_AUTO_INSTALL", "false"}
      ]

      Runner.current().run(mise, args, cd: dir, env: env)
    end)
  end

  # The path mise printed, once it is an executable file.
  defp executable(output) do
    path = output |> String.split("\n", trim: true) |> List.last("") |> String.trim()

    if Path.type(path) == :absolute and match?({:ok, %File.Stat{type: :regular}}, File.stat(path)),
      do: {:ok, path},
      else: {:error, :not_found}
  end

  @impl true
  def run(program, args), do: with_resolved(program, &Machine.run(&1, args))

  @impl true
  def run_in(dir, program, args), do: with_resolved(program, &Machine.run_in(dir, &1, args))

  @impl true
  def run_env(program, args, env), do: with_resolved(program, &Machine.run_env(&1, args, env))

  @impl true
  def run_bounded(program, args, timeout),
    do: with_resolved(program, &Machine.run_bounded(&1, args, timeout))

  defp with_resolved(program, run) do
    case resolve(program) do
      {:ok, executable} -> run.(executable)
      {:error, :not_found} -> {:error, :not_found}
    end
  end
end
