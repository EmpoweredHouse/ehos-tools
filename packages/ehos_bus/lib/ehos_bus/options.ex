defmodule EhosBus.Options do
  @moduledoc false

  # The options of `config :ehos_contract, bus: {EhosBus, opts}`, checked on each call, so that a
  # mistake shows at the first publish or consumer and not as a request to the wrong place.
  @schema NimbleOptions.new!(
            url: [
              type: {:custom, __MODULE__, :url, []},
              required: true,
              doc: "The address of the application's bus proxy, `EHOS_BUS_URL`."
            ],
            wait_ms: [
              type: {:in, 1_000..30_000},
              default: 30_000,
              doc:
                "How long one poll waits for a message, in milliseconds, from 1 000 to 30 000. " <>
                  "A consumer polls again as soon as a poll answers."
            ],
            max_messages: [
              type: {:in, 1..100},
              default: 10,
              doc:
                "The most messages one poll takes. The handler takes them one after the other, " <>
                  "and NATS delivers again any that is not acknowledged within 30 seconds of " <>
                  "the poll, so keep it to what the handler commits in that time."
            ],
            retry_after: [
              type: {:in, 1..30_000},
              default: 1_000,
              doc:
                "How long a consumer waits before it asks again after an error a new try can " <>
                  "correct, in milliseconds; doubled after each such error, up to 30 seconds."
            ],
            publish_timeout: [
              type: {:in, 1_000..10_000},
              default: 7_000,
              doc:
                "How long one publish request may take to send its batch and to get its answer, " <>
                  "in milliseconds, from 1 000 to 10 000; the wait for a connection and the " <>
                  "connection take at most 2 seconds more. The relay publishes inside a database " <>
                  "transaction, which the repo ends after 15 seconds by default; the proxy " <>
                  "answers within 5 seconds of JetStream's silence."
            ],
            proxy: [
              type: :atom,
              default: EhosBus.ProxyImpl,
              doc: "The `EhosBus.Proxy` that makes the requests."
            ]
          )

  @doc false
  @spec schema() :: NimbleOptions.t()
  def schema, do: @schema

  @doc false
  @spec validate!(keyword()) :: keyword()
  def validate!(opts), do: NimbleOptions.validate!(opts, @schema)

  @doc false
  @spec url(term()) :: {:ok, String.t()} | {:error, String.t()}
  def url(url) when is_binary(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: scheme, host: host}}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        {:ok, url}

      _other ->
        {:error, "url must be an http:// or https:// address"}
    end
  end

  def url(_url), do: {:error, "url must be a string"}
end
