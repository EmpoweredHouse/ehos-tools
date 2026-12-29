defmodule EhosPlatform.K3d.PortsTest do
  use ExUnit.Case, async: true

  import Hammox

  alias EhosPlatform.CommandRunnerMock
  alias EhosPlatform.K3d.Cluster
  alias EhosPlatform.K3d.Ports

  doctest Ports

  setup :verify_on_exit!

  describe "free?/2" do
    test "is false while something listens on the port, and true once it stops" do
      {:ok, socket} = :gen_tcp.listen(0, ip: {0, 0, 0, 0})
      {:ok, port} = :inet.port(socket)

      refute Ports.free?(port)

      :ok = :gen_tcp.close(socket)
      assert Ports.free?(port)
    end

    # eh-os#2512: the cluster publishes on 127.0.0.1 alone, so a listener only at another
    # loopback address, as a CI runner's proxy on 127.0.0.2:443, does not take the port. Linux
    # has every 127.x address; a computer without 127.0.0.2 tells nothing here, and the next test
    # holds the address asked.
    test "is true while something listens only at another loopback address" do
      for {:ok, socket} <- [:gen_tcp.listen(0, ip: {127, 0, 0, 2})] do
        {:ok, port} = :inet.port(socket)

        assert Ports.free?(port)

        :ok = :gen_tcp.close(socket)
      end
    end

    test "listens and connects at 127.0.0.1 alone" do
      test = self()

      opts = [
        listen: fn _port, opts ->
          send(test, {:listen, opts[:ip]})
          {:error, :eacces}
        end,
        connect: fn address, _port, _opts, _timeout ->
          send(test, {:connect, address})
          {:error, :econnrefused}
        end
      ]

      assert Ports.free?(443, opts)
      assert_received {:listen, {127, 0, 0, 1}}
      assert_received {:connect, {127, 0, 0, 1}}
    end

    # CI's Linux runner may not listen on 443, though Docker's daemon may (eh-os D-45).
    test "asks 127.0.0.1 when this user may not listen on the port" do
      refused = [listen: fn _port, _opts -> {:error, :eacces} end]
      {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
      {:ok, port} = :inet.port(socket)

      refute Ports.free?(port, refused)

      :ok = :gen_tcp.close(socket)
      assert Ports.free?(port, refused)
    end

    test "counts any other error of listening as taken" do
      refute Ports.free?(443, listen: fn _port, _opts -> {:error, :eaddrnotavail} end)
    end

    test "counts a connection that neither succeeds nor is refused as taken" do
      opts = [
        listen: fn _port, _opts -> {:error, :eacces} end,
        connect: fn _address, _port, _opts, _timeout -> {:error, :timeout} end
      ]

      refute Ports.free?(443, opts)
    end
  end

  describe "taken/2" do
    setup do
      %{cluster: Cluster.ehos_local(config_file: "k3d.yaml", kubeconfig: "kubeconfig")}
    end

    test "is empty when every port is free, and asks Docker nothing", %{cluster: cluster} do
      assert Ports.taken(cluster, port_free?: fn _port -> true end, runner: CommandRunnerMock) ==
               []
    end

    test "names the cluster, the container or nothing that holds each taken port", %{
      cluster: cluster
    } do
      expect(CommandRunnerMock, :run, fn "docker",
                                         [
                                           "ps",
                                           "--filter",
                                           "publish=443",
                                           "--format",
                                           ~S({{.Names}}	{{.Label "k3d.cluster"}})
                                         ] ->
        {"WARNING: a line Docker prints\nk3d-ehos-serverlb\tehos\n", 0}
      end)

      expect(CommandRunnerMock, :run, fn "docker", ["ps", "--filter", "publish=5111" | _] ->
        {"registry\t\n", 0}
      end)

      assert Ports.taken(cluster, port_free?: fn _port -> false end, runner: CommandRunnerMock) ==
               [{443, {:cluster, "ehos"}}, {5111, {:container, "registry"}}]

      expect(CommandRunnerMock, :run, 2, fn "docker", _args -> {:error, :not_found} end)

      assert Ports.taken(cluster, port_free?: fn _port -> false end, runner: CommandRunnerMock) ==
               [{443, :unknown}, {5111, :unknown}]
    end
  end
end
