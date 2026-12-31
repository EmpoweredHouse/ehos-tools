defmodule Ehosctl.VmArgsTest do
  use Ehosctl.Case, async: true

  @moduletag :tmp_dir

  # Each test starts a VM of its own with the flags of `rel/vm.args.eex`, as Burrito's launcher
  # gives them, under a shell that writes the VM's exit status, and sends SIGINT to the VM, as
  # Ctrl-C does. Its standard input is empty, as with no terminal, where OTP's break menu would
  # read the end of input and halt with 0. The VM halts with 3 by itself after 5 seconds.

  test "SIGINT ends the VM with 130, and opens no break menu", %{tmp_dir: tmp_dir} do
    {shell, out} = start(tmp_dir, :default)

    signal("-INT", started(out))

    assert_receive {^shell, {:exit_status, 0}}, 15_000
    assert File.read!(Path.join(tmp_dir, "status")) == "130\n"
    assert File.read!(Path.join(tmp_dir, "printed")) == ""
  end

  # As a shell does for a command it starts in the background of a script.
  test "a SIGINT that the parent ignores, the VM ignores too", %{tmp_dir: tmp_dir} do
    {shell, out} = start(tmp_dir, :ignored)

    signal("-INT", started(out))

    assert_receive {^shell, {:exit_status, 0}}, 15_000
    assert File.read!(Path.join(tmp_dir, "status")) == "3\n"
    assert File.read!(Path.join(tmp_dir, "printed")) == ""
  end

  defp start(tmp_dir, disposition) do
    args = Path.join(tmp_dir, "vm.args")
    File.write!(args, EEx.eval_file("rel/vm.args.eex"))
    out = Path.join(tmp_dir, "pid")

    eval =
      ~S|ok = file:write_file(os:getenv("OUT"), os:getpid()), timer:sleep(5000), halt(3).|

    vm = ~S("$ERL" -noshell -args_file "$ARGS" -eval "$EVAL" </dev/null >"$DIR/printed" 2>&1)
    trap = if disposition == :ignored, do: "trap '' INT; ", else: ""

    shell =
      Port.open({:spawn_executable, "/bin/sh"}, [
        :binary,
        :exit_status,
        args: ["-c", trap <> vm <> ~S(; echo $? >"$DIR/status")],
        env: [
          {~c"ERL", ~c"#{Path.join([:code.root_dir(), "bin", "erl"])}"},
          {~c"ARGS", ~c"#{args}"},
          {~c"EVAL", ~c"#{eval}"},
          {~c"OUT", ~c"#{out}"},
          {~c"DIR", ~c"#{tmp_dir}"}
        ]
      ])

    {shell, out}
  end

  defp started(out), do: eventually(fn -> read(out) end)

  defp read(out) do
    case File.read(out) do
      {:ok, ""} -> nil
      {:ok, pid} -> pid
      {:error, :enoent} -> nil
    end
  end

  defp signal(signal, pid), do: {_output, 0} = System.cmd("/bin/kill", [signal, pid])

  # What `fun` answers once it is not `nil`, asked each 50 ms for 10 seconds.
  defp eventually(fun, left \\ 200)

  defp eventually(fun, 0), do: flunk("Never came: #{inspect(fun.())}")

  defp eventually(fun, left) do
    case fun.() do
      nil ->
        Process.sleep(50)
        eventually(fun, left - 1)

      answer ->
        answer
    end
  end
end
