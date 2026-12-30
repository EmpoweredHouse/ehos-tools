defmodule EhosPlatform.RecoveryKeyTest do
  use ExUnit.Case, async: true

  import Hammox

  alias EhosPlatform.CommandRunnerMock
  alias EhosPlatform.Install
  alias EhosPlatform.RecoveryKey

  doctest RecoveryKey

  setup :verify_on_exit!

  @moduletag :tmp_dir

  # Bytes that are no text, as the chart makes OpenBao's key.
  @current <<0, 255, 10, 13, 200>> <> :binary.copy(<<7>>, 27)
  @previous :binary.copy(<<128>>, 32)
  # The chart keeps the key of second factors as Base64 text, and the kit those bytes.
  @second_factor Base.encode64(:binary.copy(<<9>>, 32))
  # And the pseudonym key of the role `ei`.
  @pseudonym Base.encode64(:binary.copy(<<11>>, 32))

  @values %{
    "secrets" => %{
      "seal" => %{"existingSecret" => "", "currentKeyId" => "ehos-1", "previousKeyId" => ""}
    },
    "governance" => %{"secondFactorKey" => %{"existingSecret" => ""}}
  }

  setup %{tmp_dir: tmp_dir} do
    home = Path.join(tmp_dir, "ehos")
    File.mkdir_p!(Path.join(home, "acme"))
    File.write!(Path.join([home, "acme", "kubeconfig"]), "{}")

    %{
      opts: [
        server_command: "ehosctl server",
        name_option: "--name",
        runner: CommandRunnerMock,
        home: home,
        name: "acme"
      ]
    }
  end

  test "a caller that needs some of the names alone is not refused for another one", %{opts: opts} do
    later = Map.put(@values, "ei", ei(true, "own-pseudonyms"))
    mock_cluster([{1, "deployed", @values}, {2, "failed", later}], %{})
    read = &Install.recovery_key_secrets(opts ++ [same: &1])

    assert {:ok, %{seal: "ehos-openbao-seal", pseudonym: "ehos-ei-pseudonym-key"}} =
             read.([:seal, :current_id, :previous_id, :second_factor])

    assert {:error, message} = read.([:seal, :pseudonym])
    assert message =~ "revision 2 of Helm, names another Secret or id"
  end

  test "a caller that needs some of the names alone is not refused for another that cannot be read",
       %{opts: opts} do
    odd = Map.put(@values, "ei", ei(true, "Own_Pseudonyms"))
    read = &Install.recovery_key_secrets(opts ++ [same: &1])

    for {revisions, pseudonym} <- [
          {[{1, "deployed", odd}], :unreadable},
          {[{1, "deployed", @values}, {2, "failed", odd}], "ehos-ei-pseudonym-key"}
        ] do
      mock_cluster(revisions, %{})

      assert {:ok, %{seal: "ehos-openbao-seal", pseudonym: ^pseudonym}} =
               read.([:seal, :current_id, :previous_id, :second_factor])

      assert {:error, message} = read.([:seal, :pseudonym])
      assert message =~ "cannot be read exactly from the Helm release ehos"
    end
  end

  describe "read/1" do
    test "gives the exact bytes of the chart's keys, with the id of OpenBao's", %{opts: opts} do
      mock_cluster([{1, "deployed", @values}], %{
        "ehos-openbao-seal" => %{"current" => @current},
        "ehos-governance-second-factor-key" => %{"second-factor-key" => @second_factor}
      })

      assert RecoveryKey.read(opts) ==
               {:ok,
                [
                  %RecoveryKey{name: "openbao-current", id: "ehos-1", bytes: @current},
                  %RecoveryKey{name: "second-factor", id: nil, bytes: @second_factor}
                ], nil}
    end

    test "reads the installation's own Secrets, and the previous key of a rotation",
         %{opts: opts} do
      mock_cluster([{1, "superseded", @values}, {2, "deployed", own_values()}], %{
        "own-seal" => %{"current" => @current, "previous" => @previous},
        "own-factors" => %{"second-factor-key" => @second_factor}
      })

      assert RecoveryKey.read(opts) ==
               {:ok,
                [
                  %RecoveryKey{name: "openbao-current", id: "key-2", bytes: @current},
                  %RecoveryKey{name: "openbao-previous", id: "key-1", bytes: @previous},
                  %RecoveryKey{name: "second-factor", id: nil, bytes: @second_factor}
                ], nil}
    end

    test "gives a previous key that the chart is not given the id of", %{opts: opts} do
      mock_cluster([{1, "deployed", @values}], %{
        "ehos-openbao-seal" => %{"current" => @current, "previous" => @previous},
        "ehos-governance-second-factor-key" => %{"second-factor-key" => @second_factor}
      })

      {:ok, keys, nil} = RecoveryKey.read(opts)

      assert Enum.map(keys, &{&1.name, &1.id}) ==
               [{"openbao-current", "ehos-1"}, {"openbao-previous", nil}, {"second-factor", nil}]
    end

    test "takes an emptied previous field, which the chart names no id of, as none",
         %{opts: opts} do
      mock_cluster([{1, "deployed", @values}], %{
        "ehos-openbao-seal" => %{"current" => @current, "previous" => ""},
        "ehos-governance-second-factor-key" => %{"second-factor-key" => @second_factor}
      })

      {:ok, keys, nil} = RecoveryKey.read(opts)
      assert Enum.map(keys, & &1.name) == ["openbao-current", "second-factor"]
    end

    test "gives kubectl no name that is no Secret's, and takes no id that the chart refuses",
         %{opts: opts} do
      for {path, value} <- [
            {["secrets", "seal", "existingSecret"], "--server=x"},
            {["secrets", "seal", "currentKeyId"], "a b"},
            {["secrets", "seal", "previousKeyId"], "a b"},
            {["governance", "secondFactorKey", "existingSecret"], "--server=x"},
            {["ei", "pseudonymKey", "existingSecret"], "--server=x"},
            {["ei", "pseudonymKey", "existingSecret"], 1.0e30}
          ] do
        values = own_values() |> Map.put("ei", ei(false)) |> put_in(path, value)

        stub(CommandRunnerMock, :run_bounded, fn "helm", args, 60_000 ->
          helm(args, [{1, "deployed", values}])
        end)

        assert {:error, message} = RecoveryKey.read(opts)
        assert message =~ "cannot be read exactly from the Helm release ehos"
      end
    end

    test "gives the pseudonym key that the cluster has, whether the role ei runs or not",
         %{opts: opts} do
      for runs? <- [true, false],
          {own, name} <- [{"", "ehos-ei-pseudonym-key"}, {"own-pseudonyms", "own-pseudonyms"}] do
        mock_cluster(
          [{1, "deployed", Map.put(@values, "ei", ei(runs?, own))}],
          Map.put(chart_secrets(), name, %{"key" => @pseudonym})
        )

        assert {:ok, [_current, _second_factor, pseudonym], nil} = RecoveryKey.read(opts)
        assert pseudonym == %RecoveryKey{name: "ei-pseudonym", id: nil, bytes: @pseudonym}
      end
    end

    test "gives the other keys, and lacks none, where nothing says that there was a pseudonym key",
         %{opts: opts} do
      last_kit = %{"ehos-recovery-kit" => %{"second-factor-sha256" => hash(@second_factor)}}

      for values <- [@values, Map.put(@values, "ei", ei(false))], record <- [%{}, last_kit] do
        mock_cluster([{1, "deployed", values}], Map.merge(chart_secrets(), record))
        assert {:ok, [_current, _second_factor], nil} = RecoveryKey.read(opts)
      end
    end

    # A chart from before the role ignores the setting that turns it on. Helm can also keep the
    # defaults of such a chart in one that runs the role (`--reuse-values`).
    test "tells by the Deployment if the role ei runs, where the values have nothing for its key",
         %{opts: opts} do
      nothing = %{"enabled" => true}
      lacks = %{secret: "ehos-ei-pseudonym-key", empty: false, ei: true, own: false}

      for {ei, deployments, lacking} <- [
            {nothing, ["ehos-governance"], nil},
            {nothing, ["ehos-governance", "ehos-ei"], lacks},
            {nothing, :unread, lacks},
            # Values for the key are enough: a Deployment that somebody deleted comes back.
            {ei(true), ["ehos-governance"], lacks}
          ] do
        values = Map.put(@values, "ei", ei)
        mock_cluster([{1, "deployed", values}], chart_secrets(), deployments)
        assert {:ok, [_current, _second_factor], ^lacking} = RecoveryKey.read(opts)
      end
    end

    test "gives the other keys, and says what to do, where the pseudonym key must be there and is not",
         %{opts: opts} do
      own = "The cluster has no Secret ehos-system/own-pseudonyms, which holds the key."

      unusable =
        "The Secret ehos-system/own-pseudonyms has no key in its field `key`, or one that " <>
          "ehosctl does not take. EHOS needs at least 32 bytes there, without the spaces and line " <>
          "breaks around them. ehosctl takes at most 4096."

      chart = "The cluster has no Secret ehos-system/ehos-ei-pseudonym-key, which holds the key."

      # The chart's Secret was removed, or the release no longer names one of the installation's own.
      earlier_kit =
        "An earlier recovery kit holds the key. The cluster has no Secret " <>
          "ehos-system/ehos-ei-pseudonym-key, and the Helm release ehos names no other one. The " <>
          "key can still be in a Secret that the role used before, or in an earlier revision of Helm."

      record = %{"ehos-recovery-kit" => %{"ei-pseudonym-sha256" => hash(@pseudonym)}}

      for {ei, secrets, why, before_back} <- [
            {ei(true, "own-pseudonyms"), %{}, own, runs("the role cannot start without it.")},
            {ei(true, "own-pseudonyms"), %{"own-pseudonyms" => %{"key" => ""}}, unusable,
             runs("the role cannot start without it.")},
            {ei(true, "own-pseudonyms"), %{"own-pseudonyms" => %{"key" => "\n"}}, unusable,
             runs("the role cannot start without it.")},
            {ei(true), %{}, chart, runs("EHOS can then get another key.")},
            {ei(true), %{"ehos-ei-pseudonym-key" => %{"key" => "short"}},
             String.replace(unusable, "own-pseudonyms", "ehos-ei-pseudonym-key"),
             runs("EHOS can then get another key, or the role does not start.")},
            {ei(false, "own-pseudonyms"), %{}, own,
             "turn the role on: the role cannot start without it."},
            # The chart makes no key in a Secret that the release names, also one of the chart's name.
            {ei(false, "ehos-ei-pseudonym-key"), %{}, chart,
             "turn the role on: the role cannot start without it."},
            {ei(false), record, earlier_kit, "turn the role on: EHOS can then get another key."}
          ] do
        mock_cluster(
          [{1, "deployed", Map.put(@values, "ei", ei)}],
          Map.merge(chart_secrets(), secrets)
        )

        assert {:ok, [_current, _second_factor], lacking} = RecoveryKey.read(opts)

        assert RecoveryKey.lacking(lacking) == """
               #{why} If you did not remove the key on purpose, put it back. The page of `ehosctl server recovery-kit` says how to take it from an earlier kit. If no kit has it, the page of `ehosctl server restore-keys` says where else it can be.
               Before it is back, do not #{before_back} Once it is back, write a new kit. If an earlier kit holds the key, keep that kit.
               If you removed the key on purpose, or no copy of it is left, the role needs a new key. The page of `ehosctl ei-recipients` says how to give it one. If a recipient has read, EHOS refuses every read until an administrator of EHOS accepts the new key. Each recipient then gets new pseudonyms, for good.\
               """
      end
    end

    # As EHOS reads it (eh-os, `Ehos.Ei.Keys`): 32 bytes or more, once the space around them is gone.
    test "takes a pseudonym key that EHOS can read, with its exact bytes, and no other value",
         %{opts: opts} do
      read = fn bytes ->
        secrets = Map.put(chart_secrets(), "ehos-ei-pseudonym-key", %{"key" => bytes})
        mock_cluster([{1, "deployed", Map.put(@values, "ei", ei(true))}], secrets)
        {:ok, [_current, _second_factor | pseudonym], lacking} = RecoveryKey.read(opts)
        {Enum.map(pseudonym, & &1.bytes), lacking && lacking.empty}
      end

      longest = String.duplicate("k", 4096)

      for bytes <- ["\n" <> @pseudonym <> " \r\n", :binary.copy(<<200>>, 32), longest] do
        assert read.(bytes) == {[bytes], nil}
      end

      short = String.duplicate("k", 31)

      # The last one is over ehosctl's own limit.
      for bytes <- [
            "\n",
            "short",
            short <> "\n",
            "\u00A0" <> short,
            short <> "\u2028",
            longest <> "\n"
          ] do
        assert read.(bytes) == {[], true}
      end
    end

    # A kit that lacks the key because kubectl failed would lack it in silence.
    test "gives no key when kubectl cannot read the pseudonym key, or the record of the last kit",
         %{opts: opts} do
      for unreadable <- ["ehos-ei-pseudonym-key", "ehos-recovery-kit"] do
        mock_cluster([{1, "deployed", @values}], chart_secrets())

        stub(CommandRunnerMock, :run, fn "kubectl", args ->
          if unreadable in args,
            do: {"Error from server (Forbidden)", 1},
            else: secret(step(args), chart_secrets())
        end)

        assert {:error, %EhosPlatform.Failure{}} = RecoveryKey.read(opts)
      end
    end

    test "names a Secret or a field that is missing, and gives no key", %{opts: opts} do
      seal = %{"current" => @current}
      factors = %{"second-factor-key" => @second_factor}

      for {secrets, said} <- [
            {%{"own-factors" => factors},
             "no Secret ehos-system/own-seal, which holds OpenBao's key. Do not restart OpenBao"},
            {%{"own-seal" => %{"previous" => @previous}, "own-factors" => factors},
             "The Secret ehos-system/own-seal has no key in its field `current`"},
            {%{
               "own-seal" => %{"current" => "", "previous" => @previous},
               "own-factors" => factors
             }, "The Secret ehos-system/own-seal has no key in its field `current`"},
            {%{"own-seal" => seal, "own-factors" => factors},
             "The Secret ehos-system/own-seal has no key in its field `previous`"},
            {%{"own-seal" => Map.put(seal, "previous", @previous)},
             "no Secret ehos-system/own-factors, which holds the key of second factors. EHOS before 0.48.0"},
            {%{"own-seal" => Map.put(seal, "previous", @previous), "own-factors" => %{}},
             "The Secret ehos-system/own-factors has no key in its field `second-factor-key`"}
          ] do
        mock_cluster([{1, "deployed", own_values()}], secrets)
        assert {:error, message} = RecoveryKey.read(opts)
        assert message =~ said
      end
    end

    test "refuses when a later change that did not succeed names another key", %{opts: opts} do
      for later <- [own_values(), Map.put(@values, "ei", ei(true, "own-pseudonyms"))] do
        mock_cluster([{1, "deployed", @values}, {2, "failed", later}], %{})

        assert {:error, message} = RecoveryKey.read(opts)
        assert message =~ "revision 2 of Helm, names another Secret or id"
      end
    end

    test "reads the keys when a later change that did not succeed names the same", %{opts: opts} do
      mock_cluster([{1, "deployed", @values}, {2, "failed", @values}], %{
        "ehos-openbao-seal" => %{"current" => @current},
        "ehos-governance-second-factor-key" => %{"second-factor-key" => @second_factor}
      })

      assert {:ok, [_current, _second_factor], nil} = RecoveryKey.read(opts)
    end

    test "refuses when Helm no longer lists a later change, or deployed none", %{opts: opts} do
      mock_cluster([{1, "deployed", @values}, {3, "failed", @values}], %{})
      assert {:error, message} = RecoveryKey.read(opts)
      assert message =~ "since Helm revision 1"

      mock_cluster([{1, "failed", @values}], %{})
      assert {:error, message} = RecoveryKey.read(opts)
      assert message =~ "Helm deployed no revision"
    end

    test "repeats nothing that kubectl printed when it can hold a key", %{opts: opts} do
      encoded = Base.encode64(@current)

      for printed <- [
            {~s({"kind":"Secret","data":{"current":"#{encoded}"}), 0},
            {~s({"kind":"Secret","data":{"current":"#{encoded}"}}), 1}
          ] do
        stub(CommandRunnerMock, :run_bounded, fn "helm", args, 60_000 ->
          helm(args, [{1, "deployed", @values}])
        end)

        stub(CommandRunnerMock, :run, fn "kubectl", _args -> printed end)

        assert {:error, message} = RecoveryKey.read(opts)
        refute inspect(message) =~ encoded
      end
    end
  end

  test "a key shows no bytes when it is inspected" do
    shown = inspect(%RecoveryKey{name: "second-factor", bytes: "the bytes of it"})
    assert shown == ~s(#EhosPlatform.RecoveryKey<name: "second-factor", id: nil, ...>)
  end

  test "record/3 writes the hashes of the keys and the time, and no key", %{opts: opts} do
    mock_record({"", 0})

    keys = [
      %RecoveryKey{name: "openbao-current", id: "ehos-1", bytes: @current},
      %RecoveryKey{name: "second-factor", id: nil, bytes: @second_factor}
    ]

    assert RecoveryKey.record(keys, ~U[2026-12-28 10:00:00Z], opts) == :ok
    assert_received {:applied, args, applied}

    assert Enum.drop(args, -1) ==
             ~w(--request-timeout=10s create --field-manager=ehosctl-recovery-kit -f)

    refute File.exists?(List.last(args))

    assert %{"metadata" => metadata, "kind" => "Secret", "data" => data} = Jason.decode!(applied)
    assert metadata == %{"name" => "ehos-recovery-kit", "namespace" => "ehos-system"}

    assert Map.new(data, fn {field, value} -> {field, Base.decode64!(value)} end) == %{
             "written-at" => "2026-12-28T10:00:00Z",
             "openbao-current-sha256" => hash(@current),
             "second-factor-sha256" => hash(@second_factor)
           }
  end

  test "record/3 replaces the record of an earlier kit, or one with no time that can be read, " <>
         "only while it is unchanged",
       %{opts: opts} do
    for written_at <- ["2026-12-28T09:59:59Z", "yesterday"] do
      mock_record(record(written_at))
      assert RecoveryKey.record([], ~U[2026-12-28 10:00:00Z], opts) == :ok
      assert_received {:applied, [_timeout, "replace" | _rest], applied}

      assert Jason.decode!(applied)["metadata"] == %{
               "name" => "ehos-recovery-kit",
               "namespace" => "ehos-system",
               "resourceVersion" => "41"
             }
    end
  end

  test "record/3 leaves the record of a later kit", %{opts: opts} do
    mock_record(record("2026-12-28T10:00:01Z"))

    assert {:error, message} = RecoveryKey.record([], ~U[2026-12-28 10:00:00Z], opts)
    assert message =~ "The record there is of a later kit, and it stays."
    refute_received {:applied, _args, _applied}
  end

  test "record/3 leaves a record that was made or changed after it was read", %{opts: opts} do
    for {read, refused} <- [
          {{"", 0},
           ~s|Error from server (AlreadyExists): secrets "ehos-recovery-kit" already exists\n|},
          {record("2026-12-28T09:00:00Z"),
           "Error from server (Conflict): the object has been modified\n"}
        ] do
      mock_record(read, {refused, 1})

      assert RecoveryKey.record([], ~U[2026-12-28 10:00:00Z], opts) ==
               {:error,
                "The record there changed at the same time, as when another kit is written, and it stays"}
    end
  end

  test "record/3 says that kubectl failed, at the read or at the write", %{opts: opts} do
    for {read, applied} <- [{{"Error: forbidden", 1}, nil}, {{"", 0}, {"Error: forbidden", 1}}] do
      mock_record(read, applied)

      assert {:error, %EhosPlatform.Failure{tool_output: [{"kubectl", "Error: forbidden"}]}} =
               RecoveryKey.record([], ~U[2026-12-28 10:00:00Z], opts)
    end
  end

  # The values of the role `ei`, with a Secret of the installation's own, "" for the chart's.
  defp ei(runs?, own \\ ""),
    do: %{"enabled" => runs?, "pseudonymKey" => %{"existingSecret" => own}}

  # What not to do while the key of a role that runs is missing, for the reason `why`.
  defp runs(why),
    do:
      "run `ehosctl install`, `ehosctl upgrade`, or a `helm upgrade` that names no Secret with the " <>
        "key: #{why} The same is true for a command that changes the list of databases outside the " <>
        "installation. Do not stop or restart the role: its pods can hold the last copy of the key. " <>
        "The page of `ehosctl server restore-keys` says how to copy it."

  defp chart_secrets,
    do: %{
      "ehos-openbao-seal" => %{"current" => @current},
      "ehos-governance-second-factor-key" => %{"second-factor-key" => @second_factor}
    }

  defp own_values do
    %{
      "secrets" => %{
        "seal" => %{
          "existingSecret" => "own-seal",
          "currentKeyId" => "key-2",
          "previousKeyId" => "key-1"
        }
      },
      "governance" => %{"secondFactorKey" => %{"existingSecret" => "own-factors"}}
    }
  end

  defp hash(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  # The cluster whose record of the last kit kubectl reads as `read`. The test gets what is applied.
  defp mock_record(read, applied \\ {"secret/ehos-recovery-kit created\n", 0}) do
    test = self()

    stub(CommandRunnerMock, :run, fn "kubectl", args ->
      case step(args) do
        [_timeout, "get", "secret", "ehos-recovery-kit" | _rest] ->
          read

        [_timeout, verb | _rest] = step when verb in ["create", "replace"] ->
          send(test, {:applied, step, File.read!(List.last(args))})
          applied
      end
    end)
  end

  defp record(written_at) do
    {Jason.encode!(%{
       "kind" => "Secret",
       "metadata" => %{"name" => "ehos-recovery-kit", "resourceVersion" => "41"},
       "data" => %{"written-at" => Base.encode64(written_at)}
     }), 0}
  end

  # The cluster with the Helm `revisions` of EHOS and `secrets`, each with its fields' bytes. A test
  # that does not name the Deployments does not ask for them.
  defp mock_cluster(revisions, secrets, deployments \\ nil) do
    stub(CommandRunnerMock, :run_bounded, fn "helm", args, 60_000 -> helm(args, revisions) end)

    stub(CommandRunnerMock, :run, fn "kubectl", args ->
      if "deployments" in args, do: listed(deployments), else: secret(step(args), secrets)
    end)
  end

  defp listed(:unread), do: {"Unable to connect", 1}

  defp listed([_ | _] = names),
    do:
      {Jason.encode!(%{"items" => for(name <- names, do: %{"metadata" => %{"name" => name}})}), 0}

  defp helm(["history" | _args], revisions) do
    listed =
      for {revision, status, _values} <- revisions,
          do: %{
            "revision" => revision,
            "status" => status,
            "updated" => "2026-12-01T10:00:00Z",
            "description" => ""
          }

    {Jason.encode!(listed), 0}
  end

  defp helm(["get", "values" | args], revisions) do
    assert "--all" in args
    revision = args |> Enum.at(Enum.find_index(args, &(&1 == "--revision")) + 1)

    {_revision, _status, values} =
      Enum.find(revisions, &(Integer.to_string(elem(&1, 0)) == revision))

    {Jason.encode!(values), 0}
  end

  defp secret(["--request-timeout=10s", "get", "secret", name | rest], secrets) do
    assert rest == ~w(-n ehos-system --ignore-not-found -o json)

    case secrets do
      %{^name => fields} ->
        data = Map.new(fields, fn {field, bytes} -> {field, Base.encode64(bytes)} end)
        {Jason.encode!(%{"kind" => "Secret", "data" => data}, pretty: true), 0}

      _none ->
        {"", 0}
    end
  end

  # The arguments after those that name the cluster.
  defp step(args), do: Enum.drop_while(args, &(&1 != "--request-timeout=10s"))
end
