defmodule Ehosctl.StopTest do
  use Ehosctl.Case, async: true

  @moduletag :tmp_dir

  # Each test runs `Ehosctl.StopImpl` in a VM of its own, started by a shell with its stdout a
  # pipe, as Burrito's launcher starts `ehosctl`: the shell stands for the launcher.

  test "SIGTERM to the VM is a stop, not the end of the VM", %{tmp_dir: tmp_dir} do
    {launcher, out} = start(tmp_dir)
    vm = armed(out)

    signal("-TERM", vm)

    assert stopped(out) == "armed #{vm}\nstopped\n"
    assert_receive {^launcher, {:exit_status, 0}}, 15_000
  end

  # As `kill $!` in a script: the launcher ends, the VM does not get the signal.
  test "the end of the process that started the VM is a stop", %{tmp_dir: tmp_dir} do
    {launcher, out} = start(tmp_dir)
    vm = armed(out)

    signal("-TERM", Port.info(launcher, :os_pid) |> elem(1) |> Integer.to_string())

    assert stopped(out) == "armed #{vm}\nstopped\n"
  end

  test "the loop that watches the VM's parent ends with the VM", %{tmp_dir: tmp_dir} do
    {launcher, out} = start(tmp_dir)
    vm = armed(out)

    signal("-TERM", vm)
    stopped(out)
    assert_receive {^launcher, {:exit_status, 0}}, 15_000

    assert eventually(fn -> watching(vm) end) == false
  end

  # As in a container whose first process is the launcher: the VM's parent is 1 from its start,
  # and stays 1 while the VM lives, so that is no stop.
  test "a parent that is 1 from the start is no stop", %{tmp_dir: tmp_dir} do
    {launcher, out} = start(tmp_dir, :orphan)
    assert_receive {^launcher, {:exit_status, 0}}, 15_000
    vm = armed(out)

    Process.sleep(2_500)
    assert read(out) == "armed #{vm}\n"

    signal("-TERM", vm)
    assert stopped(out) == "armed #{vm}\nstopped\n"
  end

  # The command's process ends, and the VM goes on: OTP's handler is back, so SIGTERM stops the VM.
  test "once the caller ends, SIGTERM stops the VM again", %{tmp_dir: tmp_dir} do
    {launcher, out} = start(tmp_dir, :child, :caller_ends)
    vm = armed(out)

    signal("-TERM", vm)

    assert_receive {^launcher, {:exit_status, 0}}, 15_000
    assert read(out) == "armed #{vm}\n"
  end

  # As `Ehosctl.StoppingImpl` for every command, and a command that answers a stop itself.
  test "a stop goes to the last caller that armed, and to the one before once it ended",
       %{tmp_dir: tmp_dir} do
    {launcher, out} = start(tmp_dir, :child, :two_callers)
    vm = armed(out)

    signal("-TERM", vm)
    assert stopped(out) == "armed #{vm}\nsecond stopped\n"
    # A stop sent to both callers would reach the first as soon as the second has ended.
    Process.sleep(500)
    assert read(out) == "armed #{vm}\nsecond stopped\n"

    signal("-TERM", vm)
    assert stopped(out, "first stopped\n") == "armed #{vm}\nsecond stopped\nfirst stopped\n"
    assert_receive {^launcher, {:exit_status, 0}}, 15_000
  end

  # A VM of its own, whose parent is a shell, with its standard output a pipe to `cat`; or, as
  # `:orphan`, started in the background of a shell that ends at once, so that its parent is 1
  # (or the system's subreaper) before it arms. It arms the stop, writes `armed` and its pid to
  # `out`, and writes `stopped` there when told of a stop, then halts; with no stop in 15 seconds,
  # it halts without the word. As `:caller_ends`, a process of its own arms the stop and ends, and
  # the VM writes `survived` if it is still there after 15 seconds.
  defp start(tmp_dir, shape \\ :child, caller \\ :caller_waits) do
    out = Path.join(tmp_dir, "out")
    eval = ~S|application:ensure_all_started(elixir), timer:sleep(500), | <> eval(caller)

    env = %{
      "ERL" => Path.join([:code.root_dir(), "bin", "erl"]),
      "EHOSCTL" => Application.app_dir(:ehosctl, "ebin"),
      "ELIXIR" => :code.lib_dir(:elixir) |> Path.join("ebin"),
      "EVAL" => eval,
      "OUT" => out
    }

    vm =
      case shape do
        :child ->
          ~S("$ERL" -noshell -pa "$EHOSCTL" "$ELIXIR" -eval "$EVAL" | cat)

        :orphan ->
          ~S|("$ERL" -noshell -pa "$EHOSCTL" "$ELIXIR" -eval "$EVAL" </dev/null >/dev/null 2>&1 &)|
      end

    launcher =
      Port.open({:spawn_executable, "/bin/sh"}, [
        :binary,
        :exit_status,
        args: ["-c", vm],
        env: Enum.map(env, fn {name, value} -> {~c"#{name}", ~c"#{value}"} end)
      ])

    {launcher, out}
  end

  defp eval(:caller_waits) do
    ~S|ok = 'Elixir.Ehosctl.StopImpl':arm(), | <>
      ~S|Out = os:getenv("OUT"), | <>
      ~S|ok = file:write_file(Out, ["armed ", os:getpid(), "\n"]), | <>
      ~S|receive {'Elixir.Ehosctl.Stop', stopped} -> | <>
      ~S|ok = file:write_file(Out, <<"stopped\n">>, [append]) | <>
      ~S|after 15000 -> ok end, halt().|
  end

  defp eval(:two_callers) do
    ~S|ok = 'Elixir.Ehosctl.StopImpl':arm(), Out = os:getenv("OUT"), Self = self(), | <>
      ~S|Second = spawn(fun() -> ok = 'Elixir.Ehosctl.StopImpl':arm(), Self ! armed, | <>
      ~S|receive {'Elixir.Ehosctl.Stop', stopped} -> | <>
      ~S|ok = file:write_file(Out, <<"second stopped\n">>, [append]) | <>
      ~S|after 15000 -> ok end end), | <>
      ~S|receive armed -> ok end, | <>
      ~S|ok = file:write_file(Out, ["armed ", os:getpid(), "\n"]), | <>
      ~S|Ref = erlang:monitor(process, Second), receive {'DOWN', Ref, _, _, _} -> ok end, | <>
      ~S|receive {'Elixir.Ehosctl.Stop', stopped} -> | <>
      ~S|ok = file:write_file(Out, <<"first stopped\n">>, [append]) | <>
      ~S|after 15000 -> ok end, halt().|
  end

  defp eval(:caller_ends) do
    ~S|{Caller, Ref} = spawn_monitor(fun() -> ok = 'Elixir.Ehosctl.StopImpl':arm() end), | <>
      ~S|receive {'DOWN', Ref, process, Caller, normal} -> ok end, timer:sleep(500), | <>
      ~S|Out = os:getenv("OUT"), | <>
      ~S|ok = file:write_file(Out, ["armed ", os:getpid(), "\n"]), | <>
      ~S|timer:sleep(15000), ok = file:write_file(Out, <<"survived\n">>, [append]), halt().|
  end

  defp armed(out) do
    "armed " <> vm = eventually(fn -> read(out) end)
    String.trim(vm)
  end

  defp stopped(out, last \\ "stopped\n"),
    do: eventually(fn -> out |> read() |> stopped_text(last) end)

  defp stopped_text(nil, _last), do: nil
  defp stopped_text(text, last), do: if(String.ends_with?(text, last), do: text)

  defp read(out) do
    case File.read(out) do
      {:ok, ""} -> nil
      {:ok, text} -> text
      {:error, :enoent} -> nil
    end
  end

  defp signal(signal, pid), do: {_output, 0} = System.cmd("/bin/kill", [signal, pid])

  # Whether a process's command line still names the loop for `vm`.
  defp watching(vm) do
    case System.cmd("pgrep", ["-f", "ehosctl-stop #{vm}$"]) do
      {_pids, 0} -> true
      {_none, 1} -> false
    end
  end

  # What `fun` answers once it is neither `nil` nor `true`, asked each 50 ms for 10 seconds.
  defp eventually(fun, left \\ 200)

  defp eventually(fun, 0), do: flunk("Never came: #{inspect(fun.())}")

  defp eventually(fun, left) do
    case fun.() do
      answer when answer in [nil, true] ->
        Process.sleep(50)
        eventually(fun, left - 1)

      answer ->
        answer
    end
  end
end
