defmodule Ehosctl.NamedPipeTest do
  # The pipes are real, made with the machine's mkfifo; the program at the other end is `sh`, `cat`
  # or this process.
  use Ehosctl.Case, async: true

  import Bitwise

  alias Ehosctl.NamedPipe

  # More than any pipe's buffer, so that a side which does not wait for the other loses some.
  @bytes :binary.copy("0123456789abcdef", 65_536)

  setup do
    stub(Ehosctl.OSMock, :find_executable, &System.find_executable/1)
    stub(Ehosctl.RunnerMock, :run, &Ehosctl.RunnerImpl.run/3)
    :ok
  end

  describe "write/2" do
    test "gives a program the bytes through a pipe only its owner reads, and removes it" do
      {:ok, {pipe, output}, :ok} =
        NamedPipe.write(@bytes, fn pipe ->
          assert_private_pipe(pipe)
          {output, 0} = System.cmd("cat", [pipe])
          {pipe, output}
        end)

      assert output == @bytes
      refute File.exists?(Path.dirname(pipe))
    end

    test "ends when the program never opens the pipe, and says that the bytes were not read" do
      assert NamedPipe.write("a few bytes", fn _pipe -> 1 end) == {:ok, 1, {:error, :epipe}}
    end

    test "gives every byte to a program that opens the pipe and reads it later" do
      assert NamedPipe.write("a few bytes", fn pipe ->
               System.cmd("sh", ["-c", ~S(exec 3<"$0"; sleep 0.3; cat <&3), pipe])
             end) == {:ok, {"a few bytes", 0}, :ok}
    end

    # As one that missed the end of the pipe, which a test cannot make occur: the second `cat` comes
    # after the close, and only another close ends it.
    test "ends a program that still reads after the pipe was closed" do
      assert NamedPipe.write("a few bytes", fn pipe ->
               System.cmd("sh", ["-c", ~S(cat "$0"; cat "$0"), pipe])
             end) == {:ok, {"a few bytes", 0}, :ok}
    end

    test "ends when the program stops part of the way, and says that the bytes were not read" do
      assert NamedPipe.write(@bytes, fn pipe ->
               System.cmd("head", ["-c", "10", pipe])
             end) == {:ok, {"0123456789", 0}, {:error, :epipe}}
    end

    test "removes the pipe when the function raises" do
      assert_removed_after_raise(&NamedPipe.write("a few bytes", &1))
    end

    test "says that it cannot make a pipe without mkfifo, and runs nothing" do
      stub(Ehosctl.OSMock, :find_executable, fn "mkfifo" -> nil end)

      assert NamedPipe.write("a few bytes", fn _pipe -> flunk("ran") end) ==
               {:error,
                "ehosctl cannot find mkfifo, with which it passes a secret to a program " <>
                  "without a file on the disk."}
    end

    test "gives what mkfifo printed when it makes no pipe, and runs nothing" do
      stub(Ehosctl.RunnerMock, :run, fn _mkfifo, _args, [] -> {"no space\n", 1} end)

      assert {:error, %Ehosctl.Failure{} = failure} =
               NamedPipe.write("a few bytes", fn _pipe -> flunk("ran") end)

      assert failure.said =~ "mkfifo stopped with status 1."
      assert failure.tool_output == [{"mkfifo", "no space\n"}]
    end
  end

  describe "read/2" do
    test "reads what a program writes to a pipe only its owner reads, and removes it" do
      source = self()

      assert NamedPipe.read(byte_size(@bytes), fn pipe ->
               assert_private_pipe(pipe)
               send(source, {:pipe, pipe})
               File.write!(pipe, @bytes)
             end) == {:ok, :ok, {:ok, @bytes}}

      assert_received {:pipe, pipe}
      refute File.exists?(Path.dirname(pipe))
    end

    # age opens its output for reading and writing, so it waits for no reader, and what it wrote
    # is lost when it ends unless another process holds the pipe.
    test "keeps the bytes of a program that opens the pipe both ways and ends at once" do
      for _run <- 1..20 do
        assert NamedPipe.read(100, fn pipe ->
                 {_output, 0} = System.cmd("sh", ["-c", ~S(printf secret 1<>"$0"), pipe])
                 0
               end) == {:ok, 0, {:ok, "secret"}}
      end
    end

    test "ends when the program never opens the pipe, with no bytes" do
      assert NamedPipe.read(100, fn _pipe -> 1 end) == {:ok, 1, {:ok, ""}}
    end

    # As when the reader misses the close of the pipe, which a test cannot make occur: `cat` holds
    # the first pipe for the reader, and lets it go only when the path is opened again and closed.
    test "ends when only another close of the pipe ends the reader" do
      script = ~S"""
      exec 3>"$0"
      printf secret >&3
      mv "$0" "$0.first"
      mkfifo "$0"
      cat "$0" >/dev/null 2>&1 </dev/null &
      """

      assert NamedPipe.read(100, &System.cmd("sh", ["-c", script, &1])) ==
               {:ok, {"", 0}, {:ok, "secret"}}
    end

    # A program that holds both ends would wait forever for a reader that went away.
    test "keeps nothing over the limit, and lets the program end" do
      assert NamedPipe.read(100, fn pipe ->
               System.cmd("sh", ["-c", ~S(head -c 1000000 /dev/zero 1<>"$0"), pipe])
             end) == {:ok, {"", 0}, {:error, :too_large}}
    end

    test "removes the pipe when the function raises" do
      assert_removed_after_raise(&NamedPipe.read(100, &1))
    end
  end

  defp assert_private_pipe(pipe) do
    assert %File.Stat{type: :other, mode: mode} = File.lstat!(pipe)
    assert (mode &&& 0o777) == 0o600
    assert (File.stat!(Path.dirname(pipe)).mode &&& 0o777) == 0o700
  end

  defp assert_removed_after_raise(passed) do
    test = self()

    assert_raise RuntimeError, "stopped", fn ->
      passed.(fn pipe ->
        send(test, {:pipe, pipe})
        raise "stopped"
      end)
    end

    assert_received {:pipe, pipe}
    refute File.exists?(Path.dirname(pipe))
  end
end
