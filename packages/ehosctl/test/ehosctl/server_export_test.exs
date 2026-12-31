defmodule Ehosctl.ServerExportTest do
  # `ehosctl server export` and `import` (T-45): one installation administrator writes a copy of
  # an installation, another puts it on their computer. No test here runs age, as
  # `Ehosctl.ServerExportAgeTest` does: the mock of the runner stands in for it, and copies the
  # file as it would encrypt or open it. Not async:
  # capture_io(:stderr) captures stderr for every process.
  use Ehosctl.Case, async: false

  import Bitwise

  alias EhosPlatform.Server.AuthorizedKeys

  doctest Ehosctl.InstallationCopy

  @moduletag :tmp_dir

  @passphrase "correct horse battery staple"
  @now ~U[2026-12-03 10:00:00Z]

  # What the exporter's own computer recorded of them: who they are on the server, and their key.
  @exporters_place %{
    "provider" => "gcp",
    "administrator" => "jan",
    "administrator_id" => "u-jan",
    "administrator_key" => "SHA256:jan",
    "ssh_key" => "~/.ssh/ehos_oci"
  }

  setup %{tmp_dir: dir} do
    giver = Path.join(dir, "giver")
    receiver = Path.join(dir, "receiver")
    File.mkdir_p!(giver)
    File.mkdir_p!(receiver)
    age = Path.join(dir, "age")
    File.write!(age, "")

    stub_home(giver)
    stub_now(@now)
    stub_env(%{"EHOS_STATE_PASSPHRASE" => @passphrase, "NO_COLOR" => "1"})
    # age shows a passphrase that it makes on the terminal.
    stub(Ehosctl.TerminalMock, :output_terminal?, fn -> true end)
    cwd = File.cwd!()
    File.cd!(giver)
    on_exit(fn -> File.cd!(cwd) end)

    Hammox.stub(Ehosctl.OSMock, :find_executable, fn
      "mise" -> "/mise"
      "mkfifo" -> System.find_executable("mkfifo")
      _other -> nil
    end)

    %{giver: giver, receiver: receiver, age: age, dir: dir}
  end

  describe "server export" do
    test "writes the copy, with the state and the SSH entries, encrypted to the person's key, readable by its owner alone",
         %{
           giver: giver,
           age: age
         } do
      installation(giver)
      {line, key} = public_key()
      File.write!(Path.join(giver, "anna.pub"), line)
      mock_check()
      mock_age_found(age)

      Hammox.expect(Ehosctl.RunnerMock, :run, fn ^age, ["-R", recipients, "-o", out, tar], [] ->
        assert File.read!(recipients) == "ssh-ed25519 #{elem(key, 1)}\n"
        File.cp!(tar, out)
        {"", 0}
      end)

      assert ehosctl(~w(server export --installation office --to anna.pub), []) ==
               {0,
                """
                ✓ ehosctl wrote a copy of the installation office.
                  File        ehos-office-2026-12-03.age
                  Opened by   #{AuthorizedKeys.fingerprint(key)} (ssh-ed25519)

                ! The file holds the state passphrase.
                  Anyone who opens it can change or remove the server. Only the private key of each person given to --to opens it. If one of those keys leaks, the file opens for whoever has it. Remove the file from this computer, and from the channel that it went by, when they have imported it.

                The person imports it on their computer:
                  ehosctl server import ehos-office-2026-12-03.age

                You keep the state: run `ehosctl server up` and `ehosctl server down` here. The copy is current until the next up. After each up, export the installation again.
                """, ""}

      file = Path.join(giver, "ehos-office-2026-12-03.age")
      assert (File.stat!(file).mode &&& 0o777) == 0o600
      refute File.exists?(file <> ".part")

      {:ok, manifest, entries} = Ehosctl.InstallationCopy.unpack(File.read!(file))

      assert manifest == %{
               "format" => 1,
               "installation" => "office",
               "state_passphrase" => @passphrase,
               "exported_at" => "2026-12-03T10:00:00Z",
               "exported_by" => "jan",
               "owner" => false,
               "ehosctl" => Ehosctl.version()
             }

      assert Enum.map(entries, &elem(&1, 0)) |> Enum.sort() ==
               [
                 "installation.json",
                 "release/release.json",
                 "server.tfvars.json",
                 "ssh_from.json",
                 "terraform.tfstate"
               ]
    end

    test "with --hand-over, gives the state to the person and marks this folder as handed over",
         %{giver: giver, age: age} do
      dir = installation(giver)
      {line, key} = public_key()
      mock_check()
      mock_age_found(age)

      Hammox.expect(Ehosctl.RunnerMock, :run, fn ^age, ["-R", _recipients, "-o", out, tar], [] ->
        File.cp!(tar, out)
        {"", 0}
      end)

      {0, stdout, ""} =
        ehosctl(["server", "export", "--installation", "office", "--to", line, "--hand-over"], [])

      assert stdout =~
               "✓ ehosctl wrote the installation office for the person who takes it over.\n"

      assert stdout =~
               "\n\nThe person who imports the file owns the state. `ehosctl server up` and " <>
                 "`ehosctl server down` refuse on this computer.\n"

      {:ok, manifest, _entries} =
        Ehosctl.InstallationCopy.unpack(
          File.read!(Path.join(giver, "ehos-office-2026-12-03.age"))
        )

      assert manifest["owner"] == true

      assert JSON.decode!(File.read!(Path.join(dir, "installation.json"))) == %{
               "provider" => "gcp",
               "administrator" => "jan",
               "handed_over" => %{
                 "at" => "2026-12-03T10:00:00Z",
                 "to" => [AuthorizedKeys.fingerprint(key)]
               }
             }

      # Only the owner hands it over again.
      {2, "", stderr} =
        ehosctl(
          ~w(server export --installation office --passphrase --hand-over --output again.age),
          []
        )

      assert stderr =~ "You handed the installation office over already."
      refute File.exists?(Path.join(giver, "again.age"))
    end

    # T-47: `up`, `down` and `adopt` take the same lock, and refuse while the export holds it.
    test "with --hand-over, holds the installation's lock until it has marked the folder", %{
      giver: giver,
      age: age
    } do
      dir = installation(giver)
      home = Path.join(giver, ".ehos")
      mock_check()
      mock_age_found(age)

      Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, ["-p", "-o", out, tar], [] ->
        File.cp!(tar, out)
        send(self(), {:while_age, Ehosctl.Server.with_lock(home, "office", fn -> :ran end)})
        0
      end)

      {0, _stdout, ""} =
        ehosctl(
          ~w(server export --installation office --passphrase --hand-over --output office.age),
          []
        )

      assert_received {:while_age, {:error, :failed, busy}}

      assert busy ==
               "Another ehosctl command runs for the installation office: server up, down, " <>
                 "adopt, allow, admin remove, tunnel, import, recovery-kit, restore-keys or export --hand-over. When it has " <>
                 "finished, run this command again. " <>
                 "If no other ehosctl runs, remove #{home}/office.lock and " <>
                 "#{home}/office.lock.break."

      assert %{"handed_over" => _} = JSON.decode!(File.read!(Path.join(dir, "installation.json")))
      refute File.exists?(Path.join(home, "office.lock"))
      assert Ehosctl.Server.with_lock(home, "office", fn -> :ran end) == :ran
    end

    test "without --hand-over, holds no lock: a copy gives the state away to nobody", %{
      giver: giver,
      age: age
    } do
      installation(giver)
      home = Path.join(giver, ".ehos")
      mock_check()
      mock_age_found(age)

      Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, ["-p", "-o", out, tar], [] ->
        File.cp!(tar, out)
        send(self(), {:while_age, Ehosctl.Server.with_lock(home, "office", fn -> :ran end)})
        0
      end)

      {0, _stdout, ""} =
        ehosctl(~w(server export --installation office --passphrase --output office.age), [])

      assert_received {:while_age, :ran}
    end

    test "with --hand-over, writes nothing and marks nothing when the state changed meanwhile",
         %{giver: giver, age: age} do
      dir = installation(giver)
      # The file that --force would replace stays as it was.
      File.write!(Path.join(giver, "office.age"), "an earlier copy")
      mock_check()
      mock_age_found(age)

      # An `up` writes the state while age waits for the passphrase.
      Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, ["-p", "-o", out, tar], [] ->
        File.cp!(tar, out)
        File.write!(Path.join(dir, "terraform.tfstate"), "state after an up")
        0
      end)

      {code, "", stderr} =
        ehosctl(
          ~w(server export --installation office --passphrase --hand-over --output office.age
             --force),
          []
        )

      assert code == Ehosctl.Output.code(:failed)

      assert stderr =~
               "The state of the installation office changed while ehosctl made the copy. " <>
                 "ehosctl wrote nothing, and did not hand the installation over."

      assert File.read!(Path.join(giver, "office.age")) == "an earlier copy"
      assert File.ls!(giver) |> Enum.filter(&String.contains?(&1, "office.age")) == ["office.age"]

      assert JSON.decode!(File.read!(Path.join(dir, "installation.json"))) == %{
               "provider" => "gcp",
               "administrator" => "jan"
             }
    end

    test "with --hand-over, writes nothing when OpenTofu starts to change the state meanwhile",
         %{giver: giver, age: age} do
      dir = installation(giver)
      mock_check()
      mock_age_found(age)

      # An `up` starts to apply while age waits for the passphrase.
      Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, ["-p", "-o", out, tar], [] ->
        File.cp!(tar, out)
        File.write!(Path.join(dir, ".terraform.tfstate.lock.info"), "{}")
        0
      end)

      {code, "", stderr} =
        ehosctl(
          ~w(server export --installation office --passphrase --hand-over --output office.age),
          []
        )

      assert code == Ehosctl.Output.code(:failed)

      assert stderr == applying(dir)

      assert File.ls!(giver) |> Enum.filter(&String.contains?(&1, "office.age")) == []
      refute JSON.decode!(File.read!(Path.join(dir, "installation.json")))["handed_over"]
    end

    test "with --hand-over, gives every step while OpenTofu changes the state, whatever the home",
         %{tmp_dir: tmp} do
      home = Path.join(tmp, "gi\u200Dver")
      File.mkdir_p!(home)
      stub_home(home)
      File.cd!(home)
      dir = installation(home)
      File.write!(Path.join(dir, ".terraform.tfstate.lock.info"), "{}")

      {code, "", stderr} =
        ehosctl(
          ~w(server export --installation office --passphrase --hand-over --output office.age),
          []
        )

      assert code == Ehosctl.Output.code(:failed)

      assert stderr == applying(dir)
    end

    test "with --hand-over, refuses while OpenTofu changes the state, before anything runs",
         %{giver: giver} do
      dir = installation(giver)
      File.write!(Path.join(dir, ".terraform.tfstate.lock.info"), "{}")

      {code, "", stderr} =
        ehosctl(
          ~w(server export --installation office --passphrase --hand-over --output office.age),
          []
        )

      assert code == Ehosctl.Output.code(:failed)

      assert stderr == applying(dir)

      refute File.exists?(Path.join(giver, "office.age"))
      refute JSON.decode!(File.read!(Path.join(dir, "installation.json")))["handed_over"]
    end

    test "from a copy, says that its owner runs up and down", %{giver: giver, age: age} do
      dir = installation(giver)
      File.write!(Path.join(dir, "installation.json"), ~s({"provider":"gcp","owner":false}))
      mock_check()
      mock_age_found(age)

      Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, ["-p", "-o", out, tar], [] ->
        File.cp!(tar, out)
        0
      end)

      {0, stdout, ""} = ehosctl(~w(server export --installation office --passphrase), [])

      assert stdout =~
               "\n\nThis computer does not own the state: its owner runs `ehosctl server up` " <>
                 "and `ehosctl server down`. The copy is current until their next up.\n"

      refute stdout =~ "You keep the state"
    end

    test "refuses --hand-over from a copy", %{giver: giver} do
      dir = installation(giver)
      File.write!(Path.join(dir, "installation.json"), ~s({"provider":"gcp","owner":false}))

      {2, "", stderr} =
        ehosctl(~w(server export --installation office --passphrase --hand-over), [])

      assert stderr =~
               "This computer holds a copy of the installation office, and another installation " <>
                 "administrator owns its state. Only they hand it over."
    end

    test "lets age ask for a passphrase at the terminal, on the standard output without --json, and writes where --output says",
         %{
           giver: giver,
           age: age
         } do
      installation(giver)
      mock_check()
      mock_age_found(age)

      Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, ["-p", "-o", out, tar], [] ->
        File.cp!(tar, out)
        0
      end)

      {0, stdout, ""} =
        ehosctl(~w(server export --installation office --passphrase --output office.age), [])

      assert stdout =~
               "  File        office.age\n  Opened by   The passphrase that you gave age\n"

      assert stdout =~
               "! The file holds the state passphrase.\n" <>
                 "  Anyone who opens it can change or remove the server. Send it only to the " <>
                 "person, and remove it when they have imported it. Tell the passphrase by " <>
                 "another channel than the file, such as a call or a password manager.\n"

      assert File.exists?(Path.join(giver, "office.age"))
    end

    test "says its installation at a terminal, and not under --json", %{giver: giver, age: age} do
      installation(giver)
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)

      for function <- [:foreground, :foreground_on_stderr] do
        mock_check()
        mock_age_found(age)
        mock_encrypted(function, age)
      end

      {0, _stdout, "Installation: office, from --installation\n\n"} =
        ehosctl(~w(server export --installation office --passphrase --output a.age), [])

      {0, _json, ""} =
        ehosctl(~w(server export --installation office --passphrase --output b.age --json), [])
    end

    test "with --passphrase and --json, keeps age's terminal out of the JSON", %{
      giver: giver,
      age: age
    } do
      dir = installation(giver)
      stub(Ehosctl.TerminalMock, :output_terminal?, fn -> false end)
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)
      mock_check()
      mock_age_found(age)
      mock_encrypted(:foreground_on_stderr, age)
      Hammox.expect(Ehosctl.RunnerMock, :foreground, 0, fn _age, _args, _env -> 0 end)

      {0, stdout, ""} =
        ehosctl(
          ~w(server export --installation office --passphrase --hand-over --output office.age
             --json),
          []
        )

      assert JSON.decode!(stdout) == %{
               "installation" => "office",
               "file" => "office.age",
               "hand_over" => true,
               "opened_by" => "passphrase"
             }

      assert JSON.decode!(File.read!(Path.join(dir, "installation.json")))["handed_over"]["to"] ==
               []
    end

    test "with --passphrase, refuses where the passphrase that age makes would go to a file", %{
      giver: giver
    } do
      installation(giver)

      for {output?, error?, args, stream} <- [
            {false, true, [], "output"},
            {true, false, ["--json"], "standard error"}
          ] do
        stub(Ehosctl.TerminalMock, :output_terminal?, fn -> output? end)
        stub(Ehosctl.TerminalMock, :error_terminal?, fn -> error? end)

        {2, "", stderr} =
          ehosctl(~w(server export --installation office --passphrase) ++ args, [])

        assert stderr =~
                 "age asks for a passphrase, and can print one, so `ehosctl server export " <>
                   "--passphrase` runs only at a terminal. Do not redirect its #{stream}. " <>
                   "ehosctl wrote nothing. With --to in place of --passphrase, the command " <>
                   "needs no terminal."

        assert Path.wildcard(Path.join(giver, "*.age")) == []
      end
    end

    test "with --to, needs no terminal, with --json or without", %{giver: giver, age: age} do
      installation(giver)
      {line, key} = public_key()
      stub(Ehosctl.TerminalMock, :output_terminal?, fn -> false end)

      for args <- [[], ["--force", "--json"]] do
        mock_check()
        mock_age_found(age)

        Hammox.expect(Ehosctl.RunnerMock, :run, fn ^age, ["-R", _keys, "-o", out, tar], [] ->
          File.cp!(tar, out)
          {"", 0}
        end)

        {0, stdout, ""} =
          ehosctl(
            ["server", "export", "--installation", "office", "--to", line] ++
              ["--output", "office.age" | args],
            []
          )

        assert stdout =~ AuthorizedKeys.fingerprint(key)
      end
    end

    test "does not write over a file, unless --force", %{giver: giver, age: age} do
      installation(giver)
      File.write!(Path.join(giver, "office.age"), "mine")

      {code, "", stderr} =
        ehosctl(~w(server export --installation office --passphrase --output office.age), [])

      assert code == Ehosctl.Output.code(:invalid)
      assert stderr =~ "office.age is there. ehosctl wrote nothing."
      assert File.read!(Path.join(giver, "office.age")) == "mine"

      mock_check()
      mock_age_found(age)

      Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, ["-p", "-o", out, tar], [] ->
        File.cp!(tar, out)
        0
      end)

      {0, _stdout, ""} =
        ehosctl(
          ~w(server export --installation office --passphrase --output office.age --force),
          []
        )

      assert File.read!(Path.join(giver, "office.age")) != "mine"
    end

    test "writes over no file that comes while it encrypts, and removes no other file", %{
      giver: giver,
      age: age
    } do
      installation(giver)
      File.write!(Path.join(giver, "office.age.part"), "theirs")
      mock_check()
      mock_age_found(age)

      Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, ["-p", "-o", out, tar], [] ->
        File.cp!(tar, out)
        File.write!(Path.join(giver, "office.age"), "mine")
        0
      end)

      {code, "", stderr} =
        ehosctl(~w(server export --installation office --passphrase --output office.age), [])

      assert code == Ehosctl.Output.code(:invalid)
      assert stderr =~ "office.age is there. ehosctl wrote nothing."
      assert File.read!(Path.join(giver, "office.age")) == "mine"
      assert File.read!(Path.join(giver, "office.age.part")) == "theirs"
      assert giver |> File.ls!() |> Enum.sort() == [".ehos", "office.age", "office.age.part"]
    end

    test "writes nothing, and says so, when it cannot make a pipe", %{giver: giver, age: age} do
      installation(giver)
      mock_check()

      Hammox.expect(Ehosctl.RunnerMock, :run, fn "/mise", ["which", "age" | _tool], _opts ->
        {age <> "\n", 0}
      end)

      stub(Ehosctl.OSMock, :find_executable, fn
        "mise" -> "/mise"
        "mkfifo" -> nil
      end)

      assert ehosctl(~w(server export --installation office --passphrase), []) ==
               {Ehosctl.Output.code(:failed), "",
                "ehosctl cannot find mkfifo, with which it passes a secret to a program " <>
                  "without a file on the disk. ehosctl wrote nothing.\n"}
    end

    test "writes nothing when age says that it succeeded and did not read the copy", %{
      giver: giver,
      age: age
    } do
      installation(giver)
      mock_check()
      mock_age_found(age)

      Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, ["-p", "-o", out, _pipe], [] ->
        File.write!(out, "an encrypted part")
        0
      end)

      {code, "", stderr} =
        ehosctl(~w(server export --installation office --passphrase --output office.age), [])

      assert code == Ehosctl.Output.code(:failed)
      assert stderr == "ehosctl: age did not read the whole copy. ehosctl wrote nothing.\n"
      refute File.exists?(Path.join(giver, "office.age"))
    end

    test "refuses to write without --to or --passphrase, or with both", %{giver: giver} do
      installation(giver)
      {line, _key} = public_key()

      {code, "", stderr} = ehosctl(~w(server export --installation office), [])
      assert code == Ehosctl.Output.code(:invalid)
      assert stderr =~ "Say who may open the file: give --to or --passphrase."
      assert stderr =~ "ehosctl server admin key --installation NAME"

      {code, "", stderr} =
        ehosctl(
          ["server", "export", "--installation", "office", "--passphrase", "--to", line],
          []
        )

      assert code == Ehosctl.Output.code(:invalid)
      assert stderr =~ "Give --to or --passphrase, not both."
    end

    test "says that it cannot find a --to file that is not there, and writes nothing", %{
      giver: giver
    } do
      installation(giver)

      {code, "", stderr} =
        ehosctl(~w(server export --installation office --to colleague.pub), [])

      assert code == Ehosctl.Output.code(:invalid)

      assert stderr =~
               "--to colleague.pub: ehosctl cannot find the file " <>
                 "#{Path.join(File.cwd!(), "colleague.pub")}."

      refute stderr =~ "does not start with"
      assert File.ls!(giver) |> Enum.filter(&String.ends_with?(&1, ".age")) == []
    end

    test "says that a --to path that is not a file is not a file", %{giver: giver} do
      installation(giver)
      File.mkdir_p!(Path.join(giver, "keys"))

      {code, "", stderr} = ehosctl(~w(server export --installation office --to keys), [])

      assert code == Ehosctl.Output.code(:invalid)
      assert stderr =~ "--to keys: #{Path.join(File.cwd!(), "keys")} is not a file."
    end

    test "refuses a key that age cannot encrypt to", %{giver: giver} do
      installation(giver)
      {point, _private} = :crypto.generate_key(:ecdh, :prime256v1)
      blob = <<19::32, "ecdsa-sha2-nistp256", 8::32, "nistp256", 65::32, point::binary>>
      line = "ecdsa-sha2-nistp256 #{Base.encode64(blob)}"

      {code, "", stderr} =
        ehosctl(["server", "export", "--installation", "office", "--to", line], [])

      assert code == Ehosctl.Output.code(:invalid)
      assert stderr =~ "age encrypts only to an ssh-ed25519 key."
    end

    test "writes nothing when the passphrase does not open the state", %{giver: giver} do
      installation(giver)

      Hammox.expect(Ehosctl.ServerStateMock, :check, fn "office", _parsed, _opts ->
        {:error, :failed, "tofu output failed: the state cannot be decrypted"}
      end)

      {code, "", stderr} = ehosctl(~w(server export --installation office --passphrase), [])

      assert code == Ehosctl.Output.code(:failed)

      assert stderr =~
               "the state cannot be decrypted. ehosctl exports a copy only when it reads the " <>
                 "server from the state with the state passphrase. It wrote nothing."

      assert File.ls!(giver) |> Enum.filter(&String.ends_with?(&1, ".age")) == []
    end

    test "writes nothing, and blames no passphrase, when the state has no server", %{
      giver: giver
    } do
      installation(giver)

      Hammox.expect(Ehosctl.ServerStateMock, :check, fn "office", _parsed, _opts ->
        {:error, :failed,
         "The state has no server. Make it with `ehosctl server up --installation office`"}
      end)

      {code, "", stderr} = ehosctl(~w(server export --installation office --passphrase), [])

      assert code == Ehosctl.Output.code(:failed)

      assert stderr =~
               "The state has no server. Make it with `ehosctl server up --installation office`. " <>
                 "ehosctl exports a copy only when it reads the server from the state with the " <>
                 "state passphrase. It wrote nothing."

      refute stderr =~ "passphrase opens"
      assert File.ls!(giver) |> Enum.filter(&String.ends_with?(&1, ".age")) == []
    end

    test "installs age with mise when it is missing, then writes the file", %{
      giver: giver,
      age: age
    } do
      installation(giver)
      mock_check()
      mock_age_missing()

      Hammox.expect(Ehosctl.RunnerMock, :run, fn "/mise",
                                                 [
                                                   "install",
                                                   "--quiet",
                                                   "aqua:FiloSottile/age@1.3.2"
                                                 ],
                                                 _opts ->
        {"", 0}
      end)

      mock_installed_age({age <> "\n", 0})

      mock_mkfifo()

      Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, ["-p", "-o", out, tar], [] ->
        File.cp!(tar, out)
        0
      end)

      {0, _stdout, stderr} =
        ehosctl(~w(server export --installation office --passphrase --output office.age), [])

      assert stderr == "==> Installing age 1.3.2 with mise\n"
      assert File.exists?(Path.join(giver, "office.age"))
    end

    test "with --hand-over, writes nothing when another export hands it over while age installs",
         %{giver: giver, age: age} do
      dir = installation(giver)
      mock_check()
      mock_age_missing()

      Hammox.expect(Ehosctl.RunnerMock, :run, fn "/mise", ["install" | _args], _opts ->
        :ok =
          EhosPlatform.Server.hand_over(
            [home: Path.join(giver, ".ehos"), name: "office"],
            [],
            ~U[2026-12-03 10:00:00Z]
          )

        {"", 0}
      end)

      mock_installed_age({age <> "\n", 0})

      {code, "", stderr} =
        ehosctl(
          ~w(server export --installation office --passphrase --hand-over --output office.age),
          []
        )

      assert code == Ehosctl.Output.code(:invalid)
      assert stderr =~ "You handed the installation office over already."
      refute File.exists?(Path.join(giver, "office.age"))

      assert %{"handed_over" => %{"to" => []}} =
               JSON.decode!(File.read!(Path.join(dir, "installation.json")))
    end

    test "says what mise printed when it cannot install age, and writes nothing", %{
      giver: giver
    } do
      installation(giver)
      mock_check()
      mock_age_missing()

      printed =
        "mise ERROR Failed to install aqua:FiloSottile/age@1.3.2: GitHub artifact attestations " <>
          "verification failed: TUF repository load failed\n"

      Hammox.expect(Ehosctl.RunnerMock, :run, fn "/mise", ["install" | _args], _opts ->
        {printed, 1}
      end)

      {code, "", stderr} = ehosctl(~w(server export --installation office --passphrase), [])

      assert code == Ehosctl.Output.code(:failed)
      assert stderr =~ "ehosctl needs age 1.3.2, through mise, to encrypt the file."
      assert stderr =~ "mise could not install it."
      assert stderr =~ "TUF repository load failed"
      assert stderr =~ "try again from another network. If mise is old, update it."
      refute stderr =~ "ATTESTATIONS"
      assert File.ls!(giver) |> Enum.filter(&String.ends_with?(&1, ".age")) == []
    end

    test "uses an age that mise has by its short name alone, and installs nothing", %{
      giver: giver,
      age: age
    } do
      installation(giver)
      mock_check()

      Hammox.expect(Ehosctl.RunnerMock, :run, fn "/mise",
                                                 [
                                                   "which",
                                                   "age",
                                                   "--tool",
                                                   "aqua:FiloSottile/age@1.3.2"
                                                 ],
                                                 _opts ->
        {"", 1}
      end)

      Hammox.expect(Ehosctl.RunnerMock, :run, fn "/mise",
                                                 ["which", "age", "--tool", "age@1.3.2"],
                                                 _ ->
        {age <> "\n", 0}
      end)

      mock_mkfifo()

      Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, ["-p", "-o", out, tar], [] ->
        File.cp!(tar, out)
        0
      end)

      assert {0, _stdout, ""} =
               ehosctl(
                 ~w(server export --installation office --passphrase --output office.age),
                 []
               )
    end

    test "says how to check age when mise installed it and does not find it", %{giver: giver} do
      installation(giver)
      mock_check()
      mock_age_missing()

      Hammox.expect(Ehosctl.RunnerMock, :run, fn "/mise", ["install" | _args], _opts ->
        {"", 0}
      end)

      mock_installed_age({"mise ERROR age is not installed\n", 1})

      {code, "", stderr} = ehosctl(~w(server export --installation office --passphrase), [])

      assert code == Ehosctl.Output.code(:failed)
      assert stderr =~ "mise installed it, but `mise which` does not find it."
      assert stderr =~ "mise ERROR age is not installed"
      assert stderr =~ "mise which age --tool aqua:FiloSottile/age@1.3.2"
    end

    test "says to install mise when it has no mise to install age with", %{giver: giver} do
      installation(giver)
      mock_check()
      Hammox.stub(Ehosctl.OSMock, :find_executable, fn _program -> nil end)

      {code, "", stderr} = ehosctl(~w(server export --installation office --passphrase), [])

      assert code == Ehosctl.Output.code(:failed)
      assert stderr =~ "ehosctl needs age 1.3.2, through mise, to encrypt the file."
      assert stderr =~ "ehosctl cannot find mise, which installs it."
      assert stderr =~ "https://mise.jdx.dev/installing-mise.html"
    end
  end

  describe "server import" do
    test "puts a hand-over in ~/.ehos, readable by its owner alone, and says what to run", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age, ["--hand-over"])
      stub_home(receiver)
      key = Path.join(receiver, ".ssh/ehos_office_admin")
      File.mkdir_p!(Path.dirname(key))
      File.write!(key, "private")
      File.write!(key <> ".pub", "public")
      mock_age_found(age)

      Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, args, [] ->
        assert ["-d", "-o", out, "-i", ^key, ^file] = args
        File.cp!(file <> ".tgz", out)
        0
      end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase -> :ok end)
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      assert ehosctl(["server", "import", file], []) ==
               {0,
                """
                ✓ ehosctl imported the installation office.
                  Directory          ~/.ehos/office
                  Exported by        jan
                  Exported           3 December 2026, 10:00 UTC
                  State passphrase   Kept in macOS's keychain

                You own the state now. Only the owner of the state runs `ehosctl server up` and `ehosctl server down`, and changes the addresses that SSH admits. Admit the public addresses of this computer under your name, and write a kubeconfig with a certificate of your own.
                  ehosctl server allow --installation office
                  ehosctl server tunnel --installation office

                Add the installation to ehosctl. If the cluster pulls with the token of a machine account, set it as GHCR_TOKEN. VERSION is the version of EHOS that runs. `ehosctl versions --installation office` shows it:
                  ehosctl install --installation office --version VERSION
                  ehosctl login --installation office

                Remove the file that you imported:
                  rm #{file}
                """, ""}

      imported = Path.join(receiver, ".ehos/office")

      assert JSON.decode!(File.read!(Path.join(imported, "installation.json"))) == %{
               "provider" => "gcp",
               "ssh_key" => "~/.ssh/ehos_office_admin"
             }

      for path <- [
            "server.tfvars.json",
            "terraform.tfstate",
            "release/release.json"
          ] do
        assert File.read!(Path.join(imported, path)) ==
                 File.read!(Path.join(giver, ".ehos/office/" <> path))

        assert (File.stat!(Path.join(imported, path)).mode &&& 0o777) == 0o600
      end

      assert (File.stat!(imported).mode &&& 0o777) == 0o700
      assert (File.stat!(Path.join(imported, "release")).mode &&& 0o777) == 0o700
      refute File.exists?(Path.join(imported, "kubeconfig"))
      refute File.exists?(Path.join(imported, "tunnel.pid"))
      refute File.exists?(Path.join(imported, "adopt.tfstate"))
      refute File.exists?(Path.join(imported, "up.tfplan"))
      refute File.exists?(Path.join(imported, ".kubeconfig.AbCdEfGhIjKl.tmp"))
      refute File.exists?(Path.join(imported, "tofu"))
    end

    test "marks a copy, in which up and down refuse, and says to ask the owner for SSH", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)
      mock_age_found(age)
      mock_open(age, file)
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase -> :ok end)
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      {0, stdout, ""} =
        ehosctl(~w(server import #{file} --ssh-key /keys/../keys/anna --ssh-key /keys/bob), [])

      assert stdout =~
               """
               This is a copy: jan owns the state, and runs `ehosctl server up` and `ehosctl server down`.

               Send them your public IPv4 address, for their `ehosctl server allow` to admit it on SSH under your name. If they have not added you as an installation administrator, send them the public key that this prints too:
                 ehosctl server admin key --installation office

               Then write a kubeconfig with a certificate of your own:
                 ehosctl server tunnel --installation office --ssh-key KEY

               KEY is the private key that the server admits: one of /keys/anna, /keys/bob.
               """

      refute stdout =~ "ehosctl server up --installation"

      # Of several keys, age does not say which one opened the file: none is recorded.
      assert JSON.decode!(File.read!(Path.join(receiver, ".ehos/office/installation.json"))) ==
               %{"provider" => "gcp", "owner" => false}
    end

    test "records the one key --ssh-key gives", %{giver: giver, receiver: receiver, age: age} do
      file = exported(giver, age, [], @exporters_place)
      stub_home(receiver)
      mock_age_found(age)
      mock_open(age, file)
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase -> :ok end)
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      {0, stdout, ""} = ehosctl(~w(server import #{file} --ssh-key /keys/../keys/anna), [])

      assert stdout =~ "ehosctl server tunnel --installation office\n"

      assert JSON.decode!(File.read!(Path.join(receiver, ".ehos/office/installation.json"))) ==
               %{"provider" => "gcp", "owner" => false, "ssh_key" => "/keys/anna"}
    end

    test "records the installation's own key of several that --ssh-key gives", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age, [], @exporters_place)
      stub_home(receiver)
      mock_age_found(age)
      mock_open(age, file)
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase -> :ok end)
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      {0, stdout, ""} =
        ehosctl(
          ~w(server import #{file} --ssh-key /keys/anna --ssh-key /keys/ehos_office_admin),
          []
        )

      assert stdout =~ "ehosctl server tunnel --installation office\n"

      assert JSON.decode!(File.read!(Path.join(receiver, ".ehos/office/installation.json"))) ==
               %{"provider" => "gcp", "owner" => false, "ssh_key" => "/keys/ehos_office_admin"}
    end

    test "records the key that --ssh-key gives with a passphrase when it is a file here", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age, [], @exporters_place)
      sealed_with_passphrase(file)
      stub_home(receiver)
      key = Path.join(receiver, "keys/anna")
      File.mkdir_p!(Path.dirname(key))
      File.write!(key, "private")
      mock_age_found(age)
      mock_open(age, file)
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase -> :ok end)
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      {0, stdout, ""} = ehosctl(["server", "import", file, "--ssh-key", key], [])

      assert stdout =~ "ehosctl server tunnel --installation office\n"

      assert JSON.decode!(File.read!(Path.join(receiver, ".ehos/office/installation.json"))) ==
               %{"provider" => "gcp", "owner" => false, "ssh_key" => "~/keys/anna"}
    end

    test "records no key that --ssh-key gives with a passphrase when it is not a file here", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age, [], @exporters_place)
      sealed_with_passphrase(file)
      stub_home(receiver)
      mock_age_found(age)
      mock_open(age, file)
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase -> :ok end)
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      {0, stdout, ""} = ehosctl(~w(server import #{file} --ssh-key ~/.ssh/typo), [])

      assert stdout =~ "ehosctl server tunnel --installation office --ssh-key KEY\n"
      assert stdout =~ "KEY is the private key that the server admits.\n"

      assert JSON.decode!(File.read!(Path.join(receiver, ".ehos/office/installation.json"))) ==
               %{"provider" => "gcp", "owner" => false}
    end

    test "records no key that --ssh-key gives when its path is not printable", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age, [], @exporters_place)
      stub_home(receiver)
      mock_age_found(age)
      mock_open(age, file)
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase -> :ok end)
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      {0, stdout, ""} = ehosctl(["server", "import", file, "--ssh-key", "/keys/an\u202Ena"], [])

      assert stdout =~ "ehosctl server tunnel --installation office --ssh-key KEY\n"

      assert JSON.decode!(File.read!(Path.join(receiver, ".ehos/office/installation.json"))) ==
               %{"provider" => "gcp", "owner" => false}
    end

    test "records the one key of ~/.ssh that opened the file, for the next commands", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)
      key = Path.join(receiver, ".ssh/ehos_other_admin")
      File.mkdir_p!(Path.dirname(key))
      File.write!(key, "private")
      mock_age_found(age)

      Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, args, [] ->
        assert ["-d", "-o", out, "-i", ^key, ^file] = args
        File.cp!(file <> ".tgz", out)
        0
      end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase -> :ok end)
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      {0, stdout, ""} = ehosctl(["server", "import", file], [])

      assert stdout =~ "ehosctl server tunnel --installation office\n"

      assert JSON.decode!(File.read!(Path.join(receiver, ".ehos/office/installation.json"))) ==
               %{"provider" => "gcp", "owner" => false, "ssh_key" => "~/.ssh/ehos_other_admin"}
    end

    test "asks for the key when ~/.ssh has several and none of the installation, and records none",
         %{
           giver: giver,
           receiver: receiver,
           age: age
         } do
      file = exported(giver, age, [], @exporters_place)
      stub_home(receiver)
      ssh = Path.join(receiver, ".ssh")
      File.mkdir_p!(ssh)
      File.write!(Path.join(ssh, "ehos_other_admin"), "private")
      File.write!(Path.join(ssh, "ehos_shop_admin"), "private")
      mock_age_found(age)
      mock_open(age, file)
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase -> :ok end)
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      {0, stdout, ""} = ehosctl(["server", "import", file], [])

      assert stdout =~ "ehosctl server tunnel --installation office --ssh-key KEY\n"

      assert stdout =~
               "KEY is the private key that the server admits: one of " <>
                 "~/.ssh/ehos_other_admin, ~/.ssh/ehos_shop_admin.\n"

      # The exporter's key is not this computer's: a command logs in with the default key, or the
      # one --ssh-key gives, until a tunnel records the one the server admits.
      assert JSON.decode!(File.read!(Path.join(receiver, ".ehos/office/installation.json"))) ==
               %{"provider" => "gcp", "owner" => false}
    end

    test "records the installation's own key for a file that opens with a passphrase", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age, [], @exporters_place)
      sealed_with_passphrase(file)
      stub_home(receiver)
      key = Path.join(receiver, ".ssh/ehos_office_admin")
      File.mkdir_p!(Path.dirname(key))
      File.write!(key, "private")
      mock_age_found(age)
      mock_open(age, file)
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase -> :ok end)
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      {0, stdout, ""} = ehosctl(["server", "import", file], [])

      assert stdout =~ "ehosctl server tunnel --installation office\n"

      assert JSON.decode!(File.read!(Path.join(receiver, ".ehos/office/installation.json"))) ==
               %{"provider" => "gcp", "owner" => false, "ssh_key" => "~/.ssh/ehos_office_admin"}
    end

    test "records no key for a file that opens with a passphrase when ~/.ssh has none of it", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age, [], @exporters_place)
      sealed_with_passphrase(file)
      stub_home(receiver)
      mock_age_found(age)
      mock_open(age, file)
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase -> :ok end)
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      {0, stdout, ""} = ehosctl(["server", "import", file], [])

      assert stdout =~
               "ehosctl server tunnel --installation office --ssh-key ~/.ssh/ehos_office_admin\n"

      assert JSON.decode!(File.read!(Path.join(receiver, ".ehos/office/installation.json"))) ==
               %{"provider" => "gcp", "owner" => false}
    end

    test "says how to read the passphrase from the file when no keychain keeps it", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)
      mock_age_found(age)
      mock_open(age, file)

      {0, stdout, ""} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert stdout =~ ~r/\S\n\n! The state passphrase is not kept on this computer\./

      assert stdout =~
               """
               ! The state passphrase is not kept on this computer.
                 This computer has no keychain that ehosctl can use. Read the passphrase of the copy from the file, and set it as EHOS_STATE_PASSPHRASE for the commands of `ehosctl server`. Put it in your password manager.

               This prints the manifest of the copy, which holds state_passphrase:
                 #{age} -d -i /keys/anna #{file} | tar -xzOf - ehos-export.json
               """

      assert stdout =~ "ehosctl server tunnel --installation office\n"
      assert stdout =~ "Once you keep the passphrase, remove the file that you imported:"
      refute stdout =~ @passphrase
    end

    test "keeps apart another passphrase that the keychain has for the name, when no folder is there",
         %{
           giver: giver,
           receiver: receiver,
           age: age
         } do
      file = exported(giver, age)
      stub_home(receiver)
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"
      mock_get("office", {:ok, "the earlier one"})
      mock_get(kept, :none)
      mock_put(kept, "the earlier one", :ok)
      mock_put("office", @passphrase, :ok)
      stub_keychain()

      assert ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], []) ==
               {0,
                """
                ✓ ehosctl imported the installation office.
                  Directory            ~/.ehos/office
                  Exported by          jan
                  Exported             3 December 2026, 10:00 UTC
                  State passphrase     Kept in macOS's keychain
                  Earlier passphrase   In macOS's keychain, as #{kept}

                The keychain had another state passphrase for the name office. ehosctl kept it apart as #{kept}. A folder that you moved, or a copy of that installation or a backup of its database, can need it. This prints it:
                  security find-generic-password -s ehosctl-state-passphrase -a #{kept} -w

                If nothing needs that passphrase, remove it:
                  security delete-generic-password -s ehosctl-state-passphrase -a #{kept}

                This is a copy: jan owns the state, and runs `ehosctl server up` and `ehosctl server down`.

                Send them your public IPv4 address, for their `ehosctl server allow` to admit it on SSH under your name. If they have not added you as an installation administrator, send them the public key that this prints too:
                  ehosctl server admin key --installation office

                Then write a kubeconfig with a certificate of your own:
                  ehosctl server tunnel --installation office

                Add the installation to ehosctl. If the cluster pulls with the token of a machine account, set it as GHCR_TOKEN. VERSION is the version of EHOS that runs. `ehosctl versions --installation office` shows it:
                  ehosctl install --installation office --version VERSION
                  ehosctl login --installation office

                Remove the file that you imported:
                  rm #{file}
                """, ""}
    end

    test "gives the name of an earlier passphrase kept apart in JSON, when no folder is there", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"
      mock_get("office", {:ok, "the earlier one"})
      mock_get(kept, :none)
      mock_put(kept, "the earlier one", :ok)
      mock_put("office", @passphrase, :ok)
      stub_keychain()

      {0, json, ""} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--json"], [])

      assert JSON.decode!(json) == %{
               "installation" => "office",
               "owner" => false,
               "recovery_kit" => false,
               "directory" => Path.join(receiver, ".ehos/office"),
               "kept" => nil,
               "exported_by" => "jan",
               "exported_at" => "2026-12-03T10:00:00Z",
               "state_passphrase_kept_in" => "macOS's keychain",
               "kept_state_passphrase_as" => kept
             }
    end

    test "writes nothing to the keychain when the keychain has the copy's own passphrase already",
         %{
           giver: giver,
           receiver: receiver,
           age: age
         } do
      file = exported(giver, age)
      stub_home(receiver)
      mock_age_found(age)
      mock_open(age, file)
      mock_get("office", {:ok, @passphrase})
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, 0, fn _name, _passphrase -> :ok end)
      stub_keychain()

      {0, stdout, ""} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert stdout =~ "  State passphrase   Kept in macOS's keychain\n"
      refute stdout =~ "before-import"
    end

    test "imports and writes nothing to the keychain when it cannot say what it keeps for the name",
         %{
           giver: giver,
           receiver: receiver,
           age: age
         } do
      file = exported(giver, age)
      stub_home(receiver)
      mock_age_found(age)
      mock_open(age, file)
      mock_get("office", {:error, "macOS's keychain did not answer (status 36)"})
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, 0, fn _name, _passphrase -> :ok end)

      {0, stdout, ""} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert stdout =~
               """
               ! The state passphrase is not kept on this computer.
                 ehosctl cannot read whether the keychain keeps an earlier passphrase for the name office: macOS's keychain did not answer (status 36). ehosctl wrote nothing there. If the keychain keeps one, keep it while a folder that you moved, or a backup of its database, can need it. Read the passphrase of the copy from the file, and set it as EHOS_STATE_PASSPHRASE for the commands of `ehosctl server`. Put it in your password manager.
               """

      assert File.exists?(Path.join(receiver, ".ehos/office/terraform.tfstate"))
    end

    test "imports and does not write over an earlier passphrase that it cannot keep apart", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"
      mock_get("office", {:ok, "the earlier one"})
      mock_get(kept, :none)
      mock_put(kept, "the earlier one", {:error, "the keychain is locked"})

      {0, stdout, ""} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert stdout =~
               """
               ! The state passphrase is not kept on this computer.
                 The keychain keeps another passphrase for the name office, and ehosctl cannot keep it apart: the keychain is locked. ehosctl did not write over it. That passphrase does not open this copy. Keep it while a folder that you moved, or a backup of its database, can need it. Read the passphrase of the copy from the file, and set it as EHOS_STATE_PASSPHRASE for the commands of `ehosctl server`. Put it in your password manager.
               """

      refute stdout =~ "the earlier one"
      assert File.exists?(Path.join(receiver, ".ehos/office/terraform.tfstate"))
    end

    test "imports and writes nothing to the keychain when the name to keep a passphrase apart is taken",
         %{
           giver: giver,
           receiver: receiver,
           age: age
         } do
      file = exported(giver, age)
      stub_home(receiver)
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"
      mock_get("office", {:ok, "the earlier one"})
      mock_get(kept, {:ok, "another one"})
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, 0, fn _name, _passphrase -> :ok end)

      {0, stdout, ""} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert stdout =~
               "ehosctl cannot keep it apart: it keeps a passphrase as #{kept} already. " <>
                 "ehosctl did not write over it."

      assert File.exists?(Path.join(receiver, ".ehos/office/terraform.tfstate"))
    end

    test "says where the earlier passphrase is when no folder is there and it keeps no new one",
         %{
           giver: giver,
           receiver: receiver,
           age: age
         } do
      file = exported(giver, age)
      stub_home(receiver)
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"
      mock_get("office", {:ok, "the earlier one"})
      mock_get(kept, :none)
      mock_put(kept, "the earlier one", :ok)
      mock_put("office", @passphrase, {:error, "the keychain is locked"})
      stub_keychain()

      {0, stdout, ""} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert stdout =~
               "ehosctl could not keep it: the keychain is locked. The keychain still holds " <>
                 "the earlier passphrase for the name office, which does not open this copy. Read "

      assert stdout =~
               """
               Do not run the next command after you import office again: it then removes the passphrase of that import. Remove the earlier passphrase from the name office, so that `ehosctl server` does not read it:
                 security delete-generic-password -s ehosctl-state-passphrase -a office
               """

      assert stdout =~
               "  security find-generic-password -s ehosctl-state-passphrase -a #{kept} -w\n"
    end

    test "gives the name of the earlier passphrase without commands when none can be pasted", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"
      mock_get("office", {:ok, "the earlier one"})
      mock_get(kept, :none)
      mock_put(kept, "the earlier one", :ok)
      mock_put("office", @passphrase, :ok)
      Hammox.stub(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)
      Hammox.expect(Ehosctl.StatePassphraseMock, :commands, fn ^kept -> nil end)

      {0, stdout, ""} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert stdout =~ "  Earlier passphrase   In macOS's keychain, as #{kept}\n"

      assert stdout =~
               "\n\nThe keychain had another state passphrase for the name office. ehosctl kept " <>
                 "it apart as #{kept}. A folder that you moved, or " <>
                 "a copy of that installation or a backup of its database, can need it. If nothing needs that passphrase, " <>
                 "remove it.\n\n"
    end

    test "refuses an installation that is there, and with --force keeps it under another name", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      File.write!(Path.join(receiver, ".ehos/office/terraform.tfstate"), "theirs")
      mock_age_found(age)
      mock_open(age, file)

      {code, "", stderr} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert code == Ehosctl.Output.code(:invalid)
      assert stderr =~ "This computer has the installation office already, in ~/.ehos/office."
      assert File.read!(Path.join(receiver, ".ehos/office/terraform.tfstate")) == "theirs"

      mock_age_found(age)
      mock_open(age, file)

      {0, stdout, ""} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      kept = Path.join(receiver, ".ehos/office.before-import-#{DateTime.to_unix(@now)}")
      assert stdout =~ "  Kept          ~/.ehos/office.before-import-#{DateTime.to_unix(@now)}\n"
      assert File.read!(Path.join(kept, "terraform.tfstate")) == "theirs"
      assert File.read!(Path.join(receiver, ".ehos/office/terraform.tfstate")) == "state"
    end

    test "with --force, holds the installation's lock from before it moves the folder there to " <>
           "after the keychain keeps the passphrase",
         %{giver: giver, receiver: receiver, age: age} do
      file = exported(giver, age)
      stub_home(receiver)
      home = Path.join(receiver, ".ehos")
      File.mkdir_p!(Path.join(home, "office"))
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"

      # Each read and write of the keychain is a moment at which an `up`, a tunnel or a hand-over
      # of office, which takes the same lock, would run beside the import: the first is before the
      # folder there moves, the last after the copy took its place.
      Hammox.expect(Ehosctl.StatePassphraseMock, :get, 3, fn
        "office" -> {:ok, "the earlier one"}
        _moved_aside_name -> :none
      end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn ^kept, "the earlier one" ->
        send(self(), {:before_move, Ehosctl.Server.with_lock(home, "office", fn -> :ran end)})
        :ok
      end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase ->
        send(self(), {:after_copy, Ehosctl.Server.with_lock(home, "office", fn -> :ran end)})
        :ok
      end)

      Hammox.stub(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)
      Hammox.stub(Ehosctl.StatePassphraseMock, :commands, fn ^kept -> nil end)

      {0, _stdout, ""} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      assert_received {:before_move, {:error, :failed, before_move}}
      assert_received {:after_copy, {:error, :failed, after_copy}}
      assert before_move == busy(home, "office")
      assert after_copy == busy(home, "office")
      refute File.exists?(Path.join(home, "office.lock"))
      assert Ehosctl.Server.with_lock(home, "office", fn -> :ran end) == :ran
    end

    # The installation's lock makes ~/.ehos the user's alone before it is taken, as every
    # `ehosctl server` command that holds it does: others can write nothing more there from
    # then on.
    test "makes a ~/.ehos that others may write to the user's alone, and imports", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)
      home = Path.join(receiver, ".ehos")
      File.mkdir_p!(home)
      File.chmod!(home, 0o777)
      mock_age_found(age)
      mock_open(age, file)

      {0, _stdout, ""} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert (File.stat!(home).mode &&& 0o777) == 0o700
      assert File.read!(Path.join(home, "office/terraform.tfstate")) == "state"
    end

    test "refuses at once, with --force or without, while another command holds the " <>
           "installation's lock, and moves nothing",
         %{giver: giver, receiver: receiver, age: age} do
      file = exported(giver, age)
      stub_home(receiver)
      home = Path.join(receiver, ".ehos")
      File.mkdir_p!(Path.join(home, "office"))
      File.write!(Path.join(home, "office/installation.json"), ~s({"handed_over": {}}))

      for flags <- [[], ["--force"]] do
        mock_age_found(age)
        mock_open(age, file)

        held =
          Ehosctl.Server.with_lock(home, "office", fn ->
            ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"] ++ flags, [])
          end)

        assert held == {1, "", "ehosctl: #{busy(home, "office")}\n"}
        assert File.ls!(home) == ["office"]
        assert File.read!(Path.join(home, "office/installation.json")) == ~s({"handed_over": {}})
      end
    end

    test "with --force, keeps the passphrase of the installation that was there apart", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"

      Hammox.expect(Ehosctl.StatePassphraseMock, :get, 3, fn
        "office" -> {:ok, "the earlier one"}
        _moved_aside_name -> :none
      end)

      # Kept apart before the folder moves, so that no later import finds the name free and
      # writes over it (ehos-tools#1389).
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn ^kept, "the earlier one" ->
        assert File.dir?(Path.join(receiver, ".ehos/office"))
        # Only the empty directory that reserves the name, which no other import can take.
        assert File.ls!(Path.join(receiver, ".ehos/#{kept}")) == []
        :ok
      end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase -> :ok end)
      Hammox.stub(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :commands, fn ^kept ->
        %{
          read: "security find-generic-password -s ehosctl-state-passphrase -a #{kept} -w",
          remove: "security delete-generic-password -s ehosctl-state-passphrase -a #{kept}"
        }
      end)

      assert ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], []) ==
               {0,
                """
                ✓ ehosctl imported the installation office.
                  Directory            ~/.ehos/office
                  Exported by          jan
                  Exported             3 December 2026, 10:00 UTC
                  Kept                 ~/.ehos/#{kept}
                  State passphrase     Kept in macOS's keychain
                  Earlier passphrase   In macOS's keychain, as #{kept}

                If you put the installation that was there back in its place, set EHOS_STATE_PASSPHRASE to the passphrase that was kept apart. It can be of another folder that you moved before. This prints it:
                  security find-generic-password -s ehosctl-state-passphrase -a #{kept} -w

                If you remove the folder that was moved, and no other folder, copy or backup of its database needs that passphrase, remove the passphrase too:
                  security delete-generic-password -s ehosctl-state-passphrase -a #{kept}

                This is a copy: jan owns the state, and runs `ehosctl server up` and `ehosctl server down`.

                Send them your public IPv4 address, for their `ehosctl server allow` to admit it on SSH under your name. If they have not added you as an installation administrator, send them the public key that this prints too:
                  ehosctl server admin key --installation office

                Then write a kubeconfig with a certificate of your own:
                  ehosctl server tunnel --installation office

                Add the installation to ehosctl. If the cluster pulls with the token of a machine account, set it as GHCR_TOKEN. VERSION is the version of EHOS that runs. `ehosctl versions --installation office` shows it:
                  ehosctl install --installation office --version VERSION
                  ehosctl login --installation office

                Remove the file that you imported:
                  rm #{file}
                """, ""}
    end

    test "with --force, gives the name of the passphrase kept apart in JSON", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"

      Hammox.expect(Ehosctl.StatePassphraseMock, :get, 3, fn
        "office" -> {:ok, "the earlier one"}
        _moved_aside_name -> :none
      end)

      # Kept apart before the folder moves, so that no later import finds the name free and
      # writes over it (ehos-tools#1389).
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn ^kept, "the earlier one" ->
        assert File.dir?(Path.join(receiver, ".ehos/office"))
        # Only the empty directory that reserves the name, which no other import can take.
        assert File.ls!(Path.join(receiver, ".ehos/#{kept}")) == []
        :ok
      end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase -> :ok end)
      Hammox.stub(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :commands, fn ^kept ->
        %{
          read: "security find-generic-password -s ehosctl-state-passphrase -a #{kept} -w",
          remove: "security delete-generic-password -s ehosctl-state-passphrase -a #{kept}"
        }
      end)

      {0, json, ""} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force", "--json"], [])

      assert JSON.decode!(json) == %{
               "installation" => "office",
               "owner" => false,
               "recovery_kit" => false,
               "directory" => Path.join(receiver, ".ehos/office"),
               "kept" => Path.join(receiver, ".ehos/#{kept}"),
               "exported_by" => "jan",
               "exported_at" => "2026-12-03T10:00:00Z",
               "state_passphrase_kept_in" => "macOS's keychain",
               "kept_state_passphrase_as" => kept
             }
    end

    test "with --force, says what to do with the passphrase kept apart when no command can be pasted",
         %{
           giver: giver,
           receiver: receiver,
           age: age
         } do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"

      Hammox.expect(Ehosctl.StatePassphraseMock, :get, 3, fn
        "office" -> {:ok, "the earlier one"}
        _moved_aside_name -> :none
      end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn ^kept, "the earlier one" -> :ok end)
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase -> :ok end)
      Hammox.stub(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      # A `\` in a value, which fish reads inside single quotes and a POSIX shell does not.
      Hammox.expect(Ehosctl.StatePassphraseMock, :commands, fn ^kept ->
        %{
          read: "security find-generic-password -s ehosctl-state-passphrase -a 'of\\fice' -w",
          remove: "security delete-generic-password -s ehosctl-state-passphrase -a 'of\\fice'"
        }
      end)

      assert ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], []) ==
               {0,
                """
                ✓ ehosctl imported the installation office.
                  Directory            ~/.ehos/office
                  Exported by          jan
                  Exported             3 December 2026, 10:00 UTC
                  Kept                 ~/.ehos/#{kept}
                  State passphrase     Kept in macOS's keychain
                  Earlier passphrase   In macOS's keychain, as #{kept}

                If you put the installation that was there back in its place, set EHOS_STATE_PASSPHRASE to the passphrase that was kept apart. It can be of another folder that you moved before. If you remove the folder that was moved, and no other folder, copy or backup of its database needs that passphrase, remove the passphrase too.

                This is a copy: jan owns the state, and runs `ehosctl server up` and `ehosctl server down`.

                Send them your public IPv4 address, for their `ehosctl server allow` to admit it on SSH under your name. If they have not added you as an installation administrator, send them the public key that this prints too:
                  ehosctl server admin key --installation office

                Then write a kubeconfig with a certificate of your own:
                  ehosctl server tunnel --installation office

                Add the installation to ehosctl. If the cluster pulls with the token of a machine account, set it as GHCR_TOKEN. VERSION is the version of EHOS that runs. `ehosctl versions --installation office` shows it:
                  ehosctl install --installation office --version VERSION
                  ehosctl login --installation office

                Remove the file that you imported:
                  rm #{file}
                """, ""}
    end

    test "with --force, keeps the earlier passphrase apart also when it is the copy's", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"

      # An import stopped after the move would leave the name free, and this the one copy.
      Hammox.expect(Ehosctl.StatePassphraseMock, :get, 3, fn
        "office" -> {:ok, @passphrase}
        _moved_aside_name -> :none
      end)

      # The name holds the copy's passphrase already, so nothing is written there: a write that
      # failed would say that it does not open this copy.
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn ^kept, @passphrase -> :ok end)
      Hammox.stub(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      {0, stdout, ""} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      assert stdout =~ "  State passphrase     Kept in macOS's keychain\n"
      assert stdout =~ "  Earlier passphrase   In macOS's keychain, as #{kept}\n"
      refute stdout =~ "does not open this copy"
    end

    test "with --force, writes nothing under the name when the keychain stops answering after the folder moved",
         %{giver: giver, receiver: receiver, age: age} do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"
      mock_kept_apart(kept, @passphrase)
      # The name holds the copy's own passphrase, which ehosctl can no longer read.
      mock_get("office", {:error, "the keychain is locked"})
      stub_keychain()

      {0, stdout, ""} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      assert stdout =~
               "ehosctl cannot read whether the keychain keeps an earlier passphrase for the " <>
                 "name office: the keychain is locked. ehosctl wrote nothing there."

      assert stdout =~
               "  security find-generic-password -s ehosctl-state-passphrase -a #{kept} -w\n"

      refute stdout =~ "does not open this copy"
      refute stdout =~ "-a office\n"
    end

    test "with --force, moves nothing when the keychain keeps a passphrase under the new name",
         %{giver: giver, receiver: receiver, age: age} do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      File.write!(Path.join(receiver, ".ehos/office/terraform.tfstate"), "theirs")
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"

      # A folder moved there before, and removed since, left its item: no put follows.
      Hammox.expect(Ehosctl.StatePassphraseMock, :get, 2, fn
        "office" -> {:ok, "the earlier one"}
        ^kept -> {:ok, "an older one"}
      end)

      {code, "", stderr} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      assert code == Ehosctl.Output.code(:failed)

      assert stderr =~
               "ehosctl cannot keep it apart: it keeps a passphrase as #{kept} already. ehosctl " <>
                 "moved nothing and imported nothing."

      assert File.read!(Path.join(receiver, ".ehos/office/terraform.tfstate")) == "theirs"
      assert Path.wildcard(Path.join(receiver, ".ehos/office.before-import-*")) == []
    end

    test "with --force, moves nothing when the keychain cannot say what it keeps under the new name",
         %{giver: giver, receiver: receiver, age: age} do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      File.write!(Path.join(receiver, ".ehos/office/terraform.tfstate"), "theirs")
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"

      # An item there that the keychain cannot read may still be one: no put follows.
      Hammox.expect(Ehosctl.StatePassphraseMock, :get, 2, fn
        "office" -> {:ok, "the earlier one"}
        ^kept -> {:error, "the keychain is locked"}
      end)

      {code, "", stderr} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      assert code == Ehosctl.Output.code(:failed)

      assert stderr =~
               "ehosctl cannot keep it apart: the keychain is locked. ehosctl moved nothing " <>
                 "and imported nothing."

      assert File.read!(Path.join(receiver, ".ehos/office/terraform.tfstate")) == "theirs"
      assert Path.wildcard(Path.join(receiver, ".ehos/office.before-import-*")) == []
    end

    test "with --force, moves nothing when the keychain cannot keep the earlier passphrase apart",
         %{giver: giver, receiver: receiver, age: age} do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      File.write!(Path.join(receiver, ".ehos/office/terraform.tfstate"), "theirs")
      mock_age_found(age)
      mock_open(age, file)

      Hammox.expect(Ehosctl.StatePassphraseMock, :get, 2, fn
        "office" -> {:ok, "the earlier one"}
        _moved_aside_name -> :none
      end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn _kept, "the earlier one" ->
        {:error, "the keychain is locked"}
      end)

      {code, "", stderr} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      assert code == Ehosctl.Output.code(:failed)

      assert stderr =~
               "The keychain keeps a state passphrase for the name office, and ehosctl cannot keep it apart: the keychain is locked. " <>
                 "ehosctl moved nothing and imported nothing."

      assert File.read!(Path.join(receiver, ".ehos/office/terraform.tfstate")) == "theirs"
      assert Path.wildcard(Path.join(receiver, ".ehos/office.before-import-*")) == []
    end

    test "with --force, says the keychain holds the earlier passphrase when it keeps no new one",
         %{
           giver: giver,
           receiver: receiver,
           age: age
         } do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"

      Hammox.expect(Ehosctl.StatePassphraseMock, :get, 3, fn
        "office" -> {:ok, "the earlier one"}
        _moved_aside_name -> :none
      end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn ^kept, "the earlier one" -> :ok end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase ->
        {:error, "the keychain is locked"}
      end)

      Hammox.stub(Ehosctl.StatePassphraseMock, :commands, fn name ->
        %{
          read: "security find-generic-password -s ehosctl-state-passphrase -a #{name} -w",
          remove: "security delete-generic-password -s ehosctl-state-passphrase -a #{name}"
        }
      end)

      {0, stdout, ""} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      # The item under office is only a copy of the one kept apart, so it is safe to remove, and
      # setting EHOS_STATE_PASSPHRASE alone would warn on every command that it differs.
      assert stdout =~
               "ehosctl could not keep it: the keychain is locked. The keychain still holds " <>
                 "the earlier passphrase for the name office, which does not open this copy. Read "

      assert stdout =~
               """
               Do not run the next command after you import office again: it then removes the passphrase of that import. Remove the earlier passphrase from the name office, so that `ehosctl server` does not read it:
                 security delete-generic-password -s ehosctl-state-passphrase -a office
               """

      # Where the moved installation's passphrase is, although the copy's was not kept.
      assert stdout =~
               "  security find-generic-password -s ehosctl-state-passphrase -a #{kept} -w\n"
    end

    test "with --force, moves nothing when the name it moves the folder to is taken", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      File.write!(Path.join(receiver, ".ehos/office/terraform.tfstate"), "theirs")
      # An import with --force in the same second moved a folder there already.
      kept = Path.join(receiver, ".ehos/office.before-import-#{DateTime.to_unix(@now)}")
      File.mkdir_p!(kept)
      mock_age_found(age)
      mock_open(age, file)

      {code, "", stderr} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      assert code == Ehosctl.Output.code(:failed)

      assert stderr =~
               "ehosctl cannot move the installation there aside: #{kept} exists. Wait 1 " <>
                 "second, and run the command again. ehosctl moved nothing and imported nothing."

      assert File.read!(Path.join(receiver, ".ehos/office/terraform.tfstate")) == "theirs"
    end

    test "with --force, moves nothing when it cannot read the keychain", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      File.write!(Path.join(receiver, ".ehos/office/terraform.tfstate"), "theirs")
      mock_age_found(age)
      mock_open(age, file)

      # A Secret Service with no session, over SSH: no put follows, which Hammox checks.
      Hammox.expect(Ehosctl.StatePassphraseMock, :get, fn "office" ->
        {:error, "the Secret Service did not answer (status 2)"}
      end)

      {code, "", stderr} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      assert code == Ehosctl.Output.code(:failed)

      assert stderr =~
               "ehosctl cannot read the keychain, which may keep the state passphrase of the " <>
                 "installation office that is on this computer: the Secret Service did not " <>
                 "answer (status 2). ehosctl moved nothing and imported nothing. Unlock the " <>
                 "keychain, and run the command again."

      assert File.read!(Path.join(receiver, ".ehos/office/terraform.tfstate")) == "theirs"
      assert Path.wildcard(Path.join(receiver, ".ehos/office.before-import-*")) == []
    end

    test "puts the installation that was there back when --force cannot write the copy", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      File.write!(Path.join(receiver, ".ehos/office/terraform.tfstate"), "theirs")

      # Others may write to ~/.ehos once the folder there is moved, so ehosctl writes nothing there.
      mock_shared_once_moved(Path.join(receiver, ".ehos"))
      mock_age_found(age)
      mock_open(age, file)

      {code, "", stderr} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      assert code == Ehosctl.Output.code(:failed)

      assert stderr =~
               "It imported nothing. The installation that was there is in its place again."

      assert File.read!(Path.join(receiver, ".ehos/office/terraform.tfstate")) == "theirs"
      assert Path.wildcard(Path.join(receiver, ".ehos/office.before-import-*")) == []
    end

    test "says how to remove the passphrase kept apart when --force puts the installation back",
         %{giver: giver, receiver: receiver, age: age} do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      File.write!(Path.join(receiver, ".ehos/office/terraform.tfstate"), "theirs")

      # Others may write to ~/.ehos once the folder there is moved, so ehosctl writes nothing there.
      mock_shared_once_moved(Path.join(receiver, ".ehos"))
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"

      mock_kept_apart(kept, "the earlier one")
      # Read again after the folder is back: the item under office still holds the same one.
      mock_get(kept, {:ok, "the earlier one"})
      mock_get("office", {:ok, "the earlier one"})

      # The copy is never written, so the item under office is never written over.
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :commands, fn ^kept ->
        %{
          read: "security find-generic-password -s ehosctl-state-passphrase -a #{kept} -w",
          remove: "security delete-generic-password -s ehosctl-state-passphrase -a #{kept}"
        }
      end)

      {code, "", stderr} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      assert code == Ehosctl.Output.code(:failed)

      assert stderr ==
               """
               ehosctl cannot write #{Path.join(receiver, ".ehos/office")}: other users can write to it. It imported nothing. The installation that was there is in its place again. A copy of the state passphrase for its name stays in macOS's keychain as #{kept}, which nothing reads.
               What to do:
                 Remove that copy:
                 security delete-generic-password -s ehosctl-state-passphrase -a #{kept}
               """

      assert File.read!(Path.join(receiver, ".ehos/office/terraform.tfstate")) == "theirs"
      assert Path.wildcard(Path.join(receiver, ".ehos/office.before-import-*")) == []
    end

    test "says to keep the passphrase kept apart when --force puts the installation back over another",
         %{giver: giver, receiver: receiver, age: age} do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      File.write!(Path.join(receiver, ".ehos/office/terraform.tfstate"), "theirs")

      # Others may write to ~/.ehos once the folder there is moved, so ehosctl writes nothing there.
      mock_shared_once_moved(Path.join(receiver, ".ehos"))
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"

      mock_kept_apart(kept, "the earlier one")
      # Another import took the name meanwhile and wrote its own passphrase there.
      mock_get(kept, {:ok, "the earlier one"})
      mock_get("office", {:ok, "another one"})

      # The copy is never written, so the item under office is never written over.
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :commands, fn ^kept ->
        %{
          read: "security find-generic-password -s ehosctl-state-passphrase -a #{kept} -w",
          remove: "security delete-generic-password -s ehosctl-state-passphrase -a #{kept}"
        }
      end)

      {code, "", stderr} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      assert code == Ehosctl.Output.code(:failed)

      assert stderr ==
               """
               ehosctl cannot write #{Path.join(receiver, ".ehos/office")}: other users can write to it. It imported nothing. The installation that was there is in its place again. The state passphrase that the keychain had for its name is in macOS's keychain as #{kept}. ehosctl could not read the same passphrase under the name office, which `ehosctl server` reads. Keep it. If `ehosctl server` cannot open the installation, set EHOS_STATE_PASSPHRASE to it.
               What to do:
                 This prints it:
                 security find-generic-password -s ehosctl-state-passphrase -a #{kept} -w
               """

      assert File.read!(Path.join(receiver, ".ehos/office/terraform.tfstate")) == "theirs"
      assert Path.wildcard(Path.join(receiver, ".ehos/office.before-import-*")) == []
    end

    test "says to keep the passphrase kept apart when --force puts the installation back over another, with no tool to read it",
         %{giver: giver, receiver: receiver, age: age} do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      File.write!(Path.join(receiver, ".ehos/office/terraform.tfstate"), "theirs")

      # Others may write to ~/.ehos once the folder there is moved, so ehosctl writes nothing there.
      mock_shared_once_moved(Path.join(receiver, ".ehos"))
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"

      mock_kept_apart(kept, "the earlier one")
      # Another import took the name meanwhile and wrote its own passphrase there.
      mock_get(kept, {:ok, "the earlier one"})
      mock_get("office", {:ok, "another one"})

      # The copy is never written, so the item under office is never written over.
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      # The system's tool may be gone since the passphrase was kept.
      Hammox.expect(Ehosctl.StatePassphraseMock, :commands, fn ^kept -> nil end)

      {code, "", stderr} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      assert code == Ehosctl.Output.code(:failed)

      assert stderr ==
               """
               ehosctl cannot write #{Path.join(receiver, ".ehos/office")}: other users can write to it. It imported nothing. The installation that was there is in its place again. The state passphrase that the keychain had for its name is in macOS's keychain as #{kept}. ehosctl could not read the same passphrase under the name office, which `ehosctl server` reads. Keep it. If `ehosctl server` cannot open the installation, set EHOS_STATE_PASSPHRASE to it.
               """

      assert File.read!(Path.join(receiver, ".ehos/office/terraform.tfstate")) == "theirs"
      assert Path.wildcard(Path.join(receiver, ".ehos/office.before-import-*")) == []
    end

    test "says to keep the passphrase kept apart when --force puts the installation back where the keychain does not answer",
         %{giver: giver, receiver: receiver, age: age} do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      File.write!(Path.join(receiver, ".ehos/office/terraform.tfstate"), "theirs")

      # Others may write to ~/.ehos once the folder there is moved, so ehosctl writes nothing there.
      mock_shared_once_moved(Path.join(receiver, ".ehos"))
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"

      mock_kept_apart(kept, "the earlier one")
      # A keychain that does not answer is not the same passphrase.
      mock_get(kept, {:ok, "the earlier one"})
      mock_get("office", {:error, "macOS's keychain did not answer (status 1)"})

      # The copy is never written, so the item under office is never written over.
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :commands, fn ^kept ->
        %{
          read: "security find-generic-password -s ehosctl-state-passphrase -a #{kept} -w",
          remove: "security delete-generic-password -s ehosctl-state-passphrase -a #{kept}"
        }
      end)

      {code, "", stderr} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      assert code == Ehosctl.Output.code(:failed)

      assert stderr ==
               """
               ehosctl cannot write #{Path.join(receiver, ".ehos/office")}: other users can write to it. It imported nothing. The installation that was there is in its place again. The state passphrase that the keychain had for its name is in macOS's keychain as #{kept}. ehosctl could not read the same passphrase under the name office, which `ehosctl server` reads. Keep it. If `ehosctl server` cannot open the installation, set EHOS_STATE_PASSPHRASE to it.
               What to do:
                 This prints it:
                 security find-generic-password -s ehosctl-state-passphrase -a #{kept} -w
               """

      assert File.read!(Path.join(receiver, ".ehos/office/terraform.tfstate")) == "theirs"
      assert Path.wildcard(Path.join(receiver, ".ehos/office.before-import-*")) == []
    end

    test "says to keep the passphrase kept apart when --force cannot put the installation back",
         %{giver: giver, receiver: receiver, age: age} do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      File.write!(Path.join(receiver, ".ehos/office/terraform.tfstate"), "theirs")
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"
      target = Path.join(receiver, ".ehos/office")

      mock_kept_apart(kept, "the earlier one")
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :commands, fn ^kept ->
        %{
          read: "security find-generic-password -s ehosctl-state-passphrase -a #{kept} -w",
          remove: "security delete-generic-password -s ehosctl-state-passphrase -a #{kept}"
        }
      end)

      mock_rename_back_refused(target)

      {code, "", stderr} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      assert code == Ehosctl.Output.code(:failed)

      # Something took the name, such as another import, which writes its own passphrase under
      # it: the item kept apart may be the only copy, so no command removes it.
      assert stderr ==
               """
               ehosctl cannot write #{target}: other users can write to it. It imported nothing. The installation that was there is in ~/.ehos/#{kept}. ehosctl cannot move it back to ~/.ehos/office: file already exists. Move it back when nothing else is there. The state passphrase that the keychain had for its name is in macOS's keychain as #{kept} too. Keep it until `ehosctl server` opens the installation in its place again with EHOS_STATE_PASSPHRASE not set. If `ehosctl server` cannot open it there, set EHOS_STATE_PASSPHRASE to it.
               What to do:
                 This prints it:
                 security find-generic-password -s ehosctl-state-passphrase -a #{kept} -w
               """

      assert File.read!(Path.join(receiver, ".ehos/#{kept}/terraform.tfstate")) == "theirs"
    end

    test "says where the installation is when --force cannot put back one with no kept passphrase",
         %{giver: giver, receiver: receiver, age: age} do
      file = exported(giver, age)
      stub_home(receiver)
      File.mkdir_p!(Path.join(receiver, ".ehos/office"))
      mock_age_found(age)
      mock_open(age, file)
      kept = "office.before-import-#{DateTime.to_unix(@now)}"
      target = Path.join(receiver, ".ehos/office")
      Hammox.expect(Ehosctl.StatePassphraseMock, :get, fn "office" -> :none end)
      mock_rename_back_refused(target)

      {code, "", stderr} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--force"], [])

      assert code == Ehosctl.Output.code(:failed)

      assert stderr ==
               "ehosctl cannot write #{target}: other users can write to it. It imported " <>
                 "nothing. The installation that was there is in ~/.ehos/#{kept}. ehosctl cannot move " <>
                 "it back to ~/.ehos/office: file already exists. Move it back when nothing else " <>
                 "is there.\n"

      assert File.dir?(Path.join(receiver, ".ehos/#{kept}"))
    end

    test "says which keys it tried when none opens the file", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)
      mock_age_found(age)
      Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, _args, [] -> 1 end)

      {code, "", stderr} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert code == Ehosctl.Output.code(:failed)

      assert stderr =~
               "age stopped with status 1: no key opened the file. ehosctl imported nothing."

      assert stderr =~ "ehosctl tried /keys/anna."
      refute File.exists?(Path.join(receiver, ".ehos/office"))
    end

    test "says to make a key when ~/.ssh has none for an installation", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)

      {code, "", stderr} = ehosctl(["server", "import", file], [])

      assert code == Ehosctl.Output.code(:failed)
      assert stderr =~ "ehosctl finds no key to open the file"
      assert stderr =~ "ehosctl server admin key --installation NAME"
    end

    test "stops with what mise printed when it cannot install age to open the file", %{
      giver: giver,
      receiver: receiver,
      age: age
    } do
      file = exported(giver, age)
      stub_home(receiver)
      mock_age_missing()

      Hammox.expect(Ehosctl.RunnerMock, :run, fn "/mise",
                                                 [
                                                   "install",
                                                   "--quiet",
                                                   "aqua:FiloSottile/age@1.3.2"
                                                 ],
                                                 _ ->
        {"mise ERROR no route to host\n", 1}
      end)

      {code, "", stderr} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert code == Ehosctl.Output.code(:failed)
      assert stderr =~ "==> Installing age 1.3.2 with mise"
      assert stderr =~ "ehosctl needs age 1.3.2, through mise, to open the file."
      assert stderr =~ "no route to host"
      refute File.exists?(Path.join(receiver, ".ehos/office"))
    end

    test "says that a name or a time of the manifest with a control character is not known", %{
      receiver: receiver,
      age: age
    } do
      stub_home(receiver)

      manifest =
        JSON.encode!(%{
          "format" => 1,
          "installation" => "office",
          "state_passphrase" => @passphrase,
          "exported_by" => "jan\e[2J\e[Hehosctl server up --force",
          "exported_at" => "2026-12-03T10:00:00Z\e]52;c;cm0gLXJmIH4=\a"
        })

      tar = Path.join(receiver, "crafted.tgz")

      :ok =
        :erl_tar.create(
          String.to_charlist(tar),
          [
            {~c"ehos-export.json", manifest},
            {~c"office/installation.json", ~s({"provider":"gcp"})},
            {~c"office/terraform.tfstate", "state"}
          ],
          [:compressed]
        )

      file = crafted_tgz(receiver, age, tar)
      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase -> :ok end)
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      {0, stdout, ""} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert stdout =~ "  Exported by        not known\n  Exported           not known\n"
      assert stdout =~ "This is a copy: the person who exported it owns the state"
      refute stdout =~ "\e"

      stub_home(Path.join(receiver, "another"))
      mock_age_found(age)

      Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, ["-d", "-o", out | _rest], [] ->
        File.cp!(tar, out)
        0
      end)

      Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn "office", @passphrase -> :ok end)
      Hammox.expect(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      {0, json, ""} =
        ehosctl(["server", "import", file, "--ssh-key", "/keys/anna", "--json"], [])

      assert %{"exported_by" => nil, "exported_at" => nil, "kept_state_passphrase_as" => nil} =
               JSON.decode!(json)
    end

    test "says to ask for the state passphrase when the copy holds none", %{
      receiver: receiver,
      age: age
    } do
      for {none, i} <- Enum.with_index([%{}, %{"state_passphrase" => ""}]) do
        stub_home(Path.join(receiver, "home#{i}"))

        manifest =
          Map.merge(%{"format" => 1, "installation" => "office", "exported_by" => "jan"}, none)

        tar = Path.join(receiver, "crafted.tgz")

        :ok =
          :erl_tar.create(
            String.to_charlist(tar),
            [
              {~c"ehos-export.json", JSON.encode!(manifest)},
              {~c"office/installation.json", ~s({"provider":"gcp"})},
              {~c"office/terraform.tfstate", "state"}
            ],
            [:compressed]
          )

        file = crafted_tgz(receiver, age, tar)
        Hammox.expect(Ehosctl.StatePassphraseMock, :put, 0, fn _name, _passphrase -> :ok end)

        {0, stdout, ""} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

        assert stdout =~
                 """
                 ! The copy holds no state passphrase.
                   Ask the person who exported it for the passphrase, and set it as EHOS_STATE_PASSPHRASE for the commands of `ehosctl server`. Put it in your password manager. If the variable is not set, `ehosctl server` uses the passphrase that the keychain has for the name office, if there is one. It can be of another folder.
                 """

        assert stdout =~ "\n\nRemove the file that you imported:\n  rm #{file}\n"
        refute stdout =~ "ehos-export.json"
      end
    end

    test "refuses a file that is not an age file", %{receiver: receiver} do
      file = Path.join(receiver, "notes.txt")
      File.write!(file, "not a copy")

      {code, "", stderr} = ehosctl(["server", "import", file], [])

      assert code == Ehosctl.Output.code(:invalid)

      assert stderr =~
               "is not a file that `ehosctl server export` or `ehosctl server recovery-kit` wrote: it is not an age file."
    end

    test "refuses a server named local, which ehosctl local's EHOS owns, and writes nothing", %{
      receiver: receiver,
      age: age
    } do
      stub_home(receiver)
      tar = Path.join(receiver, "crafted.tgz")
      manifest = {~c"ehos-export.json", JSON.encode!(%{"format" => 1, "installation" => "local"})}

      :ok =
        :erl_tar.create(
          String.to_charlist(tar),
          [manifest, {~c"local/terraform.tfstate", "state"}],
          [:compressed]
        )

      file = crafted_from(receiver, age, File.read!(tar))

      {code, "", stderr} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert code == Ehosctl.Output.code(:invalid)
      assert stderr =~ "The file holds a server named local, which ehosctl cannot import."
      refute stderr =~ "--installation"
      refute File.exists?(Path.join(receiver, ".ehos/local"))
    end

    test "refuses a copy with a file outside the installation's directory", %{
      receiver: receiver,
      age: age
    } do
      stub_home(receiver)
      file = crafted(receiver, age, [{~c"office/../../.bashrc", "echo"}])

      {code, "", stderr} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert code == Ehosctl.Output.code(:failed)
      assert stderr =~ "The copy holds a file outside the directory of the installation office."
      refute File.exists?(Path.join(receiver, ".bashrc"))
      refute File.exists?(Path.join(receiver, ".ehos/office"))
    end

    # The copy is read into memory: a file that inflates to more is refused before.
    test "refuses a copy larger than an installation's folder", %{receiver: receiver, age: age} do
      stub_home(receiver)
      big = :binary.copy(<<0>>, 64 * 1024 * 1024 + 1)
      file = crafted(receiver, age, [{~c"office/terraform.tfstate", big}])

      {code, "", stderr} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert code == Ehosctl.Output.code(:failed)
      assert stderr =~ "The copy holds more than 64 MiB, more than an installation's folder."
      refute File.exists?(Path.join(receiver, ".ehos/office"))
    end

    # age writes more than a copy may be packed: `ehosctl` keeps none of it, and age still ends.
    test "refuses a file whose packed copy is larger than an installation's folder", %{
      receiver: receiver,
      age: age
    } do
      stub_home(receiver)
      big = :binary.copy(<<0>>, Ehosctl.InstallationCopy.max_packed_bytes() + 1)
      file = crafted_from(receiver, age, big)

      {code, "", stderr} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert code == Ehosctl.Output.code(:failed)

      assert stderr ==
               "ehosctl: The copy holds more than 64 MiB, more than an installation's folder. " <>
                 "ehosctl reads none of it. ehosctl imported nothing.\n"
    end

    test "refuses a copy of more files than an installation's folder", %{
      receiver: receiver,
      age: age
    } do
      stub_home(receiver)
      files = for n <- 1..1_001, do: {~c"office/#{n}", ""}
      file = crafted(receiver, age, files)

      {code, "", stderr} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert code == Ehosctl.Output.code(:failed)
      assert stderr =~ "The copy holds more than 1000 files, more than an installation's folder."
      refute File.exists?(Path.join(receiver, ".ehos/office"))
    end

    test "marks a copy of an Oracle Cloud installation that has no installation.json, with the key",
         %{
           receiver: receiver,
           age: age
         } do
      stub_home(receiver)

      vars =
        JSON.encode!(%{"tenancy_ocid" => "ocid1.tenancy.oc1..aaa", "region" => "eu-frankfurt-1"})

      file =
        crafted(receiver, age, [
          {~c"office/terraform.tfstate", "state"},
          {~c"office/server.tfvars.json", vars}
        ])

      {0, _stdout, ""} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert JSON.decode!(File.read!(Path.join(receiver, ".ehos/office/installation.json"))) ==
               %{
                 "provider" => "oci",
                 "tenancy_ocid" => "ocid1.tenancy.oc1..aaa",
                 "region" => "eu-frankfurt-1",
                 "owner" => false,
                 "ssh_key" => "/keys/anna"
               }
    end

    # An ehosctl that did not leave the lock file out wrote it into a copy made during an apply.
    test "imports a copy that holds OpenTofu's lock file, without the lock file", %{
      receiver: receiver,
      age: age
    } do
      stub_home(receiver)

      file =
        crafted(receiver, age, [
          {~c"office/installation.json", ~s({"provider":"gcp"})},
          {~c"office/terraform.tfstate", "state"},
          {~c"office/.terraform.tfstate.lock.info", "{}"}
        ])

      {0, _stdout, ""} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert File.read!(Path.join(receiver, ".ehos/office/terraform.tfstate")) == "state"
      refute File.exists?(Path.join(receiver, ".ehos/office/.terraform.tfstate.lock.info"))
    end

    # A PAX header names a member as it is written: `:erl_tar` does not normalize that name.
    test "refuses a copy whose PAX header names a path with a . segment", %{
      receiver: receiver,
      age: age
    } do
      stub_home(receiver)
      manifest = JSON.encode!(%{"format" => 1, "installation" => "office"})

      tar =
        tar_member("ehos-export.json", manifest) <>
          pax_path("office/./kubeconfig") <>
          tar_member("office/placeholder", "admin") <> :binary.copy(<<0>>, 1024)

      file = crafted_from(receiver, age, :zlib.gzip(tar))

      {code, "", stderr} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert code == Ehosctl.Output.code(:failed)
      assert stderr =~ "ehosctl imports nothing from it."
      refute File.exists?(Path.join(receiver, ".ehos/office"))
    end

    test "refuses a copy with its record spelled in other letters", %{
      receiver: receiver,
      age: age
    } do
      stub_home(receiver)
      file = crafted(receiver, age, [{~c"office/INSTALLATION.JSON", ~s({"provider":"gcp"})}])

      {code, "", stderr} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

      assert code == Ehosctl.Output.code(:failed)

      assert stderr =~
               "The copy holds a record of the installation spelled in other letters than " <>
                 "export writes it. ehosctl imports nothing from it."

      refute File.exists?(Path.join(receiver, ".ehos/office"))
    end

    # A kubeconfig of the sender's would point the receiver's install at their cluster.
    test "refuses a copy with a file that export leaves out", %{receiver: receiver, age: age} do
      stub_home(receiver)

      for left_out <-
            ~w(office/kubeconfig office/tunnel.json office/tofu/modules/modules.json
               office/KUBECONFIG office/Tunnel.json office/TOFU/x
               office/./kubeconfig office//kubeconfig office/./tofu/x) do
        file =
          crafted(receiver, age, [
            {~c"office/installation.json", ~s({"provider":"gcp"})},
            {String.to_charlist(left_out), "planted"}
          ])

        {code, "", stderr} = ehosctl(["server", "import", file, "--ssh-key", "/keys/anna"], [])

        assert code == Ehosctl.Output.code(:failed)
        assert stderr =~ "The copy holds a kubeconfig, a file of the tunnel or of OpenTofu"
        refute File.exists?(Path.join(receiver, ".ehos/office"))
      end
    end
  end

  defp busy(home, name),
    do:
      "Another ehosctl command runs for the installation #{name}: server up, down, adopt, " <>
        "allow, admin remove, tunnel, import, recovery-kit, restore-keys or export --hand-over. When it has finished, run " <>
        "this command again. If no other ehosctl runs, remove #{home}/#{name}.lock and " <>
        "#{home}/#{name}.lock.break."

  describe "the state passphrase" do
    test "is EHOS_STATE_PASSPHRASE, else the one import kept in the keychain" do
      assert Ehosctl.Server.passphrase("office", []) == @passphrase

      stub_env(%{"EHOS_STATE_PASSPHRASE" => ""})

      Hammox.expect(Ehosctl.StatePassphraseMock, :get, fn "office" ->
        {:ok, "kept passphrase!!"}
      end)

      assert Ehosctl.Server.passphrase("office", []) == "kept passphrase!!"

      Hammox.expect(Ehosctl.StatePassphraseMock, :get, fn "office" -> {:error, "locked"} end)
      assert Ehosctl.Server.passphrase("office", []) == nil
    end

    test "warns when EHOS_STATE_PASSPHRASE differs from the one the keychain keeps, and uses it",
         %{giver: giver} do
      File.mkdir_p!(Path.join(giver, ".ehos/office"))
      File.write!(Path.join(giver, ".ehos/office/terraform.tfstate"), "{}")

      Hammox.stub(Ehosctl.StatePassphraseMock, :get, fn "office" -> {:ok, "kept passphrase!!"} end)

      Hammox.stub(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      stderr =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert Ehosctl.Server.passphrase("office", []) == @passphrase
        end)

      assert stderr ==
               "! EHOS_STATE_PASSPHRASE differs from the state passphrase that macOS's " <>
                 "keychain keeps for the installation office.\n" <>
                 "  ehosctl uses EHOS_STATE_PASSPHRASE. If the state does not open, unset the " <>
                 "variable, and run the command again.\n"

      Hammox.stub(Ehosctl.StatePassphraseMock, :get, fn "office" -> {:ok, @passphrase} end)

      assert ExUnit.CaptureIO.capture_io(:stderr, fn ->
               assert Ehosctl.Server.passphrase("office", []) == @passphrase
             end) == ""
    end

    # With no state in the folder, the keychain's passphrase is from a folder that was removed or
    # moved: unsetting the variable would make the new state with it.
    test "says to remove the keychain's passphrase, not to unset EHOS_STATE_PASSPHRASE, when the " <>
           "folder holds no state" do
      Hammox.stub(Ehosctl.StatePassphraseMock, :get, fn "office" -> {:ok, "kept passphrase!!"} end)

      Hammox.stub(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

      Hammox.stub(Ehosctl.StatePassphraseMock, :commands, fn "office" ->
        %{
          read: "security find-generic-password -s ehosctl-state-passphrase -a office -w",
          remove: "security delete-generic-password -s ehosctl-state-passphrase -a office"
        }
      end)

      stderr =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert Ehosctl.Server.passphrase("office", []) == @passphrase
        end)

      assert stderr ==
               "! EHOS_STATE_PASSPHRASE differs from the state passphrase that macOS's " <>
                 "keychain keeps for the installation office.\n" <>
                 "  The folder of the installation holds no state, so that passphrase is from a " <>
                 "folder that was removed or moved. ehosctl uses EHOS_STATE_PASSPHRASE. Do not run " <>
                 "the next command after you import office again: it then removes the passphrase " <>
                 "of that import. If no folder that you moved and no backup of its database uses that passphrase, remove it:\n" <>
                 "    security delete-generic-password -s ehosctl-state-passphrase -a office\n"

      Hammox.stub(Ehosctl.StatePassphraseMock, :commands, fn "office" -> nil end)

      assert ExUnit.CaptureIO.capture_io(:stderr, fn ->
               assert Ehosctl.Server.passphrase("office", []) == @passphrase
             end) ==
               "! EHOS_STATE_PASSPHRASE differs from the state passphrase that macOS's " <>
                 "keychain keeps for the installation office.\n" <>
                 "  The folder of the installation holds no state, so that passphrase is from a " <>
                 "folder that was removed or moved. ehosctl uses EHOS_STATE_PASSPHRASE. If no " <>
                 "folder that you moved and no backup of its database uses that passphrase, remove it from macOS's keychain.\n"
    end

    test "names the commands of the system's tool that read and remove an item" do
      Hammox.stub(Ehosctl.OSMock, :type, fn -> {:unix, :darwin} end)

      assert Ehosctl.StatePassphraseImpl.commands("office.before-import-1") == %{
               read:
                 "security find-generic-password -s ehosctl-state-passphrase " <>
                   "-a office.before-import-1 -w",
               remove:
                 "security delete-generic-password -s ehosctl-state-passphrase " <>
                   "-a office.before-import-1"
             }

      Hammox.stub(Ehosctl.OSMock, :type, fn -> {:unix, :linux} end)

      Hammox.stub(Ehosctl.OSMock, :find_executable, fn "secret-tool" -> "/usr/bin/secret-tool" end)

      assert Ehosctl.StatePassphraseImpl.commands("office") == %{
               read: "secret-tool lookup service ehosctl-state-passphrase account office",
               remove: "secret-tool clear service ehosctl-state-passphrase account office"
             }

      Hammox.stub(Ehosctl.OSMock, :find_executable, fn "secret-tool" -> nil end)
      assert Ehosctl.StatePassphraseImpl.commands("office") == nil
    end

    test "is kept in macOS's keychain through security, never on a command line" do
      Hammox.stub(Ehosctl.OSMock, :type, fn -> {:unix, :darwin} end)

      Hammox.expect(Ehosctl.RunnerMock, :run, fn "/bin/sh", ["-c", script, "sh" | args], opts ->
        assert script =~ "/usr/bin/security -i"
        assert args == ["ehosctl-state-passphrase", "office"]
        assert opts[:env] == [{"EHOSCTL_SECRET", Base.encode16(@passphrase, case: :lower)}]
        {"", 0}
      end)

      assert Ehosctl.StatePassphraseImpl.put("office", @passphrase) == :ok

      Hammox.expect(Ehosctl.RunnerMock, :run, fn "/bin/sh",
                                                 ["-c", script, "sh" | args],
                                                 [env: []] ->
        assert script =~ "find-generic-password"
        assert args == ["ehosctl-state-passphrase", "office"]
        {@passphrase <> "\n", 0}
      end)

      assert Ehosctl.StatePassphraseImpl.get("office") == {:ok, @passphrase}

      Hammox.expect(Ehosctl.RunnerMock, :run, fn "/bin/sh", _args, _opts -> {"", 44} end)
      assert Ehosctl.StatePassphraseImpl.get("office") == :none
      assert Ehosctl.StatePassphraseImpl.where() == "macOS's keychain"
    end

    # `security -w` gives such a passphrase back in hexadecimal: ehosctl keeps none, and says so.
    test "is not kept in macOS's keychain when it holds a character other than printable ASCII" do
      Hammox.stub(Ehosctl.OSMock, :type, fn -> {:unix, :darwin} end)

      assert Ehosctl.StatePassphraseImpl.put("office", "zażółć gęślą jaźń 2026") ==
               {:error,
                "macOS's keychain would give back a passphrase with characters other than " <>
                  "printable ASCII in another form"}
    end

    test "is kept in the Secret Service on Linux, and nowhere without secret-tool" do
      Hammox.stub(Ehosctl.OSMock, :type, fn -> {:unix, :linux} end)

      Hammox.stub(Ehosctl.OSMock, :find_executable, fn "secret-tool" -> "/usr/bin/secret-tool" end)

      Hammox.expect(Ehosctl.RunnerMock, :run, fn "/bin/sh", ["-c", script, "sh" | args], opts ->
        assert script =~ "exec secret-tool store"

        assert args == [
                 "ehosctl-state-passphrase",
                 "office",
                 "ehosctl: the state passphrase of office"
               ]

        assert opts[:env] == [{"EHOSCTL_SECRET", @passphrase}]
        {"", 0}
      end)

      assert Ehosctl.StatePassphraseImpl.put("office", @passphrase) == :ok

      Hammox.expect(Ehosctl.RunnerMock, :run, fn "/bin/sh", _args, _opts -> {"", 1} end)
      assert Ehosctl.StatePassphraseImpl.get("office") == :none

      Hammox.stub(Ehosctl.OSMock, :find_executable, fn "secret-tool" -> nil end)
      assert Ehosctl.StatePassphraseImpl.put("office", @passphrase) == {:error, :none}
      assert Ehosctl.StatePassphraseImpl.get("office") == :none
      assert Ehosctl.StatePassphraseImpl.where() == nil
    end
  end

  # The installation `office` on the giver's computer, with the files the copy leaves out.
  defp installation(giver) do
    dir = Path.join(giver, ".ehos/office")
    File.mkdir_p!(Path.join(dir, "release"))
    File.mkdir_p!(Path.join(dir, "tofu/providers/registry.opentofu.org"))
    File.write!(Path.join(dir, "installation.json"), ~s({"provider":"gcp","administrator":"jan"}))
    File.write!(Path.join(dir, "server.tfvars.json"), ~s({"ssh_from":["203.0.113.4/32"]}))
    # T-48: the SSH entries travel with the state.
    File.write!(
      Path.join(dir, "ssh_from.json"),
      ~s({"entries":[{"name":"jan","blocks":["203.0.113.4/32"],"changed_at":"2026-12-03T09:00:00Z"}]})
    )

    File.write!(Path.join(dir, "terraform.tfstate"), "state")
    File.write!(Path.join(dir, "release/release.json"), "{}")
    File.write!(Path.join(dir, "tofu/providers/registry.opentofu.org/provider"), "binary")
    File.write!(Path.join(dir, "kubeconfig"), "admin")
    File.write!(Path.join(dir, "tunnel.pid"), "123")
    File.mkdir_p!(Path.join(dir, "backups"))
    File.write!(Path.join(dir, "backups/ehos-office-0.48.0-20261203T090000Z.age"), "a backup")
    # What a command that stopped can leave.
    File.write!(Path.join(dir, "adopt.tfstate"), "plain state")
    File.write!(Path.join(dir, "up.tfplan"), "plan")
    File.mkdir_p!(Path.join(dir, ".kubeconfig.AbCdEfGhIjKl.tmp"))
    File.write!(Path.join(dir, ".kubeconfig.AbCdEfGhIjKl.tmp/kubeconfig"), "admin")
    dir
  end

  # A copy exported with a passphrase, as the file age would write but not encrypted.
  defp exported(giver, age, flags \\ [], place \\ nil) do
    dir = installation(giver)
    if place, do: File.write!(Path.join(dir, "installation.json"), JSON.encode!(place))
    mock_check()
    mock_age_found(age)

    Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, ["-p", "-o", out, tar], [] ->
      File.write!(out, File.read!(tar))
      0
    end)

    {0, _stdout, ""} =
      ehosctl(~w(server export --installation office --passphrase) ++ flags, [])

    file = Path.join(giver, "ehos-office-2026-12-03.age")
    tar = File.read!(file)
    # The header import reads to choose keys or a passphrase; the rest is what age opens.
    File.write!(file, "age-encryption.org/v1\n-> X25519 abc\n" <> tar)
    File.write!(file <> ".tgz", tar)
    file
  end

  # A file as a sender could write it by hand: the manifest and `entries`, opened by the mock of
  # age as the copy itself.
  defp crafted(receiver, age, entries) do
    tar = Path.join(receiver, "crafted.tgz")
    manifest = {~c"ehos-export.json", JSON.encode!(%{"format" => 1, "installation" => "office"})}
    :ok = :erl_tar.create(String.to_charlist(tar), [manifest | entries], [:compressed])
    crafted_tgz(receiver, age, tar)
  end

  defp crafted_from(receiver, age, tgz) do
    tar = Path.join(receiver, "crafted.tgz")
    File.write!(tar, tgz)
    crafted_tgz(receiver, age, tar)
  end

  defp crafted_tgz(receiver, age, tar) do
    file = Path.join(receiver, "crafted.age")
    File.write!(file, "age-encryption.org/v1\n-> X25519 abc\n")
    mock_age_found(age)

    Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, ["-d", "-o", out | _rest], [] ->
      File.cp!(tar, out)
      0
    end)

    file
  end

  defp public_key do
    {public, _private} = :crypto.generate_key(:eddsa, :ed25519)
    blob = Base.encode64(<<11::32, "ssh-ed25519", 32::32, public::binary>>)
    {"ssh-ed25519 #{blob} anna", {"ssh-ed25519", blob}}
  end

  defp mock_check,
    do: Hammox.expect(Ehosctl.ServerStateMock, :check, fn "office", _parsed, _opts -> :ok end)

  # mise has age neither by its name nor by its backend.
  defp mock_age_missing do
    Hammox.expect(Ehosctl.RunnerMock, :run, fn "/mise",
                                               [
                                                 "which",
                                                 "age",
                                                 "--tool",
                                                 "aqua:FiloSottile/age@1.3.2"
                                               ],
                                               _opts ->
      {"", 1}
    end)

    Hammox.expect(Ehosctl.RunnerMock, :run, fn "/mise",
                                               ["which", "age", "--tool", "age@1.3.2"],
                                               _opts ->
      {"", 1}
    end)
  end

  # After an install, age is looked up by its backend alone.
  defp mock_installed_age(result) do
    Hammox.expect(Ehosctl.RunnerMock, :run, fn "/mise",
                                               [
                                                 "which",
                                                 "age",
                                                 "--tool",
                                                 "aqua:FiloSottile/age@1.3.2"
                                               ],
                                               _opts ->
      result
    end)
  end

  # The pipe that age reads or writes is a real one.
  defp mock_mkfifo do
    mkfifo = System.find_executable("mkfifo")

    Hammox.expect(Ehosctl.RunnerMock, :run, fn ^mkfifo, ["-m", "600", _pipe] = args, [] ->
      Ehosctl.RunnerImpl.run(mkfifo, args, [])
    end)
  end

  defp mock_age_found(age) do
    Hammox.expect(Ehosctl.RunnerMock, :run, fn "/mise",
                                               [
                                                 "which",
                                                 "age",
                                                 "--tool",
                                                 "aqua:FiloSottile/age@1.3.2"
                                               ],
                                               _opts ->
      {age <> "\n", 0}
    end)

    mock_mkfifo()
  end

  # age encrypts with a passphrase: `function` says where its terminal goes.
  defp mock_encrypted(function, age) do
    Hammox.expect(Ehosctl.RunnerMock, function, fn ^age, ["-p", "-o", out, tar], [] ->
      File.cp!(tar, out)
      0
    end)
  end

  # age opens the file: the copy without the header that `exported/2` put before it.
  # The header of a file age encrypted with a passphrase, whose stanza is `scrypt`.
  defp sealed_with_passphrase(file) do
    File.write!(file, "age-encryption.org/v1\n-> scrypt abc 18\n" <> File.read!(file <> ".tgz"))
  end

  defp mock_open(age, file) do
    Hammox.expect(Ehosctl.RunnerMock, :foreground, fn ^age, ["-d", "-o", out | _rest], [] ->
      File.cp!(file <> ".tgz", out)
      0
    end)
  end

  # A ustar member, as a tar writes one, with its contents padded to a whole block.
  defp tar_member(name, contents, type \\ "0") do
    size = byte_size(contents)

    fields = fn checksum ->
      padded(name, 100) <>
        octal(0o600, 8) <>
        octal(0, 8) <>
        octal(0, 8) <>
        octal(size, 12) <>
        octal(0, 12) <>
        checksum <>
        type <> padded("", 100) <> "ustar\0" <> "00" <> padded("", 247)
    end

    sum = fields.("        ") |> :binary.bin_to_list() |> Enum.sum()
    checksum = String.pad_leading(Integer.to_string(sum, 8), 6, "0") <> <<0, ?\s>>
    fields.(checksum) <> contents <> :binary.copy(<<0>>, rem(512 - rem(size, 512), 512))
  end

  # A PAX extended header whose `path` names the member after it.
  defp pax_path(path) do
    record = " path=#{path}\n"
    length = byte_size(record) + 2
    tar_member("PaxHeader", "#{length}#{record}", "x")
  end

  defp padded(value, size), do: value <> :binary.copy(<<0>>, size - byte_size(value))

  defp octal(value, size),
    do: String.pad_leading(Integer.to_string(value, 8), size - 1, "0") <> <<0>>

  defp applying(dir),
    do:
      "ehosctl: OpenTofu is changing the state of the installation office. ehosctl wrote " <>
        "nothing.\n  `ehosctl server up`, `down` or `adopt` runs for this installation, " <>
        "or stopped before it ended.\nWhat to do:\n  When it has finished, run this command " <>
        "again. If no such command runs, end the command that stopped, and then run this " <>
        "command again. If up stopped, run the same `ehosctl server up` again, with its " <>
        "options. Other options can change the addresses that the server admits on SSH. If " <>
        "down stopped, run `ehosctl server down --installation office` again. Then the " <>
        "installation has no server, and this command writes nothing. If adopt stopped, " <>
        "delete #{dir}/adopt.tfstate, if it is there: it holds the state in plain text. Then " <>
        "move #{dir} aside, and run the same `ehosctl server adopt` again.\n"

  # The move aside works on the disk, after which others may write to ~/.ehos, so the copy cannot
  # be written; and the rename back fails as it does when something has taken the name since: no
  # setup of one directory lets one rename through and stops the other.
  defp mock_rename_back_refused(target) do
    Hammox.expect(Ehosctl.FileSystemMock, :rename, shared_once_moved(Path.dirname(target)))
    Hammox.expect(Ehosctl.FileSystemMock, :rename, fn _kept, ^target -> {:error, :eexist} end)
  end

  # `--force` moves the installation there aside on the disk, and then others may write to `home`,
  # which the installation's lock made the user's alone, as `EhosPlatform.Server` makes it. The
  # rename back works on the disk.
  defp mock_shared_once_moved(home) do
    Hammox.expect(Ehosctl.FileSystemMock, :rename, shared_once_moved(home))
    Hammox.expect(Ehosctl.FileSystemMock, :rename, &Ehosctl.FileSystemImpl.rename/2)
  end

  defp shared_once_moved(home) do
    fn target, kept ->
      moved = Ehosctl.FileSystemImpl.rename(target, kept)
      File.chmod!(home, 0o777)
      moved
    end
  end

  # `--force` reads the installation's passphrase, finds none under the moved name, and keeps it
  # there.
  defp mock_kept_apart(kept, passphrase) do
    mock_get("office", {:ok, passphrase})
    mock_get(kept, :none)
    Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn ^kept, ^passphrase -> :ok end)
  end

  defp mock_put(name, passphrase, answer),
    do: Hammox.expect(Ehosctl.StatePassphraseMock, :put, fn ^name, ^passphrase -> answer end)

  defp stub_keychain do
    Hammox.stub(Ehosctl.StatePassphraseMock, :where, fn -> "macOS's keychain" end)

    Hammox.stub(Ehosctl.StatePassphraseMock, :commands, fn name ->
      %{
        read: "security find-generic-password -s ehosctl-state-passphrase -a #{name} -w",
        remove: "security delete-generic-password -s ehosctl-state-passphrase -a #{name}"
      }
    end)
  end

  defp mock_get(name, answer),
    do: Hammox.expect(Ehosctl.StatePassphraseMock, :get, fn ^name -> answer end)
end
