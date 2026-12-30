defmodule Ehosctl.ServerRestoreKeys do
  @moduledoc """
  `ehosctl server restore-keys FILE`: puts the keys of a recovery kit back into the cluster of an
  installation (T-66), OpenBao's (`Ehosctl.RestoredOpenBao`) and governance's key of second factors
  (`Ehosctl.RestoredSecondFactor`). It restores no data: OpenBao's snapshot and the databases are
  the person's own steps.

  It runs under `ehosctl server` (`c:Ehosctl.Command.mounted/0`), on the platform plane, through the
  kubeconfig that `ehosctl server tunnel` wrote. `age` opens the kit at the terminal, and the keys are
  in memory alone until `kubectl` reads them from a named pipe. Each key has a question of its own,
  whose default is no, and each key that is replaced stays in the cluster.

  It writes neither key while the ids of OpenBao's keys in the kit differ from the cluster's. It
  leaves a Secret of the company's own alone, and prints the commands that write it. It never writes
  the pseudonym key of the role `ei`, and says when its Secret does not hold the key of the kit (T-67).
  The exit code is 0 only when each key of the kit is in place and nothing says that it is wrong.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Failure
  alias Ehosctl.InstallationCopy
  alias Ehosctl.KeySecret
  alias Ehosctl.NamedPipe
  alias Ehosctl.Output
  alias Ehosctl.OwnKeyCommands
  alias Ehosctl.PlatformReport
  alias Ehosctl.RestoredKey
  alias Ehosctl.RestoredOpenBao
  alias Ehosctl.RestoredSecondFactor
  alias EhosPlatform.Install
  alias EhosPlatform.RecoveryKey

  @header "age-encryption.org/v1\n"
  @no_data "ehosctl restored no data."

  @impl Ehosctl.Command
  def name, do: :"restore-keys"

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Put the keys of a recovery kit back into the cluster of an installation."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Put OpenBao's key and the key of second factors of a recovery kit back into the cluster. " <>
          "age asks for the passphrase of the kit at the terminal. ehosctl asks before it writes " <>
          "each key, and keeps each key that it replaces in the cluster. It restores no data. It " <>
          "works through the tunnel that ehosctl server tunnel opens.",
      args: [
        file: [
          value_name: "FILE",
          required: true,
          help: "The recovery kit that ehosctl server recovery-kit wrote."
        ]
      ],
      options: [
        installation: [
          long: "--installation",
          value_name: "NAME",
          help:
            "The installation whose keys are put back. By default EHOSCTL_INSTALLATION, else the " <>
              "current installation, else the only server on this computer, else trial."
        ],
        ssh_key: [
          long: "--ssh-key",
          value_name: "PATH",
          help:
            "The private key to log in to the server with. ehosctl needs it only when OpenBao's " <>
              "Secret is not in the cluster. By default the key that `up` recorded, else " <>
              "~/.ssh/ehos_oci."
        ]
      ],
      flags: Output.json_flag()
    ]

  @doc """
  Puts the keys in the file `FILE` back into the installation `--installation` names. `opts` are
  what `Ehosctl.Server` takes.
  """
  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    file = parsed.args.file

    with :ok <- at_terminal(),
         :ok <- kit_file(file),
         {:ok, name} <- Ehosctl.Server.installation(parsed.options[:installation], opts),
         # Read before age asks, so that a closed tunnel does not cost a passphrase.
         {:ok, _names} <- failed(names(name, opts)),
         {:ok, age} <- Ehosctl.Age.executable("open the file"),
         {:ok, kit} <- opened(age, file) do
      # T-54: age waits before the lock is taken. The questions wait under it (T-66), since what
      # they say has to hold until the key is written.
      Ehosctl.Server.with_lock(Ehosctl.Server.home(opts), name, fn ->
        restored(name, kit, parsed, opts)
      end)
    end
  end

  defp at_terminal do
    if Ehosctl.Terminal.can_ask?(),
      do: :ok,
      else:
        {:error, :invalid,
         "This command asks for a passphrase and before it writes each key, so it runs only at a " <>
           "terminal. ehosctl changed nothing."}
  end

  # A kit is encrypted with a passphrase, which age writes in the header as `scrypt`.
  # sobelow_skip ["Traversal.FileModule"]
  defp kit_file(file) do
    case File.open(file, [:read, :binary], &IO.binread(&1, 4096)) do
      {:ok, @header <> header} ->
        if String.contains?(header, "-> scrypt "), do: :ok, else: not_a_kit(file)

      {:ok, _other} ->
        not_a_kit(file)

      {:error, reason} ->
        {:error, :invalid,
         "ehosctl cannot read #{file}: #{:file.format_error(reason)}. ehosctl changed nothing."}
    end
  end

  defp not_a_kit(file),
    do:
      {:error, :invalid,
       "#{file} is not a recovery kit: `ehosctl server recovery-kit` encrypts one with a " <>
         "passphrase. ehosctl changed nothing."}

  defp opened(age, file) do
    read =
      NamedPipe.read(InstallationCopy.max_packed_bytes(), fn pipe ->
        Ehosctl.Runner.current().foreground(age, ["-d", "-o", pipe, file], [])
      end)

    case read do
      {:ok, 0, {:ok, packed}} ->
        unpacked(InstallationCopy.unpack_kit(packed))

      {:ok, 0, {:error, :too_large}} ->
        unpacked(InstallationCopy.too_large())

      {:ok, 0, {:error, reason}} ->
        {:error, :failed,
         "ehosctl cannot read what age opened: #{:file.format_error(reason)}. ehosctl changed " <>
           "nothing."}

      {:ok, status, _read} ->
        {:error, :failed,
         "age stopped with status #{status}: the file did not open. Check the passphrase. " <>
           "ehosctl changed nothing."}

      {:error, message} ->
        {:error, :failed, Failure.added(message, " ehosctl changed nothing.")}
    end
  end

  defp unpacked({:ok, manifest, _entries, keys}),
    do: {:ok, %{installation: manifest["installation"], keys: keys}}

  defp unpacked({:error, message}),
    do: {:error, :failed, message <> " ehosctl changed nothing."}

  # A change of the role `ei` that failed, or a name of its Secret that nobody can read, must not
  # keep OpenBao's key out: with OpenBao sealed, nobody can finish that change.
  defp names(name, opts, limit \\ []) do
    read = cluster(name, opts) ++ [same: RestoredKey.names()] ++ limit

    with {:error, message} <- Install.recovery_key_secrets(read),
         do: {:error, message |> PlatformReport.failure() |> sentence()}
  end

  # The names are read again while the installation's Lease is held, which stops every install
  # and backup, so Helm must not wait there on a tunnel that no longer answers.
  defp within_a_minute do
    clock = Ehosctl.Clock.current()
    [clock: clock, deadline: clock.monotonic() + 60_000]
  end

  defp cluster(name, opts), do: Ehosctl.Install.platform_options(name, opts)

  # `EhosPlatform`'s messages end with no full stop.
  defp sentence(message) do
    said = Failure.sentence(message)
    if String.ends_with?(said, [".", "!", "?"]), do: said, else: said <> "."
  end

  defp failed({:error, message}), do: {:error, :failed, message <> " ehosctl changed nothing."}
  defp failed(answer), do: answer

  defp restored(name, kit, parsed, opts) do
    with {:ok, names} <- failed(names(name, opts)),
         {:ok, target} <- failed(target(name, opts)) do
      run = %{
        installation: name,
        file: Path.expand(parsed.args.file),
        target: target,
        names: names,
        kit: kit,
        server: fn -> server(name, parsed, opts) end,
        names_again: fn -> names(name, opts, within_a_minute()) end,
        opts: opts
      }

      with :ok <- same_ids(run), do: run |> parts() |> answer(name)
    end
  end

  defp target(name, opts) do
    with {:error, message} <- Install.lease_target(cluster(name, opts)),
         do: {:error, message |> PlatformReport.failure() |> sentence()}
  end

  # What reaches the server over SSH. A failure there is a key that cannot be read on the server,
  # which the question says.
  defp server(name, parsed, opts) do
    case Ehosctl.Server.platform_opts(name, parsed, opts) do
      {:ok, server} -> server
      {:error, _kind, _message} -> Ehosctl.Server.local_opts(name, parsed, opts)
    end
  end

  # OpenBao finds a key by its id, and one with another id leaves it sealed. A Secret of the
  # company's own gets this refusal too, since the ids are EHOS's.
  defp same_ids(run) do
    kit = {id(run.kit, "openbao-current"), id(run.kit, "openbao-previous")}
    cluster = {run.names.current_id, run.names.previous_id}
    if kit == cluster, do: :ok, else: other_ids(run, kit, cluster)
  end

  defp id(kit, name), do: Enum.find_value(kit.keys, &(&1.name == name && &1.id))

  defp other_ids(run, kit, cluster) do
    with {:ok, there?} <- failed(there?(run, run.names.seal)) do
      {:error, :failed,
       Failure.new(
         "The ids of OpenBao's keys in the recovery kit are not the ids that EHOS has. ehosctl " <>
           "changed nothing.",
         reason:
           "The kit has #{ids(kit)}. The installation #{run.installation} has #{ids(cluster)}. " <>
             "OpenBao finds a key by its id." <> lacks_id(run) <> only_copy(there?, :openbao),
         advice:
           "First put the keys in, then set the ids: an id with no key keeps OpenBao from " <>
             "starting. Do not restart OpenBao in between. The command below puts the keys in, " <>
             "and age asks for the passphrase for each. Then set `secrets.seal.currentKeyId` and " <>
             "`secrets.seal.previousKeyId` of the Helm release ehos to the ids of the kit, in one " <>
             "change with --set-string, which restarts OpenBao. Then run this command again for the key of second " <>
             "factors:",
         to_do: [OwnKeyCommands.openbao(run, run.names.seal, there?)]
       )}
    end
  end

  defp ids({current, previous}),
    do:
      "the current key #{current} and #{if previous, do: "the previous key #{previous}", else: "no id of a previous key"}"

  defp lacks_id(run) do
    if Enum.any?(run.kit.keys, &match?(%{name: "openbao-previous", id: nil}, &1)),
      do:
        " The kit also holds a previous key with no id, so the id of its current key can be " <>
          "wrong: make sure of both ids before you set them.",
      else: ""
  end

  defp only_copy(true, _key), do: ""

  defp only_copy(false, :openbao),
    do:
      " OpenBao's Secret is not in the cluster, and OpenBao's pod can hold the last copy of its " <>
        "key, which a new Secret writes over. Copy that key first, as the page of this command says."

  defp only_copy(false, :second_factor),
    do:
      " The Secret is not in the cluster, and governance can hold the last copy of its key. Do not " <>
        "restart governance before you are sure of the kit."

  defp there?(run, secret) do
    with {:ok, read} <- KeySecret.read(run.target, secret), do: {:ok, read != nil}
  end

  # The parts in order, until one fails: what a failure leaves is for a person to read first.
  defp parts(run) do
    Enum.reduce_while(kinds(run), {[], nil}, fn key, {parts, nil} ->
      case part(key, run) do
        {:ok, part} -> {:cont, {parts ++ [part], nil}}
        {:error, message} -> {:halt, {parts, message}}
      end
    end)
  end

  # A kit holds the pseudonym key only where the installation had one.
  defp kinds(run) do
    if RestoredKey.fields(run, :ei_pseudonym) == %{},
      do: [:openbao, :second_factor],
      else: [:openbao, :second_factor, :ei_pseudonym]
  end

  defp part(:ei_pseudonym, run), do: pseudonym(run)

  defp part(key, run) do
    if own?(key, run.names), do: own(key, run), else: module(key).run(run)
  end

  # T-67: only a person knows whether the kit's key is the one that EHOS took last. One that leaked
  # must not go back, and EHOS takes it with no refusal on a database from before the first read.
  defp pseudonym(%{names: %{pseudonym: :unreadable}} = run),
    do: {:ok, %{pseudonym_part(nil) | said: [pseudonym_not_found(first(run.names.ei, nil))]}}

  defp pseudonym(run) do
    name = run.names.pseudonym
    part = pseudonym_part(name)

    with {:ok, secret} <- KeySecret.read(run.target, name) do
      if RestoredKey.holds?(secret, RestoredKey.fields(run, :ei_pseudonym)),
        do: {:ok, %{part | result: :unchanged, said: [pseudonym_in_place(name)]}},
        else: {:ok, %{part | said: [pseudonym_refused(name, first(run.names.ei, secret))]}}
    end
  end

  defp pseudonym_part(name),
    do: %{key: :ei_pseudonym, secret: name, result: :refused, kept: [], said: [], to_do: []}

  defp pseudonym_in_place(name),
    do:
      "The Secret #{KeySecret.place(name)} holds the pseudonym key of the kit already. The role " <>
        "ei reads it only when it starts."

  defp pseudonym_refused(name, first),
    do:
      "The Secret #{KeySecret.place(name)} does not hold the pseudonym key of the kit. This " <>
        "command does not write that key, because it cannot see which key EHOS took last. " <>
        "#{first} The page of `ehosctl server recovery-kit` says how to put the key of the kit " <>
        "back by hand. If you replaced that key on purpose, do not put it back."

  # A name such as `Our_Pseudonyms`, which Helm keeps in the values and no Secret can have.
  defp pseudonym_not_found(first),
    do:
      "ehosctl cannot read which Secret the role ei takes the pseudonym key from, so it did not " <>
        "look for the key of the kit there. This command does not write that key. #{first} The " <>
        "page of `ehosctl server recovery-kit` says how to put the key of the kit back by hand, " <>
        "and how to name its Secret with Helm. If you replaced that key on purpose, do not put it " <>
        "back."

  # What to do about the role before the key: `ei?` says whether it runs, and `secret` is what it
  # reads the key from. A role with another key takes the reads of its recipients. With no key
  # there, its pods can hold the last copy of one, which an install removes with them, as
  # `EhosPlatform.RecoveryKey.lacking/1` says.
  defp first(false, _secret),
    do: "If EHOS took the key of the kit last, keep the role ei off until that key is back."

  defp first(true, secret) do
    if key?(secret),
      do:
        "If EHOS took the key of the kit last, turn the role ei off until that key is back, as " <>
          "the page of `ehosctl install` says.",
      else:
        "The pods of the role ei can be the only place that still has it. Copy it from there " <>
          "first, as the page of this command says. Before that, do not stop or restart the " <>
          "role, and do not run `ehosctl install`, `ehosctl upgrade` or `helm upgrade`. Do not " <>
          "change the list of databases outside the installation either."
  end

  defp key?(%{data: %{"key" => key}}), do: RecoveryKey.pseudonym?(key)
  defp key?(_no_key), do: false

  defp module(:openbao), do: RestoredOpenBao
  defp module(:second_factor), do: RestoredSecondFactor

  defp own?(key, names), do: secret(key, names) != secret(key, Install.chart_key_secrets())

  defp secret(:openbao, names), do: names.seal
  defp secret(:second_factor, names), do: names.second_factor

  defp own(key, run) do
    name = secret(key, run.names)

    with {:ok, secret} <- KeySecret.read(run.target, name) do
      part = %{key: key, secret: name, result: :refused, kept: [], said: [], to_do: []}

      if RestoredKey.holds?(secret, RestoredKey.fields(run, key)),
        do: {:ok, %{part | result: :unchanged, said: [own_in_place(key, name)]}},
        else: {:ok, own_refused(part, run, secret != nil)}
    end
  end

  defp own_in_place(key, name),
    do:
      "Your own Secret #{KeySecret.place(name)} holds #{label(key)} of the kit already. ehosctl did " <>
        "not check what uses it, which reads the key only when it starts."

  defp own_refused(part, run, there?) do
    %{
      part
      | said: [
          "Your own Secret #{KeySecret.place(part.secret)} is where EHOS reads #{label(part.key)}, " <>
            "and it does not hold the key of the kit. ehosctl does not write it." <>
            only_copy(there?, part.key)
        ],
        to_do: [own_command(part.key, run, part.secret, there?)]
    }
  end

  defp own_command(:openbao, run, name, there?), do: OwnKeyCommands.openbao(run, name, there?)

  defp own_command(:second_factor, run, name, there?),
    do: OwnKeyCommands.second_factor(run, name, there?)

  defp label(:openbao), do: "OpenBao's key"
  defp label(:second_factor), do: "the key of second factors"

  defp answer({parts, nil}, name) do
    if Enum.all?(parts, &RestoredKey.in_place?/1),
      do: {:ok, %{text: text(parts, name), json: json(parts, name)}},
      else: not_in_place(parts, name, nil)
  end

  defp answer({parts, message}, name), do: not_in_place(parts, name, message)

  defp not_in_place(parts, name, message) do
    said =
      ["ehosctl did not put every key of the recovery kit in place in #{name}."] ++
        Enum.flat_map(parts, & &1.said) ++
        [message] ++ kept_said(kept(parts)) ++ no_data(parts, message)

    {:error, :failed,
     Failure.new(said |> Enum.reject(&is_nil/1) |> Enum.join(" "),
       advice: advice(parts),
       to_do: Enum.flat_map(parts, & &1.to_do)
     ), json(parts, name)}
  end

  # With a kit that holds the pseudonym key, a new server gets this answer first: the keys that the
  # command writes are in place, and the data is next, as after exit code 0.
  defp no_data(parts, nil) do
    written = Enum.reject(parts, &(&1.key == :ei_pseudonym))
    if Enum.all?(written, &RestoredKey.in_place?/1), do: [@no_data <> " " <> data()], else: []
  end

  defp no_data(_parts, _message), do: []

  defp advice(parts) do
    if Enum.any?(parts, &(&1.to_do != [])),
      do:
        "Each command below writes one Secret, and writes no key to a file. OpenBao and governance " <>
          "read a key only when they start. The page of this command says when to restart them:"
  end

  defp kept(parts), do: Enum.flat_map(parts, & &1.kept)

  defp kept_said([]), do: []

  defp kept_said(kept),
    do: [
      "ehosctl kept what it replaced in #{Enum.map_join(kept, " and ", &KeySecret.place/1)}.",
      keeper()
    ]

  defp keeper,
    do:
      "A key that was replaced still opens the snapshots and the copies of the database from its " <>
        "time. The installation administrator removes its Secret when the company keeps none of them."

  # The words of the command: how each key ended, and where the ones it replaced are.
  defp text(parts, name) do
    Output.lines(
      [Output.outcome(ending(parts), outcome(parts, name))] ++
        Enum.map(parts, &["  ", said(&1)]) ++
        no_pseudonym(parts) ++
        kept_values(kept(parts)) ++
        ["", Output.warning(@no_data, data())]
    )
  end

  # The kit can be from before the role first ran, or from when the key was missing (T-67), and the
  # chart gives a new server another key.
  defp no_pseudonym(parts) do
    if Enum.any?(parts, &(&1.key == :ei_pseudonym)),
      do: [],
      else: [
        "  The kit holds no pseudonym key of the role ei. If that role ran before, another kit " <>
          "can hold its key, and the page of this command says when you need it."
      ]
  end

  defp said(part), do: part.said |> Enum.reject(&is_nil/1) |> Enum.join(" ")

  defp ending(parts),
    do: if(Enum.all?(parts, &(&1.result == :unchanged)), do: :unchanged, else: :done)

  defp outcome(parts, name) do
    if ending(parts) == :unchanged,
      do: "#{name} has the keys of the recovery kit already.",
      else: "The keys of the recovery kit are in #{name}."
  end

  defp kept_values([]), do: []

  defp kept_values(kept),
    do: [
      "",
      Output.warning(
        "The cluster keeps each key that ehosctl replaced.",
        Enum.map_join(kept, "\n", &KeySecret.place/1) <> "\n" <> keeper()
      )
    ]

  defp data,
    do:
      "Restore OpenBao's snapshot and the databases by hand, as the installation guide of EHOS says. " <>
        "Keep the recovery kit."

  # The names of Secrets and how each ended. Neither a key nor its hash.
  defp json(parts, name),
    do: %{
      "installation" => name,
      "keys" =>
        Enum.map(parts, fn part ->
          %{
            "name" => word(part.key),
            "secret" => part.secret && KeySecret.place(part.secret),
            "result" => word(part.result),
            "kept" => Enum.map(part.kept, &KeySecret.place/1)
          }
        end)
    }

  defp word(atom), do: atom |> Atom.to_string() |> String.replace("_", "-")
end
