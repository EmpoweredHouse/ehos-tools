defmodule Ehosctl.ServerExport do
  @moduledoc """
  `ehosctl server export --installation NAME (--to KEY… | --passphrase)`: writes one file that
  holds a copy of the installation's directory and the state passphrase, for another installation
  administrator, encrypted with `age` to their SSH public key or with a passphrase that `age` asks
  for at the terminal (T-45). The copy is `Ehosctl.InstallationCopy`'s.

  It runs under `ehosctl server` (`c:Ehosctl.Command.mounted/0`), on the local plane: it checks
  with OpenTofu that the passphrase opens the state (`Ehosctl.ServerState`), which needs no cloud
  credential, and contacts no server. It never writes over a file unless `--force` says to.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.InstallationCopy
  alias Ehosctl.Output
  alias EhosPlatform.Server.AuthorizedKeys
  alias EhosPlatform.Shell
  alias EhosPlatform.TmpDir
  alias EhosPlatform.Tools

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
              "installation, else trial."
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
         {:ok, output} <- output(parsed.options.output, name, parsed.flags.force),
         {:ok, passphrase} <- passphrase(name, opts),
         :ok <- opens(name, parsed, opts),
         {:ok, age} <- age() do
      copy = %{
        name: name,
        dir: Path.join(Ehosctl.Server.home(opts), name),
        passphrase: passphrase,
        sealed: sealed,
        output: output
      }

      with :ok <- TmpDir.with_tmp_dir("ehos-export", &written(&1, age, copy)),
           do: {:ok, %{text: text(copy), json: json(copy)}}
    end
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

  # A `.pub` file, or the key's line itself.
  # sobelow_skip ["Traversal.FileModule"]
  defp recipient(given) do
    path = Path.expand(given)

    contents =
      if File.regular?(path),
        do: File.read(path),
        else: {:ok, given}

    with {:ok, text} <- contents,
         {:ok, {"ssh-ed25519", _blob} = key} <- AuthorizedKeys.public_key(text) do
      {:ok, key}
    else
      {:ok, {type, _blob}} ->
        {:error, :invalid,
         "--to #{given}: the key is of the type #{type}. age encrypts only to an ssh-ed25519 key."}

      {:error, message} when is_binary(message) ->
        {:error, :invalid, "--to #{given}: #{message}"}

      {:error, reason} ->
        {:error, :invalid,
         "--to #{given}: ehosctl cannot read it: #{:file.format_error(reason)}."}
    end
  end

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
           " ehosctl exports a copy only when the state passphrase opens the state. It wrote nothing."
         )}
    end
  end

  defp age do
    case Ehosctl.PlatformRunner.resolve("age") do
      {:ok, age} ->
        {:ok, age}

      {:error, :not_found} ->
        %{tool: tool, version: version} = Tools.age()

        {:error, :failed,
         Ehosctl.Failure.new("ehosctl needs age #{version}, through mise, to encrypt the file.",
           advice: "Install it, then run the command again:",
           to_do: ["mise install #{tool}@#{version}"]
         )}
    end
  end

  defp written(tmp, age, copy) do
    tar = Path.join(tmp, "copy.tgz")
    encrypted = Path.join(tmp, "copy.age")

    with :ok <- packed(copy, tar),
         :ok <- encrypted(tmp, age, copy.sealed, tar, encrypted),
         do: placed(encrypted, copy.output)
  end

  defp packed(copy, tar) do
    manifest = %{
      "format" => InstallationCopy.format(),
      "installation" => copy.name,
      "state_passphrase" => copy.passphrase,
      "exported_at" => DateTime.to_iso8601(Ehosctl.Clock.current().now()),
      "exported_by" => administrator(copy.dir),
      "ehosctl" => Ehosctl.version()
    }

    case InstallationCopy.pack(copy.dir, copy.name, manifest, tar) do
      :ok -> :ok
      {:error, message} -> {:error, :failed, message <> " ehosctl wrote nothing."}
    end
  end

  # The installation administrator this workstation acts as, from `installation.json`, if any.
  # sobelow_skip ["Traversal.FileModule"]
  defp administrator(dir) do
    with {:ok, contents} <- File.read(Path.join(dir, "installation.json")),
         {:ok, %{"administrator" => name}} when is_binary(name) <- JSON.decode(contents) do
      name
    else
      _none -> nil
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp encrypted(tmp, age, {:to, keys}, tar, encrypted) do
    recipients = Path.join(tmp, "recipients")
    File.write!(recipients, Enum.map_join(keys, "", fn {type, blob} -> "#{type} #{blob}\n" end))

    case Ehosctl.Runner.current().run(age, ["-R", recipients, "-o", encrypted, tar], []) do
      {_output, 0} -> :ok
      {output, status} -> age_failed(status, output)
    end
  end

  # age reads the passphrase at the terminal itself, which ehosctl cannot.
  defp encrypted(_tmp, age, :passphrase, tar, encrypted) do
    case Ehosctl.Runner.current().foreground(age, ["-p", "-o", encrypted, tar], []) do
      0 -> :ok
      status -> age_failed(status, "")
    end
  end

  defp age_failed(status, output),
    do:
      {:error, :failed,
       Ehosctl.Failure.new("age stopped with status #{status}. ehosctl wrote nothing.",
         tool_output: [{"age", output}]
       )}

  # The file is made empty and readable by its owner alone before the copy goes in, and takes
  # its name only once it is whole. `File.copy/2` copies the bytes alone, not the mode.
  # sobelow_skip ["Traversal.FileModule"]
  defp placed(encrypted, output) do
    part = output <> ".part"
    File.rm(part)

    with :ok <- File.write(part, "", [:exclusive]),
         :ok <- File.chmod(part, 0o600),
         {:ok, _bytes} <- File.copy(encrypted, part),
         :ok <- File.rename(part, output) do
      :ok
    else
      {:error, reason} ->
        File.rm(part)
        {:error, :failed, "ehosctl cannot write #{output}: #{:file.format_error(reason)}."}
    end
  end

  @doc """
  The words of the export: the file, who may open it, and what the person runs.
  """
  @spec text(map()) :: Output.text()
  def text(copy) do
    Output.lines(
      [
        Output.outcome(:done, "ehosctl wrote a copy of the installation #{copy.name}."),
        Output.values([{"File", copy.output} | opened_by(copy.sealed)]),
        Output.warning(
          "The file holds the state passphrase.",
          "Anyone who opens it can change or remove the server. Send it only to the person, " <>
            "and remove it when they have imported it."
        )
      ] ++
        passphrase_said(copy.sealed) ++
        [
          Output.commands("The person imports it on their computer:", [
            "ehosctl server import #{Shell.word(Path.basename(copy.output))}"
          ]),
          "The copy is current until the next ehosctl server up. After each up, export the " <>
            "installation again."
        ]
    )
  end

  defp opened_by({:to, keys}),
    do: [
      {"Opened by", Enum.map_join(keys, "\n", &"#{AuthorizedKeys.fingerprint(&1)} (ssh-ed25519)")}
    ]

  defp opened_by(:passphrase), do: [{"Opened by", "The passphrase that you gave age"}]

  defp passphrase_said(:passphrase),
    do: [
      "Tell the person the passphrase by another channel than the file, such as a call or a " <>
        "password manager."
    ]

  defp passphrase_said(_keys), do: []

  @doc "What `--json` prints: the file and who may open it. No secret's value."
  @spec json(map()) :: map()
  def json(copy),
    do: %{
      "installation" => copy.name,
      "file" => copy.output,
      "opened_by" => opened_by_json(copy.sealed)
    }

  defp opened_by_json({:to, keys}),
    do:
      Enum.map(keys, &%{"type" => "ssh-ed25519", "fingerprint" => AuthorizedKeys.fingerprint(&1)})

  defp opened_by_json(:passphrase), do: "passphrase"
end
