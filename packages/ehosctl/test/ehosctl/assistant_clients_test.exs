defmodule Ehosctl.AssistantClientsTest do
  # `ehosctl assistant-clients` (eh-os D-214, EmpoweredHouse/eh-os#2159): the AI assistants'
  # clients an installation lists, from `/api/v1/assistant-clients`.
  use Ehosctl.SignInCase

  @url "https://claude.ai/oauth/mcp-oauth-client-metadata"

  # EHOS's own sentences (eh-os `EhosWeb.AssistantClientsLive.refusal/1`).
  @forbidden "Listing an AI assistant client needs ehos.assistant_client.manage. Ask an " <>
               "administrator of EHOS for the role ehos.administrator."
  @unknown_assistant "EHOS does not know an AI assistant of this name. Use one of claude, " <>
                       "claude-code, chatgpt, or list the URL of its client."
  @invalid_url "This is not the URL of a client's metadata document. Use an https URL with a " <>
                 "path, such as https://claude.ai/oauth/mcp-oauth-client-metadata."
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

  # The catalogue as EHOS gives it (eh-os D-219, EmpoweredHouse/eh-os#2193).
  @known [
    %{
      "name" => "claude",
      "title" => "claude.ai",
      "url" => @url,
      "on_computer" => false,
      "host_named" => true,
      "listed" => true
    },
    %{
      "name" => "claude-code",
      "title" => "Claude Code",
      "url" => "https://claude.ai/oauth/claude-code-client-metadata",
      "on_computer" => true,
      "host_named" => true,
      "listed" => false
    },
    %{
      "name" => "chatgpt",
      "title" => "ChatGPT",
      "url" => "https://chatgpt.com/oauth/client.json",
      "on_computer" => false,
      "host_named" => false,
      "listed" => false
    }
  ]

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

    test "shows the known AI assistants that are not listed, and how to list one",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/assistant-clients", 200, %{
        "assistant_clients" => [@web],
        "known_assistants" => [Map.put(hd(@known), "later", 1) | tl(@known)]
      })

      assert ehosctl(~w(assistant-clients), opts) ==
               {0,
                """
                CLIENT URL                                         KIND  LISTED BY             LISTED
                https://claude.ai/oauth/mcp-oauth-client-metadata  web   admin@client.example  4 December 2026, 10:00 UTC

                AI assistants that EHOS knows and that are not listed:
                NAME         AI ASSISTANT  KIND                     HOST
                claude-code  Claude Code   program on the computer  named
                chatgpt      ChatGPT       web                      not named
                If the installation does not name the host, the operator adds the host to the chart value governance.assistants.clientHosts. Then an administrator can list the AI assistant.

                Next:
                  ehosctl assistant-clients add NAME --installation localhost
                """, ""}

      {0, json, ""} = ehosctl(~w(assistant-clients --json), opts)

      assert JSON.decode!(json) == %{"assistant_clients" => [@web], "known_assistants" => @known}
    end

    test "says nothing more when each known AI assistant is listed and its host named",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/assistant-clients", 200, %{
        "assistant_clients" => [],
        "known_assistants" => Enum.map(@known, &%{&1 | "listed" => true})
      })

      assert ehosctl(~w(assistant-clients), opts) ==
               {0,
                "· No AI assistant clients.\n" <>
                  "  A client shows here when an administrator lists it with " <>
                  "`ehosctl assistant-clients add`.\n", ""}

      api(provider, "GET", "/api/v1/assistant-clients", 200, %{
        "assistant_clients" => [],
        "known_assistants" => [Enum.at(@known, 1)]
      })

      {0, stdout, ""} = ehosctl(~w(assistant-clients), opts)
      refute stdout =~ "governance.assistants.clientHosts"
    end

    test "shows the clients with a warning when it cannot read the known AI assistants",
         %{provider: provider, opts: opts} do
      warning =
        "! ehosctl cannot show the AI assistants that EHOS knows.\n" <>
          "  #{provider.issuer} answered with something ehosctl cannot read. If EHOS is newer " <>
          "than ehosctl, install a later version of ehosctl.\n"

      for known <- [%{}, [Map.delete(hd(@known), "host_named")], [%{hd(@known) | "name" => 1}]] do
        api(provider, "GET", "/api/v1/assistant-clients", 200, %{
          "assistant_clients" => [@web],
          "known_assistants" => known
        })

        assert ehosctl(~w(assistant-clients), opts) ==
                 {0,
                  """
                  CLIENT URL                                         KIND  LISTED BY             LISTED
                  https://claude.ai/oauth/mcp-oauth-client-metadata  web   admin@client.example  4 December 2026, 10:00 UTC
                  """, warning}

        {0, json, ""} = ehosctl(~w(assistant-clients --json), opts)

        assert JSON.decode!(json) == %{
                 "assistant_clients" => [@web],
                 "warnings" => [
                   %{
                     "head" => "ehosctl cannot show the AI assistants that EHOS knows.",
                     "explanation" =>
                       "#{provider.issuer} answered with something ehosctl cannot read. If " <>
                         "EHOS is newer than ehosctl, install a later version of ehosctl."
                   }
                 ]
               }
      end
    end

    test "says how a client gets here when none is listed", %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/assistant-clients", 200, %{"assistant_clients" => []})

      assert ehosctl(~w(assistant-clients), opts) ==
               {0,
                "· No AI assistant clients.\n" <>
                  "  A client shows here when an administrator lists it with " <>
                  "`ehosctl assistant-clients add`.\n", ""}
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
    test "lists a known AI assistant by its name", %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/assistant-clients", 201, @computer)

      assert ehosctl(["assistant-clients", "add", "claude-code"], opts) ==
               {0,
                "✓ Listed claude-code at #{@computer["url"]}.\n" <>
                  "  People can now sign in to EHOS from it.\n", ""}

      assert json_requests(provider, "POST /api/v1/assistant-clients") == [
               json_request("/api/v1/assistant-clients", %{"known" => "claude-code"})
             ]
    end

    test "refuses --on-computer with a name before anything is sent",
         %{provider: provider, opts: opts} do
      assert ehosctl(["assistant-clients", "add", "claude-code", "--on-computer"], opts) ==
               {2, "",
                "ehosctl: claude-code is not a URL, so ehosctl reads it as the name of an AI " <>
                  "assistant. Give --on-computer only with the https URL of a client. For a " <>
                  "name, EHOS decides the kind.\n"}

      assert FakeProvider.requests(provider, "POST /api/v1/assistant-clients") == []
    end

    test "says EHOS's refusal of a name it does not know, or whose host is not named",
         %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/assistant-clients", 422, %{
        "error" => "unknown_assistant",
        "message" => @unknown_assistant
      })

      assert ehosctl(["assistant-clients", "add", "gemini"], opts) ==
               {2, "", "ehosctl: #{@unknown_assistant}\n"}

      api(provider, "POST", "/api/v1/assistant-clients", 422, %{
        "error" => "host_not_named",
        "message" => @host_not_named
      })

      assert ehosctl(["assistant-clients", "add", "chatgpt"], opts) ==
               {2, "", "ehosctl: #{@host_not_named}\n"}

      assert json_requests(provider, "POST /api/v1/assistant-clients") == [
               json_request("/api/v1/assistant-clients", %{"known" => "gemini"}),
               json_request("/api/v1/assistant-clients", %{"known" => "chatgpt"})
             ]
    end

    test "says that an older EHOS may not know names, when it refuses a name as a URL",
         %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/assistant-clients", 422, %{
        "error" => "invalid_url",
        "message" => @invalid_url
      })

      assert ehosctl(["assistant-clients", "add", "claude"], opts) ==
               {2, "",
                "ehosctl: #{@invalid_url} The EHOS of the installation is older than this " <>
                  "ehosctl and does not know the names of AI assistants. Give the URL of the " <>
                  "client.\n"}
    end

    test "sends a URL that is not https:// as a URL", %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/assistant-clients", 422, %{
        "error" => "invalid_url",
        "message" => @invalid_url
      })

      assert ehosctl(["assistant-clients", "add", "http://a.example/c.json"], opts) ==
               {2, "", "ehosctl: #{@invalid_url}\n"}

      assert [%{body: %{"url" => "http://a.example/c.json"}}] =
               json_requests(provider, "POST /api/v1/assistant-clients")
    end

    test "lists a URL, as a program on the computer when told", %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/assistant-clients", 201, @computer)

      assert ehosctl(
               ["assistant-clients", "add", @computer["url"], "--on-computer"],
               opts
             ) ==
               {0, "✓ Listed #{@computer["url"]}.\n  People can now sign in to EHOS from it.\n",
                ""}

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
               {0, "✓ Removed #{@url}.\n  EHOS ends each sign-in from it within 10 minutes.\n",
                ""}

      assert length(
               FakeProvider.requests(provider, "DELETE /api/v1/assistant-clients/#{@web["id"]}")
             ) == 1
    end

    test "removes a client although EHOS gives known AI assistants it cannot read",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/assistant-clients", 200, %{
        "assistant_clients" => [@web],
        "known_assistants" => [%{hd(@known) | "title" => nil}]
      })

      api(provider, "DELETE", "/api/v1/assistant-clients/#{@web["id"]}", 200, @web)

      assert ehosctl(["assistant-clients", "remove", @url, "--yes"], opts) ==
               {0, "✓ Removed #{@url}.\n  EHOS ends each sign-in from it within 10 minutes.\n",
                ""}
    end

    test "says when no client has the URL, and removes nothing", %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/assistant-clients", 200, %{"assistant_clients" => [@computer]})

      assert ehosctl(["assistant-clients", "remove", @url, "--yes"], opts) ==
               {1, "",
                "ehosctl: EHOS lists no AI assistant client at #{@url}.\nWhat to do:\n" <>
                  "  See the clients:\n  ehosctl assistant-clients --installation localhost\n"}

      assert FakeProvider.requests(provider, "DELETE /api/v1/assistant-clients/#{@web["id"]}") ==
               []
    end

    test "says EHOS's refusal when the client went meanwhile", %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/assistant-clients", 200, %{"assistant_clients" => [@web]})

      api(provider, "DELETE", "/api/v1/assistant-clients/#{@web["id"]}", 404, %{
        "error" => "not_found",
        "message" =>
          "EHOS has no listed client of this id. Run `ehosctl assistant-clients` to see the clients."
      })

      assert ehosctl(["assistant-clients", "remove", @url, "--yes"], opts) ==
               {1, "",
                "ehosctl: EHOS has no listed client of this id. Run `ehosctl assistant-clients` " <>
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
