defmodule Ehosctl.SecondFactor do
  @moduledoc """
  `ehosctl second-factor show | require --from DAY | off`: the second factor that EHOS requires
  of every person from a day, through EHOS's API (eh-os
  [`docs/installation-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/installation-api.md),
  "Two-factor authentication (2FA) that EHOS requires of everyone"), as the console's tab **2FA** of
  the installation sets it. Each call needs `ehos.second_factor_requirement.manage` at the whole
  platform; EHOS decides and records each change, and its refusal is printed in its words.

  Before the day, EHOS asks each person who has no second factor at each sign-in to add one, and
  mails them when the day is set or moves, if the installation sends mail; from the day, which
  starts at 00:00 UTC, such a person can open only the page that adds one, and their terminal
  cannot sign in. `require` sets the day or moves it: turning the
  requirement on, or bringing the day earlier, needs the Enterprise feature
  `required_second_factor`, refused as `enterprise_required` otherwise, and the person who sets
  the day must have a second factor of their own. `off` turns the requirement off, which needs no
  license, so it asks first, unless `--yes`: turning it on again does. Each answers EHOS's
  reading: the day, whether it is in force, and how many enabled people it covers have no second
  factor. After the last Enterprise license that turns on `required_second_factor` ends, the
  requirement covers only the people whose accounts existed then, and does not start if its day
  had not come; the reading then also says when the license ended and how many people the
  requirement does not cover, and `ehosctl` says why. An EHOS before that change answers without
  those fields, and `ehosctl` shows what it gives. `--json` prints that reading, kept to those
  fields.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Api
  alias Ehosctl.Output
  alias Ehosctl.Terminal

  @path "/api/v1/installation/second-factor-requirement"
  @look "ehosctl second-factor show"
  @fields ~w(starts_on in_force without_second_factor)
  # Answered by an EHOS that covers only some people after the license ends; an older one has none.
  @cover_fields ~w(lapsed_on started not_covered)
  @day ~r/\A\d{4}-\d{2}-\d{2}\z/

  @impl Ehosctl.Command
  def name, do: :"second-factor"

  @impl Ehosctl.Command
  def plane, do: :governed

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Require two-factor authentication (2FA) from a day."

  @impl Ehosctl.Command
  def spec do
    [
      about:
        "Require two-factor authentication (2FA) of every person from a day, or turn the " <>
          "requirement off. Before the day, EHOS asks each person without 2FA to set it up. " <>
          "From the day, such a person can open only the page that sets it up, and cannot sign " <>
          "in a terminal.",
      subcommands: [
        show: [
          name: "show",
          about:
            "Show the day from which EHOS requires 2FA, if it is in force, and the number of " <>
              "people who have no 2FA. After the Enterprise license ends, " <>
              "also show how many people the requirement does not cover.",
          flags: Output.json_flag()
        ],
        require: [
          name: "require",
          about:
            "Require 2FA of every person from a day, or move the day. To turn the requirement " <>
              "on or to bring the day earlier, the installation needs an Enterprise license. " <>
              "Your own account must have 2FA.",
          options: [
            from: [
              long: "--from",
              value_name: "DAY",
              required: true,
              parser: &day/1,
              help:
                "The first day of the requirement, today or later. The day starts at 00:00 UTC, " <>
                  "so today puts the requirement in force at once. Format: YYYY-MM-DD."
            ]
          ],
          flags: Output.json_flag()
        ],
        off: [
          name: "off",
          about:
            "Turn the requirement off. People keep the passkeys and authenticator apps that " <>
              "they added. To turn " <>
              "it on again, the installation needs an Enterprise license.",
          flags:
            [yes: [long: "--yes", help: "Turn the requirement off without a question."]] ++
              Output.json_flag()
        ]
      ]
    ]
  end

  # A day as EHOS takes it, an ISO 8601 date, checked before anything is sent.
  defp day(value) do
    if Regex.match?(@day, value) and match?({:ok, _date}, Date.from_iso8601(value)),
      do: {:ok, value},
      else: {:error, "give a day as YYYY-MM-DD, such as 2030-02-01"}
  end

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([:show], _parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, body} <- Api.read(installation, @path, opts) do
      if reading?(body),
        do: {:ok, %{text: shown(only(body)), json: only(body)}},
        else: Api.unexpected(installation)
    end
  end

  # A reading with another day than the one sent, or with a day after `off`, means another change
  # landed between EHOS's decision and its answer: it is said as not what was asked, not as done.
  def call([:require], %{options: %{from: day}}, opts),
    do:
      write(
        {:put, @path, %{starts_on: day}},
        &(reading?(&1) and &1["starts_on"] == day),
        &required/1,
        opts
      )

  def call([:off], parsed, opts) do
    with :ok <- confirmed(parsed),
         do:
           write(
             {:delete, @path, nil},
             &(reading?(&1) and is_nil(&1["starts_on"])),
             &turned_off/1,
             opts
           )
  end

  defp write(change, valid?, said, opts),
    do:
      Api.write(
        opts,
        change,
        [status: 200, key: nil, valid?: valid?, only: &only/1, look: @look],
        said
      )

  # Only a license turns the requirement on again, and it may have ended, so `off` asks first,
  # unless --yes; where nobody can answer, as in a job or a pipe, it sends nothing.
  defp confirmed(%{flags: %{yes: true}}), do: :ok

  defp confirmed(_parsed) do
    question =
      "Turn off the requirement of two-factor authentication (2FA)? People without 2FA can then " <>
        "sign in with a password alone. To turn it on again, the installation needs an " <>
        "Enterprise license."

    case Terminal.confirm_at_terminal(question) do
      true ->
        :ok

      false ->
        {:error, :invalid, "You did not confirm, so the requirement did not change."}

      nil ->
        {:error, :invalid,
         "The requirement did not change: ehosctl asks before it turns the requirement off, " <>
           "and nobody can answer here. Answer on a terminal, or give --yes."}
    end
  end

  defp reading?(
         %{
           "starts_on" => starts_on,
           "in_force" => in_force,
           "without_second_factor" => n
         } = reading
       ),
       do: starts_on?(starts_on) and is_boolean(in_force) and count?(n) and cover?(reading)

  defp reading?(_body), do: false

  # The rows of an ended license need all three fields; an older EHOS sends none of them, and a
  # requirement that did not start always has an end.
  # A requirement that did not start is never in force.
  defp cover?(%{"lapsed_on" => day} = reading) when is_binary(day),
    do:
      starts_on?(day) and is_boolean(reading["started"]) and count?(reading["not_covered"]) and
        not (reading["started"] == false and reading["in_force"] == true)

  defp cover?(reading),
    do:
      Map.get(reading, "lapsed_on") == nil and Map.get(reading, "started", true) == true and
        count?(Map.get(reading, "not_covered", 0))

  defp count?(n), do: is_integer(n) and n >= 0

  defp starts_on?(nil), do: true
  defp starts_on?(day) when is_binary(day), do: match?({:ok, _day}, day(day))
  defp starts_on?(_day), do: false

  defp only(reading), do: Map.take(reading, @fields ++ @cover_fields)

  defp shown(%{"starts_on" => nil} = reading),
    do: Output.fields([[required_row(nil), without_row(reading["without_second_factor"])]])

  defp shown(reading),
    do:
      Output.fields([
        [
          required_row(reading["starts_on"]),
          in_force_row(reading)
        ] ++ cover_rows(reading) ++ [without_row(reading["without_second_factor"])]
      ])

  defp required(reading) do
    Output.lines([
      Output.outcome(
        :done,
        headline(reading),
        what_follows(reading)
      ),
      "",
      Output.values(
        [in_force_row(reading)] ++
          cover_rows(reading) ++ [without_row(reading["without_second_factor"])]
      )
    ])
  end

  defp headline(%{"started" => false} = reading),
    do: "The day of the requirement is #{from(reading["starts_on"])}."

  defp headline(%{"lapsed_on" => day} = reading) when is_binary(day),
    do:
      "From #{from(reading["starts_on"])}, EHOS requires two-factor authentication (2FA) of each person " <>
        "whose account existed when the Enterprise license ended."

  defp headline(reading),
    do:
      "EHOS requires two-factor authentication (2FA) of every person from #{from(reading["starts_on"])}."

  @locked "a person without 2FA can open only the page that sets it up, and cannot " <>
            "sign in a terminal."
  @locked_covered "a covered person without 2FA can open only the page that sets it up, and " <>
                    "cannot sign in a terminal."

  # EHOS mails only when the day is set or moves and the installation sends mail, so the mail is said
  # with both conditions.
  defp what_follows(%{"started" => false}),
    do:
      "The Enterprise license ended before the day, so the requirement does not start.\n" <>
        "A new Enterprise license starts it, and gives each person it covers at least 7 days."

  defp what_follows(%{"in_force" => true} = reading),
    do: "This is in force now: " <> locked(reading)

  defp what_follows(%{"in_force" => false} = reading),
    do:
      "Until then, EHOS asks each covered person without 2FA to set it up at each sign-in.\n" <>
        "If the day is set or moves and the installation sends mail, EHOS mails them too.\n" <>
        "From the day, " <> locked(reading)

  defp locked(%{"lapsed_on" => day}) when is_binary(day), do: @locked_covered
  defp locked(_reading), do: @locked

  defp turned_off(reading) do
    Output.lines([
      Output.outcome(
        :done,
        "EHOS no longer requires two-factor authentication (2FA).",
        "People keep the passkeys and authenticator apps that they added."
      ),
      "",
      Output.values([without_row(reading["without_second_factor"])])
    ])
  end

  defp required_row(nil), do: {"Required", "no"}
  defp required_row(day), do: {"Required", "from " <> from(day)}

  defp in_force_row(%{"started" => false}),
    do: {"In force", "no: the Enterprise license ended before the day"}

  defp in_force_row(%{"in_force" => true}), do: {"In force", "yes"}
  defp in_force_row(%{"in_force" => false}), do: {"In force", "no"}

  # After the Enterprise license ends, the requirement covers only the people whose accounts
  # existed then; none at all if its day had not come.
  defp cover_rows(%{"lapsed_on" => day} = reading) when is_binary(day),
    do: [
      {"License ended", Output.day(Date.from_iso8601!(day))},
      {"Not covered", not_covered(reading)}
    ]

  defp cover_rows(_reading), do: []

  defp not_covered(%{"started" => false, "not_covered" => n}),
    do: "#{people(n)}: the requirement does not start"

  defp not_covered(%{"not_covered" => n}),
    do: "#{people(n)}, who joined after the license ended"

  defp people(0), do: "no one"
  defp people(1), do: "1 person"
  defp people(n), do: "#{n} people"

  defp from(day), do: Output.day(Date.from_iso8601!(day)) <> ", 00:00 UTC"

  defp without_row(n), do: {"Without 2FA", people(n)}
end
