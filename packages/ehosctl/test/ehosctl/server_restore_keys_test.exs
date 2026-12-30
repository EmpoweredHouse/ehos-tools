defmodule Ehosctl.ServerRestoreKeysTest do
  # `ehosctl server restore-keys` (T-66), against a cluster that `Ehosctl.FakeKeyCluster` plays. No
  # test here runs age, as `Ehosctl.ServerExportAgeTest` does. Not async: capture_io(:stderr)
  # captures stderr for every process.
  use Ehosctl.Case, async: false

  alias Ehosctl.FakeKeyCluster
  alias Ehosctl.FakeLease
  alias Ehosctl.InstallationCopy
  alias Ehosctl.KeySecret
  alias EhosPlatform.RecoveryKey
  alias EhosPlatform.Shell

  doctest Ehosctl.KeySecret
  doctest Ehosctl.RestoredKey

  @moduletag :tmp_dir

  @seal "ehos-openbao-seal"
  @factor "ehos-governance-second-factor-key"

  @openbao_key :binary.copy(<<200>>, 32)
  @other_openbao_key :binary.copy(<<201>>, 32)
  @factor_key Base.encode64(:binary.copy(<<9>>, 32))
  @other_factor_key Base.encode64(:binary.copy(<<8>>, 32))
  @pseudonym "ehos-ei-pseudonym-key"
  @pseudonym_key Base.encode64(:binary.copy(<<11>>, 32))
  @other_pseudonym_key Base.encode64(:binary.copy(<<10>>, 32))
  @keys [@openbao_key, @other_openbao_key, @factor_key, @other_factor_key] ++
          [@pseudonym_key, @other_pseudonym_key]

  @kept_seal KeySecret.kept_name(@seal, %{"current" => @other_openbao_key})
  @kept_factor KeySecret.kept_name(@factor, %{"second-factor-key" => @other_factor_key})

  setup %{tmp_dir: dir} do
    installation = Path.join(dir, ".ehos/office")
    File.mkdir_p!(installation)
    File.write!(Path.join(installation, "installation.json"), ~s({"provider":"gcp"}))
    File.write!(Path.join(installation, "server.tfvars.json"), "{}")
    File.write!(Path.join(installation, "kubeconfig"), "{}")
    keep_release(installation)

    age = Path.join(dir, "age")
    File.write!(age, "")
    file = Path.join(dir, "office.age")
    File.write!(file, "age-encryption.org/v1\n-> scrypt abc 18\n")

    stub_home(dir)
    stub_env(%{"EHOS_STATE_PASSPHRASE" => "correct horse battery staple", "NO_COLOR" => "1"})
    stub_virtual_clock()
    lease = FakeLease.stub()
    stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
    stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)

    stub(Ehosctl.OSMock, :find_executable, fn
      "mise" -> "/mise"
      "mkfifo" -> System.find_executable("mkfifo")
      _other -> nil
    end)

    stub(Ehosctl.RunnerMock, :run, fn
      "/mise", ["which", "age" | _tool], _opts -> {age <> "\n", 0}
      program, args, [] -> Ehosctl.RunnerImpl.run(program, args, [])
    end)

    mock_age(kit())
    %{sealed: file, home: Path.join(dir, ".ehos"), lease: lease}
  end

  test "puts both keys back, keeps the ones that were there, and restarts what reads them", %{
    sealed: file
  } do
    cluster = cluster()
    answer(["y", "y"])

    assert restore(file) ==
             {0,
              """
              ✓ The keys of the recovery kit are in office.
                The Secret ehos-system/#{@seal} holds OpenBao's key of the kit. OpenBao started with it, and is unsealed.
                The Secret ehos-system/#{@factor} holds the kit's key of second factors. The key is right: it reads the phone that was added last.
                The kit holds no pseudonym key of the role ei. If that role ran before, another kit can hold its key, and the page of this command says when you need it.

              ! The cluster keeps each key that ehosctl replaced.
                ehos-system/#{@kept_seal}
                ehos-system/#{@kept_factor}
                A key that was replaced still opens the snapshots and the copies of the database from its time. The installation administrator removes its Secret when the company keeps none of them.

              ! ehosctl restored no data.
                Restore OpenBao's snapshot and the databases by hand, as the installation guide of EHOS says. Keep the recovery kit.
              """,
              """
              Installation: office, from --installation

              ! OpenBao is sealed: it could not open its data with the key that it has. Its Secret ehos-system/#{@seal} holds another key than the kit. ehosctl keeps that key under another name first.
                ehosctl then restarts OpenBao, and says whether it is unsealed.

              Write OpenBao's key of the kit, and restart OpenBao? [y/N] ==> Waiting for OpenBao to start
              ! governance runs with a wrong key of second factors: it does not read the phone that was added last.
                The Secret ehos-system/#{@factor} holds another key than the kit. ehosctl keeps that key under another name first.
                ehosctl then restarts governance, and asks it again. The console does not answer for a short time.

              Write the kit's key of second factors, and restart governance? [y/N] ==> Waiting for governance to start
              """}

    assert FakeKeyCluster.secrets(cluster) == %{
             @seal => %{"current" => @openbao_key},
             @factor => %{"second-factor-key" => @factor_key},
             @kept_seal => %{"current" => @other_openbao_key},
             @kept_factor => %{"second-factor-key" => @other_factor_key}
           }

    assert FakeKeyCluster.changes(cluster) == [
             "create",
             "patch #{@seal}",
             "rollout deployment/ehos-openbao",
             "create",
             "patch #{@factor}",
             "rollout deployment/ehos-governance"
           ]
  end

  test "with --json, names each Secret and how it ended, and neither a key nor its hash", %{
    sealed: file
  } do
    cluster()
    answer(["y", "y"])
    {0, stdout, _stderr} = restore(file, ["--json"])

    assert %{
             "installation" => "office",
             "keys" => [
               %{
                 "name" => "openbao",
                 "secret" => "ehos-system/" <> @seal,
                 "result" => "restored",
                 "kept" => ["ehos-system/" <> @kept_seal]
               },
               %{
                 "name" => "second-factor",
                 "secret" => "ehos-system/" <> @factor,
                 "result" => "restored",
                 "kept" => ["ehos-system/" <> @kept_factor]
               }
             ]
           } == JSON.decode!(stdout)
  end

  test "a second run changes nothing, and asks nothing", %{sealed: file} do
    cluster = cluster()
    answer(["y", "y"])
    {0, _stdout, _stderr} = restore(file)
    changes = FakeKeyCluster.changes(cluster)

    answer([])
    {0, stdout, "Installation: office, from --installation\n\n"} = restore(file)
    assert stdout =~ "office has the keys of the recovery kit already."
    refute stdout =~ "keeps each key that ehosctl replaced"
    assert FakeKeyCluster.changes(cluster) == changes
  end

  describe "OpenBao's key" do
    test "of an unsealed OpenBao is written with no restart, which alone tests it", %{
      sealed: file
    } do
      cluster = cluster(%{data_key: @other_openbao_key} |> right_factor())
      answer(["y"])

      {0, stdout, stderr} = restore(file)
      assert stderr =~ "OpenBao is unsealed: it works with the key that it started with."
      assert stderr =~ "Only a restart tests the new key."
      assert stderr =~ "Write OpenBao's key of the kit? [y/N]"
      assert stdout =~ "ehosctl did not restart OpenBao"
      assert FakeKeyCluster.changes(cluster) == ["create", "patch #{@seal}"]
      assert FakeKeyCluster.secrets(cluster)[@kept_seal] == %{"current" => @other_openbao_key}
    end

    test "that the Secret holds already needs only a restart", %{sealed: file} do
      cluster =
        cluster(
          %{secrets: %{@seal => %{"current" => @openbao_key}, @factor => factor(@factor_key)}}
          |> right_factor()
        )

      answer(["y"])
      {0, _stdout, stderr} = restore(file)
      assert stderr =~ "Restart OpenBao? [y/N]"
      assert FakeKeyCluster.changes(cluster) == ["rollout deployment/ehos-openbao"]
    end

    test "that does not open the data leaves OpenBao sealed, and is not taken back", %{
      sealed: file
    } do
      cluster = cluster(%{data_key: :binary.copy(<<1>>, 32)} |> right_factor())
      answer(["y"])

      {1, "", stderr} = restore(file)
      assert stderr =~ "is still sealed: the key does not open OpenBao's data."
      assert stderr =~ "ehosctl kept what it replaced in ehos-system/#{@kept_seal}."
      assert FakeKeyCluster.secrets(cluster)[@seal] == %{"current" => @openbao_key}

      assert FakeKeyCluster.changes(cluster) ==
               ["create", "patch #{@seal}", "rollout deployment/ehos-openbao"]
    end

    test "with an OpenBao that does not start, says to run the command again", %{sealed: file} do
      cluster(%{starts?: false} |> right_factor())
      answer(["y"])
      {1, "", stderr} = restore(file)
      assert stderr =~ "OpenBao did not start in 3 minutes. Run the command again"
    end

    test "stays when the answer is no, and the other key is still asked", %{sealed: file} do
      cluster = cluster()
      answer(["n", "y"])
      {1, "", stderr} = restore(file, ["--json"])
      json = stderr |> String.split("\n") |> Enum.find(&String.starts_with?(&1, "{"))
      assert %{"error" => error} = JSON.decode!(json)
      assert error["message"] =~ "ehosctl did not change OpenBao's key, as you answered."
      assert [%{"result" => "declined"}, %{"result" => "restored"}] = error["keys"]

      assert FakeKeyCluster.secrets(cluster)[@seal] == %{"current" => @other_openbao_key}
    end

    test "makes a missing Secret, with the marks by which Helm owns it", %{sealed: file} do
      cluster = cluster(missing_seal(%{mounted: %{"current" => @openbao_key}}))
      answer(["y"])

      {0, _stdout, stderr} = restore(file)
      assert stderr =~ "Its Secret ehos-system/#{@seal} is not in the cluster."
      refute stderr =~ "last copy"
      assert FakeKeyCluster.secrets(cluster)[@seal] == %{"current" => @openbao_key}

      assert FakeKeyCluster.metadata(cluster, @seal) == %{
               "labels" => %{
                 "app.kubernetes.io/managed-by" => "Helm",
                 "app.kubernetes.io/name" => "ehos",
                 "app.kubernetes.io/instance" => "ehos",
                 "app.kubernetes.io/part-of" => "ehos",
                 "app.kubernetes.io/component" => "openbao"
               },
               "annotations" => %{
                 "meta.helm.sh/release-name" => "ehos",
                 "meta.helm.sh/release-namespace" => "ehos-system",
                 "helm.sh/resource-policy" => "keep"
               }
             }

      assert FakeKeyCluster.changes(cluster) == ["create"]
    end

    test "keeps the last copy, on the server, before it makes the Secret", %{sealed: file} do
      cluster = cluster(missing_seal(%{mounted: %{"current" => @other_openbao_key}}))
      answer(["y"])

      {0, stdout, stderr} = restore(file)

      assert stderr =~
               "OpenBao's pod holds the last copy of its key, which is not the same as the kit's."

      assert stdout =~ "ehos-system/#{@kept_seal}"
      assert FakeKeyCluster.changes(cluster) == ["keep #{@kept_seal}", "create"]
      assert FakeKeyCluster.secrets(cluster)[@kept_seal] == %{"current" => @other_openbao_key}
    end

    test "goes in, and OpenBao starts, where neither the Secret nor the pod's file is there", %{
      sealed: file
    } do
      cluster = cluster(missing_seal(%{openbao: %{key: nil, running?: false}}))
      answer(["y"])

      {0, _stdout, stderr} = restore(file)

      assert stderr =~
               "OpenBao does not run. Its Secret ehos-system/#{@seal} is not in the cluster."

      refute stderr =~ "last copy"
      assert FakeKeyCluster.changes(cluster) == ["create", "rollout deployment/ehos-openbao"]
    end

    test "keeps a previous key that only the pod has", %{sealed: file} do
      mounted = %{"current" => @openbao_key, "previous" => @other_openbao_key}
      cluster = cluster(missing_seal(%{mounted: mounted}))
      answer(["y"])
      {0, _stdout, _stderr} = restore(file)
      kept = KeySecret.kept_name(@seal, mounted)
      assert FakeKeyCluster.secrets(cluster)[kept] == mounted
    end

    test "is not called wrong when OpenBao stops answering after one sealed answer", %{
      sealed: file
    } do
      cluster = cluster(right_factor(%{data_key: :binary.copy(<<1>>, 32)}))
      answer(["y"])

      stub(Ehosctl.CommandRunnerMock, :run_bounded, fn program, args, _timeout ->
        restarted? = "rollout deployment/ehos-openbao" in FakeKeyCluster.changes(cluster)

        if restarted? and "bao" in args and Process.put(:asked, true),
          do: {:error, :timeout},
          else: FakeKeyCluster.run(cluster, program, args)
      end)

      {1, "", stderr} = restore(file)
      refute stderr =~ "is still sealed"
      assert stderr =~ "OpenBao did not start in 3 minutes."
    end

    test "that is written and not tested by a restart is still untested at a second run", %{
      sealed: file
    } do
      cluster(right_factor(%{data_key: @other_openbao_key}))
      answer(["y"])
      {0, _stdout, _stderr} = restore(file)
      {0, stdout, _stderr} = restore(file)
      assert stdout =~ "only a restart tests this one."
    end

    test "is not written when the last copy could not be kept", %{sealed: file} do
      cluster = cluster(missing_seal(%{mounted: %{"current" => @other_openbao_key}}))
      FakeKeyCluster.change(cluster, &%{&1 | fail: %{"keep" => {"", 1}}})
      answer(["y"])

      {1, "", stderr} = restore(file)
      assert stderr =~ "#{@kept_seal} does not hold the key that ehosctl has to keep there."
      refute Map.has_key?(FakeKeyCluster.secrets(cluster), @seal)
    end

    test "says in the question that the last copy cannot be read", %{sealed: file} do
      for unread <- [%{ssh?: false}, %{mounted: nil}] do
        cluster = cluster(missing_seal(unread))
        answer(["n"])
        {1, "", stderr} = restore(file)

        assert stderr =~
                 "ehosctl could not read it on the server, for which it needs the state passphrase and your SSH key. If you continue, that copy is lost."

        assert FakeKeyCluster.changes(cluster) == []
      end
    end

    test "is not written when another person changed the Secret meanwhile", %{sealed: file} do
      cluster = cluster(right_factor(%{}))
      theirs = %{"current" => :binary.copy(<<3>>, 32)}
      answer([fn -> FakeKeyCluster.put(cluster, @seal, theirs) end])

      {1, "", stderr} = restore(file)
      assert stderr =~ "OpenBao or its Secret changed while ehosctl waited for your answer."
      assert FakeKeyCluster.secrets(cluster)[@seal] == theirs
      assert FakeKeyCluster.changes(cluster) == []
    end

    test "is not written when EHOS changed where it reads its keys meanwhile", %{sealed: file} do
      cluster = cluster(right_factor(%{}))
      values = ~s({"secrets":{"seal":{"currentKeyId":"ehos-2"}}})
      answer([fn -> FakeKeyCluster.change(cluster, &%{&1 | values: values}) end])

      {1, "", stderr} = restore(file)
      assert stderr =~ "EHOS changed while ehosctl waited for your answer"
      assert FakeKeyCluster.changes(cluster) == []
    end

    # With OpenBao sealed, nobody can finish a change of the role that failed.
    test "is written when only the role ei changed meanwhile, or in a change that failed", %{
      sealed: file
    } do
      seal = ~s("secrets":{"seal":{"currentKeyId":"ehos-1"}})
      ei = ~s({#{seal},"ei":{"enabled":true,"pseudonymKey":{"existingSecret":"our-pseudonyms"}}})

      # Kubernetes takes no Secret of this name, and Helm keeps it in the values all the same.
      odd = String.replace(ei, "our-pseudonyms", "Our_Pseudonyms")

      for {state, meanwhile} <- [
            {%{}, %{values: ei}},
            {%{later: ei}, %{}},
            {%{values: odd}, %{}},
            {%{later: odd}, %{}},
            {%{}, %{values: odd}}
          ] do
        cluster = cluster(right_factor(state))
        answer([fn -> FakeKeyCluster.change(cluster, &Map.merge(&1, meanwhile)) end])

        {0, stdout, _stderr} = restore(file)
        assert stdout =~ "The Secret ehos-system/#{@seal} holds OpenBao's key of the kit."
        assert FakeKeyCluster.secrets(cluster)[@seal] == %{"current" => @openbao_key}
      end
    end

    test "with no OpenBao answer, changes nothing", %{sealed: file} do
      cluster = cluster(%{fail: %{"exec" => {"error: unable to upgrade connection\n", 1}}})
      {1, "", stderr} = restore(file)
      assert stderr =~ "OpenBao runs, but does not say whether it is sealed."
      assert FakeKeyCluster.changes(cluster) == []
    end
  end

  describe "the ids of OpenBao's keys" do
    test "that differ stop the command before any change, and show both sets", %{sealed: file} do
      cluster = cluster()

      mock_age(
        kit("ehos-2", [
          %RecoveryKey{name: "openbao-previous", id: "ehos-1", bytes: @other_openbao_key}
        ])
      )

      {1, "", stderr} = restore(file)
      assert stderr =~ "The kit has the current key ehos-2 and the previous key ehos-1."

      assert stderr =~
               "The installation office has the current key ehos-1 and no id of a previous key."

      assert stderr =~ "First put the keys in, then set the ids"
      assert stderr =~ "tar -xzOf - ehos-keys.d/openbao-current"
      assert stderr =~ "tar -xzOf - ehos-keys.d/openbao-previous"
      refute stderr =~ "make sure of both ids"
      assert FakeKeyCluster.changes(cluster) == []
    end

    test "are not trusted where the kit has a previous key with no id", %{sealed: file} do
      previous = %RecoveryKey{name: "openbao-previous", id: nil, bytes: @other_openbao_key}
      mock_age(kit("ehos-2", [previous]))
      cluster()
      {1, "", stderr} = restore(file)
      assert stderr =~ "the id of its current key can be wrong: make sure of both ids"

      cluster(%{data_key: :binary.copy(<<1>>, 32)} |> right_factor())
      mock_age(kit("ehos-1", [previous]))
      answer(["y"])
      {1, "", stderr} = restore(file)

      assert [_before, _question, _after] =
               String.split(stderr, "The kit holds a previous key with no id")
    end
  end

  describe "the key of second factors" do
    test "stays when governance runs with another that is right", %{sealed: file} do
      cluster = cluster(unsealed(%{check: fn _key -> {"second_factor_key: right\n", 0} end}))
      {1, "", stderr} = restore(file)

      assert stderr =~
               "governance runs with another key of second factors than the kit's, and that key is right"

      assert FakeKeyCluster.changes(cluster) == []
    end

    test "that only governance still holds has a command that puts it back", %{sealed: file} do
      cluster =
        cluster(
          unsealed(%{
            secrets: %{@seal => %{"current" => @openbao_key}},
            check: fn _key -> {"second_factor_key: right\n", 0} end
          })
        )

      {1, "", stderr} = restore(file)
      assert stderr =~ "Do not restart governance"
      assert stderr =~ "printenv SECOND_FACTOR_KEY"
      assert stderr =~ ~s("meta.helm.sh/release-name":"ehos")
      assert FakeKeyCluster.changes(cluster) == []
    end

    test "that proves nothing is asked with the reason, and says so after", %{sealed: file} do
      for {answer, before, later} <- [
            {{"second_factor_key: no_phone\n", 0}, "Nobody has a phone in EHOS",
             "Nobody has a phone, so nothing proves that the key is right."},
            {{"** (UndefinedFunctionError) function Ehos.Release.check…\n", 1},
             "This EHOS cannot say whether its key of second factors is right, so ehosctl cannot check the key.",
             "This EHOS cannot check the key, so nothing proves that it is right."},
            {{"** (DBConnection.ConnectionError) #{@factor_key}\n", 1},
             "governance did not say whether its key of second factors is right",
             "governance did not say whether the key is right."}
          ] do
        cluster = cluster(unsealed(%{check: fn _key -> answer end}))
        answer(["y"])
        {0, stdout, stderr} = restore(file)
        assert stderr =~ before
        assert stdout =~ later
        assert FakeKeyCluster.secrets(cluster)[@factor] == factor(@factor_key)
      end
    end

    test "that only governance runs with is kept before a restart, whatever its Secret holds", %{
      sealed: file
    } do
      third = Base.encode64(:binary.copy(<<7>>, 32))
      kept = KeySecret.kept_name(@factor, %{"second-factor-key" => third})
      old = fn _key -> {"** (UndefinedFunctionError)\n", 1} end

      for {secret, also} <- [
            {factor(@other_factor_key), [@kept_factor]},
            {factor(@factor_key), []},
            {%{}, []}
          ] do
        cluster =
          cluster(
            unsealed(%{
              secrets: %{@seal => %{"current" => @openbao_key}, @factor => secret},
              governance: %{key: third, running?: true},
              check: old
            })
          )

        answer(["y"])
        {0, stdout, stderr} = restore(file)
        assert stderr =~ "governance runs with a key that is not in its Secret"
        secrets = FakeKeyCluster.secrets(cluster)
        assert secrets[kept] == factor(third)
        assert Enum.sort(Map.keys(secrets)) == Enum.sort([@seal, @factor, kept | also])
        for name <- [kept | also], do: assert(stdout =~ name)
      end
    end

    test "that governance runs with already goes in its Secret with no restart", %{sealed: file} do
      cluster =
        cluster(
          unsealed(%{
            secrets: %{@seal => %{"current" => @openbao_key}},
            governance: %{key: @factor_key, running?: true},
            check: fn _key -> {"second_factor_key: no_phone\n", 0} end
          })
        )

      answer(["y"])
      {0, stdout, stderr} = restore(file)
      assert stderr =~ "governance runs with the key of the kit already."
      assert stdout =~ "Nobody has a phone, so nothing proves that the key is right."
      assert FakeKeyCluster.changes(cluster) == ["create"]
    end

    test "that governance runs with and that is wrong is not written over another", %{
      sealed: file
    } do
      cluster =
        cluster(
          unsealed(%{
            governance: %{key: @factor_key, running?: true},
            check: fn _key -> {"second_factor_key: wrong\n", 0} end
          })
        )

      {1, "", stderr} = restore(file)
      assert stderr =~ "The Secret ehos-system/#{@factor} holds another key than the kit."
      assert FakeKeyCluster.changes(cluster) == []
    end

    test "that is right and that ehosctl cannot read is never called the kit's", %{sealed: file} do
      for secret <- [
            %{},
            %{@factor => factor(@factor_key)},
            %{@factor => factor(@other_factor_key)}
          ] do
        cluster =
          cluster(
            unsealed(%{
              secrets: Map.put(secret, @seal, %{"current" => @openbao_key}),
              governance: %{key: @other_factor_key, running?: true},
              check: fn _key -> {"second_factor_key: right\n", 0} end
            })
          )

        stub(Ehosctl.CommandRunnerMock, :run_bounded, fn program, args, _timeout ->
          if Enum.any?(args, &(&1 =~ "sha256")),
            do: {:error, :timeout},
            else: FakeKeyCluster.run(cluster, program, args)
        end)

        {1, "", stderr} = restore(file)
        assert stderr =~ "ehosctl could not read which key it is"
        assert stderr =~ "Do not restart governance"
        assert FakeKeyCluster.changes(cluster) == []
      end
    end

    test "that a stopped run wrote needs only a restart", %{sealed: file} do
      cluster =
        cluster(
          unsealed(%{
            secrets: %{@seal => %{"current" => @openbao_key}, @factor => factor(@factor_key)}
          })
        )

      answer(["y"])
      {0, stdout, stderr} = restore(file)
      assert stderr =~ "holds the key of the kit already, but governance did not start with it."
      assert stderr =~ "Restart governance? [y/N]"
      assert FakeKeyCluster.changes(cluster) == ["create", "rollout deployment/ehos-governance"]
      assert stdout =~ @kept_factor
    end

    test "that is wrong after the restart is said, and is not taken back", %{sealed: file} do
      cluster = cluster(unsealed(%{check: fn _key -> {"second_factor_key: wrong\n", 0} end}))
      answer(["y"])
      {1, "", stderr} = restore(file)
      assert stderr =~ "The key does not read the phone that was added last."
      assert stderr =~ "ehosctl kept what it replaced in ehos-system/#{@kept_factor}."
      assert FakeKeyCluster.secrets(cluster)[@factor] == factor(@factor_key)

      # Another run has nothing to do that would help.
      changes = FakeKeyCluster.changes(cluster)
      answer([])
      {1, "", stderr} = restore(file)

      assert stderr =~
               "governance runs with the kit's key of second factors already, and the key does not read the phone"

      assert FakeKeyCluster.changes(cluster) == changes
    end

    test "of a Secret that is gone is kept from governance first", %{sealed: file} do
      cluster = cluster(unsealed(%{secrets: %{@seal => %{"current" => @openbao_key}}}))
      answer(["y"])
      {0, stdout, stderr} = restore(file)

      assert stderr =~
               "governance runs with a key that is not in its Secret, and has the last copy."

      assert stdout =~ "ehos-system/#{@kept_factor}"

      assert FakeKeyCluster.secrets(cluster) == %{
               @seal => %{"current" => @openbao_key},
               @factor => factor(@factor_key),
               @kept_factor => factor(@other_factor_key)
             }

      assert FakeKeyCluster.metadata(cluster, @factor)["labels"]["app.kubernetes.io/component"] ==
               "governance"
    end

    test "with a governance that does not start, says to run the command again", %{sealed: file} do
      cluster(unsealed(%{starts?: false}))
      answer(["y"])
      {1, "", stderr} = restore(file)
      assert stderr =~ "governance did not start in 5 minutes. Run the command again"
    end
  end

  # A key that leaked and was replaced can be in the kit, and only EHOS knows which key it took last.
  describe "the pseudonym key of the role ei" do
    setup do
      mock_age(
        kit("ehos-1", [%RecoveryKey{name: "ei-pseudonym", id: nil, bytes: @pseudonym_key}])
      )

      :ok
    end

    test "that its Secret holds already is in place", %{sealed: file} do
      own =
        ~s({"secrets":{"seal":{"currentKeyId":"ehos-1"}},) <>
          ~s("ei":{"pseudonymKey":{"existingSecret":"our-pseudonyms"}}})

      for {name, state} <- [{@pseudonym, %{}}, {"our-pseudonyms", %{values: own}}] do
        cluster = others_in_place(%{name => %{"key" => @pseudonym_key}}, state)
        answer([])

        {0, stdout, _stderr} = restore(file)
        assert stdout =~ "office has the keys of the recovery kit already."

        assert stdout =~
                 "The Secret ehos-system/#{name} holds the pseudonym key of the kit already. The " <>
                   "role ei reads it only when it starts."

        refute stdout =~ "The kit holds no pseudonym key"

        assert FakeKeyCluster.changes(cluster) == []
      end
    end

    test "that its Secret does not hold is not written, and is named", %{sealed: file} do
      role = ~s("ei":{"enabled":true,"pseudonymKey":{"existingSecret":""}})
      on = %{values: ~s({"secrets":{"seal":{"currentKeyId":"ehos-1"}},#{role}})}
      other = %{@pseudonym => %{"key" => @other_pseudonym_key}}

      keep_off =
        "If EHOS took the key of the kit last, keep the role ei off until that key is back."

      last_copy =
        "The pods of the role ei can be the only place that still has it. Copy it from there " <>
          "first, as the page of this command says. Before that, do not stop or restart the " <>
          "role, and do not run `ehosctl install`, `ehosctl upgrade` or `helm upgrade`. Do not " <>
          "change the list of databases outside the installation either."

      for {secret, state, first} <- [
            {%{}, %{}, keep_off},
            {other, %{}, keep_off},
            {other, on,
             "If EHOS took the key of the kit last, turn the role ei off until that key is back, " <>
               "as the page of `ehosctl install` says."},
            {%{}, on, last_copy},
            {%{@pseudonym => %{"key" => ""}}, on, last_copy},
            # The pods can still run with the key from before EHOS could read none there.
            {%{@pseudonym => %{"key" => "\n"}}, on, last_copy},
            {%{@pseudonym => %{"key" => "short"}}, on, last_copy}
          ] do
        cluster = others_in_place(secret, state)
        answer([])

        {1, "", stderr} = restore(file)
        assert stderr =~ "ehosctl did not put every key of the recovery kit in place in office."

        assert stderr =~
                 "The Secret ehos-system/#{@pseudonym} does not hold the pseudonym key of the kit. " <>
                   "This command does not write that key, because it cannot see which key EHOS " <>
                   "took last. #{first} The page of `ehosctl server recovery-kit` says how to put " <>
                   "the key of the kit back by hand. If you replaced that key on purpose, do not " <>
                   "put it back. ehosctl restored no data. Restore OpenBao's snapshot and the " <>
                   "databases by hand"

        {1, "", stderr} = restore(file, ["--json"])
        assert %{"error" => %{"keys" => keys}} = JSON.decode!(stderr)

        assert List.last(keys) == %{
                 "name" => "ei-pseudonym",
                 "secret" => "ehos-system/#{@pseudonym}",
                 "result" => "refused",
                 "kept" => []
               }

        assert FakeKeyCluster.changes(cluster) == []
      end
    end

    test "whose Secret has a name that ehosctl cannot read is not compared, and says so", %{
      sealed: file
    } do
      for {runs?, first} <- [
            {false,
             "If EHOS took the key of the kit last, keep the role ei off until that key is back."},
            {true,
             "The pods of the role ei can be the only place that still has it. Copy it from there " <>
               "first, as the page of this command says. Before that, do not stop or restart the " <>
               "role, and do not run `ehosctl install`, `ehosctl upgrade` or `helm upgrade`. Do not " <>
               "change the list of databases outside the installation either."}
          ] do
        values =
          ~s({"secrets":{"seal":{"currentKeyId":"ehos-1"}},"ei":{"enabled":#{runs?},) <>
            ~s("pseudonymKey":{"existingSecret":"Our_Pseudonyms"}}})

        cluster = others_in_place(%{}, %{values: values})
        answer([])

        {1, "", stderr} = restore(file)
        assert stderr =~ "The Secret ehos-system/#{@seal} holds OpenBao's key of the kit already"

        assert stderr =~
                 "ehosctl cannot read which Secret the role ei takes the pseudonym key from, so " <>
                   "it did not look for the key of the kit there. This command does not write " <>
                   "that key. #{first} The page of `ehosctl server recovery-kit` says how to put " <>
                   "the key of the kit back by hand, and how to name its Secret with Helm. If you " <>
                   "replaced that key on purpose, do not put it back. ehosctl restored no data."

        {1, "", stderr} = restore(file, ["--json"])
        assert %{"error" => %{"keys" => keys}} = JSON.decode!(stderr)

        assert List.last(keys) == %{
                 "name" => "ei-pseudonym",
                 "secret" => nil,
                 "result" => "refused",
                 "kept" => []
               }

        assert FakeKeyCluster.changes(cluster) == []
      end
    end

    test "is not the last step while another key is not in place", %{sealed: file} do
      cluster()
      answer(["n", "n"])

      {1, "", stderr} = restore(file)
      assert stderr =~ "does not hold the pseudonym key of the kit."
      refute stderr =~ "ehosctl restored no data."
    end
  end

  test "a kit of another installation is said in each question, with both names", %{sealed: file} do
    cluster()
    mock_age(kit("ehos-1", [], "warsaw"))
    answer(["n", "n"])
    {1, "", stderr} = restore(file)

    assert [_before, _openbao, _factor] =
             String.split(
               stderr,
               "The recovery kit is of the installation warsaw, and you restore its keys into office."
             )
  end

  test "leaves a Secret that the company made, and prints a command that puts no key in a file, an argument or the environment",
       %{sealed: file} do
    values =
      ~s({"secrets":{"seal":{"currentKeyId":"ehos-1","existingSecret":"our-seal"}},) <>
        ~s("governance":{"secondFactorKey":{"existingSecret":"our-factor"}}})

    secrets = %{"our-seal" => %{"current" => @other_openbao_key}}
    cluster = cluster(%{values: values, secrets: secrets})
    {1, "", stderr} = restore(file)

    assert stderr =~ "Your own Secret ehos-system/our-seal is where EHOS reads OpenBao's key"

    assert stderr =~
             "Your own Secret ehos-system/our-factor is where EHOS reads the key of second factors"

    assert FakeKeyCluster.changes(cluster) == []

    [seal, factor] = for "  (unset " <> _rest = line <- String.split(stderr, "\n"), do: line

    kubectl =
      "kubectl --kubeconfig #{Shell.word(Path.dirname(file) <> "/.ehos/office/kubeconfig")} --context ehos-office -n ehos-system"

    assert String.trim(seal) ==
             "(unset current version data; set +ax -o pipefail; " <>
               "current=$(age -d #{Shell.word(file)} | tar -xzOf - ehos-keys.d/openbao-current | base64) && " <>
               ~s([ -n "$current" ] && ) <>
               "version=$(#{kubectl} get secret our-seal -o jsonpath='{.metadata.resourceVersion}') && " <>
               "data=$(#{kubectl} get secret our-seal -o jsonpath='{.data}') && " <>
               ~s([ -n "$data" ] && ) <>
               ~s(printf '{"apiVersion":"v1","kind":"Secret","metadata":{"name":"our-seal-before-restore","namespace":"ehos-system"},"data":%s}' "$data" | #{kubectl} create -f - && ) <>
               ~s(printf '{"metadata":{"resourceVersion":"%s"},"data":{"current":"%s"}}' "$version" "$current" | #{kubectl} patch secret our-seal --type merge --patch-file /dev/stdin\))

    refute factor =~ "app.kubernetes.io"
    assert factor =~ ~s("name":"our-factor")
    assert factor =~ "create -f -)"
  end

  test "a Secret of the company's own that holds the key of the kit already is in place", %{
    sealed: file
  } do
    values =
      ~s({"secrets":{"seal":{"currentKeyId":"ehos-1","existingSecret":"our-seal"}},) <>
        ~s("governance":{"secondFactorKey":{"existingSecret":"our-factor"}}})

    secrets = %{
      "our-seal" => %{"current" => @openbao_key, "other" => "x"},
      "our-factor" => factor(@factor_key)
    }

    cluster(%{values: values, secrets: secrets})
    {0, stdout, _stderr} = restore(file)

    assert stdout =~
             "Your own Secret ehos-system/our-seal holds OpenBao's key of the kit already."

    refute stdout =~ "(unset"
  end

  test "Helm that does not answer while the Lease is held stops before the key is written", %{
    sealed: file,
    lease: lease
  } do
    cluster = cluster()
    answer(["y"])

    # Before the question Helm answers at once. While the Lease is held, the first read takes 45
    # seconds, so the next one gets what is left of the one minute that both have.
    stub(Ehosctl.CommandRunnerMock, :run_bounded, fn program, args, timeout ->
      held? = FakeLease.lease(lease) != nil

      cond do
        program == "helm" and held? and timeout <= 15_000 ->
          {:error, :timeout}

        program == "helm" and held? ->
          :ok = Ehosctl.Clock.current().sleep(45_000)
          FakeKeyCluster.run(cluster, program, args)

        true ->
          FakeKeyCluster.run(cluster, program, args)
      end
    end)

    {1, "", stderr} = restore(file)

    assert stderr =~ "`helm` did not get an answer from the cluster in the time that it has."
    assert stderr =~ "ehosctl did not change this key."
    assert FakeKeyCluster.changes(cluster) == []
  end

  test "a Lease that another run took while the old key was kept stops before the write", %{
    sealed: file,
    lease: lease
  } do
    cluster = cluster()
    answer(["y"])

    # The clock of this computer still says that the Lease is held, as after a Mac slept.
    stub(Ehosctl.CommandRunnerMock, :run, fn program, args ->
      answered = FakeKeyCluster.run(cluster, program, args)
      if program == "kubectl" and "create" in args, do: FakeLease.taken(lease, "abc other@desk")
      answered
    end)

    {1, "", stderr} = restore(file)

    assert stderr =~
             "This run lost the installation's Lease, and another ehosctl command may run now. " <>
               "ehosctl kept the key that was there in ehos-system/#{@kept_seal}."

    assert FakeKeyCluster.changes(cluster) == ["create"]
  end

  test "a Lease that another run holds stops the key at hand alone", %{sealed: file} do
    cluster = cluster()

    taken = fn ->
      lease = %{
        holder: "anna@her-mac 0a1b2c3d",
        duration: 120,
        renewed: DateTime.utc_now(),
        version: "5"
      }

      stub(Ehosctl.ClusterLeaseMock, :read, fn _platform -> {:ok, lease} end)
    end

    answer(["y", taken])
    {1, "", stderr} = restore(file)
    assert stderr =~ "OpenBao started with it, and is unsealed."
    refute stderr =~ "ehosctl changed nothing"
    assert stderr =~ "ehosctl did not change this key"
    refute "rollout deployment/ehos-governance" in FakeKeyCluster.changes(cluster)
  end

  test "the server is reached on a connection of its own, not one the operator's SSH shares", %{
    sealed: file
  } do
    cluster = cluster(missing_seal(%{mounted: %{"current" => @other_openbao_key}}))
    test = self()
    answer(["y"])

    stub(Ehosctl.CommandRunnerMock, :run, fn program, args ->
      if program in ["ssh", "sh"], do: send(test, {:connected, "ControlPath=none" in args})
      FakeKeyCluster.run(cluster, program, args)
    end)

    {0, _stdout, _stderr} = restore(file)

    # Once for the hashes before the question, and once to keep the key.
    assert_received {:connected, true}
    assert_received {:connected, true}
    refute_received {:connected, _own?}
  end

  test "no path that kubectl is given is a file, but for the kubeconfig", %{sealed: file} do
    cluster =
      cluster(
        missing_seal(%{
          mounted: %{"current" => @other_openbao_key},
          check: &check/1,
          secrets: %{@factor => factor(@other_factor_key)},
          governance: %{key: @other_factor_key, running?: true}
        })
      )

    answer(["y", "y"])
    {0, _stdout, _stderr} = restore(file)

    calls = FakeKeyCluster.calls(cluster)
    given = for {"kubectl", args, files} <- calls, hd(args) in ["create", "patch"], do: files
    assert length(given) == 3
    for files <- given, do: assert([{_kubeconfig, :regular}, {_pipe, :other}] = files)

    for {_program, args, _files} <- calls, arg <- args, do: assert_no_key(arg)
  end

  test "an error of Kubernetes gives its reason alone, never what it printed", %{sealed: file} do
    for {verb, said} <- [
          {"create", "could not keep the key that it replaces"},
          {"patch", "could not write the Secret"},
          {"rollout", "could not restart ehos-openbao"}
        ] do
      forbidden = {"Error from server (Forbidden): #{Base.encode64(@openbao_key)}\n", 1}
      cluster(%{fail: %{verb => forbidden}})
      answer(["y", "n"])
      {1, "", stderr} = restore(file)
      assert stderr =~ said

      if verb == "rollout",
        do: assert(stderr =~ "holds OpenBao's key of the kit, but OpenBao can still run")

      if verb != "rollout", do: assert(stderr =~ "Kubernetes answered Forbidden.")

      if verb != "create",
        do: assert(stderr =~ @kept_seal)
    end
  end

  test "runs no program, and reads no cluster, where it cannot ask or the file is no kit", %{
    sealed: file
  } do
    not_a_kit = file <> ".ssh"
    File.write!(not_a_kit, "age-encryption.org/v1\n-> ssh-ed25519 abc\n")
    {2, "", stderr} = restore(not_a_kit)
    assert stderr =~ "is not a recovery kit"
    {2, "", stderr} = restore(file <> ".missing")
    assert stderr =~ "no such file or directory"

    stub(Ehosctl.TerminalMock, :input_terminal?, fn -> false end)
    {2, "", stderr} = restore(file)
    assert stderr =~ "it runs only at a terminal"
  end

  test "changes nothing when age does not open the file, or it holds no keys", %{sealed: file} do
    cluster = cluster()
    stub(Ehosctl.RunnerMock, :foreground, fn _age, _args, [] -> 1 end)
    {1, "", stderr} = restore(file)
    assert stderr =~ "age stopped with status 1: the file did not open. Check the passphrase."

    mock_age("not a kit")
    {1, "", stderr} = restore(file)
    assert stderr =~ "The file opened, but"
    assert stderr =~ "ehosctl changed nothing."
    assert FakeKeyCluster.changes(cluster) == []
  end

  test "asks for no passphrase when the cluster does not answer", %{sealed: file} do
    cluster(%{fail: %{"history" => {"Error: Kubernetes cluster unreachable\n", 1}}})
    stub(Ehosctl.RunnerMock, :foreground, fn _age, _args, [] -> flunk("age ran") end)
    {1, "", stderr} = restore(file)
    assert stderr =~ "ehosctl changed nothing."
  end

  test "refuses while another command holds the installation's lock", %{sealed: file, home: home} do
    cluster()

    Ehosctl.Server.with_lock(home, "office", fn ->
      {1, "", stderr} = restore(file)
      assert stderr =~ "Another ehosctl command runs for the installation office"
    end)
  end

  defp restore(file, args \\ []) do
    {code, stdout, stderr} =
      ehosctl(["server", "restore-keys", file, "--installation", "office" | args],
        runner: Ehosctl.CommandRunnerMock
      )

    assert_no_key(stdout)
    assert_no_key(stderr)
    {code, stdout, stderr}
  end

  defp assert_no_key(text) do
    for key <- @keys, shape <- [key, Base.encode64(key), sha256(key)] do
      assert :binary.match(text, shape) == :nomatch
    end
  end

  # OpenBao and governance run with the keys of the kit, and `secret` is all that differs.
  defp others_in_place(secret, state) do
    cluster(
      Map.merge(state, %{
        secrets:
          Map.merge(
            %{@seal => %{"current" => @openbao_key}, @factor => factor(@factor_key)},
            secret
          ),
        openbao: %{key: @openbao_key, running?: true},
        governance: %{key: @factor_key, running?: true}
      })
    )
  end

  # Sealed by a wrong key, with governance on another key than its phones': both keys go in.
  defp cluster(state \\ %{}) do
    cluster =
      %{
        secrets: %{
          @seal => %{"current" => @other_openbao_key},
          @factor => factor(@other_factor_key)
        },
        data_key: @openbao_key,
        openbao: %{key: @other_openbao_key, running?: true},
        governance: %{key: @other_factor_key, running?: true},
        check: &check/1
      }
      |> Map.merge(state)
      |> FakeKeyCluster.start()

    stub(Ehosctl.CommandRunnerMock, :run, &FakeKeyCluster.run(cluster, &1, &2))

    stub(Ehosctl.CommandRunnerMock, :run_bounded, fn program, args, _timeout ->
      FakeKeyCluster.run(cluster, program, args)
    end)

    stub(Ehosctl.CommandRunnerMock, :run_in, fn _dir, program, args ->
      FakeKeyCluster.run(cluster, program, args)
    end)

    stub(Ehosctl.CommandRunnerMock, :run_env, fn program, args, _env ->
      FakeKeyCluster.run(cluster, program, args)
    end)

    cluster
  end

  defp check(@factor_key), do: {"[info] started\nsecond_factor_key: right\n", 0}
  defp check(_other), do: {"second_factor_key: wrong\n", 0}

  # governance has the kit's key already, so the test is of OpenBao's alone.
  defp right_factor(state) do
    secrets = %{@seal => %{"current" => @other_openbao_key}, @factor => factor(@factor_key)}
    Map.merge(%{secrets: secrets, governance: %{key: @factor_key, running?: true}}, state)
  end

  # OpenBao works, and its Secret is gone.
  defp missing_seal(state) do
    Map.merge(
      %{
        secrets: %{@factor => factor(@factor_key)},
        governance: %{key: @factor_key, running?: true},
        openbao: %{key: @openbao_key, running?: true}
      },
      state
    )
  end

  # OpenBao has the kit's key already, so the test is of governance's alone.
  defp unsealed(state) do
    secrets = %{@seal => %{"current" => @openbao_key}, @factor => factor(@other_factor_key)}
    Map.merge(%{secrets: secrets, openbao: %{key: @openbao_key, running?: true}}, state)
  end

  defp factor(key), do: %{"second-factor-key" => key}

  defp kit(id \\ "ehos-1", more \\ [], installation \\ "office") do
    keys =
      [%RecoveryKey{name: "openbao-current", id: id, bytes: @openbao_key}] ++
        more ++ [%RecoveryKey{name: "second-factor", id: nil, bytes: @factor_key}]

    dir = Path.join(System.tmp_dir!(), "ehos-kit-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    for name <- ["installation.json", "server.tfvars.json"],
        do: File.write!(Path.join(dir, name), "{}")

    File.write!(Path.join(dir, "terraform.tfstate"), "state")
    manifest = %{"installation" => installation, "state_passphrase" => "correct horse battery"}
    {:ok, packed} = InstallationCopy.pack_kit(dir, installation, manifest, keys)
    packed
  end

  # What age would open.
  defp mock_age(packed) do
    stub(Ehosctl.RunnerMock, :foreground, fn _age, ["-d", "-o", pipe, _file], [] ->
      File.write!(pipe, packed)
      0
    end)
  end

  # The answers at the questions, each text or a function that changes something before a yes.
  defp answer(answers) do
    {:ok, left} = Agent.start_link(fn -> answers end)

    stub(Ehosctl.TerminalMock, :gets, fn "" ->
      left |> Agent.get_and_update(fn [next | rest] -> {next, rest} end) |> typed()
    end)
  end

  defp typed(answer) when is_binary(answer), do: answer <> "\n"

  defp typed(change) do
    change.()
    "y\n"
  end

  # The modules that `server up` kept, with which ehosctl reads the server's address.
  defp keep_release(installation) do
    release = Path.join(installation, "release")
    File.mkdir_p!(release)
    archive = Path.join(release, "ehos-modules.tar.gz")
    files = [{~c"deploy/tofu/gcp/main.tf", "# gcp\n"}]
    :ok = :erl_tar.create(String.to_charlist(archive), files, [:compressed])

    described = %{
      "schema" => "ehos.release/v1",
      "component" => "ehos",
      "version" => "0.6.0",
      "chart" => "oci://ghcr.io/empoweredhouse/charts/ehos@sha256:#{String.duplicate("a", 64)}",
      "modules" => %{"asset" => "ehos-modules.tar.gz", "sha256" => sha256(File.read!(archive))}
    }

    File.write!(Path.join(release, "release.json"), JSON.encode!(described))
  end

  defp sha256(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)
end
