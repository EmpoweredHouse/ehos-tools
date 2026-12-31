defmodule Ehosctl.ServerRecoveryKitTest do
  # `ehosctl server recovery-kit` (T-64). No test here runs age, as `Ehosctl.ServerExportAgeTest`
  # does: the mock of the runner stands in for it, and copies what it would encrypt. Not async:
  # capture_io(:stderr) captures stderr for every process.
  use Ehosctl.Case, async: false

  import Bitwise

  alias Ehosctl.InstallationCopy
  alias EhosPlatform.RecoveryKey

  doctest Ehosctl.SealedCopy

  @moduletag :tmp_dir

  @passphrase "correct horse battery staple"
  @openbao_key :binary.copy(<<200>>, 32)
  @previous_key :binary.copy(<<201>>, 32)
  @second_factor_key Base.encode64(:binary.copy(<<9>>, 32))
  @file_name "ehos-office-recovery-kit-2026-12-28.age"

  @values ~s({"secrets":{"seal":{"currentKeyId":"ehos-2","previousKeyId":"ehos-1"}}})

  setup %{tmp_dir: dir} do
    installation = Path.join(dir, ".ehos/office")
    File.mkdir_p!(installation)
    File.write!(Path.join(installation, "installation.json"), ~s({"provider":"gcp"}))
    File.write!(Path.join(installation, "server.tfvars.json"), "{}")
    File.write!(Path.join(installation, "terraform.tfstate"), "state")
    File.write!(Path.join(installation, "kubeconfig"), "{}")

    age = Path.join(dir, "age")
    File.write!(age, "")

    # age shows a passphrase that it makes on the terminal.
    stub(Ehosctl.TerminalMock, :output_terminal?, fn -> true end)

    stub_home(dir)
    stub_now(~U[2026-12-28 10:00:00Z])
    stub_env(%{"EHOS_STATE_PASSPHRASE" => @passphrase, "NO_COLOR" => "1"})
    cwd = File.cwd!()
    File.cd!(dir)
    on_exit(fn -> File.cd!(cwd) end)

    stub(Ehosctl.ServerStateMock, :check, fn "office", _parsed, _opts -> :ok end)

    stub(Ehosctl.OSMock, :find_executable, fn
      "mise" -> "/mise"
      "mkfifo" -> System.find_executable("mkfifo")
      _other -> nil
    end)

    stub(Ehosctl.RunnerMock, :run, fn
      "/mise", ["which", "age" | _tool], _opts -> {age <> "\n", 0}
      program, args, [] -> Ehosctl.RunnerImpl.run(program, args, [])
    end)

    stub(Ehosctl.RunnerMock, :foreground_on_stderr, fn _age, ["-p", "-o", out, pipe], [] ->
      File.write!(out, File.read!(pipe))
      0
    end)

    stub(Ehosctl.RunnerMock, :foreground, fn _age, ["-p", "-o", out, pipe], [] ->
      File.write!(out, File.read!(pipe))
      0
    end)

    kits = Path.join(installation, "recovery-kits")
    %{dir: dir, installation: installation, kits: kits, sealed: Path.join(kits, @file_name)}
  end

  test "writes the kit, records the hashes of its keys, and says what it does not hold",
       %{dir: dir, kits: kits, sealed: file} do
    mock_cluster()

    assert kit([]) ==
             {0,
              """
              ✓ ehosctl wrote the recovery kit of the installation office.
                File        #{file}
                Opened by   The passphrase that you gave age
                Keys        OpenBao's key, ehos-2
                            OpenBao's previous key, ehos-1
                            The key of second factors

              ! The file holds the state passphrase and the keys of the installation.
                Anyone who opens it can change or remove the server. With a copy of the data, they can also read the secret values of the applications. Give the file to the company that owns the installation. When the company has it, remove it from this computer. Tell the passphrase by another channel than the file. Without the passphrase, nobody can open the file.

              The file does not hold these. The company keeps them too:
                - The sign-in and the token of the machine account, if the cluster pulls images with one.
                - The snapshots of OpenBao and the backups of the databases. Keep them in another place than the file, because its keys open them.

              To open the file on another computer:
                ehosctl server import #{@file_name}

              The kit is current until the next `ehosctl server up`, `allow` or `admin remove`, and until one of these keys changes. Then write a new kit:
                ehosctl server recovery-kit --installation office
              """, ""}

    assert (File.stat!(file).mode &&& 0o777) == 0o600
    assert (File.stat!(kits).mode &&& 0o777) == 0o700
    assert File.ls!(kits) == [@file_name]
    refute File.exists?(Path.join(dir, @file_name))
    {:ok, manifest, entries, keys} = InstallationCopy.unpack_kit(File.read!(file))

    assert manifest == %{
             "format" => 2,
             "installation" => "office",
             "state_passphrase" => @passphrase,
             "exported_at" => "2026-12-28T10:00:00Z",
             "exported_by" => nil,
             "owner" => false,
             "ehosctl" => Ehosctl.version(),
             "keys" => [
               %{"name" => "openbao-current", "id" => "ehos-2"},
               %{"name" => "openbao-previous", "id" => "ehos-1"},
               %{"name" => "second-factor", "id" => nil}
             ]
           }

    assert Enum.sort(entries) == [
             {"installation.json", ~s({"provider":"gcp"})},
             {"server.tfvars.json", "{}"},
             {"terraform.tfstate", "state"}
           ]

    assert keys == [
             %RecoveryKey{name: "openbao-current", id: "ehos-2", bytes: @openbao_key},
             %RecoveryKey{name: "openbao-previous", id: "ehos-1", bytes: @previous_key},
             %RecoveryKey{name: "second-factor", id: nil, bytes: @second_factor_key}
           ]

    assert_received {:recorded, record}

    assert record == %{
             "written-at" => "2026-12-28T10:00:00Z",
             "openbao-current-sha256" => sha256(@openbao_key),
             "openbao-previous-sha256" => sha256(@previous_key),
             "second-factor-sha256" => sha256(@second_factor_key)
           }
  end

  test "holds no earlier kit, and writes where --output says, by its full path", %{
    dir: dir,
    sealed: earlier
  } do
    mock_cluster()
    {0, _stdout, ""} = kit([])

    {0, stdout, ""} = kit(["--output", "kit.age"])
    file = Path.join(dir, "kit.age")
    assert stdout =~ "  File        #{file}\n"
    assert File.exists?(earlier)

    {:ok, _manifest, entries, _keys} = InstallationCopy.unpack_kit(File.read!(file))

    assert entries |> Enum.map(&elem(&1, 0)) |> Enum.sort() ==
             ["installation.json", "server.tfvars.json", "terraform.tfstate"]
  end

  test "writes no kit in a folder of kits that other users can open, or that is a file", %{
    kits: kits
  } do
    mock_cluster()
    File.mkdir_p!(kits)
    File.chmod!(kits, 0o755)

    assert kit([]) ==
             {Ehosctl.Output.code(:failed), "",
              """
              ehosctl wrote no recovery kit.
                Other users of this computer can open #{kits}.
              What to do:
                Make the folder yours alone, with mode 0700, then run the command again.
              """}

    assert File.ls!(kits) == []

    File.rmdir!(kits)
    File.write!(kits, "")

    assert kit([]) ==
             {Ehosctl.Output.code(:failed), "",
              "ehosctl cannot make #{kits}: not a directory. ehosctl wrote no recovery kit.\n"}
  end

  test "with --output, writes into a folder that other users can open", %{dir: dir} do
    mock_cluster()
    shared = Path.join(dir, "shared")
    File.mkdir_p!(shared)
    File.chmod!(shared, 0o755)

    {0, stdout, ""} = kit(["--output", Path.join(shared, "kit.age")])
    assert stdout =~ "  File        #{Path.join(shared, "kit.age")}\n"
    assert {:ok, _manifest, _entries, _keys} = shared |> Path.join("kit.age") |> unpacked()
    assert (File.stat!(shared).mode &&& 0o777) == 0o755
  end

  test "with --json, names the keys and shows neither one nor its hash, and keeps age's terminal " <>
         "out of the JSON",
       %{sealed: file} do
    mock_cluster()

    expect(Ehosctl.RunnerMock, :foreground_on_stderr, fn _age, ["-p", "-o", out, pipe], [] ->
      File.write!(out, File.read!(pipe))
      0
    end)

    {0, stdout, ""} = kit(["--json"])

    assert JSON.decode!(stdout) == %{
             "installation" => "office",
             "file" => file,
             "opened_by" => "passphrase",
             "keys" => [
               %{"name" => "openbao-current", "id" => "ehos-2"},
               %{"name" => "openbao-previous", "id" => "ehos-1"},
               %{"name" => "second-factor", "id" => nil}
             ],
             "recorded" => true,
             "warnings" => []
           }
  end

  test "keeps the kit, and says that the record is missing, when the cluster refuses it", %{
    sealed: file
  } do
    for json? <- [false, true] do
      mock_cluster(%{record: {"Error from server (Forbidden): secrets is forbidden\n", 1}})

      stub(Ehosctl.RunnerMock, :foreground_on_stderr, fn _age, ["-p", "-o", out, pipe], [] ->
        File.write!(out, File.read!(pipe))
        0
      end)

      {0, stdout, stderr} = kit(["--force"] ++ if(json?, do: ["--json"], else: []))
      assert {:ok, _manifest, _entries, _keys} = InstallationCopy.unpack_kit(File.read!(file))

      if json? do
        assert %{"recorded" => false, "warnings" => [%{"head" => head}]} = JSON.decode!(stdout)
        assert head == "The recovery kit is good, but the cluster has no record of it."
      else
        assert stdout =~ "✓ ehosctl wrote the recovery kit of the installation office."
        assert stderr =~ "! The recovery kit is good, but the cluster has no record of it.\n"
        assert stderr =~ "Forbidden"
        assert stderr =~ "Keep the file."
      end
    end
  end

  test "writes no kit when a key is missing, and names its Secret", %{sealed: file} do
    for {name, said} <- [
          {"ehos-openbao-seal",
           "no Secret ehos-system/ehos-openbao-seal, which holds OpenBao's key."},
          {"ehos-governance-second-factor-key",
           "no Secret ehos-system/ehos-governance-second-factor-key, which holds the key of second factors."}
        ] do
      mock_cluster(%{name => {"", 0}})
      {code, "", stderr} = kit([])

      assert code == Ehosctl.Output.code(:failed)
      assert stderr =~ said
      assert stderr =~ "ehosctl wrote no recovery kit."
      refute File.exists?(file)
      refute_received {:recorded, _record}
    end
  end

  # EmpoweredHouse/ehos-tools#1850
  test "writes no kit when the cluster does not answer Helm in time, and says what to check",
       %{sealed: file} do
    mock_cluster(%{history: {:error, :timeout}})
    {code, "", stderr} = kit([])

    assert code == Ehosctl.Output.code(:failed)
    assert stderr =~ "`helm` did not get an answer from the cluster in the time that it has."
    assert stderr =~ "Is the tunnel open?"
    assert stderr =~ "ehosctl server tunnel --installation office"
    refute File.exists?(file)
  end

  test "records nothing when age fails, and leaves no file", %{dir: dir} do
    mock_cluster()
    stub(Ehosctl.RunnerMock, :foreground, fn _age, _args, [] -> 1 end)

    {code, "", stderr} = kit([])

    assert code == Ehosctl.Output.code(:failed)
    assert stderr =~ "age stopped with status 1. ehosctl wrote nothing."
    assert Path.wildcard(Path.join(dir, "*.age*")) == []
    refute_received {:recorded, _record}
  end

  test "writes no kit when a key changes, or can no longer be read, while age asks", %{
    dir: dir,
    kits: kits,
    sealed: file
  } do
    private_folder(kits)
    File.write!(file, "the kit before")
    factors = "ehos-governance-second-factor-key"

    for {later, said} <- [
          {%{factors => secret(%{"second-factor-key" => "another key"})},
           "A key of the installation changed while this command ran."},
          {%{:values => ~s({"secrets":{"seal":{"currentKeyId":"ehos-3"}}})},
           "A key of the installation changed while this command ran."},
          {%{factors => {"", 0}}, "no Secret ehos-system/#{factors}"}
        ] do
      mock_cluster()

      stub(Ehosctl.RunnerMock, :foreground, fn _age, ["-p", "-o", out, pipe], [] ->
        File.write!(out, File.read!(pipe))
        mock_cluster(later)
        0
      end)

      {code, "", stderr} = kit(["--force"])

      assert code == Ehosctl.Output.code(:failed)
      assert stderr =~ said
      assert stderr =~ "ehosctl wrote no recovery kit."
      assert File.read!(file) == "the kit before"
      assert Path.wildcard(Path.join(dir, "*.part")) == []
      refute_received {:recorded, _record}
    end
  end

  test "asks the cluster for no key when the passphrase does not open the state" do
    stub(Ehosctl.ServerStateMock, :check, fn "office", _parsed, _opts ->
      {:error, :failed, "The state does not open"}
    end)

    {code, "", stderr} = kit([])
    assert code == Ehosctl.Output.code(:failed)

    assert stderr =~
             "The state does not open. ehosctl writes a recovery kit only when it reads the server"
  end

  test "does not write over a file, unless --force", %{kits: kits, sealed: file} do
    private_folder(kits)
    File.write!(file, "another kit")

    {code, "", stderr} = kit([])
    assert code == Ehosctl.Output.code(:invalid)
    assert stderr =~ "#{file} is there. ehosctl wrote nothing."
    assert File.read!(file) == "another kit"

    mock_cluster()
    assert {0, _stdout, ""} = kit(["--force"])
    assert {:ok, _manifest, _entries, _keys} = InstallationCopy.unpack_kit(File.read!(file))
  end

  test "refuses while another command holds the installation's lock", %{dir: dir} do
    Ehosctl.Server.with_lock(Path.join(dir, ".ehos"), "office", fn ->
      {code, "", stderr} = kit([])
      assert code == Ehosctl.Output.code(:failed)
      assert stderr =~ "Another ehosctl command runs for the installation office"
    end)
  end

  test "from a copy, says that the state in the kit can be old", %{installation: installation} do
    File.write!(
      Path.join(installation, "installation.json"),
      ~s({"provider":"gcp","owner":false})
    )

    mock_cluster()

    {0, _stdout, stderr} = kit([])
    assert stderr =~ "The state in the recovery kit can be old."

    {0, stdout, _stderr} = kit(["--force", "--json"])

    assert [%{"head" => "The state in the recovery kit can be old."} | _] =
             JSON.decode!(stdout)["warnings"]
  end

  test "refuses, reading no key, where the passphrase that age makes would go to a file" do
    for {closed, args, stream} <- [
          {:output_terminal?, [], "output"},
          {:error_terminal?, ["--json"], "standard error"}
        ] do
      stub(Ehosctl.TerminalMock, closed, fn -> false end)

      {2, "", stderr} = ehosctl(["server", "recovery-kit" | args], [])
      assert stderr =~ "runs only at a terminal. Do not redirect its #{stream}."
    end
  end

  test "warns that the id of the current key can be wrong when the previous one has none",
       %{sealed: file} do
    mock_cluster(%{values: ~s({"secrets":{"seal":{"currentKeyId":"ehos-1"}}})})

    {0, stdout, stderr} = kit([])
    assert stdout =~ "OpenBao's previous key\n"
    assert stderr =~ "The id of OpenBao's key in the recovery kit can be wrong."
    assert stderr =~ "set `secrets.seal.previousKeyId` to the id of the previous key"
    assert File.exists?(file)
  end

  describe "server import of a kit" do
    setup %{dir: dir, sealed: file} do
      mock_cluster()
      {0, _stdout, ""} = kit([])
      packed = File.read!(file)
      File.write!(file, "age-encryption.org/v1\n-> scrypt abc 18\n")

      stub(Ehosctl.RunnerMock, :foreground, fn _age, ["-d", "-o", pipe, _file], [] ->
        File.write!(pipe, packed)
        0
      end)

      receiver = Path.join(dir, "receiver")
      File.mkdir_p!(receiver)
      stub_home(receiver)
      %{receiver: receiver}
    end

    test "writes no key, and says to keep the file", %{sealed: file, receiver: receiver} do
      {0, stdout, ""} = ehosctl(["server", "import", file], [])

      assert stdout =~ "✓ ehosctl imported the installation office.\n"

      assert String.ends_with?(stdout, """

             ! Keep the file #{file}. It is a recovery kit, and holds the keys of the installation.
               ehosctl wrote no key to this computer or to the cluster. The file holds OpenBao's key and the key of second factors. If the server is lost, the company that owns the installation needs them to restore the data.
             """)

      refute stdout =~ ~r/\brm\b/
      refute stdout =~ "remove"

      dir = Path.join(receiver, ".ehos/office")

      assert dir |> File.ls!() |> Enum.sort() ==
               ["installation.json", "server.tfvars.json", "terraform.tfstate"]
    end

    test "says in JSON that the file is a kit", %{sealed: file} do
      {0, stdout, ""} = ehosctl(["server", "import", file, "--json"], [])
      assert %{"recovery_kit" => true, "owner" => false} = JSON.decode!(stdout)
    end
  end

  defp kit(args) do
    stub(Ehosctl.TerminalMock, :error_terminal?, fn -> "--json" in args end)

    ehosctl(["server", "recovery-kit", "--installation", "office" | args],
      runner: Ehosctl.CommandRunnerMock
    )
  end

  # A folder of kits that an earlier command made.
  defp private_folder(dir) do
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
  end

  defp unpacked(file), do: file |> File.read!() |> InstallationCopy.unpack_kit()

  defp sha256(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  # The cluster in a rotation of OpenBao's key. `answers` replaces what kubectl prints for a Secret,
  # or for the `:record` of the record, whose fields the test gets.
  defp mock_cluster(answers \\ %{}) do
    test = self()

    stub(Ehosctl.CommandRunnerMock, :run_bounded, fn
      "helm", ["history" | _args], _limit ->
        Map.get(
          answers,
          :history,
          {~s([{"revision":1,"status":"deployed","updated":"","description":""}]), 0}
        )

      "helm", ["get", "values" | _args], _limit ->
        {Map.get(answers, :values, @values), 0}
    end)

    stub(Ehosctl.CommandRunnerMock, :run, fn
      "kubectl", args ->
        kubectl(
          Enum.find(["ehos-openbao-seal", "ehos-governance-second-factor-key"], &(&1 in args)),
          args,
          answers,
          test
        )
    end)
  end

  defp kubectl(nil, args, answers, test) do
    if "get" in args, do: {"", 0}, else: recorded(args, answers, test)
  end

  defp kubectl("ehos-openbao-seal" = name, _args, answers, _test),
    do: Map.get(answers, name, secret(%{"current" => @openbao_key, "previous" => @previous_key}))

  defp kubectl(name, _args, answers, _test),
    do: Map.get(answers, name, secret(%{"second-factor-key" => @second_factor_key}))

  defp recorded(args, answers, test) do
    fields = args |> List.last() |> File.read!() |> JSON.decode!() |> Map.fetch!("data")
    send(test, {:recorded, Map.new(fields, fn {k, v} -> {k, Base.decode64!(v)} end)})
    Map.get(answers, :record, {"secret/ehos-recovery-kit created\n", 0})
  end

  defp secret(fields) do
    data = Map.new(fields, fn {field, bytes} -> {field, Base.encode64(bytes)} end)
    {JSON.encode!(%{"kind" => "Secret", "data" => data}), 0}
  end
end
