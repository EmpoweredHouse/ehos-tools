defmodule Ehosctl.PlatformRunner do
  @moduledoc """
  How the platform plane runs the programs `ehos_platform` asks for (T-13): an
  `EhosPlatform.CommandRunner`.

  A program `EhosPlatform.Tools` pins, `tofu`, `helm`, `kubectl`, `age` or `k3d`, runs as the
  binary mise installed for its pin, found with `mise which <program> --tool <backend>@<version>`, by the
  tool's backend named in full (`backend/1`), else by its short name, and then run directly.
  mise is asked from a private, empty directory, `MISE_CEILING_PATHS` stops it there, and
  `MISE_PARANOID` refuses any configuration it was not told to trust, so a `mise.toml` or
  `.tool-versions` where the operator stands, or above it, chooses no binary, sets no variable and
  runs no hook of its own. The tool's process gets no environment from mise at all. A pin not
  installed is a program not found, which `ehosctl doctor` says how to install; nothing is
  downloaded on the way, and no other version runs in its place. Only `install/2` downloads one,
  when a command asks for it, as `ehosctl server export`, `recovery-kit`, `restore-keys`, `import`
  and `backup` do for `age`, and `ehosctl local up` for `k3d`, `kubectl` and `helm` (eh-os D-268).

  Every other program, `ssh` first, is the system's, from the `PATH`.
  """

  @behaviour EhosPlatform.CommandRunner

  alias Ehosctl.OS
  alias Ehosctl.Runner
  alias EhosPlatform.CommandRunnerImpl, as: Machine
  alias EhosPlatform.TmpDir
  alias EhosPlatform.Tools

  # The backend of each pinned tool, named in full, which mise's registry gives for its short name
  # today. A short name lets an older mise choose another backend, for some tools an asdf plugin of
  # another author's with no check of the download; these aqua backends check its checksum.
  @backends %{
    "opentofu" => "aqua:opentofu/opentofu",
    "helm" => "aqua:helm/helm",
    "kubectl" => "aqua:kubernetes/kubernetes/kubectl",
    "age" => "aqua:FiloSottile/age",
    "k3d" => "aqua:k3d-io/k3d"
  }

  @doc """
  The tool mise installs a pin of `EhosPlatform.Tools` as: its backend, named in full, at its
  version, such as `aqua:FiloSottile/age@1.3.2`.
  """
  @spec backend(Tools.t()) :: String.t()
  def backend(%{tool: tool, version: version}), do: "#{Map.fetch!(@backends, tool)}@#{version}"

  @doc """
  The executable `program` runs as: the binary of its pin for a pinned one, found through mise by
  its backend, else by its short name, else the program's own name. The backend comes first: a pin
  installed by its short name may be another author's, from an older mise's registry.
  `opts[:mise]` is mise's path, when the caller has found it; else the one on the `PATH`.
  """
  @spec resolve(String.t(), keyword()) :: {:ok, String.t()} | {:error, :not_found}
  def resolve(program, opts \\ []) do
    case pin(program) do
      nil ->
        {:ok, program}

      tool ->
        pinned(
          tool,
          Keyword.get_lazy(opts, :mise, fn -> OS.current().find_executable("mise") end)
        )
    end
  end

  @doc """
  The pin of `EhosPlatform.Tools` that gives `program`, or `nil` for a program that is the
  system's. `k3d`'s is among them, though `EhosPlatform.Tools.for_program/1` leaves it out: only
  `ehosctl local` runs it, and installs it first (eh-os D-268).

      iex> Ehosctl.PlatformRunner.pin("k3d")
      EhosPlatform.Tools.k3d()

      iex> Ehosctl.PlatformRunner.pin("docker")
      nil
  """
  @spec pin(String.t()) :: Tools.t() | nil
  def pin("k3d"), do: Tools.k3d()
  def pin(program), do: Tools.for_program(program)

  defp pinned(_tool, nil), do: {:error, :not_found}

  defp pinned(%{tool: tool, program: program, version: version} = pin, mise) do
    case which(program, backend(pin), mise) do
      {:ok, path} -> {:ok, path}
      {:error, :not_found} -> which(program, "#{tool}@#{version}", mise)
    end
  end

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

  # mise asks a question (to trust a configuration, to install) only when its stderr is a terminal,
  # since mise 2024.1 at least (`user_attended_stderr` in its `prompt.rs`); `Runner.run/3` gives it
  # a pipe, so mise refuses instead of waiting for an answer nobody gives (ehos-tools#1420).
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
