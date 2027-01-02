defmodule Ehosctl.PromotionsTest do
  # `ehosctl promotions` (#246, eh-os D-105): an application's candidates and promotions, those
  # that wait for the caller, and a promotion's review, as the console shows them.
  use Ehosctl.SignInCase

  doctest Ehosctl.ExportReview

  @digest "sha256:" <> String.duplicate("a1", 32)
  @image "ghcr.io/example/ledger@" <> @digest
  @manifest "sha256:" <> String.duplicate("b2", 32)
  @in_force "sha256:" <> String.duplicate("c3", 32)
  @candidate "1f0c2b3a-0000-4000-8000-000000000001"
  @promotion "4c7a6b5e-0000-4000-8000-000000000004"
  @older "5d8b7c6f-0000-4000-8000-000000000005"
  @review_path "/api/v1/promotions/" <> @promotion

  setup %{provider: provider, opts: opts} do
    login!(provider, opts)
    :ok
  end

  describe "promotions APPLICATION" do
    test "prints the way to production, the candidates and the promotions",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/applications/ledger/promotions", 200, overview())

      {0, stdout, ""} = ehosctl(["promotions", "ledger"], opts)

      assert stdout == """
             Application     ledger
             Four eyes       On: the person who deployed a candidate or asked for its promotion does not approve it.
             To production   deployed to an ephemeral environment > candidate > [promotion asked for] > approved > in production. Production runs a promoted version.

             Candidates:
             CANDIDATE                             ENVIRONMENT  #{String.pad_trailing("IMAGE", String.length(@image) + 2)}DEPLOYED BY      TRY IT
             #{@candidate}  ledger-try   #{@image}  ada@example.com  https://ledger-try.example.com
             Where each came from:
               #{@candidate}: from GitHub's token: example/ledger, branch main, commit 0123456789abcdef0123456789abcdef01234567, run 42 (attempt 1)

             Promotions, newest first:
             PROMOTION                             TO          FROM        STATE      ASKED BY         DECIDED BY
             #{@promotion}  production  ledger-try  requested  ada@example.com  <none>
             #{@older}  production  ledger-try  approved   ada@example.com  ada@example.com (self-approved)

             Next:
               ehosctl promotions show PROMOTION --installation localhost
             """
    end

    test "says <none> to try a candidate that has no address",
         %{provider: provider, opts: opts} do
      body = update_in(overview(), ["candidates"], fn [c] -> [%{c | "addresses" => []}] end)
      api(provider, "GET", "/api/v1/applications/ledger/promotions", 200, body)

      {0, stdout, ""} = ehosctl(["promotions", "ledger"], opts)

      assert stdout == """
             Application     ledger
             Four eyes       On: the person who deployed a candidate or asked for its promotion does not approve it.
             To production   deployed to an ephemeral environment > candidate > [promotion asked for] > approved > in production. Production runs a promoted version.

             Candidates:
             CANDIDATE                             ENVIRONMENT  #{String.pad_trailing("IMAGE", String.length(@image) + 2)}DEPLOYED BY      TRY IT
             #{@candidate}  ledger-try   #{@image}  ada@example.com  <none>
             Where each came from:
               #{@candidate}: from GitHub's token: example/ledger, branch main, commit 0123456789abcdef0123456789abcdef01234567, run 42 (attempt 1)

             Promotions, newest first:
             PROMOTION                             TO          FROM        STATE      ASKED BY         DECIDED BY
             #{@promotion}  production  ledger-try  requested  ada@example.com  <none>
             #{@older}  production  ledger-try  approved   ada@example.com  ada@example.com (self-approved)

             Next:
               ehosctl promotions show PROMOTION --installation localhost
             """
    end

    test "--json keeps the fields ehosctl reads", %{provider: provider, opts: opts} do
      api(
        provider,
        "GET",
        "/api/v1/applications/ledger/promotions",
        200,
        Map.put(overview(), "later", "unread")
      )

      {0, json, ""} = ehosctl(["promotions", "ledger", "--json"], opts)

      assert JSON.decode!(json) == overview()
    end

    test "says a production environment the caller does not act in, and no candidates",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/applications/ledger/promotions", 200, %{
        "four_eyes" => false,
        "candidates" => [],
        "production" => ["production"],
        "way" => %{
          "production" => %{"at" => "none", "in_production" => false, "known" => false}
        },
        "promotions" => []
      })

      {0, stdout, ""} = ehosctl(["promotions", "ledger"], opts)

      assert stdout == """
             Application     ledger
             Four eyes       Off: the person who deployed a candidate or asked for its promotion can approve it.
             To production   EHOS shows the state of production only to a person who can deploy, register or approve there.

             · No candidates.
               A candidate shows here when a deployment of ledger is active in an ephemeral environment.

             · No promotions of ledger yet.
             """
    end

    test "reads an EHOS that gives no way to production", %{provider: provider, opts: opts} do
      api(
        provider,
        "GET",
        "/api/v1/applications/ledger/promotions",
        200,
        Map.delete(overview(), "way")
      )

      {0, stdout, ""} = ehosctl(["promotions", "ledger"], opts)
      refute stdout =~ "To production"
    end

    test "refuses an answer it cannot read", %{provider: provider, opts: opts} do
      digest = %{"algorithm" => "sha256"}

      for body <- [
            %{"promotions" => 1},
            update_in(overview(), ["candidates"], fn [candidate] ->
              [%{candidate | "authority_digest" => digest}]
            end)
          ] do
        api(provider, "GET", "/api/v1/applications/ledger/promotions", 200, body)

        assert ehosctl(["promotions", "ledger"], opts) ==
                 {1, "",
                  "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"}
      end
    end

    test "refuses no application, an application with --waiting, and a name that is no segment",
         %{opts: opts} do
      assert ehosctl(["promotions"], opts) ==
               {2, "", "ehosctl: Name an application, or give --waiting.\n"}

      assert ehosctl(["promotions", "ledger", "--waiting"], opts) ==
               {2, "",
                "ehosctl: Give an application or --waiting, not both: --waiting lists the " <>
                  "promotions of every application that wait for you.\n"}

      assert ehosctl(["promotions", ".."], opts) ==
               {2, "", "ehosctl: .. is not the name of an application.\n"}
    end
  end

  describe "promotions --waiting" do
    test "lists the promotions that wait for the caller, oldest first",
         %{provider: provider, opts: opts} do
      waiting =
        promotion(@promotion, "requested", %{
          "application" => "ledger",
          "environment" => "production",
          "candidate_environment" => "ledger-try"
        })

      api(provider, "GET", "/api/v1/promotions", 200, %{"promotions" => [waiting]})

      {0, stdout, ""} = ehosctl(["promotions", "--waiting"], opts)

      assert stdout == """
             Promotions that wait for your approval, oldest first:
             PROMOTION                             APPLICATION  TO          FROM        ASKED
             #{@promotion}  ledger       production  ledger-try  12 November 2026, 08:00 UTC

             Next:
               ehosctl promotions show PROMOTION --installation localhost
             """

      {0, json, ""} = ehosctl(["promotions", "--waiting", "--json"], opts)
      assert JSON.decode!(json) == %{"promotions" => [waiting]}
    end

    test "says when none waits", %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/promotions", 200, %{"promotions" => []})

      assert ehosctl(["promotions", "--waiting"], opts) ==
               {0, "· No promotion waits for your approval.\n", ""}
    end
  end

  describe "promotions show" do
    test "prints the review an approver reads", %{provider: provider, opts: opts} do
      api(provider, "GET", @review_path, 200, review())

      {0, stdout, ""} = ehosctl(["promotions", "show", String.upcase(@promotion)], opts)

      assert stdout == """
             · Promote sha256:a1a1a1a1a1a1 from ledger-try to production.

             ! EHOS did not check that the candidate does what it must do.
               The candidate ran in ledger-try. EHOS did not check that its image serves the specifications that its manifest names. If you approve, you confirm that the candidate does what it must do. EHOS checks what other applications read from it by the names and versions that they subscribe to. EHOS does not check the fields that they use.

             ! EHOS could not check these points about the applications that read from it:
               - billing declares nothing EHOS read

             You deployed this candidate or asked for its promotion. Four eyes is on, so another person must approve it.

             ! mail.example.com:587 is the mail server of this installation.
               If the mail server admits the server by its address, ledger can send through it as anyone in the domain of the company. That mail goes around its mail agreement and the audit record. Approve this only if you intend it. This path closes only when the mail server requires a user and no longer admits the server by its address.

             Promotion                           #{@promotion}
             State                               requested
             Try it                              https://ledger-try.example.com
             Image                               #{@image}
             Manifest                            #{@manifest}
             Source                              from GitHub's token: example/ledger, branch main, commit 0123456789abcdef0123456789abcdef01234567, run 42 (attempt 1)

             In production
             Current version                     #{@in_force}
             Code changes                        https://github.com/example/ledger/compare/fedcba987654...0123456789ab
             Commits stated by the pipeline      0123456789ab Post entries in batches
                                                 fedcba987655
             What it changes in authority        capabilities added: ledger.post
                                                 hosts outside the installation added: mail.example.com:587
             What it changes for AI assistants   - ledger.flag_entry, Flag an entry
                                                   Exposure changes from hidden to listed.
                                                   The person confirms each call before the assistant sends it.
                                                   The domain opens it, as the default of its contracts.
                                                 - ledger.post, Post an entry
                                                   Exposure changes from listed to featured.
                                                   The assistant sends each call without a confirmation.
                                                   The contract opens it.
                                                   Guidance before: Ask for the amount.
                                                   Guidance after: Ask for the amount and the account.

             Next:
               ehosctl refuse #{@promotion} --reason REASON --installation localhost
             """
    end

    test "--json keeps the review's fields, and leaves out those EHOS did not give",
         %{provider: provider, opts: opts} do
      api(provider, "GET", @review_path, 200, Map.put(review(), "later", "unread"))

      {0, json, ""} = ehosctl(["promotions", "show", @promotion, "--json"], opts)
      assert JSON.decode!(json) == %{"review" => review()}

      older =
        Map.drop(
          review(),
          ~w(compare changes build mail_relay readers_said breaks breaks_held source addresses
             callers services_hosts kind service_callers assistants assistants_opened_earlier
             assistants_changed)
        )
        |> update_in(["diff"], &Map.delete(&1, "capabilities_opened"))

      api(provider, "GET", @review_path, 200, older)

      {0, json, ""} = ehosctl(["promotions", "show", @promotion, "--json"], opts)
      assert JSON.decode!(json) == %{"review" => older}

      # Each key an older EHOS does not give is said as none.
      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)
      refute stdout =~ "Code changes"
      refute stdout =~ "Try it"
      refute stdout =~ "Source"
      refute stdout =~ "mail server"
      refute stdout =~ "could not check"
      refute stdout =~ "Applications:"
      refute stdout =~ "utility services"
      refute stdout =~ "AI assistants"
    end

    test "says a guidance that is not there as none, escapes what the application wrote, and keeps only the fields it reads",
         %{provider: provider, opts: opts} do
      change = %{
        "capability" => "ledger.flag_entry",
        "kind" => "command",
        "label" => "Flag an entry",
        "later" => "unread",
        "from" => %{
          "exposure" => "hidden",
          "confirm" => nil,
          "guidance" => nil,
          "opened_by" => nil
        },
        "to" => %{
          "exposure" => "listed",
          "confirm" => true,
          "guidance" => "Ask\e[2J\u202Efirst",
          "opened_by" => "contract",
          "later" => "unread"
        }
      }

      api(provider, "GET", @review_path, 200, Map.put(review(), "assistants", [change]))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)
      assert stdout =~ ~r/\n +  Guidance before: <none>\n/
      assert stdout =~ ~S(  Guidance after: "Ask\e[2J\u202Efirst") <> "\n"
      refute stdout =~ "\e[2J"

      {0, json, ""} = ehosctl(["promotions", "show", @promotion, "--json"], opts)

      assert JSON.decode!(json)["review"]["assistants"] == [
               change |> Map.delete("later") |> Map.update!("to", &Map.delete(&1, "later"))
             ]
    end

    test "names what the candidate opens to AI assistants that only an earlier deployment hides",
         %{provider: provider, opts: opts} do
      api(
        provider,
        "GET",
        @review_path,
        200,
        Map.put(review(), "assistants_opened_earlier", ["ledger.void", "ledger\e[2Jx"])
      )

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert stdout =~
               """

               This promotion opens these capabilities to AI assistants. An earlier deployment in production hides them. If the newer deployments fail, that deployment becomes current again. The list of changes compares with the newest deployment only, so it does not show them.
                 - ledger.void
                 - "ledger\\e[2Jx"

               """

      refute stdout =~ "\e[2J"

      {0, json, ""} = ehosctl(["promotions", "show", @promotion, "--json"], opts)

      assert JSON.decode!(json)["review"]["assistants_opened_earlier"] ==
               ["ledger.void", "ledger\e[2Jx"]

      api(provider, "GET", @review_path, 200, review())

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)
      refute stdout =~ "An earlier deployment"
    end

    test "says when the candidate changes nothing for AI assistants",
         %{provider: provider, opts: opts} do
      api(provider, "GET", @review_path, 200, Map.put(review(), "assistants", []))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert stdout =~
               ~r/\nWhat it changes for AI assistants +It changes nothing for AI assistants\.\n/
    end

    test "ends with the commands that decide a promotion the person may approve, and only then",
         %{provider: provider, opts: opts} do
      decidable = Map.merge(review(), %{"self" => false, "approvable" => true})
      api(provider, "GET", @review_path, 200, decidable)

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert String.ends_with?(
               stdout,
               """
               Guidance after: Ask for the amount and the account.

               Next:
                 ehosctl approve #{@promotion} --installation localhost
                 ehosctl refuse #{@promotion} --reason REASON --installation localhost
               """
             )

      for undecidable <- [
            Map.put(decidable, "may_approve", false),
            put_in(decidable, ["promotion", "state"], "approved")
          ] do
        api(provider, "GET", @review_path, 200, undecidable)
        {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)
        refute stdout =~ "Next:"
      end
    end

    test "offers only refuse for a promotion that nobody can approve now",
         %{provider: provider, opts: opts} do
      stale = Map.merge(review(), %{"self" => false, "approvable" => false})
      api(provider, "GET", @review_path, 200, stale)

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert String.ends_with?(
               stdout,
               "\n\nNext:\n  ehosctl refuse #{@promotion} --reason REASON --installation localhost\n"
             )
    end

    test "says that production's side is not shown to someone who does not act there",
         %{provider: provider, opts: opts} do
      unseen =
        Map.merge(review(), %{
          "there" => false,
          "self" => false,
          "in_force" => nil,
          "compare" => nil,
          "changes" => nil,
          "authority" => nil,
          "diff" => nil,
          "described" => nil,
          "readers_said" => [],
          "mail_relay" => [],
          "requester_can_deploy" => nil
        })

      api(provider, "GET", @review_path, 200, unseen)

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert stdout =~
               "\n\nYou do not deploy, register or approve in production, so EHOS does not " <>
                 "show its side: the current version, what the candidate changes there, and " <>
                 "why it would be refused.\n"

      refute stdout =~ "Current version"
    end

    test "says what stops an approval", %{provider: provider, opts: opts} do
      blocked =
        Map.merge(review(), %{
          "self" => false,
          "readers_said" => [],
          "mail_relay" => [],
          "changed" => true,
          "refusals" => ["ledger needs a database"],
          "candidate_active" => false,
          "requester_can_deploy" => false,
          "register" => %{"needed" => true, "held" => false},
          "assistants_opened_earlier" => ["ledger.void"],
          "assistants_changed" => true,
          "diff" =>
            Map.put(review()["diff"], "capabilities_opened", ["ledger.flag_entry", "ledger.void"]),
          "described" =>
            Map.put(review()["described"], "grants_changed", [regranted(), regranted_to_others()]),
          "breaks" => ["billing subscribes to ledger.entries, which it would stop publishing"],
          "breaks_held" => false,
          "promotion" => Map.put(review()["promotion"], "break_reason", "billing moves to v2")
        })

      api(provider, "GET", @review_path, 200, blocked)

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      # The notices, whole and in the console's order, up to the promotion's own record.
      [notices, _record] = String.split(stdout, ~r/\n\nPromotion +#{@promotion}\n/)

      assert notices ==
               """
               · Promote sha256:a1a1a1a1a1a1 from ledger-try to production.

               ! EHOS did not check that the candidate does what it must do.
                 The candidate ran in ledger-try. EHOS did not check that its image serves the specifications that its manifest names. If you approve, you confirm that the candidate does what it must do. EHOS checks what other applications read from it by the names and versions that they subscribe to. EHOS does not check the fields that they use.

               The requester asked to break other applications on purpose. Reason: billing moves to v2
                 - billing subscribes to ledger.entries, which it would stop publishing
               Only a person who can approve promotions of each application that it breaks can approve this promotion.

               The current version in production changed after the request. Nobody can approve this promotion now. Ask for the promotion again.

               What ledger opens to AI assistants in production changed after the request. Nobody can approve this promotion now. Ask for the promotion again.

               production does not accept this candidate now, for these reasons:
                 - ledger needs a database

               The candidate is no longer active. If a person tries to approve the promotion, EHOS withdraws it.

               The person who asked for this promotion can no longer deploy in production. EHOS records the deployment as theirs, so nobody can approve it. Ask for the promotion again.

               This promotion changes the authority of the application, and opens capabilities to an AI assistant. To approve it, you also need the right to register the application in production. Ask for the role ehos.registrar there.

               This promotion opens these capabilities to AI assistants. An earlier deployment in production hides them. If the newer deployments fail, that deployment becomes current again. The list of changes compares with the newest deployment only, so it does not show them.
                 - ledger.void

               These capabilities change their kind or who can use them. This changes what people can do in production through a role that holds them:
                 - ledger.post: Post an entry (command) becomes Post or void an entry (command)
                     used by clerk, then by clerk, auditor
                 - ledger.close: Close the books
                     used by clerk, then by <none>\
               """
    end

    test "says in the past what an approval changed in the capabilities",
         %{provider: provider, opts: opts} do
      kindless = %{
        "name" => "ledger.void",
        "from" => %{"label" => "Void an entry", "kind" => nil, "principals" => ["clerk"]},
        "to" => %{"label" => "Void an entry", "kind" => "command", "principals" => ["clerk"]}
      }

      api(
        provider,
        "GET",
        @review_path,
        200,
        regranted_review("approved", [regranted(), kindless])
      )

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert notice(stdout, "These capabilities") ==
               """
               These capabilities changed their kind or who can use them. This changed what people can do in production through a role that holds them:
                 - ledger.post: Post an entry (command) becomes Post or void an entry (command)
                     used by clerk, then by clerk, auditor
                 - ledger.void: Void an entry becomes Void an entry (command)\
               """
    end

    test "says nothing of what a promotion refused or withdrawn would have changed in the capabilities",
         %{provider: provider, opts: opts} do
      for state <- ["refused", "withdrawn"] do
        api(provider, "GET", @review_path, 200, regranted_review(state, [regranted()]))

        {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)
        assert notice(stdout, "These capabilities") == nil
      end
    end

    test "says a decided promotion's reason, and a self-approval", %{
      provider: provider,
      opts: opts
    } do
      refused =
        Map.merge(review(), %{
          "promotion" =>
            Map.merge(review()["promotion"], %{"state" => "refused", "reason" => "Not yet"}),
          "authority" => "unchanged",
          "requester_can_deploy" => nil,
          "mail_relay" => []
        })

      api(provider, "GET", @review_path, 200, refused)
      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert stdout =~
               "This promotion was refused, so nothing changed in production. The lists below " <>
                 "show what an approval would have changed."

      assert stdout =~ ~r/\nReason +Not yet\n/
      assert stdout =~ ~r/\nVersion in production at the request +#{@in_force}\n/
      refute stdout =~ "EHOS did not check"

      approved =
        Map.merge(refused, %{
          "promotion" =>
            Map.merge(review()["promotion"], %{"state" => "approved", "self_approved" => true})
        })

      api(provider, "GET", @review_path, 200, approved)
      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert stdout =~
               "No second person approved it, because four eyes was off on this installation."

      assert stdout =~
               "The candidate granted the same authority as the version that was current at the time " <>
                 "of the request."
    end

    test "says the applications that a utility service's promotion agrees for, and their hosts",
         %{provider: provider, opts: opts} do
      api(provider, "GET", @review_path, 200, service_review(%{}))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert stdout =~
               """

               This promotion adds hosts outside the installation. If you approve, you also agree for each application that calls invoice-pdf in production. What these applications send invoice-pdf can then reach the hosts below.
               Applications:
                 - office
                 - an application you may not open
               Hosts that each application then reaches:
                 - api.office.example:443

               """

      assert stdout =~ "    hosts outside the installation added: api.office.example:443\n"

      {0, json, ""} = ehosctl(["promotions", "show", @promotion, "--json"], opts)
      assert JSON.decode!(json) == %{"review" => service_review(%{})}
    end

    test "says what stops an approval for a utility service's callers",
         %{provider: provider, opts: opts} do
      api(
        provider,
        "GET",
        @review_path,
        200,
        service_review(%{"held" => false, "changed" => true})
      )

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert stdout =~
               """
                 - api.office.example:443
               Only a person who can approve promotions of each of these applications can approve this promotion.
               The hosts that this promotion adds, or the applications that call invoice-pdf, changed after the request. Nobody can approve this promotion now. Ask for the promotion again.

               """

      # A promotion that adds a host for no caller agrees for none, and says nothing of it.
      api(provider, "GET", @review_path, 200, service_review(%{"named" => [], "held" => false}))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)
      refute stdout =~ "Applications:"
      refute stdout =~ "Only a person"
    end

    test "says the callers of a decided promotion in its tense", %{provider: provider, opts: opts} do
      for {state, said} <- [
            {"approved",
             "The approval also agreed for each application that called invoice-pdf in " <>
               "production. What these applications send invoice-pdf can reach the hosts below."},
            {"refused",
             "An approval would also have agreed for each application that called invoice-pdf " <>
               "in production."}
          ] do
        decided =
          %{"held" => false}
          |> service_review()
          |> put_in(["promotion", "state"], state)
          |> Map.put("requester_can_deploy", nil)

        api(provider, "GET", @review_path, 200, decided)

        {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)
        assert stdout =~ "\nThis promotion adds hosts outside the installation. #{said}\n"
        refute stdout =~ "Only a person"
      end
    end

    test "says what the approver of a utility service confirms, and the applications that call it",
         %{provider: provider, opts: opts} do
      # A field of a caller that ehosctl does not read stays out of --json.
      answer =
        update_in(utility_review(), ["service_callers", "named"], fn [first | rest] ->
          [Map.put(first, "later", "unread") | rest]
        end)

      api(provider, "GET", @review_path, 200, answer)

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert stdout == """
             · Promote sha256:a1a1a1a1a1a1 from invoice-pdf-try to production.

             ! EHOS does not check what a utility service does.
               The candidate ran in invoice-pdf-try. invoice-pdf is a utility service: a program with no contract. If you approve, you confirm that the candidate does what the applications that call it need. EHOS does not check what these applications send invoice-pdf, or what invoice-pdf answers.

             These applications ask to call invoice-pdf in production now, or have a service agreement for it:
               - office: agreed
               - payroll: asks, not agreed
               - store: agreed, waits for the application's side
               - an application you may not open

             Promotion         #{@promotion}
             State             requested
             Try it            https://ledger-try.example.com
             Image             #{@image}
             Manifest          #{@manifest}
             Source            from GitHub's token: example/ledger, branch main, commit 0123456789abcdef0123456789abcdef01234567, run 42 (attempt 1)

             In production
             Current version   <none>
             What it changes   It adds or removes no host outside the installation.

             Next:
               ehosctl refuse #{@promotion} --reason REASON --installation localhost
             """

      {0, json, ""} = ehosctl(["promotions", "show", @promotion, "--json"], opts)
      assert JSON.decode!(json) == %{"review" => utility_review()}
    end

    test "says when no application calls a utility service there, and the hosts it changes",
         %{provider: provider, opts: opts} do
      none =
        utility_review()
        |> Map.put("service_callers", %{"named" => [], "others" => nil})
        |> put_in(["diff", "egress_added"], ["api.office.example:443"])

      api(provider, "GET", @review_path, 200, none)

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert stdout == """
             · Promote sha256:a1a1a1a1a1a1 from invoice-pdf-try to production.

             ! EHOS does not check what a utility service does.
               The candidate ran in invoice-pdf-try. invoice-pdf is a utility service: a program with no contract. If you approve, you confirm that the candidate does what the applications that call it need. EHOS does not check what these applications send invoice-pdf, or what invoice-pdf answers.

             No application asks to call invoice-pdf in production now.

             Promotion         #{@promotion}
             State             requested
             Try it            https://ledger-try.example.com
             Image             #{@image}
             Manifest          #{@manifest}
             Source            from GitHub's token: example/ledger, branch main, commit 0123456789abcdef0123456789abcdef01234567, run 42 (attempt 1)

             In production
             Current version   <none>
             What it changes   hosts outside the installation added: api.office.example:443

             Next:
               ehosctl refuse #{@promotion} --reason REASON --installation localhost
             """
    end

    test "says the hosts that a candidate reaches through the utility services it starts to call",
         %{provider: provider, opts: opts} do
      starts =
        Map.merge(review(), %{
          "readers_said" => [],
          "mail_relay" => [],
          "services_hosts" => [
            %{
              "service" => "invoice-pdf",
              "hosts" => ["api.office.example:443", "files.office.example:443"]
            }
          ]
        })

      api(provider, "GET", @review_path, 200, starts)

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert stdout =~
               """

               The candidate starts to call utility services that send data to hosts outside the installation. What ledger sends them can then reach these hosts:
                 - invoice-pdf: api.office.example:443, files.office.example:443

               """

      {0, json, ""} = ehosctl(["promotions", "show", @promotion, "--json"], opts)
      assert JSON.decode!(json) == %{"review" => starts}
    end

    test "says why EHOS cannot compare the code", %{provider: provider, opts: opts} do
      for {missing, said} <- [
            {["same_repository"],
             "Production and the candidate come from different repositories."},
            {["in_force", "candidate"],
             "The deployment in production and the candidate name no commit from the GitHub token."},
            {["in_force_unknown"],
             "EHOS does not know which deployment production ran at the time of the request."}
          ] do
        compare = %{"url" => nil, "missing" => missing}

        api(
          provider,
          "GET",
          @review_path,
          200,
          Map.merge(review(), %{"compare" => compare, "changes" => nil})
        )

        {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

        assert stdout =~
                 ~r/\nCode changes +EHOS cannot compare the code\. #{Regex.escape(said)}\n/
      end
    end

    test "refuses a review of another promotion, or of none named, and an id that is no segment",
         %{provider: provider, opts: opts} do
      for review <- [
            put_in(review(), ["promotion", "id"], @older),
            put_in(review(), ["promotion", "environment"], nil),
            Map.put(review(), "callers", []),
            Map.put(review(), "callers", %{
              "adds" => [],
              "named" => [1],
              "held" => true,
              "changed" => false
            }),
            Map.put(review(), "callers", %{"adds" => [], "named" => [], "held" => true}),
            Map.put(review(), "services_hosts", nil),
            Map.put(review(), "kind", 1),
            Map.put(review(), "service_callers", []),
            Map.put(review(), "service_callers", %{"named" => [], "others" => 1}),
            Map.put(review(), "service_callers", %{
              "named" => [%{"application" => "office", "asks" => true}],
              "others" => nil
            }),
            Map.put(review(), "services_hosts", [%{"service" => "invoice-pdf", "hosts" => "x"}]),
            Map.put(review(), "assistants", %{}),
            Map.put(review(), "assistants", [%{"capability" => "ledger.post"}]),
            put_in(review(), ["assistants", Access.at(0), "to", "confirm"], "yes"),
            put_in(review(), ["assistants", Access.at(0), "from", "exposure"], nil),
            Map.put(review(), "assistants_opened_earlier", nil),
            Map.put(review(), "assistants_opened_earlier", [1]),
            Map.put(review(), "assistants_changed", nil)
          ] do
        api(provider, "GET", @review_path, 200, review)

        assert ehosctl(["promotions", "show", @promotion], opts) ==
                 {1, "",
                  "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"}
      end

      assert ehosctl(["promotions", "show", "."], opts) ==
               {2, "", "ehosctl: . is not the id of a promotion.\n"}
    end

    test "prints EHOS's refusal with its exit code", %{provider: provider, opts: opts} do
      api(provider, "GET", @review_path, 404, %{
        "error" => "not_found",
        "message" => "No such promotion."
      })

      assert ehosctl(["promotions", "show", @promotion], opts) ==
               {1, "", "ehosctl: No such promotion.\n"}

      api(provider, "GET", @review_path, 403, %{
        "error" => "forbidden",
        "message" => "You may not read the promotions of ledger."
      })

      assert ehosctl(["promotions", "show", @promotion], opts) ==
               {3, "", "ehosctl: You may not read the promotions of ledger.\n"}
    end
  end

  describe "promotions show, for what leaves the installation" do
    test "names each view and value that changes, with its marks, and why the approver also " <>
           "needs the right to register",
         %{provider: provider, opts: opts} do
      api(provider, "GET", @review_path, 200, exporting(ei_export()))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert recipients(stdout) == """
             - invoices: starts to leave the installation.
               Label: "Invoices".
               1 value starts to leave as it is, with no mark. EHOS marks only what the contracts say of a value.
               - id: as it is.
                 Label: "Invoice".
               - customer_id: as a pseudonym of customer.
                 Label: "Customer".
               - note: as it is. Free text: names inside it leave as they are.
                 Label: "Note".
             - orders: already leaves the installation.
               Label: "Orders".
               Recipients will also read it as documents: each row with a title and the labels of its fields.
               - contact_email: starts to leave as it is. Personal data.
                 Label: "Contact's email".
               - seller_id: leaves as a pseudonym of seller, no longer as it is.
                 Label: "Seller".
               - delivery.courier_ref: starts to leave as it is. The contract does not say what this identifier names. Make sure that it names no person.
                 Label: "Delivery".
             - price_lists: no longer leaves the installation.
               Label: "Price lists".
               - name: it used to leave as it is.
                 Label: "Name".
             The person who approves this promotion must also hold ehos.application.register in production. Each of these values is a reason:
             - orders.contact_email
             """

      # The notice above names the reason that holds: the authority does not change.
      assert notice(stdout, "This promotion ") ==
               "This promotion lets out personal data or values that a pseudonym hid. To " <>
                 "approve it, you also need the right to register the application in " <>
                 "production. Ask for the role ehos.registrar there."
    end

    test "names a value that was a pseudonym as the reason for the right to register, though " <>
           "nothing marks it as personal data",
         %{provider: provider, opts: opts} do
      export = %{
        ei_export()
        | "views" => [view("orders", "changes", [revealed("customer_id", %{})])]
      }

      api(provider, "GET", @review_path, 200, exporting(export))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert recipients(stdout) == """
             - orders: already leaves the installation.
               Label: "Label of orders".
               - customer_id: leaves as it is. Until now, recipients knew it as a pseudonym of member. If you approve, a recipient can see whom or what it names.
                 Label: "Label of customer_id".
             The person who approves this promotion must also hold ehos.application.register in production. Each of these values is a reason:
             - orders.customer_id
             """
    end

    # The approver reads that `author_id` starts to leave, and not only that it is revealed.
    test "says that a value starts to leave where recipients have its pseudonym from another place",
         %{provider: provider, opts: opts} do
      fields = [
        revealed("customer_id", %{}),
        revealed("author_id", %{"elsewhere" => true})
      ]

      export = %{ei_export() | "views" => [view("orders", "changes", fields)]}
      api(provider, "GET", @review_path, 200, exporting(export))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert recipients(stdout) == """
             - orders: already leaves the installation.
               Label: "Label of orders".
               - customer_id: leaves as it is. Until now, recipients knew it as a pseudonym of member. If you approve, a recipient can see whom or what it names.
                 Label: "Label of customer_id".
               - author_id: starts to leave as it is. From another view, field or deployment, recipients know it as a pseudonym of member. If you approve, a recipient can see whom or what it names.
                 Label: "Label of author_id".
             The person who approves this promotion must also hold ehos.application.register in production. Each of these values is a reason:
             - orders.customer_id
             - orders.author_id
             """
    end

    # EHOS looks for the pseudonym in the documents that production let out last, so also where the
    # one at the request lets no view leave.
    test "says how recipients knew an identifier, also where no view left at the request",
         %{provider: provider, opts: opts} do
      exported = %{"state" => "exported", "reasons" => []}
      paused = %{"state" => "paused", "reasons" => ["export document: it must be a JSON object"]}
      starts = view("orders", "starts", [revealed("customer_id", %{"elsewhere" => true})])

      description =
        "The business description of ledger starts to leave the installation from production. It " <>
          "is about the whole application. Recipients can also read each earlier change of it " <>
          "that EHOS recorded.\n"

      no_view =
        "No view of ledger leaves the installation from production now, because EHOS refused " <>
          "the export document of the deployment there.\n"

      for {from, before} <- [
            {paused, no_view},
            {%{"state" => "none", "reasons" => []}, ""},
            {nil, ""}
          ] do
        export = %{unchanged(from, exported) | "views" => [starts], "widens" => true}
        api(provider, "GET", @review_path, 200, exporting(export))

        {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

        assert recipients(stdout) ==
                 description <>
                   before <>
                   """
                   - orders: starts to leave the installation.
                     Label: "Label of orders".
                     - customer_id: as it is. From another view, field or deployment, recipients know it as a pseudonym of member. If you approve, a recipient can see whom or what it names.
                       Label: "Label of customer_id".
                   The person who approves this promotion must also hold ehos.application.register in production. Each of these values is a reason:
                   - orders.customer_id
                   """
      end
    end

    test "says which read model takes the place of a view under the same name, how each value of " <>
           "the old view left, and which one no longer leaves as a pseudonym",
         %{provider: provider, opts: opts} do
      old = [
        stopped("id", "plain", %{}),
        stopped("customer_id", "pseudonym", %{}),
        stopped("email", "plain", %{"personal" => true}),
        stopped("phone", "plain", %{"personal" => true, "free_text" => true})
      ]

      # The contract no longer marks `email` as personal data.
      new = [
        value("id", %{}),
        revealed("customer_id", %{"elsewhere" => true}),
        value("email", %{}),
        value("phone", %{"personal" => true, "free_text" => true, "widens" => true})
      ]

      views = [
        %{view("orders", "stops", old) | "document" => %{"from" => true, "to" => false}},
        Map.merge(view("orders", "starts", new), %{
          "contract" => "sales.days",
          "read_model" => "orders_by_day",
          "document" => %{"from" => false, "to" => true}
        }),
        view("returns", "starts", [value("id", %{})]),
        view("suppliers", "starts", [value("id", %{})]),
        view("price_lists", "stops", [stopped("id", "plain", %{})])
      ]

      api(provider, "GET", @review_path, 200, exporting(%{ei_export() | "views" => views}))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert recipients(stdout) == """
             - orders: no longer leaves the installation. Another read model takes its place, under the same name.
               Label: "Label of orders".
               In the code, this view is the read model orders of the contract sales.
               Recipients used to read it as documents too.
               - id: it used to leave as it is.
                 Label: "Label of id".
               - customer_id: it used to leave as a pseudonym of member.
                 Label: "Label of customer_id".
               - email: it used to leave as it is. Personal data.
                 Label: "Label of email".
               - phone: it used to leave as it is. Personal data.
                 Label: "Label of phone".
             - orders: starts to leave the installation. It is another read model than before, under the same name.
               Label: "Label of orders".
               In the code, this view is the read model orders_by_day of the contract sales.days.
               Recipients will also read it as documents: each row with a title and the labels of its fields.
               2 values start to leave as they are, with no mark. EHOS marks only what the contracts say of a value.
               - id: as it is.
                 Label: "Label of id".
               - customer_id: as it is. From another view, field or deployment, recipients know it as a pseudonym of member. If you approve, a recipient can see whom or what it names.
                 Label: "Label of customer_id".
               - email: as it is.
                 Label: "Label of email".
               - phone: as it is. Personal data. Free text: names inside it leave as they are.
                 Label: "Label of phone".
             - returns: starts to leave the installation.
               Label: "Label of returns".
               1 value starts to leave as it is, with no mark. EHOS marks only what the contracts say of a value.
               - id: as it is.
                 Label: "Label of id".
             - suppliers: starts to leave the installation.
               Label: "Label of suppliers".
               1 value starts to leave as it is, with no mark. EHOS marks only what the contracts say of a value.
               - id: as it is.
                 Label: "Label of id".
             - price_lists: no longer leaves the installation.
               Label: "Label of price_lists".
               - id: it used to leave as it is.
                 Label: "Label of id".
             The person who approves this promotion must also hold ehos.application.register in production. Each of these values is a reason:
             - orders.customer_id
             - orders.phone
             """
    end

    # A value of another type, or one that names another thing, in a view that keeps its read model.
    # Each of the first two pairs leaves the same way on both sides.
    test "says that another value takes the place of a value under the same name",
         %{provider: provider, opts: opts} do
      fields = [
        stopped("note", "plain", %{"personal" => true}),
        value("note", %{"free_text" => true}),
        stopped("seller_id", "pseudonym", %{}),
        value("seller_id", %{
          "to" => "pseudonym",
          "pseudonym" => %{"from" => nil, "to" => "company"}
        }),
        stopped("owner_ref", "plain", %{}),
        revealed("owner_ref", %{"elsewhere" => true}),
        # No mark, and still not one of the values that the review counts as such: its line says why
        # to look at it.
        stopped("status", "plain", %{}),
        value("status", %{}),
        stopped("delivery", "plain", %{"path" => ["area"]}),
        value("delivery", %{"path" => ["area"], "to" => "pseudonym"}),
        value("delivery", %{"path" => ["driver_ref"], "to" => "pseudonym"}),
        stopped("delivery", "pseudonym", %{"path" => ["courier_ref"]})
      ]

      export = %{ei_export() | "views" => [view("orders", "changes", fields)]}
      api(provider, "GET", @review_path, 200, exporting(export))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert recipients(stdout) == """
             - orders: already leaves the installation.
               Label: "Label of orders".
               - note: it used to leave as it is. Another value takes its place, under the same name. Personal data.
                 Label: "Label of note".
               - note: starts to leave as it is. It is another value than before, under the same name. Free text: names inside it leave as they are.
                 Label: "Label of note".
               - seller_id: it used to leave as a pseudonym of member. Another value takes its place, under the same name.
                 Label: "Label of seller_id".
               - seller_id: starts to leave as a pseudonym of company. It is another value than before, under the same name.
                 Label: "Label of seller_id".
               - owner_ref: it used to leave as it is. Another value takes its place, under the same name.
                 Label: "Label of owner_ref".
               - owner_ref: starts to leave as it is. It is another value than before, under the same name. From another view, field or deployment, recipients know it as a pseudonym of member. If you approve, a recipient can see whom or what it names.
                 Label: "Label of owner_ref".
               - status: it used to leave as it is. Another value takes its place, under the same name.
                 Label: "Label of status".
               - status: starts to leave as it is. It is another value than before, under the same name.
                 Label: "Label of status".
               - delivery.area: it used to leave as it is. Another value takes its place, under the same name.
                 Label: "Label of delivery".
               - delivery.area: starts to leave as a pseudonym of member. It is another value than before, under the same name.
                 Label: "Label of delivery".
               - delivery.driver_ref: starts to leave as a pseudonym of member.
                 Label: "Label of delivery".
               - delivery.courier_ref: no longer leaves. It used to leave as a pseudonym of member.
                 Label: "Label of delivery".
             The person who approves this promotion must also hold ehos.application.register in production. Each of these values is a reason:
             - orders.owner_ref
             """
    end

    test "says how each value leaves when its way out, its mark or its view's documents change",
         %{provider: provider, opts: opts} do
      fields = [
        value("phone", %{"change" => "stops", "from" => "plain", "to" => nil, "personal" => true}),
        revealed("courier_id", %{"personal" => true}),
        value("email", %{
          "change" => "personal",
          "from" => "plain",
          "personal" => true,
          "free_text" => true
        }),
        value("city", %{
          "change" => "personal",
          "from" => "pseudonym",
          "to" => "pseudonym",
          "pseudonym" => %{"from" => "untyped:id", "to" => "untyped:id"},
          "label" => nil,
          "free_text" => true,
          "untyped_id" => true
        }),
        value("remarks", %{"personal" => true, "free_text" => true, "widens" => true}),
        value("area", %{"to" => "region"}),
        value("note", %{"path" => ["lines", "text\e[2J"], "label" => "Note\e[2J"})
      ]

      view =
        Map.merge(view("orders", "changes", fields), %{
          "label" => nil,
          "document" => %{"from" => true, "to" => false}
        })

      export = %{ei_export() | "views" => [view]}
      api(provider, "GET", @review_path, 200, exporting(export))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert recipients(stdout) == ~S"""
             - orders: already leaves the installation.
               Recipients will no longer read it as documents.
               1 value starts to leave as it is, with no mark. EHOS marks only what the contracts say of a value.
               - phone: no longer leaves. It used to leave as it is.
                 Label: "Label of phone".
               - courier_id: leaves as it is. Until now, recipients knew it as a pseudonym of member. If you approve, a recipient can see whom or what it names. Personal data.
                 Label: "Label of courier_id".
               - email: still leaves as it is. The contract now marks it as personal data. Free text: names inside it leave as they are.
                 Label: "Label of email".
               - city: still leaves as a pseudonym. The contract no longer marks it as personal data. The contract does not say what this identifier names.
               - remarks: starts to leave as it is. Personal data. Free text: names inside it leave as they are.
                 Label: "Label of remarks".
               - area: starts to leave as region. This ehosctl does not know what region means.
                 Label: "Label of area".
               - "note.lines.text\e[2J": starts to leave as it is.
                 Label: "Note\e[2J".
             The person who approves this promotion must also hold ehos.application.register in production. Each of these values is a reason:
             - orders.courier_id
             - orders.remarks
             """
    end

    test "says whose pseudonym a value is, and once that the one of a person who signs in through " <>
           "EHOS is the same in every application",
         %{provider: provider, opts: opts} do
      fields =
        for {field, whose, untyped?} <- [
              {"owner_id", "ehos.person", false},
              {"author_id", "ehos.person", false},
              {"member_id", "member", false},
              {"batch_id", "untyped:id", true},
              {"lot_id", "untyped:id", false},
              {"later_id", "member\e[2J", false}
            ] do
          value(field, %{
            "to" => "pseudonym",
            "pseudonym" => %{"from" => nil, "to" => whose},
            "untyped_id" => untyped?
          })
        end

      export = %{ei_export() | "views" => [view("orders", "starts", fields)], "widens" => false}
      api(provider, "GET", @review_path, 200, exporting(export))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert recipients(stdout) == ~S"""
             - orders: starts to leave the installation.
               Label: "Label of orders".
               - owner_id: as a pseudonym of a person who signs in through EHOS.
                 Label: "Label of owner_id".
               - author_id: as a pseudonym of a person who signs in through EHOS.
                 Label: "Label of author_id".
               - member_id: as a pseudonym of member.
                 Label: "Label of member_id".
               - batch_id: as a pseudonym. The contract does not say what this identifier names.
                 Label: "Label of batch_id".
               - lot_id: as a pseudonym. The contract does not say what this identifier names.
                 Label: "Label of lot_id".
               - later_id: as a pseudonym of "member\e[2J".
                 Label: "Label of later_id".
             The pseudonym of a person who signs in through EHOS is the same in every application. So a recipient can join what the applications let out about that person.
             """
    end

    # Whoever learns whose pseudonym it was knows the person in the rows of each application.
    test "says that a person who signs in through EHOS can be known in every application, once the " <>
           "pseudonym of that person leaves as it is",
         %{provider: provider, opts: opts} do
      person = %{"pseudonym" => %{"from" => "ehos.person", "to" => nil}}

      fields = [
        revealed("owner_id", person),
        revealed("author_id", Map.put(person, "elsewhere", true))
      ]

      export = %{ei_export() | "views" => [view("orders", "changes", fields)]}
      api(provider, "GET", @review_path, 200, exporting(export))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert recipients(stdout) == """
             - orders: already leaves the installation.
               Label: "Label of orders".
               - owner_id: leaves as it is. Until now, recipients knew it as a pseudonym of a person who signs in through EHOS. If you approve, a recipient can see who the person is, also in what other applications let out.
                 Label: "Label of owner_id".
               - author_id: starts to leave as it is. From another view, field or deployment, recipients know it as a pseudonym of a person who signs in through EHOS. If you approve, a recipient can see who the person is, also in what other applications let out.
                 Label: "Label of author_id".
             The pseudonym of a person who signs in through EHOS is the same in every application. So a recipient can join what the applications let out about that person.
             The person who approves this promotion must also hold ehos.application.register in production. Each of these values is a reason:
             - orders.owner_id
             - orders.author_id
             """
    end

    test "says that recipients already read a changed view as documents, where its new values " <>
           "go too",
         %{provider: provider, opts: opts} do
      note = value("note", %{"free_text" => true})
      documents = %{"from" => true, "to" => true}
      view = %{view("orders", "changes", [note]) | "document" => documents}
      export = %{ei_export() | "views" => [view], "widens" => false}
      api(provider, "GET", @review_path, 200, exporting(export))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert recipients(stdout) == """
             - orders: already leaves the installation.
               Label: "Label of orders".
               Recipients also read it as documents: each row with a title and the labels of its fields.
               - note: starts to leave as it is. Free text: names inside it leave as they are.
                 Label: "Label of note".
             """
    end

    test "gives a state, a change or a way out that this ehosctl does not know as EHOS says it",
         %{provider: provider, opts: opts} do
      fields = [
        value("area", %{"to" => "region", "free_text" => true, "untyped_id" => true}),
        value("city", %{"change" => "exit", "from" => "region"}),
        value("street", %{"change" => "exit", "from" => "zone", "to" => "region"}),
        value("phone", %{"change" => "stops", "from" => "region", "to" => nil}),
        value("note", %{"change" => "renamed", "from" => "plain"})
      ]

      from = %{"state" => "held", "reasons" => []}
      to = %{"state" => "partly", "reasons" => ["orders is too large"]}

      states = """
      EHOS gives the export document of the deployment in production a state that this ehosctl does not know: held.
      EHOS gives the export document of the candidate a state that this ehosctl does not know: partly.
      - orders is too large
      """

      changes = """
      - orders: EHOS gives a change of it that this ehosctl does not know: renamed.
        Label: "Label of orders".
        - area: starts to leave as region. This ehosctl does not know what region means. Free text: names inside it can leave. The contract does not say what this identifier names. Make sure that it names no person.
          Label: "Label of area".
        - city: leaves as it is, no longer as region. This ehosctl does not know what region means.
          Label: "Label of city".
        - street: leaves as region, no longer as zone. This ehosctl does not know what region means. This ehosctl does not know what zone means.
          Label: "Label of street".
        - phone: no longer leaves. It used to leave as region. This ehosctl does not know what region means.
          Label: "Label of phone".
        - note: still leaves as it is. EHOS gives a change of it that this ehosctl does not know: renamed.
          Label: "Label of note".
      """

      # A view of the same name, and the one that takes its place.
      place = [
        view("orders", "stops", [stopped("area", "region", %{})]),
        %{
          view("orders", "starts", [value("area", %{"to" => "region"})])
          | "read_model" => "orders\e[2J"
        }
      ]

      places = ~S"""
      - orders: no longer leaves the installation. Another read model takes its place, under the same name.
        Label: "Label of orders".
        In the code, this view is the read model orders of the contract sales.
        - area: it used to leave as region. This ehosctl does not know what region means.
          Label: "Label of area".
      - orders: starts to leave the installation. It is another read model than before, under the same name.
        Label: "Label of orders".
        In the code, this view is the read model "orders\e[2J" of the contract sales.
        - area: as region. This ehosctl does not know what region means.
          Label: "Label of area".
      """

      nothing =
        "EHOS found no value that starts to leave the installation, that no longer leaves it, or " <>
          "that leaves in another way.\n"

      for {views, said} <- [
            {[view("orders", "renamed", fields)], changes},
            {place, places},
            {[], nothing}
          ] do
        export = %{unchanged(from, to) | "views" => views}
        api(provider, "GET", @review_path, 200, exporting(export))

        {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)
        assert recipients(stdout) == said <> states
      end
    end

    test "says in one line when no view changes, and why none leaves with a refused document",
         %{provider: provider, opts: opts} do
      exported = %{"state" => "exported", "reasons" => []}
      none = %{"state" => "none", "reasons" => []}
      reason = "export document: the export document must be a JSON object"
      paused = %{"state" => "paused", "reasons" => [reason]}

      nothing =
        "EHOS found no value that starts to leave the installation, that no longer leaves it, or " <>
          "that leaves in another way.\n"

      no_view =
        "No view of ledger leaves the installation from production, with or without this " <>
          "version.\n"

      refused = """
      EHOS refused the export document of the candidate. Recipients will see that its export is paused, but not these reasons:
      - #{reason}
      """

      for {from, to, said} <- [
            {exported, exported, nothing},
            {none, none, no_view},
            {nil, none, no_view},
            {paused, none, no_view},
            {nil, paused, no_view <> refused},
            {paused, paused, no_view <> refused}
          ] do
        api(provider, "GET", @review_path, 200, exporting(unchanged(from, to)))

        {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)
        assert recipients(stdout) == said
      end

      # The review compares with production's document at the request, so once that one changed, it
      # does not know what leaves now.
      since = %{unchanged(paused, none) | "changed" => true}
      api(provider, "GET", @review_path, 200, exporting(since))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert recipients(stdout) ==
               "With this version, no view of ledger leaves the installation from production. At " <>
                 "the request, none left either.\n"
    end

    test "says that no view leaves with a candidate whose export document EHOS refused, or " <>
           "that has none, and why",
         %{provider: provider, opts: opts} do
      documents = %{"from" => true, "to" => false}

      # Nobody's pseudonym starts to leave, so nothing is said of the one of a person.
      owner =
        stopped("owner_id", "pseudonym", %{"pseudonym" => %{"from" => "ehos.person", "to" => nil}})

      stops = %{view("orders", "stops", [owner]) | "document" => documents}
      exported = %{"state" => "exported", "reasons" => []}

      # EHOS gives each of these reasons alone, and refuses a name with an escape before it says the
      # second. Together they show a list, that an escape in a reason does not reach a terminal, and
      # that the blanks of a key in the document do not put its rest at the start of a row.
      reasons = [
        "export document: /views/0/title: names note, which is not a field of the view that leaves",
        "export document: /application: is orders\e[2J, and the manifest deploys ledger; a " <>
          "document describes the application it comes with",
        "export document: the document: additional properties are not allowed but found property " <>
          "'note#{String.duplicate(" \u3000", 30)}- orders: no longer leaves.'"
      ]

      no_view = "With this version, no view of ledger leaves the installation from production"

      for {to, why} <- [
            {%{"state" => "paused", "reasons" => reasons},
             no_view <>
               ~S"""
               .
               EHOS refused the export document of the candidate. Recipients will see that its export is paused, but not these reasons:
               - export document: /views/0/title: names note, which is not a field of the view that leaves
               - "export document: /application: is orders\e[2J, and the manifest deploys ledger; a document describes the application it comes with"
               - export document: the document: additional properties are not allowed but found property 'note - orders: no longer leaves.'
               """},
            {%{"state" => "none", "reasons" => []},
             no_view <> ", because the candidate has no export document.\n"}
          ] do
        export = %{unchanged(exported, to) | "views" => [stops]}
        api(provider, "GET", @review_path, 200, exporting(export))

        {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

        assert recipients(stdout) ==
                 "The business description of ledger no longer leaves the installation from " <>
                   "production.\n" <>
                   """
                   - orders: no longer leaves the installation.
                     Label: "Label of orders".
                     Recipients used to read it as documents too.
                     - owner_id: it used to leave as a pseudonym of a person who signs in through EHOS.
                       Label: "Label of owner_id".
                   """ <> why
      end
    end

    test "says that no view leaves production now, or none left at the request once its document " <>
           "changed, when EHOS refused the export document there",
         %{provider: provider, opts: opts} do
      reason = "export document: the export document must be a JSON object"
      paused = %{"state" => "paused", "reasons" => [reason]}
      exported = %{"state" => "exported", "reasons" => []}
      starts = view("orders", "starts", [value("id", %{})])
      export = %{unchanged(paused, exported) | "views" => [starts]}
      api(provider, "GET", @review_path, 200, exporting(export))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert recipients(stdout) == """
             The business description of ledger starts to leave the installation from production. It is about the whole application. Recipients can also read each earlier change of it that EHOS recorded.
             No view of ledger leaves the installation from production now, because EHOS refused the export document of the deployment there.
             - orders: starts to leave the installation.
               Label: "Label of orders".
               1 value starts to leave as it is, with no mark. EHOS marks only what the contracts say of a value.
               - id: as it is.
                 Label: "Label of id".
             """

      api(provider, "GET", @review_path, 200, exporting(%{export | "changed" => true}))
      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert recipients(stdout) == """
             The business description of ledger starts to leave the installation from production. It is about the whole application. Recipients can also read each earlier change of it that EHOS recorded.
             At the request, no view of ledger left the installation from production, because EHOS refused the export document of the deployment there.
             - orders: starts to leave the installation.
               Label: "Label of orders".
               1 value starts to leave as it is, with no mark. EHOS marks only what the contracts say of a value.
               - id: as it is.
                 Label: "Label of id".
             """
    end

    test "prints each value of a view that starts, however many it has",
         %{provider: provider, opts: opts} do
      fields = for n <- 1..150, do: value("field_#{n}", %{"free_text" => n == 150})
      export = %{ei_export() | "views" => [view("orders", "starts", fields)], "widens" => false}
      api(provider, "GET", @review_path, 200, exporting(export))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      [
        "- orders: starts to leave the installation.",
        ~s(  Label: "Label of orders".),
        said | values
      ] =
        stdout |> recipients() |> String.split("\n", trim: true)

      # Each but the last, which is free text.
      assert said ==
               "  149 values start to leave as they are, with no mark. EHOS marks only what the " <>
                 "contracts say of a value."

      # Each with its label under it.
      assert length(values) == 2 * 150

      assert Enum.take(values, -2) == [
               "  - field_150: as it is. Free text: names inside it leave as they are.",
               ~s(    Label: "Label of field_150".)
             ]
    end

    test "says what changes right after a name, and gives the label under it, in quotation marks " <>
           "and in one row of a terminal",
         %{provider: provider, opts: opts} do
      # EHOS refuses a label with `blanks`, for its Hangul fillers, and one with an escape or a tag,
      # as a test above has. It accepts one with `marked`. ehosctl relies on neither.
      blanks = String.duplicate("\u3000\u115F\u1160\u3164\uFFA0\u00A0", 20)
      marked = String.duplicate("\u2800\uFE0F\u{1D159}", 14)

      fields = [
        value("note", %{"label" => "Status: as a pseudonym.", "free_text" => true}),
        value("remarks", %{"label" => ~S(Status": as a pseudonym.)}),
        value("memo", %{"label" => "Memo\u02BA" <> blanks <> "- id: as a pseudonym."}),
        value("card", %{"label" => "Card" <> marked <> "- id: as a pseudonym."}),
        value("state", %{"label" => String.duplicate("Status ", 10)}),
        value("mark", %{"label" => "e" <> String.duplicate("\u0301", 90)}),
        value("whole", %{"label" => String.duplicate("w", 60)}),
        value("order", %{"label" => String.duplicate("注文", 40)}),
        value("tag", %{"label" => String.duplicate("\u{E0041}", 9) <> "- id: as a pseudonym."})
      ]

      view = %{view("orders", "changes", fields) | "label" => "Orders, which no longer leave."}
      export = %{ei_export() | "views" => [view], "widens" => false}
      api(provider, "GET", @review_path, 200, exporting(export))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert recipients(stdout) == """
             - orders: already leaves the installation.
               Label: "Orders, which no longer leave.".
               8 values start to leave as they are, with no mark. EHOS marks only what the contracts say of a value.
               - note: starts to leave as it is. Free text: names inside it leave as they are.
                 Label: "Status: as a pseudonym.".
               - remarks: starts to leave as it is.
                 Label: "Status\\": as a pseudonym.".
               - memo: starts to leave as it is.
                 Label: "Memo\u02BA - id: as a pseudonym.".
               - card: starts to leave as it is.
                 Label: "Card - id: as a pseudonym.".
               - state: starts to leave as it is.
                 Label: "#{String.duplicate("Status ", 8)}Sta…".
               - mark: starts to leave as it is.
                 Label: "e#{String.duplicate("\u0301", 58)}…".
               - whole: starts to leave as it is.
                 Label: "#{String.duplicate("w", 60)}".
               - order: starts to leave as it is.
                 Label: "#{String.duplicate("注文", 14)}注…".
               - tag: starts to leave as it is.
                 Label: "#{String.duplicate("\\u{E0041}", 6)}…".
             """
    end

    test "names each reason for the right to register that holds, and none that it does not know",
         %{provider: provider, opts: opts} do
      authority = "changes the authority of the application"
      opens = "opens capabilities to an AI assistant"
      data = "lets out personal data or values that a pseudonym hid"

      right =
        ", you also need the right to register the application in production. Ask for the role " <>
          "ehos.registrar there."

      for {changed, opened, widens, start} <- [
            {"changed", [], true, "This promotion #{authority}, and #{data}. To approve it"},
            {"unchanged", ["ledger.post"], false, "This promotion #{opens}. To approve it"},
            {"unchanged", ["ledger.post"], true,
             "This promotion #{opens}, and #{data}. To approve it"},
            {"changed", ["ledger.post"], true,
             "This promotion #{authority}, #{opens}, and #{data}. To approve it"},
            {"unchanged", [], false, "To approve this promotion"}
          ] do
        review =
          %{ei_export() | "widens" => widens}
          |> exporting()
          |> Map.merge(%{
            "authority" => changed,
            "register" => %{"needed" => true, "held" => false}
          })
          |> put_in(["diff", "capabilities_opened"], opened)

        api(provider, "GET", @review_path, 200, review)

        {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)
        assert notice(stdout, start) == start <> right
      end
    end

    test "asks nothing of a person who holds the right to register",
         %{provider: provider, opts: opts} do
      held = %{exporting(ei_export()) | "register" => %{"needed" => true, "held" => true}}
      api(provider, "GET", @review_path, 200, held)

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)
      assert notice(stdout, "This promotion ") == nil
      assert recipients(stdout) =~ "must also hold ehos.application.register in production."
    end

    test "says that the business description starts to leave with the first view",
         %{provider: provider, opts: opts} do
      exported = %{"state" => "exported", "reasons" => []}
      starts = view("orders", "starts", [value("id", %{})])

      # `from` is nil when the promotion is the first one of the application there.
      for from <- [nil, %{"state" => "none", "reasons" => []}] do
        export = %{unchanged(from, exported) | "views" => [starts]}
        api(provider, "GET", @review_path, 200, exporting(export))

        {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

        assert recipients(stdout) == """
               The business description of ledger starts to leave the installation from production. It is about the whole application. Recipients can also read each earlier change of it that EHOS recorded.
               - orders: starts to leave the installation.
                 Label: "Label of orders".
                 1 value starts to leave as it is, with no mark. EHOS marks only what the contracts say of a value.
                 - id: as it is.
                   Label: "Label of id".
               """
      end
    end

    test "says when production's export document changed after the request",
         %{provider: provider, opts: opts} do
      start = "The export document "
      api(provider, "GET", @review_path, 200, exporting(%{ei_export() | "changed" => true}))

      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)

      assert notice(stdout, start) ==
               "The export document of ledger in production changed after the request. The " <>
                 "changes for recipients below compare with the document at the request. Nobody " <>
                 "can approve this promotion now. Ask for the promotion again."

      api(provider, "GET", @review_path, 200, exporting(ei_export()))
      {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)
      assert notice(stdout, start) == nil
    end

    test "says nothing of it where EHOS gives none, and --json passes on what EHOS gives as it is",
         %{provider: provider, opts: opts} do
      later = ei_export() |> Map.put("later", 1) |> put_in(["to", "later"], "unread")

      for {review, given} <- [
            {review(), %{}},
            {exporting(nil), %{"ei_export" => nil}},
            {exporting(later), %{"ei_export" => later}}
          ] do
        api(provider, "GET", @review_path, 200, review)

        {0, stdout, ""} = ehosctl(["promotions", "show", @promotion], opts)
        assert stdout =~ "recipients" == is_map(given["ei_export"])

        {0, json, ""} = ehosctl(["promotions", "show", @promotion, "--json"], opts)
        assert Map.take(JSON.decode!(json)["review"], ["ei_export"]) == given
      end
    end

    test "refuses an export review it cannot read", %{provider: provider, opts: opts} do
      view = ["views", Access.at(0)]
      value = view ++ ["fields", Access.at(0)]

      for export <- [
            [],
            Map.delete(ei_export(), "to"),
            put_in(ei_export(), ["to", "reasons"], [1]),
            put_in(ei_export(), ["from", "state"], nil),
            Map.delete(ei_export(), "description"),
            put_in(ei_export(), ["description", "to"], nil),
            Map.put(ei_export(), "changed", nil),
            Map.put(ei_export(), "widens", "yes"),
            Map.put(ei_export(), "views", %{}),
            put_in(ei_export(), view ++ ["label"], 1),
            put_in(ei_export(), view ++ ["read_model"], nil),
            update_in(ei_export(), view, &Map.delete(&1, "contract")),
            put_in(ei_export(), view ++ ["document"], true),
            put_in(ei_export(), view ++ ["document", "to"], nil),
            put_in(ei_export(), view ++ ["fields"], nil),
            put_in(ei_export(), value ++ ["path"], "id"),
            put_in(ei_export(), value ++ ["to"], 1),
            update_in(ei_export(), value, &Map.delete(&1, "from")),
            update_in(ei_export(), value, &Map.delete(&1, "to")),
            update_in(ei_export(), value, &Map.delete(&1, "pseudonym")),
            put_in(ei_export(), value ++ ["pseudonym"], "member"),
            put_in(ei_export(), value ++ ["pseudonym", "to"], 1),
            put_in(ei_export(), value ++ ["elsewhere"], nil),
            put_in(ei_export(), value ++ ["personal"], nil),
            put_in(ei_export(), value ++ ["widens"], nil)
          ] do
        api(provider, "GET", @review_path, 200, exporting(export))

        assert ehosctl(["promotions", "show", @promotion], opts) ==
                 {1, "",
                  "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"}
      end
    end
  end

  defp overview do
    %{
      "four_eyes" => true,
      "candidates" => [
        %{
          "id" => @candidate,
          "environment" => "ledger-try",
          "image" => @image,
          "manifest_digest" => @manifest,
          "authority_digest" => @manifest,
          "by" => "ada@example.com",
          "at" => "2026-11-12T07:00:00Z",
          "addresses" => ["https://ledger-try.example.com"],
          "source" => source(),
          "build" => nil
        }
      ],
      "production" => ["production"],
      "way" => %{
        "production" => %{"at" => "requested", "in_production" => true, "known" => true}
      },
      "promotions" => [
        promotion(@promotion, "requested", %{
          "environment" => "production",
          "candidate_environment" => "ledger-try",
          "requested_by" => "ada@example.com",
          "decided_by" => nil
        }),
        promotion(@older, "approved", %{
          "environment" => "production",
          "candidate_environment" => "ledger-try",
          "requested_by" => "ada@example.com",
          "decided_by" => "ada@example.com",
          "self_approved" => true,
          "four_eyes" => false
        })
      ]
    }
  end

  defp review do
    %{
      "promotion" =>
        promotion(@promotion, "requested", %{
          "application" => "ledger",
          "environment" => "production",
          "candidate_environment" => "ledger-try",
          "in_force_digest" => @in_force
        }),
      "there" => true,
      "four_eyes" => true,
      "self" => true,
      "may_approve" => true,
      "may_withdraw" => true,
      "approvable" => false,
      "in_force" => @in_force,
      "changed" => false,
      "compare" => %{
        "url" => "https://github.com/example/ledger/compare/fedcba987654...0123456789ab",
        "missing" => []
      },
      "changes" => [
        %{"commit" => "0123456789abcdef", "title" => "Post entries in batches"},
        %{"commit" => "fedcba9876550000", "title" => nil}
      ],
      "build" => nil,
      "authority" => "changed",
      "register" => %{"needed" => false, "held" => true},
      "refusals" => [],
      "readers_said" => ["billing declares nothing EHOS read"],
      "breaks" => [],
      "breaks_held" => false,
      "requester_can_deploy" => true,
      "candidate_active" => true,
      "source" => source(),
      "addresses" => ["https://ledger-try.example.com"],
      "diff" => %{
        "capabilities_added" => ["ledger.post"],
        "capabilities_removed" => [],
        "roles_added" => [],
        "roles_removed" => [],
        "roles_grown" => %{},
        "roles_shrunk" => %{},
        "grants_widened" => %{},
        "grants_narrowed" => %{},
        "egress_added" => ["mail.example.com:587"],
        "egress_removed" => [],
        "capabilities_opened" => ["ledger.flag_entry"]
      },
      "described" => %{
        "roles_added" => [],
        "redescribed" => [],
        "grants_changed" => [],
        "grantable_grown" => []
      },
      "mail_relay" => ["mail.example.com:587"],
      "callers" => nil,
      "services_hosts" => [],
      "kind" => "application",
      "service_callers" => nil,
      "assistants" => [
        %{
          "capability" => "ledger.flag_entry",
          "kind" => "command",
          "label" => "Flag an entry",
          "from" => %{
            "exposure" => "hidden",
            "confirm" => nil,
            "guidance" => nil,
            "opened_by" => nil
          },
          "to" => %{
            "exposure" => "listed",
            "confirm" => true,
            "guidance" => nil,
            "opened_by" => "domain"
          }
        },
        %{
          "capability" => "ledger.post",
          "kind" => "command",
          "label" => "Post an entry",
          "from" => %{
            "exposure" => "listed",
            "confirm" => true,
            "guidance" => "Ask for the amount.",
            "opened_by" => "contract"
          },
          "to" => %{
            "exposure" => "featured",
            "confirm" => false,
            "guidance" => "Ask for the amount and the account.",
            "opened_by" => "contract"
          }
        }
      ],
      "assistants_opened_earlier" => [],
      "assistants_changed" => false
    }
  end

  defp regranted_review(state, changes),
    do:
      Map.merge(review(), %{
        "promotion" => Map.put(review()["promotion"], "state", state),
        "described" => Map.put(review()["described"], "grants_changed", changes)
      })

  # `review/0` with `export` as its `ei_export`, by a person who may not register there, with no
  # change of authority and nothing opened to assistants: only the export can then need that right.
  defp exporting(export),
    do:
      Map.merge(review(), %{
        "authority" => "unchanged",
        "assistants" => [],
        "diff" => Map.delete(review()["diff"], "capabilities_opened"),
        "register" => %{"needed" => is_map(export) and export["widens"] == true, "held" => false},
        "ei_export" => export
      })

  # What EHOS answers for a promotion that changes each kind of thing, as eh-os's and ehosctl's
  # sides agreed on it.
  defp ei_export do
    JSON.decode!(~S"""
    {
      "from": {"state": "exported", "reasons": []},
      "to": {"state": "exported", "reasons": []},
      "description": {"from": true, "to": true},
      "changed": false,
      "widens": true,
      "views": [
        {"view": "invoices", "label": "Invoices", "contract": "billing", "read_model": "invoices",
         "change": "starts", "document": {"from": false, "to": false},
         "fields": [
           {"field": "id", "path": [], "label": "Invoice", "change": "starts", "from": null,
            "to": "plain", "pseudonym": {"from": null, "to": null},
            "elsewhere": false, "personal": false, "free_text": false,
            "untyped_id": false, "widens": false},
           {"field": "customer_id", "path": [], "label": "Customer", "change": "starts",
            "from": null, "to": "pseudonym", "pseudonym": {"from": null, "to": "customer"},
            "elsewhere": false, "personal": false, "free_text": false,
            "untyped_id": false, "widens": false},
           {"field": "note", "path": [], "label": "Note", "change": "starts", "from": null,
            "to": "plain", "pseudonym": {"from": null, "to": null},
            "elsewhere": false, "personal": false, "free_text": true,
            "untyped_id": false, "widens": false}
         ]},
        {"view": "orders", "label": "Orders", "contract": "sales", "read_model": "orders",
         "change": "changes", "document": {"from": false, "to": true},
         "fields": [
           {"field": "contact_email", "path": [], "label": "Contact's email", "change": "starts",
            "from": null, "to": "plain", "pseudonym": {"from": null, "to": null},
            "elsewhere": false, "personal": true, "free_text": false,
            "untyped_id": false, "widens": true},
           {"field": "seller_id", "path": [], "label": "Seller", "change": "exit",
            "from": "plain", "to": "pseudonym", "pseudonym": {"from": null, "to": "seller"},
            "elsewhere": false, "personal": false, "free_text": false,
            "untyped_id": false, "widens": false},
           {"field": "delivery", "path": ["courier_ref"], "label": "Delivery", "change": "starts",
            "from": null, "to": "plain", "pseudonym": {"from": null, "to": null},
            "elsewhere": false, "personal": false, "free_text": false,
            "untyped_id": true, "widens": false}
         ]},
        {"view": "price_lists", "label": "Price lists", "contract": "catalogue",
         "read_model": "price_lists", "change": "stops",
         "document": {"from": false, "to": false},
         "fields": [
           {"field": "name", "path": [], "label": "Name", "change": "stops", "from": "plain",
            "to": null, "pseudonym": {"from": null, "to": null},
            "elsewhere": false, "personal": false, "free_text": false,
            "untyped_id": false, "widens": false}
         ]}
      ]
    }
    """)
  end

  # The same export on both sides, `from` and `to` saying whether each side has one.
  defp unchanged(from, to),
    do: %{
      "from" => from,
      "to" => to,
      "description" => %{"from" => leaves?(from), "to" => leaves?(to)},
      "changed" => false,
      "widens" => false,
      "views" => []
    }

  # EHOS refuses a document of which no view leaves, and the description leaves while a view does.
  defp leaves?(side), do: side["state"] == "exported"

  defp view(name, change, fields),
    do: %{
      "view" => name,
      "label" => "Label of #{name}",
      "contract" => "sales",
      "read_model" => name,
      "change" => change,
      "document" => %{"from" => false, "to" => false},
      "fields" => fields
    }

  # A value that starts to leave as it is, but for `changes`. A pseudonym is one of `member`.
  defp value(field, changes) do
    value =
      Map.merge(
        %{
          "field" => field,
          "path" => [],
          "label" => "Label of #{field}",
          "change" => "starts",
          "from" => nil,
          "to" => "plain",
          "elsewhere" => false,
          "personal" => false,
          "free_text" => false,
          "untyped_id" => false,
          "widens" => false
        },
        changes
      )

    Map.put_new(value, "pseudonym", whose(value["from"], value["to"]))
  end

  defp whose(from, to), do: %{"from" => member(from), "to" => member(to)}

  defp member("pseudonym"), do: "member"
  defp member(_way), do: nil

  # A value that left as `from`, with `marks`, and no longer leaves.
  defp stopped(field, from, marks),
    do: value(field, Map.merge(%{"change" => "stops", "from" => from, "to" => nil}, marks))

  # An identifier that was a pseudonym for recipients, and leaves as it is. EHOS marks `elsewhere`
  # where the value itself did not leave: in a view that starts, or next to one whose place it takes.
  defp revealed(field, marks),
    do:
      value(
        field,
        Map.merge(%{"change" => "exit", "from" => "pseudonym", "widens" => true}, marks)
      )

  # What `stdout` says under the last heading, for the recipients.
  defp recipients(stdout) do
    heading = "\n\nWhat it changes for recipients in production\n"
    [_before, said] = String.split(stdout, heading, parts: 2)
    said |> String.split("\n\nNext:") |> hd() |> String.trim_trailing() |> Kernel.<>("\n")
  end

  # The paragraph of `stdout` that starts with `start`, or nil.
  defp notice(stdout, start),
    do: stdout |> String.split("\n\n") |> Enum.find(&String.starts_with?(&1, start))

  # A capability whose label and principals change.
  defp regranted,
    do: %{
      "name" => "ledger.post",
      "from" => %{"label" => "Post an entry", "kind" => "command", "principals" => ["clerk"]},
      "to" => %{
        "label" => "Post or void an entry",
        "kind" => "command",
        "principals" => ["clerk", "auditor"]
      }
    }

  # A capability whose principals alone change: said with its label, as the console says it.
  defp regranted_to_others,
    do: %{
      "name" => "ledger.close",
      "from" => %{"label" => "Close the books", "kind" => "command", "principals" => ["clerk"]},
      "to" => %{"label" => "Close the books", "kind" => "command", "principals" => []}
    }

  # A promotion of the utility service invoice-pdf, its first to production, that adds no host, as
  # EHOS reviews it with its callers there.
  defp utility_review do
    review()
    |> Map.merge(%{
      "kind" => "service",
      "in_force" => nil,
      "compare" => nil,
      "changes" => nil,
      "readers_said" => [],
      "mail_relay" => [],
      "self" => false,
      "service_callers" => %{
        "named" => [
          %{
            "application" => "office",
            "asks" => true,
            "deployed" => true,
            "agreed" => true,
            "holds" => true,
            "application_side" => "not_needed"
          },
          %{
            "application" => "payroll",
            "asks" => true,
            "deployed" => true,
            "agreed" => false,
            "holds" => false,
            "application_side" => "not_needed"
          },
          %{
            "application" => "store",
            "asks" => true,
            "deployed" => true,
            "agreed" => true,
            "holds" => false,
            "application_side" => "waiting"
          }
        ],
        "others" => "an application you may not open"
      }
    })
    |> put_in(["promotion", "application"], "invoice-pdf")
    |> put_in(["promotion", "candidate_environment"], "invoice-pdf-try")
    |> put_in(["diff", "capabilities_added"], [])
    |> update_in(["diff"], &Map.delete(&1, "capabilities_opened"))
    |> put_in(["diff", "egress_added"], [])
  end

  # A promotion of the utility service invoice-pdf that adds a host, as EHOS reviews it.
  defp service_review(callers) do
    review()
    |> Map.merge(%{
      "readers_said" => [],
      "mail_relay" => [],
      "callers" =>
        Map.merge(
          %{
            "adds" => ["api.office.example:443"],
            "named" => ["office", "an application you may not open"],
            "held" => true,
            "changed" => false
          },
          callers
        )
    })
    |> put_in(["promotion", "application"], "invoice-pdf")
    |> put_in(["diff", "capabilities_added"], [])
    |> update_in(["diff"], &Map.delete(&1, "capabilities_opened"))
    |> put_in(["diff", "egress_added"], ["api.office.example:443"])
  end

  defp promotion(id, state, fields) do
    Map.merge(
      %{
        "id" => id,
        "state" => state,
        "candidate_id" => @candidate,
        "image" => @image,
        "image_digest" => @digest,
        "manifest_digest" => @manifest,
        "authority_digest" => @manifest,
        "in_force_digest" => @in_force,
        "reason" => nil,
        "break_reason" => nil,
        "four_eyes" => true,
        "self_approved" => false,
        "deployment_id" => nil,
        "decided_at" => nil,
        "inserted_at" => "2026-11-12T08:00:00Z"
      },
      fields
    )
  end

  defp source do
    %{
      "kind" => "github_run",
      "repository" => "example/ledger",
      "ref" => "refs/heads/main",
      "commit" => "0123456789abcdef0123456789abcdef01234567",
      "event" => "push",
      "run_id" => 42,
      "run_attempt" => 1
    }
  end
end
