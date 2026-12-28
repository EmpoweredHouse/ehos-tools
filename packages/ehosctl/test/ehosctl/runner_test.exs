defmodule Ehosctl.RunnerTest do
  # Not async: it sets the variables a Burrito release sets, and secrets, in this process's own
  # environment, which every async test would otherwise see. ExUnit runs this module after them,
  # alone.
  use Ehosctl.Case, async: false

  alias Ehosctl.RunnerImpl

  @release %{
    "RELEASE_ROOT" => "/opt/ehosctl/0.0.0",
    "RELEASE_SYS_CONFIG" => "/opt/ehosctl/0.0.0/releases/0.0.0/sys",
    "__BURRITO" => "1",
    "__BURRITO_BIN_PATH" => "/usr/local/bin/ehosctl",
    "_IS_TTY" => "1",
    "EHOS_STATE_PASSPHRASE" => "a passphrase of 16+",
    "SMTP_PASSWORD" => "a password",
    "GITHUB_APP_CLIENT_SECRET" => "a client secret"
  }

  @print ~s(printf '%s|' "${RELEASE_ROOT-unset}" "${RELEASE_SYS_CONFIG-unset}" "${__BURRITO-unset}" "${__BURRITO_BIN_PATH-unset}" "${_IS_TTY-unset}" "${HOME-unset}")

  setup do
    before = Map.new(Map.keys(@release), &{&1, System.get_env(&1)})
    System.put_env(@release)
    on_exit(fn -> Enum.each(before, &restore/1) end)
  end

  test "a program run does not get the variables ehosctl's release set" do
    assert RunnerImpl.run("/bin/sh", ["-c", @print], []) ==
             {"unset|unset|unset|unset|unset|#{System.get_env("HOME")}|", 0}
  end

  test "a program run keeps a release variable its caller sets, and takes out one it unsets" do
    assert RunnerImpl.run("/bin/sh", ["-c", @print],
             env: [{"RELEASE_ROOT", "/srv/shop"}, {"HOME", nil}]
           ) ==
             {"/srv/shop|unset|unset|unset|unset|unset|", 0}
  end

  test "a program run does not get the passphrase of the state, unless its caller sets it" do
    print = ~s(printf '%s' "${EHOS_STATE_PASSPHRASE-unset}")

    assert RunnerImpl.run("/bin/sh", ["-c", print], []) == {"unset", 0}

    assert RunnerImpl.run("/bin/sh", ["-c", print], env: [{"EHOS_STATE_PASSPHRASE", "set"}]) ==
             {"set", 0}
  end

  test "a program run does not get the mail server's password or the GitHub App's secret" do
    print = ~s(printf '%s|' "${SMTP_PASSWORD-unset}" "${GITHUB_APP_CLIENT_SECRET-unset}")

    assert RunnerImpl.run("/bin/sh", ["-c", print], []) == {"unset|unset|", 0}
  end

  test "a streamed program does not get the passphrase of the state" do
    print = ~s(printf '%s' "${EHOS_STATE_PASSPHRASE-unset}")

    assert RunnerImpl.streamed("/bin/sh", ["-c", print], [], "", &(&2 <> &1)) == {0, "unset"}
  end

  test "a streamed program does not get the mail server's password or the GitHub App's secret" do
    print = ~s(printf '%s|' "${SMTP_PASSWORD-unset}" "${GITHUB_APP_CLIENT_SECRET-unset}")

    assert RunnerImpl.streamed("/bin/sh", ["-c", print], [], "", &(&2 <> &1)) ==
             {0, "unset|unset|"}
  end

  test "a streamed program does not get the variables ehosctl's release set" do
    assert RunnerImpl.streamed("/bin/sh", ["-c", @print], [], "", &(&2 <> &1)) ==
             {0, "unset|unset|unset|unset|unset|#{System.get_env("HOME")}|"}
  end

  test "a streamed program keeps a variable its caller sets, and takes out one it unsets" do
    check = ~s(test "$RELEASE_ROOT" = /srv/shop && test -z "${HOME+x}")

    assert RunnerImpl.streamed(
             "/bin/sh",
             ["-c", check],
             [{"RELEASE_ROOT", "/srv/shop"}, {"HOME", nil}],
             nil,
             fn _printed, acc -> acc end
           ) == {0, nil}
  end

  test "a streamed program gives its stdout and stderr as it prints them, and its exit status" do
    {status, parts} =
      RunnerImpl.streamed(
        "/bin/sh",
        [
          "-c",
          "printf one; printf ' two\\n' >&2; test -z \"${RELEASE_ROOT+x}\" && exit 3; exit 4"
        ],
        [],
        [],
        &[&1 | &2]
      )

    assert {status, parts |> Enum.reverse() |> Enum.join()} == {3, "one two\n"}
  end

  describe "piped" do
    @describetag :tmp_dir

    test "gives the source's output to the sink, with both statuses and errors, and its SHA-256",
         %{tmp_dir: dir} do
      out = Path.join(dir, "out")
      # More than a pipe holds, so that each program waits for the next one.
      content = :crypto.strong_rand_bytes(300_000)
      File.write!(Path.join(dir, "in"), content)

      assert RunnerImpl.piped(
               sh(~s(echo reading >&2; cat "$1"), [Path.join(dir, "in")]),
               sh(~s(echo writing >&2; cat > "$1"), [out]),
               [],
               idle: 15_000
             ) == %{
               source: {0, "reading\n"},
               copier: {0, ""},
               sink: {0, "writing\n"},
               sha256: sha256(content),
               cut: nil
             }

      assert File.read!(out) == content
      assert Bitwise.band(File.stat!(out).mode, 0o777) == 0o600
    end

    test "says that the source failed, though the sink took the part it got as a whole", %{
      tmp_dir: dir
    } do
      out = Path.join(dir, "out")

      assert RunnerImpl.piped(
               sh("printf half; echo connection lost >&2; exit 7"),
               sh(~s(cat > "$1"), [out]),
               [],
               idle: 15_000
             ) == %{
               source: {7, "connection lost\n"},
               copier: {0, ""},
               sink: {0, ""},
               sha256: sha256("half"),
               cut: nil
             }

      assert File.read!(out) == "half"
    end

    test "ends when the sink fails before it reads, with the sink's own status and error" do
      source = sh("head -c 300000 /dev/zero 2>/dev/null; exit 0")

      assert %{source: {0, ""}, sink: {3, "no recipient\n"}} =
               RunnerImpl.piped(source, sh("echo no recipient >&2; exit 3"), [], idle: 15_000)
    end

    test "ends when the source writes nothing, with the SHA-256 of nothing" do
      assert RunnerImpl.piped(sh("exit 5"), sh("cat >/dev/null"), [], idle: 15_000) ==
               %{source: {5, ""}, copier: {0, ""}, sink: {0, ""}, sha256: sha256(""), cut: nil}
    end

    test "gives 127 for a program that does not start", %{tmp_dir: dir} do
      missing = [Path.join(dir, "missing")]

      assert %{source: {127, source_error}, sink: {0, ""}} =
               RunnerImpl.piped(missing, sh("cat >/dev/null"), [], idle: 15_000)

      assert %{source: {0, ""}, sink: {127, sink_error}} =
               RunnerImpl.piped(sh("exit 0"), missing, [], idle: 15_000)

      assert source_error =~ "missing"
      assert sink_error =~ "missing"
    end

    test "stops every program when nothing arrives for the idle time, and leaves none running", %{
      tmp_dir: dir
    } do
      pid = Path.join(dir, "pid")
      source = sh(~s(printf part; echo $$ > "$1"; exec sleep 60), [pid])

      assert %{source: {nil, ""}, copier: {nil, ""}, sink: {nil, ""}, sha256: nil, cut: :idle} ==
               RunnerImpl.piped(source, sh("cat >/dev/null"), [], idle: 1_000)

      assert {_none, 1} = System.cmd("ps", ["-p", pid |> File.read!() |> String.trim()])
    end

    test "stops every program on a stop of ehosctl, and leaves the stop for the caller", %{
      tmp_dir: dir
    } do
      pid = Path.join(dir, "pid")
      # The stop comes once the program runs.
      source = sh(~s(echo $$ > "$1.new"; mv "$1.new" "$1"; exec sleep 60), [pid])
      test = self()

      Task.start_link(fn ->
        written(pid)
        send(test, {Ehosctl.Stop, :stopped})
      end)

      assert %{source: {nil, ""}, copier: {nil, ""}, sink: {nil, ""}, sha256: nil, cut: :stop} ==
               RunnerImpl.piped(source, sh("cat >/dev/null"), [], idle: 15_000)

      assert_received {Ehosctl.Stop, :stopped}
      assert {_none, 1} = System.cmd("ps", ["-p", pid |> File.read!() |> String.trim()])
    end

    test "ends every program once it may not go on, though bytes still arrive", %{tmp_dir: dir} do
      pid = Path.join(dir, "pid")

      source =
        sh(~s(echo $$ > "$1.new"; mv "$1.new" "$1"; while :; do echo x; sleep 0.05; done), [pid])

      assert %{source: {nil, ""}, copier: {nil, ""}, sink: {nil, ""}, sha256: nil, cut: :while} ==
               RunnerImpl.piped(source, sh("cat >/dev/null"), [],
                 idle: 15_000,
                 while: {fn -> not File.exists?(pid) end, 20}
               )

      assert {_none, 1} = System.cmd("ps", ["-p", pid |> File.read!() |> String.trim()])
      assert Process.info(self(), :messages) == {:messages, []}
    end

    test "gives the whole when it may go on, and still ends after the idle time" do
      may = {fn -> true end, 20}

      assert RunnerImpl.piped(sh("sleep 0.3; printf all"), sh("cat >/dev/null"), [],
               idle: 15_000,
               while: may
             ).sha256 == sha256("all")

      assert RunnerImpl.piped(sh("exec sleep 60"), sh("cat >/dev/null"), [],
               idle: 500,
               while: may
             ).sha256 == nil

      assert Process.info(self(), :messages) == {:messages, []}
    end

    test "stops a sink that does not end after the last byte" do
      assert %{source: {0, ""}, sink: {nil, ""}, sha256: nil} =
               RunnerImpl.piped(sh("printf all"), sh("cat >/dev/null; exec sleep 60"), [],
                 idle: 1_000
               )
    end

    test "goes on longer than the idle time while bytes arrive" do
      source = sh("for i in 1 2 3 4 5 6; do printf $i; sleep 0.5; done")

      assert RunnerImpl.piped(source, sh("cat >/dev/null"), [], idle: 2_000).sha256 ==
               sha256("123456")
    end

    test "gives the sink's variables to the sink alone, and none of the release's to either", %{
      tmp_dir: dir
    } do
      print =
        ~s(printf '%s|%s|%s' "${AGE_PASSPHRASE-unset}" "${RELEASE_ROOT-unset}" ) <>
          ~s("${EHOS_STATE_PASSPHRASE-unset}")

      out = Path.join(dir, "out")

      assert %{source: {0, "unset|unset|unset"}, sink: {0, ""}} =
               RunnerImpl.piped(
                 sh(print <> " >&2"),
                 sh(~s(cat >/dev/null; #{print} > "$1"), [out]),
                 [{"AGE_PASSPHRASE", "it's a passphrase"}],
                 idle: 15_000
               )

      assert File.read!(out) == "it's a passphrase|unset|unset"

      # The other way round, to read back a file that a passphrase opens.
      assert %{source: {0, "it's a passphrase|unset|unset"}, sink: {0, ""}} =
               RunnerImpl.piped(
                 sh(print <> " >&2"),
                 sh(~s(cat >/dev/null; #{print} > "$1"), [out]),
                 [],
                 idle: 15_000,
                 source_env: [{"AGE_PASSPHRASE", "it's a passphrase"}]
               )

      assert File.read!(out) == "unset|unset|unset"
    end

    test "gives each argument as it is, whatever a shell would read in it" do
      words = ["a b", "$HOME", "it's", "`id`", "*", ""]

      assert RunnerImpl.piped(
               ["/bin/sh", "-c", ~s(printf '<%s>' "$@"), "sh" | words],
               sh("cat >/dev/null"),
               [],
               idle: 15_000
             ).sha256 == sha256(Enum.map_join(words, &"<#{&1}>"))
    end
  end

  # ehos-tools#976: a port's program has no controlling terminal, so this runs `foreground/3` in a
  # VM of its own, in a terminal (`terminal/2`). Ctrl-C is typed once the program is ready.
  test "a foreground program has the terminal, gets Ctrl-C alone, and gives its exit status" do
    program =
      ~S(trap 'echo interrupted; exit 7' INT; : </dev/tty && [ -t 0 ] && [ -t 1 ] && echo ready; while :; do sleep 1; done)

    terminal =
      terminal(
        ~S|Status = 'Elixir.Ehosctl.RunnerImpl':foreground(<<"/bin/sh">>, | <>
          ~S|[<<"-c">>, list_to_binary(os:getenv("PROGRAM"))], []), |,
        %{"PROGRAM" => program}
      )

    ready = read_until(terminal, "ready", "")
    Port.command(terminal, <<3>>)
    {output, status} = read_until_exit(terminal, ready)

    assert {lines(output), status} == {["ready", "^Cinterrupted", "status 7"], 0}
  end

  # On Linux, `script` runs the program from a command line in a shell, which must not be the
  # person's: fish and zsh read files of their own first, which could set a libpq variable over
  # the session's (ehos-tools#976). The program still gets the person's shell as `SHELL`.
  #
  # `foreground/3` runs in a VM of its own, in a terminal, as in the test above: `script` takes the
  # VM's standard input, and macOS's ends at once, with 1, when that is a socket, which some
  # runners give `mix test` (ehos-tools#990).
  @tag :tmp_dir
  test "a foreground program gets the person's shell as SHELL, and nothing the shell sets", %{
    tmp_dir: tmp_dir
  } do
    shell = Path.join(tmp_dir, "shell")
    File.write!(shell, "#!/bin/sh\nPGSSLMODE=prefer; export PGSSLMODE; exec /bin/sh \"$@\"\n")
    File.chmod!(shell, 0o755)
    seen = Path.join(tmp_dir, "seen")

    terminal =
      terminal(
        ~S|Status = 'Elixir.Ehosctl.RunnerImpl':foreground(<<"/bin/sh">>, | <>
          ~S|[<<"-c">>, list_to_binary(os:getenv("PROGRAM")), list_to_binary(os:getenv("SEEN"))], | <>
          ~S|[{<<"SHELL">>, list_to_binary(os:getenv("PERSON_SHELL"))}, {<<"PGSSLMODE">>, nil}]), |,
        %{
          "PROGRAM" => ~S(printf '%s|%s' "${PGSSLMODE-unset}" "$SHELL" > "$0"),
          "SEEN" => seen,
          "PERSON_SHELL" => shell
        }
      )

    {output, status} = read_until_exit(terminal, "")
    assert {lines(output), status, File.read!(seen)} == {["status 0"], 0, "unset|" <> shell}
  end

  # The VM's standard output is marked, so the test sees which of its two streams a line took.
  # Through `foreground/3` the program's terminal reaches standard output; through
  # `foreground_on_stderr/3`, standard error, which is the terminal itself here.
  test "a foreground program on stderr shows its terminal on stderr, and gives its exit status" do
    marked = ~S(while IFS= read -r line; do echo "stdout: $line"; done)

    seen =
      for function <- ~w(foreground foreground_on_stderr) do
        terminal =
          terminal(
            ~s|Status = 'Elixir.Ehosctl.RunnerImpl':#{function}(<<"/bin/sh">>, | <>
              ~S|[<<"-c">>, <<"echo shown; exit 3">>], []), |,
            %{},
            marked
          )

        {output, 0} = read_until_exit(terminal, "")
        lines(output)
      end

    assert seen == [
             ["stdout: shown", "stdout: status 3"],
             ["shown", "stdout: status 3"]
           ]
  end

  # The echo of Ctrl-C, which the person types, also goes to standard error, and Ctrl-C still
  # reaches the program alone.
  test "a foreground program on stderr echoes Ctrl-C on stderr, and gets it alone" do
    program =
      ~S(trap 'echo interrupted; exit 7' INT; echo ready; while :; do sleep 1; done)

    terminal =
      terminal(
        ~S|Status = 'Elixir.Ehosctl.RunnerImpl':foreground_on_stderr(<<"/bin/sh">>, | <>
          ~S|[<<"-c">>, list_to_binary(os:getenv("PROGRAM"))], []), |,
        %{"PROGRAM" => program},
        ~S(while IFS= read -r line; do echo "stdout: $line"; done)
      )

    ready = read_until(terminal, "ready", "")
    Port.command(terminal, <<3>>)
    {output, 0} = read_until_exit(terminal, ready)

    assert lines(output) == ["ready", "^Cinterrupted", "stdout: status 7"]
  end

  # A stop (`Ehosctl.Stop`) ends the program under `script` with SIGTERM to its process group,
  # never `script` itself, so `script` ends as it does after the program and gives the person's
  # terminal back as it was; the stop is left for the caller. A stop that comes at once comes
  # before `script` has started the program; a program that ignores SIGTERM is killed after a
  # deadline.
  test "a foreground program ends on a stop, and the person's terminal is given back" do
    for {program, wait} <- [
          {~S(echo ready; while :; do sleep 1; done), 1000},
          {~S(while :; do sleep 1; done), 0},
          {~S(trap '' TERM; echo ready; while :; do sleep 1; done), 1000}
        ] do
      terminal =
        terminal(
          ~S|Self = self(), | <>
            ~S|spawn(fun() -> timer:sleep(list_to_integer(os:getenv("WAIT"))), | <>
            ~S|Self ! {'Elixir.Ehosctl.Stop', stopped} end), | <>
            ~S|Status = 'Elixir.Ehosctl.RunnerImpl':foreground(<<"/bin/sh">>, | <>
            ~S|[<<"-c">>, list_to_binary(os:getenv("PROGRAM"))], []), | <>
            ~S|receive {'Elixir.Ehosctl.Stop', stopped} -> io:format("stop kept~n") | <>
            ~S|after 0 -> ok end, |,
          %{"PROGRAM" => program, "WAIT" => Integer.to_string(wait)},
          ~S(cat; stty -a | tr ' ' '\n' | grep -x -e -icanon -e icanon)
        )

      {output, 0} = read_until_exit(terminal, "")
      [kept, "status " <> _status, mode] = output |> lines() |> Enum.reject(&(&1 == "ready"))
      assert {program, kept, mode} == {program, "stop kept", "icanon"}
    end
  end

  # A VM of its own, in a pseudo-terminal of `script` as a person's terminal holds `ehosctl`, with
  # its standard output a pipe, as Burrito's launcher makes it. It runs `eval`, Erlang that calls
  # `RunnerImpl` and leaves `Status`, with `vars` in its environment, then prints the status and
  # stops.
  defp terminal(eval, vars, pipe \\ "cat") do
    eval =
      "application:ensure_all_started(elixir), " <>
        eval <> ~S|io:format("status ~p~n", [Status]), halt().|

    env =
      Map.merge(vars, %{
        "SHELL" => "/bin/sh",
        "ERL" => Path.join([:code.root_dir(), "bin", "erl"]),
        "EHOSCTL" => Application.app_dir(:ehosctl, "ebin"),
        # `Ehosctl.RunnerImpl` reads the variables `ehos_platform`'s runner withholds.
        "EHOS_PLATFORM" => Application.app_dir(:ehos_platform, "ebin"),
        "ELIXIR" => :code.lib_dir(:elixir) |> Path.join("ebin"),
        "EVAL" => eval
      })

    vm = ~S("$ERL" -noshell -pa "$EHOSCTL" "$EHOS_PLATFORM" "$ELIXIR" -eval "$EVAL" | ) <> pipe

    Port.open({:spawn_executable, "/usr/bin/script"}, [
      :binary,
      :exit_status,
      :stderr_to_stdout,
      args: terminal_args(:os.type(), vm),
      env: Enum.map(env, fn {name, value} -> {~c"#{name}", ~c"#{value}"} end)
    ])
  end

  defp terminal_args({:unix, :darwin}, command), do: ["-q", "/dev/null", "/bin/sh", "-c", command]
  defp terminal_args({:unix, _linux}, command), do: ["-q", "-e", "-c", command, "/dev/null"]

  defp read_until(port, text, output) do
    if String.contains?(output, text) do
      output
    else
      receive do
        {^port, {:data, data}} -> read_until(port, text, output <> data)
      after
        15_000 -> flunk("No #{inspect(text)} in the terminal: #{inspect(output)}")
      end
    end
  end

  defp read_until_exit(port, output) do
    receive do
      {^port, {:data, data}} -> read_until_exit(port, output <> data)
      {^port, {:exit_status, status}} -> {output, status}
    after
      15_000 -> flunk("The terminal did not end: #{inspect(output)}")
    end
  end

  defp written(file) do
    if not File.exists?(file) do
      Process.sleep(20)
      written(file)
    end
  end

  defp sh(script, args \\ []), do: ["/bin/sh", "-c", script, "sh" | args]

  defp sha256(content), do: :sha256 |> :crypto.hash(content) |> Base.encode16(case: :lower)

  defp lines(output),
    do: output |> String.replace("\r", "") |> String.split("\n", trim: true)

  defp restore({name, nil}), do: System.delete_env(name)
  defp restore({name, value}), do: System.put_env(name, value)
end
