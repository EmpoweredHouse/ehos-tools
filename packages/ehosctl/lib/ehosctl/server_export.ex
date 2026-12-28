defmodule Ehosctl.ServerExport do
  @moduledoc """
  `ehosctl server export --installation NAME (--to KEY… | --passphrase) [--hand-over]`: writes
  one file that holds a copy of the installation's directory and the state passphrase, for another installation
  administrator, encrypted with `age` to their SSH public key or with a passphrase that `age` asks
  for at the terminal (T-45). The copy is `Ehosctl.InstallationCopy`'s.

  It runs under `ehosctl server` (`c:Ehosctl.Command.mounted/0`), on the local plane: it checks
  with OpenTofu that the passphrase opens the state (`Ehosctl.ServerState`), which needs no cloud
  credential, and contacts no server. It never writes over a file unless `--force` says to. With
  `--hand-over`, the person who imports the file owns the state, and `up` and `down` refuse in this
  folder (`EhosPlatform.Server.hand_over/3`); without it, the file is a copy that does not. A
  hand-over holds the installation's lock, as `up`, `down` and `adopt` do, until the folder is
  marked (`Ehosctl.Server.with_lock/3`, T-47): it refuses while one of them runs, and none starts
  until it has finished.

  `age` can print a passphrase that it makes, so with `--passphrase` the command refuses when what
  `age` shows would not go to a terminal. With `--json` that goes to the standard error, and the
  standard output holds the JSON alone.
  """

  @behaviour Ehosctl.Command

  # OpenTofu holds this file beside the state while an `up` or `down` applies a change to it.
  @applying ".terraform.tfstate.lock.info"

  alias Ehosctl.InstallationCopy
  alias Ehosctl.Output
  alias Ehosctl.SealedCopy
  alias EhosPlatform.Server.AuthorizedKeys
  alias EhosPlatform.Shell

  @impl Ehosctl.Command
  def name, do: :export

  @impl Ehosctl.Command
  def plane, do: :local

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Write an encrypted copy of the installation for another administrator."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Write one file that holds a copy of the installation and its state passphrase, for " <>
          "another installation administrator. The file is encrypted to their SSH key, or with " <>
          "a passphrase. They open it with ehosctl server import. ehosctl contacts no server.",
      options: [
        installation: [
          long: "--installation",
          value_name: "NAME",
          help:
            "The installation to export. By default EHOSCTL_INSTALLATION, else the current " <>
              "installation, else the only server on this computer, else trial."
        ],
        to: [
          long: "--to",
          value_name: "KEY",
          multiple: true,
          help:
            "The ssh-ed25519 public key of the person, as a .pub file or as its line. Give it " <>
              "again for each person who may open the file. ehosctl server admin key makes one."
        ],
        output: [
          long: "--output",
          value_name: "PATH",
          help: "The file to write. By default ehos-<NAME>-<date>.age in this directory."
        ]
      ],
      flags:
        [
          passphrase: [
            long: "--passphrase",
            help:
              "Encrypt with a passphrase instead of a key. age asks for it at the terminal. If " <>
                "you give none, age makes one and prints it."
          ],
          hand_over: [
            long: "--hand-over",
            help:
              "Hand the installation over: the person who imports the file owns the state, and " <>
                "server up and down refuse on this computer. Without it, the file is a copy, and " <>
                "you keep the state."
          ],
          force: [long: "--force", help: "Write over the file if it is there."]
        ] ++ Output.json_flag()
    ]

  @doc """
  Exports the installation `--installation` names. `opts` are what `Ehosctl.Server` takes.
  """
  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    with {:ok, sealed} <- sealed(parsed.options.to, parsed.flags.passphrase),
         :ok <- at_terminal(sealed, parsed.flags.json),
         {:ok, name} <- Ehosctl.Server.installation(parsed.options[:installation], opts),
         {:ok, output} <-
           SealedCopy.output(parsed.options.output, "ehos-#{name}", parsed.flags.force) do
      held(parsed.flags.hand_over, Ehosctl.Server.home(opts), name, fn ->
        exported(name, sealed, output, parsed, opts)
      end)
    end
  end

  # T-47: a hand-over holds the installation's lock until the folder is marked, so no `up`,
  # `down` or `adopt` runs from before the copy is read to after the mark. A copy holds none: it
  # does not give the state away.
  defp held(false = _hand_over?, _home, _name, fun), do: fun.()
  defp held(true = _hand_over?, home, name, fun), do: Ehosctl.Server.with_lock(home, name, fun)

  defp exported(name, sealed, output, parsed, opts) do
    dir = Path.join(Ehosctl.Server.home(opts), name)

    with :ok <- owns(dir, name, parsed.flags.hand_over),
         :ok <- idle(dir, name, parsed.flags.hand_over),
         {:ok, passphrase} <- SealedCopy.passphrase(name, opts),
         :ok <-
           SealedCopy.opens(
             name,
             parsed,
             "exports a copy",
             Keyword.put(opts, :passphrase, passphrase)
           ),
         {:ok, age} <- Ehosctl.Age.executable("encrypt the file"),
         # Again: an install of age can take minutes, in which an export of an ehosctl that
         # holds no lock can hand the installation over, and the copy would then say that its
         # receiver owns the state.
         :ok <- owns(dir, name, parsed.flags.hand_over),
         copy = %{
           name: name,
           dir: dir,
           passphrase: passphrase,
           sealed: sealed,
           output: output,
           hand_over?: parsed.flags.hand_over,
           force?: parsed.flags.force,
           json?: parsed.flags.json,
           owns?: SealedCopy.owns_state?(SealedCopy.place(dir)),
           state: Ehosctl.Server.state(dir)
         },
         :ok <- written(age, copy),
         :ok <- handed_over(copy, opts),
         do: {:ok, %{text: text(copy), json: json(copy)}}
  end

  # How the file is sealed: to keys, or with a passphrase; one of the two.
  defp sealed([], false),
    do:
      {:error, :invalid,
       Ehosctl.Failure.new("Say who may open the file: give --to or --passphrase.",
         advice:
           "Ask the person for the public key that this command prints on their computer, and " <>
             "give it to --to:",
         to_do: ["ehosctl server admin key --installation NAME"]
       )}

  defp sealed([_ | _], true),
    do: {:error, :invalid, "Give --to or --passphrase, not both. age encrypts a file one way."}

  defp sealed([], true), do: {:ok, :passphrase}

  defp sealed(keys, false) do
    keys
    |> Enum.reduce_while({:ok, []}, fn given, {:ok, acc} ->
      case recipient(given) do
        {:ok, key} -> {:cont, {:ok, acc ++ [key]}}
        error -> {:halt, error}
      end
    end)
    |> then(fn
      {:ok, keys} -> {:ok, {:to, Enum.uniq(keys)}}
      error -> error
    end)
  end

  # Only a passphrase has age at the terminal.
  defp at_terminal(:passphrase, json?),
    do: SealedCopy.at_terminal(json?, "ehosctl wrote nothing.")

  defp at_terminal({:to, _keys}, _json?), do: :ok

  # A `.pub` file, or the key's line itself. A value that does not start with a key's type is a
  # file, and one that is not there is said to be missing (ehos-tools#1410).
  # sobelow_skip ["Traversal.FileModule"]
  defp recipient(given) do
    path = Path.expand(given)

    with {:ok, text} <- key_text(given, path),
         {:ok, {"ssh-ed25519", _blob} = key} <- AuthorizedKeys.public_key(text) do
      {:ok, key}
    else
      {:ok, {type, _blob}} ->
        {:error, :invalid,
         "--to #{given}: the key is of the type #{type}. age encrypts only to an ssh-ed25519 key."}

      {:error, :enoent} ->
        {:error, :invalid, "--to #{given}: ehosctl cannot find the file #{path}."}

      {:error, :not_a_file} ->
        {:error, :invalid, "--to #{given}: #{path} is not a file. Give the .pub file of the key."}

      {:error, message} when is_binary(message) ->
        {:error, :invalid, "--to #{given}: #{message}"}

      {:error, reason} ->
        {:error, :invalid,
         "--to #{given}: ehosctl cannot read it: #{:file.format_error(reason)}."}
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp key_text(given, path) do
    cond do
      File.regular?(path) -> File.read(path)
      key_line?(given) -> {:ok, given}
      File.exists?(path) -> {:error, :not_a_file}
      true -> {:error, :enoent}
    end
  end

  # The line of a key starts with its type, such as ssh-ed25519 or ecdsa-sha2-nistp256.
  defp key_line?(given),
    do: given |> String.trim_leading() |> String.match?(~r/^(ssh|ecdsa|sk)-\S+\s/)

  # T-45: only the folder that owns the state hands it over; a copy, or a folder that handed it
  # over already, would give a state that misses the owner's changes.
  defp owns(_dir, _name, false), do: :ok

  defp owns(dir, name, true) do
    case SealedCopy.place(dir) do
      %{"handed_over" => %{}} ->
        {:error, :invalid,
         "You handed the installation #{name} over already. Only the person who owns its state " <>
           "hands it over. Export a copy without --hand-over, or ask them to export it."}

      %{"owner" => false} ->
        {:error, :invalid,
         "This computer holds a copy of the installation #{name}, and another installation " <>
           "administrator owns its state. Only they hand it over. Export a copy without " <>
           "--hand-over, or ask them to export it."}

      _owner ->
        :ok
    end
  end

  # A hand-over gives the state as it is when the copy is made. An `up` or `down` that applies a
  # change meanwhile would leave the person an older state, and this folder would refuse the `up`
  # that brings the change to them (ehos-tools#1393). The installation's lock keeps out every one
  # of this ehosctl (T-47); OpenTofu's lock file shows one that stopped while it applied, or one
  # of an ehosctl that holds no lock.
  # sobelow_skip ["Traversal.FileModule"]
  defp idle(dir, name, true) do
    if File.exists?(Path.join(dir, @applying)),
      do:
        {:error, :failed,
         Ehosctl.Failure.new(
           "OpenTofu is changing the state of the installation #{name}. ehosctl wrote nothing.",
           reason:
             "`ehosctl server up`, `down` or `adopt` runs for this installation, or stopped " <>
               "before it ended.",
           # The lock file does not say which command left it, so the advice gives the step of
           # each: an `up` after a stopped `down` or `adopt` would change the server again. It
           # says "the same" `up`, since an `up` with other options changes what the server
           # admits on SSH, and the stopped `adopt` can have left its state in plain text.
           # Only the sentence with the command goes through `mentioned/2`: the folder comes
           # from the home directory, and a character there that it refuses would drop the rest.
           advice:
             "When it has finished, run this command again. If no such command runs, end the " <>
               "command that stopped, and then run this command again. If up stopped, run the " <>
               "same `ehosctl server up` again, with its options. Other options can change the " <>
               "addresses that the server admits on SSH. " <>
               Output.mentioned([
                 "If down stopped, run ",
                 {:command, "ehosctl server down --installation #{Shell.word(name)}"},
                 " again."
               ]) <>
               " Then the installation has no server, and this command writes nothing. If " <>
               "adopt stopped, delete #{Path.join(dir, "adopt.tfstate")}, if it is there: it " <>
               "holds the state in plain text. Then move #{dir} aside, and run the same " <>
               "`ehosctl server adopt` again."
         )},
      else: :ok
  end

  defp idle(_dir, _name, false), do: :ok

  defp unchanged(%{hand_over?: false}), do: :ok

  defp unchanged(copy) do
    with :ok <- idle(copy.dir, copy.name, true),
         do: same_state(copy, Ehosctl.Server.state(copy.dir))
  end

  defp same_state(%{state: state}, state), do: :ok

  defp same_state(copy, _changed),
    do:
      {:error, :failed,
       Ehosctl.Failure.new(
         "The state of the installation #{copy.name} changed while ehosctl made the copy. " <>
           "ehosctl wrote nothing, and did not hand the installation over.",
         reason:
           "`ehosctl server up`, `down` or `adopt` changed the state after ehosctl read it.",
         advice: "When it has finished, run this command again."
       )}

  defp handed_over(%{hand_over?: false}, _opts), do: :ok

  defp handed_over(copy, opts) do
    to =
      case copy.sealed do
        {:to, keys} -> Enum.map(keys, &AuthorizedKeys.fingerprint/1)
        :passphrase -> []
      end

    case EhosPlatform.Server.hand_over(
           [home: Ehosctl.Server.home(opts), name: copy.name],
           to,
           Ehosctl.Clock.current().now()
         ) do
      :ok ->
        :ok

      {:error, message} ->
        {:error, :failed,
         "ehosctl wrote #{copy.output}, but it cannot mark the installation as handed over: " <>
           "#{message}. Do not run server up or down here until the person has imported it."}
    end
  end

  # The plain copy stays in memory, and goes to age through a pipe.
  defp written(age, copy) do
    with {:ok, packed} <- packed(copy),
         do:
           SealedCopy.write(packed, age, asked(copy), copy.output, copy.force?, fn ->
             unchanged(copy)
           end)
  end

  # With --json, age's terminal stays out of the standard output, which holds the JSON.
  defp asked(%{sealed: :passphrase, json?: true}), do: :passphrase_on_stderr
  defp asked(copy), do: copy.sealed

  defp packed(copy) do
    manifest = SealedCopy.manifest(copy.dir, copy.name, copy.passphrase, copy.hand_over?)

    case InstallationCopy.pack(copy.dir, copy.name, manifest) do
      {:ok, packed} -> {:ok, packed}
      {:error, message} -> {:error, :failed, message <> " ehosctl wrote nothing."}
    end
  end

  @doc """
  The words of the export: the file, who may open it, and what the person runs.
  """
  @spec text(map()) :: Output.text()
  def text(copy) do
    Output.lines([
      outcome(copy),
      Output.values([{"File", copy.output} | opened_by(copy.sealed)]),
      Output.warning("The file holds the state passphrase.", risk(copy.sealed)),
      "",
      Output.commands("The person imports it on their computer:", [
        "ehosctl server import #{Shell.word(Path.basename(copy.output))}"
      ]),
      "",
      current(copy)
    ])
  end

  defp outcome(%{hand_over?: true} = copy),
    do:
      Output.outcome(
        :done,
        "ehosctl wrote the installation #{copy.name} for the person who takes it over."
      )

  defp outcome(copy),
    do: Output.outcome(:done, "ehosctl wrote a copy of the installation #{copy.name}.")

  defp current(%{hand_over?: true}),
    do:
      "The person who imports the file owns the state. `ehosctl server up` and " <>
        "`ehosctl server down` refuse on this computer."

  defp current(%{owns?: false}),
    do:
      "This computer does not own the state: its owner runs `ehosctl server up` and " <>
        "`ehosctl server down`. The copy is current until their next up."

  defp current(_copy),
    do:
      "You keep the state: run `ehosctl server up` and `ehosctl server down` here. The copy " <>
        "is current until the next up. After each up, export the installation again."

  defp opened_by({:to, keys}),
    do: [
      {"Opened by", Enum.map_join(keys, "\n", &"#{AuthorizedKeys.fingerprint(&1)} (ssh-ed25519)")}
    ]

  defp opened_by(:passphrase), do: [{"Opened by", "The passphrase that you gave age"}]

  # Who opens the file, and so what the person who holds it can do (ehos-tools#1410).
  defp risk({:to, _keys}),
    do:
      "Anyone who opens it can change or remove the server. Only the private key of each " <>
        "person given to --to opens it. If one of those keys " <>
        "leaks, the file opens for whoever has it. Remove the file from this computer, and " <>
        "from the channel that it went by, when they have imported it."

  defp risk(:passphrase),
    do:
      "Anyone who opens it can change or remove the server. Send it only to the person, and " <>
        "remove it when they have imported it. Tell the passphrase by another channel than the " <>
        "file, such as a call or a password manager."

  @doc "What `--json` prints: the file and who may open it. No secret's value."
  @spec json(map()) :: map()
  def json(copy),
    do: %{
      "installation" => copy.name,
      "file" => copy.output,
      "hand_over" => copy.hand_over?,
      "opened_by" => opened_by_json(copy.sealed)
    }

  defp opened_by_json({:to, keys}),
    do:
      Enum.map(keys, &%{"type" => "ssh-ed25519", "fingerprint" => AuthorizedKeys.fingerprint(&1)})

  defp opened_by_json(:passphrase), do: "passphrase"
end
