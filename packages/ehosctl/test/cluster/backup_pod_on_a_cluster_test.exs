defmodule Ehosctl.BackupPodOnAClusterTest do
  # The pod of `ehosctl server backup` in a real cluster (ehos-tools#1795): what its log holds, what
  # it reaches, and how it ends with and without ehosctl. `Ehosctl.Cluster` says how to run it. Three
  # tests wait for longer than the 2 minutes a pod lives without a sign.
  use Ehosctl.Case, async: false

  import Ehosctl.Cluster

  alias Ehosctl.BackupPod

  @moduletag :cluster
  @moduletag :tmp_dir
  @moduletag timeout: 400_000

  @backup "--selector=ehos.empowered.house/backup=true"

  setup %{tmp_dir: dir} do
    kubeconfig = kubeconfig!()
    home = home!(dir, kubeconfig)
    stub_home(home)
    Hammox.stub_with(Ehosctl.RunnerMock, Ehosctl.RunnerImpl)

    %{
      home: home,
      ehos: Map.put(database!(kubeconfig), :kubeconfig, kubeconfig),
      platform: Ehosctl.Install.platform_options(installation(), [])
    }
  end

  test "a dump leaves the pod whole, and nothing of it in the pod's log or in the cluster", %{
    ehos: cluster,
    platform: platform,
    tmp_dir: dir
  } do
    dump = Path.join(dir, "dump")
    assert {:ok, _image_of_ehos} = BackupPod.own_database(platform)
    assert {:ok, image} = BackupPod.image(platform)
    assert image == cluster.image

    BackupPod.with_pod(platform, image, &held/0, fn job ->
      assert {:ok, <<_year::binary-size(4), _rest::binary>>} = BackupPod.migration(platform, job)
      assert {:ok, source} = BackupPod.dump(platform, job)

      assert %{source: {0, printed}, copier: {0, ""}, sink: {0, ""}, sha256: sha256} =
               dumped(source, dump)

      assert BackupPod.sum(printed) == {:ok, sha256}
      assert kubectl!(cluster.kubeconfig, ["logs", job]) == ""

      # The policy holds: the database answers, and the cluster's API does not.
      assert reaches?(cluster, job, "ehos-governance-db-rw", 5432)
      refute reaches?(cluster, job, "kubernetes.default.svc", 443)
      :done
    end)
    |> then(&assert(&1 == :done))

    assert <<"PGDMP", _rest::binary>> = File.read!(dump)
    assert left_in(cluster) == []
  end

  test "the pod lives past the 2 minutes while ehosctl works", %{
    ehos: cluster,
    platform: platform
  } do
    BackupPod.with_pod(platform, cluster.image, &held/0, fn job ->
      Process.sleep(140_000)
      assert [_pod] = running(cluster)
      assert {:ok, _version} = BackupPod.migration(platform, job)
      :done
    end)
    |> then(&assert(&1 == :done))

    assert left_in(cluster) == []
  end

  test "the pod ends by itself while ehosctl works, once the Lease is lost", %{
    ehos: cluster,
    platform: platform
  } do
    lost = :atomics.new(1, [])
    held = fn -> if :atomics.get(lost, 1) == 1, do: {:error, :failed, "lost"}, else: :ok end

    BackupPod.with_pod(platform, cluster.image, held, fn _job ->
      assert [_pod] = running(cluster)
      :atomics.put(lost, 1, 1)
      eventually(160, fn -> running(cluster) == [] end)
      :done
    end)
    |> then(&assert(&1 == :done))

    assert left_in(cluster) == []
  end

  test "the pod of a killed ehosctl ends with its dump, and the next one removes what is left", %{
    ehos: cluster,
    platform: platform,
    home: home
  } do
    lock = locked(cluster)
    on_exit(fn -> unlocked(cluster) end)

    run = """
    alias Ehosctl.BackupPod
    platform = Ehosctl.Install.platform_options(#{inspect(installation())}, [])
    {:ok, image} = BackupPod.image(platform)
    BackupPod.with_pod(platform, image, fn -> :ok end, fn job ->
      {:ok, source} = BackupPod.dump(platform, job)
      Ehosctl.RunnerImpl.piped(source, ["cat"], [], idle: 600_000)
    end)
    """

    ehosctl = process(run, [], home)

    eventually(60, fn ->
      refute_received {^ehosctl, {:exit_status, _status}}, "ehosctl ended before its dump"
      dumps(cluster) == 1
    end)

    # Each user of the server reads the arguments of the programs that run on it.
    assert arguments(cluster) =~ "pg_dump --format=custom"
    refute arguments(cluster) =~ password(cluster)

    kill!(ehosctl)
    assert [_pod] = running(cluster)

    eventually(160, fn -> running(cluster) == [] end)
    # The lock it waited for is still held: the server itself saw that its client had gone.
    eventually(30, fn -> dumps(cluster) == 0 end)
    assert left_in(cluster) != []
    unlocked(cluster)
    Task.shutdown(lock, :brutal_kill)

    assert BackupPod.with_pod(platform, cluster.image, &held/0, fn _job ->
             length(running(cluster))
           end) == 1

    assert left_in(cluster) == []
  end

  defp held, do: :ok

  defp dumped(source, file) do
    sink = ["/bin/sh", "-c", ~s(cat > "$1"), "sh", file]
    Ehosctl.RunnerImpl.piped(source, sink, [], idle: 60_000)
  end

  defp reaches?(cluster, job, host, port) do
    connect = "timeout 5 bash -c '</dev/tcp/#{host}/#{port}' 2>/dev/null && echo yes || echo no"

    kubectl!(cluster.kubeconfig, ["exec", job, "--", "bash", "-c", connect]) =~
      "yes"
  end

  # What `/proc` shows of the programs in the pod, without the program that reads it.
  defp arguments(cluster) do
    read = "for file in /proc/[0-9]*/cmdline; do tr '\\0' ' ' <\"$file\"; echo; done 2>/dev/null"
    [pod] = running(cluster)
    kubectl!(cluster.kubeconfig, ["exec", pod, "--", "bash", "-c", read])
  end

  defp password(cluster) do
    path = "--output=jsonpath={.data.password}"

    password =
      cluster.kubeconfig
      |> kubectl!(["get", "secret", "ehos-governance-db-app", path])
      |> Base.decode64!()

    assert byte_size(password) > 8
    password
  end

  defp left_in(cluster),
    do: objects(cluster.kubeconfig, ["job,pod,networkpolicy", @backup])

  defp running(cluster),
    do: objects(cluster.kubeconfig, ["pod", @backup, "--field-selector=status.phase=Running"])
end
