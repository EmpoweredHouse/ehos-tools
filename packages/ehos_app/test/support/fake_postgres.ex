defmodule EhosApp.FakePostgres do
  # A server that poses as an application's PostgreSQL database, for the tests of the channel
  # binding the template configures. It holds a certificate the application trusts, as anyone who
  # holds the key of the database's certificate authority could, and it never proves that it is
  # the database. What it shows is whether the application gives it the password.
  #
  # It answers the request for TLS, completes the handshake as `localhost` with a certificate of
  # an authority made for the test, reads the startup message, and then asks for the password:
  #
  #   * `:cleartext`: in clear;
  #   * `:md5`: as an md5 digest, which can be broken offline;
  #   * `:scram`: through SCRAM-SHA-256 alone, without the binding of SCRAM-SHA-256-PLUS.
  #
  # It then reads one more message, closes, and sends the process that started it
  # `{EhosApp.FakePostgres, :received, messages}`, with what the client sent in order.
  #
  # No library on Hex plays the server's side of PostgreSQL's protocol, so this one is written for
  # these tests. It speaks only as much of it as a login needs.
  @moduledoc false

  @tls_request 80_877_103
  @protocol 196_608

  @type mode() :: :cleartext | :md5 | :scram

  @type message() ::
          {:startup, %{String.t() => String.t()}}
          | {:password, String.t()}
          | {:scram_first, mechanism :: String.t(), data :: binary()}
          | :terminate
          | {:other, type :: byte(), body :: binary()}

  @type t() :: %{port: :inet.port_number(), ca: binary()}

  @doc """
  Starts the server in `mode` under the calling test, on a free port of the loopback address. The
  answer has the port and the authority's certificate as PEM, which a client trusts it by.
  """
  @spec start!(mode()) :: t()
  def start!(mode) when mode in [:cleartext, :md5, :scram] do
    %{server_config: server, client_config: client} = test_certificates()
    caller = self()

    {:ok, listener} =
      :gen_tcp.listen(0, [:binary, active: false, packet: :raw, ip: {127, 0, 0, 1}])

    {:ok, port} = :inet.port(listener)
    tls = Keyword.take(server, [:cert, :key, :cacerts])

    ExUnit.Callbacks.start_supervised!(
      {Task, fn -> serve(listener, tls, mode, caller) end},
      id: {__MODULE__, port}
    )

    ca =
      :public_key.pem_encode(for der <- client[:cacerts], do: {:Certificate, der, :not_encrypted})

    %{port: port, ca: ca}
  end

  # RSA: with the test data's default EC key, Postgrex's handshake fails.
  defp test_certificates do
    rsa = [key: {:rsa, 2048, 65_537}]
    localhost = {:Extension, {2, 5, 29, 17}, false, [dNSName: ~c"localhost"]}

    :public_key.pkix_test_data(%{
      server_chain: %{root: rsa, intermediates: [], peer: [{:extensions, [localhost]} | rsa]},
      client_chain: %{root: rsa, intermediates: [], peer: rsa}
    })
  end

  # Postgrex tries again after a refusal, so the server keeps accepting until the test ends,
  # which closes the listener and ends the task.
  defp serve(listener, tls, mode, caller) do
    with {:ok, socket} <- :gen_tcp.accept(listener) do
      send(caller, {__MODULE__, :received, login(socket, tls, mode)})
      serve(listener, tls, mode, caller)
    end
  end

  defp login(socket, tls, mode) do
    with {:ok, <<8::32, @tls_request::32>>} <- :gen_tcp.recv(socket, 8, 5_000),
         :ok <- :gen_tcp.send(socket, "S"),
         {:ok, conn} <- :ssl.handshake(socket, tls, 5_000) do
      startup = startup(conn)
      :ok = :ssl.send(conn, ask(mode))
      received = [startup | next(conn, mode)]
      _closed = :ssl.close(conn)
      received
    else
      _refused ->
        :gen_tcp.close(socket)
        []
    end
  end

  defp startup(conn) do
    {:ok, <<length::32>>} = :ssl.recv(conn, 4, 5_000)
    {:ok, <<@protocol::32, pairs::binary>>} = :ssl.recv(conn, length - 4, 5_000)

    # Each name and value ends in NUL, and the list in one more.
    parameters =
      pairs
      |> String.split(<<0>>)
      |> Enum.drop(-2)
      |> Enum.chunk_every(2)
      |> Map.new(fn [name, value] -> {name, value} end)

    {:startup, parameters}
  end

  # AuthenticationCleartextPassword, AuthenticationMD5Password with its salt, AuthenticationSASL
  # with the one mechanism it offers.
  defp ask(:cleartext), do: <<?R, 8::32, 3::32>>
  defp ask(:md5), do: <<?R, 12::32, 5::32, "salt">>

  defp ask(:scram) do
    mechanisms = <<"SCRAM-SHA-256", 0, 0>>
    <<?R, byte_size(mechanisms) + 8::32, 10::32, mechanisms::binary>>
  end

  # One message, or none if the client closes first.
  defp next(conn, mode) do
    with {:ok, <<type, length::32>>} <- :ssl.recv(conn, 5, 5_000),
         {:ok, body} <- body(conn, length - 4) do
      [message(type, body, mode)]
    else
      {:error, :closed} -> []
    end
  end

  defp body(_conn, 0), do: {:ok, <<>>}
  defp body(conn, length), do: :ssl.recv(conn, length, 5_000)

  defp message(?p, body, :scram) do
    [mechanism, <<_length::32, data::binary>>] = :binary.split(body, <<0>>)
    {:scram_first, mechanism, data}
  end

  defp message(?p, body, _mode), do: {:password, String.trim_trailing(body, <<0>>)}
  defp message(?X, <<>>, _mode), do: :terminate
  defp message(type, body, _mode), do: {:other, type, body}
end
