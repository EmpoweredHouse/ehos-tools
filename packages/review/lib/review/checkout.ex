defmodule Review.Checkout do
  @moduledoc """
  What `Review.EhOs` asks of another repository's checkout, as a way out, so that its tests can
  say what the checkout holds and what its gate answers (T-20).
  """

  @doc """
  The repository's main working tree, the first one `git worktree list` names, for the working
  tree `dir`: what it has checked out judges every worktree of it. `{:error, message}` when git
  fails or the repository is bare.
  """
  @callback main_worktree(dir :: Path.t()) :: {:ok, Path.t()} | {:error, String.t()}

  @doc """
  The URL of the remote `origin` of the checkout `dir`, or `nil` when it has none.
  """
  @callback origin(dir :: Path.t()) :: String.t() | nil

  @doc """
  Runs eh-os's review gate, `mix ehos.review gate`, in the checkout `main`, with the hook's input
  `json` on its standard input, as eh-os's own hook does. Returns `:ok` when it lets the command
  through (status 0), `:refused` when it refuses it (status 2), and `{:error, reason}` when it
  did not answer in time, could not start, or failed in any other way. Its output is not
  returned: it names commands built from another repository's settings (ehos-tools#848).

  Where asdf or mise starts `mix` through its shims, the gate runs with the Elixir and Erlang
  that `main` pins, not with those of this run.
  """
  @callback gate(main :: Path.t(), json :: String.t()) ::
              :ok | :refused | {:error, :timeout | :not_installed | {:exit, pos_integer()}}

  # The hook has 120 seconds, and lets the command through after them. Before this wait, the gate
  # checks the plugins with two calls to `claude` of up to 20 seconds each: 40 + 60 leaves 20
  # for Mix to start. Raise neither without the other.
  @doc "How long `gate/2` waits for eh-os's gate, in seconds."
  @spec timeout_seconds() :: pos_integer()
  def timeout_seconds, do: 60
end

defmodule Review.CheckoutImpl do
  @moduledoc false
  @behaviour Review.Checkout

  # The hook's input goes in a file only this user reads, never on a command line, which every
  # user of the machine can read; `exec` keeps mix under the timeout, and a failed `cd` exits 3.
  # Mix's own variables are unset, so that ehos-tools' build settings do not reach eh-os's.
  @script ~s(cd "$1" || exit 3; exec mix ehos.review gate < "$2")
  @mix_variables ~w(MIX_ENV MIX_EXS MIX_BUILD_PATH MIX_DEPS_PATH MIX_TARGET)

  @impl true
  def main_worktree(dir) do
    with {:ok, list} <- git(dir, ["worktree", "list", "--porcelain"]) do
      first_worktree(
        Regex.run(~r/\Aworktree (.+)\n(bare$)?/m, list, capture: :all_but_first),
        dir
      )
    end
  end

  defp first_worktree([main], _dir), do: {:ok, main}

  defp first_worktree([main, "bare"], _dir),
    do: {:error, "#{main} is a bare repository, with no working tree to judge"}

  defp first_worktree(nil, dir),
    do: {:error, "`git worktree list` named no main working tree for #{dir}"}

  @impl true
  def origin(dir) do
    case git(dir, ["remote", "get-url", "origin"]) do
      {:ok, url} -> url
      {:error, _message} -> nil
    end
  end

  @impl true
  def gate(main, json),
    do: gate(main, json, Review.Checkout.timeout_seconds() * 1000, System.get_env())

  @doc false
  # The same, waiting `timeout` milliseconds, from a run whose environment is `variables`.
  @spec gate(Path.t(), String.t(), pos_integer(), %{String.t() => String.t()}) ::
          :ok | :refused | {:error, :timeout | :not_installed | {:exit, pos_integer()}}
  def gate(main, json, timeout, variables) do
    case System.find_executable("env") do
      nil -> {:error, :not_installed}
      env -> with_input(json, &run(env, main, &1, timeout, toolchain(variables, installs())))
    end
  end

  @doc false
  # The arguments of `env` that take this run's Elixir and Erlang, installed in `installs`, out
  # of the environment `variables`. The shim that started this run put their directories first in
  # `PATH`, before the shims, so the other checkout's `mix` would be this run's: it would build
  # all of that checkout again with another version than its own, and time out
  # (ehos-tools#1964). `MIX_HOME` and `MIX_ARCHIVES`, which asdf sets inside the Elixir it
  # starts, go too, or the other version would load this one's archives. With no shim left to
  # choose the version, or no `erl` left to run it, nothing changes: the only ones there are may
  # be this run's.
  @spec toolchain(%{String.t() => String.t()}, [Path.t()]) :: [String.t()]
  def toolchain(variables, installs) do
    path =
      variables
      |> Map.get("PATH", "")
      |> String.split(":")
      |> Enum.reject(&(inside?(&1, installs) and toolchain?(&1)))

    if shim?(path) and find(path, "erl") do
      homes = for name <- ~w(MIX_HOME MIX_ARCHIVES), inside?(variables[name], installs), do: name
      Enum.flat_map(homes, &["-u", &1]) ++ ["PATH=" <> Enum.join(path, ":")]
    else
      []
    end
  end

  # Both asdf and mise keep their shims in a directory named `shims`.
  defp shim?(path) do
    case find(path, "mix") do
      nil -> false
      dir -> Path.basename(dir) == "shims"
    end
  end

  # An Elixir installed in `/usr/local` shares it with programs that are not its own.
  defp toolchain?(dir), do: Enum.any?(~w(mix elixir erl), &executable?(Path.join(dir, &1)))

  defp find(path, program), do: Enum.find(path, &executable?(Path.join(&1, program)))

  defp executable?(file) do
    case File.stat(file) do
      {:ok, %File.Stat{type: :regular, mode: mode}} -> Bitwise.band(mode, 0o111) != 0
      _other -> false
    end
  end

  defp inside?(nil, _installs), do: false

  defp inside?(path, installs),
    do: Enum.any?(installs, &(path == &1 or String.starts_with?(path, &1 <> "/")))

  # Where this run's Erlang and Elixir are installed: `lib/elixir` is inside Elixir's.
  defp installs do
    [:code.root_dir(), Path.join(:code.lib_dir(:elixir), "../..")]
    |> Enum.map(&Path.expand/1)
  end

  # The file is made in a directory of its own that only this user can enter, before the file
  # exists, so that no other user can open it in the moment before it is closed to them. The
  # directory's name is random, so that no other user makes it first, and one left by a run that
  # was killed never stops the next.
  defp with_input(json, fun) do
    name = Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)
    dir = Path.join(System.tmp_dir!(), "ehos-tools-review-gate-" <> name)
    File.mkdir!(dir)

    try do
      File.chmod!(dir, 0o700)
      path = Path.join(dir, "input.json")
      File.write!(path, json, [:exclusive])
      fun.(path)
    after
      File.rm_rf(dir)
    end
  end

  defp run(env, main, input, timeout, toolchain) do
    unset = Enum.flat_map(@mix_variables, &["-u", &1])

    port =
      Port.open({:spawn_executable, env}, [
        :binary,
        :exit_status,
        :hide,
        :stderr_to_stdout,
        args: unset ++ toolchain ++ ["sh", "-c", @script, "sh", main, input]
      ])

    deadline = System.monotonic_time(:millisecond) + timeout
    wait(port, deadline)
  end

  # The time left is read before each receive: a message already waiting is taken before `after`,
  # so a gate that keeps writing would otherwise outlast its deadline.
  defp wait(port, deadline),
    do: wait(port, deadline, deadline - System.monotonic_time(:millisecond))

  defp wait(port, _deadline, left) when left <= 0, do: kill(port)

  defp wait(port, deadline, left) do
    receive do
      {^port, {:data, _output}} -> wait(port, deadline)
      {^port, {:exit_status, 0}} -> :ok
      {^port, {:exit_status, 2}} -> :refused
      {^port, {:exit_status, status}} -> {:error, {:exit, status}}
    after
      left -> kill(port)
    end
  end

  # Kills the shell that became mix, and the programs mix started (ehos-tools#1831), unless its
  # exit is already known, since its pid may belong to another process by now; what the port
  # still sends is taken out of the mailbox.
  defp kill(port) do
    receive do
      {^port, {:exit_status, _status}} -> flush(port)
    after
      0 -> kill_running(port)
    end
  end

  defp kill_running(port) do
    with {:os_pid, pid} <- Port.info(port, :os_pid), do: EhosApp.ProcessTree.kill(pid)

    Port.close(port)
    flush(port)
  catch
    :error, :badarg -> flush(port)
  end

  defp flush(port) do
    receive do
      {^port, _message} -> flush(port)
    after
      0 -> {:error, :timeout}
    end
  end

  defp git(dir, args) do
    case System.cmd("git", ["-C", dir | args], stderr_to_stdout: true) do
      {output, 0} -> {:ok, String.trim(output)}
      {_output, status} -> {:error, "`git #{Enum.join(args, " ")}` exited with #{status}"}
    end
  end
end
