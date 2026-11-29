defmodule EhosBus.Poller do
  @moduledoc false

  # One name of one durable consumer: it polls the proxy, gives each message to the handler, and
  # acknowledges it after `:ack` (`EhosBus`, "Consuming"). It holds no message between polls: one
  # it had in hand when it stopped comes again from NATS.
  #
  # Its warnings name the consumer, the name and a message's id, never a payload.

  use GenServer

  require Logger

  @most 30_000

  @doc false
  @spec start_link({keyword(), String.t(), String.t(), EhosContract.Bus.handler()}) ::
          GenServer.on_start()
  def start_link({opts, consumer, name, handler}),
    do: GenServer.start_link(__MODULE__, {opts, consumer, name, handler})

  @impl GenServer
  def init({opts, consumer, name, handler}) do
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
    state.opts[:proxy].fetch(state.consumer, state.name, state.opts)
    |> polled(state)
  end

  defp polled({:ok, deliveries}, state) do
    Enum.each(deliveries, &deliver(state, &1))
    send(self(), :poll)
    {:noreply, %{state | pause: state.opts[:retry_after]}}
  end

  defp polled({:error, reason}, state) do
    Logger.warning(
      "bus consumer #{state.consumer} (#{state.name}): the proxy did not answer the poll " <>
        "(#{inspect(reason)}); it polls again in #{state.pause} ms"
    )

    Process.send_after(self(), :poll, state.pause)
    {:noreply, %{state | pause: min(state.pause * 2, @most)}}
  end

  defp deliver(state, {message, ack}) do
    case verdict(state, message) do
      :ack -> acknowledge(state, message, ack)
      :nack -> :ok
    end
  end

  defp acknowledge(state, message, ack) do
    with {:error, reason} <- state.opts[:proxy].ack(ack, state.opts) do
      Logger.warning(
        "bus consumer #{state.consumer} (#{state.name}): message #{message.id} was not " <>
          "acknowledged (#{inspect(reason)}), so it comes again"
      )
    end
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
