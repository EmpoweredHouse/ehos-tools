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

  # A VM of its own, whose parent is a shell, with its standard output a pipe to `cat`; or, as
  # `:orphan`, started in the background of a shell that ends at once, so that its parent is 1
  # (or the system's subreaper) before it arms. It arms the stop, writes `armed` and its pid to
  # `out`, and writes `stopped` there when told of a stop, then halts; with no stop in 15 seconds,
  # it halts without the word.
  defp start(tmp_dir, shape \\ :child) do
    out = Path.join(tmp_dir, "out")

    eval =
      ~S|application:ensure_all_started(elixir), timer:sleep(500), | <>
        ~S|ok = 'Elixir.Ehosctl.StopImpl':arm(), | <>
        ~S|Out = os:getenv("OUT"), | <>
        ~S|ok = file:write_file(Out, ["armed ", os:getpid(), "\n"]), | <>
        ~S|receive {'Elixir.Ehosctl.Stop', stopped} -> | <>
        ~S|ok = file:write_file(Out, <<"stopped\n">>, [append]) | <>
        ~S|after 15000 -> ok end, halt().|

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

  defp armed(out) do
    "armed " <> vm = eventually(fn -> read(out) end)
    String.trim(vm)
  end

  defp stopped(out), do: eventually(fn -> out |> read() |> stopped_text() end)

  defp stopped_text(nil), do: nil
  defp stopped_text(text), do: if(String.ends_with?(text, "stopped\n"), do: text)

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
