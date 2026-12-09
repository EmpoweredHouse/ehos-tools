defmodule Bench.Claude do
  @moduledoc """
  Claude Code's `claude` program, as a way out, so that the benchmark's tests can say what a
  review or a judge answers, and no test spends a token (T-20).
  """

  @doc """
  Runs `claude` with `args` in the directory `cd`, and answers its standard output.

  Returns `{:error, message}` when it exits with another status than 0, or when it runs longer
  than `timeout_ms`, after which it is stopped. The message names what failed, never the
  arguments, which hold a prompt.
  """
  @callback run(args :: [String.t()], cd :: Path.t(), timeout_ms :: pos_integer()) ::
              {:ok, String.t()} | {:error, String.t()}
end

defmodule Bench.ClaudeImpl do
  @moduledoc false
  @behaviour Bench.Claude

  # A port, not `System.cmd/3`, so that a run past its time is stopped: its process is killed by
  # its id, since closing the port alone would leave `claude` running. Its standard input is the
  # port's, which never ends: `claude -p` waits 3 seconds for it, then goes on with the prompt in
  # its arguments. Its standard error, where that wait is said, stays on the terminal, out of the
  # JSON it prints.
  @impl true
  def run(args, cd, timeout_ms) do
    case System.find_executable("claude") do
      nil -> {:error, "claude is not installed, or not on the PATH"}
      claude -> start(claude, args, cd, timeout_ms)
    end
  end

  defp start(claude, args, cd, timeout_ms) do
    port =
      Port.open({:spawn_executable, claude}, [:binary, :exit_status, cd: cd, args: args])

    {:os_pid, pid} = Port.info(port, :os_pid)
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    collect(port, pid, deadline, [])
  end

  defp collect(port, pid, deadline, output) do
    left = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^port, {:data, data}} -> collect(port, pid, deadline, [output, data])
      {^port, {:exit_status, 0}} -> {:ok, IO.iodata_to_binary(output)}
      {^port, {:exit_status, status}} -> {:error, "claude exited with #{status}"}
    after
      left -> stop(port, pid)
    end
  end

  defp stop(port, pid) do
    System.cmd("kill", ["-TERM", to_string(pid)], stderr_to_stdout: true)
    Port.close(port)
    {:error, "claude ran past its time, and was stopped"}
  end
end
