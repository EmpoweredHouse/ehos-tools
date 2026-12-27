defmodule Ehosctl.ServerBackupOnAClusterTest do
  # The judge of `ehosctl server backup` (ehos-tools#1795): a copy of the governance database of
  # EHOS on a local cluster, opened with plain `age` and `pg_restore`, holds what the source holds.
  #
  # `mix check` leaves it out (`:cluster`). `mix test --only cluster` runs it, with
  # EHOSCTL_CLUSTER_KUBECONFIG naming the kubeconfig of a cluster made for it: it stops EHOS's
  # console there while it runs. It needs kubectl, age with age-plugin-batchpass, ssh-keygen and
  # Docker, where it loads each copy into a PostgreSQL of its own, which it removes.
  #
  # Not async: it captures stderr, and the cluster is one.
  use Ehosctl.Case, async: false

  import Ehosctl.Cluster

  @moduletag :cluster
  @moduletag :tmp_dir
  @moduletag timeout: 600_000

  @database "ehos"
  @name Ehosctl.Cluster.installation()
  @passphrase "correct horse battery staple"
  # What the backup labels its Job, its pod and its network policy with.
  @backup "ehos.empowered.house/backup=true"

  # Dumps the database as the backup's pod does: the bytes on stdout, their SHA-256 on stderr.
  @dump_with_sum """
  set -u; dir=$(mktemp -d); mkfifo -m 600 "$dir/tap"; sha256sum <"$dir/tap" >"$dir/sum" & sum=$!
  pg_dump -Fc -U postgres #{@database} | tee "$dir/tap"; codes=("${PIPESTATUS[@]}"); wait $sum; summed=$?
  echo "ehos-sha256 $(cut -d' ' -f1 "$dir/sum")" >&2; rm -rf "$dir"
  [ "${codes[0]}" = 0 ] && [ "${codes[1]}" = 0 ] && [ $summed = 0 ]
  """

  setup_all do
    kubeconfig = kubeconfig!()

    %{primary: primary, image: image} = database!(kubeconfig)

    # Nothing writes to the database while a copy is compared with it.
    replicas =
      kubectl!(kubeconfig, ~w(get deployment ehos-governance --output=jsonpath={.spec.replicas}))

    on_exit(fn ->
      kubectl!(kubeconfig, ~w(scale deployment ehos-governance --replicas=#{replicas}))
    end)

    kubectl!(kubeconfig, ~w(scale deployment ehos-governance --replicas=0))

    kubectl!(
      kubeconfig,
      ~w(wait pod --for=delete --selector=app.kubernetes.io/component=governance --timeout=120s)
    )

    %{ehos: %{kubeconfig: kubeconfig, primary: primary, image: image}}
  end

  setup %{tmp_dir: dir, ehos: cluster} do
    home = home!(dir, cluster.kubeconfig)
    stub_home(home)
    stub_env(%{"EHOS_STATE_PASSPHRASE" => @passphrase})
    Hammox.stub_with(Ehosctl.RunnerMock, Ehosctl.RunnerImpl)
    Hammox.stub_with(Ehosctl.ClusterLeaseMock, Ehosctl.ClusterLeaseImpl)
    # The cluster was made with no OpenTofu, so there is no state for the passphrase to open.
    Hammox.stub(Ehosctl.ServerStateMock, :check, fn @name, _parsed, _opts -> :ok end)

    %{home: home, backups: Path.join([home, ".ehos", @name, "backups"])}
  end

  test "a dump streamed through kubectl exec into age is whole, and loads into an equal database",
       %{ehos: cluster, tmp_dir: dir} do
    copy = Path.join(dir, "copy.age")

    assert %{
             source: {0, "ehos-sha256 " <> sum},
             copier: {0, ""},
             sink: {0, ""},
             sha256: sha256
           } =
             Ehosctl.RunnerImpl.piped(
               exec(cluster, ["bash", "-c", @dump_with_sum]),
               [program("age"), "-e", "-j", "batchpass", "-o", copy],
               [{"AGE_PASSPHRASE", @passphrase}],
               idle: 60_000
             )

    assert String.trim(sum) == sha256
    assert mode(copy) == 0o600

    dump = opened(copy, ["-j", "batchpass"], [{"AGE_PASSPHRASE", @passphrase}])
    assert sha256(dump) == sha256
    assert_same(plain_dump(cluster), restored(cluster, dump))
  end

  test "server backup writes a copy that the state's passphrase opens, equal to the database", %{
    ehos: cluster,
    backups: backups
  } do
    assert {0, _stdout, _stderr} = ehosctl(~w(server backup --installation #{@name}), [])

    copy = finished_copy(backups)
    dump = opened(copy, ["-j", "batchpass"], [{"AGE_PASSPHRASE", @passphrase}])
    assert_same(plain_dump(cluster), restored(cluster, dump))
    assert left_in(cluster) == []
  end

  test "server backup --to writes a copy that the person's key opens, equal to the database", %{
    ehos: cluster,
    backups: backups,
    tmp_dir: dir
  } do
    key = Path.join(dir, "key")

    {_printed, 0} =
      System.cmd(program("ssh-keygen"), ["-q", "-t", "ed25519", "-N", "", "-f", key])

    argv = ~w(server backup --installation #{@name} --to #{key}.pub)
    assert {0, _stdout, _stderr} = ehosctl(argv, [])

    dump = backups |> finished_copy() |> opened(["-i", key], [])
    assert_same(plain_dump(cluster), restored(cluster, dump))
  end

  test "server backup whose kubectl is cut fails, and leaves no file, pod or network policy", %{
    ehos: cluster,
    backups: backups
  } do
    Hammox.stub(Ehosctl.RunnerMock, :piped, fn source, sink, env, opts ->
      cut = ["/bin/sh", "-c", ~s("$@" | head -c 4096; exit 1), "sh" | source]
      result = Ehosctl.RunnerImpl.piped(cut, sink, env, opts)
      send(self(), {:cut, result})
      result
    end)

    assert {1, "", stderr} = ehosctl(~w(server backup --installation #{@name}), [])
    assert_received {:cut, %{source: {1, _printed}, copier: {0, ""}, sink: {0, ""}}}
    assert stderr =~ "The dump of EHOS's database stopped before its end."
    assert files(backups) == []
    assert left_in(cluster) == []
  end

  test "a killed ehosctl leaves no finished copy, its pod ends, and the next backup clears up", %{
    ehos: cluster,
    home: home,
    backups: backups,
    tmp_dir: dir
  } do
    key = Path.join(dir, "key")

    {_printed, 0} =
      System.cmd(program("ssh-keygen"), ["-q", "-t", "ed25519", "-N", "", "-f", key])

    argv = ~w(server backup --installation #{@name} --to #{key}.pub)

    # A lock that pg_dump waits for keeps the backup in its middle until it is killed.
    lock = locked(cluster)
    on_exit(fn -> unlocked(cluster) end)
    ehosctl = process("System.halt(Ehosctl.Application.run(System.argv()))", argv, home)

    eventually(60, fn ->
      refute_received {^ehosctl, {:exit_status, _status}}, "ehosctl ended before its dump"
      dumps(cluster) == 1
    end)

    kill!(ehosctl)

    eventually(180, fn -> running(cluster) == [] and dumps(cluster) == 0 end)
    assert Enum.filter(files(backups), &(Path.extname(&1) in [".age", ".json"])) == []
    Task.shutdown(lock, :brutal_kill)
    unlocked(cluster)

    assert {0, _stdout, _stderr} = ehosctl(argv, [])
    assert finished_copy(backups)
    assert left_in(cluster) == []
  end

  test "a stopped ehosctl removes its pod and frees the Lease, though its dump still waits", %{
    ehos: cluster,
    home: home,
    backups: backups,
    tmp_dir: dir
  } do
    key = Path.join(dir, "key")

    {_printed, 0} =
      System.cmd(program("ssh-keygen"), ["-q", "-t", "ed25519", "-N", "", "-f", key])

    argv = ~w(server backup --installation #{@name} --to #{key}.pub)
    lock = locked(cluster)
    on_exit(fn -> unlocked(cluster) end)
    ehosctl = process("System.halt(Ehosctl.Application.run(System.argv()))", argv, home)

    eventually(60, fn ->
      refute_received {^ehosctl, {:exit_status, _status}}, "ehosctl ended before its dump"
      dumps(cluster) == 1
    end)

    stop!(ehosctl)

    # Sooner than the 2 minutes after which the pod would end by itself.
    assert_receive {^ehosctl, {:exit_status, 143}}, 60_000
    assert left_in(cluster) == []
    assert files(backups) == []
    eventually(30, fn -> dumps(cluster) == 0 end)
    unlocked(cluster)
    Task.shutdown(lock, :brutal_kill)

    # The Lease is free: the next backup is not refused.
    assert {0, _stdout, _stderr} = ehosctl(argv, [])
  end

  # The one copy in `backups`, with its JSON beside it and nothing else, which only this user reads.
  defp finished_copy(backups) do
    assert [copy, _json] = names = files(backups)
    assert Enum.map(names, &Path.extname/1) == [".age", ".json"]
    assert Enum.map(names, &mode(Path.join(backups, &1))) == [0o600, 0o600]
    assert mode(backups) == 0o700
    Path.join(backups, copy)
  end

  defp files(dir) do
    case File.ls(dir) do
      {:ok, names} -> Enum.sort(names)
      {:error, :enoent} -> []
    end
  end

  defp mode(path), do: Bitwise.band(File.stat!(path).mode, 0o777)

  defp opened(copy, args, env) do
    dump = copy <> ".dump"
    {"", 0} = System.cmd(program("age"), ["-d"] ++ args ++ ["-o", dump, copy], env: env)
    dump
  end

  defp sha256(path),
    do: :sha256 |> :crypto.hash(File.read!(path)) |> Base.encode16(case: :lower)

  # The dumps are long, and can hold what the database keeps: only how far they agree is shown.
  defp assert_same(source, restored) do
    assert byte_size(source) > 10_000
    source = as_restored(source)

    differing =
      [String.split(source, "\n"), String.split(restored, "\n")]
      |> Enum.zip()
      |> Enum.find_index(fn {one, other} -> one != other end)

    assert {differing, byte_size(restored)} == {nil, byte_size(source)}
  end

  # PostgreSQL reads the `CHECK` it wrote for a `varchar` column, `(ARRAY['a'::character varying,
  # …])::text[]`, and from then on writes it with the cast on each word. It means the same, and it
  # is the one difference between a database and its copy, so everything else is compared as it is.
  defp as_restored(sql) do
    word = "'(?:[^']|'')*'::character varying"

    Regex.replace(~r/\(ARRAY\[(#{word}(?:, #{word})*)\]\)::text\[\]/, sql, fn _all, words ->
      "ARRAY[" <> Regex.replace(~r/#{word}/, words, "(\\0)::text") <> "]"
    end)
  end

  # The whole database as SQL: schema, owners, grants, sequences and rows. `--restrict-key` takes
  # the place of a random word pg_dump writes in each dump.
  @plain ["pg_dump", "-U", "postgres", "--restrict-key=judge", @database]

  defp plain_dump(cluster) do
    [kubectl | args] = exec(cluster, @plain)
    {sql, 0} = System.cmd(kubectl, args)
    sql
  end

  # Loads `dump` into an empty PostgreSQL of the source's image, in a container of its own, and
  # gives it as SQL.
  defp restored(cluster, dump) do
    container = "ehosctl-judge-#{System.unique_integer([:positive])}"
    docker = program("docker")

    try do
      docker!(docker, ~w(run --detach --rm --name #{container} --network none
        --entrypoint sleep #{cluster.image} 600))

      start = """
      set -e
      initdb --pgdata=/tmp/data --username=postgres --auth=trust --locale=C --encoding=UTF8
      pg_ctl --pgdata=/tmp/data --wait --log=/tmp/log --options='-k /tmp' start
      psql --host=/tmp --username=postgres --set=ON_ERROR_STOP=1 \
        --command='CREATE ROLE ehos LOGIN' --command='CREATE ROLE ehos_app LOGIN' \
        --command='CREATE DATABASE #{@database} OWNER ehos'
      """

      docker!(docker, ["exec", container, "bash", "-c", start])
      File.chmod!(dump, 0o644)
      docker!(docker, ["cp", dump, container <> ":/tmp/copy.dump"])

      docker!(docker, ~w(exec #{container} pg_restore --exit-on-error --host=/tmp
        --username=postgres --dbname=#{@database} /tmp/copy.dump))

      [pg_dump | args] = @plain

      # Not `docker!/2`: only the SQL, without stderr.
      {sql, 0} =
        System.cmd(docker, ["exec", container, pg_dump, "--host=/tmp" | args])

      sql
    after
      System.cmd(docker, ["rm", "--force", container], stderr_to_stdout: true)
    end
  end

  defp docker!(docker, args) do
    {printed, status} = System.cmd(docker, args, stderr_to_stdout: true)
    assert status == 0, "docker #{hd(args)} failed with #{status}:\n#{printed}"
  end

  # What a backup made in the cluster that is still there.
  defp left_in(cluster),
    do: objects(cluster.kubeconfig, ["job,pod,networkpolicy", "--selector=" <> @backup])

  defp running(cluster),
    do:
      objects(cluster.kubeconfig, [
        "pod",
        "--selector=" <> @backup,
        "--field-selector=status.phase=Running"
      ])
end
