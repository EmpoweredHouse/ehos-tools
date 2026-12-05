defmodule Ehosctl.AssistantClients do
  @moduledoc """
  `ehosctl assistant-clients`, `assistant-clients add` and `assistant-clients remove`: the AI
  assistants' clients that people may sign in to EHOS from, each named by the URL of its Client ID
  Metadata Document, through EHOS's API (eh-os
  [`docs/installation-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/installation-api.md),
  D-214), as the console's page does. Each call needs `ehos.assistant_client.manage` at the whole
  platform; EHOS decides and records it, and its refusal is printed in its words.

  `remove` names a client by its URL: `ehosctl` reads the list, finds the client of that URL, asks
  before it removes it, and removes it by its id. The id names that client alone: one removed
  and listed again meanwhile has another, and EHOS answers 404. `--json` prints EHOS's answer, kept to the five
  fields read.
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
            "List an AI assistant client by the URL of its metadata document. Its host must be " <>
              "one that the installation names.",
          args: [url: url],
          flags:
            [
              on_computer: [
                long: "--on-computer",
                help:
                  "The client is a program on the person's computer, such as Claude Code. Any " <>
                    "program on that computer can use the same URL."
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
    with {:ok, clients} <- listed(opts) do
      {:ok, %{text: table(clients), json: %{assistant_clients: clients}}}
    end
  end

  def call([:add], parsed, opts) do
    url = parsed.args.url
    on_computer = parsed.flags.on_computer == true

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

  def call([:remove], parsed, opts) do
    url = parsed.args.url

    with {:ok, clients} <- listed(opts),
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

  defp listed(opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, %{"assistant_clients" => clients}} when is_list(clients) <-
           Api.read(installation, @path, opts),
         true <- Enum.all?(clients, &client?/1) || Api.unexpected(installation) do
      {:ok, Enum.map(clients, &Map.take(&1, @fields))}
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

  defp added(client),
    do: "Listed #{Refusal.shown(client["url"])}. People can now sign in to EHOS from it."

  defp removed(client),
    do:
      "Removed #{Refusal.shown(client["url"])}. EHOS ends each sign-in from it within 10 minutes."

  # What a listed client is (eh-os `docs/installation-api.md`); fields a later EHOS adds are
  # dropped. `listed_by` is null when the person who listed it is gone.
  defp client?(%{"id" => id, "url" => url, "on_computer" => on_computer} = client),
    do:
      is_binary(id) and not Api.is_nameless(id) and is_binary(url) and is_boolean(on_computer) and
        (is_nil(client["listed_by"]) or is_binary(client["listed_by"])) and
        time?(client["listed_at"])

  defp client?(_client), do: false

  defp time?(at) when is_binary(at),
    do: match?({:ok, _datetime, _offset}, DateTime.from_iso8601(at))

  defp time?(_at), do: false

  @columns ["CLIENT URL", "KIND", "LISTED BY", "LISTED"]

  defp table([]),
    do:
      "No AI assistant clients. A client shows here when an administrator lists its URL with " <>
        "ehosctl assistant-clients add."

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

  defp kind(true), do: "program on the computer"
  defp kind(false), do: "web"
end
