defmodule Ehosctl.AssistantsTest do
  # `ehosctl assistants` and `ehosctl assistants end`: one's own sign-ins from AI assistants, as
  # the console's settings list them and end them (EmpoweredHouse/eh-os#2134). Not async, through
  # `Ehosctl.SignInCase`: its `ehosctl/2` captures stderr, which every process shares.
  use Ehosctl.SignInCase

  @read_write %{
    "id" => "fam-this",
    "client_id" => "mcp-inspector",
    "scopes" => ["ehos.mcp.read", "ehos.mcp.write"],
    "environment" => "staging",
    "signed_in_at" => "2026-12-04T09:00:00Z",
    "last_used_at" => "2026-12-04T09:05:12Z",
    "ends_at" => "2026-12-05T09:00:00Z"
  }

  @read %{
    "id" => "fam-older",
    "client_id" => "https://assistant.example/client.json",
    "scopes" => ["ehos.mcp.read"],
    "environment" => nil,
    "signed_in_at" => "2026-12-01T07:15:00Z",
    "last_used_at" => "2026-12-02T16:02:41Z",
    "ends_at" => "2026-12-03T16:02:41Z"
  }

  @addresses [
    %{"environment" => "production", "address" => "https://mcp.example.com/"},
    %{"environment" => "staging", "address" => "https://mcp.example.com/staging"}
  ]

  @claude %{
    "name" => "claude",
    "title" => "claude.ai",
    "url" => "https://claude.ai/oauth/mcp-oauth-client-metadata",
    "on_computer" => false
  }

  @other %{
    "name" => nil,
    "title" => "assistant.example",
    "url" => "https://assistant.example/client.json",
    "on_computer" => true
  }

  # Each test runs against an EHOS before `GET /api/v1/me/assistants` unless it says otherwise.
  # The sign-ins `[@read]` as `ehosctl assistants` shows them alone.
  @read_alone """
  CLIENT                                 ENVIRONMENT          MAY   SIGNED IN                   LAST USED                   ENDS BY                     ID
  https://assistant.example/client.json  environment removed  read  1 December 2026, 07:15 UTC  2 December 2026, 16:02 UTC  3 December 2026, 16:02 UTC  fam-older
  """

  setup %{provider: provider, opts: opts} do
    login!(provider, opts)

    FakeProvider.stub_api(provider, "GET", "/api/v1/me/assistants", fn _ ->
      {404, %{"errors" => %{"detail" => "Not Found"}}}
    end)

    describe_ehos(provider, ["/api/v1/me/assistant-sign-ins"])
    :ok
  end

  describe "assistants" do
    test "lists one's sign-ins in EHOS's order, with the client, the environment and what each may do",
         %{provider: provider, opts: opts} do
      # Not in an order a sort would give: ehosctl keeps EHOS's.
      serve(provider, [@read, @read_write])

      {0, stdout, ""} = ehosctl(["assistants"], opts)

      assert stdout == """
             CLIENT                                 ENVIRONMENT          MAY              SIGNED IN                   LAST USED                   ENDS BY                     ID
             https://assistant.example/client.json  environment removed  read             1 December 2026, 07:15 UTC  2 December 2026, 16:02 UTC  3 December 2026, 16:02 UTC  fam-older
             mcp-inspector                          staging              read and change  4 December 2026, 09:00 UTC  4 December 2026, 09:05 UTC  5 December 2026, 09:00 UTC  fam-this
             """
    end

    test "names any other set of scopes as EHOS does, and none as none",
         %{provider: provider, opts: opts} do
      serve(provider, [
        %{@read_write | "scopes" => ["ehos.mcp.write", "ehos.mcp.admin"]},
        %{@read_write | "scopes" => [], "id" => "fam-none"}
      ])

      {0, stdout, ""} = ehosctl(["assistants"], opts)

      assert stdout == """
             CLIENT         ENVIRONMENT  MAY                            SIGNED IN                   LAST USED                   ENDS BY                     ID
             mcp-inspector  staging      ehos.mcp.write ehos.mcp.admin  4 December 2026, 09:00 UTC  4 December 2026, 09:05 UTC  5 December 2026, 09:00 UTC  fam-this
             mcp-inspector  staging      <none>                         4 December 2026, 09:00 UTC  4 December 2026, 09:05 UTC  5 December 2026, 09:00 UTC  fam-none
             """
    end

    test "--json prints EHOS's answer, kept to the fields read",
         %{provider: provider, opts: opts} do
      serve(provider, [Map.put(@read, "token_hash", "secret")])

      {0, stdout, ""} = ehosctl(["assistants", "--json"], opts)
      assert JSON.decode!(stdout) == %{"assistant_sign_ins" => [@read]}
    end

    test "says when no AI assistant is signed in", %{provider: provider, opts: opts} do
      serve(provider, [])

      assert ehosctl(["assistants"], opts) ==
               {0,
                "· No AI assistant is signed in.\n" <>
                  "  A sign-in shows here after you sign in to EHOS from an AI assistant.\n", ""}

      assert ehosctl(["assistants", "--json"], opts) ==
               {0, ~s({"assistant_sign_ins":[]}\n), ""}
    end

    test "an answer of another shape is one ehosctl cannot read", %{
      provider: provider,
      opts: opts
    } do
      for body <- [
            %{"assistant_sign_ins" => %{}},
            %{"terminals" => []},
            %{"assistant_sign_ins" => [Map.delete(@read, "ends_at")]},
            %{"assistant_sign_ins" => [Map.delete(@read, "client_id")]},
            %{"assistant_sign_ins" => [%{@read | "scopes" => "ehos.mcp.read"}]},
            %{"assistant_sign_ins" => [%{@read | "environment" => 7}]},
            %{"assistant_sign_ins" => [Map.delete(@read, "environment")]},
            %{"assistant_sign_ins" => [%{@read | "last_used_at" => "yesterday"}]},
            %{"assistant_sign_ins" => [%{@read | "id" => ".."}]},
            %{"assistant_sign_ins" => ["fam-older"]}
          ] do
        FakeProvider.stub_api(provider, "GET", "/api/v1/me/assistant-sign-ins", fn _ ->
          {200, body}
        end)

        assert ehosctl(["assistants"], opts) ==
                 {1, "",
                  "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"}
      end
    end

    test "an EHOS without the route is said to need a later one", %{
      provider: provider,
      opts: opts
    } do
      FakeProvider.stub_api(provider, "GET", "/api/v1/me/assistant-sign-ins", fn _ ->
        {404, %{"errors" => %{"detail" => "Not Found"}}}
      end)

      describe_ehos(provider, ["/api/v1/me/terminals"])

      assert ehosctl(["assistants"], opts) ==
               {1, "",
                "ehosctl: #{provider.issuer} runs EHOS 0.36.0, which has no " <>
                  "`GET /api/v1/me/assistant-sign-ins`: this command needs a later EHOS. The " <>
                  "operator upgrades EHOS to have it.\n"}
    end
  end

  describe "assistants, with what a person needs to connect one" do
    test "shows the MCP addresses and the listed AI assistants, then the sign-ins",
         %{provider: provider, opts: opts} do
      serve_about(provider, %{
        "mcp_server" => true,
        "addresses" => @addresses,
        "assistants" => [Map.put(@claude, "later", 1), @other]
      })

      serve(provider, [@read_write])

      {0, stdout, ""} = ehosctl(["assistants"], opts)

      assert stdout == """
             ENVIRONMENT  MCP ADDRESS
             production   https://mcp.example.com/
             staging      https://mcp.example.com/staging
             Add the MCP address of an environment to an AI assistant to connect it to that environment.

             You can sign in to EHOS from these AI assistants:
             AI ASSISTANT       KIND                     CLIENT URL
             claude.ai          web                      https://claude.ai/oauth/mcp-oauth-client-metadata
             assistant.example  program on the computer  https://assistant.example/client.json

             Your sign-ins from AI assistants:
             CLIENT         ENVIRONMENT  MAY              SIGNED IN                   LAST USED                   ENDS BY                     ID
             mcp-inspector  staging      read and change  4 December 2026, 09:00 UTC  4 December 2026, 09:05 UTC  5 December 2026, 09:00 UTC  fam-this
             """

      {0, json, ""} = ehosctl(["assistants", "--json"], opts)

      assert JSON.decode!(json) == %{
               "mcp_server" => true,
               "addresses" => @addresses,
               "assistants" => [@claude, @other],
               "assistant_sign_ins" => [@read_write]
             }
    end

    test "an EHOS before the route shows the sign-ins alone, with no word about it",
         %{provider: provider, opts: opts} do
      serve(provider, [@read])

      assert ehosctl(["assistants"], opts) == {0, @read_alone, ""}
      assert length(FakeProvider.requests(provider, "GET /api/v1/me/assistants")) == 1

      {0, json, ""} = ehosctl(["assistants", "--json"], opts)
      assert JSON.decode!(json) == %{"assistant_sign_ins" => [@read]}
    end

    test "says when the person has no MCP address and the installation lists no AI assistant",
         %{provider: provider, opts: opts} do
      serve_about(provider, %{"mcp_server" => true, "addresses" => [], "assistants" => []})
      serve(provider, [])

      assert ehosctl(["assistants"], opts) ==
               {0,
                """
                · You have no MCP address.
                  You get the MCP address of an environment when you have a role binding there.

                · The installation lists no AI assistant, so you cannot sign in from one.
                  An administrator lists one with `ehosctl assistant-clients add`.

                Your sign-ins from AI assistants:
                · No AI assistant is signed in.
                  A sign-in shows here after you sign in to EHOS from an AI assistant.
                """, ""}
    end

    test "says when the installation does not run the MCP server",
         %{provider: provider, opts: opts} do
      serve_about(provider, %{"mcp_server" => false, "addresses" => [], "assistants" => [@claude]})

      serve(provider, [])

      assert ehosctl(["assistants"], opts) ==
               {0,
                """
                · The installation does not run the MCP server, so an AI assistant cannot connect to EHOS.

                Your sign-ins from AI assistants:
                · No AI assistant is signed in.
                  A sign-in shows here after you sign in to EHOS from an AI assistant.
                """, ""}
    end

    test "an answer of another shape is a warning, and the sign-ins still show",
         %{provider: provider, opts: opts} do
      serve(provider, [@read])

      about = %{"mcp_server" => true, "addresses" => @addresses, "assistants" => [@claude]}

      for body <- [
            %{about | "mcp_server" => "yes"},
            Map.delete(about, "addresses"),
            %{about | "addresses" => [%{"environment" => "staging"}]},
            %{about | "assistants" => [Map.delete(@claude, "name")]},
            %{about | "assistants" => [%{@claude | "on_computer" => nil}]},
            %{about | "assistants" => ["claude"]}
          ] do
        serve_about(provider, body)

        assert ehosctl(["assistants"], opts) ==
                 {0, @read_alone,
                  "! ehosctl cannot show your MCP addresses and the AI assistants that the " <>
                    "installation lists.\n  #{provider.issuer} answered with something ehosctl " <>
                    "cannot read.\n"}
      end
    end

    test "a failure of the route is a warning, and the sign-ins still show",
         %{provider: provider, opts: opts} do
      # As a gateway in front of EHOS answers: no code of EHOS's own.
      FakeProvider.stub_api(provider, "GET", "/api/v1/me/assistants", fn _ -> {503, %{}} end)

      serve(provider, [@read])

      unavailable = "#{provider.issuer} is unavailable (HTTP 503). Try again later."

      assert ehosctl(["assistants"], opts) ==
               {0, @read_alone,
                "! ehosctl cannot show your MCP addresses and the AI assistants that the " <>
                  "installation lists.\n  #{unavailable}\n"}

      {0, json, ""} = ehosctl(["assistants", "--json"], opts)

      assert JSON.decode!(json) == %{
               "assistant_sign_ins" => [@read],
               "warnings" => [
                 %{
                   "head" =>
                     "ehosctl cannot show your MCP addresses and the AI assistants that the " <>
                       "installation lists.",
                   "explanation" => unavailable
                 }
               ]
             }
    end

    test "asks for the sign-ins first, so a failure of the installation ends at one request",
         %{provider: provider, opts: opts} do
      FakeProvider.stub_api(provider, "GET", "/api/v1/me/assistant-sign-ins", fn _ ->
        {503, %{}}
      end)

      assert ehosctl(["assistants"], opts) ==
               {5, "",
                "ehosctl: #{provider.issuer} is unavailable (HTTP 503). Try again later.\n"}

      assert FakeProvider.requests(provider, "GET /api/v1/me/assistants") == []
    end
  end

  describe "assistants end" do
    test "ends one sign-in, naming it in the path, in the console's words",
         %{provider: provider, opts: opts} do
      FakeProvider.stub_api(provider, "DELETE", "/api/v1/me/assistant-sign-ins/:id", fn _ ->
        {200, %{"ended" => 1}}
      end)

      assert ehosctl(["assistants", "end", "fam-older"], opts) ==
               {0,
                "✓ Ended the sign-in fam-older.\n" <>
                  "  The AI assistant cannot renew it, so it stops within 10 minutes.\n", ""}

      assert ehosctl(["assistants", "end", "fam/older", "--json"], opts) ==
               {0, ~s({"ended":1}\n), ""}

      assert FakeProvider.requests(provider, "DELETE /api/v1/me/assistant-sign-ins/fam-older") ==
               [
                 %{
                   path: "/api/v1/me/assistant-sign-ins/fam-older",
                   query: %{},
                   body: "",
                   content_type: nil
                 }
               ]

      # An id is one segment of the path, whatever it holds.
      assert FakeProvider.requests(provider, "DELETE /api/v1/me/assistant-sign-ins/fam%2Folder") ==
               [
                 %{
                   path: "/api/v1/me/assistant-sign-ins/fam%2Folder",
                   query: %{},
                   body: "",
                   content_type: nil
                 }
               ]
    end

    test "a sign-in ended already, or not one's own, is EHOS's not_found, exit 1",
         %{provider: provider, opts: opts} do
      FakeProvider.stub_api(provider, "DELETE", "/api/v1/me/assistant-sign-ins/:id", fn _ ->
        {404, %{"error" => "not_found", "message" => "That sign-in has ended already."}}
      end)

      assert ehosctl(["assistants", "end", "fam-gone"], opts) ==
               {1, "", "ehosctl: That sign-in has ended already.\n"}
    end

    test "an id that is a dot segment, or nothing, is refused before anything is sent",
         %{provider: provider, opts: opts} do
      for id <- ["", ".", ".."] do
        assert ehosctl(["assistants", "end", id], opts) ==
                 {2, "",
                  "ehosctl: #{id} is not the id of a sign-in.\n" <>
                    "What to do:\n" <>
                    "  See the ids:\n" <>
                    "  ehosctl assistants --installation localhost\n"}
      end

      assert FakeProvider.requests(provider, "DELETE /api/v1/me/assistant-sign-ins/..") == []
    end

    test "an answer that is not one sign-in ended says to look",
         %{provider: provider, opts: opts} do
      FakeProvider.stub_api(provider, "DELETE", "/api/v1/me/assistant-sign-ins/:id", fn _ ->
        {200, %{"ended" => 2}}
      end)

      assert ehosctl(["assistants", "end", "fam-older"], opts) ==
               {1, "",
                "ehosctl: #{provider.issuer} answered with something ehosctl cannot read. It " <>
                  "answered that something was done, but not as what was asked.\nWhat to do:\n  See what was done:\n  ehosctl assistants --installation localhost\n"}
    end
  end

  defp serve_about(provider, body),
    do: FakeProvider.stub_api(provider, "GET", "/api/v1/me/assistants", fn _ -> {200, body} end)

  # `GET /api/v1` of an EHOS whose routes are `paths`.
  defp describe_ehos(provider, paths),
    do:
      FakeProvider.stub_api(provider, "GET", "/api/v1", fn _ ->
        {200,
         %{
           "component" => "ehos",
           "version" => "0.36.0",
           "produces" => ["ehos.api/v1"],
           "accepts" => [],
           "requires" => %{},
           "routes" => Enum.map(paths, &%{"method" => "GET", "path" => &1})
         }}
      end)

  defp serve(provider, sign_ins),
    do:
      FakeProvider.stub_api(provider, "GET", "/api/v1/me/assistant-sign-ins", fn _ ->
        {200, %{"assistant_sign_ins" => sign_ins}}
      end)
end
