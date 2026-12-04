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

  setup %{provider: provider, opts: opts} do
    login!(provider, opts)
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
                "No AI assistant is signed in. A sign-in shows here after you sign in to EHOS " <>
                  "from an AI assistant.\n", ""}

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

      FakeProvider.stub_api(provider, "GET", "/api/v1", fn _ ->
        {200,
         %{
           "component" => "ehos",
           "version" => "0.36.0",
           "produces" => ["ehos.api/v1"],
           "accepts" => [],
           "requires" => %{},
           "routes" => [%{"method" => "GET", "path" => "/api/v1/me/terminals"}]
         }}
      end)

      assert ehosctl(["assistants"], opts) ==
               {1, "",
                "ehosctl: #{provider.issuer} runs EHOS 0.36.0, which has no " <>
                  "`GET /api/v1/me/assistant-sign-ins`: this command needs a later EHOS. The " <>
                  "operator upgrades EHOS to have it.\n"}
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
                "Ended the sign-in fam-older. The AI assistant cannot renew it, so it stops " <>
                  "within 10 minutes.\n", ""}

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
                    "  ehosctl assistants --installation local\n"}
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
                  "answered that something was done, but not as what was asked.\nWhat to do:\n  See what was done:\n  ehosctl assistants --installation local\n"}
    end
  end

  defp serve(provider, sign_ins),
    do:
      FakeProvider.stub_api(provider, "GET", "/api/v1/me/assistant-sign-ins", fn _ ->
        {200, %{"assistant_sign_ins" => sign_ins}}
      end)
end
