defmodule Ehosctl.ServerAdminKey do
  @moduledoc """
  `ehosctl server admin key --installation NAME`: the SSH key with which this workstation's person
  acts on one installation as its administrator, `~/.ssh/ehos_<name>_admin`. It makes the key with
  `ssh-keygen` at the person's terminal when the key is not there, and prints its public half and
  fingerprint, which the person sends to the administrator who adds them to the server and
  exports the installation to them (eh-os D-199, T-45).

  It runs under `ehosctl server admin` (`c:Ehosctl.Command.mounted/0`), on the local plane: it
  reads and writes files in `~/.ssh` and contacts nothing.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Output
  alias EhosPlatform.Server, as: Platform
  alias EhosPlatform.Server.AuthorizedKeys
  alias EhosPlatform.Shell

  @impl Ehosctl.Command
  def name, do: :key

  @impl Ehosctl.Command
  def plane, do: :local

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Make or show your SSH key for one installation."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Make your SSH key for an installation, if it is not there, and print its public key " <>
          "and fingerprint. Send the public key to the installation administrator who adds you " <>
          "to the server and exports the installation to you. ehosctl contacts nothing.",
      options: [
        installation: [
          long: "--installation",
          value_name: "NAME",
          required: true,
          help: "The installation that the key is for. The key is ~/.ssh/ehos_<NAME>_admin."
        ]
      ],
      flags: Output.json_flag()
    ]

  @doc """
  The key of the installation `name`, as a person types its path.

      iex> Ehosctl.ServerAdminKey.path("office")
      "~/.ssh/ehos_office_admin"
  """
  @spec path(String.t()) :: String.t()
  def path(name), do: "~/.ssh/ehos_#{name}_admin"

  @doc """
  Makes the key of the installation `--installation` names, if it is not there, and returns what
  to print: the key's paths, its public key and its fingerprint, and the commands that the other
  installation administrator runs with it.
  """
  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, _opts) do
    name = parsed.options.installation
    shown = path(name)
    key = Path.join(Ehosctl.OS.current().home(), ".ssh/ehos_#{name}_admin")

    with :ok <- valid(name),
         {:ok, made?} <- made(key, shown),
         {:ok, line, public_key} <- public_key(key <> ".pub", shown) do
      result = %{
        name: name,
        key: shown,
        line: line,
        fingerprint: AuthorizedKeys.fingerprint(public_key),
        made?: made?
      }

      {:ok, %{text: text(result), json: json(result)}}
    end
  end

  defp valid(name) do
    if Platform.valid_name?(name),
      do: :ok,
      else:
        {:error, :invalid,
         "#{inspect(name)} cannot be the name of an installation: #{Platform.name_rule()}"}
  end

  # A private key that is there is used as it is: ssh-keygen would ask to write over it.
  defp made(key, shown) do
    if File.exists?(key), do: {:ok, false}, else: generated(key, shown)
  end

  defp generated(key, shown) do
    with {:ok, ssh_keygen} <- ssh_keygen(),
         :ok <- ssh_dir(Path.dirname(key)),
         do: keygen(ssh_keygen, key, shown)
  end

  # ssh-keygen asks for the key's passphrase at the terminal, which ehosctl cannot read.
  defp keygen(ssh_keygen, key, shown) do
    case Ehosctl.Runner.current().foreground(ssh_keygen, keygen_args(key), []) do
      0 ->
        {:ok, true}

      status ->
        {:error, :failed, "ssh-keygen stopped with status #{status}. #{shown} was not made."}
    end
  end

  # The comment names the installation, so that a person who reads authorized_keys or a list of
  # keys knows what the key is for.
  defp keygen_args(key),
    do: ["-t", "ed25519", "-f", key, "-C", "ehos-" <> (key |> Path.basename() |> trim_prefix())]

  defp trim_prefix("ehos_" <> rest), do: String.replace(rest, "_", "-")

  defp ssh_keygen do
    case Ehosctl.OS.current().find_executable("ssh-keygen") do
      nil ->
        {:error, :failed,
         "ehosctl needs ssh-keygen, which comes with OpenSSH, to make the key. Install OpenSSH."}

      path ->
        {:ok, path}
    end
  end

  # ssh refuses a key in a directory that others can write to, so a new `~/.ssh` is the user's.
  defp ssh_dir(dir) do
    case Ehosctl.PrivateFile.make_dir(dir) do
      :ok ->
        :ok

      {:error, reason} ->
        {:error, :failed, "ehosctl cannot use #{dir} for the key: #{why(reason)}."}
    end
  end

  defp why(:shared), do: "other users can write to it"
  defp why(reason), do: :file.format_error(reason) |> to_string()

  # sobelow_skip ["Traversal.FileModule"]
  defp public_key(file, shown) do
    with {:ok, contents} <- read_public(file, shown),
         {:ok, key} <- parsed(contents, shown) do
      {:ok, String.trim(contents), key}
    end
  end

  defp read_public(file, shown) do
    case File.read(file) do
      {:ok, contents} ->
        {:ok, contents}

      {:error, :enoent} ->
        {:error, :failed,
         Ehosctl.Failure.new("#{shown} is there, but #{shown}.pub is not.",
           advice: "Write the public key from the private key, then run this command again:",
           to_do: [
             "ssh-keygen -y -f #{Shell.word(file |> Path.rootname())} > #{shown_pub(shown)}"
           ]
         )}

      {:error, reason} ->
        {:error, :failed, "ehosctl cannot read #{shown}.pub: #{why(reason)}."}
    end
  end

  defp shown_pub("~/" <> rest), do: "~/" <> Shell.word(rest <> ".pub")

  defp parsed(contents, shown) do
    case AuthorizedKeys.public_key(contents) do
      {:ok, {"ssh-ed25519", _blob}} = ok ->
        ok

      {:ok, {type, _blob}} ->
        {:error, :failed,
         "#{shown} is a key of the type #{type}. An installation can be exported only to an ssh-ed25519 " <>
           "key. Move the key away, and run this command again to make a new one."}

      {:error, message} ->
        {:error, :failed, "#{shown}.pub: #{message}"}
    end
  end

  @doc """
  The words of the result: the key, its fingerprint, and what the person does with it.
  """
  @spec text(map()) :: Output.text()
  def text(result) do
    n = Shell.word(result.name)
    pub = "#{Path.basename(result.key)}.pub"

    Output.lines([
      Output.outcome(:done, made_said(result)),
      Output.values([
        {"Public key", result.key <> ".pub"},
        {"Fingerprint", result.fingerprint}
      ]),
      "",
      Output.commands("The public key, which you can also send as this line:", [result.line]),
      "",
      "Send the public key to the installation administrator who gives you the installation. " <>
        "Tell them the fingerprint by another channel, such as a call, so that they can compare it.",
      "",
      Output.commands(
        "They add you to the server and export the installation to you. NAME is your name as " <>
          "an installation administrator:",
        [
          "ehosctl server admin add NAME --public-key #{pub} --installation #{n}",
          "ehosctl server export --installation #{n} --to #{pub}"
        ]
      ),
      "",
      "The private key stays on this computer. Do not send it."
    ])
  end

  defp made_said(%{made?: true} = result),
    do: "You have a new SSH key for the installation #{result.name}: #{result.key}."

  defp made_said(result),
    do: "Your SSH key for the installation #{result.name} is #{result.key}."

  @doc "What `--json` prints: the key's paths, its public key and its fingerprint."
  @spec json(map()) :: map()
  def json(result),
    do: %{
      "installation" => result.name,
      "private_key" => result.key,
      "public_key_file" => result.key <> ".pub",
      "public_key" => result.line,
      "fingerprint" => result.fingerprint,
      "made" => result.made?
    }
end
