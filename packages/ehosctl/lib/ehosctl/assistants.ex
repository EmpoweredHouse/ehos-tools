defmodule Ehosctl.Assistants do
  @moduledoc """
  `ehosctl assistants` and `ehosctl assistants end <id>`: the person's own sign-ins from AI
  assistants, and one of them ended, as the console's settings list them and end them (eh-os
  [`docs/terminal-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/terminal-api.md),
  D-214). Neither needs a capability, since each reaches only what is the caller's. EHOS records an
  ending; one of a sign-in that is not the caller's, or has ended, it refuses and does not record.

  Before the sign-ins, `ehosctl assistants` says what a person needs to connect an AI assistant,
  from `GET /api/v1/me/assistants` (eh-os D-219): the MCP server's address in each environment
  where the person has a role binding, and the AI assistants the installation lists. An EHOS
  without that route gets the sign-ins alone; any other failure of it is a warning, which
  `--json` keeps under `warnings`, and the sign-ins still show.

  Each sign-in is from one AI assistant's client, to the MCP server of one environment, with the
  scopes the person consented to. An environment that was removed is `null` in EHOS's answer.
  `--json` prints EHOS's answers, kept to the fields read.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Api
  alias Ehosctl.Config
  alias Ehosctl.Failure
  alias Ehosctl.Output
  alias Ehosctl.Refusal

  require Ehosctl.Api

  @times ~w(signed_in_at last_used_at ends_at)
  @fields ~w(id client_id scopes environment) ++ @times
  @about "/api/v1/me/assistants"
  @read "ehos.mcp.read"
  @write "ehos.mcp.write"

  @impl Ehosctl.Command
  def name, do: :assistants

  @impl Ehosctl.Command
  def plane, do: :governed

  @impl Ehosctl.Command
  def group, do: :sign_in

  @impl Ehosctl.Command
  def summary, do: "List your sign-ins from AI assistants, and end one."

  @impl Ehosctl.Command
  def runs_bare?, do: true

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Show the MCP addresses of your environments and the AI assistants that the " <>
          "installation lists. Then list your sign-ins from AI assistants, the newest first, " <>
          "with the client, the environment and what it may do. Or end a sign-in.",
      flags: Output.json_flag(),
      subcommands: [
        end: [
          name: "end",
          about:
            "End one of your sign-ins from AI assistants. The AI assistant cannot renew it, " <>
              "so it stops within 10 minutes.",
          args: [
            id: [
              value_name: "ID",
              required: true,
              help: "The id of the sign-in, as `ehosctl assistants` shows it."
            ]
          ],
          flags: Output.json_flag()
        ]
      ]
    ]

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], _parsed, opts) do
    named = Keyword.fetch!(opts, :installation)

    # The sign-ins first: an installation that does not answer fails the command after one wait.
    with {:ok, sign_ins} <- sign_ins(named, opts) do
      {about, warnings} = about(named, opts)

      {:ok,
       %{
         text: Output.lines(about_text(about) ++ [table(sign_ins)]),
         json:
           (about || %{})
           |> Map.put("assistant_sign_ins", sign_ins)
           |> maybe_warnings(warnings),
         warnings: warnings
       }}
    end
  end

  # A word that would leave its place in the path (`.`, `..`), or names nothing, is refused before
  # anything is sent: a proxy that resolves dot segments would send it elsewhere.
  def call([:end], %{args: %{id: id}}, opts) when Api.is_nameless(id),
    do:
      {:error, :invalid,
       Failure.new("#{Refusal.shown(id)} is not the id of a sign-in.",
         advice: "See the ids:",
         to_do: [Config.command("ehosctl assistants", Keyword.fetch!(opts, :installation))]
       )}

  def call([:end], %{args: %{id: id}}, opts) do
    Api.write(
      opts,
      {:delete, "/api/v1/me/assistant-sign-ins/" <> Api.segment(id), nil},
      [
        status: 200,
        key: "ended",
        # One sign-in, the one named: anything else is not what was asked.
        valid?: &(&1 === 1),
        only: & &1,
        look: "ehosctl assistants"
      ],
      fn _count ->
        Output.outcome(
          :done,
          "Ended the sign-in #{Refusal.shown(id)}.",
          "The AI assistant cannot renew it, so it stops within 10 minutes."
        )
      end
    )
  end

  # What a person needs to connect an AI assistant, and the warnings to print. An EHOS before the
  # route has none: the sign-ins show alone, with no word about it. Any other failure is a
  # warning, so that the sign-ins still show and a person can find the one to end.
  defp about(named, opts), do: named |> Api.read_if_routed(@about, opts) |> about_read(named)

  defp about_read({:lacking, _message}, _named), do: {nil, []}

  defp about_read(
         {:ok, %{"mcp_server" => server, "addresses" => addresses, "assistants" => assistants}},
         named
       )
       when is_boolean(server) and is_list(addresses) and is_list(assistants) do
    if Enum.all?(addresses, &address?/1) and Enum.all?(assistants, &assistant?/1),
      do:
        {%{
           "mcp_server" => server,
           "addresses" => Enum.map(addresses, &Map.take(&1, ~w(environment address))),
           "assistants" => Enum.map(assistants, &Map.take(&1, ~w(name title url on_computer)))
         }, []},
      else: unread(Api.unexpected(named))
  end

  defp about_read({:ok, _body}, named), do: unread(Api.unexpected(named))
  defp about_read(error, _named), do: unread(error)

  defp maybe_warnings(json, []), do: json

  defp maybe_warnings(json, warnings),
    do: Map.put(json, "warnings", Output.warnings_json(warnings))

  defp unread(error),
    do:
      {nil,
       [
         {"ehosctl cannot show your MCP addresses and the AI assistants that the " <>
            "installation lists.", error |> elem(2) |> Failure.sentence()}
       ]}

  defp address?(%{"environment" => environment, "address" => address}),
    do: is_binary(environment) and is_binary(address)

  defp address?(_address), do: false

  # `name` is null for an assistant that EHOS does not know; `title` is then the URL's host.
  defp assistant?(%{"title" => title, "url" => url, "on_computer" => on_computer} = assistant),
    do:
      Map.has_key?(assistant, "name") and
        (is_nil(assistant["name"]) or is_binary(assistant["name"])) and
        is_binary(title) and is_binary(url) and is_boolean(on_computer)

  defp assistant?(_assistant), do: false

  defp sign_ins(named, opts) do
    with {:ok, %{"assistant_sign_ins" => sign_ins}} when is_list(sign_ins) <-
           Api.read(named, "/api/v1/me/assistant-sign-ins", opts),
         true <- Enum.all?(sign_ins, &sign_in?/1) || Api.unexpected(named) do
      {:ok, Enum.map(sign_ins, &Map.take(&1, @fields))}
    else
      {:ok, _body} -> Api.unexpected(named)
      error -> error
    end
  end

  # EHOS says `environment` always, `null` once that environment is removed.
  defp sign_in?(%{"id" => id, "client_id" => client_id, "scopes" => scopes} = sign_in),
    do:
      is_binary(id) and not Api.is_nameless(id) and is_binary(client_id) and is_list(scopes) and
        Enum.all?(scopes, &is_binary/1) and Map.has_key?(sign_in, "environment") and
        environment?(sign_in["environment"]) and Enum.all?(@times, &time?(sign_in[&1]))

  defp sign_in?(_sign_in), do: false

  defp environment?(environment), do: is_nil(environment) or is_binary(environment)

  defp time?(at) when is_binary(at),
    do: match?({:ok, _datetime, _offset}, DateTime.from_iso8601(at))

  defp time?(_at), do: false

  @sign_ins "Your sign-ins from AI assistants:"

  defp about_text(nil), do: []

  defp about_text(%{"mcp_server" => false}),
    do: [
      Output.outcome(
        :unchanged,
        "The installation does not run the MCP server, so an AI assistant cannot connect to EHOS."
      ),
      "",
      @sign_ins
    ]

  defp about_text(%{"addresses" => addresses, "assistants" => assistants}),
    do: [addresses(addresses), "", listed(assistants), "", @sign_ins]

  defp addresses([]),
    do:
      Output.outcome(
        :unchanged,
        "You have no MCP address.",
        "You get the MCP address of an environment when you have a role binding there."
      )

  defp addresses(addresses) do
    rows =
      Enum.map(addresses, fn address ->
        %{
          "ENVIRONMENT" => Refusal.shown(address["environment"]),
          "MCP ADDRESS" => Refusal.shown(address["address"])
        }
      end)

    # The table first, so the first line says what the command shows (T-60).
    Output.table(rows, ["ENVIRONMENT", "MCP ADDRESS"]) <>
      "\nAdd the MCP address of an environment to an AI assistant to connect it to that " <>
      "environment."
  end

  defp listed([]),
    do:
      Output.outcome(
        :unchanged,
        "The installation lists no AI assistant, so you cannot sign in from one.",
        Output.mentioned([
          "An administrator lists one with ",
          {:command, "ehosctl assistant-clients add"},
          "."
        ])
      )

  defp listed(assistants) do
    rows =
      Enum.map(assistants, fn assistant ->
        %{
          "AI ASSISTANT" => Refusal.shown(assistant["title"]),
          "KIND" => kind(assistant["on_computer"]),
          "CLIENT URL" => Refusal.shown(assistant["url"])
        }
      end)

    "You can sign in to EHOS from these AI assistants:\n" <>
      Output.table(rows, ["AI ASSISTANT", "KIND", "CLIENT URL"])
  end

  defp kind(true), do: "program on the computer"
  defp kind(false), do: "web"

  @columns ["CLIENT", "ENVIRONMENT", "MAY", "SIGNED IN", "LAST USED", "ENDS BY", "ID"]

  defp table([]),
    do:
      Output.outcome(
        :unchanged,
        "No AI assistant is signed in.",
        "A sign-in shows here after you sign in to EHOS from an AI assistant."
      )

  defp table(sign_ins) do
    sign_ins
    |> Enum.map(fn sign_in ->
      %{
        "CLIENT" => Refusal.shown(sign_in["client_id"]),
        "ENVIRONMENT" => environment(sign_in["environment"]),
        "MAY" => may(sign_in["scopes"]),
        "SIGNED IN" => Output.date(sign_in["signed_in_at"]),
        "LAST USED" => Output.date(sign_in["last_used_at"]),
        "ENDS BY" => Output.date(sign_in["ends_at"]),
        "ID" => Refusal.shown(sign_in["id"])
      }
    end)
    |> Output.table(@columns)
  end

  # Words with a space, which no environment's name can be.
  defp environment(nil), do: "environment removed"
  defp environment(name), do: Refusal.shown(name)

  # The two scopes EHOS grants an AI assistant in words; any other set as EHOS names it.
  defp may([@read]), do: "read"
  defp may([@read, @write]), do: "read and change"
  defp may([]), do: Output.none()
  defp may(scopes), do: scopes |> Enum.map_join(" ", &Refusal.shown/1)
end
