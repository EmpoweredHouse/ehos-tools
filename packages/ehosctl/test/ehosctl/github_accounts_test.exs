defmodule Ehosctl.GitHubAccountsTest do
  use Ehosctl.SignInCase

  @account "6c5b4a39-2817-4f6e-9d0c-1b2a3c4d5e6f"
  @attempt "8e7d6c5b-4a39-4281-9f6e-0d1c2b3a4f5e"
  @grace "0b9c2a8e-1f0e-4d43-9f5b-3a1c2d4e5f60"
  @attempts "/api/v1/me/github-accounts/attempts"

  @linked %{
    "id" => @account,
    "person_id" => @grace,
    "github_id" => 4242,
    "login" => "grace-h",
    "linked_at" => "2026-12-12T10:00:00Z",
    "proof" => "github_sign_in",
    "removed_at" => nil
  }

  @accounts_stdout """
  LOGIN    GITHUB ID  PROOF                  LINKED                       ID
  grace-h  4242       signed in with GitHub  12 December 2026, 10:00 UTC  #{@account}
  """

  setup %{provider: provider, opts: opts} do
    login!(provider, opts)
    :ok
  end

  describe "github link" do
    setup do
      stub_virtual_clock()
      test = self()

      stub(Ehosctl.BrowserMock, :open, fn url, _opts ->
        send(test, {:opened, url})
        :ok
      end)

      :ok
    end

    test "opens the console's page for the attempt, and says the account is linked once EHOS does",
         %{provider: provider, opts: opts} do
      url = "#{provider.issuer}/github-accounts?attempt=#{@attempt}"
      started(provider, url)
      answers(provider, [waiting(), waiting(), outcome("linked")])
      api(provider, "GET", "/api/v1/me/github-accounts", 200, %{"accounts" => [@linked]})

      assert ehosctl(["github", "link"], opts) ==
               {0,
                "✓ EHOS linked your GitHub account.\n" <>
                  "  A GitHub Actions job that it starts deploys on your behalf.\n\n" <>
                  @accounts_stdout,
                "==> Opening the console in the browser to link your account\n" <>
                  "  If the browser does not open, go to this address:\n\n" <>
                  "    #{url}\n" <>
                  "==> Waiting for you to sign in with GitHub in the browser\n"}

      assert_received {:opened, ^url}
      assert length(FakeProvider.requests(provider, "GET #{@attempts}/#{@attempt}")) == 3
      assert length(FakeProvider.requests(provider, "POST #{@attempts}")) == 1
    end

    test "--json prints the attempt and the accounts, and the address alone on stderr",
         %{provider: provider, opts: opts} do
      url = "#{provider.issuer}/github-accounts?attempt=#{@attempt}"
      started(provider, url)
      answers(provider, [outcome("linked")])
      api(provider, "GET", "/api/v1/me/github-accounts", 200, %{"accounts" => [@linked]})

      {0, json, stderr} = ehosctl(["github", "link", "--json"], opts)

      assert %{"attempt" => attempt, "accounts" => [@linked]} = JSON.decode!(json)
      assert Map.delete(attempt, "expires_at") == Map.delete(outcome("linked"), "expires_at")

      assert stderr == "  If the browser does not open, go to this address:\n\n    #{url}\n"
    end

    test "tells to revoke the app on GitHub when EHOS could not revoke the grant",
         %{provider: provider, opts: opts} do
      started(provider, "#{provider.issuer}/github-accounts?attempt=#{@attempt}")
      answers(provider, [%{outcome("linked") | "revoke_failed" => true}])
      api(provider, "GET", "/api/v1/me/github-accounts", 200, %{"accounts" => [@linked]})

      {0, _stdout, stderr} = ehosctl(["github", "link"], opts)

      assert stderr =~
               "! GitHub may still hold your authorization.\n" <>
                 "  GitHub may still hold your authorization of the GitHub App of this " <>
                 "installation. Revoke it on GitHub, under Settings, Applications, Authorized " <>
                 "GitHub Apps.\n"
    end

    test "prints each refusal of the link in the console's words, with its exit code",
         %{provider: provider, opts: opts} do
      for {code, exit, sentence} <- [
            {"not_yours", 3,
             "EHOS did not link a GitHub account. This link does not belong to your sign-in " <>
               "in this browser, or it ended. Start a new link."},
            {"already_linked", 1,
             "EHOS did not link the GitHub account. It is linked to another person. Ask that " <>
               "person or a people manager to remove it."},
            {"not_permitted", 3,
             "EHOS did not link a GitHub account. Your account is disabled, or it no longer " <>
               "opens the console. Ask a person who manages people."},
            {"denied", 3,
             "EHOS did not link a GitHub account. You did not authorize the GitHub App on " <>
               "GitHub. Start a new link, and select Authorize on GitHub."},
            {"github_unavailable", 5,
             "EHOS did not link a GitHub account. GitHub did not answer in time, or did not " <>
               "name a GitHub user. Try again later."},
            {"no_github_app", 1,
             "This installation has no GitHub App, so no one can link a GitHub account. Ask " <>
               "the installation administrator to run `ehosctl upgrade --github-app`."},
            {"a_later_one", 1, "EHOS did not link a GitHub account (a_later_one)."}
          ] do
        started(provider, "#{provider.issuer}/github-accounts?attempt=#{@attempt}")
        answers(provider, [outcome(code)])

        {^exit, "", stderr} = ehosctl(["github", "link"], opts)
        assert String.ends_with?(stderr, "ehosctl: #{sentence}\n"), stderr

        {^exit, "", json_stderr} = ehosctl(["github", "link", "--json"], opts)
        assert json_stderr =~ ~s("code":"#{code}")
      end
    end

    test "adds the advice to revoke the app to a refusal after GitHub's redirect",
         %{provider: provider, opts: opts} do
      started(provider, "#{provider.issuer}/github-accounts?attempt=#{@attempt}")
      answers(provider, [%{outcome("not_yours") | "revoke_failed" => true}])

      {3, "", stderr} = ehosctl(["github", "link"], opts)

      assert String.ends_with?(
               stderr,
               "Start a new link.\nGitHub may still hold your authorization of the GitHub App " <>
                 "of this installation. Revoke it on GitHub, under Settings, Applications, " <>
                 "Authorized GitHub Apps.\n"
             )
    end

    test "prints EHOS's refusal to start an attempt, and opens nothing",
         %{provider: provider, opts: opts} do
      api(provider, "POST", @attempts, 409, %{
        "error" => "no_github_app",
        "message" =>
          "This installation has no GitHub App, so no one can link a GitHub account. Ask the " <>
            "installation administrator to run `ehosctl upgrade --github-app`."
      })

      assert ehosctl(["github", "link"], opts) ==
               {1, "",
                "ehosctl: This installation has no GitHub App, so no one can link a GitHub " <>
                  "account. Ask the installation administrator to run `ehosctl upgrade " <>
                  "--github-app`.\n"}

      api(provider, "POST", @attempts, 429, %{
        "error" => "too_many_attempts",
        "message" => "You started 10 links in the last minute. Try again in 1 minute."
      })

      assert ehosctl(["github", "link"], opts) ==
               {5, "",
                "ehosctl: You started 10 links in the last minute. Try again in 1 minute.\n"}

      refute_received {:opened, _url}
    end

    test "gives up once the attempt expired and EHOS still waits", %{
      provider: provider,
      opts: opts
    } do
      started(provider, "#{provider.issuer}/github-accounts?attempt=#{@attempt}")
      api(provider, "GET", "#{@attempts}/#{@attempt}", 200, %{"attempt" => waiting()})

      {1, "", stderr} = ehosctl(["github", "link"], opts)

      assert String.ends_with?(
               stderr,
               "ehosctl: You did not finish the link in the browser in time.\n" <>
                 "What to do:\n  ehosctl github link --installation localhost\n"
             ),
             stderr

      # Every 3 seconds, up to the attempt's 10 minutes and 30 seconds after, that one included.
      assert length(FakeProvider.requests(provider, "GET #{@attempts}/#{@attempt}")) == 211
    end

    # A clock off from EHOS's: an expires_at a day away, or an hour gone, read on this computer.
    test "waits at least a minute and at most 15, whatever expires_at says", %{
      provider: provider,
      opts: opts
    } do
      for {seconds, reads} <- [{86_400, 311}, {-3_600, 31}] do
        FakeProvider.stub_api(provider, "POST", @attempts, fn _request ->
          {201,
           %{
             "attempt" => waiting(seconds),
             "url" => "#{provider.issuer}/github-accounts?attempt=#{@attempt}"
           }}
        end)

        before = length(FakeProvider.requests(provider, "GET #{@attempts}/#{@attempt}"))
        api(provider, "GET", "#{@attempts}/#{@attempt}", 200, %{"attempt" => waiting(seconds)})

        {1, "", _stderr} = ehosctl(["github", "link"], opts)

        # Every 3 seconds, up to the bound and 30 seconds after, that one included.
        assert length(FakeProvider.requests(provider, "GET #{@attempts}/#{@attempt}")) - before ==
                 reads
      end
    end

    # The link is made: the read of the list after it failing does not undo it.
    test "says the account is linked when the list after it cannot be read", %{
      provider: provider,
      opts: opts
    } do
      started(provider, "#{provider.issuer}/github-accounts?attempt=#{@attempt}")
      answers(provider, [outcome("linked")])
      api(provider, "GET", "/api/v1/me/github-accounts", 503, %{})

      assert {0, stdout, stderr} = ehosctl(["github", "link"], opts)

      assert stdout ==
               "✓ EHOS linked your GitHub account.\n" <>
                 "  A GitHub Actions job that it starts deploys on your behalf.\n\n" <>
                 "Next:\n  ehosctl github list --installation localhost\n"

      assert stderr =~ "! ehosctl could not list your GitHub accounts.\n"
    end

    test "opens no page outside the installation, and reads no other attempt", %{
      provider: provider,
      opts: opts
    } do
      started(provider, "https://elsewhere.example.com/github-accounts?attempt=#{@attempt}")

      assert ehosctl(["github", "link"], opts) ==
               {1, "",
                "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"}

      refute_received {:opened, _url}

      started(provider, "#{provider.issuer}/github-accounts?attempt=#{@attempt}")
      answers(provider, [%{outcome("linked") | "id" => @account}])

      {1, "", stderr} = ehosctl(["github", "link"], opts)

      assert String.ends_with?(
               stderr,
               "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"
             )
    end
  end

  describe "github list and remove" do
    test "lists their accounts, with how each was proved", %{provider: provider, opts: opts} do
      claimed = %{
        @linked
        | "id" => "1a2b3c4d-5e6f-4a1b-8c2d-3e4f5a6b7c8d",
          "login" => "grace-bot",
          "proof" => "run_claim"
      }

      api(provider, "GET", "/api/v1/me/github-accounts", 200, %{
        "accounts" => [@linked, claimed]
      })

      assert ehosctl(["github", "list"], opts) ==
               {0,
                """
                LOGIN      GITHUB ID  PROOF                  LINKED                       ID
                grace-h    4242       signed in with GitHub  12 December 2026, 10:00 UTC  #{@account}
                grace-bot  4242       claimed from a run     12 December 2026, 10:00 UTC  1a2b3c4d-5e6f-4a1b-8c2d-3e4f5a6b7c8d
                """, ""}

      {0, json, ""} = ehosctl(["github", "list", "--json"], opts)
      assert JSON.decode!(json) == %{"accounts" => [@linked, claimed]}
    end

    test "reads every page of their accounts", %{provider: provider, opts: opts} do
      older = %{@linked | "id" => "1a2b3c4d-5e6f-4a1b-8c2d-3e4f5a6b7c8d", "login" => "grace-old"}

      FakeProvider.stub_api(provider, "GET", "/api/v1/me/github-accounts", fn
        %{query: %{"after" => "c1"}} ->
          {200, %{"accounts" => [older]}}

        %{query: query} when query == %{} ->
          {200, [{"link", ~s(</api/v1/me/github-accounts?after=c1>; rel="next")}],
           %{"accounts" => [@linked]}}
      end)

      {0, json, ""} = ehosctl(["github", "list", "--json"], opts)
      assert JSON.decode!(json) == %{"accounts" => [@linked, older]}
      assert length(FakeProvider.requests(provider, "GET /api/v1/me/github-accounts")) == 2
    end

    test "says how to link an account when they have none", %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/me/github-accounts", 200, %{"accounts" => []})

      assert ehosctl(["github", "list"], opts) ==
               {0,
                "· You have no GitHub account.\n" <>
                  "  EHOS refuses a GitHub Actions job that an account not linked starts.\n\n" <>
                  "Next:\n  ehosctl github link --installation localhost\n", ""}
    end

    test "refuses an account it cannot read", %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/me/github-accounts", 200, %{
        "accounts" => [%{@linked | "linked_at" => 7}]
      })

      assert ehosctl(["github", "list"], opts) ==
               {1, "",
                "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"}
    end

    test "removes one of their accounts", %{provider: provider, opts: opts} do
      removed = %{@linked | "removed_at" => "2026-12-12T11:00:00Z"}

      api(provider, "DELETE", "/api/v1/me/github-accounts/#{@account}", 200, %{
        "account" => removed
      })

      assert ehosctl(["github", "remove", @account], opts) ==
               {0, "✓ Removed grace-h.\n  EHOS refuses the next run of the account.\n", ""}
    end

    # The command it offers reaches the installation the person named, not the current one.
    test "refuses an id that names no account, and offers the list of that installation",
         %{opts: opts} do
      assert ehosctl(["github", "remove", ".."], opts) ==
               {2, "",
                "ehosctl: .. is not the id of an account.\n" <>
                  "What to do:\n" <>
                  "  See the ids:\n" <>
                  "  ehosctl github list --installation localhost\n"}

      assert ehosctl(["people", "github", "remove", "."], opts) ==
               {2, "",
                "ehosctl: . is not the id of an account.\n" <>
                  "What to do:\n" <>
                  "  See the ids:\n" <>
                  "  ehosctl people github list --installation localhost\n"}
    end

    test "has no claim any more", %{opts: opts} do
      {2, "", stderr} = ehosctl(["github", "claim"], opts)
      assert stderr =~ "claim"
    end
  end

  describe "people github list and remove" do
    test "lists every person's accounts", %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/github-accounts", 200, %{"accounts" => [@linked]})

      assert ehosctl(["people", "github", "list"], opts) ==
               {0,
                """
                PERSON                                LOGIN    PROOF                  LINKED                       ID
                #{@grace}  grace-h  signed in with GitHub  12 December 2026, 10:00 UTC  #{@account}
                """, ""}

      api(provider, "GET", "/api/v1/github-accounts", 200, %{"accounts" => []})

      assert ehosctl(["people", "github", "list"], opts) ==
               {0,
                "· No person has a GitHub account linked.\n" <>
                  "  An account shows here after its person runs " <>
                  "`ehosctl github link --installation localhost`.\n", ""}
    end

    test "prints EHOS's refusal to a person who does not manage people",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/github-accounts", 403, %{
        "error" => "forbidden",
        "message" => "You cannot see the GitHub accounts of other people."
      })

      assert ehosctl(["people", "github", "list"], opts) ==
               {3, "", "ehosctl: You cannot see the GitHub accounts of other people.\n"}
    end

    test "removes a person's account", %{provider: provider, opts: opts} do
      removed = %{@linked | "removed_at" => "2026-12-12T11:00:00Z"}
      api(provider, "DELETE", "/api/v1/github-accounts/#{@account}", 200, %{"account" => removed})

      assert ehosctl(["people", "github", "remove", @account], opts) ==
               {0, "✓ Removed grace-h.\n  EHOS refuses the next run of the account.\n", ""}
    end

    test "has no confirm any more", %{opts: opts} do
      {2, "", stderr} = ehosctl(["people", "github", "confirm", @account], opts)
      assert stderr =~ "confirm"
    end
  end

  # An attempt that expires 10 minutes from the clock's now, waiting.
  # An attempt EHOS waits on, which expires `seconds` from now on this computer's clock.
  defp waiting(seconds \\ 600) do
    expires_at =
      Ehosctl.Clock.current().now() |> DateTime.add(seconds) |> DateTime.to_iso8601()

    %{
      "id" => @attempt,
      "outcome" => "waiting",
      "revoke_failed" => false,
      "expires_at" => expires_at
    }
  end

  defp outcome(outcome), do: %{waiting() | "outcome" => outcome}

  defp started(provider, url),
    do: api(provider, "POST", @attempts, 201, %{"attempt" => waiting(), "url" => url})

  # The attempt's reads answered in turn, the last one from then on.
  defp answers(provider, attempts) do
    {:ok, left} = Agent.start_link(fn -> attempts end)

    FakeProvider.stub_api(provider, "GET", "#{@attempts}/#{@attempt}", fn _request ->
      attempt =
        Agent.get_and_update(left, fn
          [last] -> {last, [last]}
          [next | rest] -> {next, rest}
        end)

      {200, %{"attempt" => attempt}}
    end)
  end
end
