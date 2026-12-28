defmodule Ehosctl.ServerRecoveryKit do
  @moduledoc """
  `ehosctl server recovery-kit --installation NAME`: writes the recovery kit of an installation,
  one file from which the company that owns it can restore it (T-64). The file holds what
  `ehosctl server export` packs, the state passphrase, and the keys that the cluster uses:
  OpenBao's, governance's key of second factors and the pseudonym key of the role `ei`, if the
  cluster has one. `age` encrypts it with a passphrase that it asks for at the terminal.

  It runs under `ehosctl server` (`c:Ehosctl.Command.mounted/0`), on the platform plane: it reads the
  keys through the kubeconfig that `ehosctl server tunnel` wrote (`EhosPlatform.RecoveryKey.read/1`),
  and refuses when one is missing, so that no kit silently lacks a key. An installation can do
  without the pseudonym key, so a kit without it says so. Where the key must be there, the command
  warns, and writes that kit over no other file (T-67).

  A key is in memory alone until `age` has encrypted it (`Ehosctl.SealedCopy`), and no output names
  more of it than its id.

  Once the file is whole, it records in the cluster the hash of each key in it and the date
  (`EhosPlatform.RecoveryKey.record/3`). When that fails, the kit is good all the same, and a
  warning says that the record is missing. It holds the installation's lock
  (`Ehosctl.Server.with_lock/3`), so that no `up`, `down` or `adopt` changes the state meanwhile.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Failure
  alias Ehosctl.InstallationCopy
  alias Ehosctl.Output
  alias Ehosctl.PlatformReport
  alias Ehosctl.SealedCopy
  alias EhosPlatform.RecoveryKey
  alias EhosPlatform.Shell

  @impl Ehosctl.Command
  def name, do: :"recovery-kit"

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Write the encrypted file from which the company restores the installation."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Write one encrypted file for the company that owns the installation. It holds a copy " <>
          "of the installation, its state passphrase, OpenBao's key, the key of second " <>
          "factors and, if the role ei has one, the pseudonym key. age asks for a passphrase of " <>
          "the file at the terminal. The command reads " <>
          "the keys through the tunnel that ehosctl server tunnel opens.",
      options: [
        installation: [
          long: "--installation",
          value_name: "NAME",
          help:
            "The installation of the kit. By default EHOSCTL_INSTALLATION, else the current " <>
              "installation, else the only server on this computer, else trial."
        ],
        output: [
          long: "--output",
          value_name: "PATH",
          help:
            "The file to write. By default ehos-<NAME>-recovery-kit-<date>.age in this directory."
        ]
      ],
      flags:
        [
          force: [
            long: "--force",
            help:
              "Write over the file if it is there. Each key that only that file holds is then lost."
          ]
        ] ++ Output.json_flag()
    ]

  @doc """
  Writes the recovery kit of the installation `--installation` names. `opts` are what
  `Ehosctl.Server` takes.
  """
  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    with :ok <- at_terminal(parsed.flags.json),
         {:ok, name} <- Ehosctl.Server.installation(parsed.options[:installation], opts),
         {:ok, output} <-
           SealedCopy.output(
             parsed.options.output,
             "ehos-#{name}-recovery-kit",
             parsed.flags.force
           ) do
      home = Ehosctl.Server.home(opts)
      Ehosctl.Server.with_lock(home, name, fn -> written(name, home, output, parsed, opts) end)
    end
  end

  # age prints a passphrase that it makes itself, so what it prints must not go to a file or a log.
  defp at_terminal(json?) do
    terminal = Ehosctl.Terminal.current()
    shown? = if json?, do: terminal.error_terminal?(), else: terminal.output_terminal?()

    if shown?,
      do: :ok,
      else:
        {:error, :invalid,
         "This command asks for a passphrase, and can print one, so it runs only " <>
           "at a terminal. Do not redirect its " <>
           "#{if json?, do: "standard error", else: "output"}. ehosctl wrote no recovery kit."}
  end

  defp written(name, home, output, parsed, opts) do
    dir = Path.join(home, name)
    cluster = cluster(name, home, opts)

    with {:ok, passphrase} <- SealedCopy.passphrase(name, opts),
         :ok <-
           SealedCopy.opens(
             name,
             parsed,
             "writes a recovery kit",
             Keyword.put(opts, :passphrase, passphrase)
           ),
         {:ok, keys, lacking} = read <- keys(cluster),
         :ok <- not_over(output, lacking),
         {:ok, age} <- Ehosctl.Age.executable("encrypt the file"),
         # A kit does not take the state from the folder that owns it.
         manifest = SealedCopy.manifest(dir, name, passphrase, false),
         {:ok, packed} <- packed(dir, name, manifest, keys),
         :ok <-
           SealedCopy.write(
             packed,
             age,
             sealed(parsed.flags.json),
             output,
             parsed.flags.force,
             fn -> same_keys(read, cluster) end
           ) do
      {:ok,
       result(%{
         name: name,
         output: output,
         keys: keys,
         lacking: lacking,
         owns?: SealedCopy.owns_state?(SealedCopy.place(dir)),
         record: recorded(keys, manifest["exported_at"], cluster)
       })}
    end
  end

  # What `EhosPlatform.RecoveryKey` takes to reach the cluster, as `ehosctl server invite` does.
  defp cluster(name, home, opts),
    do: [
      name: name,
      home: home,
      runner: Keyword.get(opts, :runner, Ehosctl.PlatformRunner),
      server_command: "ehosctl server",
      name_option: "--installation",
      name_in_commands: true
    ]

  defp keys(cluster) do
    with {:error, message} <- RecoveryKey.read(cluster),
         do:
           {:error, :failed,
            message
            |> PlatformReport.failure()
            |> stopped()
            |> Failure.added(" ehosctl wrote no recovery kit.")}
  end

  # With `--force`: the file that is there can be the one kit with the key that this one lacks.
  # sobelow_skip ["Traversal.FileModule"]
  defp not_over(output, lacking) do
    if lacking && File.exists?(output),
      do:
        {:error, :invalid,
         Failure.new("#{output} is there. ehosctl wrote no recovery kit.",
           reason:
             "The cluster does not have the pseudonym key of the role ei, so a new kit does not " <>
               "hold it. The file that is there can hold it.",
           advice: "Give another --output."
         )},
      else: :ok
  end

  # age waits for a person, and an install or an upgrade can give EHOS another key meanwhile: the
  # keys are read again last before the file takes its name. `read` is what `keys/1` gave first,
  # what it said of a key that is missing too: the role ei can start or stop meanwhile.
  defp same_keys(read, cluster) do
    case keys(cluster) do
      ^read ->
        :ok

      {:ok, _keys, _lacking} ->
        {:error, :failed,
         "A key of the installation changed while this command ran. ehosctl wrote no recovery " <>
           "kit. When no install or upgrade of EHOS runs, run the command again."}

      refused ->
        refused
    end
  end

  # `EhosPlatform`'s messages end with no full stop.
  defp stopped(message) do
    if message |> Failure.said() |> String.ends_with?([".", "!", "?"]),
      do: message,
      else: Failure.added(message, ".")
  end

  defp packed(dir, name, manifest, keys) do
    with {:error, message} <- InstallationCopy.pack_kit(dir, name, manifest, keys),
         do: {:error, :failed, message <> " ehosctl wrote no recovery kit."}
  end

  # age prints the passphrase that it makes when the person gives none, which has no place in the
  # JSON.
  defp sealed(true = _json?), do: :passphrase_on_stderr
  defp sealed(_words), do: :passphrase

  # The time is the manifest's, so the record names the file it is of.
  defp recorded(keys, written_at, cluster) do
    {:ok, written_at, 0} = DateTime.from_iso8601(written_at)

    with {:error, message} <- RecoveryKey.record(keys, written_at, cluster),
         do: {:error, message |> PlatformReport.failure() |> stopped() |> Failure.sentence()}
  end

  defp result(kit) do
    warnings =
      old_state(kit.owns?) ++
        unfinished(kit.keys) ++ without_pseudonym(kit.lacking) ++ warnings(kit.record)

    %{text: text(kit), json: json(kit, warnings), warnings: warnings}
  end

  defp old_state(true), do: []

  defp old_state(false),
    do: [
      {"The state in the recovery kit can be old.",
       "This computer does not own the state of the server. The person who owns the state can " <>
         "write a newer kit."}
    ]

  # The Secret is written before the ids are set, and an `ehosctl` without them sets the first id
  # again, so a previous key with no id can mean that the current one has the wrong id.
  defp unfinished(keys) do
    if Enum.any?(keys, &match?(%{name: "openbao-previous", id: nil}, &1)),
      do: [
        {"The id of OpenBao's key in the recovery kit can be wrong.",
         "OpenBao's Secret holds a previous key, but EHOS has no id for it. Make sure that " <>
           "`secrets.seal.currentKeyId` is the id of the current key. If it is not, set it, and " <>
           "set `secrets.seal.previousKeyId` to the id of the previous key in the same change. " <>
           "Then write a new kit. The file holds both keys. Keep it while you keep a snapshot of " <>
           "OpenBao from before the change of the key."}
      ],
      else: []
  end

  defp without_pseudonym(nil), do: []

  defp without_pseudonym(lacking),
    do: [
      {"The recovery kit does not hold the pseudonym key of the role ei.",
       RecoveryKey.lacking(lacking)}
    ]

  defp warnings(:ok), do: []

  defp warnings({:error, message}),
    do: [
      {"The recovery kit is good, but the cluster has no record of it.",
       "ehosctl could not write the Secret #{RecoveryKey.record_place()}, which says which keys " <>
         "the last kit holds. #{message} Keep the file. To write the record, write a new kit."}
    ]

  @doc """
  The words of the command: the file, the keys in it, what it opens to whoever has it, and what the
  company keeps beside it.
  """
  @spec text(map()) :: Output.text()
  def text(kit) do
    Output.lines([
      Output.outcome(:done, "ehosctl wrote the recovery kit of the installation #{kit.name}."),
      Output.values([
        {"File", kit.output},
        {"Opened by", "The passphrase that you gave age"},
        {"Keys", Enum.join(Enum.map(kit.keys, &key/1) ++ no_pseudonym(kit), "\n")}
      ]),
      Output.warning(
        "The file holds the state passphrase and the keys of the installation.",
        "Anyone who opens it can change or remove the server. With a copy of the data, they can " <>
          "also read the secret values of the applications. #{who(kit.keys)}Give the file to the " <>
          "company that " <>
          "owns the installation. When the company has it, remove it from this computer. Tell " <>
          "the passphrase by another channel than the file. Without the passphrase, nobody can " <>
          "open the file."
      ),
      "",
      "The file does not hold these. The company keeps them too:",
      Output.list([
        "The sign-in and the token of the machine account, if the cluster pulls images with one.",
        "The snapshots of OpenBao and the backups of the databases. Keep them in another place " <>
          "than the file, because its keys open them."
      ]),
      "",
      Output.commands("To open the file on another computer:", [
        "ehosctl server import #{Shell.word(Path.basename(kit.output))}"
      ]),
      "",
      Output.commands(changes(kit), [
        "ehosctl server recovery-kit --installation #{Shell.word(kit.name)}"
      ]),
      "",
      # The command cannot see which pseudonym key EHOS takes, and a first read takes any key.
      "Keep each earlier kit: it can hold the only copy of a key that EHOS or an older backup " <>
        "needs. If this server is new and an earlier kit holds a pseudonym key, put that key back " <>
        "before a recipient reads. With another key, EHOS refuses every read, or it takes that " <>
        "key and each recipient gets new pseudonyms, for good."
    ])
  end

  defp key(%{name: "openbao-current", id: id}), do: "OpenBao's key, #{id}"
  defp key(%{name: "openbao-previous", id: nil}), do: "OpenBao's previous key"
  defp key(%{name: "openbao-previous", id: id}), do: "OpenBao's previous key, #{id}"
  defp key(%{name: "second-factor"}), do: "The key of second factors"
  defp key(%{name: "ei-pseudonym"}), do: "The pseudonym key of the role ei"

  # The one key that an installation can do without. Where it must have one, a warning says more.
  defp no_pseudonym(kit) do
    if never_ran?(kit),
      do: [
        "No pseudonym key: the role ei does not run, and the cluster has no Secret " <>
          "ehos-system/ehos-ei-pseudonym-key"
      ],
      else: []
  end

  # As far as the cluster can tell.
  defp never_ran?(%{keys: keys, lacking: lacking}), do: is_nil(lacking) and not pseudonym?(keys)

  defp who(keys) do
    if pseudonym?(keys),
      do:
        "With a list of the identifiers of people, they can tell who is behind each pseudonym. ",
      else: ""
  end

  defp pseudonym?(keys), do: Enum.any?(keys, &(&1.name == "ei-pseudonym"))

  defp changes(kit) do
    until =
      if never_ran?(kit),
        do: "until one of these keys changes, and until the role ei first runs",
        else: "and until one of these keys changes"

    "The kit is current until the next `ehosctl server up`, `allow` or `admin remove`, #{until}. " <>
      "Then write a new kit:"
  end

  # The names, the ids and the file. Neither a key nor its hash.
  defp json(kit, warnings),
    do: %{
      "installation" => kit.name,
      "file" => kit.output,
      "opened_by" => "passphrase",
      "keys" => Enum.map(kit.keys, &%{"name" => &1.name, "id" => &1.id}),
      "recorded" => kit.record == :ok,
      "warnings" => Output.warnings_json(warnings)
    }
end
