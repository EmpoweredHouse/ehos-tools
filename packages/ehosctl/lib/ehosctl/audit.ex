defmodule Ehosctl.Audit do
  @moduledoc """
  `ehosctl audit [--limit N] [--app NAME | --env NAME] [--outcome allowed|refused]`: the audit
  record, every decision EHOS made, allowed and refused, inside the scopes where the person holds
  `ehos.audit.read`, newest first, as the console's Audit page shows it (eh-os
  [`docs/audit-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/audit-api.md),
  D-39). It follows the record's pages up to `--limit` rows. A refused read is recorded by EHOS.
  `--app` or `--env` narrows the rows to one place, and `--outcome` to one decision, as the page's
  selects do; EHOS counts the limit in the rows that match.

  `rows/3` and `table/2` read and print the rows for `ehosctl activity` too, which reads the same
  rows of the person's own.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Output
  alias Ehosctl.Pages
  alias Ehosctl.Refusal

  @default_limit 100
  @max_limit 10_000
  @page 500
  @none_match "No decisions match. Give another --app, --env or --outcome to see more."

  @impl Ehosctl.Command
  def name, do: :audit

  @impl Ehosctl.Command
  def plane, do: :governed

  @impl Ehosctl.Command
  def group, do: :access

  @impl Ehosctl.Command
  def summary, do: "List the newest decisions in the audit record."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "List the newest decisions in the audit record, allowed and refused, in each place " <>
          "where you can read it.",
      options: [
        limit: limit_option(),
        app: [
          long: "--app",
          value_name: "APPLICATION",
          help: "List only the decisions in this application."
        ],
        env: [
          long: "--env",
          value_name: "ENVIRONMENT",
          help: "List only the decisions in this environment, in each application."
        ],
        outcome: [
          long: "--outcome",
          value_name: "OUTCOME",
          help: "List only the decisions with this outcome: allowed or refused."
        ]
      ],
      flags: Output.json_flag()
    ]

  @doc "The `--limit` option `audit` and `activity` take."
  @spec limit_option() :: keyword()
  def limit_option,
    do: [
      long: "--limit",
      value_name: "N",
      parser: :integer,
      help:
        "How many rows to list, newest first, up to #{@max_limit}. The default is " <>
          "#{@default_limit}."
    ]

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    with {:ok, query} <- narrowed(parsed.options),
         do: listed("/api/v1/audit", parsed.options.limit, opts, query)
  end

  defp narrowed(%{app: app, env: env}) when is_binary(app) and is_binary(env),
    do: {:error, :invalid, "Give --app or --env, not both."}

  defp narrowed(%{outcome: outcome}) when outcome not in [nil, "allowed", "refused"],
    do: {:error, :invalid, "--outcome is allowed or refused."}

  defp narrowed(options) do
    where =
      cond do
        is_binary(options.app) -> "application:" <> options.app
        is_binary(options.env) -> "environment:" <> options.env
        true -> nil
      end

    {:ok, Enum.reject([where: where, outcome: options.outcome], &is_nil(elem(&1, 1)))}
  end

  @doc """
  The rows of the list at `path`, `/api/v1/audit` or `/api/v1/me/activity`, at most `limit` of them
  (#{@default_limit} when nil), as a command's result. `query` narrows them, as the list at `path`
  takes it.
  """
  @spec listed(String.t(), integer() | nil, keyword(), keyword()) :: Ehosctl.Command.result()
  def listed(path, limit, opts, query \\ []) do
    limit = limit || @default_limit

    # Every row is held before it is printed, so a limit is one a terminal can show.
    if limit < 1 or limit > @max_limit do
      {:error, :invalid,
       "--limit is outside the range. Give a whole number from 1 to #{@max_limit}."}
    else
      with {:ok, rows, more?} <- rows(path, limit, opts, query) do
        {:ok, %{text: shown(rows, query, more? and limit), json: %{events: rows, more: more?}}}
      end
    end
  end

  defp shown([], [_narrowed | _rest], _more), do: @none_match
  defp shown(rows, _query, more), do: table(rows, more)

  @doc """
  The rows of the list at `path`, narrowed by `query`, at most `limit`, following its pages, and
  whether more remain.
  """
  @spec rows(String.t(), pos_integer(), keyword(), keyword()) ::
          {:ok, [map()], boolean()} | {:error, Output.kind(), Ehosctl.Failure.message()}
  def rows(path, limit, opts, query \\ []) do
    installation = Keyword.fetch!(opts, :installation)
    # One row more than asked tells whether more remain, without asking for the page after.
    query = URI.encode_query([limit: min(limit + 1, @page)] ++ query)

    Pages.read(
      installation,
      path <> "?" <> query,
      [key: "events", valid?: &row?/1, only: &only_row/1],
      limit,
      opts
    )
  end

  @doc """
  Rows as a table, newest first, saying when older ones remain beyond `limit`, the limit they were
  read to, or `false` when none do.
  """
  @spec table([map()], pos_integer() | false) :: String.t()
  def table([], _more),
    do: "No decisions. A decision shows here when EHOS allows or refuses an action."

  def table(rows, more) do
    table =
      rows
      |> Enum.map(fn row ->
        %{
          "WHEN" => Output.date(row["occurred_at"]),
          "WHO" => who(row),
          "ACTION" => Refusal.shown(row["action"]),
          "OUTCOME" => outcome(row),
          "WHERE" => where(row),
          "ABOUT" => Refusal.named(row["subject"]),
          "DETAILS" => details(row["details"])
        }
      end)
      |> Output.table(["WHEN", "WHO", "ACTION", "OUTCOME", "WHERE", "ABOUT", "DETAILS"])

    case more do
      false -> table
      @max_limit -> table <> "\nOlder decisions remain. ehosctl lists at most #{@max_limit}."
      _limit -> table <> "\nOlder decisions remain. Give a larger --limit to read them."
    end
  end

  @texts ~w(id occurred_at via action outcome)
  @texts_or_null ~w(actor capability reason application environment subject)

  defp row?(%{"details" => details} = row) when is_map(details),
    do:
      Enum.all?(@texts, &is_binary(row[&1])) and
        Enum.all?(@texts_or_null, &(is_nil(row[&1]) or is_binary(row[&1])))

  defp row?(_row), do: false

  defp only_row(row), do: Map.take(row, @texts ++ @texts_or_null ++ ["details"])

  defp who(%{"actor" => actor}) when is_binary(actor), do: Refusal.shown(actor)
  defp who(%{"via" => "release"}), do: "a release command"
  defp who(_row), do: "nobody signed in"

  defp outcome(%{"outcome" => outcome, "reason" => reason}) when is_binary(reason),
    do: "#{Refusal.shown(outcome)}: #{Refusal.shown(reason)}"

  defp outcome(%{"outcome" => outcome}), do: Refusal.shown(outcome)

  defp where(%{"application" => nil}), do: "the whole platform"
  defp where(%{"application" => app, "environment" => nil}), do: Refusal.shown(app)

  defp where(%{"application" => app, "environment" => env}),
    do: "#{Refusal.shown(app)} in #{Refusal.shown(env)}"

  defp details(details) when map_size(details) == 0, do: Output.none()
  defp details(details), do: details |> JSON.encode!() |> Refusal.shown()
end
