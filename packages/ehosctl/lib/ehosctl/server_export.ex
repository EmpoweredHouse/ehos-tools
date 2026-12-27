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
  """

  @behaviour Ehosctl.Command

  # OpenTofu holds this file beside the state while an `up` or `down` applies a change to it.
  @applying ".terraform.tfstate.lock.info"

  alias Ehosctl.InstallationCopy
  alias Ehosctl.NamedPipe
  alias Ehosctl.Output
  alias EhosPlatform.Server.AuthorizedKeys
  alias EhosPlatform.Shell
  alias EhosPlatform.TmpDir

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
         {:ok, name} <- Ehosctl.Server.installation(parsed.options[:installation], opts),
         {:ok, output} <- output(parsed.options.output, name, parsed.flags.force) do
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
         {:ok, passphrase} <- passphrase(name, opts),
         :ok <- opens(name, parsed, Keyword.put(opts, :passphrase, passphrase)),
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
           owns?: owns_state?(place(dir)),
           state: Ehosctl.Server.state(dir)
         },
         :ok <- TmpDir.with_tmp_dir("ehos-export", &written(&1, age, copy)),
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

  defp output(nil, name, force?), do: output("ehos-#{name}-#{today()}.age", name, force?)

  # sobelow_skip ["Traversal.FileModule"]
  defp output(path, _name, force?) do
    cond do
      File.dir?(path) ->
        {:error, :invalid, "--output #{path} is a directory. Give the path of a file."}

      File.exists?(path) and not force? ->
        {:error, :invalid,
         Ehosctl.Failure.new("#{path} is there. ehosctl wrote nothing.",
           advice: "Give another --output, or --force to write over it."
         )}

      true ->
        {:ok, path}
    end
  end

  # T-45: only the folder that owns the state hands it over; a copy, or a folder that handed it
  # over already, would give a state that misses the owner's changes.
  defp owns(_dir, _name, false), do: :ok

  defp owns(dir, name, true) do
    case place(dir) do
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

  defp owns_state?(%{"handed_over" => %{}}), do: false
  defp owns_state?(%{"owner" => false}), do: false
  defp owns_state?(_place), do: true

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

  defp today, do: Ehosctl.Clock.current().now() |> DateTime.to_date() |> Date.to_iso8601()

  defp passphrase(name, opts) do
    passphrase = Ehosctl.Server.passphrase(name, opts)

    if EhosPlatform.Server.valid_passphrase?(passphrase),
      do: {:ok, passphrase},
      else:
        {:error, :failed,
         "Set EHOS_STATE_PASSPHRASE to the passphrase of the state of this installation, at " <>
           "least 16 characters. The copy holds it. ehosctl wrote nothing."}
  end

  defp opens(name, parsed, opts) do
    case Ehosctl.ServerState.current().check(name, parsed, opts) do
      :ok ->
        :ok

      {:error, kind, message} ->
        {:error, kind,
         Ehosctl.Failure.added(
           message,
           stop(message) <>
             " ehosctl exports a copy only when it reads the server from the state with the " <>
             "state passphrase. It wrote nothing."
         )}
    end
  end

  # `EhosPlatform.Server`'s messages end with no full stop.
  defp stop(%Ehosctl.Failure{said: said}), do: stop(said)
  defp stop(said), do: if(String.ends_with?(said, [".", "!", "?"]), do: "", else: ".")

  # The directory `tmp` holds the public keys and the encrypted copy. The plain one stays in
  # memory, and goes to age through a pipe.
  defp written(tmp, age, copy) do
    encrypted = Path.join(tmp, "copy.age")

    with {:ok, packed} <- packed(copy),
         :ok <- encrypted(tmp, age, copy.sealed, packed, encrypted),
         do: placed(encrypted, copy.output, copy.force?, fn -> unchanged(copy) end)
  end

  defp packed(copy) do
    manifest = %{
      "format" => InstallationCopy.format(),
      "installation" => copy.name,
      "state_passphrase" => copy.passphrase,
      "exported_at" => DateTime.to_iso8601(Ehosctl.Clock.current().now()),
      "exported_by" => administrator(copy.dir),
      "owner" => copy.hand_over?,
      "ehosctl" => Ehosctl.version()
    }

    case InstallationCopy.pack(copy.dir, copy.name, manifest) do
      {:ok, packed} -> {:ok, packed}
      {:error, message} -> {:error, :failed, message <> " ehosctl wrote nothing."}
    end
  end

  # The installation administrator this workstation acts as, from `installation.json`, if any.
  defp administrator(dir) do
    case place(dir) do
      %{"administrator" => name} when is_binary(name) -> name
      _none -> nil
    end
  end

  # What `installation.json` records, or an empty map.
  # sobelow_skip ["Traversal.FileModule"]
  defp place(dir) do
    with {:ok, contents} <- File.read(Path.join(dir, "installation.json")),
         {:ok, %{} = place} <- JSON.decode(contents) do
      place
    else
      _none -> %{}
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp encrypted(tmp, age, {:to, keys}, packed, encrypted) do
    recipients = Path.join(tmp, "recipients")
    File.write!(recipients, Enum.map_join(keys, "", fn {type, blob} -> "#{type} #{blob}\n" end))

    packed
    |> NamedPipe.write(
      &Ehosctl.Runner.current().run(age, ["-R", recipients, "-o", encrypted, &1], [])
    )
    |> read_by_age()
  end

  # age reads the passphrase at the terminal itself, which ehosctl cannot.
  defp encrypted(_tmp, age, :passphrase, packed, encrypted) do
    packed
    |> NamedPipe.write(
      &{"", Ehosctl.Runner.current().foreground(age, ["-p", "-o", encrypted, &1], [])}
    )
    |> read_by_age()
  end

  # The encrypted copy is whole only when age succeeded and the pipe took every byte.
  defp read_by_age({:ok, {_output, 0}, :ok}), do: :ok

  defp read_by_age({:ok, {_output, 0}, {:error, _reason}}),
    do: {:error, :failed, "age did not read the whole copy. ehosctl wrote nothing."}

  defp read_by_age({:ok, {output, status}, _written}), do: age_failed(status, output)

  defp read_by_age({:error, message}),
    do: {:error, :failed, Ehosctl.Failure.added(message, " ehosctl wrote nothing.")}

  defp age_failed(status, output),
    do:
      {:error, :failed,
       Ehosctl.Failure.new("age stopped with status #{status}. ehosctl wrote nothing.",
         tool_output: [{"age", output}]
       )}

  # The file is made empty and readable by its owner alone before the copy goes in, and takes
  # its name only once it is whole. `File.copy/2` copies the bytes alone, not the mode.
  # sobelow_skip ["Traversal.FileModule"]
  # The file is staged beside `output` under a name of its own, so that no other file is removed.
  # Without `--force`, a hard link publishes it, which fails when a file took `output` after the
  # check: a rename would replace that file.
  # sobelow_skip ["Traversal.FileModule"]
  defp placed(encrypted, output, force?, unchanged) do
    part = "#{output}.#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}.part"

    with :ok <- File.write(part, "", [:exclusive]) do
      part
      |> filled(encrypted, output, force?, unchanged)
      |> removed(part, File.rm(part))
    end
    |> publication(output)
  end

  # sobelow_skip ["Traversal.FileModule"]
  # The state is checked last before the file takes its name, which the folder's mark follows at
  # once: a file with an older state is never written, and one that --force would replace stays.
  defp filled(part, encrypted, output, force?, unchanged) do
    with :ok <- File.chmod(part, 0o600),
         {:ok, _bytes} <- File.copy(encrypted, part),
         :ok <- unchanged.(),
         do: published(part, output, force?)
  end

  # sobelow_skip ["Traversal.FileModule"]
  # A refusal that leaves the part file, with the encrypted copy in it, says so.
  defp removed({:error, kind, message}, part, {:error, reason}) when reason != :enoent,
    do:
      {:error, kind,
       Ehosctl.Failure.added(
         message,
         " ehosctl cannot remove #{part}, which holds the encrypted copy: " <>
           "#{:file.format_error(reason)}. Remove it."
       )}

  defp removed(result, _part, _removal), do: result

  defp published(part, output, true), do: File.rename(part, output)
  defp published(part, output, false), do: File.ln(part, output)

  defp publication(:ok, _output), do: :ok
  defp publication({:error, _kind, _message} = refused, _output), do: refused

  defp publication({:error, :eexist}, output),
    do:
      {:error, :invalid,
       Ehosctl.Failure.new("#{output} is there. ehosctl wrote nothing.",
         advice: "Give another --output, or --force to write over it."
       )}

  defp publication({:error, reason}, output),
    do: {:error, :failed, "ehosctl cannot write #{output}: #{:file.format_error(reason)}."}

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
