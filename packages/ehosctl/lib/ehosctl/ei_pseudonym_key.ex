defmodule Ehosctl.EiPseudonymKey do
  @moduledoc """
  `ehosctl ei-recipients pseudonym-key` and `pseudonym-key accept FINGERPRINT`: the key that EHOS's
  role `ei` makes pseudonyms with, by its fingerprint, through EHOS's API (eh-os
  [`docs/installation-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/installation-api.md),
  "The pseudonym key"). Each call needs `ehos.ei_recipient.manage` at the whole platform; EHOS decides
  and records it, and its refusal is printed in its words. No answer holds the key.

  EHOS takes the key of the first read, and refuses every read with another one. Where the role
  offered another key, the reading says to restore the old one from the recovery kit, which changes
  nothing for the recipients, or, when it is lost, to `accept` the new one. That gives every recipient
  a new pseudonym for each person and cannot be undone, so it asks first, unless `--yes`. A key
  that EHOS replaced before cannot be accepted: a pod of the role still runs with it. `--json` prints
  EHOS's answer, kept to the fields read.

  It runs under `ehosctl ei-recipients` (`c:Ehosctl.Command.mounted/0`).
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Api
  alias Ehosctl.Config
  alias Ehosctl.Output
  alias Ehosctl.Refusal
  alias Ehosctl.Terminal
  alias EhosPlatform.Shell

  @path "/api/v1/ei-pseudonym-key"
  @look "ehosctl ei-recipients pseudonym-key"
  @fields ~w(pinned pinnedAt offered offeredAt acceptable)

  @impl Ehosctl.Command
  def name, do: :"pseudonym-key"

  @impl Ehosctl.Command
  def plane, do: :governed

  @impl Ehosctl.Command
  def group, do: :access

  @impl Ehosctl.Command
  def summary, do: "Show or replace the key that pseudonyms are made with."

  @impl Ehosctl.Command
  def runs_bare?, do: true

  @impl Ehosctl.Command
  def spec do
    [
      about:
        "Show the fingerprint of the pseudonym key that EHOS takes, and of another key that the " <>
          "role ei offered. ehosctl never shows the key.",
      flags: Output.json_flag(),
      subcommands: [
        accept: [
          name: "accept",
          about:
            "Accept the key that the role ei offers, when the old key is lost. Each recipient " <>
              "then gets a new pseudonym for each person. You cannot undo this. If the recovery " <>
              "kit holds the old key, restore it instead.",
          args: [
            fingerprint: [
              value_name: "FINGERPRINT",
              required: true,
              help: "The fingerprint of the offered key, as `pseudonym-key` shows it."
            ]
          ],
          flags:
            [yes: [long: "--yes", help: "Accept the key without a question."]] ++
              Output.json_flag()
        ]
      ]
    ]
  end

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], _parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, body} <- Api.read(installation, @path, opts) do
      if key?(body),
        do: {:ok, %{text: shown(only(body), installation), json: only(body)}},
        else: Api.unexpected(installation)
    end
  end

  # EHOS is not asked first what it is offered: the role can offer the key between two calls, so
  # the question comes before the one call, whatever EHOS then answers.
  def call([:accept], parsed, opts) do
    fingerprint = parsed.args.fingerprint

    with :ok <- confirmed(fingerprint, parsed.flags.yes) do
      Api.write(
        opts,
        {:post, @path, %{fingerprint: fingerprint}},
        [
          status: 200,
          key: nil,
          valid?: &(key?(&1) and &1["pinned"] == fingerprint),
          only: &only/1,
          look: @look
        ],
        &accepted/1
      )
    end
  end

  defp confirmed(_fingerprint, true), do: :ok

  defp confirmed(fingerprint, false) do
    question =
      "Accept the pseudonym key #{Refusal.shown(fingerprint)}? #{follows()} You cannot undo this. " <>
        "If the recovery kit holds the old key, answer no and restore it: then nothing changes " <>
        "for the recipients."

    case Terminal.confirm_at_terminal(question) do
      true ->
        :ok

      false ->
        {:error, :invalid, "You did not confirm, so the pseudonym key did not change."}

      nil ->
        {:error, :invalid,
         "The pseudonym key did not change: ehosctl asks before EHOS takes another one, and " <>
           "nobody can answer here. Answer on a terminal, or give --yes."}
    end
  end

  defp follows,
    do:
      "Each recipient gets a new pseudonym for each person, and must read every view again from " <>
        "the start."

  defp key?(%{} = body),
    do:
      text_or_nil?(body, "pinned") and text_or_nil?(body, "offered") and
        time_or_nil?(body, "pinnedAt") and time_or_nil?(body, "offeredAt") and
        is_boolean(body["acceptable"])

  defp text_or_nil?(body, field), do: is_nil(body[field]) or is_binary(body[field])

  defp time_or_nil?(body, field),
    do:
      text_or_nil?(body, field) and
        (is_nil(body[field]) or
           match?({:ok, _datetime, _offset}, DateTime.from_iso8601(body[field])))

  defp only(body), do: Map.take(body, @fields)

  defp shown(%{"pinned" => nil, "offered" => nil}, _installation),
    do:
      Output.outcome(
        :unchanged,
        "EHOS has no pseudonym key yet.",
        "The first read of a recipient takes the key of the role ei."
      )

  defp shown(key, installation),
    do:
      Output.lines([
        Output.fields([
          key_fields({"In use", "Since"}, key["pinned"], key["pinnedAt"]) ++
            key_fields({"Offered", "At"}, key["offered"], key["offeredAt"])
        ])
        | offer(key, installation)
      ])

  defp key_fields(_labels, nil, _at), do: []

  defp key_fields({key, at}, fingerprint, time),
    do: [{key, Refusal.shown(fingerprint)}, {at, Output.date(time)}]

  defp offer(%{"offered" => nil}, _installation), do: []

  defp offer(%{"acceptable" => true, "offered" => offered}, installation) do
    command = Config.command("#{@look} accept #{Shell.word(offered)}", installation)

    [
      Output.warning(
        refused(),
        "If the recovery kit holds the old key, restore it and restart the role. Then nothing " <>
          "changes for the recipients. If you did this already, the next read clears this " <>
          "warning."
      ),
      Output.commands(
        "\nIf the old key is lost, accept the offered one. Each recipient then gets a new " <>
          "pseudonym for each person. You cannot undo this:",
        [command]
      )
    ]
  end

  defp offer(_replaced_before, _installation),
    do: [
      Output.warning(
        refused(),
        "EHOS replaced that key before, and you cannot accept it again. A pod of the role still " <>
          "runs with it: restart the role."
      )
    ]

  defp refused,
    do: "EHOS refused the last read, because the role ei used another pseudonym key."

  defp accepted(key),
    do:
      Output.outcome(
        :done,
        "EHOS now takes the pseudonym key #{Refusal.shown(key["pinned"])}.",
        "#{follows()} Copy this key to the recovery kit of the company that owns the installation."
      )
end
