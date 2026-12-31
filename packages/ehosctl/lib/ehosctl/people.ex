defmodule Ehosctl.People do
  @moduledoc """
  `ehosctl people list | show | invite | rename | disable | enable | reset-password |
  resend-invitation | sign-out | mailbox-code | remove-second-factors | allow-codes`: the
  company's people, through EHOS's API (eh-os
  [`docs/people-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/people-api.md),
  [D-80](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0080-ehos-s-api-lists-people-to-ehos-people-read-and-manages-them-for-ehos-people-manage.md)).

  Listing and showing need `ehos.people.read`; the rest `ehos.people.manage`, which implies it.
  EHOS decides and records each call, and its refusal is printed in its words. `sign-out`, which
  signs out every terminal of a person as the people page does, needs `ehos.people.manage`
  whoever is named, oneself included: a person signs their own out one by one with
  `ehosctl terminals sign-out`.

  A person is named by their id or by their email: a word with an `@` is an email, found with
  `GET /api/v1/people?q=`, among every state for a command that manages them and among the invited
  and the joined for `show`, since only a people manager may list the disabled.

  `invite` says whether the sign-in link was mailed, and never prints one: the API never gives
  one (D-80), and whatever else an answer holds is left out. `reset-password` has EHOS mail the
  person a link that sets a new password (eh-os D-163), or a new invitation link to a person
  who has not joined, which ends none of their links; no command sets a password or prints a
  link.

  `invite` of a person an application invited asks first (eh-os D-207): EHOS refuses it as
  `confirmation_required` and says what the invitation changes, ehosctl prints that and asks, and
  invites with `"confirm": true` on a yes, or at once with `--yes`. `resend-invitation` has EHOS
  mail such a person the invitation link of their application again, which binds nothing.

  `mailbox-code` gives a person a code that stands in for their mailbox once, for the purpose
  `--for` names (eh-os D-257): a change of their email address when they lost the old mailbox,
  or, where EHOS sends no mail, a new password and the first second factor. It is the one command
  that prints a secret: the people manager tells it to the person, and EHOS shows it only in that
  answer.

  After a lost phone (eh-os D-257), `remove-second-factors` removes every second factor of a
  person: EHOS signs them out everywhere, and they set a new password before they sign in again.
  `allow-codes` lets a person enter the codes of their second factor again, after too many wrong
  codes. `show` and `list` say whether a person has a second factor, where EHOS says it.

  `ehosctl people agreements | agree | withdraw`: the applications that may read the people, in
  each environment, as the people page agrees (`Ehosctl.Agreements`).

  `ehosctl people github list | remove`: the GitHub accounts people linked by signing in with
  GitHub (`Ehosctl.GitHubAccounts`, eh-os D-222).
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Agreements
  alias Ehosctl.Api
  alias Ehosctl.Config
  alias Ehosctl.Failure
  alias Ehosctl.GitHubAccounts
  alias Ehosctl.Output
  alias Ehosctl.Pages
  alias Ehosctl.Refusal
  alias Ehosctl.Terminal
  alias EhosPlatform.Shell

  require Ehosctl.Api

  # The largest page EHOS gives; `Ehosctl.Pages` bounds how many are read for one list.
  @page 500

  @impl Ehosctl.Command
  def name, do: :people

  @impl Ehosctl.Command
  def plane, do: :governed

  @impl Ehosctl.Command
  def group, do: :access

  @impl Ehosctl.Command
  def summary, do: "Invite, rename, disable and enable people."

  @impl Ehosctl.Command
  def spec do
    person = [
      value_name: "PERSON",
      required: true,
      help: "The id or the email of the person."
    ]

    [
      about:
        "Manage the people of the company: list, invite, rename, disable and enable them. " <>
          "Also reset their passwords, send their invitations again, give them codes in " <>
          "place of a lost mailbox, reset their two-factor authentication (2FA) after a lost " <>
          "phone, " <>
          "sign out their terminals, agree to applications that read them, and remove " <>
          "their GitHub accounts.",
      subcommands:
        [
          list: [
            name: "list",
            about: "List the people, in the order of their email.",
            options: [
              state: [
                long: "--state",
                value_name: "STATES",
                help:
                  "The states to show, separated by commas: invited, joined, disabled. The " <>
                    "default is invited,joined. To show disabled people, you need " <>
                    "ehos.people.manage."
              ],
              q: [
                long: "--q",
                value_name: "PREFIX",
                help:
                  "Show only the people whose name or email starts with this text. The case " <>
                    "of the letters does not matter."
              ],
              limit: [
                long: "--limit",
                value_name: "N",
                parser: :integer,
                help: "Show at most this number of people. The default is all people."
              ]
            ],
            flags: Output.json_flag()
          ],
          show: [
            name: "show",
            about: "Show one person.",
            args: [person: person],
            flags: Output.json_flag()
          ],
          invite: [
            name: "invite",
            about:
              "Invite a person. ehosctl says if EHOS mailed a sign-in link to the person. " <>
                "ehosctl never shows the link.",
            args: [email: [value_name: "EMAIL", required: true, help: "The email of the person."]],
            options: [
              name: [
                long: "--name",
                value_name: "NAME",
                help: "The name of the person. The person can change it later."
              ]
            ],
            flags:
              [
                yes: [
                  long: "--yes",
                  help:
                    "Invite without a question when an application invited the person. The " <>
                      "person can then open the console, and the link from the application " <>
                      "stops working."
                ]
              ] ++ Output.json_flag()
          ],
          rename: [
            name: "rename",
            about: "Change the name of a person. An empty name removes the name.",
            args: [
              person: person,
              name: [
                value_name: "NAME",
                required: true,
                help: "The new name, or \"\" to remove the name."
              ]
            ],
            flags: Output.json_flag()
          ],
          disable: [
            name: "disable",
            about:
              "Disable a person. Their sign-in ends now, and their credentials stop working " <>
                "within 10 minutes.",
            args: [person: person],
            flags: Output.json_flag()
          ],
          enable: [
            name: "enable",
            about: "Enable a disabled person again.",
            args: [person: person],
            flags: Output.json_flag()
          ],
          "reset-password": [
            name: "reset-password",
            about:
              "Send a person a link that sets a new password. EHOS mails it to the person only. " <>
                "Their password works until they set a new one. A person who has not joined " <>
                "gets a new invitation link. Their earlier link works until it expires.",
            args: [person: person],
            flags: Output.json_flag()
          ],
          "resend-invitation": [
            name: "resend-invitation",
            about:
              "Send the invitation of an application to a person again. EHOS mails a new link " <>
                "to the same application. The roles of the person do not change.",
            args: [person: person],
            flags: Output.json_flag()
          ],
          "sign-out": [
            name: "sign-out",
            about:
              "Sign out all terminals of a person. The person stays enabled. Their commands " <>
                "stop within 10 minutes.",
            args: [person: person],
            flags: Output.json_flag()
          ],
          "mailbox-code": [
            name: "mailbox-code",
            about:
              "Give a person a code in place of their mailbox. Tell the code to the person " <>
                "yourself. It works within 1 hour.",
            args: [person: person],
            options: [
              for: [
                long: "--for",
                value_name: "PURPOSE",
                required: true,
                help:
                  "What the code is for. email-change: the person confirms a change of their " <>
                    "email address without their present mailbox. second-factor: where EHOS " <>
                    "sends no mail, the person sets a new password after a reset of their " <>
                    "2FA, and sets up 2FA again."
              ]
            ],
            flags: Output.json_flag()
          ],
          "remove-second-factors": [
            name: "remove-second-factors",
            about:
              "Reset the two-factor authentication (2FA) of a person, after a lost phone: remove " <>
                "their passkeys, authenticator apps and recovery codes. EHOS signs them out " <>
                "everywhere. They set a new password before they sign in again. You cannot " <>
                "undo it.",
            args: [person: person],
            flags: Output.json_flag()
          ],
          "allow-codes": [
            name: "allow-codes",
            about:
              "Let a person enter their 2FA codes again, after too many wrong codes. Their " <>
                "passkeys and authenticator apps stay.",
            args: [person: person],
            flags: Output.json_flag()
          ]
        ] ++ Agreements.people_spec() ++ GitHubAccounts.people_spec()
    ]
  end

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([action], parsed, opts) when action in [:agreements, :agree, :withdraw],
    do: Agreements.people(action, parsed, opts)

  def call([:github, action], parsed, opts), do: GitHubAccounts.people([action], parsed, opts)

  def call([:list], parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)
    %{state: state, q: q, limit: limit} = parsed.options

    with :ok <- positive(limit),
         {:ok, people, more?} <- list(installation, %{state: state, q: q}, limit, opts) do
      {:ok, %{text: table(people, more?), json: %{people: people, more: more?}}}
    end
  end

  def call([:show], parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, person} <- find(installation, parsed.args.person, :read, opts) do
      {:ok, %{text: shown(person), json: %{person: person}}}
    end
  end

  def call([:invite], parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)
    at = {installation, parsed.args.email}
    yes? = parsed.flags[:yes] == true

    body =
      %{email: parsed.args.email, name: parsed.options.name, confirm: if(yes?, do: true)}
      |> Map.reject(&is_nil(elem(&1, 1)))

    with {:ok, answer} <- write(at, :post, "/api/v1/people", body, opts),
         {:ok, answer} <- confirmed(answer, at, body, opts) do
      invite_answered(answer, at)
    end
  end

  def call([:rename], parsed, opts) do
    name = parsed.args.name

    # What EHOS kept, which says whether the name was removed: a blank one is.
    manage(parsed, opts, :patch, "", %{name: name}, fn person ->
      if person["name"] in [nil, ""],
        do: Output.outcome(:done, "Removed the name of #{label(person)}."),
        else:
          Output.outcome(
            :done,
            "Renamed #{Refusal.shown(person["email"])} to #{Refusal.shown(person["name"])}."
          )
    end)
  end

  def call([:disable], parsed, opts),
    do:
      manage(parsed, opts, :post, "/disable", nil, fn person ->
        Output.outcome(
          :done,
          "Disabled #{label(person)}.",
          "Their sign-in has ended, and each credential that they hold stops working within " <>
            "10 minutes."
        )
      end)

  def call([:enable], parsed, opts),
    do:
      manage(parsed, opts, :post, "/enable", nil, &Output.outcome(:done, "Enabled #{label(&1)}."))

  # eh-os D-207: like a reset, each run mails another link and counts against a limit.
  def call([:"resend-invitation"], parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, %{"id" => id}} <- find(installation, parsed.args.person, :manage, opts) do
      installation
      |> Api.answer(
        :post,
        "/api/v1/people/" <> Api.segment(id) <> "/invitation-resend",
        nil,
        opts
      )
      |> mailed(installation, &resent/1)
    end
  end

  # eh-os D-163: the link goes to the person only, so the answer holds none. It is not `manage/6`:
  # each run mails another link and counts against the person's limit, so what it says when the
  # answer is lost or unreadable is never "run it again".
  def call([:"reset-password"], parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, %{"id" => id}} <- find(installation, parsed.args.person, :manage, opts) do
      installation
      |> Api.answer(:post, "/api/v1/people/" <> Api.segment(id) <> "/password-reset", nil, opts)
      |> mailed(installation, &reset_sent/1)
    end
  end

  def call([:"sign-out"], parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, %{"id" => id} = person} <- find(installation, parsed.args.person, :manage, opts) do
      installation
      |> Api.answer(:delete, "/api/v1/people/" <> Api.segment(id) <> "/terminals", nil, opts)
      |> signed_out(person, installation)
    end
  end

  # eh-os D-257: after a lost phone. Doing it again is refused as no_second_factor, which says it
  # was done, so an answer lost on the way is safe to look up with `people show`.
  def call([:"remove-second-factors"], parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

    manage(parsed, opts, :delete, "/second-factors", nil, fn person ->
      Output.outcome(
        :done,
        "Reset the 2FA of #{label(person)}.",
        "EHOS signed them out everywhere. They set a new password before they sign in again. " <>
          code_offer(person, installation)
      )
    end)
  end

  def call([:"allow-codes"], parsed, opts),
    do:
      manage(parsed, opts, :post, "/second-factor-count", nil, fn person ->
        Output.outcome(:done, "#{label(person)} can enter codes again.")
      end)

  # eh-os D-257: the answer holds the code, which is printed once. A new code ends the one before,
  # so running it again is safe and is what ehosctl says when an answer is lost.
  def call([:"mailbox-code"], parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, purpose} <- code_purpose(parsed.options.for),
         {:ok, %{"id" => id}} <- find(installation, parsed.args.person, :manage, opts) do
      installation
      |> Api.answer(
        :post,
        "/api/v1/people/" <> Api.segment(id) <> "/mailbox-codes",
        %{purpose: purpose},
        opts
      )
      |> code_given(installation)
    end
  end

  defp manage(parsed, opts, method, suffix, body, said) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, %{"id" => id}} <- find(installation, parsed.args.person, :manage, opts),
         do: managed({installation, id}, {method, suffix, body, said}, opts)
  end

  # The person is named by id from here: `people show EMAIL` finds no disabled person, and a
  # disable may have been done.
  defp managed({_installation, id} = at, {method, suffix, body, said}, opts) do
    with {:ok, %{status: 200, body: %{"person" => person}}} <-
           write(at, method, "/api/v1/people/" <> Api.segment(id) <> suffix, body, opts),
         true <- person?(person) || done_unread(at) do
      person = only_person(person)
      {:ok, %{text: said.(person), json: %{person: person}}}
    else
      {:ok, %{status: 200}} -> done_unread(at)
      {:ok, answer} -> unanswered_write(answer, at)
      error -> error
    end
  end

  @new_code " Run the command again for a new code: a new code ends the code before it."

  @mailed_maybe " EHOS possibly mailed the link. Ask the person before you run the command " <>
                  "again: each run mails another link, and EHOS refuses a fourth in one hour."

  # A reset's or a resend's answer: EHOS mailed a link, which the answer never holds.
  defp mailed(
         {:ok, %{status: 202, body: %{"person" => person, "delivery" => "mailed"}}},
         installation,
         said
       ) do
    if person?(person) do
      person = only_person(person)
      {:ok, %{text: said.(person), json: %{person: person, delivery: "mailed"}}}
    else
      reset_unread(installation)
    end
  end

  defp mailed({:ok, %{status: 202}}, installation, _said), do: reset_unread(installation)

  defp mailed({:ok, %{status: status} = answer}, installation, _said) when status >= 500 do
    refused = Api.refusal(answer, installation)
    if Api.coded?(answer.body), do: refused, else: Refusal.added(refused, @mailed_maybe)
  end

  defp mailed({:ok, answer}, installation, _said), do: Api.refusal(answer, installation)

  defp mailed({:error, kind, message, :sent}, _installation, _said),
    do: {:error, kind, Failure.added(message, @mailed_maybe)}

  defp mailed(error, _installation, _said), do: error

  defp resent(person),
    do:
      Output.outcome(
        :done,
        "EHOS sent #{label(person)} the invitation link of their application again."
      )

  # eh-os D-207: EHOS says what inviting a person an application invited changes; ehosctl prints
  # it, asks, and invites again with "confirm": true on a yes. A request with --yes confirmed
  # already, so EHOS does not ask it.
  defp confirmed(
         %{status: 422, body: %{"error" => "confirmation_required", "message" => warning}},
         at,
         body,
         opts
       )
       when is_binary(warning) and not is_map_key(body, :confirm) do
    warning = Refusal.shown(warning)
    if Terminal.can_ask?(), do: Output.before_question(Output.warning(warning))

    case Terminal.confirm_at_terminal("Invite them into the installation?") do
      true ->
        write(at, :post, "/api/v1/people", Map.put(body, :confirm, true), opts)

      false ->
        {:error, :invalid, "You did not confirm, so EHOS did not invite them."}

      nil ->
        {:error, :invalid,
         warning <>
           " ehosctl asks before it invites them, and nobody can answer here. Answer on a " <>
           "terminal, or give --yes."}
    end
  end

  defp confirmed(answer, _at, _body, _opts), do: {:ok, answer}

  defp invite_answered(%{status: 201, body: %{"person" => person, "delivery" => delivery}}, at)
       when delivery in ["mailed", "none"] do
    if person?(person) do
      person = only_person(person)
      {:ok, %{text: invited(person, delivery), json: %{person: person, delivery: delivery}}}
    else
      done_unread(at)
    end
  end

  defp invite_answered(%{status: 201}, at), do: done_unread(at)
  defp invite_answered(answer, at), do: unanswered_write(answer, at)

  @purposes %{"email-change" => "email_change", "second-factor" => "second_factor"}

  defp code_purpose(given) do
    case Map.fetch(@purposes, given) do
      {:ok, purpose} -> {:ok, purpose}
      :error -> {:error, :invalid, "--for must be #{Enum.join(Map.keys(@purposes), " or ")}."}
    end
  end

  defp code_given(
         {:ok,
          %{
            status: 201,
            body: %{"person" => person, "purpose" => purpose, "code" => code} = body
          }},
         installation
       )
       when is_binary(code) and is_binary(purpose) do
    with true <- person?(person),
         expires_at when is_binary(expires_at) <- body["expires_at"] do
      person = only_person(person)

      {:ok,
       %{
         text:
           Output.lines([
             Output.outcome(:done, "EHOS made a code for #{label(person)}."),
             Output.values([
               {"Code", Refusal.shown(code)},
               {"Works until", Output.date(expires_at)}
             ]),
             "",
             "Tell the code to them yourself, for example by telephone. EHOS does not show it " <>
               "again.",
             code_use(purpose)
           ]),
         json: %{person: person, purpose: purpose, code: code, expires_at: expires_at}
       }}
    else
      _unread -> code_unread(installation)
    end
  end

  defp code_given({:ok, %{status: 201}}, installation), do: code_unread(installation)
  defp code_given({:ok, answer}, installation), do: Api.refusal(answer, installation)

  # The request was sent, and EHOS may have given a code that nobody read.
  defp code_given({:error, kind, message, :sent}, _installation),
    do: {:error, kind, Failure.added(message, @new_code)}

  defp code_given(error, _installation), do: error

  defp code_use("second_factor"),
    do:
      "With it, they set a new password after their old one, if EHOS asks for one, and " <>
        "set up 2FA, in place of the link that EHOS would mail."

  defp code_use(_email_change),
    do:
      "It works one time. With it, they confirm a change of their email address without " <>
        "their present mailbox."

  defp code_unread(installation) do
    {:error, kind, message} = Api.unexpected(installation)

    {:error, kind, Failure.added(message, @new_code)}
  end

  # Someone who has not joined is mailed an invitation link instead (eh-os D-163).
  defp reset_sent(%{"state" => "invited"} = person),
    do:
      Output.outcome(
        :done,
        "EHOS sent #{label(person)} a new invitation link.",
        "They have not joined yet."
      )

  defp reset_sent(person),
    do:
      Output.outcome(
        :done,
        "EHOS sent #{label(person)} a link that sets a new password.",
        "Their password works until they set a new one."
      )

  # EHOS said that it mailed the link, with something ehosctl cannot read.
  defp reset_unread(installation) do
    {:error, kind, message} = Api.unexpected(installation)

    {:error, kind,
     Failure.added(
       message,
       " EHOS said that it mailed the link. Do not run the command again: each run mails " <>
         "another link."
     )}
  end

  # Nothing shows another person's terminals, but signing them out again changes nothing more.
  @again " EHOS possibly signed out the terminals. You can run the command again safely."

  # EHOS answers how many sign-ins it ended, which may be none.
  defp signed_out({:ok, %{status: 200, body: %{"signed_out" => count}}}, person, _installation)
       when is_integer(count) and count >= 0,
       do: {:ok, %{text: every_terminal(person, count), json: %{signed_out: count}}}

  defp signed_out({:ok, %{status: status}}, _person, installation) when status in 200..299 do
    {:error, kind, message} = Api.unexpected(installation)
    {:error, kind, Failure.added(message, " EHOS said that it signed out the terminals.")}
  end

  defp signed_out({:ok, %{status: status} = answer}, _person, installation) when status >= 500 do
    refused = Api.refusal(answer, installation)
    if Api.coded?(answer.body), do: refused, else: Refusal.added(refused, @again)
  end

  defp signed_out({:ok, answer}, _person, installation), do: Api.refusal(answer, installation)

  defp signed_out({:error, kind, message, :sent}, _person, _installation),
    do: {:error, kind, Failure.added(message, @again)}

  defp signed_out(error, _person, _installation), do: error

  # The console's words, and how many there were.
  defp every_terminal(person, count) do
    done = "Signed out all terminals of #{named(person)}."

    case count do
      0 ->
        Output.outcome(:unchanged, "No terminal of #{named(person)} was signed in.")

      1 ->
        Output.outcome(
          :done,
          done,
          "1 terminal was signed in. Its commands stop within 10 minutes."
        )

      n ->
        Output.outcome(
          :done,
          done,
          "#{n} terminals were signed in. Their commands stop within 10 minutes."
        )
    end
  end

  # A person named by id is not looked up, so they are named by it.
  defp named(%{"email" => email} = person) when is_binary(email), do: label(person)
  defp named(%{"id" => id}), do: "the person #{Refusal.shown(id)}"

  # What a write that may have been done says to do: look at the person, as they were named.
  # Where EHOS sends no mail, the person needs a code for the new password and their first phone.
  defp code_offer(person, installation) do
    command =
      Config.command(
        "ehosctl people mailbox-code #{Shell.word(person["id"])} --for second-factor",
        installation
      )

    Output.mentioned(
      ["Where EHOS sends no mail, give them a code: ", {:command, command}, "."],
      "Where EHOS sends no mail, give them a code to set up 2FA."
    )
  end

  defp look(
         message,
         {installation, who},
         {said, advice} \\ {" EHOS possibly made the change.", "See whether it did:"}
       ),
       do:
         message
         |> Failure.added(said)
         |> Failure.with_to_do(advice, [
           Config.command("ehosctl people show #{Shell.word(who)}", installation)
         ])

  # A 5xx with no code of EHOS's own, a gateway's, may have come after the write was done.
  defp unanswered_write(%{status: status} = answer, {installation, _who} = at)
       when status >= 500 do
    refused = Api.refusal(answer, installation)

    if Api.coded?(answer.body),
      do: refused,
      else: Refusal.updated(refused, &look(&1, at))
  end

  defp unanswered_write(answer, {installation, _who}), do: Api.refusal(answer, installation)

  # A write EHOS answered as done, with something ehosctl cannot read.
  defp done_unread({installation, _who} = at) do
    {:error, kind, message} = Api.unexpected(installation)

    {:error, kind, look(message, at, {" EHOS said that it made the change.", "See the change:"})}
  end

  # Only what people-api.md says a person is: whatever else an answer holds, a sign-in link
  # among it, is never printed (D-80).
  # eh-os D-257: `second_factor` from an EHOS that says it, never what the factor is.
  defp only_person(%{"second_factor" => factor} = person) when is_boolean(factor),
    do: Map.take(person, ~w(id email name state second_factor))

  defp only_person(person), do: Map.take(person, ~w(id email name state))

  # A write that went unanswered may have been done; doing it again is harmless, as each of them
  # leaves the person as asked, so the person is told to look.
  defp write({installation, _who} = at, method, path, body, opts) do
    case Api.answer(installation, method, path, body, opts) do
      {:error, kind, message, :sent} ->
        {:error, kind, look(message, at)}

      result ->
        result
    end
  end

  @doc """
  The people `filter` (`:state`, `:q`) matches, at most `limit` of them (`nil` for every one),
  following each page's `Link: rel="next"` (`Ehosctl.Pages`), and whether more match.
  """
  @spec list({String.t(), map()}, map(), pos_integer() | nil, keyword()) ::
          {:ok, [map()], boolean()} | Refusal.error()
  def list(installation, filter, limit, opts) do
    query =
      [state: filter[:state], q: filter[:q], limit: min(limit || @page, @page)]
      |> Enum.reject(&is_nil(elem(&1, 1)))
      |> URI.encode_query()

    Pages.read(
      installation,
      "/api/v1/people?" <> query,
      [key: "people", valid?: &person?/1, only: &only_person/1],
      limit,
      opts
    )
  end

  defp read(installation, path, opts) do
    case Api.answer(installation, :get, path, nil, opts) do
      {:error, kind, message, :sent} -> {:error, kind, message}
      result -> result
    end
  end

  # A person named by id is that id, read for `show`; by email, found among those `show` may list,
  # or, for a command that manages them, among every state.
  defp find(installation, word, need, opts) do
    cond do
      String.contains?(word, "@") ->
        by_email(installation, word, need, opts)

      Api.is_nameless(word) ->
        {:error, :invalid,
         "#{Refusal.shown(word)} is not an id. Give the id or the email of the person."}

      need == :manage ->
        {:ok, %{"id" => word}}

      true ->
        with {:ok, answer} <- read(installation, "/api/v1/people/" <> Api.segment(word), opts) do
          person_read(answer, installation)
        end
    end
  end

  defp by_email(installation, word, need, opts) do
    states = if need == :manage, do: "invited,joined,disabled", else: "invited,joined"
    email = String.downcase(word)

    with {:ok, people, _more?} <- list(installation, %{state: states, q: word}, nil, opts) do
      case Enum.find(people, &(String.downcase(&1["email"]) == email)) do
        nil -> {:error, :failed, nobody(word, need, installation)}
        person -> {:ok, person}
      end
    end
  end

  defp person_read(%{status: 200, body: %{"person" => person}}, installation) do
    if person?(person),
      do: {:ok, only_person(person)},
      else: Api.unexpected(installation)
  end

  defp person_read(answer, installation), do: Api.refusal(answer, installation)

  defp nobody(email, :manage, installation),
    do:
      Failure.new("No person has the email #{Refusal.shown(email)}.",
        advice: "Check the email. To see the people, run:",
        to_do: [
          Config.command("ehosctl people list --state invited,joined,disabled", installation)
        ]
      )

  defp nobody(email, :read, installation),
    do:
      Failure.new(
        "No invited or joined person has the email #{Refusal.shown(email)}. To show a " <>
          "disabled person, give their id.",
        advice: "To see the ids, run:",
        to_do: [Config.command("ehosctl people list --state disabled", installation)]
      )

  defp positive(nil), do: :ok
  defp positive(limit) when limit > 0, do: :ok
  defp positive(_limit), do: {:error, :invalid, "--limit must be a whole number of 1 or more."}

  defp person?(%{"id" => id, "email" => email, "state" => state} = person),
    do:
      is_binary(id) and not Api.is_nameless(id) and is_binary(email) and is_binary(state) and
        (is_nil(person["name"]) or is_binary(person["name"]))

  defp person?(_person), do: false

  defp invited(person, "mailed"),
    do: Output.outcome(:done, "Invited #{label(person)}.", "EHOS mailed a sign-in link to them.")

  defp invited(person, "none"),
    do:
      Output.outcome(
        :warning,
        "Invited #{label(person)}.",
        "This installation does not send mail, so EHOS sent no sign-in link. To give them a " <>
          "link, a people manager invites them again in the console."
      )

  defp label(%{"name" => name, "email" => email}) when is_binary(name) and name != "",
    do: "#{Refusal.shown(name)} <#{Refusal.shown(email)}>"

  defp label(person), do: Refusal.shown(person["email"])

  defp shown(person),
    do:
      Output.fields([
        [
          {"Email", Refusal.shown(person["email"])},
          {"Name", Refusal.named(person["name"])},
          {"State", Refusal.shown(person["state"])}
        ] ++
          second_factor_field(person) ++
          [{"Id", Refusal.shown(person["id"])}]
      ])

  defp second_factor_field(%{"second_factor" => true}), do: [{"2FA", "yes"}]
  defp second_factor_field(%{"second_factor" => false}), do: [{"2FA", "no"}]
  defp second_factor_field(_older), do: []

  @columns ["EMAIL", "NAME", "STATE", "ID"]
  @columns_with_factor ["EMAIL", "NAME", "STATE", "2FA", "ID"]

  # eh-os D-257: the column only from an EHOS that says whether a person has a second factor.
  defp columns(people),
    do:
      if(Enum.any?(people, &is_map_key(&1, "second_factor")),
        do: @columns_with_factor,
        else: @columns
      )

  defp factor_cell(true), do: "yes"
  defp factor_cell(false), do: "no"
  defp factor_cell(nil), do: Output.none()

  defp table([], _more?),
    do:
      Output.outcome(
        :unchanged,
        "No people match.",
        "A person shows here after a people manager invites them. Change --state or --q to " <>
          "see other people."
      )

  defp table(people, more?) do
    columns = columns(people)

    rows =
      people
      |> Enum.map(fn person ->
        %{
          "EMAIL" => Refusal.shown(person["email"]),
          "NAME" => Refusal.named(person["name"]),
          "STATE" => Refusal.shown(person["state"]),
          "2FA" => factor_cell(person["second_factor"]),
          "ID" => Refusal.shown(person["id"])
        }
        |> Map.take(columns)
      end)
      |> Output.table(columns)

    if more?, do: rows <> "\nMore people match. Give a higher --limit to see them.", else: rows
  end
end
