defmodule Ehosctl.Loopback do
  @moduledoc """
  Where the browser comes back to (T-09): a socket on `127.0.0.1`, on a port the kernel picks,
  that waits for one request to `/callback`, after a sign-in (`Ehosctl.Login`) or the
  registration of a GitHub App (`Ehosctl.GitHubApp`). It holds no credential.

  Requests are read with the VM's own HTTP parser (`packet: :http_bin`), their request line and
  headers only, never a body, one at a time. Any other request is answered with a 404 and does not
  end the wait, but for a second `GET` of a page `await/4` serves (it ends it), nor does a callback that `respond` passes over (a `state` that is not the
  sign-in's). A request has five seconds to arrive whole, at most 100 headers and lines of at
  most 8 KiB, and its answer must be read within the same five seconds, so a local process that
  holds connections open delays the browser's callback by five seconds a connection at most, and
  never past the wait's own end.
  """

  alias Ehosctl.Loopback.Page

  @typedoc "An open listener."
  @opaque t :: %{socket: :gen_tcp.socket(), port: :inet.port_number()}

  @typedoc """
  What `await/3` does with a callback's query: `{:done, result, page}` answers with `page`
  (`Ehosctl.Loopback.Page`) and returns `result`, `{:ignore, page}` answers and keeps waiting.
  """
  @type response :: {:done, term(), Page.t()} | {:ignore, Page.t()}

  # How long one request has to arrive whole once its connection is open, how many headers it
  # may have, and how long a line of it may be.
  @request_timeout_ms 5_000
  @max_headers 100
  @max_line_bytes 8_192

  @doc "Opens a listener on `127.0.0.1`, on a port the kernel picks."
  @spec open() :: {:ok, t()} | {:error, :inet.posix()}
  def open do
    with {:ok, socket} <-
           :gen_tcp.listen(0, [
             :binary,
             ip: {127, 0, 0, 1},
             packet: :http_bin,
             packet_size: @max_line_bytes,
             active: false,
             # A page is 150 KB: a client that reads none of it is dropped after as long as a
             # request has, rather than keeping the listener from the browser for ever.
             send_timeout: @request_timeout_ms,
             send_timeout_close: true
           ]),
         {:ok, port} <- :inet.port(socket) do
      {:ok, %{socket: socket, port: port}}
    end
  end

  @doc "The address the browser is sent back to: `http://127.0.0.1:<port>/callback`."
  @spec redirect_uri(t()) :: String.t()
  def redirect_uri(%{port: port}), do: "http://127.0.0.1:#{port}/callback"

  @doc """
  Waits up to `timeout` milliseconds for a request to `/callback`, and hands its query, decoded,
  to `respond`. Returns `{:ok, result}`, or `{:error, :timeout}`. The wait, and each request's
  five seconds, are measured by `Ehosctl.Clock`, and each step of them is a socket's timeout.
  `pages` maps another path to the page a `GET` of it is answered with, without ending the wait:
  the page the browser is sent to first, when it must post a form from there. Each is served
  once: a second `GET` of it ends the wait with `{:error, :reopened}`, since another program may
  have read it, and what it holds. A request whose `Host` is not the listener's own address is
  answered with a 404, so a page that a DNS name rebound to `127.0.0.1` cannot read one.
  """
  @spec await(
          t(),
          non_neg_integer(),
          (%{String.t() => String.t()} -> response()),
          %{String.t() => Page.t()}
        ) ::
          {:ok, term()} | {:error, :timeout | :reopened | :inet.posix()}
  def await(%{socket: socket, port: port}, timeout, respond, pages \\ %{}) do
    loop(
      socket,
      Ehosctl.Clock.current().monotonic() + timeout,
      %{respond: respond, pages: pages, served: MapSet.new(), host: "127.0.0.1:#{port}"}
    )
  end

  @doc "The address of the listener's page at `path`: `http://127.0.0.1:<port><path>`."
  @spec url(t(), String.t()) :: String.t()
  def url(%{port: port}, path), do: "http://127.0.0.1:#{port}#{path}"

  @doc "Closes the listener."
  @spec close(t()) :: :ok
  def close(%{socket: socket}), do: :gen_tcp.close(socket)

  # Past the deadline nothing more is accepted: `accept/2` with no time left still hands over a
  # connection already queued, and one process connecting again and again would keep the wait.
  defp loop(socket, deadline, respond) do
    case left(deadline) do
      0 -> {:error, :timeout}
      left -> accept(socket, left, deadline, respond)
    end
  end

  defp accept(socket, left, deadline, respond) do
    case :gen_tcp.accept(socket, left) do
      {:ok, client} ->
        # The request's own deadline, never past the wait's.
        request_deadline =
          min(Ehosctl.Clock.current().monotonic() + @request_timeout_ms, deadline)

        case serve(client, respond, request_deadline) do
          {:done, result} -> {:ok, result}
          {:continue, respond} -> loop(socket, deadline, respond)
          {:error, reason} -> {:error, reason}
        end

      {:error, :timeout} ->
        {:error, :timeout}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp left(deadline), do: max(deadline - Ehosctl.Clock.current().monotonic(), 0)

  defp serve(client, state, deadline) do
    result = answered(client, read_request(client, deadline), state, deadline)
    :gen_tcp.close(client)
    result
  end

  # Plain and short: a browser's favicon, a local process's probe, and a request to another host
  # get no page.
  defp answered(client, {:ok, _method, _path, _query, host}, %{host: own} = state, deadline)
       when host != own do
    reply(client, 404, deadline, "Not found.")
    {:continue, state}
  end

  defp answered(client, {:ok, :GET, path, _query, _host}, %{pages: pages} = state, deadline)
       when is_map_key(pages, path) do
    if MapSet.member?(state.served, path) do
      reply(client, 404, deadline, "Not found.")
      {:error, :reopened}
    else
      reply(client, 200, deadline, Map.fetch!(pages, path))
      {:continue, %{state | served: MapSet.put(state.served, path)}}
    end
  end

  defp answered(client, {:ok, :GET, "/callback", query, _host}, state, deadline) do
    case state.respond.(URI.decode_query(query)) do
      {:done, result, page} ->
        reply(client, 200, deadline, page)
        {:done, result}

      {:ignore, page} ->
        reply(client, 400, deadline, page)
        {:continue, state}
    end
  end

  defp answered(client, {:ok, _method, _path, _query, _host}, state, deadline) do
    reply(client, 404, deadline, "Not found.")
    {:continue, state}
  end

  defp answered(_client, :error, state, _deadline), do: {:continue, state}

  defp read_request(client, deadline) do
    with {:ok, {:http_request, method, {:abs_path, target}, _version}} <-
           :gen_tcp.recv(client, 0, left(deadline)),
         {:ok, host} <- read_headers(client, deadline, @max_headers, nil) do
      {path, query} =
        case String.split(target, "?", parts: 2) do
          [path, query] -> {path, query}
          [path] -> {path, ""}
        end

      {:ok, method, path, query, host}
    else
      _other -> :error
    end
  end

  # The headers, read to their end for the `Host` alone.
  defp read_headers(client, deadline, headers_left, host) do
    case :gen_tcp.recv(client, 0, left(deadline)) do
      {:ok, :http_eoh} ->
        {:ok, host}

      {:ok, {:http_header, _, :Host, _, value}} when headers_left > 0 ->
        read_headers(client, deadline, headers_left - 1, value)

      {:ok, {:http_header, _, _, _, _}} when headers_left > 0 ->
        read_headers(client, deadline, headers_left - 1, host)

      _too_many_or_broken ->
        :error
    end
  end

  defp policy(page) when is_binary(page), do: Page.content_security_policy()
  defp policy(page), do: Page.content_security_policy(page)

  # A page of its own (`Ehosctl.Loopback.Page`), which loads nothing and sends no referrer: its
  # address holds the code.
  defp reply(client, status, deadline, page) do
    {type, body} =
      if is_binary(page),
        do: {"text/plain", page},
        else: {"text/html", Page.render(page)}

    reason = %{200 => "OK", 400 => "Bad Request", 404 => "Not Found"}[status]

    # Sent within what is left of the request's deadline, set now rather than at accept: a
    # client that does not read it is dropped then.
    :inet.setopts(client, send_timeout: max(left(deadline), 1))

    :gen_tcp.send(client, [
      "HTTP/1.1 #{status} #{reason}\r\n",
      "Content-Type: #{type}; charset=utf-8\r\n",
      "Content-Length: #{IO.iodata_length(body)}\r\n",
      "Cache-Control: no-store\r\n",
      "Referrer-Policy: no-referrer\r\n",
      "Content-Security-Policy: #{policy(page)}\r\n",
      "Connection: close\r\n\r\n",
      body
    ])
  end
end
