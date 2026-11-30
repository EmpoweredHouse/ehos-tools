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

  @typedoc """
  Why a call failed in a way a new try can correct: the proxy's status and reason, the kind of a
  transport's failure, or an answer that is not the interface's.
  """
  @type reason ::
          {:proxy, status :: pos_integer(), reason :: String.t() | nil}
          | {:transport, atom()}
          | :invalid_answer

  @typedoc """
  A delivered message, with the opaque string that acknowledges it; or, for one the adapter cannot
  read, its id, or `nil`, which is left with the proxy.
  """
  @type delivery :: {Message.t(), ack :: String.t()} | {:invalid, id :: String.t() | nil}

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

defmodule EhosBus.ProxyImpl do
  @moduledoc """
  `EhosBus.Proxy` over HTTP/1.1 with `Req`, in JSON under `/v1`, as eh-os's `docs/bus-proxy.md`
  describes. Req's own retries and redirects are off: whether and when to try again is the
  caller's, from the status (eh-os D-210), and the interface has no redirect.

  The long polls have a pool of connections of their own, apart from publishing and
  acknowledging, so that polls waiting for messages never hold up a relay's publish. A pool that
  has no free connection is an error a new try can correct.

  Its options are `EhosBus`'s, validated: `:url`, `:wait_ms`, `:max_messages` and
  `:publish_timeout`.
  """

  @behaviour EhosBus.Proxy

  alias EhosContract.Bus.Message

  # The proxy answers within `wait_ms` plus 1 second when NATS answers, and within 5 seconds more
  # when it does not (docs/bus-proxy.md); the rest is the network's.
  @fetch_margin 10_000
  # Acknowledging is one request to NATS, which the proxy waits 5 seconds for.
  @ack_timeout 7_000
  # Inside the installation: a proxy that does not accept a connection within a second is down.
  @connect_timeout 1_000
  # How long a request waits for a free connection of its pool.
  @pool_timeout 1_000
  # A pool for each kind of request, so none waits behind another: one connection for each name
  # an application's consumers take, at most 200 names, for the long polls; and a few for the
  # acknowledgements and for the publishes, which the proxy serves one at a time.
  @poll_pool 200
  @ack_pool 20
  @publish_pool 4

  @impl EhosBus.Proxy
  def publish(messages, opts) do
    body = %{"messages" => Enum.map(messages, &wire/1)}

    with {:ok, _body} <-
           post(opts, "/v1/publish", body, opts[:publish_timeout], @publish_pool),
         do: :ok
  end

  @impl EhosBus.Proxy
  def fetch(consumer, name, opts) do
    body = %{
      "consumer" => consumer,
      "name" => name,
      "max_messages" => opts[:max_messages],
      "wait_ms" => opts[:wait_ms]
    }

    with {:ok, answer} <-
           post(opts, "/v1/fetch", body, opts[:wait_ms] + @fetch_margin, @poll_pool),
         do: deliveries(answer)
  end

  @impl EhosBus.Proxy
  def ack(ack, opts) do
    with {:ok, _body} <- post(opts, "/v1/ack", %{"ack" => ack}, @ack_timeout, @ack_pool),
         do: :ok
  end

  # Encoded here, so a payload JSON cannot carry raises in the caller, as an error a new try does
  # not correct, rather than coming back from Req as one it might. `timeout` bounds sending the
  # body and waiting for the answer, which the proxy sends whole; the wait for a connection and
  # the connection itself take at most 2 seconds more.
  defp post(opts, path, body, timeout, connections) do
    [
      base_url: opts[:url],
      url: path,
      body: Jason.encode_to_iodata!(body),
      headers: [{"content-type", "application/json"}],
      retry: false,
      redirect: false,
      receive_timeout: timeout,
      # Pool options, so each kind of request has a pool of its own; Req takes the connection's
      # options here rather than as `connect_options` when `finch` has any.
      finch: [
        size: connections,
        conn_opts: [
          transport_opts: [
            timeout: @connect_timeout,
            send_timeout: timeout,
            send_timeout_close: true
          ]
        ],
        pool_timeout: @pool_timeout,
        request_timeout: timeout
      ]
    ]
    |> request()
    |> answer(path)
  end

  # Finch raises when its pool has no connection free within the pool's timeout; anything else
  # it raises is a defect, and raised again.
  defp request(options) do
    Req.post(options)
  rescue
    exception in RuntimeError ->
      if String.starts_with?(exception.message, "Finch was unable to provide a connection"),
        do: {:error, :no_connection},
        else: reraise(exception, __STACKTRACE__)
  end

  defp answer({:ok, %Req.Response{status: 200, body: body}}, _path), do: {:ok, body}

  defp answer({:ok, %Req.Response{status: status, body: body}}, path) when status in 400..499,
    do: raise(EhosBus.Error.new(path, status, body))

  defp answer({:ok, %Req.Response{status: status, body: body}}, _path),
    do: {:error, {:proxy, status, body |> EhosBus.Error.said() |> elem(0)}}

  defp answer({:error, :no_connection}, _path), do: {:error, {:transport, :no_connection}}

  # The kind of failure alone: a reason or an exception's message can carry the answer's bytes.
  defp answer({:error, %{reason: reason}}, _path) when is_atom(reason),
    do: {:error, {:transport, reason}}

  defp answer({:error, %{reason: reason}}, _path)
       when is_tuple(reason) and is_atom(elem(reason, 0)),
       do: {:error, {:transport, elem(reason, 0)}}

  defp answer({:error, exception}, _path), do: {:error, {:transport, exception.__struct__}}

  defp wire(%Message{} = message) do
    %{
      "id" => message.id,
      "key" => message.key,
      "name" => message.name,
      "correlation_id" => message.correlation_id,
      "payload" => message.payload
    }
  end

  defp deliveries(%{"messages" => messages}) when is_list(messages),
    do: {:ok, Enum.map(messages, &delivery/1)}

  defp deliveries(_answer), do: {:error, :invalid_answer}

  defp delivery(%{"payload" => %{} = payload, "ack" => ack} = message) when is_binary(ack) do
    if Enum.all?(~w(id key name correlation_id), &is_binary(message[&1])) do
      {%Message{
         id: message["id"],
         key: message["key"],
         name: message["name"],
         correlation_id: message["correlation_id"],
         payload: payload
       }, ack}
    else
      invalid(message)
    end
  end

  defp delivery(message), do: invalid(message)

  defp invalid(%{"id" => id}) when is_binary(id), do: {:invalid, id}
  defp invalid(_message), do: {:invalid, nil}
end
