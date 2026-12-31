defmodule Ehosctl.SecondFactorTest do
  # `ehosctl second-factor show | require | off` (EmpoweredHouse/eh-os#2952): the second factor
  # that EHOS requires of every person from a day, at `/api/v1/installation/second-factor-requirement`.
  # After the Enterprise license ends, it covers only some people (EmpoweredHouse/eh-os#2961).
  use Ehosctl.SignInCase

  import Hammox

  @path "/api/v1/installation/second-factor-requirement"

  # EHOS's own sentences, as its API answers them (eh-os `docs/refusals.md`).
  @no_second_factor "EHOS did not set the day. You have no second factor, and the requirement " <>
                      "would stop you. Add one on the tab Second factor of your account first."
  @date_passed "EHOS did not set the day. The day has passed. Choose today or a later day."

  setup %{provider: provider, opts: opts} do
    login!(provider, opts)
    :ok
  end

  defp reading(starts_on, in_force, without),
    do: %{"starts_on" => starts_on, "in_force" => in_force, "without_second_factor" => without}

  # After the license ended on 25 January 2030, as an EHOS that covers only some people answers.
  defp ended(reading, started, not_covered),
    do:
      Map.merge(reading, %{
        "lapsed_on" => "2030-01-25",
        "started" => started,
        "not_covered" => not_covered
      })

  describe "second-factor show after the Enterprise license ended" do
    test "says when it ended, and how many people the requirement does not cover",
         %{provider: provider, opts: opts} do
      api(provider, "GET", @path, 200, ended(reading("2030-01-15", true, 2), true, 3))

      assert ehosctl(~w(second-factor show), opts) ==
               {0,
                """
                Required                  from 15 January 2030, 00:00 UTC
                In force                  yes
                License ended             25 January 2030
                Not covered               3 people, who joined after the license ended
                Without a second factor   2 people
                """, ""}

      api(provider, "GET", @path, 200, ended(reading("2030-01-15", true, 2), true, 3))

      assert {0, json, ""} = ehosctl(~w(second-factor show --json), opts)
      assert JSON.decode!(json) == ended(reading("2030-01-15", true, 2), true, 3)
    end

    test "says that a requirement whose day had not come does not start",
         %{provider: provider, opts: opts} do
      api(provider, "GET", @path, 200, ended(reading("2030-02-01", false, 0), false, 14))

      assert ehosctl(~w(second-factor show), opts) ==
               {0,
                """
                Required                  from 1 February 2030, 00:00 UTC
                In force                  no: the Enterprise license ended before the day
                License ended             25 January 2030
                Not covered               14 people: the requirement does not start
                Without a second factor   no one
                """, ""}
    end

    test "a day moved later says that the requirement does not start",
         %{provider: provider, opts: opts} do
      api(provider, "PUT", @path, 200, ended(reading("2030-03-01", false, 0), false, 14))

      assert ehosctl(~w(second-factor require --from 2030-03-01), opts) ==
               {0,
                """
                ✓ The day of the requirement is 1 March 2030, 00:00 UTC.
                  The Enterprise license ended before the day, so the requirement does not start.
                  A new Enterprise license starts it, and gives each person it covers at least 7 days.

                  In force                  no: the Enterprise license ended before the day
                  License ended             25 January 2030
                  Not covered               14 people: the requirement does not start
                  Without a second factor   no one
                """, ""}
    end

    test "a day moved later, after the day had come, says whom the requirement covers",
         %{provider: provider, opts: opts} do
      api(provider, "PUT", @path, 200, ended(reading("2030-03-01", false, 2), true, 3))

      assert ehosctl(~w(second-factor require --from 2030-03-01), opts) ==
               {0,
                """
                ✓ From 1 March 2030, 00:00 UTC, EHOS requires a second factor of each person whose account existed when the Enterprise license ended.
                  Until then, EHOS asks each covered person with no second factor to add one at each sign-in.
                  If the day is set or moves and the installation sends mail, EHOS mails them too.
                  From the day, a covered person with no second factor can open only the page that adds one, and cannot sign in a terminal.

                  In force                  no
                  License ended             25 January 2030
                  Not covered               3 people, who joined after the license ended
                  Without a second factor   2 people
                """, ""}
    end

    test "a requirement in force after the license ended says it holds the covered people",
         %{provider: provider, opts: opts} do
      api(provider, "PUT", @path, 200, ended(reading("2030-01-15", true, 2), true, 3))

      assert ehosctl(~w(second-factor require --from 2030-01-15), opts) ==
               {0,
                """
                ✓ From 15 January 2030, 00:00 UTC, EHOS requires a second factor of each person whose account existed when the Enterprise license ended.
                  This is in force now: a covered person with no second factor can open only the page that adds one, and cannot sign in a terminal.

                  In force                  yes
                  License ended             25 January 2030
                  Not covered               3 people, who joined after the license ended
                  Without a second factor   2 people
                """, ""}
    end

    test "refuses fields that are not a reading", %{provider: provider, opts: opts} do
      for answer <- [
            ended(reading("2030-01-15", true, 2), "yes", 3),
            ended(reading("2030-01-15", true, 2), true, -1),
            Map.put(reading("2030-01-15", true, 2), "lapsed_on", "25 January 2030"),
            Map.put(reading("2030-01-15", true, 2), "lapsed_on", "2030-01-25"),
            Map.put(reading("2030-01-15", true, 2), "started", false),
            ended(reading("2030-01-15", true, 2), false, 3)
          ] do
        api(provider, "GET", @path, 200, answer)

        assert ehosctl(~w(second-factor show), opts) ==
                 {1, "",
                  "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"}
      end
    end
  end

  describe "second-factor show" do
    test "shows the day, whether it is in force, and the people without a second factor",
         %{provider: provider, opts: opts} do
      api(provider, "GET", @path, 200, reading("2030-02-01", false, 12))

      assert ehosctl(~w(second-factor show), opts) ==
               {0,
                """
                Required                  from 1 February 2030, 00:00 UTC
                In force                  no
                Without a second factor   12 people
                """, ""}

      api(provider, "GET", @path, 200, Map.put(reading("2026-12-01", true, 1), "later", 1))

      assert {0, json, ""} = ehosctl(~w(second-factor show --json), opts)
      assert JSON.decode!(json) == reading("2026-12-01", true, 1)
    end

    test "says that EHOS requires no second factor", %{provider: provider, opts: opts} do
      api(provider, "GET", @path, 200, reading(nil, false, 0))

      assert ehosctl(~w(second-factor show), opts) ==
               {0,
                """
                Required                  no
                Without a second factor   no one
                """, ""}
    end

    test "refuses an answer that is not a reading", %{provider: provider, opts: opts} do
      for answer <- [
            reading("1 February 2030", false, 1),
            reading("2030-02-01", "no", 1),
            reading("2030-02-01", false, -1),
            Map.delete(reading(nil, false, 0), "in_force")
          ] do
        api(provider, "GET", @path, 200, answer)

        assert ehosctl(~w(second-factor show), opts) ==
                 {1, "",
                  "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"}
      end
    end

    test "says EHOS's refusal in its words", %{provider: provider, opts: opts} do
      message =
        "Reading and changing the requirement of a second factor needs " <>
          "ehos.second_factor_requirement.manage. Ask an administrator of EHOS."

      api(provider, "GET", @path, 403, %{"error" => "missing_capability", "message" => message})

      assert ehosctl(~w(second-factor show), opts) == {3, "", "ehosctl: #{message}\n"}
    end

    test "says that an older EHOS lacks the route", %{provider: provider, opts: opts} do
      api(provider, "GET", @path, 404, %{"error" => "no_route", "message" => "No such route."})

      api(provider, "GET", "/api/v1", 200, %{
        "component" => "ehos",
        "version" => "0.60.0",
        "produces" => ["ehos.api/v1"],
        "accepts" => [],
        "requires" => %{},
        "routes" => [%{"method" => "GET", "path" => "/api/v1/license"}]
      })

      assert ehosctl(~w(second-factor show), opts) ==
               {1, "",
                "ehosctl: #{provider.issuer} runs EHOS 0.60.0, which has no " <>
                  "`GET #{@path}`: this command needs a later EHOS. The operator upgrades " <>
                  "EHOS to have it.\n"}
    end
  end

  describe "second-factor require" do
    test "sets the day, and says what follows", %{provider: provider, opts: opts} do
      api(provider, "PUT", @path, 200, reading("2030-02-01", false, 12))

      assert ehosctl(~w(second-factor require --from 2030-02-01), opts) ==
               {0,
                """
                ✓ EHOS requires a second factor of every person from 1 February 2030, 00:00 UTC.
                  Until then, EHOS asks each covered person with no second factor to add one at each sign-in.
                  If the day is set or moves and the installation sends mail, EHOS mails them too.
                  From the day, a person with no second factor can open only the page that adds one, and cannot sign in a terminal.

                  In force                  no
                  Without a second factor   12 people
                """, ""}

      api(provider, "PUT", @path, 200, reading("2026-12-27", true, 0))

      assert {0, json, ""} =
               ehosctl(~w(second-factor require --from 2026-12-27 --json), opts)

      assert JSON.decode!(json) == reading("2026-12-27", true, 0)

      assert json_requests(provider, "PUT " <> @path) == [
               json_request(@path, %{"starts_on" => "2030-02-01"}),
               json_request(@path, %{"starts_on" => "2026-12-27"})
             ]
    end

    test "says that a day of today is in force now", %{provider: provider, opts: opts} do
      api(provider, "PUT", @path, 200, reading("2026-12-27", true, 0))

      assert ehosctl(~w(second-factor require --from 2026-12-27), opts) ==
               {0,
                """
                ✓ EHOS requires a second factor of every person from 27 December 2026, 00:00 UTC.
                  This is in force now: a person with no second factor can open only the page that adds one, and cannot sign in a terminal.

                  In force                  yes
                  Without a second factor   no one
                """, ""}
    end

    test "refuses a day that is not YYYY-MM-DD before anything is sent",
         %{provider: provider, opts: opts} do
      for day <- ["1 February 2030", "2030-2-1", "2030-02-30", "20300201"] do
        assert {2, "", stderr} = ehosctl(["second-factor", "require", "--from", day], opts)
        assert stderr =~ "a day as YYYY-MM-DD"
      end

      assert {2, "", _stderr} = ehosctl(~w(second-factor require), opts)
      assert FakeProvider.requests(provider, "PUT " <> @path) == []
    end

    test "says EHOS's refusals in their words, and the Enterprise feature with --json",
         %{provider: provider, opts: opts} do
      api(provider, "PUT", @path, 409, %{
        "error" => "no_second_factor",
        "message" => @no_second_factor
      })

      assert ehosctl(~w(second-factor require --from 2030-02-01), opts) ==
               {1, "", "ehosctl: #{@no_second_factor}\n"}

      api(provider, "PUT", @path, 422, %{"error" => "date_passed", "message" => @date_passed})

      assert ehosctl(~w(second-factor require --from 2026-01-01), opts) ==
               {2, "", "ehosctl: #{@date_passed}\n"}

      message =
        "The license in force does not turn on the Enterprise feature required_second_factor. " <>
          "Ask EmpoweredHouse for an Enterprise license."

      api(provider, "PUT", @path, 409, %{
        "error" => "enterprise_required",
        "feature" => "required_second_factor",
        "state" => "not_licensed",
        "message" => message
      })

      assert {1, "", json} =
               ehosctl(~w(second-factor require --from 2030-02-01 --json), opts)

      assert JSON.decode!(json) == %{
               "error" => %{
                 "code" => "enterprise_required",
                 "feature" => "required_second_factor",
                 "state" => "not_licensed",
                 "kind" => "failed",
                 "message" => message
               }
             }
    end
  end

  describe "an answer for another change" do
    test "require says that a change was done, but not as asked, when the day is not the one sent",
         %{provider: provider, opts: opts} do
      api(provider, "PUT", @path, 200, reading("2030-03-01", false, 3))

      assert ehosctl(~w(second-factor require --from 2030-02-01), opts) ==
               {1, "", not_as_asked(provider)}

      api(provider, "PUT", @path, 200, reading(nil, false, 3))

      assert ehosctl(~w(second-factor require --from 2030-02-01), opts) ==
               {1, "", not_as_asked(provider)}
    end

    test "off says that a change was done, but not as asked, when a day stays",
         %{provider: provider, opts: opts} do
      api(provider, "DELETE", @path, 200, reading("2030-02-01", false, 3))
      assert ehosctl(~w(second-factor off --yes), opts) == {1, "", not_as_asked(provider)}
    end
  end

  describe "second-factor off" do
    test "turns the requirement off with --yes, and says what stays",
         %{provider: provider, opts: opts} do
      api(provider, "DELETE", @path, 200, reading(nil, false, 12))

      assert ehosctl(~w(second-factor off --yes), opts) ==
               {0,
                """
                ✓ EHOS no longer requires a second factor.
                  People keep the second factors that they added.

                  Without a second factor   12 people
                """, ""}

      api(provider, "DELETE", @path, 200, reading(nil, false, 1))

      assert {0, json, ""} = ehosctl(~w(second-factor off --yes --json), opts)
      assert JSON.decode!(json) == reading(nil, false, 1)
    end

    test "turns nothing off without a yes", %{provider: provider, opts: opts} do
      mock_typed("n\n")

      assert {2, "", stderr} = ehosctl(~w(second-factor off), opts)

      assert stderr =~
               "Turn off the requirement of a second factor? People with no second factor " <>
                 "can then sign in with a password alone."

      assert stderr =~ "You did not confirm, so the requirement did not change."

      mock_no_terminal()

      assert ehosctl(~w(second-factor off), opts) ==
               {2, "",
                "ehosctl: The requirement did not change: ehosctl asks before it turns the " <>
                  "requirement off, and nobody can answer here. Answer on a terminal, or give " <>
                  "--yes.\n"}

      assert FakeProvider.requests(provider, "DELETE " <> @path) == []

      mock_typed("y\n")
      api(provider, "DELETE", @path, 200, reading(nil, false, 0))

      assert {0, "✓ EHOS no longer requires a second factor.\n" <> _rest, _question} =
               ehosctl(~w(second-factor off), opts)
    end
  end

  defp mock_typed(typed) do
    stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
    stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)
    stub(Ehosctl.TerminalMock, :gets, fn "" -> typed end)
  end

  # No terminal to ask on, as in a job: nothing is asked.
  defp mock_no_terminal do
    stub(Ehosctl.TerminalMock, :input_terminal?, fn -> false end)
    stub(Ehosctl.TerminalMock, :error_terminal?, fn -> false end)
    stub(Ehosctl.TerminalMock, :gets, fn _prompt -> flunk("ehosctl asked without a terminal") end)
  end

  # What ehosctl says when EHOS answers for another change than the one asked.
  defp not_as_asked(provider),
    do:
      "ehosctl: #{provider.issuer} answered with something ehosctl cannot read. It answered " <>
        "that something was done, but not as what was asked.\nWhat to do:\n  See what was " <>
        "done:\n  ehosctl second-factor show --installation localhost\n"
end
