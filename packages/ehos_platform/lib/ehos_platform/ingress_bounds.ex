defmodule EhosPlatform.IngressBounds do
  @moduledoc """
  The connections EHOS's Traefik holds (eh-os D-229): at most 64 from one client address and 280
  from all of them on port 443, 16 and 64 on port 80, as TCP routers of Traefik's file provider.

  A client reaches `edge` (443) or `edge-web` (80). The router there holds the connections of its
  address and passes each, behind a PROXY v2 header naming the client, to a middle entrypoint on
  the pod's loopback. Every connection reaches that one from 127.0.0.1, so its router holds the
  connections of all clients together, and passes the bytes, header included, to `websecure` or
  `web`, which hold every route and read the header from loopback alone.

  The addresses an administrator lists as uncapped, such as a proxy in front of EHOS or an office
  behind one address, pass from `edge` and `edge-web` straight to `websecure` and `web`, behind a
  header of their own, outside both bounds. A full connection costs Traefik about 1 MiB: 280 and
  64 fill the 345 MiB its 512Mi leaves once idle and the MCP server's route are counted, and one
  address takes a fifth.
  """

  @per_address_https 64
  @total_https 280
  @per_address_http 16
  @total_http 64

  @doc "Traefik's ports for the entrypoints, by name, as its chart's `ports` takes them."
  @spec ports() :: map()
  def ports,
    do: %{
      "edge" => public_port(8443, 443),
      "edge-web" => public_port(8000, 80),
      "mid" => loopback_port(8445),
      "mid-web" => loopback_port(8002),
      "websecure" => inner_port(8444),
      "web" => inner_port(8001)
    }

  @doc """
  The file provider's configuration: the routers that hold the bounds, and, for `uncapped`, a list
  of IPv4 addresses or ranges, the routers that pass them by.
  """
  @spec routers([String.t()]) :: map()
  def routers(uncapped) do
    bounds = %{
      "routers" => %{
        "edge" => router("edge", "edge-address", "mid"),
        "edge-web" => router("edge-web", "edge-web-address", "mid-web"),
        "mid" => router("mid", "mid-total", "websecure"),
        "mid-web" => router("mid-web", "mid-web-total", "web")
      },
      "middlewares" => %{
        "edge-address" => in_flight(@per_address_https),
        "edge-web-address" => in_flight(@per_address_http),
        "mid-total" => in_flight(@total_https),
        "mid-web-total" => in_flight(@total_http)
      },
      # The middle services add the header naming the client; the inner ones pass it on.
      "services" => %{
        "mid" => loopback(8445, true),
        "mid-web" => loopback(8002, true),
        "websecure" => loopback(8444, false),
        "web" => loopback(8001, false)
      }
    }

    %{"tcp" => uncapped_routers(bounds, uncapped)}
  end

  defp uncapped_routers(bounds, []), do: bounds

  defp uncapped_routers(bounds, uncapped) do
    rule = "HostSNI(`*`) && (" <> Enum.map_join(uncapped, " || ", &"ClientIP(`#{&1}`)") <> ")"

    bounds
    |> put_in(["routers", "edge-uncapped"], uncapped_router("edge", rule, "websecure-uncapped"))
    |> put_in(["routers", "edge-web-uncapped"], uncapped_router("edge-web", rule, "web-uncapped"))
    |> put_in(["services", "websecure-uncapped"], loopback(8444, true))
    |> put_in(["services", "web-uncapped"], loopback(8001, true))
  end

  @doc """
  The addresses the routers `routers/1` made from Traefik's release `values` pass by, in their
  order; `[]` for values with none, or none of these routers.

      iex> values = %{"providers" => %{"file" => %{"content" =>
      ...>   EhosPlatform.IngressBounds.routers(["203.0.113.7", "198.51.100.0/24"])}}}
      iex> EhosPlatform.IngressBounds.running(values)
      ["203.0.113.7", "198.51.100.0/24"]

      iex> EhosPlatform.IngressBounds.running(%{})
      []
  """
  @spec running(map() | nil) :: [String.t()]
  def running(values) do
    case get_in(values || %{}, ["providers", "file", "content", "tcp", "routers", "edge-uncapped"]) do
      %{"rule" => rule} ->
        for [_, address] <- Regex.scan(~r/ClientIP\(`([^`]+)`\)/, rule), do: address

      _none ->
        []
    end
  end

  @doc """
  The addresses of `given`, each an IPv4 address or a range of them in CIDR notation of /8 or
  narrower, without duplicates, or `{:error, sentence}` for the first that is not.

      iex> EhosPlatform.IngressBounds.check(["203.0.113.7", "198.51.100.0/24", "203.0.113.7"])
      {:ok, ["203.0.113.7", "198.51.100.0/24"]}

      iex> {:error, message} = EhosPlatform.IngressBounds.check(["198.51.100.0/33"])
      iex> message =~ ~s("198.51.100.0/33" is not an IPv4 address or range)
      true
  """
  @spec check([String.t()]) :: {:ok, [String.t()]} | {:error, String.t()}
  def check(given) do
    given = Enum.uniq(given)

    case Enum.find_value(given, &refused/1) do
      nil -> {:ok, given}
      refusal -> {:error, refusal}
    end
  end

  # A proxy or an office has fewer addresses than a /8: a wider range takes most clients out of
  # both bounds.
  @widest 8

  defp refused(address) do
    case parse(address) do
      {:ok, {_address, bits}} when bits < @widest ->
        "#{address} holds more than a /#{@widest} of addresses, most clients of EHOS among " <>
          "them. Give the addresses of the proxy or the office. Nothing was changed"

      {:ok, _range} ->
        nil

      :error ->
        "#{inspect(address)} is not an IPv4 address or range. Give an address, such as " <>
          "203.0.113.7, or a range in CIDR notation, such as 198.51.100.0/24. Nothing was changed"
    end
  end

  @doc """
  `:ok` when no address of `uncapped` is in a range of `pods`, the ranges the cluster gives its
  pods, else `{:error, sentence}` for the first that is. Every pod there would pass both bounds.
  A cluster whose network plugin does not say an IPv4 range of them refuses any address: EHOS
  cannot check it.

      iex> EhosPlatform.IngressBounds.outside_pods(["203.0.113.7"], ["10.42.0.0/24"])
      :ok

      iex> {:error, message} =
      ...>   EhosPlatform.IngressBounds.outside_pods(["10.0.0.0/8"], ["10.42.0.0/24"])
      iex> message =~ "10.0.0.0/8 holds addresses of the cluster's pods (10.42.0.0/24)"
      true
  """
  @spec outside_pods([String.t()], [String.t()]) :: :ok | {:error, String.t()}
  def outside_pods([], _pods), do: :ok

  def outside_pods([first | _rest] = uncapped, pods) do
    case for(pod <- pods, {:ok, range} <- [parse(pod)], do: {pod, range}) do
      [] -> unknown_pods(first)
      parsed_pods -> outside(uncapped, parsed_pods)
    end
  end

  defp unknown_pods(first),
    do:
      {:error,
       "The cluster does not say which addresses its pods have, so EHOS cannot check that " <>
         "#{first} holds none of them. Nothing was changed"}

  defp outside(uncapped, parsed_pods) do
    Enum.find_value(uncapped, :ok, fn address ->
      {:ok, range} = parse(address)
      parsed_pods |> Enum.find(&overlap?(range, elem(&1, 1))) |> holds_pods(address)
    end)
  end

  defp holds_pods(nil, _address), do: nil

  defp holds_pods({pod, _range}, address),
    do:
      {:error,
       "#{address} holds addresses of the cluster's pods (#{pod}): every pod would pass the " <>
         "bounds of the connections to Traefik. Give the address of the proxy or the office " <>
         "alone. Nothing was changed"}

  defp parse(address) when is_binary(address) do
    with [ip | prefix] <- String.split(address, "/", parts: 2),
         {:ok, tuple} <- :inet.parse_ipv4strict_address(String.to_charlist(ip)),
         {:ok, bits} <- prefix_bits(prefix) do
      {:ok, {address_integer(tuple), bits}}
    else
      _wrong -> :error
    end
  end

  defp parse(_other), do: :error

  defp prefix_bits([]), do: {:ok, 32}

  # Digits alone: Integer.parse/1 takes a sign, which Traefik's ClientIP refuses.
  defp prefix_bits([prefix]) do
    with true <- prefix =~ ~r/\A\d{1,2}\z/,
         bits when bits in 0..32 <- String.to_integer(prefix) do
      {:ok, bits}
    else
      _wrong -> :error
    end
  end

  defp address_integer({a, b, c, d}),
    do: Bitwise.bsl(a, 24) + Bitwise.bsl(b, 16) + Bitwise.bsl(c, 8) + d

  # Two ranges overlap when they agree on the bits of the shorter prefix.
  defp overlap?({one, one_bits}, {two, two_bits}) do
    shift = 32 - min(one_bits, two_bits)
    Bitwise.bsr(one, shift) == Bitwise.bsr(two, shift)
  end

  defp router(entry_point, middleware, service),
    do: %{
      "entryPoints" => [entry_point],
      "rule" => "HostSNI(`*`)",
      "middlewares" => [middleware],
      "service" => service
    }

  # Above the router of the bounds on the same entrypoint, whose rule is shorter.
  defp uncapped_router(entry_point, rule, service),
    do: %{"entryPoints" => [entry_point], "rule" => rule, "priority" => 100, "service" => service}

  defp in_flight(amount), do: %{"inFlightConn" => %{"amount" => amount}}

  defp loopback(port, header?) do
    servers = %{"servers" => [%{"address" => "127.0.0.1:#{port}"}]}

    balancer =
      if header?, do: Map.put(servers, "proxyProtocol", %{"version" => 2}), else: servers

    %{"loadBalancer" => balancer}
  end

  # A port of Traefik's Service, open to every client.
  defp public_port(port, exposed),
    do: %{"port" => port, "expose" => %{"default" => true}, "exposedPort" => exposed}

  # A port on the pod's loopback alone, outside the Service.
  defp loopback_port(port),
    do: %{"port" => port, "hostIP" => "127.0.0.1", "expose" => %{"default" => false}}

  # One of the entrypoints that hold every route: on loopback, reading the PROXY header from it
  # alone, and the entrypoints of a route that names none.
  defp inner_port(port),
    do:
      port
      |> loopback_port()
      |> Map.merge(%{"asDefault" => true, "proxyProtocol" => %{"trustedIPs" => ["127.0.0.1/32"]}})
end
