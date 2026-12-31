defmodule Ehosctl.ServerRestoreKeys do
  @moduledoc """
  `ehosctl server restore-keys FILE`: puts the keys of a recovery kit back into the cluster of an
  installation (T-69), OpenBao's (`Ehosctl.RestoredOpenBao`) and governance's key of second factors
  (`Ehosctl.RestoredSecondFactor`). It restores no data: OpenBao's snapshot and the databases are
  the person's own steps.

  It runs under `ehosctl server` (`c:Ehosctl.Command.mounted/0`), on the platform plane, through the
  kubeconfig that `ehosctl server tunnel` wrote. `age` opens the kit at the terminal, and the keys are
  in memory alone until `kubectl` reads them from a named pipe. Each key has a question of its own,
  whose default is no, and each key that is replaced stays in the cluster.

  Where no revision of EHOS is deployed, it writes each key where EHOS reads it once it is
  installed again (`EhosPlatform.Install.next_key_secrets/1`), restarts nothing, and names that
  step. It does not write OpenBao's key while the ids of its keys in the kit differ from those EHOS
  reads, and it leaves a Secret of the company's own alone: for each, it prints the commands that
  write it. The exit code is 0 only when each key of the kit is in place and nothing says that it
  is wrong.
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
  alias EhosPlatform.Shell

  @header "age-encryption.org/v1\n"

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
         {:ok, _names, _readers} <- failed(names(name, opts)),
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

  defp names(name, opts, limit \\ []) do
    with {:error, message} <- Install.next_key_secrets(cluster(name, opts) ++ limit),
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
    with {:ok, names, readers} <- failed(names(name, opts)),
         {:ok, target} <- failed(target(name, opts)) do
      run = %{
        installation: name,
        file: Path.expand(parsed.args.file),
        target: target,
        names: names,
        readers: readers,
        kit: kit,
        record: record(readers, name, opts),
        server: fn -> server(name, parsed, opts) end,
        names_again: fn -> names(name, opts, within_a_minute()) end,
        opts: opts
      }

      run |> parts() |> answer(run)
    end
  end

  # T-69: where EHOS is not installed, the record of the last kit is the one check of the kit.
  defp record(:deployed, _name, _opts), do: :not_read

  defp record(_readers, name, opts) do
    with {:error, message} <- EhosPlatform.RecoveryKey.recorded(cluster(name, opts)),
         do: {:error, message |> PlatformReport.failure() |> sentence()}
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
  # company's own gets this refusal too, since the ids are EHOS's. T-69: the key of second factors
  # has no id, so it is still asked for.
  defp ids(run) do
    kit = {id(run.kit, "openbao-current"), id(run.kit, "openbao-previous")}
    {kit, {run.names.current_id, run.names.previous_id}}
  end

  defp id(kit, name), do: Enum.find_value(kit.keys, &(&1.name == name && &1.id))

  defp same_ids?(run), do: match?({same, same}, ids(run))

  defp other_ids(run) do
    {kit, cluster} = ids(run)

    with {:ok, there?} <- there?(run, run.names.seal) do
      {:ok,
       %{
         key: :openbao,
         secret: run.names.seal,
         result: :refused,
         kept: [],
         said: [
           "The ids of OpenBao's keys in the recovery kit are not the ids that EHOS reads, so " <>
             "ehosctl did not change OpenBao's key. The kit has #{ids_said(kit)}. " <>
             "#{readers_said(run)} #{ids_said(cluster)}. OpenBao finds a key by its id." <>
             lacks_id(run) <> only_copy(there?, :openbao),
           ids_order(run)
         ],
         to_do: [OwnKeyCommands.openbao(run, run.names.seal, there?)]
       }}
    end
  end

  defp readers_said(%{readers: :deployed} = run), do: "The installation #{run.installation} has"
  defp readers_said(%{readers: :install}), do: "`ehosctl install` gives OpenBao"

  defp readers_said(%{readers: {_step, revision}}),
    do: "Revision #{revision} of Helm, from which EHOS is installed again, gives OpenBao"

  defp ids_order(%{readers: :deployed}),
    do:
      "First put the keys in, then set the ids: an id with no key keeps OpenBao from starting. " <>
        "Do not restart OpenBao in between. The command below puts the keys in, and age asks for " <>
        "the passphrase for each. Then set `secrets.seal.currentKeyId` and " <>
        "`secrets.seal.previousKeyId` of the Helm release ehos to the ids of the kit, in one " <>
        "change with --set-string, which restarts OpenBao."

  defp ids_order(_not_installed),
    do:
      "First put the keys in: the command below does, and age asks for the passphrase for each. " <>
        "Then install the Helm release ehos with `secrets.seal.currentKeyId` and " <>
        "`secrets.seal.previousKeyId` set to the ids of the kit, with --set-string: " <>
        "`ehosctl install` gives OpenBao no other ids."

  defp ids_said({current, previous}),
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
    Enum.reduce_while([:openbao, :second_factor], {[], nil}, fn key, {parts, nil} ->
      case part(key, run) do
        {:ok, part} -> {:cont, {parts ++ [part], nil}}
        {:error, message} -> {:halt, {parts, message}}
      end
    end)
  end

  defp part(key, run) do
    cond do
      # The ids are read from the values whoever holds the Secret: the kit's bytes under another id
      # do not open OpenBao's data.
      key == :openbao and not same_ids?(run) -> other_ids(run)
      own?(key, run.names) -> own(key, run)
      RestoredKey.installed?(run) -> module(key).run(run)
      true -> recorded(key, run)
    end
  end

  # T-69: with no EHOS to test a key, a key that the record of the last kit names stays.
  defp recorded(key, run) do
    name = secret(key, run.names)

    with {:ok, secret} <- KeySecret.read(run.target, name) do
      if RestoredKey.contradicted?(run, key, secret),
        do: {:ok, contradicted(key, run, name)},
        else: module(key).run(run)
    end
  end

  defp contradicted(key, %{record: {:ok, recorded}}, name),
    do: %{
      key: key,
      secret: name,
      result: :refused,
      kept: [],
      said: [
        "The Secret #{KeySecret.place(name)} holds #{label(key)} that the cluster's record of the " <>
          "last recovery kit names, written on #{RestoredKey.recorded_at(recorded)}, and the kit " <>
          "holds another: the kit is most likely not the last one. ehosctl did not change the " <>
          "key. If you know that the record is older than the key, change the Secret by hand, " <>
          "and run this command again."
      ],
      to_do: []
    }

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

  defp answer({parts, nil}, run) do
    if Enum.all?(parts, &RestoredKey.in_place?/1),
      do: {:ok, %{text: text(parts, run), json: json(parts, run)}},
      else: not_in_place(parts, run, nil)
  end

  defp answer({parts, message}, run), do: not_in_place(parts, run, message)

  defp not_in_place(parts, run, message) do
    said =
      ["ehosctl did not put every key of the recovery kit in place in #{run.installation}."] ++
        Enum.flat_map(parts, & &1.said) ++
        [message] ++ kept_said(kept(parts)) ++ [next_step(parts, run)]

    {:error, :failed,
     Failure.new(said |> Enum.reject(&is_nil/1) |> Enum.join(" "),
       advice: advice(parts),
       to_do: Enum.flat_map(parts, & &1.to_do)
     ), json(parts, run)}
  end

  # A part that the next step could lose a key for holds it back.
  defp next_step(parts, run) do
    if Enum.any?(parts, &Map.get(&1, :holds_next_step, false)), do: nil, else: next_step(run)
  end

  # T-69: the step that installs EHOS again, whose OpenBao and governance read the keys.
  defp next_step(%{readers: :deployed}), do: nil

  defp next_step(%{readers: :install} = run),
    do:
      "EHOS is not installed." <>
        Output.mentioned(
          [
            " Install it with ",
            {:command, install(run)},
            ", which says whether to roll back instead"
          ],
          " Install it with ehosctl install, which says whether to roll back instead"
        ) <> ": OpenBao and governance read the keys when they start, and only that tests them."

  defp next_step(%{readers: {:rollback, revision}}),
    do:
      "EHOS is not installed, and its last revision of Helm, #{revision}, names other Secrets or " <>
        "ids of keys than `ehosctl install` gives. Roll the Helm release ehos back to revision " <>
        "#{revision}, as `ehosctl install` says: OpenBao and governance read the keys when they " <>
        "start, and only that tests them."

  defp next_step(%{readers: {:uninstall, revision}} = run),
    do:
      "An uninstall of EHOS, revision #{revision} of Helm, did not end." <>
        Output.mentioned(
          [" End it with ", {:command, helm(run, ["uninstall", "ehos", "--keep-history"])}],
          " End the uninstall of the Helm release ehos, and keep its history"
        ) <>
        ", which keeps the Secrets." <>
        Output.mentioned(
          [" Then run ", {:command, install(run)}, ", which says whether to roll back instead."],
          " Then install EHOS with ehosctl install, which says whether to roll back instead."
        ) <> " OpenBao and governance read the keys when they start, and only that tests them."

  # The installation the restore read: the current one can be another.
  defp install(run), do: "ehosctl install --installation #{Shell.word(run.installation)}"

  # The installation's own cluster: Helm's current context can be another installation's.
  defp helm(%{target: target}, args) do
    config = if target.kubeconfig, do: ["--kubeconfig", Shell.word(target.kubeconfig)], else: []
    context = ["--kube-context", Shell.word(target.context), "-n", "ehos-system"]
    Enum.join(["helm" | config] ++ context ++ args, " ")
  end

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
  defp text(parts, run) do
    Output.lines(
      [Output.outcome(ending(parts), outcome(parts, run.installation))] ++
        Enum.map(parts, &["  ", said(&1)]) ++
        kept_values(kept(parts)) ++
        next_values(next_step(parts, run)) ++
        ["", Output.warning("ehosctl restored no data.", data())]
    )
  end

  defp next_values(nil), do: []
  defp next_values(step), do: ["", Output.warning("EHOS is not installed yet.", step)]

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
  defp json(parts, run),
    do: %{
      "installation" => run.installation,
      "installed" => RestoredKey.installed?(run),
      "keys" =>
        Enum.map(parts, fn part ->
          %{
            "name" => word(part.key),
            "secret" => KeySecret.place(part.secret),
            "result" => word(part.result),
            "kept" => Enum.map(part.kept, &KeySecret.place/1)
          }
        end)
    }

  defp word(atom), do: atom |> Atom.to_string() |> String.replace("_", "-")
end
