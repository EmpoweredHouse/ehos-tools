defmodule Ehosctl.Age do
  @moduledoc """
  The `age` that `ehosctl server export`, `recovery-kit`, `restore-keys`, `import` and `backup` run,
  at the version `EhosPlatform.Tools` pins (T-45). When mise has not installed it, `executable/1` installs it with mise, as
  `ehosctl init` installs the Erlang and Elixir it pins, so that a person who has `ehosctl` and
  mise needs nothing more.

  It installs age from its aqua backend, named in full (`Ehosctl.PlatformRunner.backend/1`): mise
  checks that backend's download against the attestations of age's release, and the name `age`
  alone could let an older mise choose a plugin of another author's instead. An `age@1.3.2` that
  the person installed by its short name is used when mise has none by the backend.
  """

  alias Ehosctl.Failure
  alias Ehosctl.Output
  alias Ehosctl.PlatformRunner
  alias EhosPlatform.Server.AuthorizedKeys
  alias EhosPlatform.Tools

  @typedoc "An SSH public key that age encrypts to: its type and its base64."
  @type recipient :: {String.t(), String.t()}

  @doc """
  The path of the pinned `age`, installed with mise first when it is not there. `purpose` ends
  the sentence of a failure: "ehosctl needs age 1.3.2, through mise, to `purpose`."
  """
  @spec executable(String.t()) :: {:ok, Path.t()} | {:error, :failed, Failure.message()}
  def executable(purpose) do
    mise = Ehosctl.OS.current().find_executable("mise")

    case PlatformRunner.resolve("age", mise: mise) do
      {:ok, age} -> {:ok, age}
      {:error, :not_found} -> installed(mise, purpose)
    end
  end

  defp installed(nil, purpose),
    do:
      {:error, :failed,
       Failure.new(needs(purpose),
         reason: "ehosctl cannot find mise, which installs it.",
         advice:
           "Install mise, then run the command again: https://mise.jdx.dev/installing-mise.html"
       )}

  defp installed(mise, purpose) do
    Output.progress("Installing age #{Tools.age().version} with mise")

    # The age just installed, by its backend: an `age@1.3.2` that appeared meanwhile is not it.
    with :ok <- mise_installed(PlatformRunner.install(tool(), mise), purpose),
         do: found(PlatformRunner.located("age", tool(), mise), purpose)
  end

  # What to do is the person's own choice: mise's variable that turns its check of the download
  # off is not suggested (ehos-tools#1409).
  defp mise_installed(:ok, _purpose), do: :ok

  defp mise_installed({:error, printed}, purpose),
    do:
      {:error, :failed,
       Failure.new(needs(purpose),
         reason: "mise could not install it.",
         tool_output: [{"mise", printed}],
         advice:
           "Read what mise printed. If it could not reach a server, try again from another " <>
             "network. If mise is old, update it. Then run the command again."
       )}

  defp found({:ok, age}, _purpose), do: {:ok, age}

  defp found({:error, printed}, purpose),
    do:
      {:error, :failed,
       Failure.new(needs(purpose),
         reason: "mise installed it, but `mise which` does not find it.",
         tool_output: [{"mise", printed}],
         advice: "Check it with this command, then run the command again:",
         to_do: ["mise which age --tool #{tool()}"]
       )}

  @doc """
  The command that runs `age` with its plugin `batchpass`, which reads the passphrase from
  `AGE_PASSPHRASE` rather than ask at the terminal, before the arguments `args`. age looks for a
  plugin on its `PATH`, and age's release has this one beside `age` itself. What a person set for
  the plugin's other variables does not count: a lower work factor would make the passphrase
  easier to guess.

      iex> Ehosctl.Age.with_passphrase("/opt/age/age", ["-d", "copy.age"], "/usr/bin:/bin")
      ["/usr/bin/env", "-u", "AGE_PASSPHRASE_FD", "-u", "AGE_PASSPHRASE_WORK_FACTOR",
        "-u", "AGE_PASSPHRASE_MAX_WORK_FACTOR", "PATH=/opt/age:/usr/bin:/bin",
        "/opt/age/age", "-j", "batchpass", "-d", "copy.age"]
  """
  @spec with_passphrase(Path.t(), [String.t()], String.t()) :: [String.t(), ...]
  def with_passphrase(age, args, path) do
    unset =
      Enum.flat_map(
        ~w(AGE_PASSPHRASE_FD AGE_PASSPHRASE_WORK_FACTOR AGE_PASSPHRASE_MAX_WORK_FACTOR),
        &["-u", &1]
      )

    ["/usr/bin/env" | unset] ++
      ["PATH=#{Path.dirname(age)}:#{path}", age, "-j", "batchpass" | args]
  end

  @doc """
  The keys that the values of `--to`, `given`, name, each once: a `.pub` file, or the key's line
  itself. age encrypts to an `ssh-ed25519` key alone.
  """
  @spec recipients([String.t()]) :: {:ok, [recipient()]} | {:error, :invalid, String.t()}
  def recipients(given) do
    given
    |> Enum.reduce_while({:ok, []}, fn given, {:ok, acc} ->
      case recipient(given) do
        {:ok, key} -> {:cont, {:ok, [key | acc]}}
        error -> {:halt, error}
      end
    end)
    |> then(fn
      {:ok, keys} -> {:ok, keys |> Enum.reverse() |> Enum.uniq()}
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

  # The tool given mise to install: age's aqua backend, at its pin.
  defp tool, do: PlatformRunner.backend(Tools.age())

  defp needs(purpose),
    do: "ehosctl needs age #{Tools.age().version}, through mise, to #{purpose}."
end
