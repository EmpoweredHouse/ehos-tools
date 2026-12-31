defmodule EhosPlatform.K3d.SubnetTest do
  use ExUnit.Case, async: true

  import Hammox

  alias EhosPlatform.CommandRunnerMock
  alias EhosPlatform.K3d.Cluster
  alias EhosPlatform.K3d.Subnet

  doctest Subnet

  @format ~S({{.Name}}{{range .IPAM.Config}}	{{.Subnet}}{{end}})

  setup :verify_on_exit!

  setup do
    %{
      local:
        Cluster.ehos_local(config_file: "/a/local/k3d.yaml", kubeconfig: "/a/local/kubeconfig")
    }
  end

  describe "taken/2" do
    test "names each other network whose subnet overlaps the cluster's, wider ones included", %{
      local: local
    } do
      mock_networks("""
      bridge\t172.17.0.0/16
      host
      k3d-ehos\t10.248.0.0/24
      k3d-old\t10.249.0.0/24
      vpn\t10.0.0.0/8
      dual\tfd00::/64\t10.249.0.128/25
      """)

      assert Subnet.taken(local, runner: CommandRunnerMock) == [
               {"k3d-old", "10.249.0.0/24"},
               {"vpn", "10.0.0.0/8"},
               {"dual", "10.249.0.128/25"}
             ]
    end

    test "leaves out the cluster's own network, which k3d uses again", %{local: local} do
      mock_networks("k3d-ehos-local\t10.249.0.0/24\n")

      assert Subnet.taken(local, runner: CommandRunnerMock) == []
    end

    # A network removed after `ls` fails `inspect`, which still lists the others.
    test "reads the networks Docker lists when inspect fails on one, and none without Docker", %{
      local: local
    } do
      mock_networks("k3d-old\t10.249.0.0/24\nError: No such network: gone-id\n", 1)
      assert Subnet.taken(local, runner: CommandRunnerMock) == [{"k3d-old", "10.249.0.0/24"}]

      expect(CommandRunnerMock, :run, fn "docker", ["network", "ls", "--quiet"] ->
        {"Cannot connect to the Docker daemon\n", 1}
      end)

      assert Subnet.taken(local, runner: CommandRunnerMock) == []
    end
  end

  describe "overlap?/2" do
    test "is true when one subnet holds the other, or they are the same" do
      for {a, b, overlap?} <- [
            {"10.249.0.0/24", "10.249.0.0/24", true},
            {"10.249.0.0/16", "10.249.0.0/24", true},
            {"10.249.0.0/24", "10.0.0.0/8", true},
            {"0.0.0.0/0", "10.249.0.0/24", true},
            {"10.249.0.64/26", "10.249.0.0/24", true},
            {"10.249.1.0/24", "10.249.0.0/24", false},
            {"10.250.0.0/16", "10.249.0.0/24", false},
            {"fd00::/8", "10.249.0.0/24", false},
            {"fd00::/8", "fd12::/64", true},
            {"not a subnet", "10.249.0.0/24", false},
            {"10.249.0.0/33", "10.249.0.0/24", false}
          ] do
        assert Subnet.overlap?(a, b) == overlap?, "#{a} and #{b}"
      end
    end
  end

  describe "said/2" do
    test "names every network, and asks to remove them only when nothing needed runs there", %{
      local: local
    } do
      assert Subnet.said([{"a", "10.249.0.0/24"}, {"b", "10.0.0.0/8"}], local) ==
               "The Docker networks a (10.249.0.0/24), b (10.0.0.0/8) overlap 10.249.0.0/24, " <>
                 "the subnet the network of the cluster ehos-local needs. Run `docker network " <>
                 "inspect NETWORK` to see what uses them. Remove them only if you no longer need " <>
                 "what runs on them: that can delete data. Then run this again"
    end
  end

  defp mock_networks(inspected, status \\ 0) do
    expect(CommandRunnerMock, :run, fn "docker", ["network", "ls", "--quiet"] ->
      {"one\ntwo\n", 0}
    end)

    expect(CommandRunnerMock, :run, fn "docker",
                                       ["network", "inspect", "--format", @format, "one", "two"] ->
      {inspected, status}
    end)
  end
end
