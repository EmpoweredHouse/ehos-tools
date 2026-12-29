defmodule Ehosctl.ServerExportAgeTest do
  # `ehosctl server export`, `recovery-kit`, `import` and `restore-keys` with the age that `EhosPlatform.Tools`
  # pins, which `.tool-versions` installs: what a mock of it cannot show, that age reads and writes
  # a named pipe, and that the command ends when age stops. Every other case is
  # `Ehosctl.ServerExportTest`'s, `Ehosctl.ServerRecoveryKitTest`'s and
  # `Ehosctl.ServerRestoreKeysTest`'s. Not async:
  # capture_io(:stderr) captures stderr for every process.
  use Ehosctl.Case, async: false

  import Bitwise

  @moduletag :tmp_dir

  @passphrase "correct horse battery staple"
  @files %{
    "installation.json" => ~s({"provider":"gcp"}),
    "release/release.json" => "{}",
    "server.tfvars.json" => ~s({"region":"europe-central2"}),
    "terraform.tfstate" => "the state"
  }

  # The keys of the cluster: bytes that are no text, and the text that the chart makes.
  @openbao_key <<0, 255, 10, 13>> <> :binary.copy(<<200>>, 28)
  @second_factor_key Base.encode64(:binary.copy(<<9>>, 32))
  @pseudonym_key Base.encode64(:binary.copy(<<11>>, 32))
  # The key of second factors, and the pseudonym key, of the same installation made again.
  @other_key Base.encode64(:binary.copy(<<8>>, 32))

  setup %{tmp_dir: dir} do
    giver = Path.join(dir, "giver")
    receiver = Path.join(dir, "receiver")
    installation = Path.join(giver, ".ehos/office")
    File.mkdir_p!(receiver)

    for {path, contents} <- @files do
      file = Path.join(installation, path)
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, contents)
    end

    File.write!(Path.join(installation, "kubeconfig"), "the kubeconfig")

    # More than a pipe's buffer takes, and nothing that gzip makes smaller.
    provider = :crypto.strong_rand_bytes(300_000)
    File.write!(Path.join(installation, "release/module"), provider)

    age = pinned_age()
    stub_home(giver)
    stub_now(~U[2026-12-27 10:00:00Z])
    stub_env(%{"EHOS_STATE_PASSPHRASE" => "the passphrase of the state", "NO_COLOR" => "1"})
    stub(Ehosctl.TerminalMock, :output_terminal?, fn -> true end)
    stub(Ehosctl.ServerStateMock, :check, fn "office", _parsed, _opts -> :ok end)

    stub(Ehosctl.OSMock, :find_executable, fn
      "mise" -> "/mise"
      "mkfifo" -> System.find_executable("mkfifo")
      _other -> nil
    end)

    test = self()

    stub(Ehosctl.RunnerMock, :run, fn
      "/mise", ["which", "age" | _tool], _opts ->
        {age <> "\n", 0}

      ^age, args, [] ->
        send(test, {:age, paths(args)})
        Ehosctl.RunnerImpl.run(age, args, [])

      program, args, [] ->
        Ehosctl.RunnerImpl.run(program, args, [])
    end)

    %{
      giver: giver,
      receiver: receiver,
      age: age,
      dir: dir,
      sealed: Path.join(dir, "office.age"),
      files: Map.put(@files, "release/module", provider)
    }
  end

  test "the age of .tool-versions is the one ehosctl runs" do
    pinned = "\nage #{EhosPlatform.Tools.age().version}\n"
    assert File.read!(Path.expand("../../.tool-versions", __DIR__)) =~ pinned
  end

  test "a copy for a key opens with that key, and age is given no file with the plain copy",
       %{receiver: receiver, age: age, sealed: file, files: files} do
    key = ssh_key(receiver, "anna")
    mock_terminal(age, [])

    assert {0, _stdout, ""} = export(["--to", key <> ".pub", "--output", file])
    assert_only_pipe()

    stub_home(receiver)
    assert {0, _stdout, ""} = ehosctl(["server", "import", file, "--ssh-key", key], [])
    assert_only_pipe()
    assert imported(receiver) == files
  end

  test "a copy for a key does not open with another", %{
    receiver: receiver,
    age: age,
    sealed: file
  } do
    {0, _stdout, ""} = export(["--to", ssh_key(receiver, "anna") <> ".pub", "--output", file])
    mock_terminal(age, [])
    stub_home(receiver)

    {code, "", stderr} =
      ehosctl(["server", "import", file, "--ssh-key", ssh_key(receiver, "jan")], [])

    assert code == Ehosctl.Output.code(:failed)

    assert stderr =~
             "age stopped with status 1: no key opened the file. ehosctl imported nothing."

    refute File.exists?(Path.join(receiver, ".ehos"))
  end

  test "a copy with a passphrase opens with it, and a wrong one ends the import", %{
    receiver: receiver,
    age: age,
    sealed: file,
    files: files
  } do
    mock_terminal(age, [@passphrase, @passphrase])
    assert {0, _stdout, ""} = export(["--passphrase", "--output", file])
    assert_only_pipe()
    stub_home(receiver)

    mock_terminal(age, ["another passphrase"])
    {code, "", stderr} = ehosctl(["server", "import", file], [])
    assert code == Ehosctl.Output.code(:failed)
    assert stderr =~ "age stopped with status 1: the file did not open."
    refute File.exists?(Path.join(receiver, ".ehos"))

    mock_terminal(age, [@passphrase])
    assert {0, _stdout, ""} = ehosctl(["server", "import", file], [])
    assert imported(receiver) == files
  end

  test "Ctrl-C at age's question ends the export, and writes nothing", %{age: age, sealed: file} do
    mock_terminal(age, [:interrupt])
    {code, "", stderr} = export(["--passphrase", "--output", file])

    assert code == Ehosctl.Output.code(:failed)
    assert stderr =~ ~r/age stopped with status \d+\. ehosctl wrote nothing\./
    refute File.exists?(file)
  end

  # Written by the code of ehosctl 0.75.0, which gave age a file, and age 1.3.2, with the
  # passphrase of this test. The values in it are invented.
  test "a copy that ehosctl 0.75.0 wrote opens", %{receiver: receiver, age: age} do
    stub_home(receiver)
    mock_terminal(age, [@passphrase])
    file = Path.expand("../fixtures/server_export/office-0.75.0.age", __DIR__)

    assert {0, _stdout, ""} = ehosctl(["server", "import", file], [])
    assert imported(receiver) == @files
  end

  test "a recovery kit opens to the exact keys of the cluster, and no path that age or kubectl is given is a file that holds one",
       %{giver: giver, receiver: receiver, age: age, sealed: file, files: files, dir: dir} do
    mock_cluster()
    mock_terminal(age, [@passphrase, @passphrase])

    assert {0, stdout, ""} = kit(["--output", file])
    assert_only_pipe()
    assert_no_key(stdout)

    # What kubectl was given: the names of Secrets, each key's before and after age, and the record,
    # a file with hashes.
    for _read <- [:seal, :second_factor, :pseudonym, :seal, :second_factor, :pseudonym, :record],
        do: assert_received({:kubectl, _secret, []})

    assert_received {:kubectl, _apply, [record]}
    assert_no_key(record)
    refute_received {:kubectl, _args, _files}

    # No file that the command left holds a key either, but the encrypted one.
    for path <- Path.wildcard(Path.join(giver, "**"), match_dot: true),
        File.regular?(path),
        do: assert_no_key(File.read!(path))

    assert_no_key(File.read!(file))

    packed = opened(age, file, dir)
    {:ok, manifest, _entries, keys} = Ehosctl.InstallationCopy.unpack_kit(packed)

    assert Enum.map(keys, &{&1.name, &1.id, &1.bytes}) == [
             {"openbao-current", "ehos-1", @openbao_key},
             {"second-factor", nil, @second_factor_key},
             {"ei-pseudonym", nil, @pseudonym_key}
           ]

    assert manifest["format"] == 3
    assert_no_key(JSON.encode!(manifest))

    # Its import writes the installation, and no key.
    stub_home(receiver)
    mock_terminal(age, [@passphrase])
    assert {0, stdout, ""} = ehosctl(["server", "import", file], [])
    assert_only_pipe()
    assert stdout =~ "Keep the file #{file}. It is a recovery kit"
    refute stdout =~ "rm "
    assert imported(receiver) == files

    for path <- Path.wildcard(Path.join(receiver, "**"), match_dot: true),
        File.regular?(path),
        do: assert_no_key(File.read!(path))
  end

  test "a recovery kit does not open with a wrong passphrase, and stays", %{
    receiver: receiver,
    age: age,
    sealed: file
  } do
    mock_cluster()
    mock_terminal(age, [@passphrase, @passphrase])
    {0, _stdout, ""} = kit(["--output", file])
    stub_home(receiver)
    mock_terminal(age, ["another passphrase"])

    {code, "", stderr} = ehosctl(["server", "import", file], [])
    assert code == Ehosctl.Output.code(:failed)

    assert stderr =~
             "age stopped with status 1: the file did not open. Check the passphrase with the person " <>
               "who sent it. ehosctl imported nothing."

    refute File.exists?(Path.join(receiver, ".ehos"))
    assert File.exists?(file)
  end

  test "Ctrl-C at age's question ends the recovery kit, and records nothing", %{
    age: age,
    sealed: file
  } do
    mock_cluster()
    mock_terminal(age, [:interrupt])
    {code, "", stderr} = kit(["--output", file])

    assert code == Ehosctl.Output.code(:failed)
    assert stderr =~ ~r/age stopped with status \d+\. ehosctl wrote nothing\./
    refute File.exists?(file)
    refute_received {:kubectl, _apply, [_record]}
  end

  test "restore-keys puts the exact keys of a kit back, and a wrong passphrase changes nothing",
       %{giver: giver, age: age, sealed: file} do
    mock_cluster()
    mock_terminal(age, [@passphrase, @passphrase])
    {0, _stdout, ""} = kit(["--output", file])
    assert_only_pipe()

    cluster = mock_cluster_made_again()
    before = Ehosctl.FakeKeyCluster.secrets(cluster)

    mock_terminal(age, ["another passphrase"])
    {code, "", stderr} = restore_keys(file)
    assert code == Ehosctl.Output.code(:failed)
    assert stderr =~ "age stopped with status 1: the file did not open. Check the passphrase."
    assert_only_pipe()
    assert Ehosctl.FakeKeyCluster.secrets(cluster) == before

    # T-67: a person puts the pseudonym key back, which the command names.
    mock_terminal(age, [@passphrase])
    assert {^code, "", stderr} = restore_keys(file)

    assert stderr =~
             "ehos-system/ehos-ei-pseudonym-key does not hold the pseudonym key of the kit."

    assert_only_pipe()
    assert_no_key(stderr)

    assert %{
             "ehos-openbao-seal" => %{"current" => @openbao_key},
             "ehos-governance-second-factor-key" => %{"second-factor-key" => @second_factor_key},
             "ehos-ei-pseudonym-key" => %{"key" => @other_key}
           } = Ehosctl.FakeKeyCluster.secrets(cluster)

    Ehosctl.FakeKeyCluster.put(cluster, "ehos-ei-pseudonym-key", %{"key" => @pseudonym_key})
    mock_terminal(age, [@passphrase])
    assert {0, stdout, stderr} = restore_keys(file)
    assert stdout =~ "office has the keys of the recovery kit already."
    assert_only_pipe()
    assert_no_key(stdout <> stderr)

    # Each path that kubectl was given, but for the kubeconfig, was a pipe.
    kubeconfig = Path.join(giver, ".ehos/office/kubeconfig")

    for {_program, args, files} <- Ehosctl.FakeKeyCluster.calls(cluster) do
      assert_no_key(Enum.join(args, " "))
      for {path, type} <- files, path != kubeconfig, do: assert(type == :other)
    end

    for path <- Path.wildcard(Path.join(giver, "**"), match_dot: true),
        File.regular?(path),
        do: assert_no_key(File.read!(path))
  end

  # Written by the code of ehosctl 0.77.0, the first release with recovery kits, and age 1.3.2, with
  # the passphrase of this test. The files and the keys in it are this test's, and are invented.
  test "a recovery kit that ehosctl 0.77.0 wrote opens, and restore-keys puts its keys back", %{
    giver: giver,
    receiver: receiver,
    age: age
  } do
    file = Path.expand("../fixtures/server_export/office-kit-0.77.0.age", __DIR__)
    stub_home(receiver)
    mock_terminal(age, [@passphrase])
    assert {0, stdout, ""} = ehosctl(["server", "import", file], [])

    assert stdout =~
             "The file holds OpenBao's key and the key of second factors, and no pseudonym key of " <>
               "the role ei."

    assert imported(receiver) == @files

    stub_home(giver)
    cluster = mock_cluster_made_again()
    mock_terminal(age, [@passphrase])
    assert {0, stdout, _stderr} = restore_keys(file)
    assert stdout =~ "The kit holds no pseudonym key of the role ei."

    assert %{
             "ehos-openbao-seal" => %{"current" => @openbao_key},
             "ehos-governance-second-factor-key" => %{"second-factor-key" => @second_factor_key},
             "ehos-ei-pseudonym-key" => %{"key" => @other_key}
           } = Ehosctl.FakeKeyCluster.secrets(cluster)
  end

  # The cluster of the same installation, made again: it has keys of its own, and the data that a
  # person restored there needs the keys of the kit. The person answers each question with yes.
  defp mock_cluster_made_again do
    cluster =
      Ehosctl.FakeKeyCluster.start(%{
        secrets: %{
          "ehos-openbao-seal" => %{"current" => :binary.copy(<<1>>, 32)},
          "ehos-governance-second-factor-key" => %{"second-factor-key" => @other_key},
          "ehos-ei-pseudonym-key" => %{"key" => @other_key}
        },
        data_key: @openbao_key,
        openbao: %{key: :binary.copy(<<1>>, 32), running?: true},
        governance: %{key: @other_key, running?: true},
        check:
          &{"second_factor_key: #{if &1 == @second_factor_key, do: "right", else: "wrong"}\n", 0}
      })

    stub(Ehosctl.CommandRunnerMock, :run, &Ehosctl.FakeKeyCluster.run(cluster, &1, &2))

    stub(Ehosctl.CommandRunnerMock, :run_bounded, fn program, args, _timeout ->
      Ehosctl.FakeKeyCluster.run(cluster, program, args)
    end)

    stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
    stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)
    stub(Ehosctl.TerminalMock, :gets, fn "" -> "y\n" end)
    stub_virtual_clock()
    Ehosctl.FakeLease.stub()
    cluster
  end

  defp restore_keys(file) do
    ehosctl(["server", "restore-keys", file, "--installation", "office"],
      runner: Ehosctl.CommandRunnerMock
    )
  end

  defp kit(args) do
    ehosctl(["server", "recovery-kit", "--installation", "office" | args],
      runner: Ehosctl.CommandRunnerMock
    )
  end

  # The cluster of `office`, which keeps each key in the chart's Secrets, and says to the test what
  # kubectl was given: its arguments, and the contents of each file among them.
  defp mock_cluster do
    test = self()

    stub(Ehosctl.CommandRunnerMock, :run_bounded, fn
      "helm", ["history" | _args], _limit ->
        {~s([{"revision":1,"status":"deployed","updated":"","description":""}]), 0}

      "helm", ["get", "values" | _args], _limit ->
        {~s({"secrets":{"seal":{"currentKeyId":"ehos-1"}},"ei":{"enabled":true,"pseudonymKey":{"existingSecret":""}}}),
         0}
    end)

    stub(Ehosctl.CommandRunnerMock, :run, fn
      "kubectl", args ->
        kubeconfig = Enum.at(args, Enum.find_index(args, &(&1 == "--kubeconfig")) + 1)
        files = for path <- args, path != kubeconfig, File.regular?(path), do: File.read!(path)
        send(test, {:kubectl, args, files})
        kubectl(args)
    end)
  end

  defp kubectl(args) do
    cond do
      "ehos-openbao-seal" in args ->
        secret("current", @openbao_key)

      "ehos-governance-second-factor-key" in args ->
        secret("second-factor-key", @second_factor_key)

      "ehos-ei-pseudonym-key" in args ->
        secret("key", @pseudonym_key)

      "get" in args ->
        {"", 0}

      "create" in args ->
        {"secret/ehos-recovery-kit created\n", 0}
    end
  end

  defp secret(field, bytes),
    do: {JSON.encode!(%{"kind" => "Secret", "data" => %{field => Base.encode64(bytes)}}), 0}

  defp assert_no_key(text) do
    for key <- [@openbao_key, @second_factor_key, @pseudonym_key],
        shape <- [key, Base.encode64(key)],
        do: assert(:binary.match(text, shape) == :nomatch)
  end

  # What the file holds, opened by age itself, with no code of ehosctl's.
  defp opened(age, file, dir) do
    plain = Path.join(dir, "opened.tgz")
    mock_terminal(age, [@passphrase])
    0 = Ehosctl.RunnerMock.foreground(age, ["-d", "-o", plain, file], [])
    assert_received {:age, _paths}
    File.read!(plain)
  end

  defp export(args), do: ehosctl(["server", "export", "--installation", "office" | args], [])

  # The pinned age, wherever it is on the PATH: another version can come before it there.
  defp pinned_age do
    version = EhosPlatform.Tools.age().version

    System.get_env("PATH")
    |> String.split(":")
    |> Enum.map(&Path.join(&1, "age"))
    |> Enum.filter(&File.regular?/1)
    |> Enum.find(&(version(&1) == version)) ||
      flunk("No age #{version} is on the PATH. Run `mise install` in packages/ehosctl.")
  end

  # `v1.3.2` from age's own release, `1.3.2` from some packages. A shim of mise's with no version
  # to run fails.
  defp version(age) do
    case System.cmd(age, ["--version"], stderr_to_stdout: true) do
      {output, 0} -> output |> String.trim() |> String.trim_leading("v")
      {_output, _status} -> nil
    end
  end

  defp ssh_key(dir, name) do
    key = Path.join(dir, name)
    {_output, 0} = System.cmd("ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", key])
    key
  end

  # The person's terminal, in which `Ehosctl.RunnerImpl.foreground/3` runs age: `answers` are typed,
  # each at a question of age's, and `:interrupt` is Ctrl-C.
  defp mock_terminal(age, answers) do
    test = self()

    stub(Ehosctl.RunnerMock, :foreground, fn ^age, args, [] ->
      send(test, {:age, paths(args)})

      port =
        Port.open({:spawn_executable, "/usr/bin/script"}, [
          :binary,
          :exit_status,
          :stderr_to_stdout,
          args: script(:os.type(), [age | args])
        ])

      typed(port, answers, "")
    end)
  end

  defp script({:unix, :darwin}, command), do: ["-q", "/dev/null" | command]

  defp script({:unix, _linux}, command),
    do: ["-q", "-e", "-c", Enum.map_join(command, " ", &EhosPlatform.Shell.word/1), "/dev/null"]

  defp typed(port, answers, output) do
    receive do
      {^port, {:data, data}} -> answered(port, answers, output <> data)
      {^port, {:exit_status, status}} -> status
    after
      30_000 -> flunk("age did not end: #{inspect(output)}")
    end
  end

  defp answered(port, [answer | answers] = waiting, output) do
    if output =~ ~r/passphrase[^:\n]*: ?/i do
      Port.command(port, keys(answer))
      typed(port, answers, "")
    else
      typed(port, waiting, output)
    end
  end

  defp answered(port, [], output), do: typed(port, [], output)

  defp keys(:interrupt), do: <<3>>
  defp keys(passphrase), do: passphrase <> "\r"

  # What each path that age was given is, at the time it was given: its type, its mode, and whether
  # the plain copy can be read from it.
  defp paths(args) do
    for path <- args, String.starts_with?(path, "/"), {:ok, stat} <- [File.lstat(path)] do
      {path, stat.type, stat.mode &&& 0o777, stat.type == :regular and plain_copy?(path)}
    end
  end

  defp plain_copy?(path) do
    contents = File.read!(path)
    match?(<<0x1F, 0x8B, _rest::binary>>, contents) or contents =~ "ehos-export.json"
  end

  defp assert_only_pipe do
    assert_received {:age, paths}
    assert [{pipe, :other, 0o600, false}] = Enum.filter(paths, &(elem(&1, 1) != :regular))
    refute Enum.any?(paths, &elem(&1, 3))
    refute File.exists?(Path.dirname(pipe))
  end

  # The files of the installation on the receiver's computer, but for the marks import writes in
  # its record.
  defp imported(receiver) do
    dir = Path.join(receiver, ".ehos/office")

    for file <- Path.wildcard(Path.join(dir, "**")), File.regular?(file), into: %{} do
      {Path.relative_to(file, dir), unmarked(Path.basename(file), File.read!(file))}
    end
  end

  defp unmarked("installation.json", contents),
    do: contents |> JSON.decode!() |> Map.take(["provider"]) |> JSON.encode!()

  defp unmarked(_name, contents), do: contents
end
