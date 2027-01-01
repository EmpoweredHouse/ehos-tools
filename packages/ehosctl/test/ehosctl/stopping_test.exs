defmodule Ehosctl.StoppingTest do
  use Ehosctl.Case, async: true

  @moduletag :tmp_dir

  # Each test runs a command in a VM of its own, with `Ehosctl.Stopping` answering its stops as
  # the binary does, under a shell that writes the VM's exit status to `status`. The command
  # starts a program that writes its pid to `child` and runs until it is ended, and waits for it,
  # as a command waits for Helm. The test stops the VM with SIGTERM, as `kill` does.

  @term ~S(trap 'echo "the program got SIGTERM" > "$DIR/term"; exit 0' TERM; )
  @child ~S(echo $$ > "$DIR/child"; while :; do sleep 0.1; done)

  # `held/1` holds what a Lease's renewer keeps: it is freed through that process, which must run
  # on while the command is suspended, and writes whether the program still ran then.
  @vm ~S"""
  dir = System.fetch_env!("DIR")

  held = fn dir ->
    {:ok, keeper} = Task.start(fn -> receive do {:free, from} -> send(from, :freed) end end)

    Ehosctl.StoppingImpl.holding(keeper, fn ->
      child = dir |> Path.join("child") |> File.read!() |> String.trim()
      {_out, status} = System.cmd("/bin/kill", ["-0", child], stderr_to_stdout: true)
      send(keeper, {:free, self()})
      receive do: (:freed -> :ok)
      ran = if status == 0, do: "while the program ran", else: "once the program ended"
      File.write!(Path.join(dir, "freed"), "freed #{ran}\n")
    end)
  end

  :ok = Ehosctl.StoppingImpl.start(self(), Code.eval_string(System.fetch_env!("OPTS")) |> elem(0))
  File.write!(Path.join(dir, "vm"), System.pid())
  """

  test "a stop ends a program that the platform runs, frees what the command holds once the " <>
         "program ended, and exits 143",
       %{tmp_dir: dir} do
    start(dir, """
    held.(dir)
    EhosPlatform.CommandRunnerImpl.run("/bin/sh", ["-c", #{inspect(@child)}])
    """)

    child(dir)
    stop(dir)

    assert status(dir) == "143\n"
    assert File.read!(Path.join(dir, "freed")) == "freed once the program ended\n"
    refute running?(child(dir))

    assert File.read!(Path.join(dir, "err")) ==
             "ehosctl was stopped. It ends the programs that it started, then exits.\n"
  end

  test "a stop ends a step that a command streams", %{tmp_dir: dir} do
    start(dir, """
    Ehosctl.RunnerImpl.streamed("/bin/sh", ["-c", #{inspect(@child)}], [], nil, fn _out, acc -> acc end)
    """)

    child(dir)
    stop(dir)

    assert status(dir) == "143\n"
    refute running?(child(dir))
  end

  # `script` ends as its program does, so it gives the person's terminal back.
  test "a stop ends the program of the foreground, and lets script end as it does",
       %{tmp_dir: dir} do
    start(dir, """
    status = Ehosctl.RunnerImpl.foreground("/bin/sh", ["-c", #{inspect(@term <> @child)}], [])
    File.write!(Path.join(dir, "ended"), "script ended: \#{status}")
    """)

    child(dir)
    stop(dir)

    assert status(dir) == "143\n"
    refute running?(child(dir))
    assert read!(dir, "term") == "the program got SIGTERM"
    refute File.exists?(Path.join(dir, "ended"))
  end

  # Through `/bin/sh`, which starts `script` under a name of its own.
  test "a stop ends the program that foreground_on_stderr runs, and lets script end as it does",
       %{tmp_dir: dir} do
    start(dir, """
    status =
      Ehosctl.RunnerImpl.foreground_on_stderr("/bin/sh", ["-c", #{inspect(@term <> @child)}], [])

    File.write!(Path.join(dir, "ended"), "script ended: \#{status}")
    """)

    child(dir)
    stop(dir)

    assert status(dir) == "143\n"
    refute running?(child(dir))
    assert read!(dir, "term") == "the program got SIGTERM"
    refute File.exists?(Path.join(dir, "ended"))
  end

  test "a program that goes on after SIGTERM gets SIGKILL", %{tmp_dir: dir} do
    start(
      dir,
      """
      EhosPlatform.CommandRunnerImpl.run("/bin/sh", ["-c", "trap '' TERM; " <> #{inspect(@child)}])
      """,
      others: 1_000
    )

    child(dir)
    stop(dir)

    assert status(dir) == "143\n"
    refute running?(child(dir))
  end

  # OpenTofu gets SIGTERM once, to its own process: the provider it started in its group finishes
  # its work, and OpenTofu saves its state before it exits.
  test "a stop waits for OpenTofu to save its state, and signals its providers nothing",
       %{tmp_dir: dir} do
    tofu =
      program(dir, """
      sleep 600 &
      echo $! > "$DIR/provider"
      trap 'sleep 1; echo saved > "$DIR/saved"; exit 1' TERM
      echo $$ > "$DIR/child"
      while :; do sleep 0.1; done
      """)

    start(dir, """
    held.(dir)
    EhosPlatform.CommandRunnerImpl.run(#{inspect(tofu)}, [])
    """)

    child(dir)
    stop(dir)

    assert status(dir) == "143\n"
    provider = read!(dir, "provider")
    assert running?(provider)
    kill(provider)
    assert File.read!(Path.join(dir, "saved")) == "saved\n"
    assert File.read!(Path.join(dir, "freed")) == "freed once the program ended\n"

    assert File.read!(Path.join(dir, "err")) ==
             "ehosctl was stopped. It ends the programs that it started, then exits.\n" <>
               "ehosctl waits up to 30 minutes for OpenTofu to finish what it started and save " <>
               "its state. Stop it again and it still waits.\n"
  end

  test "an OpenTofu that runs past the wait is left running, and the command frees nothing",
       %{tmp_dir: dir} do
    tofu = program(dir, "trap '' TERM\n" <> @child)

    start(
      dir,
      """
      held.(dir)
      EhosPlatform.CommandRunnerImpl.run(#{inspect(tofu)}, [])
      """,
      tofu: 1_000
    )

    child(dir)
    stop(dir)

    assert status(dir) == "143\n"
    tofu = child(dir)
    assert running?(tofu)
    kill(tofu)
    refute File.exists?(Path.join(dir, "freed"))

    assert dir |> Path.join("err") |> File.read!() |> String.split("\n") |> Enum.at(2) ==
             "OpenTofu still runs, as process #{tofu}, and saves its state when it ends. " <>
               "ehosctl exits without it, and frees nothing that OpenTofu may still need."
  end

  test "a command that answers a stop itself gets the stop instead", %{tmp_dir: dir} do
    start(dir, """
    :ok = Ehosctl.StopImpl.arm()
    File.write!(Path.join(dir, "armed"), "armed")
    receive do
      {Ehosctl.Stop, :stopped} -> System.halt(7)
    end
    """)

    read!(dir, "armed")
    stop(dir)

    assert status(dir) == "7\n"
    assert File.read!(Path.join(dir, "err")) == ""
  end

  defp start(dir, command, opts \\ []) do
    opts = Keyword.put(opts, :stop, Ehosctl.StopImpl)

    eval =
      ~S|{ok, _} = application:ensure_all_started(elixir), | <>
        ~S|'Elixir.Code':eval_string(unicode:characters_to_binary(os:getenv("CODE"))), halt(9).|

    paths =
      Enum.flat_map([:ehosctl, :ehos_platform], &["-pa", Application.app_dir(&1, "ebin")]) ++
        ["-pa", Path.join(:code.lib_dir(:elixir), "ebin")]

    vm =
      ~S("$ERL" -noshell ) <>
        Enum.map_join(paths, " ", &quoted/1) <>
        ~S( -eval "$EVAL" </dev/null >"$DIR/printed" 2>"$DIR/err"; echo $? >"$DIR/status")

    env = %{
      "ERL" => Path.join([:code.root_dir(), "bin", "erl"]),
      "EVAL" => eval,
      "CODE" => @vm <> command,
      "OPTS" => inspect(opts),
      "DIR" => dir,
      "PATH" => System.fetch_env!("PATH")
    }

    Port.open({:spawn_executable, "/bin/sh"}, [
      :binary,
      :exit_status,
      args: ["-c", vm],
      env: Enum.map(env, fn {name, value} -> {~c"#{name}", ~c"#{value}"} end)
    ])

    # A test that fails leaves no VM and no program of its own running.
    on_exit(fn -> for name <- ["vm", "child"], pid = read(dir, name), do: kill(pid) end)
    read!(dir, "vm")
  end

  defp quoted(word), do: "'" <> String.replace(word, "'", ~S('\'')) <> "'"

  # An executable named `tofu`, as the platform's pin of OpenTofu is.
  defp program(dir, script) do
    path = Path.join([dir, "bin", "tofu"])
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "#!/bin/sh\n" <> script)
    File.chmod!(path, 0o755)
    path
  end

  defp stop(dir), do: {_out, 0} = System.cmd("/bin/kill", ["-TERM", read!(dir, "vm")])

  defp status(dir), do: eventually(fn -> read(dir, "status") end, 400) <> "\n"

  defp child(dir), do: read!(dir, "child")

  defp running?(pid),
    do: match?({_out, 0}, System.cmd("/bin/kill", ["-0", pid], stderr_to_stdout: true))

  defp kill(pid), do: System.cmd("/bin/kill", ["-KILL", pid], stderr_to_stdout: true)

  defp read!(dir, name), do: eventually(fn -> read(dir, name) end)

  defp read(dir, name) do
    case File.read(Path.join(dir, name)) do
      {:ok, text} -> if String.trim(text) == "", do: nil, else: String.trim(text)
      {:error, :enoent} -> nil
    end
  end

  # What `fun` answers once it is neither `nil` nor `false`, asked each 50 ms.
  defp eventually(fun, left \\ 200)

  defp eventually(fun, 0), do: flunk("Never came: #{inspect(fun.())}")

  defp eventually(fun, left) do
    case fun.() do
      answer when answer in [nil, false] ->
        Process.sleep(50)
        eventually(fun, left - 1)

      answer ->
        answer
    end
  end
end
