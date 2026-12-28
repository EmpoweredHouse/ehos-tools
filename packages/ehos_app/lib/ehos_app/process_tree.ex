defmodule EhosApp.ProcessTree do
  @moduledoc """
  Kills a program and the programs it started, for a caller whose wait for it ran out.

  A program started through a port has no process group of its own, and macOS has no `setsid`,
  so killing its pid leaves its children running. This module finds them by their parents in
  `ps` instead.
  """

  # A tree that still grows after this many readings of `ps`, such as one whose process another
  # user owns and keeps forking, is killed as far as it was read.
  @max_readings 50

  @doc """
  Kills the process `pid` and every process it started, theirs included, with `SIGKILL`.

  Each process is stopped as it is found, so that none starts another between one reading of
  `ps` and the next, and all are killed once a reading finds no new one. A process that left the
  tree before, as a daemon does, is not found. Without `ps`, or with one that does not read
  `-A -o pid= -o ppid=`, `pid` alone is killed.

  A pid that exits after it is found and is given to another process before the kill would kill
  that process: this takes a wrap of the system's pids within the readings, which last well under
  a second. If the caller dies between the stop and the kill, the processes stay stopped.
  Signals through the shell's own `kill`, which every POSIX shell has. Returns `:ok`.
  """
  @spec kill(pos_integer()) :: :ok
  def kill(pid) do
    signal("KILL", stop(pid, System.find_executable("ps")))
  end

  defp stop(pid, ps), do: stop(pid, ps, MapSet.new(), @max_readings)

  defp stop(_pid, _ps, stopped, 0), do: MapSet.to_list(stopped)

  defp stop(pid, ps, stopped, readings) do
    found = MapSet.new([pid | descendants(pid, children(ps))])

    case found |> MapSet.difference(stopped) |> MapSet.to_list() do
      [] ->
        MapSet.to_list(stopped)

      new ->
        signal("STOP", new)
        stop(pid, ps, MapSet.union(stopped, found), readings - 1)
    end
  end

  # Each running process's children, by parent, from `ps`; none when it is not installed or
  # prints what this does not read.
  defp children(nil), do: %{}

  defp children(ps) do
    {output, _status} =
      System.cmd(ps, ["-A", "-o", "pid=", "-o", "ppid="], stderr_to_stdout: true)

    for line <- String.split(output, "\n", trim: true),
        [child, parent] <- [String.split(line)],
        integer?(child) and integer?(parent),
        reduce: %{} do
      acc -> Map.update(acc, parent, [child], &[child | &1])
    end
  end

  defp integer?(text), do: match?({_number, ""}, Integer.parse(text))

  defp descendants(pid, children) do
    for child <- Map.get(children, Integer.to_string(pid), []),
        child = String.to_integer(child),
        found <- [child | descendants(child, children)],
        do: found
  end

  # `kill` signals every process it can, and fails only for those that have already exited.
  defp signal(signal, pids) do
    System.cmd("sh", [
      "-c",
      ~s(kill -s "$0" "$@" 2>/dev/null),
      signal | Enum.map(pids, &Integer.to_string/1)
    ])

    :ok
  end
end
