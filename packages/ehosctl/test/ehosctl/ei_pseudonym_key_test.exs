defmodule Ehosctl.EiPseudonymKeyTest do
  # `ehosctl ei-recipients pseudonym-key` and `accept` (EmpoweredHouse/ehos_contract#808): the key that
  # the role `ei` makes pseudonyms with, by its fingerprint, at `/api/v1/ei-pseudonym-key`.
  use Ehosctl.SignInCase

  import Hammox

  @path "/api/v1/ei-pseudonym-key"
  @pinned String.duplicate("a1", 32)
  @offered String.duplicate("c3", 32)
  @key %{
    "pinned" => @pinned,
    "pinnedAt" => "2030-01-15T10:00:00Z",
    "offered" => nil,
    "offeredAt" => nil,
    "acceptable" => false
  }
  @another %{
    @key
    | "offered" => @offered,
      "offeredAt" => "2030-03-01T02:00:00Z",
      "acceptable" => true
  }
  @not_offered "EHOS kept the key it has. The ei role did not offer a key of this fingerprint at " <>
                 "the last read, or EHOS replaced that key before. Read the key again to see what " <>
                 "the role offers."

  setup %{provider: provider, opts: opts} do
    login!(provider, opts)
    :ok
  end

  describe "ei-recipients pseudonym-key" do
    test "shows the key that EHOS takes, and that the first read takes one",
         %{provider: provider, opts: opts} do
      api(provider, "GET", @path, 200, @key)

      assert ehosctl(~w(ei-recipients pseudonym-key), opts) ==
               {0,
                """
                Fingerprint of the pseudonym key
                EHOS takes   #{@pinned}
                Since        15 January 2030, 10:00 UTC

                The recovery kit of the company that owns the installation must hold this key. If it does not, an installation administrator writes a new kit with `ehosctl server recovery-kit --installation local`. The kit takes the key from the Secret of the role. First make sure that the key there has the fingerprint that EHOS takes: the Secret can have another key.
                The installation guide says how: https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#back-up-the-pseudonym-key-of-the-role-ei
                """, ""}

      api(provider, "GET", @path, 200, %{@key | "pinned" => nil, "pinnedAt" => nil})

      assert ehosctl(~w(ei-recipients pseudonym-key), opts) ==
               {0,
                """
                · EHOS has no pseudonym key yet.
                  The first read of a recipient takes the key of the role ei.
                """, ""}
    end

    # After a leak, a person replaces the key on purpose, and nobody must put it back. The person who
    # reads this can be another one, also after somebody restored the key.
    test "says what to do about another key: restore the one that EHOS takes, or accept the other",
         %{provider: provider, opts: opts} do
      api(provider, "GET", @path, 200, @another)

      assert ehosctl(~w(ei-recipients pseudonym-key), opts) ==
               {0,
                """
                Fingerprint of the pseudonym key
                EHOS takes     #{@pinned}
                Since          15 January 2030, 10:00 UTC
                Role offered   #{@offered}
                At             1 March 2030, 02:00 UTC

                ! EHOS refused the last read, because the role ei used another pseudonym key.
                  The key that EHOS takes can still be in the recovery kit, an earlier Secret of the role, or an earlier revision of Helm. If nobody replaced that key on purpose, restore it and restart the role. Then nothing changes for the recipients. If the role has that key again, do not accept the offered one. The next read clears this warning.
                  If the key that EHOS takes is lost, or a person replaced it on purpose, for example because it leaked, accept the offered one. Each recipient gets a new pseudonym for each person, and must read every view again from the start. What it read before does not join with what it reads next. EHOS does not take a replaced key again. You cannot undo this.

                Only if the key that EHOS takes is lost, or a person replaced it on purpose:
                  ehosctl ei-recipients pseudonym-key accept #{@offered} --installation local
                """, ""}
    end

    test "says to restore the key in use, and to restart, where EHOS replaced the other key",
         %{provider: provider, opts: opts} do
      api(provider, "GET", @path, 200, %{@another | "acceptable" => false})
      assert {0, said, ""} = ehosctl(~w(ei-recipients pseudonym-key), opts)

      assert said =~
               "\n  EHOS replaced that key before, and you cannot accept it again. If the Secret of " <>
                 "the role holds that key, restore the key that EHOS takes. If not, a pod of the " <>
                 "role still runs with it. In both cases, restart the role. If you did this " <>
                 "already, the next read clears this warning.\n  If the key that EHOS takes is " <>
                 "lost, give the role a new key, restart the role, and let a recipient read. Then " <>
                 "accept the new key.\n"

      refute said =~ "pseudonym-key accept"
    end

    # A line break in a fingerprint would otherwise print a row that EHOS did not give.
    test "quotes what a terminal acts on in a fingerprint, and gives no command with it",
         %{provider: provider, opts: opts} do
      api(provider, "GET", @path, 200, %{
        @another
        | "pinned" => "a1\nSince   today",
          "offered" => "c3\e[2J\u202E"
      })

      assert {0, said, ""} = ehosctl(~w(ei-recipients pseudonym-key), opts)

      assert said =~
               ~S"""
               EHOS takes     "a1\nSince   today"
               Since          15 January 2030, 10:00 UTC
               Role offered   "c3\e[2J\u202E"
               """

      refute said =~ "pseudonym-key accept"
    end

    test "prints EHOS's answer with --json, and refuses another", %{
      provider: provider,
      opts: opts
    } do
      api(provider, "GET", @path, 200, Map.put(@another, "later", 1))
      assert {0, json, ""} = ehosctl(~w(ei-recipients pseudonym-key --json), opts)

      assert {[%{"head" => head, "explanation" => explanation}], answer} =
               json |> JSON.decode!() |> Map.pop("warnings")

      assert answer == @another
      assert head =~ "used another pseudonym key"

      assert explanation =~
               "If nobody replaced that key on purpose, restore it and restart the role."

      assert explanation =~ "You cannot undo this."

      api(provider, "GET", @path, 200, @key)
      assert {0, json, ""} = ehosctl(~w(ei-recipients pseudonym-key --json), opts)
      assert JSON.decode!(json) == @key

      # EHOS gives each field, null for none. Of an answer without one, the text would say what EHOS
      # did not: without `offered`, that it refused the last read.
      without = for field <- Map.keys(@key), do: Map.delete(@key, field)

      for answer <- [%{@key | "pinnedAt" => "soon"}, %{@key | "acceptable" => nil} | without] do
        api(provider, "GET", @path, 200, answer)

        assert ehosctl(~w(ei-recipients pseudonym-key), opts) ==
                 {1, "",
                  "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"}
      end
    end
  end

  describe "ei-recipients pseudonym-key accept" do
    test "takes the offered key with --yes, and says what follows and to write a new kit",
         %{provider: provider, opts: opts} do
      taken = %{@key | "pinned" => @offered, "pinnedAt" => "2030-03-02T08:00:00Z"}
      api(provider, "POST", @path, 200, Map.put(taken, "later", 1))
      argv = ["ei-recipients", "pseudonym-key", "accept", @offered, "--yes"]

      assert ehosctl(argv, opts) ==
               {0,
                """
                ✓ EHOS now takes the pseudonym key with the fingerprint #{@offered}.
                """,
                """
                ! Each recipient gets a new pseudonym for each person, and must read every view again from the start.
                  Tell the owner of each recipient. EHOS does not take a replaced key again.
                ! Write a new recovery kit. The last kit can hold the replaced key.
                  If the new key is lost too, each recipient gets new pseudonyms again. An installation administrator writes the kit with `ehosctl server recovery-kit --installation local`, and gives it to the company that owns the installation. The kit takes the key from the Secret of the role. First make sure that the key there has the fingerprint that EHOS takes: the Secret can have another key.
                  The installation guide says how: https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#back-up-the-pseudonym-key-of-the-role-ei
                """}

      assert {0, json, ""} = ehosctl(argv ++ ["--json"], opts)

      assert {[
                %{"head" => "Each recipient gets a new pseudonym" <> _read_again},
                %{"head" => "Write a new recovery kit" <> _holds_the_other}
              ], ^taken} =
               json |> JSON.decode!() |> Map.pop("warnings")

      assert json_requests(provider, "POST " <> @path) |> hd() ==
               json_request(@path, %{"fingerprint" => @offered})
    end

    test "asks first, and sends nothing without a yes", %{provider: provider, opts: opts} do
      argv = ["ei-recipients", "pseudonym-key", "accept", @offered]
      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)
      stub(Ehosctl.TerminalMock, :gets, fn "" -> "n\n" end)

      question =
        "Accept the pseudonym key with the fingerprint #{@offered} on the installation local " <>
          "(#{provider.issuer})? Each recipient gets a new pseudonym for each person, and must " <>
          "read every view again from the start. What it read before does not join with what it " <>
          "reads next. EHOS does not take a replaced key again. You cannot undo this. The key " <>
          "that EHOS takes can still be in the recovery kit, an earlier Secret of the role, or an " <>
          "earlier revision of Helm. If nobody replaced that key on purpose, answer no, restore it and restart the role. " <>
          "Then nothing changes for the recipients. If the role has that key again, answer no. " <>
          "EHOS takes it at the next read. Answer yes only if that key is lost, or a person " <>
          "replaced it on purpose, for example because it leaked. [y/N] "

      # With --json or CI, no line over the question names the installation.
      for {argv, env} <- [{argv, %{}}, {argv ++ ["--json"], %{}}, {argv, %{"CI" => "true"}}] do
        stub_env(env)
        assert {2, "", stderr} = ehosctl(argv, opts)
        assert stderr =~ question
        assert stderr =~ "You did not confirm, so the pseudonym key did not change."
      end

      stub_env(%{})

      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> false end)
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> false end)

      assert ehosctl(argv, opts) ==
               {2, "",
                "ehosctl: The pseudonym key did not change, because nobody can answer here. The key " <>
                  "that EHOS takes can still be in the recovery kit, an earlier Secret of the role, or " <>
                  "an earlier revision of Helm. If nobody replaced that key on purpose, restore it and restart the role. " <>
                  "Then nothing changes for the recipients. If the role has that key again, do not " <>
                  "accept another one. Accept another one only if that key is lost, or a person " <>
                  "replaced it on purpose, for example because it leaked. If you accept one, each " <>
                  "recipient gets a new pseudonym for each person, and must read every view again " <>
                  "from the start. What it read before does not join with what it reads next. EHOS " <>
                  "does not take a replaced key again. You cannot undo this. To accept the key, " <>
                  "answer on a terminal, or give --yes.\n"}

      assert FakeProvider.requests(provider, "POST " <> @path) == []

      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)
      stub(Ehosctl.TerminalMock, :gets, fn "" -> "y\n" end)
      api(provider, "POST", @path, 200, %{@key | "pinned" => @offered})
      assert {0, "✓ EHOS now takes the pseudonym key" <> _rest, _question} = ehosctl(argv, opts)
    end

    test "quotes what a terminal acts on in the fingerprint that it is given", %{
      provider: provider,
      opts: opts
    } do
      odd = "c3\n\e[2J\u202E"
      quoted = ~S("c3\n\e[2J\u202E")
      argv = ["ei-recipients", "pseudonym-key", "accept", odd]
      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)
      stub(Ehosctl.TerminalMock, :gets, fn "" -> "n\n" end)

      assert {2, "", stderr} = ehosctl(argv, opts)

      assert stderr =~
               "Accept the pseudonym key with the fingerprint #{quoted} on the installation"

      api(provider, "POST", @path, 200, %{@key | "pinned" => odd})

      assert {0, said, _warnings} = ehosctl(argv ++ ["--yes"], opts)
      assert said == "✓ EHOS now takes the pseudonym key with the fingerprint #{quoted}.\n"
    end

    test "says in its help when to accept a key, and when to restore one", %{opts: opts} do
      assert {0, help, ""} = ehosctl(~w(ei-recipients pseudonym-key accept --help), opts)

      assert help =~
               "Accept the key that the role ei offers. Do this only if the key that EHOS takes is " <>
                 "lost, or a person replaced it on purpose. Each recipient then gets a new pseudonym " <>
                 "for each person. You cannot undo this. In any other case, restore the key that " <>
                 "EHOS takes."
    end

    test "says EHOS's refusal, and where to look when EHOS takes another key",
         %{provider: provider, opts: opts} do
      argv = ["ei-recipients", "pseudonym-key", "accept", @offered, "--yes"]

      api(provider, "POST", @path, 409, %{"error" => "key_not_offered", "message" => @not_offered})

      assert ehosctl(argv, opts) == {1, "", "ehosctl: #{@not_offered}\n"}

      api(provider, "POST", @path, 200, @key)
      assert {1, "", stderr} = ehosctl(argv, opts)
      assert stderr =~ "It answered that something was done, but not as what was asked."
      assert stderr =~ "\n  ehosctl ei-recipients pseudonym-key --installation local\n"
    end
  end
end
