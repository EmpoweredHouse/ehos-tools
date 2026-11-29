defmodule EhosBus.TestProxy do
  @moduledoc """
  A stand-in for an application's bus proxy, for the adapter's tests: Bandit on the loopback
  address, serving the three calls of eh-os D-210 from memory.

  - Every name may be published, with any field, and each is kept as a stream from its first
    message.
  - A durable consumer is made by its first fetch, and takes its name's stream from the start, as
    the operator makes one before an application polls it. One poll at a time for each consumer
    and name; a second is answered `503 busy`.
  - A message handed out and not acknowledged within `:ack_wait` milliseconds is handed out again,
    with a new acknowledgement; any of them acknowledges it.
  - A request without `content-length` is answered `411`, as the proxy does.
  - `fail/4` makes the next requests to a path answer a status, to show what the adapter does.
  """

  use GenServer

  @doc "Starts the proxy under the test's supervisor; answers it and its address."
  @spec start(keyword()) :: {pid(), String.t()}
  def start(opts \\ []) do
    server = ExUnit.Callbacks.start_supervised!({__MODULE__, opts})
    {server, url(server)}
  end

  @doc """
  Starts the proxy outside any test, named `name`, for the suite's shared one; answers its
  address.
  """
  @spec start_named(atom(), keyword()) :: String.t()
  def start_named(name, opts \\ []) do
    {:ok, server} = GenServer.start(__MODULE__, opts, name: name)
    url(server)
  end

  @doc "The proxy's address."
  @spec url(GenServer.server()) :: String.t()
  def url(server), do: GenServer.call(server, :url)

  @doc """
  Makes the next request to `path` wait `ms` milliseconds before the proxy serves it, as a proxy
  that stalls does.
  """
  @spec stall(GenServer.server(), String.t(), pos_integer()) :: :ok
  def stall(server, path, ms), do: GenServer.call(server, {:fail, path, :stall, ms, 1})

  @doc """
  Puts `messages` in their names' streams as they are, even ones the proxy would not hand out, as
  NATS would hold a message that reached it some other way.
  """
  @spec put(GenServer.server(), [map()]) :: :ok
  def put(server, messages), do: publish(server, messages)

  @doc "Makes the next `times` requests to `path` answer `status` with `reason`."
  @spec fail(GenServer.server(), String.t(), pos_integer(), String.t(), pos_integer()) :: :ok
  def fail(server, path, status, reason, times \\ 1),
    do: GenServer.call(server, {:fail, path, status, reason, times})

  @doc "The batches published so far, each as the number of its messages, oldest first."
  @spec batches(GenServer.server()) :: [pos_integer()]
  def batches(server), do: GenServer.call(server, :batches)

  @doc false
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}}

  @doc false
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @doc false
  @spec failure(GenServer.server(), String.t()) ::
          {pos_integer(), String.t()} | {:stall, pos_integer()} | nil
  def failure(server, path), do: GenServer.call(server, {:failure, path})

  @doc false
  @spec publish(GenServer.server(), [map()]) :: :ok
  def publish(server, messages), do: GenServer.call(server, {:publish, messages})

  @doc false
  @spec begin_poll(GenServer.server(), {String.t(), String.t()}) :: :ok | :busy
  def begin_poll(server, key), do: GenServer.call(server, {:begin_poll, key})

  @doc false
  @spec end_poll(GenServer.server(), {String.t(), String.t()}) :: :ok
  def end_poll(server, key), do: GenServer.call(server, {:end_poll, key})

  @doc false
  @spec take(GenServer.server(), {String.t(), String.t()}, pos_integer()) :: [map()]
  def take(server, key, most), do: GenServer.call(server, {:take, key, most})

  @doc false
  @spec ack(GenServer.server(), String.t()) :: :ok | :unknown
  def ack(server, ack), do: GenServer.call(server, {:ack, ack})

  @impl GenServer
  def init(opts) do
    # Linked, so the listener stops with the proxy.
    {:ok, listeners} =
      Supervisor.start_link(
        [
          {Bandit,
           plug: {EhosBus.TestProxy.Plug, self()}, ip: :loopback, port: 0, startup_log: false}
        ],
        strategy: :one_for_one
      )

    [{_id, listener, _type, _modules}] = Supervisor.which_children(listeners)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(listener)

    {:ok,
     %{
       ack_wait: Keyword.get(opts, :ack_wait, 300),
       url: "http://localhost:#{port}",
       streams: %{},
       durables: %{},
       polling: MapSet.new(),
       acks: %{},
       failures: %{},
       batches: [],
       sequence: 0
     }}
  end

  @impl GenServer
  def handle_call(:url, _from, state), do: {:reply, state.url, state}

  def handle_call({:fail, path, status, reason, times}, _from, state),
    do: {:reply, :ok, put_in(state.failures[path], {status, reason, times})}

  def handle_call({:failure, path}, _from, state) do
    case state.failures[path] do
      nil ->
        {:reply, nil, state}

      {status, reason, 1} ->
        {:reply, {status, reason}, %{state | failures: Map.delete(state.failures, path)}}

      {status, reason, times} ->
        {:reply, {status, reason}, put_in(state.failures[path], {status, reason, times - 1})}
    end
  end

  def handle_call(:batches, _from, state), do: {:reply, Enum.reverse(state.batches), state}

  def handle_call({:publish, messages}, _from, state) do
    streams =
      Enum.reduce(messages, state.streams, fn message, streams ->
        Map.update(streams, message["name"], [message], &(&1 ++ [message]))
      end)

    {:reply, :ok, %{state | streams: streams, batches: [length(messages) | state.batches]}}
  end

  def handle_call({:begin_poll, key}, _from, state) do
    if MapSet.member?(state.polling, key),
      do: {:reply, :busy, state},
      else: {:reply, :ok, %{state | polling: MapSet.put(state.polling, key)}}
  end

  def handle_call({:end_poll, key}, _from, state),
    do: {:reply, :ok, %{state | polling: MapSet.delete(state.polling, key)}}

  def handle_call({:take, {_consumer, name} = key, most}, _from, state) do
    now = System.monotonic_time(:millisecond)
    durable = Map.get(state.durables, key, %{next: 0, pending: %{}})
    stream = Map.get(state.streams, name, [])

    due = for {index, deadline} <- durable.pending, deadline <= now, do: index
    fresh = Enum.to_list(durable.next..(length(stream) - 1)//1)
    taken = Enum.take(Enum.sort(due) ++ fresh, most)

    {deliveries, state} =
      Enum.map_reduce(taken, state, fn index, state ->
        sequence = state.sequence + 1
        ack = "ack-#{sequence}"
        delivery = Map.put(Enum.at(stream, index), "ack", ack)
        {delivery, %{state | sequence: sequence, acks: Map.put(state.acks, ack, {key, index})}}
      end)

    pending = Map.merge(durable.pending, Map.new(taken, &{&1, now + state.ack_wait}))
    next = Enum.max([durable.next | Enum.map(taken, &(&1 + 1))])
    durables = Map.put(state.durables, key, %{next: next, pending: pending})

    {:reply, deliveries, %{state | durables: durables}}
  end

  def handle_call({:ack, ack}, _from, state) do
    case state.acks[ack] do
      nil ->
        {:reply, :unknown, state}

      {key, index} ->
        {:reply, :ok, update_in(state.durables[key].pending, &Map.delete(&1, index))}
    end
  end
end
