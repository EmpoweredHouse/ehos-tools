defmodule Ehosctl.EiPseudonymKey do
  @moduledoc """
  `ehosctl ei-recipients pseudonym-key` and `pseudonym-key accept FINGERPRINT`: the key that EHOS's
  role `ei` makes pseudonyms with, by its fingerprint, through EHOS's API (eh-os
  [`docs/installation-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/installation-api.md),
  "The pseudonym key"). Each call needs `ehos.ei_recipient.manage` at the whole platform; EHOS decides
  and records it, and its refusal is printed in its words. No answer holds the key.

  EHOS takes the key of the first read, and refuses every read with another one. Where the role
  offered another key, the reading says to restore the one that EHOS takes, which changes nothing
  for the recipients, or, when that one is lost or was replaced on purpose, as after a leak, to
  `accept` the offered one. That gives every recipient a new pseudonym for each person and cannot be
  undone, so it asks first, unless `--yes`. EHOS offers the other key until a recipient reads again,
  also once the key it takes is back. An `accept` would then replace that key for good, so each text
  says not to. A key that EHOS replaced before cannot be accepted: the role's Secret holds it, or a pod
  still runs with it. `--json` prints EHOS's answer, kept to the fields read, with what the text warns
  of under `warnings`, so that a script reads it before it accepts a key.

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
            "Accept the key that the role ei offers. Do this only if the key that EHOS takes is " <>
              "lost, or a person replaced it on purpose. Each recipient then gets a new pseudonym for " <>
              "each person. You cannot undo this. In any other case, restore the key that EHOS " <>
              "takes.",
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
    installation = Keyword.fetch!(opts, :installation)

    expect = [
      status: 200,
      key: nil,
      valid?: &(key?(&1) and &1["pinned"] == fingerprint),
      only: &only/1,
      look: @look
    ]

    with :ok <- confirmed(fingerprint, installation, parsed.flags.yes),
         {:ok, accepted} <-
           Api.write(
             opts,
             {:post, @path, %{fingerprint: fingerprint}},
             expect,
             &accepted(&1, installation)
           ) do
      {:ok, %{accepted | json: with_warnings(accepted.json, accepted.warnings)}}
    end
  end

  defp confirmed(_fingerprint, _installation, true), do: :ok

  # The line over a command names the installation only at a terminal, and not under `--json` or `CI`.
  defp confirmed(fingerprint, {name, %{"url" => url}}, false) do
    question =
      "Accept the pseudonym key with the fingerprint #{Refusal.shown(fingerprint)} on the " <>
        "installation #{name} (#{url})? #{follows()} #{for_good()} " <>
        unless_on_purpose("answer no, restore it and restart the role") <>
        " If the role has that key again, answer no. EHOS takes it at the next read. Answer yes " <>
        "only if that key is lost, or a person replaced it on purpose, for example because it " <>
        "leaked."

    case Terminal.confirm_at_terminal(question) do
      true ->
        :ok

      false ->
        {:error, :invalid, "You did not confirm, so the pseudonym key did not change."}

      nil ->
        {:error, :invalid,
         "The pseudonym key did not change, because nobody can answer here. " <>
           unless_on_purpose("restore it and restart the role") <>
           " If the role has that key again, do not accept another one. Accept another one only " <>
           "if that key is lost, or a person replaced it on purpose, for example because it " <>
           "leaked. #{follows("If you accept one, each recipient")} #{for_good()} To accept the " <>
           "key, answer on a terminal, or give --yes."}
    end
  end

  # The one way that changes nothing for a recipient, so each text says it before `accept`. It is
  # not for a key that somebody replaced on purpose, as after a leak: that one would be back. The
  # person who reads this can be another than the one who replaced the key, or who restored it.
  defp unless_on_purpose(restore),
    do:
      "The key that EHOS takes can still be in the recovery kit, an earlier Secret of the role, " <>
        "or an earlier revision of Helm. If nobody replaced that key on purpose, #{restore}. Then " <>
        "nothing changes for the recipients."

  defp follows(recipient \\ "Each recipient"),
    do:
      recipient <>
        " gets a new pseudonym for each person, and must read every view again from the start."

  # Said after `follows/0`, before a person accepts a key.
  defp for_good,
    do:
      "What it read before does not join with what it reads next. EHOS does not take a replaced " <>
        "key again. You cannot undo this."

  # EHOS gives each field, null for none. One that is left out is no null: of an answer without
  # `offered`, the text would say that EHOS refused the last read.
  defp key?(%{
         "pinned" => pinned,
         "pinnedAt" => pinned_at,
         "offered" => offered,
         "offeredAt" => offered_at,
         "acceptable" => acceptable
       }),
       do:
         Enum.all?([pinned, offered], &(is_nil(&1) or is_binary(&1))) and
           Enum.all?([pinned_at, offered_at], &(is_nil(&1) or time?(&1))) and
           is_boolean(acceptable)

  defp key?(_body), do: false

  defp time?(at) when is_binary(at),
    do: match?({:ok, _datetime, _offset}, DateTime.from_iso8601(at))

  defp time?(_at), do: false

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
       "#{unless_on_purpose("restore it and restart the role")} If the role has that key again, " <>
         "do not accept the offered one. The next read clears this warning.\nIf the key that EHOS " <>
         "takes is lost, or a person replaced it on purpose, for example because it leaked, " <>
         "accept the offered one. #{follows()} " <> for_good()}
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
      Output.commands(
        "Only if the key that EHOS takes is lost, or a person replaced it on purpose:",
        [Config.command("#{@look} accept #{Shell.word(offered)}", installation)]
      )
    ]
  end

  # A person whose `accept` got no answer looks here, and may have a new key that no kit holds.
  defp ending(%{"offered" => nil}, installation),
    do: [
      "",
      kit_written(
        "The recovery kit of the company that owns the installation must hold this key. If it " <>
          "does not, an installation administrator writes a new kit",
        ".",
        installation
      ) <> from_its_secret()
    ]

  defp ending(_key, _installation), do: []

  # The kit takes the key from its Secret. Somebody can have changed that Secret after the pods of
  # the role started, and a read tells only which key a pod started with. So a person checks the
  # Secret before the kit.
  defp from_its_secret,
    do:
      " The kit takes the key from the Secret of the role. First make sure that the key there has " <>
        "the fingerprint that EHOS takes: the Secret can have another key.\nThe installation " <>
        "guide says how: #{@guide}"

  defp accepted(key, installation),
    do:
      {Output.outcome(
         :done,
         "EHOS now takes the pseudonym key with the fingerprint #{Refusal.shown(key["pinned"])}."
       ),
       [
         {follows(),
          "Tell the owner of each recipient. EHOS does not take a replaced key again."},
         {"Write a new recovery kit. The last kit can hold the replaced key.",
          kit_written(
            "If the new key is lost too, each recipient gets new pseudonyms again. An " <>
              "installation administrator writes the kit",
            ", and gives it to the company that owns the installation.",
            installation
          ) <> from_its_secret()}
       ]}

  # The sentence that `words` and `rest` make, with the command that writes the kit between them.
  defp kit_written(words, rest, installation) do
    command = Config.command("ehosctl server recovery-kit", installation)
    Output.mentioned([words <> " with ", {:command, command}, rest], words <> rest)
  end

  defp with_warnings(json, []), do: json

  defp with_warnings(json, warnings),
    do: Map.put(json, "warnings", Output.warnings_json(warnings))
end
