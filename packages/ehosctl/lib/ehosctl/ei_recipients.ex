defmodule Ehosctl.EiRecipients do
  @moduledoc """
  `ehosctl ei-recipients`, `add`, `remove`, `keys add` and `keys remove`: the recipients of EHOS's
  role `ei`, the systems outside the installation that read what production applications export,
  and the keys that prove them, through EHOS's API (eh-os
  [`docs/installation-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/installation-api.md),
  "The recipients of the role `ei`"). Each call needs `ehos.ei_recipient.manage` at the whole
  platform; EHOS decides and records it, and its refusal is printed in its words.

  EHOS gives a key file, with the private half of the key in it, one time: in the answer that made
  the key. So `add` and `keys add` make the file first, empty and readable only by the user
  (`Ehosctl.PrivateFile.create/1`), and where they cannot, EHOS makes no key. Of the answer they
  print what the list shows too: the key's id and its end, and the role's address. The private
  half goes to the file alone, and an answer that `ehosctl` cannot read is said to be one, with
  nothing of it. When the file cannot be written after all, EHOS has a key that nobody can use, so
  its id is said, with the command that removes it.

  A recipient is named by its name, which no other live one has: `ehosctl` finds it in the list,
  and changes it by its id. One added again after a removal is another recipient, for which EHOS
  makes other pseudonyms, so `remove` says so before it asks. `--json` prints EHOS's answer, kept
  to the fields read, and for a new key its id, its end and the place of its file.

  `pseudonym-key`, mounted here, is the key that EHOS makes their pseudonyms with
  (`Ehosctl.EiPseudonymKey`).
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Api
  alias Ehosctl.Clock
  alias Ehosctl.Config
  alias Ehosctl.Failure
  alias Ehosctl.Output
  alias Ehosctl.PrivateFile
  alias Ehosctl.Refusal
  alias Ehosctl.Terminal
  alias EhosPlatform.Secret
  alias EhosPlatform.Shell

  require Ehosctl.Api

  @path "/api/v1/ei-recipients"
  @look "ehosctl ei-recipients"
  @fields ~w(id name clientId address pseudonymGeneration lastEnd keys)
  @key_fields ~w(kid notAfter addedAt)
  @most_days 365

  @impl Ehosctl.Command
  def name, do: :"ei-recipients"

  @impl Ehosctl.Command
  def plane, do: :governed

  @impl Ehosctl.Command
  def group, do: :access

  @impl Ehosctl.Command
  def summary, do: "List, add and remove the recipients of the role ei."

  @impl Ehosctl.Command
  def runs_bare?, do: true

  @impl Ehosctl.Command
  def mounted, do: [Ehosctl.EiPseudonymKey]

  @impl Ehosctl.Command
  def spec do
    recipient = [
      name: [
        value_name: "NAME",
        required: true,
        help: "The name of the recipient, as the list shows it."
      ]
    ]

    [
      about:
        "List the recipients of the role ei, and their keys. A recipient is a system outside " <>
          "the installation that reads what production applications export.",
      flags: Output.json_flag(),
      subcommands: [
        add: [
          name: "add",
          about:
            "Add a recipient, and write the key file of its first key. A system that has the " <>
              "key file can then read what each production application exports. The " <>
              "installation needs an Enterprise license.",
          args: [
            name: [
              value_name: "NAME",
              required: true,
              help: "The name of the recipient, such as the name of the system that reads."
            ]
          ],
          options: key_options(),
          flags: Output.json_flag()
        ],
        remove: [
          name: "remove",
          about:
            "Remove a recipient and its keys. EHOS refuses its next read. You cannot undo this.",
          args: recipient,
          flags: yes_flag("Remove the recipient without a question.") ++ Output.json_flag()
        ],
        keys: [
          name: "keys",
          about:
            "Add and remove the keys of a recipient. A recipient has at most 2 keys at the same " <>
              "time, so that it can change from one to the other.",
          subcommands: [
            add: [
              name: "add",
              about:
                "Add a key to a recipient, and write its key file. If the key ends later than " <>
                  "each key that the recipient ever had, the installation needs an Enterprise " <>
                  "license.",
              args: recipient,
              options: key_options(),
              flags: Output.json_flag()
            ],
            remove: [
              name: "remove",
              about:
                "Remove one key of a recipient. EHOS refuses the next read with it. You cannot " <>
                  "undo this.",
              args:
                recipient ++
                  [
                    kid: [
                      value_name: "KEY",
                      required: true,
                      help: "The id of the key, as the list shows it."
                    ]
                  ],
              flags: yes_flag("Remove the key without a question.") ++ Output.json_flag()
            ]
          ]
        ]
      ]
    ]
  end

  defp key_options do
    [
      key_file: [
        long: "--key-file",
        value_name: "PATH",
        required: true,
        help:
          "The file for the new key. ehosctl makes it, readable only by you, and writes over no " <>
            "file."
      ],
      expires_in_days: [
        long: "--expires-in-days",
        value_name: "N",
        parser: &days/1,
        help:
          "The number of days until the key ends, from 1 to #{@most_days}. By default #{@most_days}."
      ]
    ]
  end

  defp yes_flag(help), do: [yes: [long: "--yes", help: help]]

  defp days(value) do
    if value =~ ~r/\A[1-9]\d{0,2}\z/ and String.to_integer(value) <= @most_days,
      do: {:ok, String.to_integer(value)},
      else: {:error, "give a number of days from 1 to #{@most_days}"}
  end

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], _parsed, opts) do
    with {:ok, recipients} <- listed(opts) do
      installation = Keyword.fetch!(opts, :installation)
      {:ok, %{text: list(recipients, installation), json: %{recipients: recipients}}}
    end
  end

  def call([:add], parsed, opts) do
    %{args: %{name: name}, options: options} = parsed

    key_added(
      {@path, with_days(%{name: name}, options)},
      options,
      %{refused: &taken(&1, name, options, opts), said: &added/1},
      opts
    )
  end

  def call([:keys, :add], parsed, opts) do
    with {:ok, recipient} <- found(parsed.args.name, opts) do
      older = Enum.filter(recipient["keys"], &live?/1)

      key_added(
        {recipient_path(recipient) <> "/keys", with_days(%{}, parsed.options)},
        parsed.options,
        %{refused: &two_keys(&1, opts), said: &another_added(&1, older, opts)},
        opts
      )
    end
  end

  def call([:remove], parsed, opts) do
    with {:ok, recipient} <- found(parsed.args.name, opts),
         :ok <- confirmed(removal(recipient), recipient["name"], parsed.flags.yes) do
      removed(
        recipient_path(recipient),
        &(recipient?(&1) and &1["id"] == recipient["id"]),
        &only/1,
        &recipient_removed/1,
        opts
      )
    end
  end

  def call([:keys, :remove], parsed, opts) do
    kid = parsed.args.kid

    with {:ok, recipient} <- found(parsed.args.name, opts),
         {:ok, _key} <- key_of(recipient, kid, opts),
         :ok <- confirmed(key_removal(recipient, kid), kid, parsed.flags.yes) do
      removed(
        recipient_path(recipient) <> "/keys/" <> Api.segment(kid),
        &(key?(&1) and &1["kid"] == kid),
        &only_key/1,
        &key_removed(&1, recipient),
        opts
      )
    end
  end

  defp with_days(body, %{expires_in_days: nil}), do: body
  defp with_days(body, %{expires_in_days: days}), do: Map.put(body, :expiresInDays, days)

  defp recipient_path(recipient), do: @path <> "/" <> Api.segment(recipient["id"])

  # The live recipients as EHOS lists them, by name.
  defp listed(opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, %{"recipients" => recipients}} when is_list(recipients) <-
           Api.read(installation, @path, opts),
         true <- Enum.all?(recipients, &recipient?/1) || Api.unexpected(installation) do
      {:ok, Enum.map(recipients, &only/1)}
    else
      {:ok, _body} -> Api.unexpected(installation)
      error -> error
    end
  end

  # As EHOS's own 404 for an id it does not know: exit 1, with the list to look at.
  defp found(name, opts) do
    with {:ok, recipients} <- listed(opts), do: named(recipients, name, opts)
  end

  defp named(recipients, name, opts) do
    case Enum.find(recipients, &(&1["name"] == name)) do
      nil -> missing("EHOS has no recipient named #{Refusal.shown(name)}.", "recipients", opts)
      recipient -> {:ok, recipient}
    end
  end

  defp key_of(recipient, kid, opts) do
    case Enum.find(recipient["keys"], &(&1["kid"] == kid)) do
      nil ->
        missing(
          "The recipient #{Refusal.shown(recipient["name"])} has no key #{Refusal.shown(kid)}.",
          "keys",
          opts
        )

      key ->
        {:ok, key}
    end
  end

  defp missing(said, what, opts),
    do:
      {:error, :failed,
       Failure.new(said,
         advice: "See the #{what}:",
         to_do: [Config.command(@look, Keyword.fetch!(opts, :installation))]
       )}

  # The place of the key file is made before EHOS makes the key, and goes again when no key came
  # for it: EHOS gives the key one time, so a key with nowhere to go would be lost.
  defp key_added({path, body}, options, words, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, created} <- place(options.key_file, opts) do
      created
      |> asked(fn -> Api.answer(installation, :post, path, body, opts) end)
      |> given(installation, words.refused)
      |> kept(created, options, words.said, installation)
    end
  end

  # Whatever stops the request, such as a name that JSON cannot hold, leaves no file.
  defp asked(created, ask) do
    ask.()
  catch
    kind, reason ->
      _left = PrivateFile.discard(created)
      :erlang.raise(kind, reason, __STACKTRACE__)
  end

  defp place(file, opts) do
    path = Path.expand(file, Keyword.get_lazy(opts, :dir, &File.cwd!/0))

    case PrivateFile.create(path) do
      {:ok, created} ->
        {:ok, created}

      {:error, :eexist} ->
        {:error, :invalid,
         "#{Refusal.shown(file)} exists. ehosctl writes over no file. EHOS made no key. Give " <>
           "another file with --key-file."}

      {:error, reason} ->
        {:error, :failed,
         "ehosctl cannot make #{Refusal.shown(file)}: #{why(reason)}. EHOS made no key. Give " <>
           "another file with --key-file."}
    end
  end

  defp why(:shared),
    do:
      "its group or others can write to its folder, or its disk keeps no permissions, so they " <>
        "could read the key"

  defp why(reason), do: reason |> :file.format_error() |> to_string()

  # EHOS's answer to a new key: what may be said of it, apart from the contents of its file, which
  # hold the private half and are only written; its refusal with what `refused` adds; or an error
  # that says a key can be there with nobody who has it.
  defp given({:ok, %{status: status, body: body}}, installation, _refused)
       when status in 200..299 do
    if status == 201 and key_file?(body),
      do: {:ok, sayable(body), [JSON.encode!(body), "\n"]},
      else: lost(Api.unexpected(installation), "EHOS said that it made a key.", installation)
  end

  defp given({:ok, answer}, installation, refused) do
    refusal = Api.refusal(answer, installation)

    cond do
      answer.status >= 500 and not Api.coded?(answer.body) ->
        lost(refusal, "EHOS possibly made a key.", installation)

      more = is_map(answer.body) && refused.(answer.body) ->
        Refusal.added(refusal, more)

      true ->
        refusal
    end
  end

  defp given({:error, kind, message, :sent}, installation, _refused),
    do: lost({:error, kind, message}, "EHOS possibly made a key.", installation)

  defp given(error, _installation, _refused), do: error

  defp lost(error, said, installation) do
    Refusal.updated(error, fn message ->
      message
      |> Failure.added(
        " #{said} EHOS gives a key file one time, so ehosctl cannot get it again. If the list " <>
          "has the new key, remove the key and add another one."
      )
      |> Failure.with_to_do("See the recipients and their keys:", [
        Config.command(@look, installation)
      ])
    end)
  end

  defp kept({:ok, key, contents}, created, options, said, installation) do
    case PrivateFile.fill(created, contents) do
      :ok ->
        secrets = [%Secret{kind: :ei_key_file, place: options.key_file, new?: true}]

        {:ok,
         %{
           text: key_text(key, secrets, said),
           json: Map.put(key, :secrets, Output.secrets_json(secrets))
         }}

      {:error, reason} ->
        left = left(reason, PrivateFile.discard(created), options.key_file)
        {:error, :failed, unwritten(key, {reason, left}, options, installation)}
    end
  end

  # The file is empty here: one that cannot be removed holds nothing.
  defp kept(error, created, _options, _said, _installation) do
    _left = PrivateFile.discard(created)
    error
  end

  # Who can have the key after a failure: nobody where nothing was written, as the file was not at
  # its place, or where the file is removed. What was written otherwise can be the whole key.
  defp left(:enoent, _discarded, _file), do: nobody()
  defp left(_reason, :ok, _file), do: nobody()

  defp left(_reason, {:error, reason}, file),
    do:
      "ehosctl cannot remove #{Refusal.shown(file)}, which can hold the key: #{why(reason)}. " <>
        "Remove it."

  defp nobody, do: "EHOS gives a key file one time, so nobody can use this key."

  defp unwritten(%{recipient: %{"name" => name}, kid: kid}, {reason, left}, options, installation) do
    Failure.new(
      "EHOS made the key #{Refusal.shown(kid)} for #{Refusal.shown(name)}, but ehosctl could " <>
        "not write it to #{Refusal.shown(options.key_file)}: #{why(reason)}. #{left}",
      # A full stop, not a colon: the id of a key can start with a hyphen, which no command
      # ehosctl offers holds, and the advice says to remove the key without its command too.
      advice: "Remove this key with `ehosctl ei-recipients keys remove`, then add another one.",
      to_do: [
        Config.command(remove_key_command(name, kid), installation),
        Config.command(add_key_command(name, options), installation)
      ]
    )
  end

  # With the life that was asked for: without it, the key would live 365 days.
  defp add_key_command(name, %{key_file: file, expires_in_days: days}) do
    command = "ehosctl ei-recipients keys add #{Shell.word(name)} --key-file #{Shell.word(file)}"
    if days, do: command <> " --expires-in-days #{days}", else: command
  end

  defp remove_key_command(name, kid),
    do: "ehosctl ei-recipients keys remove #{Shell.word(name)} #{Shell.word(kid)}"

  # What EHOS's sentence leaves out: a recipient added again gets other pseudonyms, so for a key
  # file that was lost the way is another key, not another recipient. The advice says so also where
  # the command cannot be offered, as with a name that holds a backslash.
  defp taken(%{"error" => "taken"}, name, options, opts),
    do:
      Failure.new("",
        advice: "To give the recipient another key, use `ehosctl ei-recipients keys add`.",
        to_do: [
          Config.command(add_key_command(name, options), Keyword.fetch!(opts, :installation))
        ]
      )

  defp taken(_body, _name, _options, _opts), do: nil

  defp two_keys(%{"error" => "two_keys"}, opts),
    do:
      Failure.new("",
        advice: "See the keys:",
        to_do: [Config.command(@look, Keyword.fetch!(opts, :installation))]
      )

  defp two_keys(_body, _opts), do: nil

  defp removed(path, valid?, only, said, opts),
    do:
      Api.write(
        opts,
        {:delete, path, nil},
        [status: 200, key: nil, valid?: valid?, only: only, look: @look],
        said
      )

  # A removal cannot be undone, so it asks first, unless --yes; where nobody can answer, as in a
  # job or a pipe, it sends nothing.
  defp confirmed(_question, _what, true), do: :ok

  defp confirmed(question, what, false) do
    case Terminal.confirm_at_terminal(question) do
      true ->
        :ok

      false ->
        {:error, :invalid, "You did not confirm, so nothing was removed."}

      nil ->
        {:error, :invalid,
         "Nothing was removed: ehosctl asks before it removes #{Refusal.shown(what)}, and " <>
           "nobody can answer here. Answer on a terminal, or give --yes."}
    end
  end

  defp removal(recipient),
    do:
      "Remove the recipient #{Refusal.shown(recipient["name"])} and its keys? EHOS refuses its " <>
        "next read, and you cannot undo this. If you add it again, it gets other pseudonyms, and " <>
        "the installation needs an Enterprise license."

  defp key_removal(recipient, kid),
    do:
      "Remove the key #{Refusal.shown(kid)} of #{Refusal.shown(recipient["name"])}? EHOS " <>
        "refuses the next read with it, and you cannot undo this. The recipient has " <>
        others(recipient, kid, "no other key, so it cannot read until you add one.")

  # The other key that the recipient reads with once `kid` is gone, as EHOS listed its keys before
  # the question, or `none`.
  defp others(recipient, kid, none) do
    live = Enum.filter(recipient["keys"], &(&1["kid"] != kid and live?(&1)))

    case Enum.max_by(live, &ends/1, DateTime, fn -> nil end) do
      nil -> none
      key -> "another key, which ends on #{Output.date(key["notAfter"])}."
    end
  end

  defp live?(key), do: DateTime.after?(ends(key), Clock.current().now())

  defp ends(%{"notAfter" => not_after}) do
    {:ok, at, _offset} = DateTime.from_iso8601(not_after)
    at
  end

  # What EHOS's answers are (eh-os `docs/installation-api.md`); fields a later EHOS adds are
  # dropped. `address` is null, or left out, where the installation does not run the role.
  defp recipient?(%{"id" => id, "name" => name, "keys" => keys} = recipient) when is_list(keys),
    do:
      is_binary(id) and not Api.is_nameless(id) and is_binary(name) and
        (is_nil(recipient["address"]) or is_binary(recipient["address"])) and
        Enum.all?(keys, &key?/1)

  defp recipient?(_recipient), do: false

  defp key?(%{"kid" => kid, "notAfter" => not_after, "addedAt" => added_at}),
    do: is_binary(kid) and not Api.is_nameless(kid) and time?(not_after) and time?(added_at)

  defp key?(_key), do: false

  defp key_file?(%{
         "recipient" => %{"id" => id, "name" => name},
         "roleAddress" => address,
         "notAfter" => not_after,
         "privateJwk" => %{"kid" => kid, "d" => private}
       }),
       do: Enum.all?([id, name, address, kid, private], &text?/1) and time?(not_after)

  defp key_file?(_body), do: false

  defp text?(value), do: is_binary(value) and value != ""

  # Of a key file, what the list shows too: `--json` prints it as it is here.
  defp sayable(key_file),
    do: %{
      recipient: Map.take(key_file["recipient"], ~w(id name)),
      kid: key_file["privateJwk"]["kid"],
      notAfter: key_file["notAfter"],
      roleAddress: key_file["roleAddress"]
    }

  defp time?(at) when is_binary(at),
    do: match?({:ok, _datetime, _offset}, DateTime.from_iso8601(at))

  defp time?(_at), do: false

  defp only(recipient) do
    recipient
    |> Map.take(@fields)
    |> Map.update!("keys", &Enum.map(&1, fn key -> only_key(key) end))
  end

  defp only_key(key), do: Map.take(key, @key_fields)

  @columns ["RECIPIENT", "KEY", "ADDED", "ENDS"]

  defp list([], _installation),
    do:
      Output.outcome(
        :unchanged,
        "No recipients.",
        Output.mentioned([
          "A recipient shows here when an administrator adds it with ",
          {:command, "ehosctl ei-recipients add"},
          "."
        ])
      )

  defp list([recipient | _] = recipients, installation),
    do:
      Output.lines(
        [recipients |> Enum.flat_map(&rows/1) |> Output.table(@columns), ""] ++
          Enum.flat_map(recipients, &no_live_key/1) ++
          [read_at(recipient["address"], installation)]
      )

  defp rows(%{"name" => name, "keys" => []}),
    do: [row(name, Output.none(), Output.none(), Output.none())]

  defp rows(%{"name" => name, "keys" => keys}) do
    for key <- keys do
      ends = Output.date(key["notAfter"])

      row(
        name,
        Refusal.shown(key["kid"]),
        Output.date(key["addedAt"]),
        if(live?(key), do: ends, else: "ended " <> ends)
      )
    end
  end

  # Without a license, EHOS makes no key that ends later than each one the recipient ever had, also a
  # removed one, which no row shows. The shortest key lives a day. A time that ehosctl cannot read
  # leaves the line out alone: refused, it would keep a person from the removal of a key.
  defp no_live_key(%{"keys" => keys, "lastEnd" => last} = recipient) do
    if time?(last) and not Enum.any?(keys, &live?/1),
      do: ["#{Refusal.shown(recipient["name"])} has no live key. #{another_until(last)}"],
      else: []
  end

  defp no_live_key(_recipient), do: []

  defp another_until(last) do
    in_a_day = DateTime.add(Clock.current().now(), 1, :day)

    if DateTime.before?(ends(%{"notAfter" => last}), in_a_day),
      do: "To add one, the installation needs an Enterprise license.",
      else: "Without an Enterprise license, a new key must end by #{Output.date(last)}."
  end

  defp row(name, kid, added, ends),
    do: %{"RECIPIENT" => Refusal.shown(name), "KEY" => kid, "ADDED" => added, "ENDS" => ends}

  # Each recipient has the same address, the role's. The command and the value of the chart are those
  # EHOS names in its own refusal `not_enabled`: `upgrade` changes nothing while the version stays,
  # and `install` refuses an installation with a database of its own.
  defp read_at(nil, installation) do
    off = "The installation does not run the role ei, so no recipient can read. "

    Output.mentioned(
      [
        off <> "The operator turns the role on with ",
        {:command, Config.command("ehosctl install --version VERSION --ei", installation)},
        ", or with the chart value ei.enabled. VERSION is the version of EHOS that runs, which ",
        {:command, Config.command("ehosctl versions", installation)},
        " shows."
      ],
      off <> "The operator turns the role on with --ei, or with the chart value ei.enabled."
    )
  end

  defp read_at(address, _installation),
    do: "The recipients read at #{Refusal.shown(address)}."

  defp key_text(key, secrets, said) do
    {places, warnings} = Output.secrets(secrets)

    values =
      places ++
        [
          {"Key", Refusal.shown(key.kid)},
          {"Ends", Output.date(key.notAfter)},
          {"Role ei", Refusal.shown(key.roleAddress)}
        ]

    Output.lines(said.(key.recipient["name"]) ++ [Output.values(values) | warnings])
  end

  # What was added, as the lines above the values of the new key.
  defp added(name),
    do: [Output.outcome(:done, "Added the recipient #{Refusal.shown(name)} with its first key.")]

  defp another_added(name, [], _opts), do: [Output.outcome(:done, another(name))]

  # At most one other key is live, as EHOS keeps two at most.
  defp another_added(name, [older | _], opts) do
    command =
      Config.command(remove_key_command(name, older["kid"]), Keyword.fetch!(opts, :installation))

    [
      Output.outcome(
        :done,
        another(name),
        Output.mentioned(
          [
            "Once the recipient reads with it, remove the older key with ",
            {:command, command},
            "."
          ],
          "Once the recipient reads with it, remove the older key."
        )
      ),
      ""
    ]
  end

  defp another(name), do: "Added a key to the recipient #{Refusal.shown(name)}."

  defp recipient_removed(recipient),
    do:
      Output.outcome(
        :done,
        "Removed the recipient #{Refusal.shown(recipient["name"])} and its keys.",
        "EHOS refuses its next read."
      )

  # Others can change the keys while the question waits and EHOS answers. So this says what the
  # recipient had, and of now only what is true in any case.
  defp key_removed(key, recipient),
    do:
      Output.outcome(
        :done,
        "Removed the key #{Refusal.shown(key["kid"])} of #{Refusal.shown(recipient["name"])}.",
        "EHOS refuses the next read with it. The recipient had " <>
          others(recipient, key["kid"], "no other key. It cannot read until it has one.")
      )
end
