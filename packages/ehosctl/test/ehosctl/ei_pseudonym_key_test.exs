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
                In use   #{@pinned}
                Since    15 January 2030, 10:00 UTC
                """, ""}

      api(provider, "GET", @path, 200, %{@key | "pinned" => nil, "pinnedAt" => nil})

      assert ehosctl(~w(ei-recipients pseudonym-key), opts) ==
               {0,
                """
                · EHOS has no pseudonym key yet.
                  The first read of a recipient takes the key of the role ei.
                """, ""}
    end

    test "says what to do about another key: restore the old one, or accept it",
         %{provider: provider, opts: opts} do
      api(provider, "GET", @path, 200, @another)

      assert ehosctl(~w(ei-recipients pseudonym-key), opts) ==
               {0,
                """
                In use    #{@pinned}
                Since     15 January 2030, 10:00 UTC
                Offered   #{@offered}
                At        1 March 2030, 02:00 UTC

                ! EHOS refused the last read, because the role ei used another pseudonym key.
                  If the recovery kit holds the old key, restore it and restart the role. Then nothing changes for the recipients. If you did this already, the next read clears this warning.

                If the old key is lost, accept the offered one. Each recipient then gets a new pseudonym for each person. You cannot undo this:
                  ehosctl ei-recipients pseudonym-key accept #{@offered} --installation local
                """, ""}
    end

    test "says to restart the role where the other key is one that EHOS replaced",
         %{provider: provider, opts: opts} do
      api(provider, "GET", @path, 200, %{@another | "acceptable" => false})
      assert {0, said, ""} = ehosctl(~w(ei-recipients pseudonym-key), opts)

      assert said =~
               "\n  EHOS replaced that key before, and you cannot accept it again. A pod of the " <>
                 "role still runs with it: restart the role.\n"

      refute said =~ "pseudonym-key accept"
    end

    test "prints EHOS's answer with --json, and refuses another", %{
      provider: provider,
      opts: opts
    } do
      api(provider, "GET", @path, 200, Map.put(@another, "later", 1))
      assert {0, json, ""} = ehosctl(~w(ei-recipients pseudonym-key --json), opts)
      assert JSON.decode!(json) == @another

      for answer <- [%{@key | "pinnedAt" => "soon"}, %{@key | "acceptable" => nil}, %{}] do
        api(provider, "GET", @path, 200, answer)

        assert ehosctl(~w(ei-recipients pseudonym-key), opts) ==
                 {1, "",
                  "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"}
      end
    end
  end

  describe "ei-recipients pseudonym-key accept" do
    test "takes the offered key with --yes, and says what follows",
         %{provider: provider, opts: opts} do
      taken = %{@key | "pinned" => @offered, "pinnedAt" => "2030-03-02T08:00:00Z"}
      api(provider, "POST", @path, 200, taken)
      argv = ["ei-recipients", "pseudonym-key", "accept", @offered, "--yes"]

      assert ehosctl(argv, opts) ==
               {0,
                """
                ✓ EHOS now takes the pseudonym key #{@offered}.
                  Each recipient gets a new pseudonym for each person, and must read every view again from the start. Copy this key to the recovery kit of the company that owns the installation.
                """, ""}

      assert {0, json, ""} = ehosctl(argv ++ ["--json"], opts)
      assert JSON.decode!(json) == taken

      assert json_requests(provider, "POST " <> @path) |> hd() ==
               json_request(@path, %{"fingerprint" => @offered})
    end

    test "asks first, and sends nothing without a yes", %{provider: provider, opts: opts} do
      argv = ["ei-recipients", "pseudonym-key", "accept", @offered]
      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)
      stub(Ehosctl.TerminalMock, :gets, fn "" -> "n\n" end)

      assert {2, "", stderr} = ehosctl(argv, opts)

      assert stderr =~
               "Accept the pseudonym key #{@offered}? Each recipient gets a new pseudonym for each " <>
                 "person, and must read every view again from the start. You cannot undo this. If " <>
                 "the recovery kit holds the old key, answer no and restore it: then nothing " <>
                 "changes for the recipients."

      assert stderr =~ "You did not confirm, so the pseudonym key did not change."

      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> false end)
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> false end)

      assert ehosctl(argv, opts) ==
               {2, "",
                "ehosctl: The pseudonym key did not change: ehosctl asks before EHOS takes " <>
                  "another one, and nobody can answer here. Answer on a terminal, or give --yes.\n"}

      assert FakeProvider.requests(provider, "POST " <> @path) == []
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
