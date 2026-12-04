defmodule Ehosctl.Assistants do
  @moduledoc """
  `ehosctl assistants` and `ehosctl assistants end <id>`: the person's own sign-ins from AI
  assistants, and one of them ended, as the console's settings list them and end them (eh-os
  [`docs/terminal-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/terminal-api.md),
  D-214). Neither needs a capability, since each reaches only what is the caller's. EHOS records an
  ending; one of a sign-in that is not the caller's, or has ended, it refuses and does not record.

  Each sign-in is from one AI assistant's client, to the MCP server of one environment, with the
  scopes the person consented to. An environment that was removed is `null` in EHOS's answer.
  `--json` prints EHOS's answer, kept to the seven fields read.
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
        "List your sign-ins from AI assistants, the newest first, with the client, the " <>
          "environment and what it may do, and end a sign-in.",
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

    with {:ok, %{"assistant_sign_ins" => sign_ins}} when is_list(sign_ins) <-
           Api.read(named, "/api/v1/me/assistant-sign-ins", opts),
         true <- Enum.all?(sign_ins, &sign_in?/1) || Api.unexpected(named) do
      sign_ins = Enum.map(sign_ins, &Map.take(&1, @fields))

      {:ok, %{text: table(sign_ins), json: %{assistant_sign_ins: sign_ins}}}
    else
      {:ok, _body} -> Api.unexpected(named)
      error -> error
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
        "Ended the sign-in #{Refusal.shown(id)}. The AI assistant cannot renew it, so it " <>
          "stops within 10 minutes."
      end
    )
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

  @columns ["CLIENT", "ENVIRONMENT", "MAY", "SIGNED IN", "LAST USED", "ENDS BY", "ID"]

  defp table([]),
    do:
      "No AI assistant is signed in. A sign-in shows here after you sign in to EHOS from an " <>
        "AI assistant."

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
