defmodule EhosBus.TestProxy.Plug do
  @moduledoc """
  The HTTP side of `EhosBus.TestProxy`: the routes, the bounds and the refusals of eh-os D-210,
  each answered from the proxy's memory.
  """

  @behaviour Plug

  import Plug.Conn

  alias EhosBus.TestProxy

  # How often a waiting poll looks again.
  @tick 10

  @impl Plug
  def init(server), do: server

  @impl Plug
  def call(%Plug.Conn{method: "POST", request_path: path} = conn, server)
      when path in ["/v1/publish", "/v1/fetch", "/v1/ack"] do
    case {get_req_header(conn, "content-length"), TestProxy.failure(server, path)} do
      {[], _failure} ->
        refuse(conn, 411, "length_required")

      {_length, {:stall, ms}} ->
        Process.sleep(ms)
        serve(conn, path, server)

      {_length, {status, reason}} ->
        refuse(conn, status, reason)

      {_length, nil} ->
        serve(conn, path, server)
    end
  end

  def call(conn, _server), do: refuse(conn, 404, "not_found")

  defp serve(conn, path, server) do
    {:ok, body, conn} = read_body(conn)
    route(conn, path, Jason.decode!(body), server)
  end

  defp route(conn, "/v1/publish", %{"messages" => messages}, _server)
       when length(messages) > 100,
       do: refuse(conn, 413, "too_many")

  defp route(conn, "/v1/publish", %{"messages" => [_ | _] = messages}, server) do
    :ok = TestProxy.publish(server, messages)
    answer(conn, %{"published" => length(messages)})
  end

  defp route(conn, "/v1/fetch", %{"consumer" => consumer, "name" => name} = body, server) do
    key = {consumer, name}

    case TestProxy.begin_poll(server, key) do
      :busy ->
        refuse(conn, 503, "busy")

      :ok ->
        until = System.monotonic_time(:millisecond) + Map.get(body, "wait_ms", 30_000)
        messages = poll(server, key, Map.get(body, "max_messages", 10), until)
        :ok = TestProxy.end_poll(server, key)
        answer(conn, %{"messages" => messages})
    end
  end

  defp route(conn, "/v1/ack", %{"ack" => ack}, server) do
    case TestProxy.ack(server, ack) do
      :ok -> answer(conn, %{})
      :unknown -> refuse(conn, 403, "not_granted")
    end
  end

  defp route(conn, _path, _body, _server), do: refuse(conn, 400, "invalid")

  defp poll(server, key, most, until) do
    case TestProxy.take(server, key, most) do
      [] -> wait(server, key, most, until)
      messages -> messages
    end
  end

  defp wait(server, key, most, until) do
    if System.monotonic_time(:millisecond) >= until do
      []
    else
      Process.sleep(@tick)
      poll(server, key, most, until)
    end
  end

  defp answer(conn, body) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, Jason.encode!(body))
  end

  defp refuse(conn, status, reason) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(
      status,
      Jason.encode!(%{"error" => %{"reason" => reason, "message" => "the test proxy says no"}})
    )
  end
end
