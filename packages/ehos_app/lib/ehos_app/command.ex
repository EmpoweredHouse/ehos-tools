defmodule EhosApp.Command do
  @moduledoc "A bounded external command, replaceable through a caller's `:command` option."

  @doc "Runs a program in a directory; returns stdout or a bounded failure without its output."
  @callback run(String.t(), [String.t()], Path.t()) ::
              {:ok, String.t()} | {:error, :not_installed | :timeout | {:exit, pos_integer()}}
end

defmodule EhosApp.CommandImpl do
  @moduledoc "Runs installed command-line tools through a bounded port, without collecting stderr."

  @behaviour EhosApp.Command

  # Bound a stalled CLI call and terminate its OS processes, preserving the review hook's
  # existing timeout guarantee (ehos-tools#849).
  @timeout 20_000

  @impl true
  def run(program, args, dir) do
    case System.find_executable(program) do
      nil -> {:error, :not_installed}
      executable -> run_program(executable, args, dir)
    end
  rescue
    _error in [ArgumentError, ErlangError] -> {:error, {:exit, 1}}
  end

  # Standard error can contain credentials and is not part of the returned answer.
  defp run_program(executable, args, dir) do
    port =
      Port.open({:spawn_executable, executable}, [
        :binary,
        :exit_status,
        :hide,
        args: args,
        cd: dir
      ])

    gather(port, [], System.monotonic_time(:millisecond) + @timeout)
  end

  # The time left is read before each receive: a message already waiting is taken before `after`,
  # so a program that keeps writing would otherwise outlast its deadline.
  defp gather(port, output, deadline),
    do: gather(port, output, deadline, deadline - System.monotonic_time(:millisecond))

  defp gather(port, _output, _deadline, left) when left <= 0, do: kill(port)

  defp gather(port, output, deadline, left) do
    receive do
      {^port, {:data, data}} -> gather(port, [output | data], deadline)
      {^port, {:exit_status, 0}} -> {:ok, IO.iodata_to_binary(output)}
      {^port, {:exit_status, status}} -> {:error, {:exit, status}}
    after
      left -> kill(port)
    end
  end

  # Kills the program the port started and the programs it started in turn. A program whose exit
  # is already known is not killed, since its pid may belong to another process by now. What the
  # port still sends once it is closed is taken out of the caller's mailbox.
  defp kill(port) do
    receive do
      {^port, {:exit_status, _status}} -> flush(port)
    after
      0 -> kill_running(port)
    end
  end

  defp kill_running(port) do
    with {:os_pid, pid} <- Port.info(port, :os_pid), do: kill_tree(pid)
    close(port)
  end

  @doc """
  Kills the process `pid` and every process it started, theirs included, with `SIGKILL`.

  A port's program has no process group of its own, and macOS has no `setsid`, so the processes
  are found by their parents in `ps`. Each is stopped as it is found, so that none starts another
  between one reading of `ps` and the next, and all are killed once a reading finds no new one.
  A process that left the tree before, as a daemon does, is not found. Returns `:ok`, also when
  `ps` or `kill` is not installed.
  """
  @spec kill_tree(pos_integer()) :: :ok
  def kill_tree(pid) do
    with ps when is_binary(ps) <- System.find_executable("ps"),
         kill when is_binary(kill) <- System.find_executable("kill") do
      stopped = stop_tree(pid, ps, kill, MapSet.new())
      signal(kill, "KILL", stopped)
    end

    :ok
  end

  defp stop_tree(pid, ps, kill, stopped) do
    found = MapSet.new([pid | descendants(pid, children(ps))])

    case MapSet.difference(found, stopped) |> MapSet.to_list() do
      [] ->
        stopped

      new ->
        signal(kill, "STOP", new)
        stop_tree(pid, ps, kill, MapSet.union(stopped, MapSet.new(new)))
    end
  end

  # Each running process's children, by parent, from `ps`.
  defp children(ps) do
    {output, _status} = System.cmd(ps, ["-A", "-o", "pid=", "-o", "ppid="])

    for line <- String.split(output, "\n", trim: true),
        [child, parent] <- [String.split(line)],
        reduce: %{} do
      acc -> Map.update(acc, parent, [child], &[child | &1])
    end
  end

  defp descendants(pid, children) do
    for child <- Map.get(children, Integer.to_string(pid), []),
        child = String.to_integer(child),
        found <- [child | descendants(child, children)],
        do: found
  end

  # `kill` signals every process it can, and fails only for those that have already exited.
  defp signal(_kill, _signal, []), do: :ok

  defp signal(kill, signal, pids) do
    System.cmd(kill, ["-#{signal}" | Enum.map(Enum.to_list(pids), &Integer.to_string/1)],
      stderr_to_stdout: true
    )

    :ok
  end

  defp close(port) do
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
end
