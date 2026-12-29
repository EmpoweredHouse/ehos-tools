defmodule EhosApp.ProcessTreeTest do
  use ExUnit.Case, async: true

  test "kills a program and the programs it started" do
    port =
      Port.open({:spawn_executable, System.find_executable("sh")}, [
        :binary,
        # A shell that starts a shell that starts a `sleep`, and says the `sleep`'s pid.
        args: ["-c", "sh -c 'sleep 600 & echo $!; wait' & wait"]
      ])

    {:os_pid, shell} = Port.info(port, :os_pid)
    sleep = receive(do: ({^port, {:data, pid}} -> pid |> String.trim() |> String.to_integer()))

    assert EhosApp.ProcessTree.kill(shell) == :ok
    assert gone?(sleep)
    assert gone?(shell)
  end

  # Whether the process `pid` has exited, within a second: a killed child is an orphan until the
  # system reaps it.
  defp gone?(pid, tries \\ 20)
  defp gone?(pid, 0), do: not running?(pid)

  defp gone?(pid, tries) do
    if running?(pid) do
      Process.sleep(50)
      gone?(pid, tries - 1)
    else
      true
    end
  end

  defp running?(pid),
    do: match?({_, 0}, System.cmd("kill", ["-0", "#{pid}"], stderr_to_stdout: true))
end
