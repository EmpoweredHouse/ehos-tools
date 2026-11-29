defmodule EhosBus.Proxy do
  @moduledoc """
  The three calls of the bus proxy's interface, version 1 (eh-os D-210): publish a batch, fetch
  the next messages of one durable consumer, and acknowledge one message. `EhosBus.ProxyImpl`
  makes them over HTTP; `EhosBus` calls the one its `:proxy` option names.

  Each call tells an error a new try corrects from one it does not by the proxy's status alone: it
  raises `EhosBus.Error` for a `4xx`, and answers `{:error, reason}` for a `503`, any other `5xx`
  or a lost connection.
  """

  alias EhosContract.Bus.Message

  @typedoc "Why a call failed in a way a new try can correct."
  @type reason ::
          {:proxy, status :: pos_integer(), reason :: String.t() | nil}
          | {:transport, term()}
          | :invalid_answer

  @typedoc "A delivered message, with the opaque string that acknowledges it."
  @type delivery :: {Message.t(), ack :: String.t()}

  @doc """
  Gives 1 to 100 messages to the proxy, and answers `:ok` once JetStream holds each of them.
  """
  @callback publish(messages :: [Message.t(), ...], opts :: keyword()) ::
              :ok | {:error, reason()}

  @doc """
  Takes the next messages of the durable consumer of `consumer` for `name`: at once what it
  holds, or the first that comes within `opts[:wait_ms]`, or none.
  """
  @callback fetch(consumer :: String.t(), name :: String.t(), opts :: keyword()) ::
              {:ok, [delivery()]} | {:error, reason()}

  @doc "Acknowledges one delivered message, by the string its delivery carried."
  @callback ack(ack :: String.t(), opts :: keyword()) :: :ok | {:error, reason()}
end
