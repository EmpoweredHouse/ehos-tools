defmodule EhosPlatform.CommandRunnerTest do
  use ExUnit.Case, async: true

  import Hammox

  alias EhosPlatform.ClockMock
  alias EhosPlatform.CommandRunner
  alias EhosPlatform.CommandRunnerImpl, as: Runner
  alias EhosPlatform.CommandRunnerMock

  setup :verify_on_exit!

  describe "run_bounded/3" do
    test "returns what a program printed and its status when it ends in time" do
      assert Runner.run_bounded("sh", ["-c", "echo out; echo err >&2; exit 3"], 5_000) ==
               {"out\nerr\n", 3}
    end

    # eh-os#291: a command that would wait for ever is killed, and nothing of it is left running.
    @tag :tmp_dir
    test "kills a program that runs past its time", %{tmp_dir: dir} do
      pid_file = Path.join(dir, "pid")
      started = System.monotonic_time(:millisecond)

      assert Runner.run_bounded("sh", ["-c", "echo $$ > #{pid_file}; exec sleep 30"], 300) ==
               {:error, :timeout}

      assert System.monotonic_time(:millisecond) - started < 5_000
      assert gone_within?(String.trim(File.read!(pid_file)), 50)
    end

    test "says when the program is not installed" do
      assert Runner.run_bounded("no-such-program-ehos", [], 1_000) == {:error, :not_found}
    end
  end

  describe "run_until/4" do
    test "stops the program at the first of the deadline and the most it can take" do
      stub(ClockMock, :utc_now, fn -> ~U[2026-12-28 10:00:00Z] end)
      in_30_s = [deadline: ~U[2026-12-28 10:00:30Z], clock: ClockMock]

      for {opts, limit} <- [
            {[at_most: 60_000], 60_000},
            {in_30_s, 30_000},
            {[{:at_most, 60_000} | in_30_s], 30_000},
            {[{:at_most, 10_000} | in_30_s], 10_000}
          ] do
        expect(CommandRunnerMock, :run_bounded, fn "helm", ["list"], ^limit -> {"[]", 0} end)
        assert CommandRunner.run_until(CommandRunnerMock, "helm", ["list"], opts) == {"[]", 0}
      end
    end

    test "runs the program with no limit when given none" do
      expect(CommandRunnerMock, :run, fn "helm", ["upgrade"] -> {"", 0} end)
      assert CommandRunner.run_until(CommandRunnerMock, "helm", ["upgrade"], []) == {"", 0}
    end

    test "runs nothing past the deadline" do
      expect(ClockMock, :utc_now, fn -> ~U[2026-12-28 10:00:30Z] end)
      opts = [at_most: 60_000, deadline: ~U[2026-12-28 10:00:30Z], clock: ClockMock]

      assert CommandRunner.run_until(CommandRunnerMock, "helm", ["list"], opts) ==
               {:error, :timeout}
    end
  end

  # Gone once the VM has reaped it, which may take a moment after the kill: asked `tries` times,
  # 20 ms apart.
  defp gone_within?(_pid, 0), do: false

  defp gone_within?(pid, tries) do
    if gone?(pid) do
      true
    else
      Process.sleep(20)
      gone_within?(pid, tries - 1)
    end
  end

  defp gone?(pid) do
    case System.cmd("ps", ["-o", "stat=", "-p", pid], stderr_to_stdout: true) do
      {stat, 0} -> String.starts_with?(String.trim(stat), "Z")
      {_none, _status} -> true
    end
  end
end
