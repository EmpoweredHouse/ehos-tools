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
  @pseudonym_key Base.encode64(:binary.copy(<<11>>, 32))
  @file_name "ehos-office-recovery-kit-2026-12-28.age"
  @kept_name "#{@file_name}.before-#{DateTime.to_unix(~U[2026-12-28 10:00:00Z])}"

  @seal ~s("secrets":{"seal":{"currentKeyId":"ehos-2","previousKeyId":"ehos-1"}})
  @values "{#{@seal}}"
  @with_ei ~s({#{@seal},"ei":{"enabled":true,"pseudonymKey":{"existingSecret":""}}})

  # Once the role `ei` ran, or must have a key, its first run no longer ends the life of a kit.
  @until_a_key_changes "the next `ehosctl server up`, `allow` or `admin remove`, and until one of these keys changes"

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

    %{dir: dir, installation: installation, sealed: Path.join(dir, @file_name)}
  end

  test "writes the kit, records the hashes of its keys, and says what it does not hold",
       %{sealed: file} do
    mock_cluster()

    assert kit([]) ==
             {0,
              """
              ✓ ehosctl wrote the recovery kit of the installation office.
                File        #{@file_name}
                Opened by   The passphrase that you gave age
                Keys        OpenBao's key, ehos-2
                            OpenBao's previous key, ehos-1
                            The key of second factors
                            No pseudonym key: the role ei does not run, and the cluster has no Secret ehos-system/ehos-ei-pseudonym-key

              ! The file holds the state passphrase and the keys of the installation.
                Anyone who opens it can change or remove the server. With a copy of the data, they can also read the secret values of the applications. Give the file to the company that owns the installation. When the company has it, remove it from this computer. Tell the passphrase by another channel than the file. Without the passphrase, nobody can open the file.

              The file does not hold these. The company keeps them too:
                - The sign-in and the token of the machine account, if the cluster pulls images with one.
                - The snapshots of OpenBao and the backups of the databases. Keep them in another place than the file, because its keys open them.

              To open the file on another computer:
                ehosctl server import #{@file_name}

              The kit is current until the next `ehosctl server up`, `allow` or `admin remove`, until one of these keys changes, and until the role ei first runs. Then write a new kit:
                ehosctl server recovery-kit --installation office

              Keep each earlier kit: it can hold the only copy of a key that EHOS or an older backup needs. If this server is new and an earlier kit holds the pseudonym key that EHOS took last, keep the role ei off until that key is back. With another key, EHOS refuses every read, or it takes that key and each recipient gets new pseudonyms, for good.
              """, ""}

    assert (File.stat!(file).mode &&& 0o777) == 0o600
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

  test "holds the pseudonym key of the role ei, and says what it tells to whoever opens the file",
       %{sealed: file} do
    mock_cluster(%{
      :values => @with_ei,
      "ehos-ei-pseudonym-key" => secret(%{"key" => @pseudonym_key})
    })

    {0, stdout, ""} = kit([])

    assert stdout =~
             "The key of second factors\n              The pseudonym key of the role ei\n\n"

    assert stdout =~
             "With a list of the identifiers of people, they can tell who is behind each " <>
               "pseudonym. Give the file to the company"

    refute stdout =~ "No pseudonym key"

    assert stdout =~
             "\n\nThe kit is current until #{@until_a_key_changes}. Then write a new kit:\n"

    assert stdout =~ "\n\nKeep each earlier kit: it can hold the only copy of a key"

    {:ok, manifest, _entries, keys} = InstallationCopy.unpack_kit(File.read!(file))
    assert manifest["format"] == 3
    assert List.last(manifest["keys"]) == %{"name" => "ei-pseudonym", "id" => nil}

    assert List.last(keys) == %RecoveryKey{name: "ei-pseudonym", id: nil, bytes: @pseudonym_key}
    assert_received {:recorded, %{"ei-pseudonym-sha256" => hash}}
    assert hash == sha256(@pseudonym_key)
  end

  test "writes the kit, and warns, when the role ei runs and its key is missing", %{sealed: file} do
    mock_cluster(%{values: @with_ei})
    head = "The recovery kit does not hold the pseudonym key of the role ei."

    {0, stdout, stderr} = kit([])
    refute stdout =~ "No pseudonym key"

    assert stdout =~
             "\n\nThe kit is current until #{@until_a_key_changes}. Then write a new kit:\n"

    assert stderr =~ "! #{head}\n  The cluster has no Secret ehos-system/ehos-ei-pseudonym-key"

    assert {:ok, %{"format" => 2}, _entries, _keys} =
             InstallationCopy.unpack_kit(File.read!(file))

    {0, stdout, ""} = kit(["--output", "another.age", "--json"])
    assert %{"keys" => keys, "warnings" => [%{"head" => ^head}]} = JSON.decode!(stdout)

    assert Enum.map(keys, & &1["name"]) == [
             "openbao-current",
             "openbao-previous",
             "second-factor"
           ]
  end

  # A kit that listed such a value as the key would look complete, and nobody could restore from it.
  test "does not hold a value that EHOS cannot read as the pseudonym key, and says so", %{
    sealed: file
  } do
    for value <- ["\n", "short"] do
      mock_cluster(%{
        :values => @with_ei,
        "ehos-ei-pseudonym-key" => secret(%{"key" => value})
      })

      {0, stdout, stderr} = kit(["--force"])
      refute stdout =~ "The pseudonym key of the role ei"

      assert stderr =~
               "! The recovery kit does not hold the pseudonym key of the role ei.\n  The Secret " <>
                 "ehos-system/ehos-ei-pseudonym-key has no key in its field `key`, or one that " <>
                 "ehosctl does not take. EHOS needs at least 32 bytes there"

      {:ok, _manifest, _entries, keys} = InstallationCopy.unpack_kit(File.read!(file))
      refute "ei-pseudonym" in Enum.map(keys, & &1.name)
      assert_received {:recorded, record}
      refute is_map_key(record, "ei-pseudonym-sha256")
    end
  end

  # The record is of this kit then, which is the last one and does not hold the key.
  test "says that an earlier kit holds the pseudonym key, when only the record names it" do
    mock_cluster(%{
      "ehos-recovery-kit" => secret(%{"ei-pseudonym-sha256" => sha256(@pseudonym_key)})
    })

    {0, stdout, stderr} = kit([])
    refute stdout =~ "No pseudonym key"

    assert stderr =~
             "! The recovery kit does not hold the pseudonym key of the role ei.\n  An earlier " <>
               "recovery kit holds the key. The cluster has no Secret " <>
               "ehos-system/ehos-ei-pseudonym-key, and the Helm release ehos names no other one."

    assert_received {:recorded, record}
    refute is_map_key(record, "ei-pseudonym-sha256")
  end

  # In each of these states, that file can be the one kit with the pseudonym key that EHOS takes.
  test "with --force, keeps the file that is there under another name, and names it",
       %{dir: dir, sealed: file} do
    kept = Path.join(dir, @kept_name)

    for {state, answers} <- [
          {"the role runs without its key", %{values: @with_ei}},
          {"the chart made another key",
           %{
             :values => @with_ei,
             "ehos-ei-pseudonym-key" => secret(%{"key" => @pseudonym_key})
           }},
          {"the server is new", %{}}
        ] do
      mock_cluster(answers)
      File.write!(file, "the kit before")

      {0, stdout, _stderr} = kit(["--force"])

      assert stdout =~ "\n  File           #{@file_name}\n  Earlier file   #{@kept_name}\n", state
      assert File.read!(kept) == "the kit before", state
      assert {:ok, _manifest, _entries, _keys} = InstallationCopy.unpack_kit(File.read!(file))
      File.rm!(kept)

      {0, stdout, _stderr} = kit(["--force", "--json"])
      assert %{"file" => @file_name, "kept" => @kept_name} = JSON.decode!(stdout)
      File.rm!(kept)
    end
  end

  test "with --force and no file there, keeps none", %{dir: dir, sealed: file} do
    mock_cluster()

    {0, stdout, ""} = kit(["--force"])
    refute stdout =~ "Earlier file"
    assert Path.wildcard(Path.join(dir, "*.age*")) == [file]

    {0, stdout, ""} = kit(["--output", "another.age", "--force", "--json"])
    assert %{"kept" => nil} = JSON.decode!(stdout)
  end

  test "does not lose a file that takes the name while age asks", %{dir: dir, sealed: file} do
    mock_cluster()

    stub(Ehosctl.RunnerMock, :foreground, fn _age, ["-p", "-o", out, pipe], [] ->
      File.write!(out, File.read!(pipe))
      File.write!(file, "another kit")
      0
    end)

    {code, "", stderr} = kit([])
    assert code == Ehosctl.Output.code(:invalid)
    assert stderr =~ "#{@file_name} is there. ehosctl wrote nothing."
    assert File.read!(file) == "another kit"
    File.rm!(file)

    {0, _stdout, ""} = kit(["--force"])
    assert File.read!(Path.join(dir, @kept_name)) == "another kit"
    assert {:ok, _manifest, _entries, _keys} = InstallationCopy.unpack_kit(File.read!(file))
  end

  test "with --force, writes no kit when the file that is there cannot get another name",
       %{dir: dir, sealed: file} do
    mock_cluster()
    File.write!(file, "the kit before")
    File.write!(Path.join(dir, @kept_name), "an earlier kit")

    {code, "", stderr} = kit(["--force"])
    assert code == Ehosctl.Output.code(:failed)

    assert stderr =~
             "ehosctl cannot give #{@file_name} the name #{@kept_name}: file already exists. It " <>
               "wrote nothing. Run the command again."

    assert File.read!(Path.join(dir, @kept_name)) == "an earlier kit"

    File.rm!(Path.join(dir, @kept_name))
    expect(Ehosctl.FileSystemMock, :rename, fn _file, _kept -> {:error, :eacces} end)

    {code, "", stderr} = kit(["--force"])
    assert code == Ehosctl.Output.code(:failed)

    assert stderr =~
             "ehosctl cannot give #{@file_name} the name #{@kept_name}: permission denied. It " <>
               "wrote nothing."

    assert File.read!(file) == "the kit before"
    assert Path.wildcard(Path.join(dir, "*.age*")) == [file]
    refute_received {:recorded, _record}
  end

  test "with --force, says where the file that was there is, when the kit cannot take its name",
       %{dir: dir, sealed: file} do
    mock_cluster()
    File.write!(file, "the kit before")
    expect(Ehosctl.FileSystemMock, :rename, &Ehosctl.FileSystemImpl.rename/2)
    expect(Ehosctl.FileSystemMock, :rename, fn _part, _file -> {:error, :eacces} end)

    {code, "", stderr} = kit(["--force"])
    assert code == Ehosctl.Output.code(:failed)

    assert stderr =~
             "ehosctl cannot write #{@file_name}: permission denied. The file that was there is " <>
               "now #{@kept_name}."

    assert File.read!(Path.join(dir, @kept_name)) == "the kit before"
    assert Path.wildcard(Path.join(dir, "*.age*")) == [Path.join(dir, @kept_name)]
    refute_received {:recorded, _record}
  end

  # The server of a network disk can rename a file, and its answer get lost.
  test "with --force, keeps the file that was there when the disk renamed it and gave an error",
       %{dir: dir, sealed: file} do
    kept = Path.join(dir, @kept_name)
    mock_cluster()

    for answers <- [[{:error, :enoent}, :ok], [{:error, :eio}, :ok], [:ok, {:error, :enoent}]] do
      File.write!(file, "the kit before")
      Enum.each(answers, &expect_renamed/1)

      {0, stdout, ""} = kit(["--force"])
      assert stdout =~ "\n  Earlier file   #{@kept_name}\n"
      assert File.read!(kept) == "the kit before"
      assert {:ok, _manifest, _entries, _keys} = InstallationCopy.unpack_kit(File.read!(file))
      assert_received {:recorded, _record}
      File.rm!(kept)
    end
  end

  test "with --force, says that it cannot see what a rename did when the disk goes away",
       %{dir: dir, sealed: file} do
    kept = Path.join(dir, @kept_name)
    mock_cluster()

    for {lost, before, message} <- [
          {@kept_name, file,
           "ehosctl cannot see whether #{@file_name} now has the name #{@kept_name}: I/O error. " <>
             "The file that was there has one of these names. Look at both before you remove one. " <>
             "ehosctl wrote nothing."},
          {@file_name, kept,
           "ehosctl cannot see whether it wrote #{@file_name}: I/O error. The file that was there " <>
             "is now #{@kept_name}. Run the command again."}
        ] do
      File.write!(file, "the kit before")

      stub(Ehosctl.FileSystemMock, :rename, fn
        _source, ^lost -> lose(lost)
        source, target -> Ehosctl.FileSystemImpl.rename(source, target)
      end)

      {code, "", stderr} = kit(["--force"])
      assert code == Ehosctl.Output.code(:failed)
      assert stderr =~ message
      assert File.read!(before) == "the kit before"
      refute_received {:recorded, _record}
      Enum.each([file, kept], &File.rm/1)
    end
  end

  test "with --force, writes over no file that takes the name of the one it moved",
       %{dir: dir, sealed: file} do
    mock_cluster()
    File.write!(file, "the kit before")

    stub(Ehosctl.FileSystemMock, :rename, fn source, target ->
      :ok = Ehosctl.FileSystemImpl.rename(source, target)
      if source == @file_name, do: File.write!(file, "another kit"), else: :ok
    end)

    {code, "", stderr} = kit(["--force"])
    assert code == Ehosctl.Output.code(:failed)

    assert stderr =~
             "ehosctl cannot write #{@file_name}: file already exists. The file that was there " <>
               "is now #{@kept_name}. Run the command again."

    assert File.read!(file) == "another kit"
    assert File.read!(Path.join(dir, @kept_name)) == "the kit before"
    refute_received {:recorded, _record}
  end

  test "with --json, names the keys and shows neither one nor its hash, and keeps age's terminal " <>
         "out of the JSON" do
    mock_cluster()

    expect(Ehosctl.RunnerMock, :foreground_on_stderr, fn _age, ["-p", "-o", out, pipe], [] ->
      File.write!(out, File.read!(pipe))
      0
    end)

    {0, stdout, ""} = kit(["--json"])

    assert JSON.decode!(stdout) == %{
             "installation" => "office",
             "file" => @file_name,
             "kept" => nil,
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
    sealed: file
  } do
    File.write!(file, "the kit before")
    factors = "ehos-governance-second-factor-key"

    changed =
      "A key of the installation, the role ei or the record of the last kit changed while this " <>
        "command ran."

    last_kit = secret(%{"ei-pseudonym-sha256" => sha256(@pseudonym_key)})

    with_pseudonyms = %{
      :values => @with_ei,
      "ehos-ei-pseudonym-key" => secret(%{"key" => @pseudonym_key})
    }

    for {before, later, said} <- [
          {%{}, %{factors => secret(%{"second-factor-key" => "another key"})}, changed},
          {%{}, %{:values => ~s({"secrets":{"seal":{"currentKeyId":"ehos-3"}}})}, changed},
          {%{}, %{factors => {"", 0}}, "no Secret ehos-system/#{factors}"},
          # The role ei first ran, with its key and without it, and then lost the key.
          {%{}, with_pseudonyms, changed},
          {%{}, %{values: @with_ei}, changed},
          {with_pseudonyms, %{values: @with_ei}, changed},
          # Another person wrote a kit without the key that the last one holds.
          {%{"ehos-recovery-kit" => last_kit}, %{}, changed}
        ] do
      mock_cluster(before)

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
      assert Path.wildcard(Path.join(dir, "*.age*")) == [file]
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

  test "writes nothing where a file has the name, and says what --force does", %{sealed: file} do
    File.write!(file, "another kit")

    {code, "", stderr} = kit([])
    assert code == Ehosctl.Output.code(:invalid)

    assert stderr == """
           ehosctl: #{@file_name} is there. ehosctl wrote nothing.
           What to do:
             Give another --output, or --force to keep that file under another name.
           """

    assert File.read!(file) == "another kit"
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
    assert stderr =~ "Then write a new kit. Keep this one too: it holds both keys."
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
               ehosctl wrote no key to this computer or to the cluster. The file holds OpenBao's key and the key of second factors, and no pseudonym key of the role ei. If the server is lost, the company that owns the installation needs them to restore the data.
             """)

      refute stdout =~ ~r/\brm\b/
      refute stdout =~ "remove"

      dir = Path.join(receiver, ".ehos/office")

      assert dir |> File.ls!() |> Enum.sort() ==
               ["installation.json", "server.tfvars.json", "terraform.tfstate"]
    end

    test "names the pseudonym key where the file holds it", %{dir: dir, sealed: file} do
      stub_home(dir)

      mock_cluster(%{
        :values => @with_ei,
        "ehos-ei-pseudonym-key" => secret(%{"key" => @pseudonym_key})
      })

      stub(Ehosctl.RunnerMock, :foreground, fn _age, ["-p", "-o", out, pipe], [] ->
        File.write!(out, File.read!(pipe))
        0
      end)

      {0, _stdout, ""} = kit(["--force"])
      packed = File.read!(file)
      File.write!(file, "age-encryption.org/v1\n-> scrypt abc 18\n")

      stub(Ehosctl.RunnerMock, :foreground, fn _age, ["-d", "-o", pipe, _file], [] ->
        File.write!(pipe, packed)
        0
      end)

      stub_home(Path.join(dir, "receiver"))
      {0, stdout, ""} = ehosctl(["server", "import", file], [])

      assert stdout =~
               "The file holds OpenBao's key, the key of second factors and the pseudonym key of " <>
                 "the role ei. If the server is lost"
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

  defp sha256(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  @secrets ["ehos-openbao-seal", "ehos-governance-second-factor-key", "ehos-ei-pseudonym-key"]

  # The disk does the rename, and answers `answer`.
  defp expect_renamed(answer) do
    expect(Ehosctl.FileSystemMock, :rename, fn source, target ->
      :ok = Ehosctl.FileSystemImpl.rename(source, target)
      answer
    end)
  end

  # The disk goes away. A link to itself stands for a file on it, which root cannot open either.
  defp lose(name) do
    File.rm!(name)
    File.ln_s!(name, name)
    {:error, :eio}
  end

  # The cluster in a rotation of OpenBao's key, with no role `ei`. `answers` replaces what Helm gives
  # for `:values`, and what kubectl prints for a Secret, or when it writes the `:record`, whose fields
  # the test gets.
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
        kubectl(Enum.find(@secrets, &(&1 in args)), args, answers, test)
    end)
  end

  defp kubectl(nil, args, answers, test) do
    if "get" in args,
      do: Map.get(answers, "ehos-recovery-kit", {"", 0}),
      else: recorded(args, answers, test)
  end

  defp kubectl("ehos-openbao-seal" = name, _args, answers, _test),
    do: Map.get(answers, name, secret(%{"current" => @openbao_key, "previous" => @previous_key}))

  defp kubectl("ehos-ei-pseudonym-key" = name, _args, answers, _test),
    do: Map.get(answers, name, {"", 0})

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
