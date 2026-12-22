defmodule Ehosctl.AssistantClients do
  @moduledoc """
  `ehosctl assistant-clients`, `assistant-clients add` and `assistant-clients remove`: the AI
  assistants' clients that people may sign in to EHOS from, each named by the URL of its Client ID
  Metadata Document, through EHOS's API (eh-os
  [`docs/installation-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/installation-api.md),
  D-214), as the console's page does. Each call needs `ehos.assistant_client.manage` at the whole
  platform; EHOS decides and records it, and its refusal is printed in its words.

  `add` takes the name of an AI assistant that EHOS knows (eh-os D-219), or a URL. EHOS keeps
  the catalogue of known assistants and says it with the list: `ehosctl` sends a name as it was
  typed, and EHOS decides on it. The help names the assistants EHOS knew when it was written;
  the list prints the ones the installation knows and has not listed.

  `remove` names a client by its URL: `ehosctl` reads the list, finds the client of that URL, asks
  before it removes it, and removes it by its id. The id names that client alone: one removed
  and listed again meanwhile has another, and EHOS answers 404. `--json` prints EHOS's answer, kept to the five
  fields read.

  A list of known assistants that `ehosctl` cannot read leaves the listed clients to show, with a
  warning, which `--json` keeps under `warnings`.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Api
  alias Ehosctl.Config
  alias Ehosctl.Failure
  alias Ehosctl.Output
  alias Ehosctl.Refusal
  alias Ehosctl.Terminal

  require Ehosctl.Api

  @path "/api/v1/assistant-clients"
  @look "ehosctl assistant-clients"
  @fields ~w(id url on_computer listed_by listed_at)
  @known_fields ~w(name title url on_computer host_named listed)
  @names "claude (claude.ai), claude-code (Claude Code) or chatgpt (ChatGPT)"

  @impl Ehosctl.Command
  def name, do: :"assistant-clients"

  @impl Ehosctl.Command
  def plane, do: :governed

  @impl Ehosctl.Command
  def group, do: :access

  @impl Ehosctl.Command
  def summary, do: "List, add and remove AI assistant clients."

  @impl Ehosctl.Command
  def runs_bare?, do: true

  @impl Ehosctl.Command
  def spec do
    url = [
      value_name: "URL",
      required: true,
      help:
        "The URL of the client's metadata document, such as " <>
          "https://claude.ai/oauth/mcp-oauth-client-metadata."
    ]

    [
      about:
        "List the AI assistant clients that people may sign in to EHOS from. An AI assistant " <>
          "sends what it reads in an application to its provider.",
      flags: Output.json_flag(),
      subcommands: [
        add: [
          name: "add",
          about:
            "List an AI assistant client by its name, if EHOS knows the AI assistant, or by " <>
              "the URL of its metadata document. The installation must name the host of the URL.",
          args: [
            client: [
              value_name: "NAME_OR_URL",
              required: true,
              help:
                "The name of an AI assistant that EHOS knows: #{@names}. Or the URL of a " <>
                  "client's metadata document, which starts with https://."
            ]
          ],
          flags:
            [
              on_computer: [
                long: "--on-computer",
                help:
                  "The client is a program on the person's computer, such as Claude Code. Any " <>
                    "program on that computer can use the same URL. Give it only with a URL: " <>
                    "for a name, EHOS decides the kind."
              ]
            ] ++ Output.json_flag()
        ],
        remove: [
          name: "remove",
          about:
            "Remove an AI assistant client. People can no longer sign in from it, and EHOS " <>
              "ends each sign-in from it within 10 minutes.",
          args: [url: url],
          flags: [yes: [long: "--yes", help: "Remove without a question."]] ++ Output.json_flag()
        ]
      ]
    ]
  end

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], _parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, clients, known} <- listed(opts) do
      {known, warnings} = readable(known, installation)

      {:ok,
       %{
         text: Output.lines([table(clients) | not_listed(known, installation)]),
         json:
           %{assistant_clients: clients}
           |> maybe_put(:known_assistants, known)
           |> maybe_warnings(warnings),
         warnings: warnings
       }}
    end
  end

  # A URL has a scheme; anything else is a name, which EHOS reads against its catalogue. A URL
  # that is not https:// is still sent as a URL, so that EHOS's refusal names the URL.
  def call([:add], %{args: %{client: client}} = parsed, opts) do
    if String.contains?(client, "://"),
      do: add_url(client, parsed.flags.on_computer == true, opts),
      else: add_known(client, parsed.flags.on_computer == true, opts)
  end

  def call([:remove], parsed, opts) do
    url = parsed.args.url

    with {:ok, clients, _known} <- listed(opts),
         {:ok, client} <- found(clients, url, opts),
         :ok <- confirmed(url, parsed.flags.yes) do
      Api.write(
        opts,
        {:delete, @path <> "/" <> Api.segment(client["id"]), nil},
        [
          status: 200,
          key: nil,
          valid?: &(client?(&1) and &1["id"] == client["id"]),
          only: &Map.take(&1, @fields),
          look: @look
        ],
        &removed/1
      )
    end
  end

  defp add_url(url, on_computer, opts) do
    Api.write(
      opts,
      {:post, @path, %{url: url, on_computer: on_computer}},
      [
        status: 201,
        key: nil,
        valid?: &(client?(&1) and &1["url"] == url and &1["on_computer"] == on_computer),
        only: &Map.take(&1, @fields),
        look: @look
      ],
      &added/1
    )
  end

  defp add_known(name, true, _opts),
    do:
      {:error, :invalid,
       "#{Refusal.shown(name)} is not a URL, so ehosctl reads it as the name of an AI assistant. " <>
         "Give --on-computer only with the https URL of a client. For a name, EHOS decides the " <>
         "kind."}

  defp add_known(name, false, opts) do
    Api.write(
      opts,
      {:post, @path, %{known: name}},
      [
        status: 201,
        key: nil,
        valid?: &client?/1,
        only: &Map.take(&1, @fields),
        look: @look,
        refused: &older/1
      ],
      &added(&1, name)
    )
  end

  # The known assistants as EHOS gives them, unchecked: the list checks them, and `remove` does
  # without them.
  defp listed(opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, %{"assistant_clients" => clients} = body} when is_list(clients) <-
           Api.read(installation, @path, opts),
         true <- Enum.all?(clients, &client?/1) || Api.unexpected(installation) do
      {:ok, Enum.map(clients, &Map.take(&1, @fields)), body["known_assistants"]}
    else
      {:ok, _body} -> Api.unexpected(installation)
      error -> error
    end
  end

  # As EHOS's own 404 for an id it does not know: exit 1, with the list to look at.
  defp found(clients, url, opts) do
    case Enum.find(clients, &(&1["url"] == url)) do
      nil ->
        {:error, :failed,
         Failure.new("EHOS lists no AI assistant client at #{Refusal.shown(url)}.",
           advice: "See the clients:",
           to_do: [Config.command(@look, Keyword.fetch!(opts, :installation))]
         )}

      client ->
        {:ok, client}
    end
  end

  defp confirmed(_url, true), do: :ok

  defp confirmed(url, false) do
    question =
      "Remove #{Refusal.shown(url)}? People can no longer sign in from it, and EHOS ends each " <>
        "sign-in from it within 10 minutes. If you add it again, people must sign in again."

    case Terminal.confirm_at_terminal(question) do
      true ->
        :ok

      false ->
        {:error, :invalid, "You did not confirm, so nothing was removed."}

      nil ->
        {:error, :invalid,
         "Nothing was removed: ehosctl asks before it removes #{Refusal.shown(url)}, and nobody " <>
           "can answer here. Answer on a terminal, or give --yes."}
    end
  end

  # An EHOS before the catalogue reads no `known` and refuses an absent URL; a later one answers a
  # name with `unknown_assistant` or a refusal of the catalogue's URL, never `invalid_url`.
  defp older(%{"error" => "invalid_url"}),
    do:
      " The EHOS of the installation is older than this ehosctl and does not know the names of " <>
        "AI assistants. Give the URL of the client."

  defp older(_body), do: nil

  defp added(client),
    do:
      Output.outcome(
        :done,
        "Listed #{Refusal.shown(client["url"])}.",
        "People can now sign in to EHOS from it."
      )

  defp added(client, name),
    do:
      Output.outcome(
        :done,
        "Listed #{Refusal.shown(name)} at #{Refusal.shown(client["url"])}.",
        "People can now sign in to EHOS from it."
      )

  defp removed(client),
    do:
      Output.outcome(
        :done,
        "Removed #{Refusal.shown(client["url"])}.",
        "EHOS ends each sign-in from it within 10 minutes."
      )

  # What a listed client is (eh-os `docs/installation-api.md`); fields a later EHOS adds are
  # dropped. `listed_by` is null when the person who listed it is gone.
  defp client?(%{"id" => id, "url" => url, "on_computer" => on_computer} = client),
    do:
      is_binary(id) and not Api.is_nameless(id) and is_binary(url) and is_boolean(on_computer) and
        (is_nil(client["listed_by"]) or is_binary(client["listed_by"])) and
        time?(client["listed_at"])

  defp client?(_client), do: false

  defp known?(known) when is_list(known), do: Enum.all?(known, &known_assistant?/1)
  defp known?(_known), do: false

  defp known_assistant?(%{} = known),
    do:
      Enum.all?(~w(name title url), &is_binary(known[&1])) and
        Enum.all?(~w(on_computer host_named listed), &is_boolean(known[&1]))

  defp known_assistant?(_known), do: false

  # Known assistants it cannot read leave the listed clients to show, with a warning: an
  # administrator who checks the list after a change whose answer was lost still sees the clients.
  # An EHOS before the catalogue (eh-os D-219) sends no `known_assistants`.
  defp readable(nil, _installation), do: {nil, []}

  defp readable(known, installation) do
    if known?(known) do
      {Enum.map(known, &Map.take(&1, @known_fields)), []}
    else
      {:error, :failed, unread} = Api.unexpected(installation)

      {nil,
       [
         {"ehosctl cannot show the AI assistants that EHOS knows.",
          Failure.sentence(unread) <>
            " If EHOS is newer than ehosctl, install a later version of ehosctl."}
       ]}
    end
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp maybe_warnings(json, []), do: json

  defp maybe_warnings(json, warnings),
    do: Map.put(json, :warnings, Output.warnings_json(warnings))

  defp time?(at) when is_binary(at),
    do: match?({:ok, _datetime, _offset}, DateTime.from_iso8601(at))

  defp time?(_at), do: false

  @columns ["CLIENT URL", "KIND", "LISTED BY", "LISTED"]

  defp table([]),
    do:
      Output.outcome(
        :unchanged,
        "No AI assistant clients.",
        Output.mentioned([
          "A client shows here when an administrator lists it with ",
          {:command, "ehosctl assistant-clients add"},
          "."
        ])
      )

  defp table(clients) do
    clients
    |> Enum.map(fn client ->
      %{
        "CLIENT URL" => Refusal.shown(client["url"]),
        "KIND" => kind(client["on_computer"]),
        "LISTED BY" => Refusal.named(client["listed_by"]),
        "LISTED" => Output.date(client["listed_at"])
      }
    end)
    |> Output.table(@columns)
  end

  @known_columns ["NAME", "AI ASSISTANT", "KIND", "HOST"]

  # The known assistants not listed yet, after the table, and how to list one.
  defp not_listed(nil, _installation), do: []

  defp not_listed(known, installation) do
    case Enum.reject(known, & &1["listed"]) do
      [] ->
        []

      unlisted ->
        [
          "",
          unlisted_table(unlisted),
          host_not_named(Enum.all?(unlisted, & &1["host_named"])),
          Output.next([Config.command("ehosctl assistant-clients add NAME", installation)])
        ]
    end
  end

  defp unlisted_table(unlisted) do
    rows =
      Enum.map(unlisted, fn known ->
        %{
          "NAME" => Refusal.shown(known["name"]),
          "AI ASSISTANT" => Refusal.shown(known["title"]),
          "KIND" => kind(known["on_computer"]),
          "HOST" => host(known["host_named"])
        }
      end)

    "AI assistants that EHOS knows and that are not listed:\n" <>
      Output.table(rows, @known_columns)
  end

  defp host_not_named(true), do: nil

  defp host_not_named(false),
    do:
      "If the installation does not name the host, the operator adds the host to the chart " <>
        "value governance.assistants.clientHosts. Then an administrator can list the AI assistant."

  defp host(true), do: "named"
  defp host(false), do: "not named"

  defp kind(true), do: "program on the computer"
  defp kind(false), do: "web"
end
