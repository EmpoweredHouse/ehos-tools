defmodule EhosPlatform.RecoveryCheckTest do
  use ExUnit.Case, async: true

  import Hammox

  alias EhosPlatform.ClockMock
  alias EhosPlatform.CommandRunnerMock
  alias EhosPlatform.RecoveryCheck
  alias EhosPlatform.RecoveryKey
  alias EhosPlatform.Shell

  doctest RecoveryCheck

  setup :verify_on_exit!

  @moduletag :tmp_dir

  # Bytes that are no text, as the chart makes OpenBao's key.
  @current <<0, 255, 10, 13, 200>> <> :binary.copy(<<7>>, 27)
  @previous :binary.copy(<<128>>, 32)
  @other :binary.copy(<<200>>, 32)
  @second_factor Base.encode64(:binary.copy(<<9>>, 32))
  @other_factors Base.encode64(:binary.copy(<<8>>, 32))
  @pseudonym Base.encode64(:binary.copy(<<11>>, 32))
  @other_pseudonym Base.encode64(:binary.copy(<<12>>, 32))

  @seal "ehos-openbao-seal"
  @factors "ehos-governance-second-factor-key"
  @pseudonyms "ehos-ei-pseudonym-key"
  @secrets %{
    @seal => %{"current" => @current},
    @factors => %{"second-factor-key" => @second_factor}
  }
  @kit %{"openbao-current" => @current, "second-factor" => @second_factor}

  @values %{
    "secrets" => %{
      "seal" => %{"existingSecret" => "", "currentKeyId" => "ehos-1", "previousKeyId" => ""}
    },
    "governance" => %{"secondFactorKey" => %{"existingSecret" => ""}}
  }
  @own_values %{
    "secrets" => %{
      "seal" => %{
        "existingSecret" => "own-seal",
        "currentKeyId" => "key-2",
        "previousKeyId" => "key-1"
      }
    },
    "governance" => %{"secondFactorKey" => %{"existingSecret" => "own-factors"}},
    "ei" => %{"enabled" => true, "pseudonymKey" => %{"existingSecret" => "own-pseudonyms"}}
  }

  @recovery_kit "ehosctl server recovery-kit --installation acme"
  @by_hand "That command does not write the pseudonym key: the page of `ehosctl server " <>
             "recovery-kit` says how to put it back by hand. "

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

  # Each cluster is read in both ways, through the kubeconfig and with the script that runs on the
  # server, which must say the same (`both/2`).
  describe "read/1 and script/0" do
    test "say nothing but what was compared when the keys are the last kit's", context do
      check = both(cluster(), context)

      assert RecoveryCheck.warnings(check, "acme") == []

      assert RecoveryCheck.value(check) ==
               {"Recovery kit",
                "written 28 December 2026, 10:00 UTC. Its keys are the keys that the " <>
                  "installation uses. ehosctl compared only the keys, not the state"}
    end

    test "warn after each key changes, with the key's name, until a new kit holds it", context do
      rotated = put_in(@secrets, [@seal, "previous"], @previous)
      with_previous = Map.put(@kit, "openbao-previous", @previous)
      with_pseudonym = Map.put(@kit, "ei-pseudonym", @pseudonym)

      for {secrets, kit, different, new_kit} <- [
            {put_in(@secrets, [@seal, "current"], @other), @kit, "OpenBao's key",
             %{@kit | "openbao-current" => @other}},
            {rotated, @kit, "OpenBao's previous key, which the kit does not hold", with_previous},
            {@secrets, with_previous, "OpenBao's previous key, which the cluster no longer holds",
             @kit},
            {put_in(rotated, [@seal, "previous"], @other), with_previous,
             "OpenBao's previous key", Map.put(@kit, "openbao-previous", @other)},
            {put_in(@secrets, [@factors, "second-factor-key"], @other_factors), @kit,
             "the key of second factors", %{@kit | "second-factor" => @other_factors}},
            {%{
               @seal => %{"current" => @other},
               @factors => %{"second-factor-key" => @other_factors}
             }, @kit, "OpenBao's key; the key of second factors",
             %{"openbao-current" => @other, "second-factor" => @other_factors}},
            {Map.put(@secrets, @pseudonyms, %{"key" => @pseudonym}), @kit,
             "the pseudonym key of the role ei, which the kit does not hold", with_pseudonym},
            {Map.put(@secrets, @pseudonyms, %{"key" => @other_pseudonym}), with_pseudonym,
             "the pseudonym key of the role ei", Map.put(@kit, "ei-pseudonym", @other_pseudonym)}
          ] do
        check = both(cluster(secrets: secrets, kit: kit), context)

        assert RecoveryCheck.value(check) ==
                 {"Recovery kit",
                  "written 28 December 2026, 10:00 UTC. The installation uses other keys now"}

        by_hand = if different == "the pseudonym key of the role ei", do: @by_hand, else: ""

        assert RecoveryCheck.warnings(check, "acme") == [
                 {"The installation acme uses other keys than its last recovery kit holds.",
                  "The kit is of 28 December 2026, 10:00 UTC. Different: #{different}. ehosctl " <>
                    "compared only the keys. If nobody changed a key on purpose, find the cause " <>
                    "first, and do not restart OpenBao or EHOS: the kit can hold the only copy " <>
                    "of the right key. Keep that kit, also after you write a new one. If a key of the " <>
                    "kit is the right one, put it back with `ehosctl server restore-keys`. " <>
                    by_hand <>
                    "If the change is right, write a new kit on the computer that owns the state " <>
                    "of the server:\n  #{@recovery_kit}"}
               ]

        check = both(cluster(secrets: secrets, kit: new_kit), context)
        assert RecoveryCheck.warnings(check, "acme") == []
      end
    end

    test "compare the keys in the installation's own Secrets, which the Helm values name",
         context do
      secrets = %{
        "own-seal" => %{"current" => @current, "previous" => @previous},
        "own-factors" => %{"second-factor-key" => @second_factor},
        "own-pseudonyms" => %{"key" => @pseudonym},
        # The chart's own names, which this installation does not use.
        @seal => %{"current" => @other},
        @pseudonyms => %{"key" => @other_pseudonym}
      }

      revisions = [{1, "superseded", @values}, {2, "deployed", @own_values}]
      kit = Map.merge(@kit, %{"openbao-previous" => @previous, "ei-pseudonym" => @pseudonym})

      check = both(cluster(revisions: revisions, secrets: secrets, kit: kit), context)
      assert RecoveryCheck.warnings(check, "acme") == []

      changed = put_in(secrets, ["own-seal", "current"], @other)
      check = both(cluster(revisions: revisions, secrets: changed, kit: kit), context)
      assert [{_head, explanation}] = RecoveryCheck.warnings(check, "acme")
      assert explanation =~ "Different: OpenBao's key. "
      # The pseudonym key is the same in both, so nobody has to put it back.
      refute explanation =~ @by_hand
    end

    # A chart from before the role ignores the setting that turns it on. Helm can also keep the
    # defaults of such a chart in one that runs the role (`--reuse-values`).
    test "tell by the Deployment if the role ei runs, where the values have nothing for its key",
         context do
      nothing = %{"enabled" => true}
      lacks = %{secret: @pseudonyms, empty: false, ei: true, own: false}

      for {ei, deployments, lacking} <- [
            {nothing, ["ehos-governance"], nil},
            {nothing, ["ehos-governance", "ehos-ei"], lacks},
            {nothing, :unread, lacks},
            # Values for the key are enough: a Deployment that somebody deleted comes back.
            {ei(true), ["ehos-governance"], lacks}
          ] do
        revisions = [{1, "deployed", Map.put(@values, "ei", ei)}]
        check = both(cluster(revisions: revisions, deployments: deployments), context)

        assert check.lacking == lacking
        assert {:ok, _hashes} = check.keys

        assert RecoveryCheck.warnings(check, "acme") ==
                 if(lacking,
                   do: [
                     {"The cluster does not have the pseudonym key of the role ei.",
                      RecoveryKey.lacking(lacking)}
                   ],
                   else: []
                 )
      end
    end

    # T-67: the other keys are compared all the same.
    test "warn of a pseudonym key that the cluster must have and does not", context do
      with_pseudonym = Map.put(@kit, "ei-pseudonym", @pseudonym)

      holds_no_more =
        "Different: the pseudonym key of the role ei, which the cluster no longer holds."

      for {ei, secrets, kit, lacking, different} <- [
            {ei(true), %{}, @kit, %{secret: @pseudonyms, empty: false, ei: true, own: false},
             nil},
            {ei(true), %{@pseudonyms => %{"key" => ""}}, @kit,
             %{secret: @pseudonyms, empty: true, ei: true, own: false}, nil},
            {ei(true, "own-pseudonyms"), %{}, with_pseudonym,
             %{secret: "own-pseudonyms", empty: false, ei: true, own: true}, holds_no_more},
            {ei(false, @pseudonyms), %{}, @kit,
             %{secret: @pseudonyms, empty: false, ei: false, own: true}, nil},
            {ei(false), %{}, with_pseudonym,
             %{secret: @pseudonyms, empty: false, ei: false, own: false}, holds_no_more},
            # A Secret with no key that EHOS can read says that there was one.
            {ei(false), %{@pseudonyms => %{"key" => ""}}, @kit,
             %{secret: @pseudonyms, empty: true, ei: false, own: false}, nil},
            {ei(false), %{@pseudonyms => %{"key" => String.duplicate("k", 4097)}}, @kit,
             %{secret: @pseudonyms, empty: true, ei: false, own: false}, nil},
            {ei(true), %{@pseudonyms => %{"key" => "\n"}}, with_pseudonym,
             %{secret: @pseudonyms, empty: true, ei: true, own: false}, holds_no_more},
            {ei(true), %{@pseudonyms => %{"key" => "short"}}, @kit,
             %{secret: @pseudonyms, empty: true, ei: true, own: false}, nil}
          ] do
        revisions = [{1, "deployed", Map.put(@values, "ei", ei)}]
        secrets = Map.merge(@secrets, secrets)
        check = both(cluster(revisions: revisions, secrets: secrets, kit: kit), context)

        assert check.lacking == lacking
        assert {:ok, %{"openbao-current" => _hash, "second-factor" => _other}} = check.keys

        assert [{head, explanation} | others] = RecoveryCheck.warnings(check, "acme")
        assert head == "The cluster does not have the pseudonym key of the role ei."
        assert explanation == RecoveryKey.lacking(lacking)

        assert {"Recovery kit", "written 28 December 2026, 10:00 UTC. " <> compared} =
                 RecoveryCheck.value(check)

        case others do
          [] ->
            assert different == nil

            assert compared ==
                     "The cluster does not have the pseudonym key, so ehosctl did not compare it. " <>
                       "The other keys are the keys that the installation uses. ehosctl compared " <>
                       "only the keys, not the state"

          [{_head, explanation}] ->
            assert explanation =~ different
            assert explanation =~ @by_hand
            assert compared == "The installation uses other keys now"
        end
      end
    end

    # The script has the rule in Python, whose own `strip` takes other bytes away.
    test "take the same values for a pseudonym key", context do
      revisions = [{1, "deployed", Map.put(@values, "ei", ei(true))}]

      key? = fn bytes ->
        secrets = Map.put(@secrets, @pseudonyms, %{"key" => bytes})
        check = both(cluster(revisions: revisions, secrets: secrets), context)
        {:ok, hashes} = check.keys
        assert is_nil(check.lacking) == is_map_key(hashes, "ei-pseudonym")
        is_nil(check.lacking)
      end

      short = String.duplicate("k", 31)

      # Each character that `String.trim/1` takes away, and those that Python alone counts as space.
      spaces = [0x85, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, ?\s]
      spaces = spaces ++ Enum.concat(0x09..0x0D, 0x2000..0x200A)

      refute key?.(Enum.map_join(spaces, &<<&1::utf8>>) <> short)
      refute key?.(short <> Enum.map_join(spaces, &<<&1::utf8>>))

      for byte <- [0x1C, 0x1D, 0x1E, 0x1F, 0x85, 0xA0, 0xFF] do
        assert key?.(short <> <<byte>>)
        assert key?.(<<byte>> <> short)
      end

      longest = String.duplicate("k", 4096)
      assert key?.(longest)
      refute key?.(longest <> "\n")
    end

    test "take the role ei from the revision that runs, not from a later one that failed",
         context do
      for {runs?, lacking} <- [
            {true, %{secret: @pseudonyms, empty: false, ei: true, own: false}},
            {false, nil}
          ] do
        revisions = [
          {1, "deployed", Map.put(@values, "ei", ei(runs?))},
          {2, "failed", Map.put(@values, "ei", ei(not runs?))}
        ]

        assert both(cluster(revisions: revisions), context).lacking == lacking
      end
    end

    test "say nothing of the pseudonym key where the role ei never ran", context do
      for values <- [@values, Map.put(@values, "ei", ei(false))] do
        check = both(cluster(revisions: [{1, "deployed", values}]), context)
        assert check.lacking == nil
        assert RecoveryCheck.warnings(check, "acme") == []
      end
    end

    test "warn that no kit is recorded, with the command that writes one", context do
      check = both(cluster(kit: nil), context)

      assert RecoveryCheck.value(check) == {"Recovery kit", "none recorded"}

      assert RecoveryCheck.warnings(check, "acme") == [
               {"No recovery kit of the installation acme is recorded.",
                "Without a kit, the company that owns the installation can lose the secret " <>
                  "values and the second factors with the server. If a person has a kit that " <>
                  "ehosctl could not record, keep it. Write a kit on the computer that owns " <>
                  "the state of the server, and give it to the company:\n  #{@recovery_kit}"}
             ]
    end

    # `recovery-kit` refuses such an EHOS, and an upgrade before OpenBao's key is safe can lose it.
    test "say to back up OpenBao's key by hand before the upgrade of an EHOS before 0.48.0",
         context do
      for {kit, head} <- [
            {nil, "No recovery kit of the installation acme is recorded."},
            {@kit,
             "ehosctl did not compare the keys of the installation with the last recovery kit."}
          ] do
        check = both(cluster(secrets: Map.delete(@secrets, @factors), kit: kit), context)
        assert [{^head, explanation}] = RecoveryCheck.warnings(check, "acme")

        assert explanation =~
                 ~r/EHOS before 0\.48\.0 has no such key: first back up OpenBao's key by hand/

        [first | rest] = String.split(explanation, "back up OpenBao's key by hand", parts: 2)
        refute first =~ "recovery-kit"
        assert rest != []
      end
    end

    test "say that the keys were not compared, and why, never that they are the same or not",
         context do
      for {change, reason} <- [
            {[secrets: Map.delete(@secrets, @seal)],
             "The cluster has no Secret ehos-system/ehos-openbao-seal"},
            {[secrets: put_in(@secrets, [@seal, "current"], "")],
             "The Secret ehos-system/ehos-openbao-seal has no key in its field `current`"},
            {[secrets: put_in(@secrets, [@factors], %{})],
             "has no key in its field `second-factor-key`"},
            {[revisions: [{1, "deployed", @values}, {2, "failed", @own_values}]],
             "A change to EHOS, revision 2 of Helm, names another Secret or id"},
            {[revisions: [{1, "deployed", @values}, {2, "pending-upgrade", @own_values}]],
             "A change to EHOS, revision 2 of Helm, names another Secret or id"},
            {[
               revisions: [
                 {1, "deployed", @values},
                 {2, "failed", Map.put(@values, "ei", ei(true, "own-pseudonyms"))}
               ]
             ], "A change to EHOS, revision 2 of Helm, names another Secret or id"},
            {[
               revisions: [
                 {1, "deployed", put_in(@values, ["secrets", "seal", "currentKeyId"], "a b")}
               ]
             ], "cannot be read exactly from the Helm release ehos"},
            {[revisions: [{1, "deployed", Map.put(@values, "ei", ei(true, "a b"))}]],
             "cannot be read exactly from the Helm release ehos"}
          ] do
        check = both(cluster(change), context)

        assert RecoveryCheck.value(check) ==
                 {"Recovery kit",
                  "written 28 December 2026, 10:00 UTC. ehosctl did not compare the keys"}

        assert [
                 {"ehosctl did not compare the keys of the installation with the last recovery kit.",
                  explanation}
               ] = RecoveryCheck.warnings(check, "acme")

        assert explanation =~ reason
        assert explanation =~ "A key can have changed since the last kit."
      end
    end

    # The chart reads a number or a boolean as text where it is a name or an id, and an id of the
    # previous key that is 0 or false as none.
    test "read null, numbers and booleans in the Helm values as the chart does", context do
      # The chart's own Secret, and one of the installation's named by a number.
      other = %{@seal => %{"current" => @other}, "123" => @secrets[@seal]}

      for {field, value, secrets} <- [
            {"existingSecret", nil, %{}},
            {"existingSecret", 123, other},
            {"currentKeyId", 0, %{}},
            {"currentKeyId", false, %{}},
            {"previousKeyId", nil, %{}},
            {"previousKeyId", 0, %{}},
            {"previousKeyId", false, %{}}
          ] do
        values = put_in(@values, ["secrets", "seal", field], value)
        secrets = Map.merge(@secrets, secrets)
        cluster = cluster(revisions: [{1, "deployed", values}], secrets: secrets)
        assert RecoveryCheck.warnings(both(cluster, context), "acme") == []
      end
    end

    test "compare the keys when a later change that did not succeed names the same", context do
      revisions = [{1, "deployed", @values}, {2, "failed", @values}]
      check = both(cluster(revisions: revisions), context)
      assert RecoveryCheck.warnings(check, "acme") == []
    end

    test "do not compare with a record that is no record of a kit, and do not repeat it",
         context do
      for fields <- [
            %{"written-at" => "yesterday, a private word"},
            %{"written-at" => "2026-12-28T10:00:00Z", "openbao-current-sha256" => "short"},
            %{"written-at" => "2026-12-28T10:00:00Z"},
            %{}
          ] do
        cluster = %{cluster() | record: fields}
        check = both(cluster, context)

        assert check == %RecoveryCheck{
                 record:
                   {:error,
                    "The Secret ehos-system/ehos-recovery-kit cannot be read as the record of a " <>
                      "recovery kit"},
                 keys: :not_asked
               }

        assert RecoveryCheck.value(check) == {"Recovery kit", "not read"}

        assert [{"ehosctl did not compare" <> _rest, _why}] =
                 RecoveryCheck.warnings(check, "acme")
      end
    end
  end

  describe "read/1" do
    test "gives all the calls together a minute, and says when it is over", %{opts: opts} do
      cluster = cluster()

      # The start, then the time before each call: the third call would start after the minute.
      times = [5_000, 5_000, 50_000]
      for now <- times, do: expect(ClockMock, :monotonic, fn -> now end)
      expect(ClockMock, :monotonic, fn -> 65_000 end)

      expect(CommandRunnerMock, :run_bounded, 2, fn
        "kubectl", args, 60_000 -> kubectl(step(args), cluster)
        "helm", ["history" | _args] = args, 15_000 -> helm(args, cluster.revisions)
      end)

      opts = Keyword.put(opts, :clock, ClockMock)
      assert %RecoveryCheck{keys: {:error, reason}} = check = RecoveryCheck.read(opts)

      assert reason ==
               "`helm` did not get an answer from the cluster in the time that it has. The server " <>
                 "can have too much load, or the connection to it can be slow or broken. Is the " <>
                 "tunnel open? `ehosctl server tunnel` opens it"

      assert [{"ehosctl did not compare" <> _rest, _why}] = RecoveryCheck.warnings(check, "acme")
    end

    test "says why when Kubernetes does not answer, without what kubectl printed", %{opts: opts} do
      stub(CommandRunnerMock, :run_bounded, fn "kubectl", _args, _left ->
        {"a word of kubectl\n", 1}
      end)

      assert %RecoveryCheck{record: {:error, reason}, keys: :not_asked} =
               check = RecoveryCheck.read(opts)

      refute reason =~ "a word of kubectl"
      assert [{"ehosctl did not compare" <> _rest, why}] = RecoveryCheck.warnings(check, "acme")
      assert why == "#{reason}. A key can have changed since the last kit."
    end
  end

  describe "script/0" do
    test "says that Kubernetes did not answer, and ends 0", %{tmp_dir: tmp_dir} do
      assert run_script("echo a word of kubectl; exit 1", tmp_dir) ==
               {~s({"stopped": ["kubernetes"]}\n), 0}
    end

    # The user of the script cannot stop `sudo`, so root's `timeout` stops kubectl.
    test "gives each call of kubectl a time limit under sudo", %{tmp_dir: tmp_dir} do
      asked = Path.join(tmp_dir, "asked")
      {_printed, 0} = run_script(~s(echo "$1 $2 $3" >> #{Shell.word(asked)}), tmp_dir)
      assert File.read!(asked) =~ ~r/\A(timeout 1[45] k3s\n){2}\z/
    end

    test "keeps the record that it read when the keys cannot be read", %{tmp_dir: tmp_dir} do
      cluster = cluster()
      server = server(cluster, tmp_dir)
      {printed, 0} = run_script(~s|case "$*" in *" -l "*) exit 124;; esac\n| <> server, tmp_dir)

      assert %RecoveryCheck{record: {:ok, %{written_at: ~U[2026-12-28 10:00:00Z]}}} =
               check = RecoveryCheck.answered(printed)

      assert check.keys == {:error, "Kubernetes on the server did not answer"}
    end

    test "reads no Helm release that unpacks to more than a release holds", %{tmp_dir: tmp_dir} do
      dir = Path.join(tmp_dir, "server")
      File.mkdir_p!(dir)
      release = ~s({"chart": {}, "manifest": "#{String.duplicate("a", 33 * 1024 * 1024)}"})
      packed = release |> :zlib.gzip() |> Base.encode64()
      name = "sh.helm.release.v1.ehos.v1"
      File.write!(Path.join(dir, name), secret(%{"release" => packed}))

      {printed, 0} =
        run_script(
          """
          cd #{Shell.word(dir)}
          case "$*" in
            *" -l "*) echo "#{name} 1 deployed";;
            *#{name}*) cat #{name};;
          esac
          """,
          tmp_dir
        )

      assert printed == ~s({"record": null, "stopped": ["unread"]}\n)
    end

    test "says that it did not run on a server with no Python, and ends 0", %{tmp_dir: tmp_dir} do
      bin = programs(tmp_dir, "exit 1")
      program(bin, "python3", "exit 127")

      assert System.cmd("/bin/sh", ["-c", RecoveryCheck.script()], env: path(bin)) ==
               {~s({"stopped": ["script"]}\n), 0}
    end

    test "says that no EHOS is there, which is no warning", %{tmp_dir: tmp_dir} do
      {printed, 0} = run_script("exit 0", tmp_dir)
      check = RecoveryCheck.answered(printed)

      assert check == %RecoveryCheck{record: {:ok, nil}, keys: :not_installed}
      assert RecoveryCheck.warnings(check, "acme") == []

      assert RecoveryCheck.value(check) ==
               {"Recovery kit", "none recorded. Helm deployed no EHOS there"}
    end
  end

  test "answered/1 takes another answer than the script's as keys that were not compared" do
    hashes = %{
      "openbao-current-sha256" => String.duplicate("a", 64),
      "second-factor-sha256" => String.duplicate("a", 64)
    }

    for printed <- [
          "",
          "Welcome",
          "[]",
          "{}",
          Jason.encode!(%{"record" => 1}),
          Jason.encode!(%{"record" => nil}),
          Jason.encode!(%{"record" => nil, "keys" => %{hashes | "second-factor-sha256" => "x"}}),
          Jason.encode!(%{"record" => nil, "stopped" => ["a private word"]}),
          Jason.encode!(%{"stopped" => "a private word"}),
          Jason.encode!(%{"record" => nil, "stopped" => ["change", "7\n  a private word"]}),
          Jason.encode!(%{"record" => nil, "stopped" => ["missing", "x\n  private", "openbao"]}),
          Jason.encode!(%{"record" => nil, "stopped" => ["field", "x", "current", "private"]}),
          Jason.encode!(%{
            "record" => nil,
            "stopped" => ["field", "x", "private", "second-factor"]
          }),
          Jason.encode!(%{
            "record" => nil,
            "keys" => hashes,
            "lacking" => %{
              "secret" => "x\n  private",
              "empty" => false,
              "ei" => true,
              "own" => true
            }
          }),
          Jason.encode!(%{
            "record" => nil,
            "keys" => hashes,
            "lacking" => %{"secret" => "x", "empty" => "private", "ei" => true, "own" => true}
          })
        ] do
      check = RecoveryCheck.answered(printed)
      assert [{_head, explanation}] = RecoveryCheck.warnings(check, "acme")
      refute inspect(check) =~ "private"
      refute match?(%{keys: {:ok, _hashes}}, check)
      refute explanation =~ "Different:"
    end
  end

  # The values of the role `ei`, with a Secret of the installation's own, "" for the chart's.
  defp ei(runs?, own \\ ""),
    do: %{"enabled" => runs?, "pseudonymKey" => %{"existingSecret" => own}}

  defp cluster(change \\ []) do
    kit = Keyword.get(change, :kit, @kit)

    %{
      revisions: Keyword.get(change, :revisions, [{1, "deployed", @values}]),
      secrets: Keyword.get(change, :secrets, @secrets),
      deployments: change[:deployments],
      record: kit && record(kit)
    }
  end

  defp record(kit),
    do:
      Map.new(kit, fn {name, bytes} -> {name <> "-sha256", hash(bytes)} end)
      |> Map.put("written-at", "2026-12-28T10:00:00Z")

  defp hash(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  # What both ways of reading `cluster` say, once they say the same and neither gives a key.
  defp both(cluster, %{opts: opts, tmp_dir: tmp_dir}) do
    mock_cluster(cluster)
    read = RecoveryCheck.read(opts)

    {printed, 0} = run_script(server(cluster, tmp_dir), tmp_dir)
    assert RecoveryCheck.answered(printed) == read

    for {_name, fields} <- cluster.secrets, {_field, key} <- fields, String.trim(key) != "" do
      said = printed <> inspect({read, RecoveryCheck.warnings(read, "acme")}, limit: :infinity)
      refute said =~ key
      refute said =~ Base.encode64(key)
    end

    read
  end

  defp mock_cluster(cluster) do
    stub(CommandRunnerMock, :run_bounded, fn
      "kubectl", args, _left -> kubectl(step(args), cluster)
      "helm", args, _left -> helm(args, cluster.revisions)
    end)
  end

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
    revision = Enum.at(args, Enum.find_index(args, &(&1 == "--revision")) + 1)

    {_revision, _status, values} =
      Enum.find(revisions, &(Integer.to_string(elem(&1, 0)) == revision))

    {Jason.encode!(values), 0}
  end

  # The arguments of a list of the Deployments, which has the time limit after the namespace.
  defp kubectl(["--request-timeout=10s", "-o", "json"], %{deployments: :unread}),
    do: {"Unable to connect", 1}

  defp kubectl(["--request-timeout=10s", "-o", "json"], %{deployments: [_ | _] = names}),
    do:
      {Jason.encode!(%{"items" => for(name <- names, do: %{"metadata" => %{"name" => name}})}), 0}

  defp kubectl(["--request-timeout=10s", "get", "secret", name | _rest], cluster) do
    case fields(cluster)[name] do
      nil -> {"", 0}
      fields -> {secret(fields), 0}
    end
  end

  # The arguments after those that name the cluster.
  defp step(args), do: Enum.drop_while(args, &(&1 != "--request-timeout=10s"))

  defp fields(%{record: nil} = cluster), do: cluster.secrets
  defp fields(cluster), do: Map.put(cluster.secrets, "ehos-recovery-kit", cluster.record)

  defp secret(fields) do
    data = Map.new(fields, fn {field, bytes} -> {field, Base.encode64(bytes)} end)
    Jason.encode!(%{"kind" => "Secret", "data" => data}, pretty: true)
  end

  # The body of a `sudo` that answers the script's `k3s kubectl get` from files, with the Secrets
  # that Helm keeps its revisions in. Some of the values are the chart's, and some the
  # installation's, as Helm stores them.
  defp server(cluster, tmp_dir) do
    dir = Path.join(tmp_dir, "server-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    for {name, fields} <- fields(cluster), do: File.write!(Path.join(dir, name), secret(fields))

    rows =
      for {revision, status, values} <- cluster.revisions do
        name = "sh.helm.release.v1.ehos.v#{revision}"
        {config, chart} = Map.split(values, ["secrets"])
        release = Jason.encode!(%{"config" => config, "chart" => %{"values" => chart}})
        packed = release |> :zlib.gzip() |> Base.encode64()
        File.write!(Path.join(dir, name), secret(%{"release" => packed}))
        "#{name}   #{revision}   #{status}\n"
      end

    File.write!(Path.join(dir, "revisions"), rows)

    """
    cd #{Shell.word(dir)} || exit 1
    test "$1" = timeout || exit 1
    shift 2
    test "$1 $2 $3" = "k3s kubectl get" || exit 1
    test "$4 $5 $6 $7" = "--request-timeout=10s -n ehos-system --ignore-not-found" || exit 1
    if test "$8 $9" = "deployment ehos-ei"; then #{deployment(cluster.deployments)}; fi
    test "$8" = secret || exit 1
    if test "$9" = -l; then exec cat revisions; fi
    if test -e "$9"; then exec cat "$9"; fi
    """
  end

  # What the server says of the Deployment of the role `ei`. With none given, the test does not
  # expect the question.
  defp deployment([_ | _] = names),
    do: if("ehos-ei" in names, do: "echo deployment.apps/ehos-ei; exit 0", else: "exit 0")

  defp deployment(_unread), do: "exit 1"

  # The script as the server's shell runs it, with `sudo` in place of the server's.
  defp run_script(sudo, tmp_dir) do
    env = path(programs(tmp_dir, sudo))
    System.cmd("/bin/sh", ["-c", RecoveryCheck.script()], env: env)
  end

  # `timeout` is not on each computer that runs these tests, as it is on each server.
  defp programs(tmp_dir, sudo) do
    bin = Path.join(tmp_dir, "bin-#{System.unique_integer([:positive])}")
    File.mkdir_p!(bin)
    program(bin, "sudo", sudo)
    program(bin, "timeout", ~S(shift; exec "$@"))
    bin
  end

  defp program(bin, name, body) do
    path = Path.join(bin, name)
    File.write!(path, "#!/bin/sh\n" <> body <> "\n")
    File.chmod!(path, 0o755)
  end

  defp path(bin), do: [{"PATH", bin <> ":" <> System.get_env("PATH")}]
end
