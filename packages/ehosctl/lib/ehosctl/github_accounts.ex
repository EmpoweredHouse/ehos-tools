defmodule Ehosctl.GitHubAccounts do
  @moduledoc """
  GitHub accounts linked to people, so that a GitHub Actions job deploys on behalf of the person
  whose push started it (eh-os
  [`docs/deployment-identity-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/deployment-identity-api.md#github-accounts)).
  A person links their own account by signing in with GitHub, through the installation's GitHub
  App, and no one confirms it (eh-os D-222):

    * `ehosctl github link | list | remove`: a person's own accounts. `link` starts an attempt
      at EHOS, opens the console's page for it in the browser, which sends the browser to GitHub,
      and reads the attempt's outcome until EHOS knows it or the attempt expires.
    * `ehosctl people github list | remove`: a people manager's view of every link.

  EHOS decides and records each call. A refusal is printed in the words of eh-os's
  `docs/refusals.md`, "Linking a GitHub account": an attempt's outcome carries its code alone.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Api
  alias Ehosctl.Config
  alias Ehosctl.Failure
  alias Ehosctl.Output
  alias Ehosctl.Pages
  alias Ehosctl.Refusal

  require Ehosctl.Api

  @look "ehosctl github list"
  @look_all "ehosctl people github list"
  @again "ehosctl github link"

  @linked "EHOS linked your GitHub account."
  @on_behalf "A GitHub Actions job that it starts deploys on your behalf."
  # How often the attempt is read, and how long past its `expires_at`: EHOS gives an attempt
  # that GitHub answers late its outcome then, so a last read after the expiry can still see it.
  @poll_ms 3_000
  @grace_ms 30_000
  # The wait EHOS's expires_at gives, read on this computer's clock, kept within these bounds, so
  # a clock that is off waits neither for ever nor not at all. EHOS gives an attempt 10 minutes.
  @min_wait_ms 60_000
  @max_wait_ms 15 * 60_000

  # The console's advice when GitHub may still hold the person's authorization (refusals.md).
  @revoke "GitHub may still hold your authorization of the GitHub App of this installation. " <>
            "Revoke it on GitHub, under Settings, Applications, Authorized GitHub Apps."

  @impl Ehosctl.Command
  def name, do: :github

  @impl Ehosctl.Command
  def plane, do: :governed

  @impl Ehosctl.Command
  def group, do: :access

  @impl Ehosctl.Command
  def summary, do: "Link, list and remove your GitHub accounts."

  @impl Ehosctl.Command
  def spec do
    [
      about:
        "Link, list and remove your GitHub accounts. A GitHub Actions job that your linked " <>
          "account starts deploys on your behalf.",
      subcommands: [
        link: [
          name: "link",
          about:
            "Link your GitHub account: ehosctl opens the console in the browser, and you sign " <>
              "in with GitHub there. Nobody confirms the link.",
          flags: Output.json_flag()
        ],
        list: [
          name: "list",
          about: "List your GitHub accounts.",
          flags: Output.json_flag()
        ],
        remove: [
          name: "remove",
          about: "Remove one of your GitHub accounts. EHOS refuses the next run of the account.",
          args: [account: account_arg()],
          flags: Output.json_flag()
        ]
      ]
    ]
  end

  @doc "`people github`, for `Ehosctl.People`'s declaration."
  @spec people_spec() :: keyword()
  def people_spec do
    [
      github: [
        name: "github",
        about: "List and remove the GitHub accounts that people linked.",
        subcommands: [
          list: [
            name: "list",
            about: "List the GitHub accounts that people linked, the newest first.",
            flags: Output.json_flag()
          ],
          remove: [
            name: "remove",
            about: "Remove the GitHub account of a person. EHOS refuses the next run of it.",
            args: [account: account_arg()],
            flags: Output.json_flag()
          ]
        ]
      ]
    ]
  end

  defp account_arg,
    do: [
      value_name: "ACCOUNT",
      required: true,
      help: "The id of the account, as `list` shows it."
    ]

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([:list], _parsed, opts) do
    with {:ok, accounts} <- accounts(opts, "/api/v1/me/github-accounts") do
      {:ok, %{text: mine_text(accounts, opts), json: %{accounts: accounts}}}
    end
  end

  def call([:link], parsed, opts) do
    json? = parsed.flags[:json] == true

    with {:ok, attempt, url} <- start(opts),
         :ok <- browse(url, json?),
         {:ok, ended} <- awaited(attempt, opts) do
      linked(ended, opts)
    end
  end

  def call([:remove], parsed, opts),
    do: remove("/api/v1/me/github-accounts/", parsed.args.account, @look, opts)

  @doc "Runs `people github …`, for `Ehosctl.People`."
  @spec people([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def people([:list], _parsed, opts) do
    with {:ok, accounts} <- accounts(opts, "/api/v1/github-accounts") do
      {:ok, %{text: all_text(accounts, opts), json: %{accounts: accounts}}}
    end
  end

  def people([:remove], parsed, opts),
    do: remove("/api/v1/github-accounts/", parsed.args.account, @look_all, opts)

  # The attempt EHOS started, and the console's page that takes it in the browser. Nothing was
  # linked yet, so a start that went unanswered is said as a failure to start again.
  defp start(opts) do
    installation = Keyword.fetch!(opts, :installation)

    case Api.answer(installation, :post, "/api/v1/me/github-accounts/attempts", nil, opts) do
      {:ok, %{status: 201, body: %{"attempt" => attempt, "url" => url}}} ->
        if attempt?(attempt) and attempt["outcome"] == "waiting" and page?(url, installation),
          do: {:ok, only_attempt(attempt), url},
          else: Api.unexpected(installation)

      {:ok, answer} ->
        Api.refusal(answer, installation)

      {:error, kind, message, :sent} ->
        {:error, kind, message}

      error ->
        error
    end
  end

  # The browser is sent only to the installation's own console.
  defp page?(url, {_name, %{"url" => base}}) when is_binary(url),
    do:
      String.starts_with?(url, String.trim_trailing(base, "/") <> "/") and Output.printable?(url)

  defp page?(_url, _installation), do: false

  # The address on a line of its own, to copy when no browser opens, under --json too: a person
  # reads it there. The steps are left out under --json, as `login` leaves them out.
  defp browse(url, json?) do
    if not json?, do: Output.progress("Opening the console in the browser to link your account")

    Output.aside(
      Output.lines([
        "  If the browser does not open, go to this address:",
        "",
        "    " <> url
      ])
    )

    if not json?, do: Output.progress("Waiting for you to sign in with GitHub in the browser")

    Ehosctl.Browser.current().open(url, [])
  end

  defp awaited(attempt, opts) do
    clock = Ehosctl.Clock.current()
    {:ok, expires_at, _offset} = DateTime.from_iso8601(attempt["expires_at"])
    wait = DateTime.diff(expires_at, clock.now(), :millisecond)
    wait = wait |> max(@min_wait_ms) |> min(@max_wait_ms)
    poll(attempt, clock.monotonic() + wait + @grace_ms, opts)
  end

  defp poll(attempt, deadline, opts) do
    clock = Ehosctl.Clock.current()

    if clock.monotonic() > deadline do
      {:error, :failed,
       Failure.new("You did not finish the link in the browser in time.",
         to_do: [offered(@again, opts)]
       )}
    else
      clock.sleep(@poll_ms)
      read_attempt(attempt, deadline, opts)
    end
  end

  defp read_attempt(attempt, deadline, opts) do
    installation = Keyword.fetch!(opts, :installation)
    path = "/api/v1/me/github-accounts/attempts/" <> Api.segment(attempt["id"])

    case Api.read(installation, path, opts) do
      {:ok, %{"attempt" => %{"outcome" => "waiting"} = read}} ->
        if same_attempt?(read, attempt),
          do: poll(attempt, deadline, opts),
          else: Api.unexpected(installation)

      {:ok, %{"attempt" => read}} ->
        if same_attempt?(read, attempt),
          do: {:ok, only_attempt(read)},
          else: Api.unexpected(installation)

      {:ok, _body} ->
        Api.unexpected(installation)

      error ->
        error
    end
  end

  defp same_attempt?(read, attempt), do: attempt?(read) and read["id"] == attempt["id"]

  # Linked: the person's accounts, since the attempt does not name the one linked. A link the
  # person already had keeps its time, so the account is not picked out of the list.
  defp linked(%{"outcome" => "linked"} = attempt, opts) do
    linked_with(attempt, accounts(opts, "/api/v1/me/github-accounts"), opts)
  end

  defp linked(%{"outcome" => outcome} = attempt, _opts) do
    message =
      case outcome_sentence(outcome) do
        nil -> "EHOS did not link a GitHub account (#{Refusal.shown(outcome)})."
        sentence -> sentence
      end

    message = if attempt["revoke_failed"], do: message <> "\n" <> @revoke, else: message
    {:error, Refusal.kind(outcome) || :failed, message, %{"code" => outcome}}
  end

  defp outcome_sentence(outcome) when is_binary(outcome), do: Refusal.sentence(outcome)

  defp linked_with(attempt, {:ok, accounts}, opts),
    do:
      {:ok,
       %{
         text: Output.lines([linked_outcome(), "", mine_text(accounts, opts)]),
         json: %{attempt: attempt, accounts: accounts},
         warnings: revoke_warning(attempt)
       }}

  # The link is made: a failed read of the list after it does not undo it.
  defp linked_with(attempt, {:error, kind, message, _data}, opts),
    do: linked_with(attempt, {:error, kind, message}, opts)

  defp linked_with(attempt, {:error, _kind, message}, opts),
    do:
      {:ok,
       %{
         text:
           Output.lines([
             linked_outcome(),
             Output.next([offered(@look, opts)], "List your GitHub accounts again.")
           ]),
         json: %{attempt: attempt, accounts: nil},
         warnings:
           revoke_warning(attempt) ++
             [{"ehosctl could not list your GitHub accounts.", Failure.sentence(message)}]
       }}

  defp linked_outcome, do: Output.outcome(:done, @linked, @on_behalf)

  defp revoke_warning(%{"revoke_failed" => true}),
    do: [{"GitHub may still hold your authorization.", @revoke}]

  defp revoke_warning(_attempt), do: []

  defp remove(prefix, id, look, opts) do
    with :ok <- an_id(id, look, opts) do
      Api.write(
        opts,
        {:delete, prefix <> Api.segment(id), nil},
        [
          status: 200,
          key: "account",
          valid?: &(account?(&1) and same_id?(&1["id"], id)),
          only: &only_account/1,
          look: look
        ],
        fn account ->
          Output.outcome(
            :done,
            "Removed #{Refusal.shown(account["login"])}.",
            "EHOS refuses the next run of the account."
          )
        end
      )
    end
  end

  # Every page: EHOS gives a person's own accounts 50 a page, each naming the next in its `Link`
  # header (`Ehosctl.Pages`). A list in one answer, as a people manager's, is its only page.
  defp accounts(opts, path) do
    installation = Keyword.fetch!(opts, :installation)
    spec = [key: "accounts", valid?: &account?/1, only: &only_account/1]

    with {:ok, accounts, _more?} <- Pages.read(installation, path, spec, nil, opts),
         do: {:ok, accounts}
  end

  defp an_id(id, look, opts) when Api.is_nameless(id),
    do:
      {:error, :invalid,
       Failure.new("#{Refusal.shown(id)} is not the id of an account.",
         advice: "See the ids:",
         to_do: [offered(look, opts)]
       )}

  defp an_id(_id, _look, _opts), do: :ok

  # EHOS's ids are UUIDs, read in either case and answered in lower case.
  defp same_id?(given, id) when is_binary(given) and is_binary(id),
    do: String.downcase(given) == String.downcase(id)

  defp same_id?(_given, _id), do: false

  @account ~w(id person_id github_id login linked_at proof removed_at)
  @attempt ~w(id outcome revoke_failed expires_at)

  defp account?(%{"id" => id, "login" => login, "proof" => proof} = account)
       when is_binary(id) and is_binary(login) and is_binary(proof),
       do:
         is_integer(account["github_id"]) and is_binary(account["person_id"]) and
           is_binary(account["linked_at"]) and nil_or_text?(account["removed_at"])

  defp account?(_account), do: false

  defp attempt?(%{"id" => id, "outcome" => outcome, "expires_at" => expires_at} = attempt)
       when is_binary(id) and is_binary(outcome) and is_binary(expires_at),
       do:
         is_boolean(attempt["revoke_failed"]) and
           match?({:ok, _at, _offset}, DateTime.from_iso8601(expires_at))

  defp attempt?(_attempt), do: false

  defp only_account(account), do: Map.take(account, @account)
  defp only_attempt(attempt), do: Map.take(attempt, @attempt)

  defp nil_or_text?(value), do: is_nil(value) or is_binary(value)

  # A command offered names the installation the command ran against.
  defp offered(command, opts), do: Config.command(command, Keyword.fetch!(opts, :installation))

  defp mine_text([], opts),
    do:
      Output.lines([
        Output.outcome(
          :unchanged,
          "You have no GitHub account.",
          "EHOS refuses a GitHub Actions job that an account not linked starts."
        ),
        Output.next([offered(@again, opts)])
      ])

  defp mine_text(accounts, _opts) do
    accounts
    |> Enum.map(fn account ->
      %{
        "LOGIN" => Refusal.shown(account["login"]),
        "GITHUB ID" => to_string(account["github_id"]),
        "PROOF" => proof(account["proof"]),
        "LINKED" => Output.date(account["linked_at"]),
        "ID" => Refusal.shown(account["id"])
      }
    end)
    |> Output.table(["LOGIN", "GITHUB ID", "PROOF", "LINKED", "ID"])
  end

  defp all_text([], opts),
    do:
      Output.outcome(
        :unchanged,
        "No person has a GitHub account linked.",
        Output.mentioned([
          "An account shows here after its person runs ",
          {:command, offered(@again, opts)},
          "."
        ])
      )

  defp all_text(accounts, _opts) do
    accounts
    |> Enum.map(fn account ->
      %{
        "PERSON" => Refusal.shown(account["person_id"]),
        "LOGIN" => Refusal.shown(account["login"]),
        "PROOF" => proof(account["proof"]),
        "LINKED" => Output.date(account["linked_at"]),
        "ID" => Refusal.shown(account["id"])
      }
    end)
    |> Output.table(["PERSON", "LOGIN", "PROOF", "LINKED", "ID"])
  end

  # How the link was proved: by signing in with GitHub, or by a claim from a refused run, which
  # EHOS removes once the installation's GitHub App answers for the first time.
  defp proof("github_sign_in"), do: "signed in with GitHub"
  defp proof("run_claim"), do: "claimed from a run"
  defp proof(other), do: Refusal.shown(other)
end
