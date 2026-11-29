defmodule EhosBus.Poller do
  @moduledoc false

  # One name of one durable consumer: it polls the proxy, gives each message to the handler, and
  # acknowledges it after `:ack` (`EhosBus`, "Consuming"). It holds no message between polls: one
  # it had in hand when it stopped comes again from NATS.
  #
  # It does not stop on a refusal: a 4xx on its poll pauses it for the longest pause, so the other
  # names of its consumer go on, and the refusal is logged each time. It traps exits, so a process
  # the handler linked that dies fails that delivery alone, and a shutdown waits for the delivery
  # in hand for as long as its child spec's `shutdown` says.
  #
  # Its warnings name the consumer, the name and a message's id, never a payload.

  use GenServer

  require Logger

  @most 30_000

  @doc false
  @spec child_spec({keyword(), String.t(), String.t(), EhosContract.Bus.handler()}) ::
          Supervisor.child_spec()
  def child_spec({_opts, _consumer, name, _handler} = arg),
    do: %{id: {__MODULE__, name}, start: {__MODULE__, :start_link, [arg]}, shutdown: 5_000}

  @doc false
  @spec start_link({keyword(), String.t(), String.t(), EhosContract.Bus.handler()}) ::
          GenServer.on_start()
  def start_link({opts, consumer, name, handler}),
    do: GenServer.start_link(__MODULE__, {opts, consumer, name, handler})

  @impl GenServer
  def init({opts, consumer, name, handler}) do
    Process.flag(:trap_exit, true)
    send(self(), :poll)

    {:ok,
     %{
       opts: opts,
       consumer: consumer,
       name: name,
       handler: handler,
       pause: opts[:retry_after]
     }}
  end

  @impl GenServer
  def handle_info(:poll, state) do
    polled(state.opts[:proxy].fetch(state.consumer, state.name, state.opts), state)
  rescue
    refused in EhosBus.Error ->
      Logger.error(
        "bus consumer #{state.consumer} (#{state.name}): #{Exception.message(refused)}; it " <>
          "polls again in #{@most} ms"
      )

      Process.send_after(self(), :poll, @most)
      {:noreply, state}
  end

  # A process the handler linked, or a late reply it left: not the poller's.
  def handle_info(_other, state), do: {:noreply, state}

  defp polled({:ok, deliveries}, state) do
    Enum.each(deliveries, &deliver(state, &1))
    send(self(), :poll)
    {:noreply, %{state | pause: state.opts[:retry_after]}}
  end

  defp polled({:error, reason}, state) do
    log_unanswered(state, reason)
    Process.send_after(self(), :poll, state.pause)
    {:noreply, %{state | pause: min(state.pause * 2, @most)}}
  end

  # Another pod of the application holds the poll: expected while two run, so not a warning.
  defp log_unanswered(state, {:proxy, 503, "busy"}) do
    Logger.debug(
      "bus consumer #{state.consumer} (#{state.name}): another poll is served; it polls again " <>
        "in #{state.pause} ms"
    )
  end

  defp log_unanswered(state, reason) do
    Logger.warning(
      "bus consumer #{state.consumer} (#{state.name}): the proxy did not answer the poll " <>
        "(#{inspect(reason)}); it polls again in #{state.pause} ms"
    )
  end

  defp deliver(state, {:invalid, id}) do
    Logger.warning(
      "bus consumer #{state.consumer} (#{state.name}): message #{id} is not one the adapter can " <>
        "read, so it is left with the proxy"
    )
  end

  defp deliver(state, {message, ack}) do
    case verdict(state, message) do
      :ack -> acknowledge(state, message, ack)
      :nack -> :ok
    end
  end

  defp acknowledge(state, message, ack) do
    with {:error, reason} <- state.opts[:proxy].ack(ack, state.opts) do
      not_acknowledged(state, message, inspect(reason))
    end
  rescue
    refused in EhosBus.Error -> not_acknowledged(state, message, Exception.message(refused))
  end

  defp not_acknowledged(state, message, why) do
    Logger.warning(
      "bus consumer #{state.consumer} (#{state.name}): message #{message.id} was not " <>
        "acknowledged (#{why}), so it comes again"
    )
  end

  # Anything but `:ack` leaves the message with the proxy, which NATS delivers again.
  defp verdict(state, message) do
    case state.handler.(message) do
      :ack -> :ack
      _nack -> :nack
    end
  rescue
    exception ->
      failed(state, message, "raised #{inspect(exception.__struct__)}")
  catch
    kind, _reason ->
      failed(state, message, "#{kind}")
  end

  defp failed(state, message, what) do
    Logger.warning(
      "bus consumer #{state.consumer} (#{state.name}): its handler #{what} on message " <>
        "#{message.id}, so it comes again"
    )

    :nack
  end
end
