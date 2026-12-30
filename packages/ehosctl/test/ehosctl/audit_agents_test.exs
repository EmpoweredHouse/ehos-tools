defmodule Ehosctl.AuditAgentsTest do
  # `ehosctl audit`, `activity` and `agents` (eh-os#343). Not async, through
  # `Ehosctl.SignInCase`: its `ehosctl/2` captures stderr, which every process shares.
  use Ehosctl.SignInCase

  @row %{
    "id" => "e-1",
    "occurred_at" => "2026-10-10T18:32:31.004211Z",
    "actor" => "ada@example.com",
    "via" => "api",
    "action" => "role_binding.bind",
    "capability" => "ehos.role_binding.manage",
    "outcome" => "refused",
    "reason" => "not_in_force",
    "application" => "ledger",
    "environment" => "staging",
    "subject" => "bob@example.com",
    "details" => %{"role" => "ledger.nope"}
  }

  @agent %{"id" => "a-1", "name" => "month-closer", "created_at" => "2026-10-10T18:00:00Z"}
  @agent_id "6e1f0d2c-0000-4000-8000-000000000006"

  setup %{provider: provider, opts: opts} do
    login!(provider, opts)
    :ok
  end

  describe "audit" do
    test "prints the newest decisions, as the page shows them", %{provider: provider, opts: opts} do
      serve(provider, "/api/v1/audit", [@row])

      {0, stdout, ""} = ehosctl(["audit"], opts)

      assert stdout == """
             WHEN                        WHO              ACTION             OUTCOME                WHERE              ABOUT            DETAILS
             10 October 2026, 18:32 UTC  ada@example.com  role_binding.bind  refused: not_in_force  ledger in staging  bob@example.com  {"role":"ledger.nope"}
             """

      # One row more than the 100 printed, to tell whether older ones remain.
      assert FakeProvider.requests(provider, "GET /api/v1/audit") == [
               list_request("/api/v1/audit", %{"limit" => "101"})
             ]
    end

    test "follows the pages up to --limit, and says older ones remain",
         %{provider: provider, opts: opts} do
      serve(provider, "/api/v1/audit", Enum.map(1..5, &row/1))

      {0, json, ""} = ehosctl(["audit", "--limit", "3", "--json"], opts)
      assert JSON.decode!(json) == %{"events" => Enum.map(1..3, &row/1), "more" => true}

      {0, stdout, ""} = ehosctl(["audit", "--limit", "3"], opts)

      assert stdout == """
             WHEN                        WHO              ACTION             OUTCOME                WHERE              ABOUT            DETAILS
             10 October 2026, 18:32 UTC  ada@example.com  role_binding.bind  refused: not_in_force  ledger in staging  bob@example.com  {"n":1}
             10 October 2026, 18:32 UTC  ada@example.com  role_binding.bind  refused: not_in_force  ledger in staging  bob@example.com  {"n":2}
             10 October 2026, 18:32 UTC  ada@example.com  role_binding.bind  refused: not_in_force  ledger in staging  bob@example.com  {"n":3}
             Older decisions remain. Give a larger --limit to read them.
             """

      {0, json, ""} = ehosctl(["audit", "--json"], opts)
      assert JSON.decode!(json) == %{"events" => Enum.map(1..5, &row/1), "more" => false}
    end

    test "a last page exactly full is the last when the next is empty, and a page is at most 500",
         %{provider: provider, opts: opts} do
      # Two rows: `--limit 2` asks for three, gets two and no next page, and so has them all.
      serve_full_pages(provider, 2)

      {0, json, ""} = ehosctl(["audit", "--limit", "2", "--json"], opts)
      assert JSON.decode!(json) == %{"events" => [row(1), row(2)], "more" => false}

      # 500 rows: a page of 500 is full, so EHOS names a next one, which is empty.
      serve_full_pages(provider, 500)
      all = %{"events" => Enum.map(1..500, &row/1), "more" => false}

      {0, json, ""} = ehosctl(["audit", "--limit", "500", "--json"], opts)
      assert JSON.decode!(json) == all

      {0, json, ""} = ehosctl(["audit", "--limit", "600", "--json"], opts)
      assert JSON.decode!(json) == all

      {0, json, ""} = ehosctl(["audit", "--limit", "10000", "--json"], opts)
      assert JSON.decode!(json) == all

      first = list_request("/api/v1/audit", %{"limit" => "500"})
      next = list_request("/api/v1/audit", %{"limit" => "500", "after" => "end"})

      assert FakeProvider.requests(provider, "GET /api/v1/audit") ==
               [
                 list_request("/api/v1/audit", %{"limit" => "3"})
                 | [first, next, first, next, first, next]
               ]

      assert ehosctl(["audit", "--limit", "10001"], opts) ==
               {2, "",
                "ehosctl: --limit is outside the range. Give a whole number from 1 to 10000.\n"}
    end

    test "says who acted when nobody did, and refuses a --limit below 1",
         %{provider: provider, opts: opts} do
      release = %{@row | "actor" => nil, "via" => "release", "application" => nil}
      serve(provider, "/api/v1/audit", [release])

      {0, stdout, ""} = ehosctl(["audit"], opts)

      assert stdout == """
             WHEN                        WHO                ACTION             OUTCOME                WHERE               ABOUT            DETAILS
             10 October 2026, 18:32 UTC  a release command  role_binding.bind  refused: not_in_force  the whole platform  bob@example.com  {"role":"ledger.nope"}
             """

      assert ehosctl(["audit", "--limit", "0"], opts) ==
               {2, "",
                "ehosctl: --limit is outside the range. Give a whole number from 1 to 10000.\n"}
    end

    test "--app, --env and --outcome narrow the rows EHOS reads", %{
      provider: provider,
      opts: opts
    } do
      serve(provider, "/api/v1/audit", [@row])

      {0, _stdout, ""} = ehosctl(["audit", "--app", "ledger", "--outcome", "refused"], opts)
      {0, _stdout, ""} = ehosctl(["audit", "--env", "staging"], opts)

      assert FakeProvider.requests(provider, "GET /api/v1/audit") == [
               list_request("/api/v1/audit", %{
                 "limit" => "101",
                 "where" => "application:ledger",
                 "outcome" => "refused"
               }),
               list_request("/api/v1/audit", %{"limit" => "101", "where" => "environment:staging"})
             ]
    end

    test "says when no decision matches, and refuses a place twice or an unknown outcome",
         %{provider: provider, opts: opts} do
      serve(provider, "/api/v1/audit", [])

      assert ehosctl(["audit", "--outcome", "allowed"], opts) ==
               {0,
                "· No decisions match.\n  Give another --app, --env or --outcome to see more.\n",
                ""}

      assert ehosctl(["audit", "--app", "ledger", "--env", "staging"], opts) ==
               {2, "", "ehosctl: Give --app or --env, not both.\n"}

      assert ehosctl(["audit", "--outcome", "maybe"], opts) ==
               {2, "", "ehosctl: --outcome is allowed or refused.\n"}

      assert FakeProvider.requests(provider, "GET /api/v1/audit") == [
               list_request("/api/v1/audit", %{"limit" => "101", "outcome" => "allowed"})
             ]
    end

    test "an installation that answers rows outside the filter is said not to narrow, and exits 1",
         %{provider: provider, opts: opts} do
      serve(provider, "/api/v1/audit", [@row])

      for args <- [["--outcome", "allowed"], ["--app", "billing"], ["--env", "production"]] do
        assert ehosctl(["audit" | args], opts) ==
                 {1, "",
                  "ehosctl: #{provider.issuer} does not narrow the audit record yet, so ehosctl " <>
                    "shows no rows. Leave out --app, --env and --outcome to list every decision.\n"}
      end
    end

    test "an empty --app or --env is refused before anything is sent",
         %{provider: provider, opts: opts} do
      assert ehosctl(["audit", "--app", ""], opts) ==
               {2, "", "ehosctl: --app needs the name of an application.\n"}

      assert ehosctl(["audit", "--env", ""], opts) ==
               {2, "", "ehosctl: --env needs the name of an environment.\n"}

      assert FakeProvider.requests(provider, "GET /api/v1/audit") == []
    end

    test "a refused read exits 3, and a row EHOS would not give is not printed",
         %{provider: provider, opts: opts} do
      FakeProvider.stub_api(provider, "GET", "/api/v1/audit", fn _ ->
        {403,
         %{"error" => "forbidden", "message" => "Reading the audit record needs ehos.audit.read."}}
      end)

      assert ehosctl(["audit"], opts) ==
               {3, "", "ehosctl: Reading the audit record needs ehos.audit.read.\n"}

      serve(provider, "/api/v1/audit", [%{@row | "details" => "not a map"}])

      assert ehosctl(["audit"], opts) ==
               {1, "",
                "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"}
    end
  end

  describe "activity" do
    test "reads one's own rows, in pages", %{provider: provider, opts: opts} do
      serve(provider, "/api/v1/me/activity", Enum.map(1..3, &row/1))

      {0, json, ""} = ehosctl(["activity", "--json"], opts)
      assert JSON.decode!(json) == %{"events" => Enum.map(1..3, &row/1), "more" => false}

      assert FakeProvider.requests(provider, "GET /api/v1/me/activity") == [
               list_request("/api/v1/me/activity", %{"limit" => "101"}),
               list_request("/api/v1/me/activity", %{"limit" => "2", "after" => "2"})
             ]
    end

    test "a next page anywhere but the list's own is not followed", %{
      provider: provider,
      opts: opts
    } do
      for target <- [
            "/api/v1/people?after=x",
            "/api/v1/audit?after=x",
            "/api/v1/me/activity/x?after=x"
          ] do
        serve_next_page_at(provider, target)

        assert ehosctl(["activity"], opts) ==
                 {1, "",
                  "ehosctl: #{provider.issuer} gave a link to a next page outside this list. " <>
                    "ehosctl does not follow it, so the list is not complete.\n"}
      end

      assert FakeProvider.requests(provider, "GET /api/v1/people") == []
    end
  end

  describe "agents" do
    test "says when one has no agents, and how to create one", %{provider: provider, opts: opts} do
      FakeProvider.stub_api(provider, "GET", "/api/v1/me/agents", fn _ ->
        {200, %{"agents" => []}}
      end)

      assert ehosctl(["agents", "list"], opts) ==
               {0,
                """
                · You have no agents.

                Next:
                  ehosctl agents create NAME --installation localhost
                """, ""}
    end

    test "lists and creates one's agents", %{provider: provider, opts: opts} do
      FakeProvider.stub_api(provider, "GET", "/api/v1/me/agents", fn _ ->
        {200, %{"agents" => [@agent]}}
      end)

      {0, stdout, ""} = ehosctl(["agents", "list"], opts)

      assert stdout == """
             NAME          CREATED                     ID
             month-closer  10 October 2026, 18:00 UTC  a-1
             """

      FakeProvider.stub_api(provider, "POST", "/api/v1/me/agents", fn _ ->
        {201, %{"agent" => %{@agent | "id" => @agent_id}}}
      end)

      assert ehosctl(["agents", "create", "month-closer"], opts) ==
               {0,
                """
                ✓ Created the agent month-closer.
                  ID      #{@agent_id}
                  Roles   none yet

                Next:
                  ehosctl role-bindings bind ROLE --to #{@agent_id} --installation localhost
                """, ""}

      assert FakeProvider.requests(provider, "POST /api/v1/me/agents") == [
               %{
                 path: "/api/v1/me/agents",
                 query: %{},
                 body: ~s({"name":"month-closer"}),
                 content_type: "application/json"
               }
             ]
    end

    test "a name that prints as nothing is refused before it is sent",
         %{provider: provider, opts: opts} do
      for {name, shown} <- [
            {"a\u202Eb", ~S("a\u202Eb")},
            {"bot\n", ~S("bot\n")},
            {"a\u2028b", ~S("a\u2028b")}
          ] do
        assert ehosctl(["agents", "create", name], opts) ==
                 {2, "",
                  "ehosctl: #{shown} contains characters that do not print or that move the " <>
                    "text around them. Give a name that a person can read.\n"}
      end

      assert FakeProvider.requests(provider, "POST /api/v1/me/agents") == []

      # Joiners stay: emoji and several scripts are written with them.
      FakeProvider.stub_api(provider, "POST", "/api/v1/me/agents", fn %{body: body} ->
        {201, %{"agent" => %{"id" => @agent_id, "name" => JSON.decode!(body)["name"]}}}
      end)

      for {name, shown} <- [
            {"\u{1F9D1}\u200D\u{1F4BB} coder", "\"\u{1F9D1}\\u200D\u{1F4BB} coder\""},
            {"\u0645\u06CC\u200C\u062E\u0648\u0627\u0647\u0645",
             "\"\u0645\u06CC\\u200C\u062E\u0648\u0627\u0647\u0645\""}
          ] do
        assert ehosctl(["agents", "create", name], opts) ==
                 {0,
                  "✓ Created the agent #{shown}.\n  ID      #{@agent_id}\n  Roles   none yet\n\n" <>
                    "Next:\n  ehosctl role-bindings bind ROLE --to #{@agent_id} --installation " <>
                    "localhost\n", ""}
      end
    end

    # EHOS gives the ID; under Next, a person pastes it into a shell.
    test "an ID that is not a UUID is not EHOS's answer, and says to look", %{
      provider: provider,
      opts: opts
    } do
      for id <- ["a 1;x", "--installation=other", String.duplicate("a", 70_000)] do
        FakeProvider.stub_api(provider, "POST", "/api/v1/me/agents", fn _request ->
          {201, %{"agent" => %{"id" => id, "name" => "month-closer"}}}
        end)

        assert ehosctl(["agents", "create", "month-closer"], opts) ==
                 {1, "",
                  "ehosctl: #{provider.issuer} answered with something ehosctl cannot read. It " <>
                    "answered that something was done, but not as what was asked.\nWhat to do:\n" <>
                    "  See what was done:\n  ehosctl agents list --installation localhost\n"}
      end
    end

    test "a name used already exits 2, and one past the cap exits 1",
         %{provider: provider, opts: opts} do
      for {status, code, exit} <- [{422, "invalid", 2}, {409, "too_many_agents", 1}] do
        FakeProvider.stub_api(provider, "POST", "/api/v1/me/agents", fn _ ->
          {status, %{"error" => code, "message" => "EHOS says #{code}."}}
        end)

        assert ehosctl(["agents", "create", "helper"], opts) ==
                 {exit, "", "ehosctl: EHOS says #{code}.\n"}
      end
    end
  end

  defp row(n), do: %{@row | "id" => "e-#{n}", "details" => %{"n" => n}}

  # Pages of `rows`, two to a page, each naming the next by its first row's index.
  defp serve(provider, path, rows) do
    FakeProvider.stub_api(provider, "GET", path, fn %{query: query} ->
      start = String.to_integer(query["after"] || "0")
      page = Enum.slice(rows, start, 2)
      next = start + 2

      if next < length(rows),
        do:
          {200, [{"link", ~s(<#{path}?limit=2&after=#{next}>; rel="next")}], %{"events" => page}},
        else: {200, %{"events" => page}}
    end)
  end

  # A record of `total` rows that all fit on the first page, as EHOS answers it: a next page
  # named whenever one is full, however many rows remain, and that one empty.
  defp serve_full_pages(provider, total) do
    FakeProvider.stub_api(provider, "GET", "/api/v1/audit", fn %{query: query} ->
      limit = String.to_integer(query["limit"])

      case query["after"] do
        nil -> first_page(limit, total)
        "end" -> {200, %{"events" => []}}
      end
    end)
  end

  # The first `limit` rows, and a link to the next page when they fill it.
  defp first_page(limit, total) do
    rows = Enum.map(1..min(limit, total), &row/1)

    link =
      if length(rows) == limit,
        do: [{"link", ~s(</api/v1/audit?limit=#{limit}&after=end>; rel="next")}],
        else: []

    {200, link, %{"events" => rows}}
  end

  defp list_request(path, query),
    do: %{path: path, query: query, body: "", content_type: nil}

  defp serve_next_page_at(provider, target) do
    FakeProvider.stub_api(provider, "GET", "/api/v1/me/activity", fn _ ->
      {200, [{"link", ~s(<#{target}>; rel="next")}], %{"events" => [row(1)]}}
    end)
  end
end
