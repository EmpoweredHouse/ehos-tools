defmodule EhosPlatform.K3dTest do
  # The tests of eh-os's Ehos.Dev.Cluster that hold the cluster itself, moved with its code
  # (eh-os D-268), and the two clusters it now makes. No test runs Docker or k3d: a fake of both,
  # in an Agent, answers what they would, and records what was run.
  use ExUnit.Case, async: true

  import Hammox

  alias EhosPlatform.ClockMock
  alias EhosPlatform.CommandRunnerMock
  alias EhosPlatform.Failure
  alias EhosPlatform.K3d
  alias EhosPlatform.K3d.Cluster
  alias EhosPlatform.K3d.Definition
  alias EhosPlatform.K3d.LoopbackMock

  doctest K3d

  @moduletag :tmp_dir

  @digest "sha256:" <> String.duplicate("ab", 32)

  @port_taken {"ERRO Failed Cluster Start: ... failed to bind host port for " <>
                 "127.0.0.1:443:10.248.0.2:443/tcp: address already in use\n" <>
                 "ERRO Failed to create cluster >>> Rolling Back\n" <>
                 "INFO Successfully deleted cluster ehos-local\n" <>
                 "FATA Cluster creation FAILED, all changes have been rolled back!\n", 1}

  @port_taken_kept {"ERRO ... 127.0.0.1:443:10.248.0.2:443/tcp: address already in use\n" <>
                      "FATA Cluster creation FAILED, also the rollback failed\n", 1}

  @network_format ~S({{.Name}}{{range .IPAM.Config}}	{{.Subnet}}{{end}})

  setup :verify_on_exit!

  setup %{tmp_dir: dir} do
    local =
      Cluster.ehos_local(
        config_file: Path.join(dir, "local/k3d.yaml"),
        kubeconfig: Path.join(dir, "local/kubeconfig")
      )

    ehos = Cluster.ehos(config_file: Path.join(dir, "ehos/k3d.yaml"))
    %{local: local, ehos: ehos}
  end

  describe "the configuration k3d makes a cluster from" do
    test "publishes EHOS, the registry and the Kubernetes API on 127.0.0.1 alone", %{local: local} do
      config = Cluster.config(local)

      assert config["ports"] == [
               %{"port" => "127.0.0.1:443:443", "nodeFilters" => ["loadbalancer"]}
             ]

      assert config["kubeAPI"] == %{"host" => "127.0.0.1", "hostIP" => "127.0.0.1"}

      assert config["registries"] == %{
               "create" => %{
                 "name" => "k3d-ehos-local-registry.localhost",
                 "host" => "127.0.0.1",
                 "hostPort" => "5111"
               }
             }
    end

    test "runs the pinned k3s by its digest, with EHOS's flags, audit policy and number", %{
      local: local
    } do
      config = Cluster.config(local)

      assert config["image"] ==
               "rancher/k3s:v1.37.1-k3s1@sha256:ca7f37d993d82ef0dcdcfecb2e0e2618ea541dbaffc620c8cedebe01a82acd0d"

      assert for(
               %{"arg" => arg, "nodeFilters" => ["server:*"]} <-
                 config["options"]["k3s"]["extraArgs"],
               do: arg
             ) == [
               "--disable=traefik",
               "--disable=gateway-api-crd",
               "--kube-apiserver-arg=audit-policy-file=/etc/rancher/k3s/ehos-audit-policy.yaml",
               "--kube-apiserver-arg=audit-log-path=/var/log/ehos-apiserver/audit.log",
               "--kube-apiserver-arg=audit-log-maxsize=10",
               "--kube-apiserver-arg=audit-log-maxbackup=24",
               "--kube-apiserver-arg=audit-log-maxage=8"
             ]

      assert for(file <- config["files"], do: {file["destination"], file["nodeFilters"]}) == [
               {"/etc/rancher/k3s/ehos-audit-policy.yaml", ["server:*"]},
               {"/var/log/ehos-apiserver/audit.log", ["server:*"]}
             ]

      assert [%{"source" => policy}, %{"source" => "\n"}] = config["files"]

      assert %{"apiVersion" => "audit.k8s.io/v1", "kind" => "Policy"} =
               YamlElixir.read_from_string!(policy)

      assert config["options"]["runtime"]["labels"] == [
               %{"label" => "io.empoweredhouse.ehos.definition=1", "nodeFilters" => ["server:*"]}
             ]

      assert config["options"]["kubeconfig"] == %{
               "updateDefaultKubeconfig" => true,
               "switchCurrentContext" => false
             }
    end

    test "runs another k3s by its tag, for the oldest Kubernetes a release names", %{local: local} do
      assert Cluster.config(%{local | k3s: "v1.36.4-k3s1"})["image"] == "rancher/k3s:v1.36.4-k3s1"
    end

    test "is JSON that reads as the same YAML", %{local: local} do
      json = K3d.config(local)
      assert YamlElixir.read_from_string!(json) == Cluster.config(local)
      assert Jason.decode!(json) == Cluster.config(local)
    end
  end

  describe "the clusters ehos and ehos-local" do
    test "meet in no name, registry, context, subnet, kubeconfig, file or container", %{
      local: local,
      ehos: ehos
    } do
      for field <- [:name, :context, :registry, :subnet, :kubeconfig, :config_file, :command] do
        assert Map.fetch!(local, field) != Map.fetch!(ehos, field), "#{field} is the same"
      end

      assert MapSet.disjoint?(
               MapSet.new(Cluster.containers(local)),
               MapSet.new(Cluster.containers(ehos))
             )

      assert Cluster.config(local)["subnet"] != Cluster.config(ehos)["subnet"]
    end

    test "both publish EHOS on 443 and the registry on 5111, so one runs at a time", %{
      local: local,
      ehos: ehos
    } do
      assert {local.https_port, local.registry_port} == {443, 5111}
      assert {ehos.https_port, ehos.registry_port} == {443, 5111}
    end

    test "differ in the restart policy: ehos-local waits for its start", %{
      local: local,
      ehos: ehos
    } do
      assert {ehos.restart, local.restart} == {true, false}
    end

    # An empty KUBECONFIG is the default file to k3d and kubectl, and one with `:` a list to k3d.
    test "ehos-local needs a kubeconfig of its own, at one absolute path" do
      for kubeconfig <- [nil, "", "kubeconfig", "/a/kubeconfig:/b/kubeconfig"] do
        assert_raise ArgumentError,
                     "the cluster ehos-local needs a kubeconfig of its own, at an absolute path " <>
                       "without a colon",
                     fn ->
                       Cluster.ehos_local(config_file: "/a/k3d.yaml", kubeconfig: kubeconfig)
                     end
      end
    end

    test "ehos takes the default kubeconfig, or one of its own at one absolute path" do
      assert Cluster.ehos(config_file: "k3d.yaml", kubeconfig: "/a/kubeconfig").kubeconfig ==
               "/a/kubeconfig"

      for kubeconfig <- ["", "kubeconfig", "/a/kubeconfig:/b/kubeconfig"] do
        assert_raise ArgumentError,
                     "the cluster ehos needs a kubeconfig of its own, at an absolute path " <>
                       "without a colon",
                     fn -> Cluster.ehos(config_file: "k3d.yaml", kubeconfig: kubeconfig) end
      end
    end

    test "both refuse a k3s that is not a release, and a port of EHOS other than 443" do
      assert_raise ArgumentError,
                   ~s(the k3s of the cluster ehos must be a release as rancher/k3s tags it, ) <>
                     ~s(such as v1.37.1-k3s1, not "latest"),
                   fn -> Cluster.ehos(config_file: "k3d.yaml", k3s: "latest") end

      # The node's form of the version, which no image tag can hold.
      assert_raise ArgumentError,
                   ~s(the k3s of the cluster ehos must be a release as rancher/k3s tags it, ) <>
                     ~s(such as v1.37.1-k3s1, not "v1.37.1+k3s1"),
                   fn -> Cluster.ehos(config_file: "k3d.yaml", k3s: "v1.37.1+k3s1") end

      # A tag's form whose version does not parse, which checking the cluster compares.
      assert_raise ArgumentError,
                   ~s(the k3s of the cluster ehos must be a release as rancher/k3s tags it, ) <>
                     ~s(such as v1.37.1-k3s1, not "v01.37.1-k3s1"),
                   fn -> Cluster.ehos(config_file: "k3d.yaml", k3s: "v01.37.1-k3s1") end

      assert_raise ArgumentError,
                   ~s(the k3s of the cluster ehos-local must be a release as rancher/k3s tags it, ) <>
                     ~s(such as v1.37.1-k3s1, not "v1.037.1-k3s1"),
                   fn ->
                     Cluster.ehos_local(
                       config_file: "/a/k3d.yaml",
                       kubeconfig: "/a/kubeconfig",
                       k3s: "v1.037.1-k3s1"
                     )
                   end

      assert_raise ArgumentError,
                   "the cluster ehos-local publishes EHOS on 443, which its address names",
                   fn ->
                     Cluster.ehos_local(
                       config_file: "/a/k3d.yaml",
                       kubeconfig: "/a/kubeconfig",
                       https_port: 8443
                     )
                   end
    end
  end

  describe "create/2 on a computer without the cluster" do
    test "writes the configuration, makes ehos-local with its own KUBECONFIG, names its context and stops Docker restarting it",
         %{local: local} do
      calls = mock_docker()

      assert K3d.create(local, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:ok, :created}

      env = [{"KUBECONFIG", local.kubeconfig}]

      assert calls.() == [
               {"k3d", ["cluster", "list", "--output", "json"], env},
               {"docker", ["network", "ls", "--quiet"], []},
               {"docker", ["network", "inspect", "--format", @network_format, "bridge-id"], []},
               {"k3d", ["cluster", "create", "--config", local.config_file], env},
               {"kubectl",
                ["--kubeconfig", local.kubeconfig, "config", "get-contexts", "--output=name"],
                []},
               {"k3d",
                [
                  "kubeconfig",
                  "merge",
                  "ehos-local",
                  "--kubeconfig-merge-default",
                  "--kubeconfig-switch-context=false"
                ], env},
               {"kubectl",
                [
                  "--kubeconfig",
                  local.kubeconfig,
                  "config",
                  "rename-context",
                  "k3d-ehos-local",
                  "ehos-local"
                ], []},
               {"docker",
                [
                  "update",
                  "--restart",
                  "no",
                  "k3d-ehos-local-server-0",
                  "k3d-ehos-local-serverlb",
                  "k3d-ehos-local-registry.localhost"
                ], []}
             ]

      assert Jason.decode!(File.read!(local.config_file)) == Cluster.config(local)
      assert mode(Path.dirname(local.kubeconfig)) == 0o700
      assert mode(local.kubeconfig) == 0o600
    end

    test "makes ehos as before: the default kubeconfig, k3d's context, and Docker restarts it", %{
      ehos: ehos
    } do
      calls = mock_docker()

      assert K3d.create(ehos, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:ok, :created}

      assert calls.() == [
               {"k3d", ["cluster", "list", "--output", "json"], nil},
               {"docker", ["network", "ls", "--quiet"], []},
               {"docker", ["network", "inspect", "--format", @network_format, "bridge-id"], []},
               {"k3d", ["cluster", "create", "--config", ehos.config_file], nil},
               {"kubectl", ["config", "get-contexts", "--output=name"], []}
             ]
    end

    test "refuses while the other cluster holds the ports, naming it, and makes nothing", %{
      local: local
    } do
      calls = mock_docker(clusters: [%{name: "ehos", running: true}], taken: [443, 5111])

      assert K3d.create(local, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:error,
                "Port 443 is held by the k3d cluster ehos. Stop that cluster, then run this " <>
                  "again. Port 5111 is held by the k3d cluster ehos. Stop that cluster, then run " <>
                  "this again"}

      refute Enum.any?(calls.(), &match?({"k3d", ["cluster", "create" | _], _}, &1))
      refute File.exists?(local.config_file)
    end

    test "says a port is in use when Docker does not know what holds it", %{local: local} do
      mock_docker(taken: [443])

      assert K3d.create(local, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:error,
                "Port 443 is in use, or could not be checked. Stop whatever listens on it, then " <>
                  "run this again"}
    end

    test "refuses while another network holds a part of the subnet, naming it, and makes nothing",
         %{local: local} do
      calls = mock_docker(networks: [{"k3d-old", "10.249.0.0/16"}])

      assert K3d.create(local, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:error,
                "The Docker network k3d-old (10.249.0.0/16) overlaps 10.249.0.0/24, the subnet " <>
                  "the network of the cluster ehos-local needs. Run `docker network inspect " <>
                  "NETWORK` to see what uses it. Remove it only if you no longer need what " <>
                  "runs on it: that can delete data. Then run this again"}

      refute Enum.any?(calls.(), &match?({"k3d", ["cluster", "create" | _], _}, &1))
      refute File.exists?(local.config_file)
    end

    test "makes the cluster on the network an earlier run left", %{local: local} do
      mock_docker(networks: [{"k3d-ehos-local", "10.249.0.0/24"}])

      assert K3d.create(local, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:ok, :created}
    end

    test "says what to do when Docker refuses the network after the check", %{local: local} do
      overlaps =
        "INFO Creating network 'k3d-ehos-local'\n" <>
          "ERRO Failed to create cluster network: docker failed to create new network " <>
          "'k3d-ehos-local': Error response from daemon: invalid pool request: Pool overlaps " <>
          "with other one on this address space\n" <>
          "FATA Cluster creation FAILED, also FAILED to rollback changes!\n"

      calls = mock_docker(creates: [{overlaps, 1}])

      assert K3d.create(local, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:error,
                Failure.new(
                  "`k3d` failed with exit status 1. Docker refused the network of the cluster: " <>
                    "another Docker network holds a part of 10.249.0.0/24, the subnet it needs. " <>
                    "Run `docker network ls`, then `docker network inspect NETWORK` to find it. " <>
                    "Remove it only if you no longer need what runs on it: that can delete " <>
                    "data. Then run this again",
                  "k3d",
                  overlaps
                )}

      assert length(for {"k3d", ["cluster", "create" | _], _} <- calls.(), do: :create) == 1
    end

    test "makes the cluster again when a port was taken while k3d started it, then goes on", %{
      local: local
    } do
      expect(ClockMock, :sleep, fn 10_000 -> :ok end)
      calls = mock_docker(creates: [@port_taken])
      test = self()

      assert K3d.create(local,
               runner: CommandRunnerMock,
               loopback: LoopbackMock,
               clock: ClockMock,
               progress: &send(test, {:progress, &1})
             ) == {:ok, :created}

      assert length(for {"k3d", ["cluster", "create" | _], _} <- calls.(), do: :create) == 2

      assert_received {:progress,
                       {:warning, "A port the cluster needs was taken while k3d started it",
                        "k3d removed what it made. Trying again in 10 seconds (attempt 2 of 3)."}}
    end

    test "says k3d's failure when the port stays taken, after three tries", %{local: local} do
      expect(ClockMock, :sleep, 2, fn 10_000 -> :ok end)
      mock_docker(creates: List.duplicate(@port_taken, 3))

      assert {:error, %Failure{said: said, tool_output: [{"k3d", output}]}} =
               K3d.create(local,
                 runner: CommandRunnerMock,
                 loopback: LoopbackMock,
                 clock: ClockMock
               )

      assert said ==
               "`k3d` failed with exit status 1. A port the cluster needs was taken while k3d " <>
                 "started it. Stop whatever listens on it, then run this again"

      assert output == elem(@port_taken, 0)
    end

    test "does not try again when k3d could not roll back what it made", %{local: local} do
      calls = mock_docker(creates: [@port_taken_kept])

      assert {:error, %Failure{said: said}} =
               K3d.create(local,
                 runner: CommandRunnerMock,
                 loopback: LoopbackMock,
                 clock: ClockMock
               )

      assert said ==
               "`k3d` failed with exit status 1. A port the cluster needs was taken while k3d " <>
                 "started it, and k3d could not remove what it made. Run `ehosctl local down`, " <>
                 "stop whatever listens on the port, then run this again"

      assert length(for {"k3d", ["cluster", "create" | _], _} <- calls.(), do: :create) == 1
    end

    test "does not try again when k3d fails for another reason", %{local: local} do
      mock_docker(creates: [{"FATA no space left on device\n", 1}])

      assert K3d.create(local,
               runner: CommandRunnerMock,
               loopback: LoopbackMock,
               clock: ClockMock
             ) ==
               {:error,
                Failure.new(
                  "`k3d` failed with exit status 1.",
                  "k3d",
                  "FATA no space left on device\n"
                )}
    end

    test "says that k3d is missing", %{local: local} do
      stub(CommandRunnerMock, :run_env, fn "k3d", _args, _env -> {:error, :not_found} end)

      assert K3d.create(local, runner: CommandRunnerMock) ==
               {:error, "`k3d` is not installed, or not on the PATH"}
    end

    test "names the path it could not write", %{tmp_dir: dir} do
      File.write!(Path.join(dir, "file"), "")
      config_file = Path.join(dir, "file/k3d.yaml")

      local =
        Cluster.ehos_local(config_file: config_file, kubeconfig: Path.join(dir, "kubeconfig"))

      mock_docker([])

      assert K3d.create(local, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:error,
                "Could not write the files of the cluster ehos-local at #{config_file}: " <>
                  "not a directory"}
    end
  end

  describe "create/2 on a computer with the cluster" do
    test "keeps it without checking its ports, and finishes what a stopped run left", %{
      local: local
    } do
      calls =
        mock_docker(
          clusters: [%{name: "ehos-local", running: true, contexts: ["k3d-ehos-local"]}]
        )

      assert K3d.create(local,
               runner: CommandRunnerMock,
               loopback: LoopbackMock
             ) ==
               {:ok, :kept}

      assert Enum.any?(
               calls.(),
               &match?({"kubectl", [_, _, "config", "rename-context" | _], _}, &1)
             )

      assert Enum.any?(calls.(), &match?({"docker", ["update", "--restart", "no" | _], _}, &1))
      refute Enum.any?(calls.(), &match?({"k3d", ["cluster", "create" | _], _}, &1))
    end

    test "renames nothing when the context has its name, and keeps the kubeconfig to its user",
         %{local: local} do
      calls = mock_docker(clusters: [%{name: "ehos-local", running: true}])
      written([{"KUBECONFIG", local.kubeconfig}])

      assert K3d.create(local, runner: CommandRunnerMock) == {:ok, :kept}
      refute Enum.any?(calls.(), &match?({"k3d", ["kubeconfig" | _], _}, &1))
      assert mode(local.kubeconfig) == 0o600
    end

    test "writes the kubeconfig of a kept cluster again when a stopped run left none", %{
      local: local
    } do
      calls = mock_docker(clusters: [%{name: "ehos-local", running: true}])

      assert K3d.create(local, runner: CommandRunnerMock) == {:ok, :kept}
      assert Enum.any?(calls.(), &match?({"k3d", ["kubeconfig", "merge" | _], _}, &1))
      assert mode(local.kubeconfig) == 0o600
    end

    test "writes k3d's context of ehos again when the default kubeconfig lacks it", %{
      ehos: ehos
    } do
      calls = mock_docker(clusters: [%{name: "ehos", running: true, contexts: []}])

      assert K3d.create(ehos, runner: CommandRunnerMock) == {:ok, :kept}
      assert Enum.any?(calls.(), &match?({"k3d", ["kubeconfig", "merge", "ehos" | _], _}, &1))
      refute Enum.any?(calls.(), fn {_program, args, _env} -> "rename-context" in args end)
    end

    test "refuses one made before EHOS was served on 443, since k3d cannot add the port", %{
      ehos: ehos
    } do
      mock_docker(clusters: [%{name: "ehos", running: true, published: [8080]}])

      assert K3d.create(ehos, runner: CommandRunnerMock) ==
               {:error,
                "The cluster ehos does not publish port 443: it was made before EHOS was served " <>
                  "at https://ehos.localhost (eh-os D-45). Run `mix ehos.cluster down`, then " <>
                  "`mix ehos.cluster up`"}
    end

    test "says so when k3d's description cannot be read, instead of calling the cluster an old one",
         %{ehos: ehos} do
      mock_docker(clusters: [%{name: "ehos", running: true}], description: "[]")

      assert K3d.create(ehos, runner: CommandRunnerMock) ==
               {:error, "`k3d cluster get` did not describe a load balancer:\n[]"}
    end

    test "says why when k3d cannot list its clusters, and makes nothing", %{local: local} do
      stub(CommandRunnerMock, :run_env, fn "k3d", ["cluster", "list" | _], _env ->
        {"FATA Cannot connect to the Docker daemon\n", 1}
      end)

      assert K3d.create(local, runner: CommandRunnerMock) ==
               {:error,
                Failure.new(
                  "`k3d` failed with exit status 1.",
                  "k3d",
                  "FATA Cannot connect to the Docker daemon\n"
                )}
    end
  end

  describe "check/2 and kubernetes/2" do
    test "pass a cluster on the pinned release, another revision of it, or a newer one", %{
      ehos: ehos
    } do
      for running <- ["v1.37.1+k3s1", "v1.37.1+k3s2", "v1.38.0+k3s1 v1.37.2+k3s1"] do
        mock_docker(clusters: [%{name: "ehos", running: true, k3s: running}])
        assert K3d.check(ehos, runner: CommandRunnerMock) == :ok
        assert K3d.kubernetes(ehos, runner: CommandRunnerMock) == {:ok, String.split(running)}
      end
    end

    test "refuse a cluster on an older k3s than the cluster is made with, naming both and what to do",
         %{ehos: ehos} do
      mock_docker(clusters: [%{name: "ehos", running: true, k3s: "v1.36.4+k3s1"}])

      assert K3d.check(ehos, runner: CommandRunnerMock) ==
               {:error,
                "The cluster ehos runs k3s v1.36.4+k3s1, older than the v1.37.1-k3s1 it is made " <>
                  "with now, on which a policy made again refuses every new environment's pods " <>
                  "(eh-os D-148). Run `mix ehos.cluster down`, then `mix ehos.cluster up`"}

      assert K3d.check(%{ehos | k3s: "v1.36.4-k3s1"}, runner: CommandRunnerMock) == :ok
    end

    test "refuse a cluster where no node says which k3s it runs, or one says what is not a release",
         %{ehos: ehos} do
      mock_docker(clusters: [%{name: "ehos", running: true, k3s: ""}])

      assert K3d.check(ehos, runner: CommandRunnerMock) ==
               {:error, "No node of the cluster ehos said which k3s it runs"}

      mock_docker(clusters: [%{name: "ehos", running: true, k3s: "v1.37.1+k3s1 latest"}])

      assert K3d.kubernetes(ehos, runner: CommandRunnerMock) ==
               {:error, ~s(A node of the cluster ehos runs k3s "latest", which is not a release)}
    end

    test "ask the cluster through its own kubeconfig and context", %{local: local} do
      calls = mock_docker(clusters: [%{name: "ehos-local", running: true}])

      assert K3d.check(local, runner: CommandRunnerMock) == :ok

      kubeconfig = local.kubeconfig

      assert Enum.any?(
               calls.(),
               &match?(
                 {"kubectl",
                  ["--kubeconfig", ^kubeconfig, "--context", "ehos-local", "get", "nodes" | _],
                  []},
                 &1
               )
             )
    end
  end

  describe "definition/2" do
    test "reads the number of the definition from the server's container", %{local: local} do
      calls = mock_docker(clusters: [%{name: "ehos-local", running: true, definition: "1"}])

      assert K3d.definition(local, runner: CommandRunnerMock) == {:ok, 1}

      assert [
               {"docker",
                [
                  "inspect",
                  "--format",
                  ~s({{index .Config.Labels "io.empoweredhouse.ehos.definition"}}),
                  "k3d-ehos-local-server-0"
                ], []}
             ] == calls.() |> Enum.filter(&match?({"docker", ["inspect" | _], _}, &1))
    end

    test "is 0 for a cluster made before numbers were written, which lacks what came after", %{
      ehos: ehos
    } do
      for label <- ["", "<no value>"] do
        mock_docker(clusters: [%{name: "ehos", running: true, definition: label}])
        assert K3d.definition(ehos, runner: CommandRunnerMock) == {:ok, 0}
      end

      assert Definition.lacks(0) == [
               "the Kubernetes API published on 127.0.0.1 alone, and not on every address of " <>
                 "this computer"
             ]
    end

    test "refuses a label that is not a number", %{ehos: ehos} do
      mock_docker(clusters: [%{name: "ehos", running: true, definition: "one"}])

      assert K3d.definition(ehos, runner: CommandRunnerMock) ==
               {:error,
                ~s(The container k3d-ehos-server-0 names a definition that is not a number: "one")}
    end
  end

  # eh-os#2551: k3d can give a node that starts again another address than the chart's policies
  # name.
  describe "start/2" do
    test "starts the load balancer first, then the cluster, and says the policies are current", %{
      local: local
    } do
      calls = mock_docker(clusters: [%{name: "ehos-local", running: false}])

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:ok, :current}

      env = [{"KUBECONFIG", local.kubeconfig}]

      assert [
               {"docker", ["start", "k3d-ehos-local-serverlb"], []},
               {"k3d", ["cluster", "start", "ehos-local"], ^env}
             ] =
               Enum.filter(
                 calls.(),
                 &(match?({"docker", ["start" | _], _}, &1) or
                     match?({"k3d", ["cluster", "start" | _], _}, &1))
               )
    end

    test "leaves a node with a fixed address to k3d, after stopping the cluster's own container that holds it",
         %{local: local} do
      calls =
        mock_docker(
          clusters: [%{name: "ehos-local", running: false}],
          fixed_address: "10.249.0.3",
          holders:
            "k3d-ehos-local-registry.localhost 10.249.0.2/24\n" <>
              "k3d-ehos-local-serverlb 10.249.0.3/24\npostgres-stand-in 10.249.0.14/24\n"
        )

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:ok, :current}

      assert [
               {"docker", ["stop", "k3d-ehos-local-serverlb"], []},
               # k3d writes CoreDNS's NodeHosts only for a node it starts itself.
               {"k3d", ["cluster", "start", "ehos-local"], _env}
             ] =
               Enum.filter(
                 calls.(),
                 &(match?({"docker", [verb | _], _} when verb in ["start", "stop"], &1) or
                     match?({"k3d", ["cluster", "start" | _], _}, &1))
               )
    end

    test "refuses, and names it, when a container that is not the cluster's holds the node's address, starting and stopping nothing",
         %{local: local} do
      calls =
        mock_docker(
          clusters: [%{name: "ehos-local", running: false}],
          fixed_address: "10.249.0.3",
          holders: "k3d-ehos-local-serverlb 10.249.0.3/24\npostgres-stand-in 10.249.0.3/24\n"
        )

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:error,
                "The container postgres-stand-in holds 10.249.0.3, the address of the node of " <>
                  "the cluster ehos-local, so it cannot start. Take it off the network with " <>
                  "`docker network disconnect k3d-ehos-local postgres-stand-in`, then start again"}

      refute Enum.any?(
               calls.(),
               &(match?({"docker", [verb | _], _} when verb in ["start", "stop"], &1) or
                   match?({"k3d", ["cluster", "start" | _], _}, &1))
             )
    end

    test "says which containers hold the node's address, the cluster's own apart", %{
      local: local
    } do
      mock_docker(
        clusters: [%{name: "ehos-local", running: false}],
        fixed_address: "WARNING: a note of Docker's\n10.249.0.3",
        holders:
          "k3d-ehos-local-server-0 10.249.0.3/24\nk3d-ehos-local-serverlb 10.249.0.3/24\n" <>
            "postgres-stand-in 10.249.0.3/24\nk3d-ehos-local-registry.localhost 10.249.0.2/24\n"
      )

      assert K3d.address_holders(local, runner: CommandRunnerMock) == %{
               address: "10.249.0.3",
               own: ["k3d-ehos-local-serverlb"],
               other: ["postgres-stand-in"]
             }
    end

    test "says no node's address is held for a node with no fixed address", %{local: local} do
      mock_docker(clusters: [%{name: "ehos-local", running: false}])
      assert K3d.address_holders(local, runner: CommandRunnerMock) == nil
    end

    test "says the addresses the node moved to, once the Service names them alone", %{
      local: local
    } do
      stub(ClockMock, :sleep, fn 2_000 -> :ok end)

      # The Service names the old address beside the new one, then the new one alone.
      mock_docker(
        clusters: [%{name: "ehos-local", running: false}],
        node_address: "192.168.107.2",
        slices: [["192.168.107.3", "192.168.107.2"], ["192.168.107.2"]]
      )

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock, clock: ClockMock) ==
               {:ok, {:moved, ["192.168.107.2/32"]}}
    end

    test "waits for the API server, whatever k3d said, and says what k3d said if it never answers",
         %{local: local} do
      stub(ClockMock, :sleep, fn 2_000 -> :ok end)
      refused = {"The connection to the server was refused\n", 1}
      started = {"FATA failed to read a log line\n", 1}

      mock_docker(clusters: [%{name: "ehos-local"}], started: started, ready: [refused, refused])

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock, clock: ClockMock) ==
               {:ok, :current}

      mock_docker(
        clusters: [%{name: "ehos-local"}],
        started: started,
        ready: List.duplicate(refused, 90)
      )

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock, clock: ClockMock) ==
               {:error,
                "The API server of ehos-local did not answer after 90 attempts. k3d said:\n" <>
                  "FATA failed to read a log line\n"}
    end

    test "says at once which containers stopped while k3d started the cluster, with their logs",
         %{local: local} do
      mock_docker(
        clusters: [%{name: "ehos-local"}],
        started:
          {"FATA Node k3d-ehos-local-serverlb failed to get ready: node is running=false\n", 1},
        ready: [{"The connection to the server was refused\n", 1}],
        exited: [{"k3d-ehos-local-server-0", 0}, {"k3d-ehos-local-serverlb", 1}],
        logs: %{
          "k3d-ehos-local-serverlb" =>
            "nginx: [emerg] host not found in upstream \"k3d-ehos-local-server-0:6443\"\n"
        }
      )

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock, clock: ClockMock) ==
               {:error,
                %EhosPlatform.Failure{
                  said:
                    "k3d could not start the cluster ehos-local: the containers " <>
                      "k3d-ehos-local-server-0 (exit status 0) and k3d-ehos-local-serverlb " <>
                      "(exit status 1) stopped while k3d started the cluster. Start it again " <>
                      "with `ehosctl local start`.",
                  tool_output: [
                    {"k3d",
                     "FATA Node k3d-ehos-local-serverlb failed to get ready: node is running=false\n"},
                    {"k3d-ehos-local-serverlb",
                     "nginx: [emerg] host not found in upstream \"k3d-ehos-local-server-0:6443\"\n"}
                  ]
                }}

      mock_docker(
        clusters: [%{name: "ehos-local"}],
        started: {"FATA failed\n", 1},
        ready: [{"refused\n", 1}],
        exited: [{"k3d-ehos-local-serverlb", 1}]
      )

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock, clock: ClockMock) ==
               {:error,
                %EhosPlatform.Failure{
                  said:
                    "k3d could not start the cluster ehos-local: the container " <>
                      "k3d-ehos-local-serverlb stopped with exit status 1 while k3d started the " <>
                      "cluster. Start it again with `ehosctl local start`.",
                  tool_output: [{"k3d", "FATA failed\n"}]
                }}
    end

    test "names the three containers that stopped while k3d started the cluster", %{local: local} do
      mock_docker(
        clusters: [%{name: "ehos-local"}],
        started: {"FATA failed\n", 1},
        ready: [{"refused\n", 1}],
        exited: [
          {"k3d-ehos-local-server-0", 0},
          {"k3d-ehos-local-serverlb", 1},
          {"k3d-ehos-local-registry.localhost", 2}
        ]
      )

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock, clock: ClockMock) ==
               {:error,
                %EhosPlatform.Failure{
                  said:
                    "k3d could not start the cluster ehos-local: the containers " <>
                      "k3d-ehos-local-server-0 (exit status 0), k3d-ehos-local-serverlb " <>
                      "(exit status 1) and k3d-ehos-local-registry.localhost (exit status 2) " <>
                      "stopped while k3d started the cluster. Start it again with " <>
                      "`ehosctl local start`.",
                  tool_output: [{"k3d", "FATA failed\n"}]
                }}
    end

    test "waits for the API server while the containers k3d did not reach stay stopped from before",
         %{local: local} do
      stub(ClockMock, :sleep, fn 2_000 -> :ok end)

      mock_docker(
        clusters: [%{name: "ehos-local"}],
        started: {"FATA failed to read a log line\n", 1},
        ready: [{"refused\n", 1}],
        stopped: ["k3d-ehos-local-serverlb", "k3d-ehos-local-registry.localhost"]
      )

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock, clock: ClockMock) ==
               {:error,
                "k3d could not start every container of the cluster ehos-local. k3d said:\n" <>
                  "FATA failed to read a log line\n"}
    end

    test "waits for the API server when k3d started the cluster, or Docker starts its containers again",
         %{local: local, ehos: ehos} do
      stub(ClockMock, :sleep, fn 2_000 -> :ok end)

      mock_docker(
        clusters: [%{name: "ehos-local"}],
        ready: [{"refused\n", 1}],
        exited: [{"k3d-ehos-local-serverlb", 1}]
      )

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock, clock: ClockMock) ==
               {:ok, :current}

      mock_docker(
        clusters: [%{name: "ehos"}],
        started: {"FATA failed\n", 1},
        ready: [{"refused\n", 1}],
        exited: [{"k3d-ehos-serverlb", 1}]
      )

      assert {:error, "k3d could not start every container of the cluster ehos. k3d said:\n" <> _} =
               K3d.start(ehos,
                 runner: CommandRunnerMock,
                 loopback: LoopbackMock,
                 clock: ClockMock
               )
    end

    test "counts a container that started up to 30 seconds before the start began, for Docker's clock",
         %{local: local} do
      stub(ClockMock, :sleep, fn 2_000 -> :ok end)

      mock_docker(
        clusters: [%{name: "ehos-local"}],
        started: {"FATA failed\n", 1},
        ready: [{"refused\n", 1}],
        exited: [{"k3d-ehos-local-serverlb", 1, "2026-12-31T01:32:43Z"}]
      )

      assert {:error,
              %EhosPlatform.Failure{said: "k3d could not start the cluster ehos-local: " <> _}} =
               K3d.start(local,
                 runner: CommandRunnerMock,
                 loopback: LoopbackMock,
                 clock: ClockMock
               )

      mock_docker(
        clusters: [%{name: "ehos-local"}],
        started: {"FATA failed\n", 1},
        ready: [{"refused\n", 1}],
        exited: [{"k3d-ehos-local-serverlb", 1, "2026-12-31T01:32:41Z"}]
      )

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock, clock: ClockMock) ==
               {:error,
                "k3d could not start every container of the cluster ehos-local. k3d said:\n" <>
                  "FATA failed\n"}
    end

    test "names a container that stopped before the last attempt", %{local: local} do
      stub(ClockMock, :sleep, fn 2_000 -> :ok end)

      mock_docker(
        clusters: [%{name: "ehos-local"}],
        started: {"FATA failed\n", 1},
        ready: List.duplicate({"refused\n", 1}, 90),
        exited: [{"k3d-ehos-local-serverlb", 1}]
      )

      # Docker says the load balancer runs on the first 89 attempts, and exited on the last.
      asked = :counters.new(1, [])

      stub(CommandRunnerMock, :run_bounded, fn
        "docker", ["inspect" | _], 10_000 ->
          :counters.add(asked, 1, 1)
          state = if :counters.get(asked, 1) < 90, do: "running 0", else: "exited 1"
          {"/k3d-ehos-local-serverlb #{state} 2026-12-31T01:33:16Z\n", 0}

        "docker", ["logs" | _], 10_000 ->
          {"", 0}
      end)

      assert {:error,
              %EhosPlatform.Failure{
                said:
                  "k3d could not start the cluster ehos-local: the container " <>
                    "k3d-ehos-local-serverlb stopped with exit status 1 while k3d started the " <>
                    "cluster. Start it again with `ehosctl local start`."
              }} =
               K3d.start(local,
                 runner: CommandRunnerMock,
                 loopback: LoopbackMock,
                 clock: ClockMock
               )
    end

    test "asks Docker no more in this start once it did not answer", %{local: local} do
      stub(ClockMock, :sleep, fn 2_000 -> :ok end)

      mock_docker(
        clusters: [%{name: "ehos-local"}],
        started: {"FATA failed\n", 1},
        ready: List.duplicate({"refused\n", 1}, 90),
        exited: [{"k3d-ehos-local-serverlb", 1}]
      )

      expect(CommandRunnerMock, :run_bounded, fn "docker", ["inspect" | _], 10_000 ->
        {:error, :timeout}
      end)

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock, clock: ClockMock) ==
               {:error,
                "The API server of ehos-local did not answer after 90 attempts. k3d said:\n" <>
                  "FATA failed\n"}
    end

    test "refuses a start k3d failed while a container of the cluster stays stopped", %{
      local: local
    } do
      mock_docker(
        clusters: [%{name: "ehos-local"}],
        started: {"FATA failed to start the registry\n", 1},
        stopped: ["k3d-ehos-local-registry.localhost"]
      )

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:error,
                "k3d could not start every container of the cluster ehos-local. k3d said:\n" <>
                  "FATA failed to start the registry\n"}
    end

    test "says the address moved when one policy still names the old one", %{local: local} do
      mock_docker(
        clusters: [%{name: "ehos-local"}],
        pinned: ["192.168.107.3/32", "192.168.107.2/32"]
      )

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:ok, {:moved, ["192.168.107.3/32"]}}
    end

    test "says when the Service never names the node's address", %{local: local} do
      stub(ClockMock, :sleep, fn 2_000 -> :ok end)
      mock_docker(clusters: [%{name: "ehos-local"}], node_address: "192.168.107.2")

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock, clock: ClockMock) ==
               {:error,
                "The kubernetes Service of ehos-local names 192.168.107.3/32, not the node's " <>
                  "192.168.107.2/32, after 90 attempts"}

      mock_docker(clusters: [%{name: "ehos-local"}], node_address: "192.168.107.2", slices: [[]])

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock, clock: ClockMock) ==
               {:error,
                "The kubernetes Service of ehos-local names no address, not the node's " <>
                  "192.168.107.2/32, after 90 attempts"}
    end

    test "reads only an address from Docker, and is current when the policies admit any", %{
      local: local
    } do
      mock_docker(
        clusters: [%{name: "ehos-local"}],
        node_address: "WARNING: a config file 192.168.107.2",
        slices: [["192.168.107.2"]],
        pinned: "0.0.0.0/0"
      )

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:ok, :current}
    end

    test "refuses while the other cluster holds the ports, naming it, and starts nothing", %{
      local: local
    } do
      calls =
        mock_docker(
          clusters: [%{name: "ehos", running: true}, %{name: "ehos-local", running: false}],
          taken: [443, 5111]
        )

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:error,
                "Port 443 is held by the k3d cluster ehos. Stop that cluster, then run this " <>
                  "again. Port 5111 is held by the k3d cluster ehos. Stop that cluster, then run " <>
                  "this again"}

      refute Enum.any?(calls.(), &match?({_program, ["start" | _], _env}, &1))
      refute Enum.any?(calls.(), &match?({"k3d", ["cluster", "start" | _], _env}, &1))
    end

    test "checks a cluster that runs, whose own containers hold its ports", %{local: local} do
      mock_docker(clusters: [%{name: "ehos-local", running: true}], taken: [443, 5111])

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:ok, :current}
    end

    test "starts nothing when there is no cluster", %{local: local} do
      calls = mock_docker()

      assert K3d.start(local, runner: CommandRunnerMock, loopback: LoopbackMock) ==
               {:error, "There is no cluster ehos-local. Run `ehosctl local up`"}

      refute Enum.any?(calls.(), &match?({"k3d", ["cluster", "start" | _], _}, &1))
    end
  end

  describe "stop/2" do
    test "stops the cluster, and says when there is none", %{local: local} do
      calls = mock_docker(clusters: [%{name: "ehos-local", running: true}])

      assert K3d.stop(local, runner: CommandRunnerMock) == {:ok, :stopped}

      assert {"k3d", ["cluster", "stop", "ehos-local"], [{"KUBECONFIG", local.kubeconfig}]} in calls.()

      mock_docker()
      assert K3d.stop(local, runner: CommandRunnerMock) == {:ok, :absent}
    end
  end

  describe "delete/2" do
    test "deletes ehos-local, its registry and its context, and leaves ehos as it was", %{
      local: local
    } do
      calls =
        mock_docker(
          clusters: [
            %{name: "ehos", running: true},
            %{name: "ehos-local", running: true}
          ]
        )

      File.mkdir_p!(Path.dirname(local.kubeconfig))
      File.write!(local.kubeconfig, "apiVersion: v1\n")

      assert K3d.delete(local, runner: CommandRunnerMock) == {:ok, :deleted}

      env = [{"KUBECONFIG", local.kubeconfig}]

      assert calls.() == [
               {"k3d", ["cluster", "list", "--output", "json"], env},
               {"k3d", ["cluster", "delete", "--config", local.config_file], env},
               {"kubectl",
                ["--kubeconfig", local.kubeconfig, "config", "get-contexts", "--output=name"],
                []},
               {"kubectl",
                ["--kubeconfig", local.kubeconfig, "config", "delete-context", "ehos-local"], []}
             ]

      assert Jason.decode!(File.read!(local.config_file))["metadata"] == %{"name" => "ehos-local"}
      assert clusters() == ["ehos"]
    end

    test "deletes ehos with the default kubeconfig, and leaves ehos-local", %{ehos: ehos} do
      calls = mock_docker(clusters: [%{name: "ehos"}, %{name: "ehos-local"}])

      assert K3d.delete(ehos, runner: CommandRunnerMock) == {:ok, :deleted}

      assert calls.() == [
               {"k3d", ["cluster", "list", "--output", "json"], nil},
               {"k3d", ["cluster", "delete", "--config", ehos.config_file], nil}
             ]

      assert clusters() == ["ehos-local"]
    end

    test "takes out no context when the kubeconfig is gone", %{local: local} do
      calls = mock_docker(clusters: [%{name: "ehos-local"}])

      assert K3d.delete(local, runner: CommandRunnerMock) == {:ok, :deleted}
      refute Enum.any?(calls.(), &match?({"kubectl", _args, _env}, &1))
    end

    test "takes out the context a stopped delete left, when the cluster is gone", %{local: local} do
      calls = mock_docker(clusters: [%{name: "ehos", contexts: ["k3d-ehos", "ehos-local"]}])
      File.mkdir_p!(Path.dirname(local.kubeconfig))
      File.write!(local.kubeconfig, "apiVersion: v1\n")

      assert K3d.delete(local, runner: CommandRunnerMock) == {:ok, :absent}

      assert List.last(calls.()) ==
               {"kubectl",
                ["--kubeconfig", local.kubeconfig, "config", "delete-context", "ehos-local"], []}
    end

    test "deletes nothing when k3d lists no such cluster", %{local: local} do
      calls = mock_docker(clusters: [%{name: "ehos"}])

      assert K3d.delete(local, runner: CommandRunnerMock) == {:ok, :absent}

      assert calls.() == [
               {"k3d", ["cluster", "list", "--output", "json"],
                [{"KUBECONFIG", local.kubeconfig}]}
             ]
    end

    test "says why when k3d cannot list its clusters, and deletes nothing", %{local: local} do
      stub(CommandRunnerMock, :run_env, fn "k3d", ["cluster", "list" | _], _env ->
        {"FATA Cannot connect to the Docker daemon\n", 1}
      end)

      assert {:error, %Failure{said: "`k3d` failed with exit status 1."}} =
               K3d.delete(local, runner: CommandRunnerMock)

      stub(CommandRunnerMock, :run_env, fn "k3d", ["cluster", "list" | _], _env ->
        {"WARN a line\nnot JSON", 0}
      end)

      assert K3d.delete(local, runner: CommandRunnerMock) ==
               {:error,
                Failure.new(
                  "k3d listed its clusters in a form this does not read.",
                  "k3d",
                  "WARN a line\nnot JSON"
                )}
    end
  end

  describe "push/4" do
    test "tags the image for the registry's port here, pushes it, and answers what the cluster pulls",
         %{local: local} do
      calls = mock_docker()

      assert K3d.push(local, "shop", "shop:latest", runner: CommandRunnerMock) ==
               {:ok,
                %{
                  digest: @digest,
                  reference: "k3d-ehos-local-registry.localhost:5111/shop@#{@digest}"
                }}

      assert calls.() == [
               {"docker", ["tag", "shop:latest", "localhost:5111/shop:dev"], []},
               {"docker", ["push", "localhost:5111/shop:dev"], []}
             ]
    end

    test "says what docker said when the image is not there to tag", %{local: local} do
      stub(CommandRunnerMock, :run, fn "docker", ["tag" | _] ->
        {"Error response from daemon: No such image: shop:latest\n", 1}
      end)

      assert K3d.push(local, "shop", "shop:latest", runner: CommandRunnerMock) ==
               {:error,
                Failure.new(
                  "`docker` failed with exit status 1.",
                  "docker",
                  "Error response from daemon: No such image: shop:latest\n"
                )}
    end

    test "fails when docker push reports no digest", %{local: local} do
      stub(CommandRunnerMock, :run, fn
        "docker", ["tag" | _] -> {"", 0}
        "docker", ["push" | _] -> {"pushed\n", 0}
      end)

      assert K3d.push(local, "shop", "shop:latest", runner: CommandRunnerMock, tag: "1") ==
               {:error,
                Failure.new("`docker push` did not report a digest.", "docker", "pushed\n")}
    end
  end

  # A fake of Docker, k3d and kubectl's kubeconfig, in an Agent: the clusters that exist, by
  # name, and every call, with the environment a `run_env` gave it (`nil` for a `run`). Each
  # cluster may say whether it runs, the ports its load balancer publishes, the k3s its node
  # reports, the label of its definition and the contexts its kubeconfig holds.
  defp mock_docker(opts \\ []) do
    clusters =
      Map.new(Keyword.get(opts, :clusters, []), fn cluster ->
        {cluster.name,
         Map.merge(
           %{running: true, published: [443], k3s: "v1.37.1+k3s1", definition: "1"},
           cluster
         )}
      end)

    {:ok, agent} =
      Agent.start_link(fn ->
        %{
          clusters: clusters,
          calls: [],
          creates: Keyword.get(opts, :creates, []),
          slices: Keyword.get(opts, :slices, [["192.168.107.3"]]),
          ready: Keyword.get(opts, :ready, []),
          contexts:
            for({name, cluster} <- clusters, context <- contexts(name, cluster), do: context),
          opts: opts
        }
      end)

    Process.put({__MODULE__, :agent}, agent)

    # Each port a test says is taken; every other is free.
    taken = Keyword.get(opts, :taken, [])

    stub(LoopbackMock, :listen, fn port ->
      if port in taken, do: {:error, :eaddrinuse}, else: :ok
    end)

    stub(LoopbackMock, :connect, fn port ->
      if port in taken, do: :ok, else: {:error, :econnrefused}
    end)

    stub(CommandRunnerMock, :run, fn program, args -> answer(agent, program, args, nil) end)

    stub(CommandRunnerMock, :run_bounded, fn program, args, 10_000 ->
      answer(agent, program, args, nil)
    end)

    # The start begins at this time; a container a test names in `:exited` started after it.
    stub(ClockMock, :utc_now, fn -> ~U[2026-12-31 01:33:12.000000Z] end)

    stub(CommandRunnerMock, :run_env, fn program, args, env ->
      answer(agent, program, args, env)
    end)

    fn -> agent |> Agent.get(& &1.calls) |> Enum.reverse() end
  end

  defp mode(path), do: Bitwise.band(File.stat!(path).mode, 0o777)

  defp networks(state),
    do: [{"bridge", "172.17.0.0/16"} | Keyword.get(state.opts, :networks, [])]

  # The names of the clusters the fake holds.
  defp clusters do
    {__MODULE__, :agent}
    |> Process.get()
    |> Agent.get(&(&1.clusters |> Map.keys() |> Enum.sort()))
  end

  defp answer(agent, program, args, env) do
    Agent.get_and_update(agent, fn state ->
      state = %{state | calls: [{program, args, env || called_without(program)} | state.calls]}
      fake(program, args, env, state)
    end)
  end

  # A `run` records no environment; one that is not k3d's is recorded as `[]`, so a test of a
  # cluster with its own kubeconfig reads every call the same way.
  defp called_without("k3d"), do: nil
  defp called_without(_program), do: []

  defp fake("k3d", ["cluster", "list", "--output", "json"], _env, state) do
    listed = for name <- Map.keys(state.clusters), do: %{"name" => name}
    {{"INFO a line k3d logs on stderr\n" <> Jason.encode!(listed), 0}, state}
  end

  defp fake("k3d", ["cluster", "create", "--config", file], env, state) do
    case state.creates do
      [answer | rest] ->
        {answer, %{state | creates: rest}}

      [] ->
        name = file |> File.read!() |> Jason.decode!() |> get_in(["metadata", "name"])

        cluster = %{
          name: name,
          running: true,
          published: [443],
          k3s: "v1.37.1+k3s1",
          definition: "1"
        }

        written(env)
        state = %{state | contexts: state.contexts ++ ["k3d-" <> name]}
        {{"INFO cluster created\n", 0}, put_in(state, [:clusters, name], cluster)}
    end
  end

  defp fake("k3d", ["cluster", "delete", "--config", file], _env, state) do
    name = file |> File.read!() |> Jason.decode!() |> get_in(["metadata", "name"])
    # k3d takes its own entries out of the kubeconfig, and leaves a context renamed from one.
    {{"INFO deleted\n", 0},
     %{
       state
       | clusters: Map.delete(state.clusters, name),
         contexts: state.contexts -- ["k3d-" <> name]
     }}
  end

  defp fake("k3d", ["cluster", "get", name, "--output", "json"], _env, state) do
    description =
      state.opts[:description] || k3d_description(name, state.clusters[name].published)

    {{description, 0}, state}
  end

  defp fake("k3d", ["cluster", "start", _name], _env, state),
    do: {Keyword.get(state.opts, :started, {"INFO started\n", 0}), state}

  defp fake("k3d", ["cluster", "stop", _name], _env, state), do: {{"INFO stopped\n", 0}, state}

  defp fake("k3d", ["kubeconfig", "merge", name | _], env, state) do
    written(env)
    {{"", 0}, %{state | contexts: Enum.uniq(state.contexts ++ ["k3d-" <> name])}}
  end

  # kubectl reads a kubeconfig that is not there as one with no contexts.
  defp fake(
         "kubectl",
         ["--kubeconfig", file, "config", "get-contexts", "--output=name"],
         _,
         state
       ),
       do: {{if(File.exists?(file), do: Enum.join(state.contexts, "\n"), else: ""), 0}, state}

  defp fake("kubectl", ["config", "get-contexts", "--output=name"], _env, state),
    do: {{Enum.join(state.contexts, "\n"), 0}, state}

  defp fake("kubectl", [_, _, "config", "rename-context", from, to], _env, state),
    do:
      {{"", 0}, %{state | contexts: Enum.map(state.contexts, &if(&1 == from, do: to, else: &1))}}

  defp fake("kubectl", [_, _, "config", "delete-context", context], _env, state),
    do: {{"", 0}, %{state | contexts: state.contexts -- [context]}}

  defp fake("kubectl", args, _env, state) do
    case Enum.drop_while(args, &(&1 != "get")) do
      ["get", "nodes" | _] -> {{only_cluster(state).k3s, 0}, state}
      ["get", "--raw", "/readyz"] -> ready(state)
      ["get", "endpointslice" | _] -> slice(state)
      ["get", "networkpolicy" | _] -> policies(state)
    end
  end

  defp fake(
         "docker",
         ["inspect", "--format", "{{index .Config.Labels" <> _, _server],
         _env,
         state
       ),
       do:
         {{"WARNING: a line Docker prints\n" <> only_cluster(state).definition <> "\n", 0}, state}

  # Whether each container of the cluster runs; `:stopped` names those that do not.
  defp fake("docker", ["inspect", "--format", "{{.State.Running}}" | containers], _env, state) do
    stopped =
      Keyword.get(state.opts, :stopped, []) ++
        Enum.map(Keyword.get(state.opts, :exited, []), &elem(&1, 0))

    running = for container <- containers, do: "#{container not in stopped}\n"
    {{"WARNING: a line Docker prints\n" <> Enum.join(running), 0}, state}
  end

  # The state of each container of the cluster, as `{{.State.Running}}` above has it: `:exited`
  # names those that exited after the start began, with their exit status, and `:stopped` those
  # that exited, with 0, before it.
  defp fake(
         "docker",
         [
           "inspect",
           "--format",
           "{{.Name}} {{.State.Status}} {{.State.ExitCode}} {{.State.StartedAt}}" | containers
         ],
         _env,
         state
       ) do
    exited = Map.new(Keyword.get(state.opts, :exited, []), &exited_at/1)
    stopped = Keyword.get(state.opts, :stopped, [])

    states =
      for container <- containers do
        cond do
          Map.has_key?(exited, container) ->
            {code, started_at} = exited[container]
            "/#{container} exited #{code} #{started_at}\n"

          container in stopped ->
            "/#{container} exited 0 2026-12-31T01:20:02.5Z\n"

          true ->
            "/#{container} running 0 2026-12-31T01:33:12.4Z\n"
        end
      end

    {{"WARNING: a line Docker prints\n" <> Enum.join(states), 0}, state}
  end

  # A container's log since 30 seconds before the start began, which `:logs` gives; none for the
  # others.
  defp fake("docker", ["logs", "--since", "1798680762", "--tail", "20", container], _env, state),
    do: {{Map.get(Keyword.get(state.opts, :logs, %{}), container, ""), 0}, state}

  # The node's fixed address, none unless a test gives one.
  defp fake(
         "docker",
         ["inspect", "--type", "container", "--format", _format, _server],
         _env,
         state
       ),
       do: {{Keyword.get(state.opts, :fixed_address, "") <> "\n", 0}, state}

  # The format as Go's template reads it: `\n` as two characters, not a newline.
  defp fake(
         "docker",
         [
           "network",
           "inspect",
           "--format",
           ~S({{range .Containers}}{{.Name}} {{.IPv4Address}}{{"\n"}}{{end}}),
           _network
         ],
         _env,
         state
       ),
       do: {{Keyword.get(state.opts, :holders, ""), 0}, state}

  defp fake("docker", ["stop", _container], _env, state), do: {{"", 0}, state}

  # Docker's own networks, and those a test gives in `:networks`, each `{name, subnet}`.
  defp fake("docker", ["network", "ls", "--quiet"], _env, state) do
    ids = for {name, _subnet} <- networks(state), do: "#{name}-id\n"
    {{Enum.join(ids), 0}, state}
  end

  defp fake("docker", ["network", "inspect", "--format", _format | _ids], _env, state) do
    lines = for {name, subnet} <- networks(state), do: "#{name}\t#{subnet}\n"
    {{Enum.join(lines), 0}, state}
  end

  defp fake("docker", ["inspect", "--format", _format, _server], _env, state),
    do: {{Keyword.get(state.opts, :node_address, "192.168.107.3") <> " \n", 0}, state}

  defp fake("docker", ["ps", "--filter", "publish=443" | _], _env, state) do
    held =
      for {name, %{running: true}} <- state.clusters,
          do: "k3d-#{name}-serverlb\t#{name}\t127.0.0.1:443->443/tcp\n"

    {{Enum.join(held), 0}, state}
  end

  defp fake("docker", ["ps", "--filter", "publish=5111" | _], _env, state) do
    held =
      for {name, %{running: true}} <- state.clusters,
          do: "k3d-#{name}-registry.localhost\t#{name}\t127.0.0.1:5111->5000/tcp\n"

    {{Enum.join(held), 0}, state}
  end

  defp fake("docker", ["start", _container], _env, state), do: {{"", 0}, state}
  defp fake("docker", ["update" | _], _env, state), do: {{"", 0}, state}
  defp fake("docker", ["tag" | _], _env, state), do: {{"", 0}, state}

  defp fake("docker", ["push", tag], _env, state),
    do:
      {{"The push refers to repository [#{tag}]\ndev: digest: #{@digest} size: 856\n", 0}, state}

  # k3d writes the kubeconfig KUBECONFIG names as the umask lets it: readable by others.
  defp written([{"KUBECONFIG", kubeconfig}]) do
    File.mkdir_p!(Path.dirname(kubeconfig))
    File.write!(kubeconfig, "apiVersion: v1\n")
    File.chmod!(kubeconfig, 0o644)
  end

  defp written(nil), do: :ok

  # The contexts a cluster's kubeconfig holds: k3d's for ehos, the renamed one for another.
  defp contexts(name, cluster),
    do: Map.get(cluster, :contexts, [if(name == "ehos", do: "k3d-ehos", else: name)])

  defp only_cluster(state), do: state.clusters |> Map.values() |> hd()

  defp ready(%{ready: [answer | rest]} = state), do: {answer, %{state | ready: rest}}
  defp ready(state), do: {{"ok", 0}, state}

  # The next of the `:slices`, the last one for every call after it.
  defp slice(state) do
    {addresses, rest} =
      case state.slices do
        [last] -> {last, [last]}
        [next | rest] -> {next, rest}
      end

    answer = %{"endpoints" => [%{"addresses" => addresses}], "ports" => [%{"port" => 6443}]}
    {{Jason.encode!(answer), 0}, %{state | slices: rest}}
  end

  # kubectl's warnings come before its JSON, in the same output.
  defp policies(state) do
    cidrs = state.opts |> Keyword.get(:pinned, "192.168.107.3/32") |> List.wrap()
    policies = %{"items" => Enum.map(cidrs, &api_policy/1)}
    {{"Warning: a resource list could not be read\n" <> Jason.encode!(policies), 0}, state}
  end

  # A policy of the chart that lets its pods reach the API server at `cidr`, and DNS anywhere.
  defp api_policy(cidr) do
    %{
      "metadata" => %{"name" => "ehos-data-to-dns-and-api", "namespace" => "ehos-data"},
      "spec" => %{
        "egress" => [
          %{"to" => [%{"ipBlock" => %{"cidr" => "0.0.0.0/0"}}], "ports" => [%{"port" => 53}]},
          %{"to" => [%{"ipBlock" => %{"cidr" => cidr}}], "ports" => [%{"port" => 6443}]}
        ]
      }
    }
  end

  defp k3d_description(name, published) do
    mappings =
      Map.new(published, &{"#{&1}/tcp", [%{"HostIp" => "127.0.0.1", "HostPort" => "#{&1}"}]})

    "INFO[0000] a line k3d logs on stderr\n" <>
      Jason.encode!([
        %{
          "name" => name,
          "nodes" => [
            %{"name" => "k3d-#{name}-server-0", "role" => "server", "portMappings" => nil},
            %{
              "name" => "k3d-#{name}-serverlb",
              "role" => "loadbalancer",
              "portMappings" => mappings
            }
          ]
        }
      ])
  end

  # A container in `:exited` started 4 seconds after the start began, unless it names a time.
  defp exited_at({container, code}), do: {container, {code, "2026-12-31T01:33:16.281106568Z"}}
  defp exited_at({container, code, started_at}), do: {container, {code, started_at}}
end
