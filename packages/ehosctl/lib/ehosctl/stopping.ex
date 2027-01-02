defmodule Ehosctl.Stopping do
  @moduledoc """
  What a command of the binary does when `ehosctl` is stopped (`Ehosctl.Stop`), unless it answers
  a stop itself, as `ehosctl db tunnel` does: it ends the programs the command started, frees the
  installation's Lease that the command holds, and exits 143
  ([T-72](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0072-a-stopped-ehosctl-ends-the-programs-its-command-started-then-frees-its-lease-and-exits-143.md)).

  The command itself is suspended first, with the tasks it started, so that it starts no other
  program and changes nothing more. Its programs get SIGTERM: each one's process group, since
  `erl_child_setup` gives each a session of its own, which a signal to `ehosctl` does not reach.
  OpenTofu alone gets it to its own process, once: its providers, in its group, finish what they
  started, and OpenTofu saves its state; a second signal would make it exit at once. A program
  other than OpenTofu still running after 10 seconds gets SIGKILL. OpenTofu never does: `ehosctl`
  waits up to 30 minutes for it, and if it still runs then, exits without it and keeps the Lease,
  which then expires. The Lease is freed only once no program the command started runs.
  """

  @doc """
  Starts to answer each stop of `ehosctl` for the process `command`, and returns `:ok` once it
  does. `opts` may name `:stop`, the `Ehosctl.Stop` that tells a stop, and `:others` and `:tofu`,
  the milliseconds to wait for a program to end after SIGTERM: 10 seconds, and 30 minutes for
  OpenTofu.
  """
  @callback start(command :: pid(), opts :: keyword()) :: :ok

  @impl_module Application.compile_env!(:ehosctl, [__MODULE__, :impl])

  @doc """
  Tells the answer to a stop that the command holds something that `free` frees, such as the
  installation's Lease, and that `keeper`, the process that keeps it, must run on until then.
  Returns the reference that `c:released/1` takes. Where nothing answers a stop, it tells nothing.
  """
  @callback holding(keeper :: pid(), free :: (-> term())) :: reference()

  @doc "Tells the answer to a stop that the command freed what `c:holding/2` named."
  @callback released(reference()) :: :ok

  @doc "The implementation the configuration chose."
  @spec current() :: module()
  def current, do: @impl_module
end

defmodule Ehosctl.StoppingImpl do
  @moduledoc """
  The `Ehosctl.Stopping` of this machine: a process of its own, registered under this module's
  name, which `holding/2` tells what the command holds.
  """

  @behaviour Ehosctl.Stopping

  @others 10_000
  @tofu 30 * 60_000
  @every 100
  @tofu_every 1_000
  @killed 5_000

  @impl true
  def holding(keeper, free) do
    ref = make_ref()
    tell({:hold, ref, keeper, free})
    ref
  end

  @impl true
  def released(ref), do: tell({:release, ref})

  defp tell(message) do
    case Process.whereis(__MODULE__) do
      nil -> :ok
      answerer -> send(answerer, message) && :ok
    end
  end

  @impl true
  def start(command, opts) do
    caller = self()
    ref = make_ref()

    {answerer, monitor} =
      spawn_monitor(fn ->
        Process.register(self(), __MODULE__)
        :ok = Keyword.get_lazy(opts, :stop, &Ehosctl.Stop.current/0).arm()
        send(caller, {ref, :answering})

        waiting(%{
          command: command,
          held: [],
          others: Keyword.get(opts, :others, @others),
          tofu: Keyword.get(opts, :tofu, @tofu)
        })
      end)

    receive do
      {^ref, :answering} ->
        Process.demonitor(monitor, [:flush])
        :ok

      {:DOWN, ^monitor, :process, ^answerer, reason} ->
        raise "ehosctl could not answer a stop: #{inspect(reason)}"
    end
  end

  defp waiting(state) do
    receive do
      {Ehosctl.Stop, :stopped} -> answer(state)
      message -> state |> noted(message) |> waiting()
    end
  end

  defp noted(state, {:hold, ref, keeper, free}),
    do: %{state | held: state.held ++ [{ref, keeper, free}]}

  defp noted(state, {:release, ref}), do: %{state | held: List.keydelete(state.held, ref, 0)}
  defp noted(state, _other), do: state

  # However the answer ends, the VM exits: a stop is never left unanswered.
  @spec answer(map()) :: no_return()
  defp answer(state) do
    ending(state)
  after
    System.halt(143)
  end

  defp ending(state) do
    IO.puts(:stderr, "ehosctl was stopped. It ends the programs that it started, then exits.")
    suspended = suspended(state.command, keepers(state), [])
    # What the command said it holds before it was suspended, which the answer had not read yet:
    # the process that keeps it runs on.
    state = read(state)
    suspended = resumed(suspended, keepers(state))
    {tofu, others} = suspended |> children() |> Enum.split_with(& &1.tofu?)

    Enum.each(others, &signal("-TERM", &1.target))
    Enum.each(tofu, &signal("-TERM", &1.own))
    if tofu != [], do: IO.puts(:stderr, waiting_for_tofu(state.tofu))

    killed = ended(others, deadline(state.others), @every)
    Enum.each(killed, &signal("-KILL", &1.target))
    # The groups whose first program ended, for what it started in its group and left. Only a
    # program that makes a group of its own could take a group's id, and none does within these
    # few seconds. A `script`'s program is left out: once `script` has ended, the program found
    # for it may be another process's.
    others |> Enum.reject(& &1.script?) |> Enum.each(&signal("-KILL", &1.target))
    # SIGKILL is sent, not yet done: a program in the middle of a write ends once it is out of it.
    killed = ended(killed, deadline(@killed), @every)
    freed(ended(tofu, deadline(state.tofu), @tofu_every), killed, state.held)
  end

  defp waiting_for_tofu(limit),
    do:
      "ehosctl waits up to #{div(limit, 60_000)} minutes for OpenTofu to finish what it " <>
        "started and save its state. Stop it again and it still waits."

  defp keepers(state), do: Enum.map(state.held, &elem(&1, 1))

  defp resumed(suspended, keepers) do
    {kept, suspended} = Enum.split_with(suspended, &(&1 in keepers))
    Enum.each(kept, &resume/1)
    suspended
  end

  # A keeper that ended while it was suspended has nothing to resume.
  defp resume(pid) do
    :erlang.resume_process(pid)
  rescue
    ArgumentError -> false
  end

  defp read(state) do
    receive do
      {:hold, _ref, _keeper, _free} = message -> state |> noted(message) |> read()
      {:release, _ref} = message -> state |> noted(message) |> read()
    after
      0 -> state
    end
  end

  # The command and the tasks it started, which name it among their callers, but not a process
  # that keeps what the command holds: the Lease's renewer renews it until it is freed. Asked
  # again until a pass finds no other, since a task started while the command was read has not
  # been suspended yet.
  defp suspended(command, keepers, done) do
    found =
      for pid <- [command | Process.list()],
          pid != self(),
          pid not in keepers,
          pid not in done,
          pid == command or command in callers(pid),
          uniq: true,
          do: pid

    case Enum.filter(found, &suspend/1) do
      [] -> done
      more -> suspended(command, keepers, done ++ more)
    end
  end

  defp callers(pid) do
    case Process.info(pid, :dictionary) do
      {:dictionary, dictionary} -> Keyword.get(dictionary, :"$callers", [])
      nil -> []
    end
  end

  # A process that ended meanwhile is not suspended, and has nothing to end.
  defp suspend(pid) do
    :erlang.suspend_process(pid)
  rescue
    ArgumentError -> false
  end

  # The programs the suspended processes started: each one's port, whose end says that the
  # program ended, its process id, and where its signal goes, read once, while the program runs.
  defp children(suspended) do
    for port <- Port.list(),
        {:connected, owner} <- [Port.info(port, :connected)],
        owner in suspended,
        {:os_pid, pid} when is_integer(pid) <- [Port.info(port, :os_pid)],
        {:name, name} <- [Port.info(port, :name)] do
      script? = script?(owner, port)

      %{
        port: port,
        own: Integer.to_string(pid),
        tofu?: Path.basename(List.to_string(name)) == "tofu",
        script?: script?,
        target: target(port, pid, script?)
      }
    end
  end

  defp script?(owner, port) do
    case Process.info(owner, :dictionary) do
      {:dictionary, dictionary} -> dictionary[Ehosctl.RunnerImpl.script_key()] in [port, :opening]
      nil -> false
    end
  end

  # `Ehosctl.Runner.foreground/3` runs its program under `script`, which gives the person's
  # terminal back when its program ends, and leaves it raw when `script` itself gets a signal: so
  # the signal goes to the group of the program that `script` started, waited for up to 2 seconds,
  # as `Ehosctl.RunnerImpl` waits for it. A `script` that ended meanwhile gets none.
  @script_start 2_000

  defp target(_port, pid, false), do: "-#{pid}"
  defp target(port, pid, true), do: program_of(port, pid, deadline(@script_start))

  defp program_of(port, script, deadline) do
    program = Enum.find(Ehosctl.RunnerImpl.processes(), &(elem(&1, 1) == script))

    cond do
      Port.info(port) == nil -> nil
      program != nil -> "-#{elem(program, 0)}"
      now() >= deadline -> "-#{script}"
      true -> again(port, script, deadline)
    end
  end

  defp again(port, script, deadline) do
    Process.sleep(50)
    program_of(port, script, deadline)
  end

  defp deadline(milliseconds), do: now() + milliseconds
  defp now, do: System.monotonic_time(:millisecond)

  # The programs of `children` that still run at `deadline`, asked every `every` milliseconds.
  defp ended(children, deadline, every) do
    running = Enum.filter(children, &running?/1)

    if running == [] or now() >= deadline do
      running
    else
      Process.sleep(every)
      ended(running, deadline, every)
    end
  end

  # A program's port closes once the program has ended, whatever its process id has become since;
  # it stays open while a program that it started holds its output, as a shell's `&` does, though
  # it ended: its parent, `erl_child_setup`, reaps it as it ends, so it is then no process.
  defp running?(child),
    do: Port.info(child.port) != nil and match?({_output, 0}, signal("-0", child.own))

  defp freed([], [], held), do: Enum.each(held, fn {_ref, _keeper, free} -> free_one(free) end)

  defp freed([], killed, _held) do
    pids = Enum.map_join(killed, ", ", & &1.own)

    IO.puts(
      :stderr,
      "A program that ehosctl started still runs after SIGKILL, as process #{pids}. ehosctl " <>
        "exits without it, and frees nothing. The Lease of the installation expires in 2 minutes."
    )
  end

  defp freed(tofu, _killed, _held) do
    pids = Enum.map_join(tofu, ", ", & &1.own)

    IO.puts(
      :stderr,
      "OpenTofu still runs, as process #{pids}, and saves its state when it ends. ehosctl " <>
        "exits without it, and frees nothing that OpenTofu may still need."
    )
  end

  @unfreed "ehosctl could not free the Lease of the installation. The Lease expires in 2 minutes."

  # A Lease that cannot be freed expires: the answer goes on to exit. What was raised is not
  # shown, as `Ehosctl.Application.run/2` shows none: it may hold a credential.
  defp free_one(free) do
    free.()
  rescue
    _exception ->
      IO.puts(:stderr, @unfreed)
  catch
    _kind, _reason -> IO.puts(:stderr, @unfreed)
  end

  # A signal to a process that has already ended, or to a group that has none left, fails with
  # nothing to do.
  # `kill` gets none of the secrets that no program ehosctl starts gets.
  defp signal(_signal, nil), do: :ok

  defp signal(signal, target) do
    env = Enum.map(EhosPlatform.CommandRunnerImpl.withheld(), &{&1, nil})
    System.cmd("/bin/kill", [signal, "--", target], stderr_to_stdout: true, env: env)
  end
end
