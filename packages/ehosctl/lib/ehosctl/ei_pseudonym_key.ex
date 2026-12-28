defmodule Ehosctl.EiPseudonymKey do
  @moduledoc """
  `ehosctl ei-recipients pseudonym-key` and `pseudonym-key accept FINGERPRINT`: the key that EHOS's
  role `ei` makes pseudonyms with, by its fingerprint, through EHOS's API (eh-os
  [`docs/installation-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/installation-api.md),
  "The pseudonym key"). Each call needs `ehos.ei_recipient.manage` at the whole platform; EHOS decides
  and records it, and its refusal is printed in its words. No answer holds the key.

  EHOS takes the key of the first read, and refuses every read with another one. Where the role
  offered another key, the reading says to restore the old one, which changes nothing for the
  recipients, or, when it is lost, to `accept` the new one. That gives every recipient
  a new pseudonym for each person and cannot be undone, so it asks first, unless `--yes`. A key
  that EHOS replaced before cannot be accepted: the role's Secret holds it, or a pod still runs with
  it. `--json` prints EHOS's answer, kept to the fields read, with what the text warns of under
  `warnings`, so that a script reads it before it accepts a key.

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
  @guide "https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#back-up-the-pseudonym-key-of-the-role-ei"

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
              "then gets a new pseudonym for each person. You cannot undo this. If you still have " <>
              "the old key, restore it instead.",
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

    with {:ok, body} <- Api.read(installation, @path, opts),
         true <- key?(body) || Api.unexpected(installation) do
      key = only(body)
      {:ok, %{text: shown(key, installation), json: with_warnings(key, warnings(key))}}
    end
  end

  # EHOS is not asked first what it is offered: the role can offer the key between two calls, so
  # the question comes before the one call, whatever EHOS then answers.
  def call([:accept], parsed, opts) do
    fingerprint = parsed.args.fingerprint

    expect = [
      status: 200,
      key: nil,
      valid?: &(key?(&1) and &1["pinned"] == fingerprint),
      only: &only/1,
      look: @look
    ]

    with :ok <- confirmed(fingerprint, parsed.flags.yes),
         {:ok, accepted} <-
           Api.write(opts, {:post, @path, %{fingerprint: fingerprint}}, expect, &accepted/1) do
      {:ok, %{accepted | json: with_warnings(accepted.json, accepted.warnings)}}
    end
  end

  defp confirmed(_fingerprint, true), do: :ok

  defp confirmed(fingerprint, false) do
    question =
      "Accept the pseudonym key with the fingerprint #{Refusal.shown(fingerprint)}? #{follows()} " <>
        "You cannot undo this. #{old_key()} answer no and restore it: then nothing changes for the " <>
        "recipients."

    case Terminal.confirm_at_terminal(question) do
      true ->
        :ok

      false ->
        {:error, :invalid, "You did not confirm, so the pseudonym key did not change."}

      nil ->
        {:error, :invalid,
         "The pseudonym key did not change, because nobody can answer here. #{old_key()} restore " <>
           "it: then nothing changes for the recipients. If you accept another key, each recipient " <>
           "gets a new pseudonym for each person, and must read every view again from the start. " <>
           "You cannot undo this. To accept the key, answer on a terminal, or give --yes."}
    end
  end

  # The one step that changes nothing for a recipient, so each text says it before `accept`.
  defp old_key,
    do: "If you still have the old key, in the recovery kit or in an earlier Secret of the role,"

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
      Output.lines(
        [
          Output.fields([
            {"Fingerprint of the pseudonym key",
             key_fields({"EHOS takes", "Since"}, key["pinned"], key["pinnedAt"]) ++
               key_fields({"Role offered", "At"}, key["offered"], key["offeredAt"])}
          ])
          | Enum.map(warnings(key), fn {head, explanation} ->
              Output.warning(head, explanation)
            end)
        ] ++ ending(key, installation)
      )

  defp key_fields(_labels, nil, _at), do: []

  defp key_fields({key, at}, fingerprint, time),
    do: [{key, Refusal.shown(fingerprint)}, {at, Output.date(time)}]

  # What a person must know of another key before anything else, in the text and under `--json`.
  defp warnings(%{"offered" => nil}), do: []

  defp warnings(%{"acceptable" => true}),
    do: [
      {refused(),
       "#{old_key()} restore it and restart the role. Then nothing changes for the recipients. " <>
         "If you did this already, the next read clears this warning.\nIf the old key is lost, or " <>
         "you replaced it on purpose, accept the offered one. #{follows()} You cannot undo this."}
    ]

  defp warnings(_replaced_before),
    do: [
      {refused(),
       "EHOS replaced that key before, and you cannot accept it again. If the Secret of the role " <>
         "holds that key, restore the key that EHOS takes. If not, a pod of the role still runs " <>
         "with it. In both cases, restart the role. If you did this already, the next read clears " <>
         "this warning.\nIf the key that EHOS takes is lost, give the role a new key, restart the " <>
         "role, and let a recipient read. Then accept the new key."}
    ]

  defp refused,
    do: "EHOS refused the last read, because the role ei used another pseudonym key."

  defp ending(%{"acceptable" => true, "offered" => offered}, installation)
       when is_binary(offered) do
    [
      "",
      Output.commands("Only if the old key is lost, or you replaced it on purpose:", [
        Config.command("#{@look} accept #{Shell.word(offered)}", installation)
      ])
    ]
  end

  # A person whose `accept` got no answer looks here, and may have a new key to copy.
  defp ending(%{"offered" => nil}, _installation),
    do: ["", "The recovery kit of the company that owns the installation must hold this key."]

  defp ending(_key, _installation), do: []

  # The fingerprint gives nothing of the key back, so the copy is of the key in its Secret.
  defp accepted(key),
    do:
      {Output.outcome(
         :done,
         "EHOS now takes the pseudonym key with the fingerprint #{Refusal.shown(key["pinned"])}."
       ),
       [
         {follows(), "Tell the owner of each recipient. EHOS does not take the old key again."},
         {"Copy the new pseudonym key to the recovery kit of the company that owns the installation.",
          "If this key is lost too, each recipient gets new pseudonyms again. Copy the key itself " <>
            "from the Secret that the role uses now, and not the fingerprint.\nThe installation guide says how: #{@guide}"}
       ]}

  defp with_warnings(json, []), do: json

  defp with_warnings(json, warnings),
    do: Map.put(json, "warnings", Output.warnings_json(warnings))
end
