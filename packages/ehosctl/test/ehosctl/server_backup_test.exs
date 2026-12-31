defmodule Ehosctl.ServerBackupTest do
  # `ehosctl server backup` (ehos-tools#1795). No test runs kubectl or age: the mocks answer as
  # the cluster does, and stand in for the stream, whose bytes the "encrypted" file holds as they
  # are. The real ones are in test/cluster/server_backup_on_a_cluster_test.exs. Not async: it
  # captures stderr.
  use Ehosctl.Case, async: false

  import Bitwise

  alias Ehosctl.ClusterLeaseMock
  alias Ehosctl.CommandRunnerMock
  alias Ehosctl.FakeLease
  alias Ehosctl.RunnerMock
  alias EhosPlatform.Server.AuthorizedKeys

  doctest Ehosctl.Age

  @moduletag :tmp_dir

  @now ~U[2026-12-26 10:00:00Z]
  @passphrase "correct horse battery staple"
  @digest "sha256:" <> String.duplicate("b", 64)
  @ehos "ghcr.io/empoweredhouse/ehos@" <> @digest
  @postgresql "ghcr.io/cloudnative-pg/postgresql:18.6@sha256:abc"
  @dump "PGDMP the rows of the database"
  @backup ~w(server backup --installation acme)

  # In place of `EhosPlatform.Install`: what Helm recorded, as the test puts it.
  defmodule Platform do
    @moduledoc false

    def what_runs(_opts), do: Process.get({__MODULE__, :what_runs})
  end

  setup %{tmp_dir: dir} do
    dir = Path.expand(dir)
    home = Path.join(dir, "ehos")
    File.mkdir_p!(Path.join(home, "acme"))
    File.write!(Path.join([home, "acme", "server.tfvars.json"]), "{}")
    File.write!(Path.join([home, "acme", "installation.json"]), ~s({"provider": "oci"}))
    File.write!(Path.join([home, "acme", "kubeconfig"]), "{}")

    age = Path.join(dir, "age")
    kubectl = Path.join(dir, "kubectl")
    File.write!(age, "")
    File.write!(kubectl, "")

    stub_home(dir)
    stub_now(@now)
    stub_env(%{"EHOS_STATE_PASSPHRASE" => @passphrase, "PATH" => "/usr/bin"})
    stub(Ehosctl.ClockMock, :monotonic, fn -> 0 end)
    stub(Ehosctl.OSMock, :find_executable, fn "mise" -> "/mise" end)
    stub(Ehosctl.OSMock, :user_id, fn -> File.stat!(dir).uid end)

    stub(RunnerMock, :run, fn "/mise", ["which", program | _tool], _opts ->
      {Path.join(dir, program) <> "\n", 0}
    end)

    stub(Ehosctl.ServerStateMock, :check, fn "acme", _parsed, _opts -> :ok end)
    lease = FakeLease.stub()
    runs(%{})
    stub_cluster(%{})

    %{
      opts: [install: Platform, runner: CommandRunnerMock, home: home],
      backups: Path.join([home, "acme", "backups"]),
      age: age,
      lease: lease
    }
  end

  describe "with the state passphrase" do
    test "writes the copy and its JSON for this user alone, after it opened the copy again", %{
      opts: opts,
      backups: backups,
      age: age,
      lease: lease
    } do
      mock_stream(fn sink, env ->
        assert ["/usr/bin/env" | rest] = sink
        assert [^age, "-j", "batchpass", "-e", "-o", part] = Enum.take(rest, -6)
        assert_part(part, backups)
        assert "PATH=#{Path.dirname(age)}:/usr/bin" in rest
        assert env == [{"AGE_PASSPHRASE", @passphrase}]
        refute inspect(sink) =~ @passphrase
        refute FakeLease.lease(lease).holder == nil
      end)

      mock_read_back(@dump)

      copy = Path.join(backups, "ehos-acme-0.48.0-20261226T100000Z.age")
      about = Path.join(backups, "ehos-acme-0.48.0-20261226T100000Z.json")

      assert {0, stdout, _stderr} = ehosctl(@backup, opts)

      assert stdout == """
             ✓ ehosctl wrote a backup of EHOS's database of acme.
               Copy        #{copy}
               About it    #{about}
               EHOS        0.48.0
               Opened by   The state passphrase

             ehosctl opened the finished copy, and it holds all that the database sent.

             Move both files to another place than this computer. Keep the state passphrase as long as you keep the copy: without it, nobody can open the copy.
             """

      assert File.ls!(backups) |> Enum.sort() == [Path.basename(copy), Path.basename(about)]
      assert Enum.map([copy, about], &mode/1) == [0o600, 0o600]
      assert mode(backups) == 0o700

      assert JSON.decode!(File.read!(about)) == %{
               "format" => 1,
               "installation" => "acme",
               "made_at" => "2026-12-26T10:00:00Z",
               "file" => Path.basename(copy),
               "sha256" => sha256("sealed " <> @dump),
               "dump_sha256" => sha256(@dump),
               "opened_by" => "state_passphrase",
               "ehos" => %{
                 "version" => "0.48.0",
                 "image" => @ehos,
                 "recorded_digest" => @digest,
                 "migration" => "20261214101500"
               },
               "postgresql_image" => @postgresql,
               "ehosctl" => Ehosctl.version()
             }

      assert FakeLease.lease(lease).holder == nil
    end

    test "is refused before anything is made when it does not open the state", %{
      opts: opts,
      backups: backups
    } do
      expect(Ehosctl.ServerStateMock, :check, fn "acme", _parsed, _opts ->
        {:error, :failed, "OpenTofu cannot open the state with this passphrase"}
      end)

      refute_cluster()

      assert {1, "", stderr} = ehosctl(@backup, opts)

      assert stderr =~
               "ehosctl made no backup.\n  ehosctl could not check that the state passphrase " <>
                 "opens the state of acme. OpenTofu cannot open the state with this passphrase."

      assert stderr =~ "give the public key with --to"
      refute File.exists?(backups)
    end

    test "is refused when none is set", %{opts: opts, backups: backups} do
      stub_env(%{})
      stub(Ehosctl.StatePassphraseMock, :get, fn "acme" -> :none end)
      refute_cluster()

      assert {1, "", stderr} = ehosctl(@backup, opts)
      assert stderr =~ "Set EHOS_STATE_PASSPHRASE."
      assert stderr =~ "give the public key with --to"
      refute File.exists?(backups)
    end

    test "leaves no copy when the finished one opens to something else", %{
      opts: opts,
      backups: backups
    } do
      mock_stream()
      mock_read_back("half")

      assert {1, "", stderr} = ehosctl(@backup, opts)
      assert stderr =~ "The finished copy does not open to what the pod sent."
      assert File.ls!(backups) == []
    end
  end

  describe "with --to" do
    test "encrypts to each key, needs no passphrase, and says that it did not read the copy back",
         %{opts: opts, tmp_dir: dir, age: age, backups: backups} do
      {anna, anna_key} = public_key()
      {jan, jan_key} = public_key()
      File.write!(Path.join(dir, "anna.pub"), anna)
      stub_env(%{})

      stub(Ehosctl.ServerStateMock, :check, fn _name, _parsed, _opts -> flunk("no passphrase") end)

      mock_stream(fn sink, env ->
        assert [^age, "-e", "-o", part | recipients] = sink
        assert_part(part, backups)

        assert recipients ==
                 ["-r", "ssh-ed25519 #{elem(anna_key, 1)}"] ++
                   ["-r", "ssh-ed25519 #{elem(jan_key, 1)}"]

        assert env == []
      end)

      argv = @backup ++ ["--to", Path.join(dir, "anna.pub"), "--to", jan]
      assert {0, stdout, _stderr} = ehosctl(argv, opts)
      fingerprints = Enum.map([anna_key, jan_key], &AuthorizedKeys.fingerprint/1)

      for fingerprint <- fingerprints, do: assert(stdout =~ fingerprint <> " (ssh-ed25519)")
      assert stdout =~ "ehosctl did not read the finished copy back"
      assert stdout =~ "Keep the private key as long as you keep the copy"

      assert [_copy, about] = backups |> File.ls!() |> Enum.sort()

      assert JSON.decode!(File.read!(Path.join(backups, about)))["opened_by"] ==
               Enum.map(fingerprints, &%{"type" => "ssh-ed25519", "fingerprint" => &1})
    end

    test "refuses a key that is not there, before anything is made", %{opts: opts} do
      refute_cluster()
      assert {2, "", stderr} = ehosctl(@backup ++ ["--to", "nobody.pub"], opts)
      assert stderr =~ "--to nobody.pub: ehosctl cannot find the file"
    end

    test "gives the JSON and where the files are with --json", %{opts: opts, backups: backups} do
      {line, _key} = public_key()
      mock_stream()

      assert {0, stdout, _stderr} = ehosctl(@backup ++ ["--to", line, "--json"], opts)
      printed = JSON.decode!(stdout)
      about = Path.join(backups, "ehos-acme-0.48.0-20261226T100000Z.json")

      assert Map.drop(printed, ~w(path about_path read_back warnings)) ==
               JSON.decode!(File.read!(about))

      assert Map.take(printed, ~w(path about_path read_back warnings)) == %{
               "path" => Path.rootname(about) <> ".age",
               "about_path" => about,
               "read_back" => false,
               "warnings" => []
             }
    end
  end

  describe "the version in the name" do
    test "is unknown when another image runs than Helm recorded, or Helm recorded none", %{
      opts: opts,
      backups: backups
    } do
      for recorded <- [%{digest: "sha256:other"}, %{digest: nil}, %{running: :unknown}] do
        runs(recorded)
        mock_stream()
        mock_read_back(@dump)

        assert {0, stdout, _stderr} = ehosctl(@backup, opts)
        assert stdout =~ ~r/EHOS +unknown/
        about = Path.join(backups, "ehos-acme-unknown-20261226T100000Z.json")
        assert JSON.decode!(File.read!(about))["ehos"]["version"] == nil
        File.rm_rf!(backups)
      end
    end

    test "is unknown when the version recorded could not be in a file's name", %{opts: opts} do
      runs(%{running: %{"version" => "0.48.0/../../x"}})
      mock_stream()
      mock_read_back(@dump)
      assert {0, stdout, _stderr} = ehosctl(@backup, opts)
      assert stdout =~ "ehos-acme-unknown-"
    end
  end

  describe "leaves no copy, and removes the pod," do
    test "when the stream is cut, though age ended well", %{opts: opts, backups: backups} do
      failures = [
        {%{source: {1, "error: connection lost\n"}},
         "The dump of EHOS's database stopped before its end."},
        {%{source: {0, ""}}, "What arrived is not what the pod sent."},
        {%{sha256: sha256("half")}, "What arrived is not what the pod sent."},
        {%{sink: {1, "no space left"}, source: {141, ""}}, "age stopped with status 1."},
        {%{sha256: nil, cut: :idle, sink: {1, "no space left"}, source: {nil, ""}},
         "age stopped with status 1."},
        {%{copier: {1, "tee: failed"}}, "tee stopped with status 1."},
        {%{sink: {nil, ""}}, "age did not say that it finished the copy."},
        {%{sha256: nil, cut: :idle, source: {nil, ""}, sink: {nil, ""}},
         "No data of EHOS's database arrived for 5 minutes."}
      ]

      for {ended, reason} <- failures do
        mock_stream(fn _sink, _env -> :ok end, ended)

        assert {1, "", stderr} = ehosctl(@backup, opts)
        assert stderr =~ "ehosctl made no backup.\n  " <> reason
        refute stderr =~ "ehos-sha256"
        assert File.ls!(backups) == []
        assert ["delete job/" <> name, "delete networkpolicy/" <> name] = last_steps()
      end
    end

    test "when the Lease could not be renewed for 90 seconds during the dump", %{
      opts: opts,
      backups: backups
    } do
      test = self()
      lost = fn -> stub(Ehosctl.ClockMock, :monotonic, fn -> 90_000 end) end

      expect(RunnerMock, :piped, fn _source, _sink, _env, opts ->
        {holds_lease?, _every} = opts[:while]
        send(test, {:held, holds_lease?.()})
        lost.()
        send(test, {:held, holds_lease?.()})
        %{source: {nil, ""}, copier: {nil, ""}, sink: {nil, ""}, sha256: nil, cut: :while}
      end)

      assert {1, "", stderr} = ehosctl(@backup, opts)
      assert_received {:held, true}
      assert_received {:held, false}
      assert stderr =~ "ehosctl made no backup.\n  This run lost the installation's Lease"
      refute stderr =~ "No data of EHOS's database arrived"
      assert File.ls!(backups) == []
      assert ["delete job/" <> name, "delete networkpolicy/" <> name] = last_steps()
    end

    test "when the migration or the image of EHOS changed during the copy", %{
      opts: opts,
      backups: backups
    } do
      for changed <- [%{migration: "20261226095900"}, %{ehos: "ehos@sha256:new"}] do
        stub_cluster(%{})
        mock_stream(fn _sink, _env -> stub_cluster(changed) end)

        assert {1, "", stderr} = ehosctl(@backup, opts)
        assert stderr =~ "Another EHOS started, or it changed the database"
        assert File.ls!(backups) == []
      end
    end
  end

  test "leaves no copy when the JSON beside it cannot be written", %{
    opts: opts,
    backups: backups
  } do
    about = "ehos-acme-0.48.0-20261226T100000Z.json"

    mock_stream(fn _sink, _env -> File.mkdir_p!(Path.join([backups, about, "in the way"])) end)
    mock_read_back(@dump)

    assert {1, "", stderr} = ehosctl(@backup, opts)
    assert stderr =~ "ehosctl cannot write the backup in #{backups}"
    assert File.ls!(backups) == [about]
  end

  test "is refused, with no pod made, for a database EHOS's chart did not make", %{
    opts: opts,
    backups: backups
  } do
    stub_cluster(%{secret: "rds-owner"})

    assert {3, "", stderr} = ehosctl(@backup, opts)
    assert stderr =~ "a database that EHOS's chart did not make"
    assert File.ls!(backups) == []
    refute "create -f" in steps()
  end

  test "is refused while another command holds the installation's Lease", %{opts: opts} do
    stub(ClusterLeaseMock, :read, fn _platform ->
      {:ok, %{holder: "abc other@desk", renewed: @now, duration: 120, version: "3"}}
    end)

    refute_cluster()
    assert {3, "", stderr} = ehosctl(@backup, opts)
    assert stderr =~ "Another ehosctl command runs on acme: abc other@desk holds"
  end

  test "keeps the copy and warns when the Lease was lost, or did not answer, and nothing changed",
       %{opts: opts, backups: backups} do
    # The clocks of this computer still say that the Lease is held: its renewal is recent.
    losses = [
      fn lease -> FakeLease.taken(lease, "abc other@desk") end,
      fn _lease -> stub(ClusterLeaseMock, :read, fn _platform -> {:error, "no answer"} end) end
    ]

    for lost <- losses do
      lease = FakeLease.stub()
      mock_stream(fn _sink, _env -> lost.(lease) end)
      mock_read_back(@dump)

      assert {0, stdout, stderr} = ehosctl(@backup, opts)
      assert stdout =~ "✓ ehosctl wrote a backup"
      assert stderr =~ "! ehosctl could not confirm that it held the installation's Lease"
      assert stderr =~ "were the same before and after the copy, so ehosctl keeps it."
      File.rm_rf!(backups)
    end
  end

  describe "when ehosctl is stopped" do
    test "in the dump, or before the copy has its name, leaves no copy, pod or Lease", %{
      opts: opts,
      backups: backups,
      lease: lease
    } do
      killed = %{sha256: nil, cut: :stop, source: {nil, ""}, copier: {nil, ""}, sink: {nil, ""}}

      # `Ehosctl.Runner` killed the stream; or the stop came after its last byte.
      for {ended, read_back?} <- [{killed, false}, {%{}, true}] do
        mock_stream(fn _sink, _env -> stop() end, ended)
        if read_back?, do: mock_read_back(@dump)

        assert {143, "", stderr} = ehosctl(@backup, opts)
        assert stderr =~ "ehosctl was stopped, and made no backup."
        refute stderr =~ "No data of EHOS's database arrived"
        assert File.ls!(backups) == []
        assert ["delete job/" <> name, "delete networkpolicy/" <> name] = last_steps()
        assert FakeLease.lease(lease).holder == nil
      end
    end

    test "before the Lease is taken, asks the cluster nothing, and says nothing under --json", %{
      opts: opts
    } do
      expect(Ehosctl.StopMock, :arm, fn -> stop() end)
      refute_cluster()
      stub(ClusterLeaseMock, :read, fn _platform -> flunk("asked for the Lease") end)

      assert {143, "", ""} = ehosctl(@backup ++ ["--json"], opts)
    end

    test "while an earlier backup is removed, makes no pod", %{opts: opts, backups: backups} do
      stub_cluster(%{on_list: fn -> stop() end})

      assert {143, "", _stderr} = ehosctl(@backup, opts)
      assert Enum.filter(steps(), &(&1 =~ ~r/^(create|delete)/)) == []
      assert File.ls!(backups) == []
    end
  end

  test "makes no pod, and removes none, when another run took the Lease first", %{
    opts: opts,
    backups: backups,
    lease: lease
  } do
    # Another backup runs now, and the clocks of this computer do not know it yet.
    stub_cluster(%{on_list: fn -> FakeLease.taken(lease, "abc other@desk") end})

    assert {1, "", stderr} = ehosctl(@backup, opts)

    assert stderr =~
             "This run lost the installation's Lease, and another ehosctl command may run now."

    assert File.ls!(backups) == []
    assert Enum.filter(steps(), &(&1 =~ ~r/^(create|delete)/)) == []
  end

  test "makes no pod, removes none and starts no dump once the Lease was not renewed for 90 seconds",
       %{opts: opts} do
    # The cluster's Lease still names this run, until 120 seconds.
    late = fn -> stub(Ehosctl.ClockMock, :monotonic, fn -> 90_000 end) end
    stub_cluster(%{on_list: late})

    assert {1, "", stderr} = ehosctl(@backup, opts)
    assert stderr =~ "This run lost the installation's Lease: it could not renew it in time"
    assert Enum.filter(steps(), &(&1 =~ ~r/^(create|delete)/)) == []

    stub(Ehosctl.ClockMock, :monotonic, fn -> 0 end)
    stub_cluster(%{on_exec: late})

    # `Ehosctl.RunnerMock` has no `piped` here, so a dump would fail the test.
    assert {1, "", stderr} = ehosctl(@backup, opts)
    assert stderr =~ "This run lost the installation's Lease: it could not renew it in time"
    assert ["delete job/" <> name, "delete networkpolicy/" <> name] = last_steps()
  end

  test "replaces no earlier copy, nor its JSON, when the clock repeats a time", %{
    opts: opts,
    backups: backups
  } do
    for name <- ~w(ehos-acme-0.48.0-20261226T100000Z.age ehos-acme-0.48.0-20261226T100000Z.json) do
      File.mkdir_p!(backups)
      File.chmod!(backups, 0o700)
      touch(backups, name)

      assert {1, "", stderr} = ehosctl(@backup, opts)
      assert stderr =~ "#{Path.join(backups, name)} is there already"
      assert File.read!(Path.join(backups, name)) == "x"
      refute "create -f" in steps()
      File.rm_rf!(backups)
    end
  end

  test "warns, and copies, when Helm's last change failed or is not ended", %{
    opts: opts,
    backups: backups
  } do
    for status <- ["failed", "pending-upgrade"] do
      runs(%{last: %{revision: 7, status: status, description: "x"}})
      mock_stream()
      mock_read_back(@dump)

      assert {0, _stdout, stderr} = ehosctl(@backup, opts)
      assert stderr =~ "! The last change to EHOS on acme, revision 7 of Helm, is #{status}."
      File.rm_rf!(backups)
    end
  end

  test "removes the partial file of a backup that stopped, and no finished one", %{
    opts: opts,
    backups: backups
  } do
    File.mkdir_p!(backups)
    File.chmod!(backups, 0o700)
    kept = ["ehos-acme-0.47.0-20261201T100000Z.age", "ehos-acme-0.47.0-20261201T100000Z.json"]
    stopped = "ehos-acme-0.48.0-20261225T100000Z.age.0123456789ab.part"
    for file <- [stopped | kept], do: touch(backups, file)
    mock_stream(fn _sink, _env -> :ok end, %{source: {1, ""}})

    assert {1, "", _stderr} = ehosctl(@backup, opts)
    assert backups |> File.ls!() |> Enum.sort() == kept
  end

  test "leaves the partial file of the backup that took the Lease", %{
    opts: opts,
    backups: backups
  } do
    File.mkdir_p!(backups)
    File.chmod!(backups, 0o700)
    running = "ehos-acme-0.48.0-20261226T100200Z.age.0123456789ab.part"
    touch(backups, running)
    # This computer slept after it took the Lease, and that backup took it since.
    other = %{holder: "abc other@desk", renewed: @now, duration: 120, version: "2"}
    expect(ClusterLeaseMock, :read, fn _platform -> {:ok, nil} end)
    stub(ClusterLeaseMock, :read, fn _platform -> {:ok, other} end)

    assert {1, "", stderr} = ehosctl(@backup, opts)
    assert stderr =~ "This run lost the installation's Lease"
    assert File.ls!(backups) == [running]
    assert steps() == []
  end

  test "leaves the partial file of a backup that started after the files were listed", %{
    tmp_dir: dir,
    opts: opts,
    lease: lease
  } do
    # A home folder with a bracket in its path, which is no pattern.
    home = Path.join(dir, "home [1]")
    File.cp_r!(opts[:home], home)
    backups = Path.join([home, "acme", "backups"])
    File.mkdir_p!(backups)
    File.chmod!(backups, 0o700)
    stopped = "ehos-acme-0.48.0-20261225T100000Z.age.0123456789ab.part"
    later = "ehos-acme-0.48.0-20261226T100200Z.age.ba9876543210.part"
    not_ours = "ehos-acme-0.47.0-20261201T100000Z.json.part"
    for file <- [stopped, not_ours], do: touch(backups, file)

    expect(ClusterLeaseMock, :read, fn _platform -> {:ok, nil} end)

    expect(ClusterLeaseMock, :read, fn _platform ->
      touch(backups, later)
      {:ok, FakeLease.lease(lease)}
    end)

    stub(ClusterLeaseMock, :read, fn _platform -> {:ok, FakeLease.lease(lease)} end)

    mock_stream(fn _sink, _env -> :ok end, %{source: {1, ""}})

    assert {1, "", _stderr} = ehosctl(@backup, Keyword.put(opts, :home, home))
    assert backups |> File.ls!() |> Enum.sort() == Enum.sort([later, not_ours])
  end

  test "is refused when other users can open the folder of the backups", %{
    opts: opts,
    backups: backups
  } do
    File.mkdir_p!(backups)
    File.chmod!(backups, 0o755)
    refute_cluster()

    assert {1, "", stderr} = ehosctl(@backup, opts)
    assert stderr =~ "Other users of this computer can open #{backups}."
  end

  defp stop do
    send(self(), {Ehosctl.Stop, :stopped})
    :ok
  end

  defp touch(dir, file), do: File.write!(Path.join(dir, file), "x")
  defp mode(path), do: File.stat!(path).mode &&& 0o777
  defp sha256(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  # Each run's own, so that no run writes or removes another's.
  defp assert_part(part, backups) do
    assert Path.dirname(part) == backups

    assert Path.basename(part) =~
             ~r/^ehos-acme-0\.48\.0-20261226T100000Z\.age\.[0-9a-f]{12}\.part$/
  end

  defp public_key do
    {public, _private} = :crypto.generate_key(:eddsa, :ed25519)
    blob = Base.encode64(<<11::32, "ssh-ed25519", 32::32, public::binary>>)
    {"ssh-ed25519 #{blob} anna", {"ssh-ed25519", blob}}
  end

  # What Helm recorded: EHOS 0.48.0, but for `changes`.
  defp runs(changes) do
    recorded =
      Map.merge(%{running: %{"version" => "0.48.0"}, digest: @digest, last: nil}, changes)

    Process.put({Platform, :what_runs}, {:ok, recorded})
  end

  # kubectl, as the platform runs it: each step is sent to the test.
  defp stub_cluster(changes) do
    test = self()

    cluster =
      Map.merge(
        %{
          ehos: @ehos,
          migration: "20261214101500",
          secret: nil,
          on_list: fn -> :ok end,
          on_exec: fn -> :ok end
        },
        changes
      )

    stub(CommandRunnerMock, :run_bounded, fn "kubectl", args, _limit ->
      [verb, what | _rest] = args = command(args)
      send(test, {:step, "#{verb} #{what}"})
      {answer(args, cluster), 0}
    end)
  end

  defp refute_cluster,
    do:
      stub(CommandRunnerMock, :run_bounded, fn "kubectl", args, _limit ->
        flunk("ran #{inspect(args)}")
      end)

  defp answer(["get", "deployment" | _rest], cluster) do
    key = %{"name" => cluster.secret || "ehos-governance-db-app", "key" => "uri"}
    env = %{"name" => "DATABASE_URL", "valueFrom" => %{"secretKeyRef" => key}}
    migrate = %{"name" => "migrate", "image" => cluster.ehos, "env" => [env]}
    JSON.encode!(%{"spec" => %{"template" => %{"spec" => %{"initContainers" => [migrate]}}}})
  end

  defp answer(["get", "pods" | _rest], _cluster) do
    containers = [%{"name" => "postgres", "image" => @postgresql}]
    JSON.encode!(%{"items" => [%{"spec" => %{"containers" => containers}}]})
  end

  defp answer(["get", "job,networkpolicy" | _rest], cluster) do
    cluster.on_list.()
    "job.batch/ehosctl-backup-of-another\n"
  end

  defp answer(["exec" | _rest], cluster) do
    cluster.on_exec.()
    cluster.migration <> "\n"
  end

  defp answer(_args, _cluster), do: ""

  defp command([option, _value | rest]) when option in ~w(--kubeconfig --context --namespace),
    do: command(rest)

  defp command(["--request-timeout=" <> _time | rest]), do: command(rest)
  defp command(args), do: args

  defp steps do
    receive do
      {:step, step} -> [step | steps()]
    after
      0 -> []
    end
  end

  defp last_steps, do: Enum.take(steps(), -2)

  # The stream from the pod into age, which writes the file age is told to, but for `changes`.
  defp mock_stream(check \\ fn _sink, _env -> :ok end, changes \\ %{}) do
    expect(RunnerMock, :piped, fn [_kubectl | source], sink, env, opts ->
      assert List.last(source) =~ "pg_dump"
      assert [idle: 300_000, while: {holds_lease?, 5_000}] = opts
      assert holds_lease?.()
      check.(sink, env)
      File.write!(Enum.at(sink, Enum.find_index(sink, &(&1 == "-o")) + 1), "sealed " <> @dump)
      File.chmod!(Enum.at(sink, Enum.find_index(sink, &(&1 == "-o")) + 1), 0o600)

      Map.merge(
        %{
          source: {0, "ehos-sha256 #{sha256(@dump)}\n"},
          copier: {0, ""},
          sink: {0, ""},
          sha256: sha256(@dump),
          cut: nil
        },
        changes
      )
    end)
  end

  # age opens the finished copy to `opened`, with the passphrase for it alone.
  defp mock_read_back(opened) do
    expect(RunnerMock, :piped, fn ["/usr/bin/env" | source], ["cat"], [], opts ->
      assert ["-d", _part] = Enum.take(source, -2)
      assert opts[:source_env] == [{"AGE_PASSPHRASE", @passphrase}]
      %{source: {0, ""}, copier: {0, ""}, sink: {0, ""}, sha256: sha256(opened), cut: nil}
    end)
  end
end
