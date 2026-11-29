defmodule EhosBus do
  @moduledoc """
  An application's `EhosContract.Bus` on EHOS: it publishes and takes integration events through
  the application's bus proxy, over HTTP, at the address EHOS gives the application as
  `EHOS_BUS_URL` (eh-os D-206, D-210).

      # config/runtime.exs, in production
      if bus_url = System.get_env("EHOS_BUS_URL") do
        config :ehos_contract, bus: {EhosBus, url: bus_url}
      end

  The adapter holds no credential and names no NATS subject: the proxy holds the application's
  NATS user and checks each message against what EHOS approved for the application.

  ## Options

  #{NimbleOptions.docs(EhosBus.Options.schema())}

  ## Publishing

  `publish/2` sends the batch to the proxy in requests of at most 100 messages, one after the
  other. It answers `:ok` when the proxy answered `200` to each. An answer of `4xx` raises
  `EhosBus.Error`, since a new try gets the same answer: a name or a field EHOS did not approve,
  or a message over 256 KiB. An answer of `503`, any other `5xx`, or a lost connection is
  `{:error, reason}`, and the engine's relay tries again. A batch that failed part way can be in
  NATS in part; the relay publishes it again under the same ids, and the subscriber's inbox drops
  a copy by its key.

  ## Consuming

  `consumer/2` runs one process for each name of the durable consumer. Each asks the proxy for the
  next messages of its name with a long poll, gives each message to the handler, and acknowledges
  it after the handler answers `:ack`. A message whose handler answers `:nack`, raises, exits or
  throws is left with the proxy, and NATS delivers it again once its acknowledgement wait ends.
  So is a message the adapter cannot read, which it logs by its id.

  An answer of `503` or a lost connection makes the process wait and ask again, first after
  `:retry_after`, then twice as long each time, up to 30 seconds. An answer of `4xx` to a poll is
  logged as an error, and the process asks again after 30 seconds; the other names of the consumer
  go on.

  Two pods of one application share a name's polls: the proxy serves one poll for each consumer
  and name, and answers `503 busy` to the other pod, which waits and asks again. One pod can keep
  the poll for a long time while the other waits.
  """

  @behaviour EhosContract.Bus

  alias EhosBus.{Options, Poller}

  @batch 100

  @impl EhosContract.Bus
  def publish(opts, messages) do
    opts = Options.validate!(opts)

    messages
    |> Enum.chunk_every(@batch)
    |> Enum.reduce_while(:ok, fn chunk, :ok -> published(opts[:proxy].publish(chunk, opts)) end)
  end

  defp published(:ok), do: {:cont, :ok}
  defp published({:error, _reason} = error), do: {:halt, error}

  @impl EhosContract.Bus
  def consumer(opts, %{name: name, names: names, handler: handler}) do
    opts = Options.validate!(opts)

    children = for taken <- names, do: {Poller, {opts, name, taken, handler}}

    %{
      id: {__MODULE__, name},
      start: {Supervisor, :start_link, [children, [strategy: :one_for_one]]},
      type: :supervisor
    }
  end

  @doc "This package's `release.json` (eh-os D-91): what it is, with nothing it produces or accepts."
  @spec release(String.t()) :: map()
  def release(commit) when is_binary(commit) do
    %{
      "schema" => "ehos.release/v1",
      "component" => "ehos_bus",
      "version" => to_string(Application.spec(:ehos_bus, :vsn)),
      "commit" => commit,
      "produces" => [],
      "accepts" => [],
      "requires" => %{}
    }
  end
end
