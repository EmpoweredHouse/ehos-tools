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

  @moduletag :cluster
  @moduletag :tmp_dir
  @moduletag timeout: 600_000

  @namespace "ehos-system"
  @database "ehos"
  @name "judge"
  @passphrase "correct horse battery staple"
  # What the backup labels its Job, its pod and its network policy with.
  @backup "app.kubernetes.io/component=backup"

  # Dumps the database as the backup's pod does: the bytes on stdout, their SHA-256 on stderr.
  @dump_with_sum """
  set -u; dir=$(mktemp -d); mkfifo -m 600 "$dir/tap"; sha256sum <"$dir/tap" >"$dir/sum" & sum=$!
  pg_dump -Fc -U postgres #{@database} | tee "$dir/tap"; codes=("${PIPESTATUS[@]}"); wait $sum; summed=$?
  echo "ehos-sha256 $(cut -d' ' -f1 "$dir/sum")" >&2; rm -rf "$dir"
  [ "${codes[0]}" = 0 ] && [ "${codes[1]}" = 0 ] && [ $summed = 0 ]
  """

  setup_all do
    kubeconfig =
      System.get_env("EHOSCTL_CLUSTER_KUBECONFIG") ||
        raise "EHOSCTL_CLUSTER_KUBECONFIG names no kubeconfig: give the one of a cluster " <>
                "with EHOS that was made for this test"

    primary =
      kubectl!(kubeconfig, [
        "get",
        "pods",
        "--selector=cnpg.io/cluster=ehos-governance-db,cnpg.io/instanceRole=primary",
        "--output=jsonpath={.items[0].metadata.name}"
      ])

    image =
      kubectl!(kubeconfig, [
        "get",
        "pod",
        primary,
        ~S|--output=jsonpath={.spec.containers[?(@.name=="postgres")].image}|
      ])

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
    # An installation's directory of this test's own: ehosctl reads the cluster's kubeconfig there,
    # under the context it gives an installation of this name.
    home = Path.join(dir, "home")
    installation = Path.join([home, ".ehos", @name])
    File.mkdir_p!(installation)
    kubeconfig = Path.join(installation, "kubeconfig")
    File.cp!(cluster.kubeconfig, kubeconfig)
    File.chmod!(kubeconfig, 0o600)
    context = kubeconfig |> kubectl!(~w(config current-context)) |> String.trim()
    kubectl!(kubeconfig, ["config", "rename-context", context, "ehos-" <> @name])
    File.write!(Path.join(installation, "installation.json"), ~s({"provider":"gcp"}))

    stub_home(home)
    stub_env(%{"EHOS_STATE_PASSPHRASE" => @passphrase})
    Hammox.stub_with(Ehosctl.RunnerMock, Ehosctl.RunnerImpl)
    Hammox.stub_with(Ehosctl.ClusterLeaseMock, Ehosctl.ClusterLeaseImpl)
    # The cluster was made with no OpenTofu, so there is no state for the passphrase to open.
    Hammox.stub(Ehosctl.ServerStateMock, :check, fn @name, _parsed, _opts -> :ok end)

    %{home: home, backups: Path.join(installation, "backups")}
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
      Ehosctl.RunnerImpl.piped(cut, sink, env, opts)
    end)

    assert {1, _stdout, _stderr} = ehosctl(~w(server backup --installation #{@name}), [])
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
    ehosctl = ehosctl_process(argv, home)

    eventually(60, fn ->
      refute_received {^ehosctl, {:exit_status, _status}}, "ehosctl ended before its dump"
      dumps(cluster) == 1
    end)

    {:os_pid, pid} = Port.info(ehosctl, :os_pid)
    {_printed, 0} = System.cmd("kill", ["-KILL", Integer.to_string(pid)])

    eventually(180, fn -> running(cluster) == [] and dumps(cluster) == 0 end)
    assert Enum.filter(files(backups), &(Path.extname(&1) in [".age", ".json"])) == []
    Task.shutdown(lock, :brutal_kill)
    unlocked(cluster)

    assert {0, _stdout, _stderr} = ehosctl(argv, [])
    assert finished_copy(backups)
    assert left_in(cluster) == []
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

  # Holds a table of the source against every reader, pg_dump among them, for ten minutes at most.
  defp locked(cluster) do
    [kubectl | args] = exec(cluster, psql("BEGIN; #{lock()}; SELECT pg_sleep(600)"))
    Task.async(fn -> System.cmd(kubectl, args, stderr_to_stdout: true) end)
  end

  # The first table by name but the one of the migrations, which the backup itself reads.
  defp lock do
    """
    DO $$ BEGIN EXECUTE format('LOCK TABLE %I.%I IN ACCESS EXCLUSIVE MODE', 'public',
      (SELECT min(tablename::text) FROM pg_tables
       WHERE schemaname = 'public' AND tablename <> 'schema_migrations')); END $$
    """
  end

  defp unlocked(cluster) do
    sql =
      "SELECT pg_terminate_backend(pid) FROM pg_stat_activity " <>
        "WHERE query LIKE '%pg_sleep(600)%' AND pid <> pg_backend_pid()"

    [kubectl | args] = exec(cluster, psql(sql))
    {_printed, 0} = System.cmd(kubectl, args)
  end

  # How many pg_dump the source serves.
  defp dumps(cluster) do
    sql = "SELECT count(*) FROM pg_stat_activity WHERE application_name = 'pg_dump'"
    [kubectl | args] = exec(cluster, psql(sql))
    {count, 0} = System.cmd(kubectl, args)
    count |> String.trim() |> String.to_integer()
  end

  defp psql(sql), do: ["psql", "-U", "postgres", "-At", "-c", sql, @database]

  # What a backup made in the cluster that is still there.
  defp left_in(cluster),
    do: objects(cluster, ["job,pod,networkpolicy", "--selector=" <> @backup])

  defp running(cluster),
    do:
      objects(cluster, ["pod", "--selector=" <> @backup, "--field-selector=status.phase=Running"])

  defp objects(cluster, args) do
    cluster.kubeconfig
    |> kubectl!(["get", "--output=name" | args])
    |> String.split("\n", trim: true)
  end

  # ehosctl in a VM of its own, which a test can kill, from the code of `dev`, whose ways out are
  # the real ones.
  defp ehosctl_process(argv, home) do
    {_printed, 0} = System.cmd("mix", ["compile"], env: [{"MIX_ENV", "dev"}])
    elixir = Path.expand("../../bin/elixir", :code.lib_dir(:elixir))
    erlang = Path.join(:code.root_dir(), "bin")
    code = Enum.flat_map(Path.wildcard("_build/dev/lib/*/ebin"), &["-pa", &1])
    run = "System.halt(Ehosctl.Application.run(System.argv()))"

    Port.open({:spawn_executable, elixir}, [
      :binary,
      :exit_status,
      :stderr_to_stdout,
      args: code ++ ["-e", run, "--" | argv],
      env: [
        {~c"HOME", String.to_charlist(home)},
        {~c"PATH", String.to_charlist(erlang <> ":" <> System.fetch_env!("PATH"))}
      ]
    ])
  end

  defp eventually(seconds, check) do
    cond do
      check.() ->
        :ok

      seconds <= 0 ->
        flunk("it did not happen in time")

      true ->
        Process.sleep(1_000)
        eventually(seconds - 1, check)
    end
  end

  defp exec(cluster, command) do
    [program("kubectl"), "--kubeconfig", cluster.kubeconfig, "--namespace", @namespace] ++
      ["exec", cluster.primary, "--container=postgres", "--" | command]
  end

  defp kubectl!(kubeconfig, args) do
    {printed, status} =
      System.cmd(
        program("kubectl"),
        ["--kubeconfig", kubeconfig, "--namespace", @namespace | args],
        stderr_to_stdout: true
      )

    assert status == 0, "kubectl #{hd(args)} failed with #{status}:\n#{printed}"
    printed
  end

  defp program(name), do: System.find_executable(name) || flunk("#{name} is not on the PATH")
end
