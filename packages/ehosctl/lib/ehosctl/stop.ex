defmodule Ehosctl.Stop do
  @moduledoc """
  Tells a command that `ehosctl` was asked to stop, so that it can clean up before it exits:
  `ehosctl db tunnel` and `ehosctl db connect` end their data session, as after Ctrl-C, and
  `ehosctl server backup` removes its pod and frees the installation's Lease.
  Every other command has `Ehosctl.Stopping`'s answer: it ends the programs the command started,
  frees the installation's Lease, and exits 143.

  A stop is SIGTERM to the VM, or the end of the process that started it. Burrito's launcher,
  whose pid a shell's `$!` and a process manager hold, starts the VM as its child and passes on no
  signal, so `kill $!` ends the launcher alone, and the VM sees only that its parent is gone
  ([T-62](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0062-ehosctl-db-cleans-up-on-a-stop-in-the-vm-which-handles-sigterm-and-watches-its-parent.md)).
  """

  @doc """
  Starts to tell the calling process each stop, as the message `{Ehosctl.Stop, :stopped}`, and
  returns `:ok`. From then on, SIGTERM no longer stops the VM by itself: the caller decides when
  to exit. It stays so while the caller lives, so a command that is stopped twice, or while it
  cleans up, finishes its cleanup. A process that arms later takes the stops over while it lives:
  a command that answers a stop itself, in place of `Ehosctl.Stopping`.
  """
  @callback arm() :: :ok

  @impl_module Application.compile_env!(:ehosctl, [__MODULE__, :impl])

  @doc """
  Whether the calling process, which called `c:arm/0`, was told a stop that it has not read yet.
  The stop is read here, so the next call answers no, unless another one came.
  """
  @spec stopped?() :: boolean()
  def stopped? do
    receive do
      {__MODULE__, :stopped} -> true
    after
      0 -> false
    end
  end

  @doc "The implementation the configuration chose."
  @spec current() :: module()
  def current, do: @impl_module
end

defmodule Ehosctl.StopImpl do
  @moduledoc """
  The `Ehosctl.Stop` of this machine. One process of the VM takes SIGTERM from OTP's signal
  server, in place of OTP's handler, which stops the VM, and watches the VM's parent with a shell
  loop that ends when the parent changes. Either is a stop, told to the last caller of `arm/0`
  that still lives: `Ehosctl.Stopping`'s, which every command of the binary has, until a command
  that answers a stop itself, such as `ehosctl db tunnel`, arms too. When every caller has ended,
  OTP's handler comes back.
  """

  @behaviour Ehosctl.Stop

  alias Ehosctl.StopImpl.Handler

  @name __MODULE__.Watcher

  # A watcher that fails before it is armed raises here, rather than leaving the command waiting.
  @impl true
  def arm do
    case Process.whereis(@name) do
      nil -> started(self(), make_ref())
      watcher -> taken(watcher, self(), make_ref())
    end
  end

  defp started(caller, ref) do
    {watcher, monitor} = spawn_monitor(fn -> watch(caller, ref) end)

    receive do
      {^ref, :armed} ->
        Process.demonitor(monitor, [:flush])
        :ok

      # Another caller started a watcher first: this caller joins it.
      {:DOWN, ^monitor, :process, ^watcher, :registered} ->
        arm()

      {:DOWN, ^monitor, :process, ^watcher, reason} ->
        raise "ehosctl could not watch for a stop: #{inspect(reason)}"
    end
  end

  defp taken(watcher, caller, ref) do
    monitor = Process.monitor(watcher)
    send(watcher, {:arm, caller, ref})

    receive do
      {^ref, :armed} ->
        Process.demonitor(monitor, [:flush])
        :ok

      # It ended with its last caller, before it read this one: a new watcher starts.
      {:DOWN, ^monitor, :process, ^watcher, _reason} ->
        arm()
    end
  end

  # The handler is supervised by this process, so OTP's signal server tells it when the handler
  # fails; and a SIGTERM that then reaches no handler would stop nothing, so a failure is a stop.
  defp watch(caller, ref) do
    registered(@name)
    Process.flag(:trap_exit, true)

    :ok =
      :gen_event.swap_sup_handler(
        :erl_signal_server,
        {:erl_signal_handler, :swap},
        {Handler, self()}
      )

    parent = watch_parent()
    watching(parent)
    send(caller, {ref, :armed})
    loop([{caller, Process.monitor(caller)}], parent)
  end

  defp registered(name) do
    Process.register(self(), name)
  rescue
    ArgumentError -> exit(:registered)
  end

  # The command goes on only once the loop has read the parent it watches: a launcher that ends
  # after that is a stop. A loop that ended at once leaves its exit for `loop/2`, as a stop.
  defp watching(parent) do
    receive do
      {^parent, {:data, _watching}} -> :ok
      {^parent, {:exit_status, _status}} = ended -> send(self(), ended)
    end
  end

  # `callers` holds the last caller first, with its monitor, and a stop goes to it alone.
  defp loop(callers, parent) do
    receive do
      {Handler, :sigterm} ->
        stopped(callers, parent)

      {^parent, {:exit_status, _status}} ->
        stopped(callers, nil)

      {:gen_event_EXIT, Handler, _reason} ->
        stopped(callers, parent)

      {:arm, caller, ref} ->
        send(caller, {ref, :armed})
        loop([{caller, Process.monitor(caller)} | callers], parent)

      {:DOWN, monitor, :process, _caller, _reason} ->
        callers |> List.keydelete(monitor, 1) |> left(parent)

      _other ->
        loop(callers, parent)
    end
  end

  defp left([], _parent), do: restore()
  defp left(callers, parent), do: loop(callers, parent)

  # OTP's handler comes back unsupervised: a swap would keep this process as its supervisor, and
  # OTP's signal server would drop it when this process ends. It is added before this handler goes,
  # so that no SIGTERM comes when neither is there. The name goes first, so that a caller that arms
  # from now on starts a watcher of its own.
  defp restore do
    Process.unregister(@name)
    :ok = :gen_event.add_handler(:erl_signal_server, :erl_signal_handler, [])
    :gen_event.delete_handler(:erl_signal_server, Handler, :restored)
  end

  defp stopped([{caller, _monitor} | _callers] = callers, parent) do
    send(caller, {Ehosctl.Stop, :stopped})
    loop(callers, parent)
  end

  # The VM's parent is read where every system has it: `/proc` on Linux, where `ps` may be
  # BusyBox's, which takes no `-p`; `ps` on macOS. The loop ends when the parent is no longer the
  # one it first read, or when the VM is gone. A first parent of 1 is watched like any other: in a
  # container, the launcher is process 1, and a launcher that ended before ehosctl started to
  # watch looks the same. It asks again each second: an exit that the parent's death would send
  # does not exist, and `kill -0` still finds a parent that ended until its own parent reaps it.
  @parent ~S"""
  parent() {
    if [ -r "/proc/$1/stat" ]; then
      sed 's/.*) [^ ]* \([0-9]*\).*/\1/' "/proc/$1/stat"
    else
      ps -o ppid= -p "$1" 2>/dev/null | tr -d ' '
    fi
  }
  first=$(parent "$1") && [ -n "$first" ] || exit 0
  echo watching
  while now=$(parent "$1") && [ "$now" = "$first" ]; do sleep 1; done
  """

  defp watch_parent do
    Port.open({:spawn_executable, "/bin/sh"}, [
      :exit_status,
      args: ["-c", @parent, "ehosctl-stop", System.pid()]
    ])
  end
end

defmodule Ehosctl.StopImpl.Handler do
  @moduledoc false
  # In OTP's signal server in place of `erl_signal_handler`: SIGTERM goes to the process that
  # watches for a stop; SIGUSR1 and SIGQUIT halt the VM as OTP's handler does.

  @behaviour :gen_event

  @impl true
  def init({watcher, _swapped}), do: {:ok, watcher}

  @impl true
  def handle_event(:sigterm, watcher) do
    send(watcher, {__MODULE__, :sigterm})
    {:ok, watcher}
  end

  def handle_event(:sigusr1, watcher) do
    :erlang.halt(~c"Received SIGUSR1")
    {:ok, watcher}
  end

  def handle_event(:sigquit, watcher) do
    :erlang.halt()
    {:ok, watcher}
  end

  def handle_event(_signal, watcher), do: {:ok, watcher}

  @impl true
  def handle_call(_request, watcher), do: {:ok, :ok, watcher}

  @impl true
  def handle_info(_message, watcher), do: {:ok, watcher}

  @impl true
  def terminate(_reason, _watcher), do: :ok
end
