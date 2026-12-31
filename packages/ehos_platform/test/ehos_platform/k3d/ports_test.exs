defmodule EhosPlatform.K3d.PortsTest do
  use ExUnit.Case, async: true

  import Hammox

  alias EhosPlatform.CommandRunnerMock
  alias EhosPlatform.K3d.Cluster
  alias EhosPlatform.K3d.LoopbackImpl
  alias EhosPlatform.K3d.LoopbackMock
  alias EhosPlatform.K3d.Ports

  doctest Ports

  setup :verify_on_exit!

  describe "free?/2" do
    test "is true when 127.0.0.1 can listen on the port, and false when it is in use" do
      expect(LoopbackMock, :listen, fn 443 -> :ok end)
      assert Ports.free?(443, loopback: LoopbackMock)

      expect(LoopbackMock, :listen, fn 443 -> {:error, :eaddrinuse} end)
      expect(LoopbackMock, :connect, fn 443 -> :ok end)
      refute Ports.free?(443, loopback: LoopbackMock)
    end

    # CI's Linux runner may not listen on 443, though Docker's daemon may (eh-os D-45).
    test "asks by a connection when this user may not listen, and counts only a refusal as free" do
      for {answer, free?} <- [
            {{:error, :econnrefused}, true},
            {:ok, false},
            {{:error, :timeout}, false},
            {{:error, :ehostunreach}, false}
          ] do
        expect(LoopbackMock, :listen, fn 443 -> {:error, :eacces} end)
        expect(LoopbackMock, :connect, fn 443 -> answer end)

        assert Ports.free?(443, loopback: LoopbackMock) == free?
      end
    end

    # A connection a stopped cluster closed holds the port in TIME_WAIT for a while.
    test "asks by a connection when the port is in use, and counts it free when nothing answers" do
      for {answer, free?} <- [{{:error, :econnrefused}, true}, {:ok, false}] do
        expect(LoopbackMock, :listen, fn 443 -> {:error, :eaddrinuse} end)
        expect(LoopbackMock, :connect, fn 443 -> answer end)

        assert Ports.free?(443, loopback: LoopbackMock) == free?
      end
    end
  end

  describe "LoopbackImpl" do
    test "cannot listen while something listens on every address, and can once it stops" do
      {:ok, socket} = :gen_tcp.listen(0, ip: {0, 0, 0, 0})
      {:ok, port} = :inet.port(socket)

      assert LoopbackImpl.listen(port) == {:error, :eaddrinuse}
      assert LoopbackImpl.connect(port) == :ok

      :ok = :gen_tcp.close(socket)
      assert LoopbackImpl.listen(port) == :ok
      assert LoopbackImpl.connect(port) == {:error, :econnrefused}
    end

    # eh-os#2512: the cluster publishes on 127.0.0.1 alone, so a listener only at another
    # loopback address, as a CI runner's proxy on 127.0.0.2:443, does not take the port. Linux
    # has every 127.x address; a computer without 127.0.0.2 tells nothing here.
    test "listens and connects at 127.0.0.1 alone" do
      for {:ok, socket} <- [:gen_tcp.listen(0, ip: {127, 0, 0, 2})] do
        {:ok, port} = :inet.port(socket)

        assert LoopbackImpl.listen(port) == :ok
        assert LoopbackImpl.connect(port) == {:error, :econnrefused}

        :ok = :gen_tcp.close(socket)
      end
    end
  end

  describe "taken/2" do
    setup do
      %{cluster: Cluster.ehos_local(config_file: "/a/k3d.yaml", kubeconfig: "/a/kubeconfig")}
    end

    test "is empty when every port is free, and asks Docker nothing", %{cluster: cluster} do
      stub(LoopbackMock, :listen, fn _port -> :ok end)
      assert Ports.taken(cluster, loopback: LoopbackMock, runner: CommandRunnerMock) == []
    end

    test "counts a port a container publishes as taken, also when it refuses a connection", %{
      cluster: cluster
    } do
      stub(LoopbackMock, :listen, fn _port -> {:error, :eaddrinuse} end)
      stub(LoopbackMock, :connect, fn _port -> {:error, :econnrefused} end)

      stub(CommandRunnerMock, :run, fn
        "docker", ["ps", "--filter", "publish=443" | _] ->
          {"k3d-ehos-serverlb\tehos\t127.0.0.1:443->443/tcp\n", 0}

        "docker", ["ps", "--filter", "publish=5111" | _] ->
          {"", 0}
      end)

      assert Ports.taken(cluster, loopback: LoopbackMock, runner: CommandRunnerMock) ==
               [{443, {:cluster, "ehos"}}]
    end

    test "names no container that publishes the port on another address", %{cluster: cluster} do
      stub(LoopbackMock, :listen, fn _port -> {:error, :eaddrinuse} end)
      stub(LoopbackMock, :connect, fn _port -> :ok end)

      stub(CommandRunnerMock, :run, fn "docker", ["ps" | _] ->
        {"proxy\t\t127.0.0.2:443->443/tcp, 127.0.0.2:5111->5111/tcp\n", 0}
      end)

      assert Ports.taken(cluster, loopback: LoopbackMock, runner: CommandRunnerMock) ==
               [{443, :unknown}, {5111, :unknown}]
    end

    test "names the cluster, the container or nothing that holds each taken port", %{
      cluster: cluster
    } do
      stub(LoopbackMock, :listen, fn _port -> {:error, :eaddrinuse} end)
      stub(LoopbackMock, :connect, fn _port -> :ok end)

      expect(CommandRunnerMock, :run, fn "docker",
                                         [
                                           "ps",
                                           "--filter",
                                           "publish=443",
                                           "--format",
                                           ~S({{.Names}}	{{.Label "k3d.cluster"}}	{{.Ports}})
                                         ] ->
        {"WARNING: a line Docker prints\nk3d-ehos-serverlb\tehos\t127.0.0.1:443->443/tcp\n", 0}
      end)

      expect(CommandRunnerMock, :run, fn "docker", ["ps", "--filter", "publish=5111" | _] ->
        {"registry\t\t0.0.0.0:5111->5000/tcp, [::]:5111->5000/tcp\n", 0}
      end)

      assert Ports.taken(cluster, loopback: LoopbackMock, runner: CommandRunnerMock) ==
               [{443, {:cluster, "ehos"}}, {5111, {:container, "registry"}}]

      expect(CommandRunnerMock, :run, 2, fn "docker", _args -> {:error, :not_found} end)

      assert Ports.taken(cluster, loopback: LoopbackMock, runner: CommandRunnerMock) ==
               [{443, :unknown}, {5111, :unknown}]
    end
  end
end
