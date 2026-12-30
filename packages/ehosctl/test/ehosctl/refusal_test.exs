defmodule Ehosctl.RefusalTest do
  use Ehosctl.Case, async: true

  alias Ehosctl.Failure
  alias Ehosctl.Refusal

  doctest Ehosctl.Refusal

  # Every code eh-os's docs/refusals.md names, by the kind its exit code comes from, as of
  # https://github.com/EmpoweredHouse/eh-os/blob/b2158f6641f277ab24858a2cc217f28cd9922535/docs/refusals.md
  # Not signed in and Not accepted are `:not_signed_in`; Not found, Conflict and Gone are `:failed`.
  # The lists are read from that commit's kinds table and sentence tables, leaving out what the
  # text in parentheses names; to refresh them, read them again from a newer commit, and give
  # `Ehosctl.Refusal` the codes this test then finds without a kind. `not_outside` is later: a
  # resource binding's Conflict, from eh-os's external-database work (eh-os#1737); `binding_ends`,
  # a data session's Conflict, and a role binding's `reason_required`, `invalid_reason`,
  # `invalid_duration` and `not_expiring`, Invalid, are later still, from eh-os D-203
  # (ehos-tools#1164). The codes of a link of a GitHub account are later still, from eh-os D-222
  # (ehos-tools#1581): `not_yours`, `not_permitted` and `denied` Refused, `no_github_app` a
  # Conflict, and `github_unavailable` and `too_many_attempts` Unavailable. `image_not_allowed`,
  # Invalid, is later still, from eh-os D-237 (ehos-tools#1662). `enterprise_required`, a
  # Conflict, is later still, from eh-os D-247 (EmpoweredHouse/eh-os#2907). The requirement of a
  # second factor's `no_second_factor`, a Conflict, and `date_passed`, Invalid, are later still,
  # from eh-os D-257 (EmpoweredHouse/eh-os#2952). A recipient's `taken`, `two_keys`,
  # `not_enabled` and `key_not_offered`, each a Conflict, are later still, from eh-os D-260
  # (EmpoweredHouse/ehos_contract#808).
  @refusals_md %{
    not_signed_in:
      ~w(bad_signature disabled expired malformed missing no_actor no_credential no_keys
                       revoked signed_out unknown_key unknown_principal wrong_audience wrong_issuer),
    refused: ~w(beyond_inviter beyond_owner beyond_rule deployment_identity escalation forbidden
                 missing_capability no_capability no_console no_role outside_scope presented
                 unscoped_grant workload not_agreed beyond_agreement not_a_person not_yours
                 not_permitted denied),
    failed:
      ~w(enterprise_required not_outside already_bound already_linked already_registered already_requested already_set
                binding_moved build_not_found candidate_gone changed conflict database_kept
                default_taken host_too_long idempotency_key_reused in_use joined
                last_administrator mail_required name_taken name_too_long no_application
                no_room no_template not_a_candidate not_classified
                not_created not_found not_in_force not_its_environment not_production
                not_requested object_taken person_disabled promotion_required readers_not_held
                requester_cannot_deploy schema_taken secret_unresolved self self_approval
                subject_erased superseded template_above_ceiling too_many_agents
                too_many_ephemeral too_many_for_application too_many_trusts unbound
                unknown_audience unknown_scope used would_be_refused wider_than_asked domain_not_asked
                no_route too_many_entries too_many_callers no_hosts hosts_changed callers_changed
                callers_not_held already_open already_ended too_many_sessions no_database
                outside_installation session_refused binding_ends no_github_app no_second_factor
                taken two_keys not_enabled key_not_offered),
    invalid: ~w(across_the_line application_required body_is_not_a_json_object
                 confirmation_required correlation_id_is_not_a_uuid ephemeral expiry_too_long
                 idempotency_key_invalid idempotency_key_required invalid invalid_email
                 invalid_expiry invalid_image invalid_name invalid_query_string key_too_long
                 name_not_its_own needs_environment not_claimable not_ephemeral platform_only
                 production_only rejected repository_required schema_reserved schema_too_long
                 schema_too_long_elsewhere too_large unknown_role unreadable_body value_in_query
                 wrong_application platform_role environment_only reason_required
                 invalid_reason invalid_duration not_expiring image_not_allowed date_passed),
    unreachable: ~w(being_removed cluster_refused ehos_unavailable logs_unavailable not_mailed
                     not_supplied secrets_unavailable temporarily_unavailable too_many_calls
                     too_many_invitations too_many_tails mail_disabled too_many_messages
                     too_many_links instance_full not_applied github_unavailable
                     too_many_attempts)
  }

  # refusals.md's sentences that need nothing filled in, from its sentence tables at the commit
  # above. Those that hold a value are left out. For an application's answer, ehosctl fills in
  # `missing_capability`'s and `not_found`'s capability, `rejected`'s invariant and `invalid`'s
  # fields. It says what of a request could not be read in a sentence of its own for each code
  # (`@unread`), and `unscoped_grant` and `outside_scope`, for which an application names no
  # field, without one (`@without_field`). EHOS says `too_many_calls` and `too_large` itself, in
  # `message`, with the seconds or the bytes only it knows, and the row for text EHOS cannot store
  # has no code.
  @sentences %{
    "already_linked" =>
      "EHOS did not link the GitHub account. It is linked to another person. Ask that person or a people manager to remove it.",
    "denied" =>
      "EHOS did not link a GitHub account. You did not authorize the GitHub App on GitHub. Start a new link, and select Authorize on GitHub.",
    "github_unavailable" =>
      "EHOS did not link a GitHub account. GitHub did not answer in time, or did not name a GitHub user. Try again later.",
    "no_github_app" =>
      "This installation has no GitHub App, so no one can link a GitHub account. Ask the installation administrator to run `ehosctl upgrade --github-app`.",
    "not_permitted" =>
      "EHOS did not link a GitHub account. Your account is disabled, or it no longer opens the console. Ask a person who manages people.",
    "not_yours" =>
      "EHOS did not link a GitHub account. This link does not belong to your sign-in in this browser, or it ended. Start a new link.",
    "too_many_attempts" => "You started 10 links in the last minute. Try again in 1 minute.",
    "bad_signature" => "Your credential is damaged or was not issued by EHOS. Sign in again.",
    "conflict" => "Something changed it at the same moment. Try again.",
    "deployment_identity" =>
      "A pipeline's credential may only make, deploy to and remove its application's ephemeral environments.",
    "disabled" => "Your account is disabled. Ask someone who manages people to enable it.",
    "expired" => "Your sign-in has expired. Run `ehosctl login`.",
    "idempotency_key_invalid" => "An idempotency key is printable ASCII of at most 255 bytes.",
    "idempotency_key_required" =>
      "Creating this needs an idempotency key; `ehosctl` makes one unless you give your own.",
    "idempotency_key_reused" =>
      "That idempotency key was used for something else. Use a new one.",
    "key_too_long" => "A value that names it is too long.",
    "malformed" => "Your credential is damaged or was not issued by EHOS. Sign in again.",
    "missing" => "You are not signed in. Run `ehosctl login`.",
    "no_actor" => "The application did not receive your credential. Run `ehosctl login`.",
    "no_capability" =>
      "None of your roles grants anything in that application and environment, so no credential was issued. Ask for a role binding there.",
    "no_console" =>
      "Your account opens its applications, not EHOS itself. Ask a person who manages role bindings to bind ehos.member to you.",
    "no_credential" => "You are not signed in. Run `ehosctl login`.",
    "no_keys" =>
      "This installation does not recognise the key that signed your credential. Sign in again. If the refusal comes again, the application does not have the keys of EHOS yet: try again later.",
    "not_created" => "That has not been created, so nothing can be recorded about it yet.",
    "not_supplied" =>
      "The application could not fill in a value it supplies itself, and nothing was written. Try again.",
    "presented" =>
      "A credential an application exchanged for you may only grant a role its rule lets yours give, through that application.",
    "revoked" =>
      "This pipeline's credential no longer holds: its trust was removed, or the person it acts for was disabled, unlinked from the GitHub account, or lost `ehos.application.deploy`.",
    "subject_erased" => "The personal data asked for was erased.",
    "unknown_key" =>
      "This installation does not recognise the key that signed your credential. Sign in again. If the refusal comes again, the application does not have the keys of EHOS yet: try again later.",
    "unknown_principal" =>
      "This installation does not know who your credential names. Sign in again.",
    "workload" => "An application's credential may only read the people and send mail.",
    "wrong_audience" => "Your credential is for another application or environment.",
    "wrong_issuer" =>
      "Your credential was issued by another installation. Choose this one and sign in to it."
  }

  # refusals.md's sentences with their `<field>` said without it.
  @without_field %{
    "unscoped_grant" =>
      "Your role grants this only for some values of a field, and the role binding gives none.",
    "outside_scope" => "Your role does not grant this for that value."
  }

  # The four codes of a request that could not be read, whose sentences start as refusals.md's,
  # and say in ehosctl's words what could not be read.
  @unread %{
    "body_is_not_a_json_object" =>
      "The request could not be read: its body is not a JSON object.",
    "unreadable_body" => "The request could not be read: its body could not be read.",
    "invalid_query_string" =>
      "The request could not be read: its query string is not one the application reads.",
    "correlation_id_is_not_a_uuid" =>
      "The request could not be read: its correlation id is not a UUID."
  }

  # The codes refusals.md gives EHOS's API alone, for a pipeline's or a console's credential.
  @credential_codes ~w(deployment_identity no_console presented revoked)
  # And those it gives EHOS's API alone for a recipient of the role `ei`.
  @recipient_codes ~w(taken two_keys not_enabled key_not_offered)

  test "every sentence refusals.md gives a code is ehosctl's, word for word" do
    for {code, sentence} <- @sentences do
      assert {code, Refusal.sentence(code)} == {code, sentence}
    end
  end

  test "the sentences ehosctl says in its own words for a value refusals.md leaves open" do
    assert MapSet.disjoint?(
             MapSet.new(Map.keys(@sentences)),
             MapSet.new(Map.keys(@without_field))
           )

    for {code, sentence} <- @without_field do
      assert {code, Refusal.sentence(code)} == {code, sentence}
    end

    for {code, sentence} <- @unread do
      assert {code, Refusal.sentence(code)} == {code, sentence}
    end
  end

  test "a refusal whose sentence holds a number EHOS knows is said in EHOS's message" do
    for {status, code, kind, message} <- [
          {429, "too_many_calls", :unreachable, "Too many calls. Try again in 12 seconds."},
          {413, "too_large", :invalid, "The document is larger than 1048576 bytes."}
        ] do
      body = %{"error" => code, "message" => message}

      assert Refusal.ehos(%{status: status, body: body}, "EHOS") ==
               {:error, kind, message, %{"code" => code}}
    end
  end

  test "EHOS's refusal of a credential with no message is said in refusals.md's sentence" do
    assert Refusal.ehos(%{status: 401, body: %{"error" => "revoked"}}, "EHOS") ==
             {:error, :not_signed_in, @sentences["revoked"], %{"code" => "revoked"}}

    for code <- @credential_codes, code != "revoked" do
      assert Refusal.ehos(%{status: 403, body: %{"error" => code}}, "EHOS") ==
               {:error, :refused, Map.fetch!(@sentences, code), %{"code" => code}}
    end
  end

  test "an application answering with a code that EHOS alone gives is read as its own" do
    where = "https://shop.example.com"

    for code <- @credential_codes ++ @recipient_codes do
      assert Refusal.application(%{status: 409, body: %{"error" => code}}, "orders.cancel", where) ==
               {:error, :failed, "#{where} answered HTTP 409: #{code}."}

      assert Refusal.application(
               %{status: 403, body: %{"refused" => code}},
               "orders.cancel",
               where
             ) ==
               {:error, :refused, "The application refused it (#{code})."}
    end
  end

  test "what is added to a refusal reaches the sentence --json prints of it too" do
    refusal = %{"code" => "too_many_ephemeral", "message" => "At the count."}

    assert Refusal.added({:error, :failed, "At the count.\nThe list.", refusal}, " Look.") ==
             {:error, :failed, "At the count.\nThe list. Look.",
              %{"code" => "too_many_ephemeral", "message" => "At the count. Look."}}
  end

  test "the commands added to a refusal reach the sentence --json prints of it too" do
    refusal = %{"code" => "too_many_ephemeral", "message" => "At the count."}
    more = Failure.new(" Look.", advice: "To see them, run:", to_do: ["ehosctl env list"])

    assert Refusal.added({:error, :failed, "At the count.\nThe list.", refusal}, more) ==
             {:error, :failed,
              Failure.new("At the count.\nThe list. Look.",
                advice: "To see them, run:",
                to_do: ["ehosctl env list"]
              ),
              %{
                "code" => "too_many_ephemeral",
                "message" => "At the count. Look. To see them, run: `ehosctl env list`."
              }}
  end

  test "an error that already says what to do keeps its commands, and says the added ones" do
    expired = Failure.new("Expired.", to_do: ["ehosctl login --installation office"])
    more = Failure.new(" Decided.", advice: "To see its state, run:", to_do: ["ehosctl apps"])

    assert Refusal.added({:error, :not_signed_in, expired}, more) ==
             {:error, :not_signed_in,
              Failure.new("Expired. Decided. To see its state, run: `ehosctl apps`.",
                to_do: ["ehosctl login --installation office"]
              )}
  end

  test "an error's own advice comes after its reason, first in what to do, and the added commands follow it" do
    advised =
      Failure.new("Not a project.",
        reason: "It has no mix.exs.",
        advice: "Run the command in the project's directory."
      )

    more = Failure.new(" Decided.", advice: "To see its state, run:", to_do: ["ehosctl apps"])

    assert Refusal.added({:error, :failed, advised}, more) ==
             {:error, :failed,
              Failure.new("Not a project. Decided.",
                reason: "It has no mix.exs.",
                advice: "Run the command in the project's directory. To see its state, run:",
                to_do: ["ehosctl apps"]
              )}

    assert to_string(elem(Refusal.added({:error, :failed, advised}, more), 2)) ==
             "Not a project. Decided. It has no mix.exs. Run the command in the project's " <>
               "directory. To see its state, run: `ehosctl apps`."
  end

  test "an error's own advice leads the added commands when they come with no advice" do
    advised = Failure.new("Not a project.", advice: "Run the command in the project's directory.")
    more = Failure.new(" Decided.", to_do: ["ehosctl apps"])
    added = Refusal.added({:error, :failed, advised}, more)

    assert added ==
             {:error, :failed,
              Failure.new("Not a project. Decided.",
                advice: "Run the command in the project's directory. Run:",
                to_do: ["ehosctl apps"]
              )}

    assert to_string(elem(added, 2)) ==
             "Not a project. Decided. Run the command in the project's directory. Run: `ehosctl apps`."
  end

  test "an error's own advice is followed by added advice that needs no command" do
    advised = Failure.new("Not a project.", advice: "Run the command in the project's directory.")

    more =
      Failure.new(" Decided.", advice: "Open the console.", to_do: ["ehosctl env show 'x\e'"])

    assert Refusal.added({:error, :failed, advised}, more) ==
             {:error, :failed,
              Failure.new("Not a project. Decided.",
                advice: "Run the command in the project's directory. Open the console."
              )}
  end

  test "an error's own advice stays alone when the added advice introduces commands that cannot be printed" do
    advised = Failure.new("Not a project.", advice: "Run the command in the project's directory.")
    more = Failure.new(" Decided.", advice: "To see it, run:", to_do: ["ehosctl env show 'x\e'"])

    assert Refusal.added({:error, :failed, advised}, more) ==
             {:error, :failed,
              Failure.new("Not a project. Decided.",
                advice: "Run the command in the project's directory."
              )}
  end

  test "an Enterprise feature that is off is a Conflict, said in EHOS's words, with the feature and its state for --json" do
    message =
      "The example feature sso is an Enterprise feature, and the license in force does not " <>
        "turn it on. Ask an administrator of EHOS for an Enterprise license that names it."

    body = %{
      "error" => "enterprise_required",
      "feature" => "sso",
      "state" => "not_licensed",
      "message" => message
    }

    assert Refusal.ehos(%{status: 409, body: body}, "EHOS") ==
             {:error, :failed, message,
              %{"code" => "enterprise_required", "feature" => "sso", "state" => "not_licensed"}}

    # A state outside the three EHOS gives, and a feature that is no string, are left out.
    odd = %{body | "state" => "gold", "feature" => ["sso"]}

    assert Refusal.ehos(%{status: 409, body: odd}, "EHOS") ==
             {:error, :failed, message, %{"code" => "enterprise_required"}}
  end

  test "every code refusals.md names has its kind" do
    for {kind, codes} <- @refusals_md, code <- codes do
      assert {code, Refusal.kind(code)} == {code, kind}
    end
  end

  test "an account that may not use EHOS's console is refused, in EHOS's words, at any status" do
    message = "Your account opens its applications, not EHOS itself."
    body = %{"error" => "no_console", "message" => message}

    assert Refusal.kind("no_console") == :refused

    assert Refusal.ehos(%{status: 400, body: body}, "EHOS") ==
             {:error, :refused, message, %{"code" => "no_console"}}
  end
end
