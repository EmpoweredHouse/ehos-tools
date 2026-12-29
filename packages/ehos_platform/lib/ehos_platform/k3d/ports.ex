defmodule EhosPlatform.K3d.Ports do
  @moduledoc """
  Whether the ports a local cluster publishes on 127.0.0.1 are free, and what holds one that is
  not (eh-os D-268): another k3d cluster, such as the developer's `ehos` while a person's
  `ehos-local` starts, or another container, or a program of this computer.
  """

  alias EhosPlatform.CommandRunnerImpl
  alias EhosPlatform.K3d.Cluster

  @loopback {127, 0, 0, 1}

  # Loopback answers in well under a millisecond; this only bounds a probe that nothing answers.
  @probe_timeout 250

  @typedoc """
  What holds a port: the k3d cluster whose container publishes it, another container, or nothing
  Docker knows of, such as a program of this computer.
  """
  @type holder :: {:cluster, String.t()} | {:container, String.t()} | :unknown

  @doc """
  Whether nothing on this computer listens on TCP `port` at 127.0.0.1.

  The cluster publishes its ports on 127.0.0.1 alone, so only a listener that takes that address
  would make k3d fail later and less clearly: one on 127.0.0.1, on every address, or on IPv6's
  every address where it takes IPv4's too. One only at another address, as a CI runner's proxy on
  127.0.0.2:443 (eh-os#2512), does not stop the cluster, and is not reported.

  A port below 1024, such as 443, may be one this user is not allowed to listen on, as on Linux
  without privileges, while Docker's daemon, which publishes it, is. Whether something listens
  there is then asked by connecting to 127.0.0.1, which finds the same listeners. Only a refused
  connection counts as free; a timeout or any other error counts as taken.

  `opts[:listen]` is `:gen_tcp.listen/2` unless a test gives another, as `opts[:connect]` is
  `:gen_tcp.connect/4`.
  """
  @spec free?(:inet.port_number(), keyword()) :: boolean()
  def free?(port, opts \\ []) do
    listen = Keyword.get(opts, :listen, &:gen_tcp.listen/2)
    connect = Keyword.get(opts, :connect, &:gen_tcp.connect/4)

    case listen.(port, [:inet, ip: @loopback, reuseaddr: false]) do
      {:ok, socket} ->
        :ok = :gen_tcp.close(socket)
        true

      {:error, :eacces} ->
        probe(connect.(@loopback, port, [:inet, active: false], @probe_timeout))

      {:error, _reason} ->
        false
    end
  end

  defp probe({:error, :econnrefused}), do: true
  defp probe({:error, _unknown}), do: false

  defp probe({:ok, socket}) do
    :ok = :gen_tcp.close(socket)
    false
  end

  @doc """
  The ports of `cluster` that are taken, each with what holds it, in the order the cluster
  publishes them: EHOS's, then the registry's. `[]` when all are free.

  Options: `:port_free?`, a function of a port, `free?/2` by default, and `:runner`, the
  `EhosPlatform.CommandRunner` that asks Docker which container publishes a taken port.
  """
  @spec taken(Cluster.t(), keyword()) :: [{:inet.port_number(), holder()}]
  def taken(%Cluster{} = cluster, opts \\ []) do
    port_free? = Keyword.get(opts, :port_free?, &free?/1)
    runner = Keyword.get(opts, :runner, CommandRunnerImpl)

    for port <- [cluster.https_port, cluster.registry_port],
        not port_free?.(port),
        do: {port, holder(runner, port)}
  end

  # k3d labels each container of a cluster with the cluster's name; the registry it makes with one
  # is named for it. Only a line Docker gave counts: its warnings share the output.
  defp holder(runner, port) do
    args = [
      "ps",
      "--filter",
      "publish=#{port}",
      "--format",
      ~S({{.Names}}	{{.Label "k3d.cluster"}})
    ]

    case runner.run("docker", args) do
      {output, 0} ->
        output |> String.split("\n", trim: true) |> Enum.find_value(:unknown, &held/1)

      _no_answer ->
        :unknown
    end
  end

  defp held(line) do
    case String.split(line, "\t") do
      [_container, cluster] when cluster != "" -> {:cluster, cluster}
      [container, ""] -> {:container, container}
      _other -> nil
    end
  end

  @doc """
  What to tell a person about a taken port: what holds it, and that it must be freed.

      iex> EhosPlatform.K3d.Ports.said({443, {:cluster, "ehos"}})
      "Port 443 is held by the k3d cluster ehos. Stop that cluster, then run this again"

      iex> EhosPlatform.K3d.Ports.said({5111, :unknown})
      "Port 5111 is in use, or could not be checked. Stop whatever listens on it, then run this again"
  """
  @spec said({:inet.port_number(), holder()}) :: String.t()
  def said({port, {:cluster, cluster}}),
    do:
      "Port #{port} is held by the k3d cluster #{cluster}. Stop that cluster, then run this again"

  def said({port, {:container, container}}),
    do: "Port #{port} is held by the Docker container #{container}. Stop it, then run this again"

  def said({port, :unknown}),
    do:
      "Port #{port} is in use, or could not be checked. Stop whatever listens on it, then run " <>
        "this again"
end
