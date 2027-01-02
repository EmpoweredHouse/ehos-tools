defmodule Ehosctl.Runner do
  @moduledoc """
  Running a program, as a way out (T-20): git for a checkout, mise for `init` and `verify`, the
  browser's opener, the keychain's tool. A test mocks it and reads the programs a command would
  run; none starts one unless it says so.
  """

  @typedoc """
  Where a program runs: `:cd`, its directory, and `:env`, variables added or, as `nil`, taken
  out.
  """
  @type opts :: [cd: Path.t(), env: [{String.t(), String.t() | nil}]]

  @doc """
  Runs `program` with `args` and waits for it, as `System.cmd/3` does with stderr merged into
  stdout: its output and exit status. Raises `ErlangError` when `program` cannot be started.
  """
  @callback run(program :: String.t(), args :: [String.t()], opts()) ::
              {output :: String.t(), status :: non_neg_integer()}

  @doc """
  Runs `program` with `args` and `env`, variables added or, as `nil`, taken out, and gives what
  it prints on stdout and stderr, as it prints it, to `fun` with `acc`, each part when it comes:
  `fun` returns the next `acc`. Returns the exit status and the last `acc`. Its standard input
  is ehosctl's own, the terminal's when a person runs it, so a question it asks can still be
  answered. Its output is a pipe, so a program that asks only when its output is a terminal, as
  mise does before it trusts a file, does not ask, and fails as it would unattended.
  """
  @callback streamed(
              program :: String.t(),
              args :: [String.t()],
              env :: [{String.t(), String.t() | nil}],
              acc :: term(),
              fun :: (binary(), term() -> term())
            ) :: {status :: non_neg_integer(), acc :: term()}

  @doc """
  Runs `program` with `args` in the foreground of the person's terminal, and returns its exit
  status: its standard input, output and error are a terminal that shows on the person's, and the
  keys that send a signal, such as Ctrl-C, reach it alone, not `ehosctl`. `env` adds variables,
  and takes out each one given as `nil`. For `psql` in `ehosctl db connect`, for the wait of
  `ehosctl db tunnel`, and for a passphrase that `age` asks for.

  A stop that reaches the caller while the program runs (`Ehosctl.Stop`) ends the program, and
  the person's terminal is given back as it was. The status is then the program's, and the stop
  is left in the caller's mailbox, so the caller can tell a stop from the program's own end.
  """
  @callback foreground(
              program :: String.t(),
              args :: [String.t()],
              env :: [{String.t(), String.t() | nil}]
            ) :: non_neg_integer()

  @doc """
  Runs `program` as `foreground/3` does, but all that its terminal shows, the echo of a key the
  person types among it, goes to `ehosctl`'s standard error, so its standard output keeps only
  what `ehosctl` printed. For the wait of `ehosctl db tunnel --json`, and for a passphrase that
  `age` asks for or makes under `--json` (`Ehosctl.SealedCopy`). A stop ends the program as in
  `foreground/3`.
  """
  @callback foreground_on_stderr(
              program :: String.t(),
              args :: [String.t()],
              env :: [{String.t(), String.t() | nil}]
            ) :: non_neg_integer()

  @typedoc """
  How one program of `c:piped/4` ended: its exit status, or 128 and the number of the signal that
  ended it, and what it printed on stderr. The status is `nil` when the time limit or a stop of
  `ehosctl` ended it.
  """
  @type ended :: {status :: non_neg_integer() | nil, stderr :: String.t()}

  @doc """
  Runs `source` and gives its stdout, any bytes, to the standard input of `sink`, and reads the
  same bytes on the way: for a copy that must be known whole. Each is a program and its
  arguments. `sink` writes its result itself, to a file it is given the name of, which only this
  user can read; its stdout goes nowhere. `source` reads nothing on its standard input. `env`
  adds variables for `sink` alone, so a passphrase in it does not reach `source`;
  `opts[:source_env]` adds some for `source` alone, as to read back a file that a passphrase opens.

  Returns how each ended, and how the program that copies the bytes between them did
  (`copier`), and the SHA-256 of the bytes, in lowercase hexadecimal. The bytes are whole only
  when all three statuses are 0: a sink cannot tell the end of its input from a source cut in the
  middle, and ends with 0.

  `opts[:idle]` (required) is the longest wait, in milliseconds, for the next bytes, and for the
  programs to end after the last ones. After it, every program is killed: each one still running
  has no status, and there is no SHA-256. A stop that reaches the caller (`Ehosctl.Stop`) kills
  them in the same way, and is left in the caller's mailbox, as in `c:foreground/3`.

  `opts[:while]` is a function and a number of milliseconds: a process of its own asks the function
  each time they passed, and once it answers `false`, every program is killed in the same way.

  `cut` says what killed them: `:idle`, `:stop`, `:while`, or `nil` when they ended by themselves.
  """
  @callback piped(
              source :: [String.t(), ...],
              sink :: [String.t(), ...],
              env :: [{String.t(), String.t()}],
              opts :: [
                idle: pos_integer(),
                source_env: [{String.t(), String.t()}],
                while: {(-> boolean()), every :: pos_integer()}
              ]
            ) :: %{
              source: ended(),
              copier: ended(),
              sink: ended(),
              sha256: String.t() | nil,
              cut: :idle | :stop | :while | nil
            }

  @impl_module Application.compile_env!(:ehosctl, [__MODULE__, :impl])

  @doc "The implementation the configuration chose."
  @spec current() :: module()
  def current, do: @impl_module
end

defmodule Ehosctl.RunnerImpl do
  @moduledoc """
  The `Ehosctl.Runner` that runs programs on this machine. A program it starts gets this
  process's environment without any `RELEASE_*` variable, `__BURRITO*` or `_IS_TTY`, which
  ehosctl's release sets: with `RELEASE_ROOT` set, `mix test` takes itself for a release, and an
  application refuses to start. A `RELEASE_*` variable the person exported is taken out too; one
  the caller sets is kept. `ROOTDIR` and `BINDIR` are kept, since every `erl` sets its own. Nor
  does it get a variable that `EhosPlatform.CommandRunnerImpl.withheld/0` names, the passphrase of
  an installation's state among them, unless the caller sets it.
  """

  @behaviour Ehosctl.Runner

  alias EhosPlatform.TmpDir

  @impl true
  def run(program, args, opts) do
    {env, opts} = Keyword.pop(opts, :env, [])
    System.cmd(program, args, [stderr_to_stdout: true, env: child_env(env)] ++ opts)
  end

  # `System.cmd/3` gives the program a pipe for stdin that nobody writes to, so a program that
  # asked a question would wait forever. `:in` reads the program's output and writes nothing to
  # it: its standard input stays this process's, the terminal when a person runs ehosctl, so a
  # question it asks can be answered. Its stderr is read with its stdout, in the order it wrote
  # them. The port reads as fast as the program writes, with no flow control: while stderr is
  # slow, a pipe into a paused pager, what is not printed yet waits in this process's mailbox.
  # Bounding it would need a reader that pauses the port, for a case no step's output makes large.
  @impl true
  def streamed(program, args, env, acc, fun) do
    port =
      Port.open({:spawn_executable, program}, [
        :in,
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: args,
        env: port_env(env)
      ])

    streaming(port, acc, fun)
  end

  defp streaming(port, acc, fun) do
    receive do
      {^port, {:data, printed}} -> streaming(port, fun.(printed, acc), fun)
      {^port, {:exit_status, status}} -> {status, acc}
    end
  end

  # Under Burrito, `ehosctl`'s standard output is a pipe to its launcher, and `psql` writes no
  # prompt when its output is not a terminal. And Ctrl-C sends SIGINT to the terminal's
  # foreground process group: the launcher and the VM, which both end at once (T-70), with every
  # tunnel. A port cannot give its program the person's terminal: OTP's `erl_child_setup` calls
  # `setsid()` for every program it starts, so the program has no controlling terminal, cannot
  # open `/dev/tty`, and cannot join the terminal's foreground, and no new session can take a
  # terminal that is already another session's (ehos-tools#976).
  # So the program runs under `script`, which opens a new pseudo-terminal, makes it the program's
  # controlling terminal, and copies between it and the person's terminal, which it puts in raw
  # mode: Ctrl-C comes to it as a key, and reaches the program alone. `script` comes with macOS
  # (BSD's) and with util-linux, which most Linux distributions install; the two take different
  # arguments.
  @script "/usr/bin/script"

  @impl true
  def foreground(program, args, env) do
    {script_args, env} = script(:os.type(), program, args, env)
    run_script(@script, script_args, env)
  end

  # `script` writes all that its pseudo-terminal shows to its own standard output, from its start:
  # also the echo of keys that the person typed while ehosctl worked. So a shell makes
  # `ehosctl`'s standard error that output before `script` runs. A missing `script` raises here,
  # as in `foreground/3`: the shell would only exit with 127.
  @impl true
  def foreground_on_stderr(program, args, env) do
    File.exists?(@script) or raise ErlangError, original: :enoent
    {script_args, env} = script(:os.type(), program, args, env)
    run_script("/bin/sh", ["-c", ~S(exec "$0" "$@" >&2), @script | script_args], env)
  end

  # The port is named in this process's dictionary while `script` runs, under `script_key/0`:
  # `foreground_on_stderr/3` starts `script` through `/bin/sh`, so the port's name does not say so,
  # and a stop of `ehosctl` (`Ehosctl.StoppingImpl`) must end its program, not `script`. The key
  # holds `:opening` while the port opens, so that a stop in that moment knows it too.
  defp run_script(executable, args, env) do
    Process.put(script_key(), :opening)

    try do
      port =
        Port.open(
          {:spawn_executable, executable},
          [:nouse_stdio, :exit_status, args: args, env: port_env(env)]
        )

      Process.put(script_key(), port)
      running(port, Port.info(port, :os_pid))
    after
      Process.delete(script_key())
    end
  end

  @doc """
  The key of the calling process's dictionary that holds the port of the `script` that
  `foreground/3` or `foreground_on_stderr/3` runs, while it runs, and `:opening` while it opens.
  """
  @spec script_key() :: atom()
  def script_key, do: :"Elixir.Ehosctl.RunnerImpl.script"

  # A `script` that has already ended has no pid left to read: only its status is waited for, and
  # a stop stays for the caller.
  defp running(port, nil) do
    receive do
      {^port, {:exit_status, status}} -> status
    end
  end

  defp running(port, {:os_pid, script}), do: running_script(port, script)

  defp running_script(port, script) do
    receive do
      {^port, {:exit_status, status}} -> status
      {Ehosctl.Stop, :stopped} -> stopping(port, script)
    end
  end

  # A stop (`Ehosctl.Stop`) ends the program with SIGTERM to its process group, which `script`
  # made it lead, so a pager or a shell that it started ends with it. SIGTERM, and SIGKILL after
  # a deadline, go to `script` itself only when no program came within 2 seconds: either ends
  # BSD's `script` before it gives the person's terminal back, and leaves it raw. After the
  # deadline, a program that ignores SIGTERM gets SIGKILL, and `script`, which then gives the
  # terminal back as after any end of its program, gets SIGKILL only if it has not ended after a
  # second deadline: a killed `script` leaves the terminal raw. A `script` that has ended before
  # its program is found gets no signal, since its pid may be another process's by now. The stop
  # is sent again once `script` has ended, for the caller.
  @stop_deadline_ms 5_000
  @script_deadline_ms 2_000

  defp stopping(port, script) do
    status =
      case program_of(port, script) do
        {:ended, status} -> status
        {:found, program} -> ending(port, script, program)
      end

    send(self(), {Ehosctl.Stop, :stopped})
    status
  end

  defp ending(port, script, program) do
    signal("-TERM", group(program, script))
    timer = Process.send_after(self(), {__MODULE__, :program}, @stop_deadline_ms)
    {status, timer} = stopped(port, script, program, timer)
    Process.cancel_timer(timer)

    receive do
      {__MODULE__, _deadline} -> :ok
    after
      0 -> :ok
    end

    status
  end

  defp stopped(port, script, program, timer) do
    receive do
      {^port, {:exit_status, status}} ->
        {status, timer}

      {__MODULE__, :program} ->
        signal("-KILL", group(program, script))
        stopped(port, script, program, script_deadline(program, timer))

      {__MODULE__, :script} ->
        signal("-KILL", Integer.to_string(script))
        stopped(port, script, program, timer)

      {Ehosctl.Stop, :stopped} ->
        stopped(port, script, program, timer)
    end
  end

  # With no program, `script` itself has had SIGKILL already.
  defp script_deadline(nil, timer), do: timer

  defp script_deadline(_program, _timer),
    do: Process.send_after(self(), {__MODULE__, :script}, @script_deadline_ms)

  defp group(nil, script), do: Integer.to_string(script)
  defp group(program, _script), do: "-" <> Integer.to_string(program)

  # A signal to a process that has already ended, or to a group that has none left, fails with
  # nothing to do.
  defp signal(signal, target),
    do:
      System.cmd("/bin/kill", [signal, "--", target],
        stderr_to_stdout: true,
        env: child_env([])
      )

  # The program `script` started, asked for again for up to 2 seconds while `script` has not
  # started it yet: `{:found, nil}` when it never comes, and `{:ended, status}` as soon as
  # `script` has ended, so that its pid, which may be another process's by then, gets no signal.
  # On Linux it is read from `/proc`, where `ps` may be BusyBox's; on macOS from `ps`.
  defp program_of(port, script, tries \\ 40)
  defp program_of(_port, _script, 0), do: {:found, nil}

  defp program_of(port, script, tries) do
    receive do
      {^port, {:exit_status, status}} -> {:ended, status}
    after
      0 -> child_of(port, script, tries)
    end
  end

  defp child_of(port, script, tries) do
    case Enum.find(processes(), fn {_pid, parent} -> parent == script end) do
      {pid, _parent} -> {:found, pid}
      nil -> again(port, script, tries)
    end
  end

  defp again(port, script, tries) do
    receive do
      {^port, {:exit_status, status}} -> {:ended, status}
    after
      50 -> program_of(port, script, tries - 1)
    end
  end

  @doc """
  The id and the parent's id of each process of this machine. `Ehosctl.StoppingImpl` finds the
  program that `script` runs for `foreground/3` through it.
  """
  @spec processes() :: [{pid :: pos_integer(), parent :: non_neg_integer()}]
  def processes do
    if File.dir?("/proc/self"), do: proc_processes(), else: ps_processes()
  end

  defp proc_processes do
    for name <- File.ls!("/proc"),
        {pid, ""} <- [Integer.parse(name)],
        {:ok, stat} <- [File.read("/proc/#{name}/stat")],
        [_all, parent] <- [Regex.run(~r/\A.*\) \S+ (\d+)/s, stat)],
        do: {pid, String.to_integer(parent)}
  end

  defp ps_processes do
    # A `ps` that fails lists nothing: the caller then signals what it knows without it.
    listed =
      case System.cmd("/bin/ps", ["-A", "-o", "pid=,ppid="], env: child_env([])) do
        {listed, 0} -> listed
        {_output, _status} -> ""
      end

    for line <- String.split(listed, "\n", trim: true),
        [pid, parent] <- [String.split(line)],
        do: {String.to_integer(pid), String.to_integer(parent)}
  end

  # No typescript is kept (`/dev/null`), and `script` says nothing of its own (`-q`). BSD's
  # `script` runs the program itself, and returns its exit status, or the number of the signal
  # that ended it. util-linux's runs a command line in `$SHELL`, and with `-e` returns the exit
  # status, or 128 and the signal's number. That shell is `/bin/sh`, not the person's: their
  # shell reads its own files before it runs the line (fish's config.fish, zsh's .zshenv), which
  # could set a libpq variable over the session's, and it may not read the line as `sh` does.
  # The line gives the program the person's `SHELL` back, which psql's `\!` starts.
  defp script({:unix, :darwin}, program, args, env),
    do: {["-q", "/dev/null", program | args], env}

  defp script({:unix, _linux}, program, args, env) do
    line =
      shell(List.keyfind(env, "SHELL", 0)) <>
        "exec " <> Enum.map_join([program | args], " ", &quoted/1)

    {["-q", "-e", "-c", line, "/dev/null"], List.keystore(env, "SHELL", 0, {"SHELL", "/bin/sh"})}
  end

  defp shell(nil), do: shell({"SHELL", System.get_env("SHELL")})
  defp shell({"SHELL", nil}), do: "unset SHELL; "
  defp shell({"SHELL", value}), do: "SHELL=" <> quoted(value) <> "; export SHELL; "

  # In single quotes, with each single quote closed, escaped and reopened, as `sh` reads it.
  defp quoted(word), do: "'" <> String.replace(word, "'", ~S('\'')) <> "'"

  # A port gives one status and mixes stderr into the bytes or loses it, so `sh` runs the three
  # programs and writes the status and the stderr of each into a private directory. `tee` copies
  # the bytes to the port, which this process hashes: `ehosctl` does not pass them on itself, since
  # a port cannot close a program's standard input and then wait for its status. `sh` holds the
  # sink's variables in its environment, never in its arguments, which every user can list. As in
  # `streamed/5`, the port has no flow control; hashing keeps ahead of what encrypts the bytes.
  @impl true
  def piped(source, sink, env, opts) do
    idle = Keyword.fetch!(opts, :idle)
    source_env = Keyword.get(opts, :source_env, [])

    TmpDir.with_tmp_dir("ehos-pipe", fn dir ->
      port =
        Port.open({:spawn_executable, "/bin/sh"}, [
          :in,
          :binary,
          :eof,
          :exit_status,
          args: ["-c", pipeline(source, sink, {source_env, env}), "sh", dir],
          env: port_env(source_env ++ env)
        ])

      {:os_pid, group} = Port.info(port, :os_pid)
      watch = watched(opts[:while])
      {sha256, cut} = hashed(port, {group, watch}, idle, :crypto.hash_init(:sha256))
      unwatched(watch)

      %{
        source: ended(dir, "source"),
        copier: ended(dir, "copier"),
        sink: ended(dir, "sink"),
        sha256: sha256,
        cut: cut
      }
    end)
  end

  # `umask` makes the file the sink writes private. Each program runs in a subshell of its own, so
  # what `unset` takes out stays with the sink. File descriptor 3 is the port, for `tee` alone.
  defp pipeline(source, sink, {source_env, sink_env}) do
    programs = [
      noted("source", unset(sink_env) <> command(source) <> " </dev/null 3>&-"),
      noted("copier", unset(source_env ++ sink_env) <> "tee /dev/fd/3"),
      noted("sink", unset(source_env) <> command(sink) <> " >/dev/null 3>&-")
    ]

    "umask 077; { " <> Enum.join(programs, " | ") <> "; } 3>&1"
  end

  defp unset(env), do: Enum.map_join(env, fn {name, _value} -> "unset #{name}; " end)

  defp command(words), do: Enum.map_join(words, " ", &quoted/1)

  defp noted(name, script),
    do: ~s[{ (#{script}) 2>"$1/#{name}.stderr"; echo $? >"$1/#{name}.status"; }]

  # One message at most, so that it does not start the idle time again.
  defp watched(nil), do: {nil, make_ref()}

  defp watched({goes_on?, every}) do
    caller = self()
    watch = make_ref()

    {:ok, watcher} =
      Task.start(fn ->
        Process.monitor(caller)
        watching(caller, watch, {goes_on?, every})
      end)

    {watcher, watch}
  end

  defp watching(caller, watch, {goes_on?, every} = asked) do
    receive do
      {:DOWN, _ref, :process, _caller, _reason} -> :ok
    after
      every ->
        if goes_on?.(), do: watching(caller, watch, asked), else: send(caller, {watch, :over})
    end
  end

  # Waited for, so that no late message of it stays in this process's mailbox.
  defp unwatched({nil, _watch}), do: :ok

  defp unwatched({watcher, watch}) do
    ended = Process.monitor(watcher)
    Process.exit(watcher, :kill)

    receive do
      {:DOWN, ^ended, :process, _watcher, _reason} -> :ok
    end

    receive do
      {^watch, :over} -> :ok
    after
      0 -> :ok
    end
  end

  # The end of the bytes and the exit of `sh` come in either order.
  defp hashed(port, {group, {_watcher, watch}} = running, idle, hash) do
    receive do
      {^port, {:data, bytes}} -> hashed(port, running, idle, :crypto.hash_update(hash, bytes))
      {^port, :eof} -> exited(port, running, idle, hash)
      {Ehosctl.Stop, :stopped} -> killed_on_stop(port, group)
      {^watch, :over} -> killed(port, group, :while)
    after
      idle -> killed(port, group, :idle)
    end
  end

  defp exited(port, {group, {_watcher, watch}}, idle, hash) do
    receive do
      {^port, {:exit_status, _status}} ->
        Port.close(port)
        {hash |> :crypto.hash_final() |> Base.encode16(case: :lower), nil}

      {Ehosctl.Stop, :stopped} ->
        killed_on_stop(port, group)

      {^watch, :over} ->
        killed(port, group, :while)
    after
      idle -> killed(port, group, :idle)
    end
  end

  # The stop is sent again, for the caller.
  defp killed_on_stop(port, group) do
    cut = killed(port, group, :stop)
    send(self(), {Ehosctl.Stop, :stopped})
    cut
  end

  # OTP starts a port's program in a session of its own, so `sh` leads the process group that
  # holds the three programs, and no other. There is no SHA-256 of bytes that were cut.
  defp killed(port, group, cut) do
    {_printed, _status} =
      System.cmd("/bin/sh", ["-c", ~s(kill -KILL "-$1"), "sh", Integer.to_string(group)],
        stderr_to_stdout: true
      )

    receive do
      {^port, {:exit_status, _status}} -> :ok = forgotten(port)
    end

    {nil, cut}
  end

  # What the killed programs had already written stays in this process's mailbox otherwise.
  defp forgotten(port) do
    receive do
      {^port, _late} -> forgotten(port)
    after
      0 ->
        Port.close(port)
        :ok
    end
  end

  # A program the time limit or a stop ended wrote no status: `sh`, which writes it, was killed too.
  defp ended(dir, name) do
    status =
      case File.read(Path.join(dir, name <> ".status")) do
        {:ok, written} -> written |> String.trim() |> Integer.parse() |> status()
        {:error, :enoent} -> nil
      end

    {status, stderr(File.read(Path.join(dir, name <> ".stderr")))}
  end

  defp status({status, ""}), do: status
  defp status(:error), do: nil

  # Read as text for a person: a byte that is not UTF-8 would fail the message it goes in.
  defp stderr({:ok, printed}), do: String.replace_invalid(printed)
  defp stderr({:error, :enoent}), do: ""

  # This is the edge of the machine, so it reads this process's environment itself, not through
  # `Ehosctl.SystemEnv`: what it takes out is what the program would otherwise inherit.
  defp child_env(env) do
    set = MapSet.new(env, &elem(&1, 0))

    released =
      for {name, _value} <- System.get_env(),
          withheld?(name) and not MapSet.member?(set, name),
          do: {name, nil}

    released ++ env
  end

  # The release's own variables, and those `ehos_platform`'s runner withholds, the passphrase of
  # an installation's state among them, which no program ehosctl starts needs (ehos-tools#1106).
  defp withheld?(name),
    do:
      String.starts_with?(name, ["RELEASE_", "__BURRITO"]) or name == "_IS_TTY" or
        name in EhosPlatform.CommandRunnerImpl.withheld()

  defp port_env(env),
    do:
      Enum.map(child_env(env), fn {name, value} ->
        {String.to_charlist(name), port_value(value)}
      end)

  defp port_value(nil), do: false
  defp port_value(value), do: String.to_charlist(value)
end
