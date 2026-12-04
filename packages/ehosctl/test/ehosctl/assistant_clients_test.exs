defmodule Ehosctl.AssistantClientsTest do
  # `ehosctl assistant-clients` (eh-os D-214, EmpoweredHouse/eh-os#2159): the AI assistants'
  # clients an installation lists, from `/api/v1/assistant-clients`.
  use Ehosctl.SignInCase

  @url "https://claude.ai/oauth/mcp-oauth-client-metadata"

  # EHOS's own sentences (eh-os `EhosWeb.AssistantClientsLive.refusal/1`).
  @forbidden "Listing an AI assistant client needs ehos.assistant_client.manage. Ask an " <>
               "administrator of EHOS for the role ehos.administrator."
  @host_not_named "The installation does not name this host for AI assistant clients. Add the " <>
                    "host to the chart value governance.assistants.clientHosts, then list the URL."

  # A client as eh-os's `docs/installation-api.md` gives it.
  @web %{
    "id" => "0d6f8a52-5c6e-4b8e-9a51-6c1b0f3e2a10",
    "url" => @url,
    "on_computer" => false,
    "listed_by" => "admin@client.example",
    "listed_at" => "2026-12-04T10:00:00.000000Z"
  }

  @computer %{
    @web
    | "id" => "6a1e0b9c-3f2d-4c55-8e7a-1d9b2c4f5e60",
      "url" => "https://claude.ai/oauth/claude-code-client-metadata",
      "on_computer" => true,
      "listed_by" => nil
  }

  setup %{provider: provider, opts: opts} do
    login!(provider, opts)
    :ok
  end

  describe "assistant-clients" do
    test "lists the clients, and drops fields it does not know", %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/assistant-clients", 200, %{
        "assistant_clients" => [Map.put(@web, "later", 1), @computer]
      })

      assert ehosctl(~w(assistant-clients), opts) ==
               {0,
                """
                 CLIENT URL                                           KIND                     LISTED BY             LISTED
                 https://claude.ai/oauth/mcp-oauth-client-metadata    web                      admin@client.example  4 December 2026, 10:00 UTC
                 https://claude.ai/oauth/claude-code-client-metadata  program on the computer  <none>                4 December 2026, 10:00 UTC
                """, ""}

      {0, json, ""} = ehosctl(~w(assistant-clients --json), opts)
      assert JSON.decode!(json) == %{"assistant_clients" => [@web, @computer]}
    end

    test "says how a client gets here when none is listed", %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/assistant-clients", 200, %{"assistant_clients" => []})

      assert ehosctl(~w(assistant-clients), opts) ==
               {0,
                "No AI assistant clients. A client shows here when an administrator lists its " <>
                  "URL with ehosctl assistant-clients add.\n", ""}
    end

    test "says EHOS's refusal, and refuses an answer it cannot read", %{
      provider: provider,
      opts: opts
    } do
      api(provider, "GET", "/api/v1/assistant-clients", 403, %{
        "error" => "forbidden",
        "message" => @forbidden
      })

      assert ehosctl(~w(assistant-clients), opts) ==
               {3, "", "ehosctl: #{@forbidden}\n"}

      api(provider, "GET", "/api/v1/assistant-clients", 200, %{
        "assistant_clients" => [%{@web | "on_computer" => "yes"}]
      })

      assert ehosctl(~w(assistant-clients), opts) ==
               {1, "",
                "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"}
    end
  end

  describe "assistant-clients add" do
    test "lists a URL, as a program on the computer when told", %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/assistant-clients", 201, @computer)

      assert ehosctl(
               ["assistant-clients", "add", @computer["url"], "--on-computer"],
               opts
             ) ==
               {0, "Listed #{@computer["url"]}. People can now sign in to EHOS from it.\n", ""}

      assert json_requests(provider, "POST /api/v1/assistant-clients") == [
               json_request("/api/v1/assistant-clients", %{
                 "url" => @computer["url"],
                 "on_computer" => true
               })
             ]
    end

    test "gives the client under --json", %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/assistant-clients", 201, @web)

      {0, json, ""} = ehosctl(["assistant-clients", "add", @url, "--json"], opts)
      assert JSON.decode!(json) == @web

      assert [%{body: %{"on_computer" => false}}] =
               json_requests(provider, "POST /api/v1/assistant-clients")
    end

    test "says EHOS's refusal", %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/assistant-clients", 422, %{
        "error" => "host_not_named",
        "message" => @host_not_named
      })

      assert ehosctl(["assistant-clients", "add", "https://other.example/c.json"], opts) ==
               {2, "", "ehosctl: #{@host_not_named}\n"}
    end

    test "says EHOS's refusal of a URL listed already, and exits 1", %{
      provider: provider,
      opts: opts
    } do
      api(provider, "POST", "/api/v1/assistant-clients", 409, %{
        "error" => "taken",
        "message" => "This URL is listed already."
      })

      assert ehosctl(["assistant-clients", "add", @url], opts) ==
               {1, "", "ehosctl: This URL is listed already.\n"}
    end
  end

  describe "assistant-clients remove" do
    test "removes the client of a URL by its id with --yes", %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/assistant-clients", 200, %{
        "assistant_clients" => [@computer, @web]
      })

      api(provider, "DELETE", "/api/v1/assistant-clients/#{@web["id"]}", 200, @web)

      assert ehosctl(["assistant-clients", "remove", @url, "--yes"], opts) ==
               {0, "Removed #{@url}. EHOS ends each sign-in from it within 10 minutes.\n", ""}

      assert length(
               FakeProvider.requests(provider, "DELETE /api/v1/assistant-clients/#{@web["id"]}")
             ) == 1
    end

    test "says when no client has the URL, and removes nothing", %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/assistant-clients", 200, %{"assistant_clients" => [@computer]})

      assert ehosctl(["assistant-clients", "remove", @url, "--yes"], opts) ==
               {1, "",
                "ehosctl: EHOS lists no AI assistant client at #{@url}.\nWhat to do:\n" <>
                  "  See the clients:\n  ehosctl assistant-clients --installation local\n"}

      assert FakeProvider.requests(provider, "DELETE /api/v1/assistant-clients/#{@web["id"]}") ==
               []
    end

    test "says EHOS's refusal when the client went meanwhile", %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/assistant-clients", 200, %{"assistant_clients" => [@web]})

      api(provider, "DELETE", "/api/v1/assistant-clients/#{@web["id"]}", 404, %{
        "error" => "not_found",
        "message" =>
          "EHOS has no listed client of this id. Run ehosctl assistant-clients to see the clients."
      })

      assert ehosctl(["assistant-clients", "remove", @url, "--yes"], opts) ==
               {1, "",
                "ehosctl: EHOS has no listed client of this id. Run ehosctl assistant-clients " <>
                  "to see the clients.\n"}
    end

    test "asks first on a terminal, and removes nothing without a yes", %{
      provider: provider,
      opts: opts
    } do
      api(provider, "GET", "/api/v1/assistant-clients", 200, %{"assistant_clients" => [@web]})
      api(provider, "DELETE", "/api/v1/assistant-clients/#{@web["id"]}", 200, @web)

      mock_terminal_answer("n\n")

      {2, "", stderr} = ehosctl(["assistant-clients", "remove", @url], opts)

      assert stderr =~
               "Remove #{@url}? People can no longer sign in from it, and EHOS ends each " <>
                 "sign-in from it within 10 minutes. If you add it again, people must sign in again. [y/N] "

      assert stderr =~ "You did not confirm, so nothing was removed.\n"

      mock_terminal_answer("y\n")
      {0, _stdout, _stderr} = ehosctl(["assistant-clients", "remove", @url], opts)

      assert length(
               FakeProvider.requests(provider, "DELETE /api/v1/assistant-clients/#{@web["id"]}")
             ) == 1
    end

    test "refuses to ask where nobody can answer", %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/assistant-clients", 200, %{"assistant_clients" => [@web]})
      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> false end)
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> false end)

      assert ehosctl(["assistant-clients", "remove", @url], opts) ==
               {2, "",
                "ehosctl: Nothing was removed: ehosctl asks before it removes #{@url}, and " <>
                  "nobody can answer here. Answer on a terminal, or give --yes.\n"}
    end
  end

  defp mock_terminal_answer(answer) do
    stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
    stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)
    stub(Ehosctl.TerminalMock, :gets, fn "" -> answer end)
  end
end
