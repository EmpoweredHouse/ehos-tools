defmodule EhosApp.CommandTest do
  use ExUnit.Case, async: true
  @moduletag :tmp_dir

  test "returns stdout from an installed program", %{tmp_dir: dir} do
    assert {:ok, version} = EhosApp.CommandImpl.run("git", ["--version"], dir)
    assert version =~ "git version"
  end

  test "returns a missing-program error without raising", %{tmp_dir: dir} do
    assert EhosApp.CommandImpl.run("ehos-missing-command-in-test-931", [], dir) ==
             {:error, :not_installed}
  end

  test "returns a bounded failure when the working directory does not exist", %{tmp_dir: dir} do
    assert {:error, {:exit, status}} =
             EhosApp.CommandImpl.run("git", ["--version"], Path.join(dir, "missing"))

    assert status > 0
  end

  test "reports a failed command without its output", %{tmp_dir: dir} do
    assert EhosApp.CommandImpl.run("git", ["rev-parse", "--verify", "missing"], dir) ==
             {:error, {:exit, 128}}
  end

  test "kills a program and the programs it started" do
    port =
      Port.open({:spawn_executable, System.find_executable("sh")}, [
        :binary,
        args: ["-c", "sleep 600 & echo $!; wait"]
      ])

    {:os_pid, shell} = Port.info(port, :os_pid)
    child = receive(do: ({^port, {:data, pid}} -> pid |> String.trim() |> String.to_integer()))

    assert EhosApp.CommandImpl.kill_tree(shell) == :ok
    assert gone?(child)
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
