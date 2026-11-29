defmodule EhosBus.ProxyImpl do
  @moduledoc """
  `EhosBus.Proxy` over HTTP/1.1 with `Req`, in JSON under `/v1`, as eh-os's `docs/bus-proxy.md`
  describes. Req's own retries are off: whether and when to try again is the caller's, from the
  status (eh-os D-210).

  Its options are `EhosBus`'s, validated: `:url`, `:wait_ms`, `:max_messages` and
  `:publish_timeout`.
  """

  @behaviour EhosBus.Proxy

  alias EhosContract.Bus.Message

  # The proxy answers within `wait_ms` plus 1 second when NATS answers, and within 5 seconds more
  # when it does not (docs/bus-proxy.md); the rest is the network's.
  @fetch_margin 10_000
  # Acknowledging is one request to NATS, which the proxy waits 5 seconds for.
  @ack_timeout 10_000
  @connect_timeout 5_000

  @impl EhosBus.Proxy
  def publish(messages, opts) do
    body = %{"messages" => Enum.map(messages, &wire/1)}

    with {:ok, _body} <- post(opts, "/v1/publish", body, opts[:publish_timeout]), do: :ok
  end

  @impl EhosBus.Proxy
  def fetch(consumer, name, opts) do
    body = %{
      "consumer" => consumer,
      "name" => name,
      "max_messages" => opts[:max_messages],
      "wait_ms" => opts[:wait_ms]
    }

    with {:ok, answer} <- post(opts, "/v1/fetch", body, opts[:wait_ms] + @fetch_margin),
         do: deliveries(answer)
  end

  @impl EhosBus.Proxy
  def ack(ack, opts) do
    with {:ok, _body} <- post(opts, "/v1/ack", %{"ack" => ack}, @ack_timeout), do: :ok
  end

  # Encoded here, so a payload JSON cannot carry raises in the caller, as an error a new try does
  # not correct, rather than coming back from Req as one it might.
  defp post(opts, path, body, timeout) do
    [
      base_url: opts[:url],
      url: path,
      body: Jason.encode_to_iodata!(body),
      headers: [{"content-type", "application/json"}],
      retry: false,
      receive_timeout: timeout,
      connect_options: [timeout: @connect_timeout]
    ]
    |> Req.post()
    |> answer(path)
  end

  defp answer({:ok, %Req.Response{status: 200, body: body}}, _path), do: {:ok, body}

  defp answer({:ok, %Req.Response{status: status, body: body}}, path) when status in 400..499,
    do: raise(EhosBus.Error.new(path, status, body))

  defp answer({:ok, %Req.Response{status: status, body: body}}, _path),
    do: {:error, {:proxy, status, body |> EhosBus.Error.said() |> elem(0)}}

  # The kind of failure alone: an exception's message can carry the request.
  defp answer({:error, %{reason: reason}}, _path), do: {:error, {:transport, reason}}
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

  defp deliveries(%{"messages" => messages}) when is_list(messages) do
    if Enum.all?(messages, &delivery?/1),
      do: {:ok, Enum.map(messages, &delivery/1)},
      else: {:error, :invalid_answer}
  end

  defp deliveries(_answer), do: {:error, :invalid_answer}

  defp delivery?(%{"payload" => %{}, "ack" => ack} = message) when is_binary(ack),
    do: Enum.all?(~w(id key name correlation_id), &is_binary(message[&1]))

  defp delivery?(_message), do: false

  defp delivery(message) do
    {%Message{
       id: message["id"],
       key: message["key"],
       name: message["name"],
       correlation_id: message["correlation_id"],
       payload: message["payload"]
     }, message["ack"]}
  end
end
