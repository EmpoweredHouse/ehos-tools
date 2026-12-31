defmodule Ehosctl.SealedCopy do
  @moduledoc """
  Writes the packed copy of an installation (`Ehosctl.InstallationCopy`) to one file that `age`
  encrypts, for `ehosctl server export` (T-45) and `ehosctl server recovery-kit` (T-64): the checks
  both make before they write, and the file itself. The plain copy stays in memory and goes to
  `age` through `Ehosctl.NamedPipe`; the file takes its name only once it is whole, readable by its
  owner alone, and over no other file unless the person says so.
  """

  alias Ehosctl.Failure
  alias Ehosctl.InstallationCopy
  alias Ehosctl.NamedPipe
  alias EhosPlatform.TmpDir

  @typedoc """
  How the file is sealed: to the public keys of persons, or with a passphrase that `age` asks for
  at the terminal, whose questions can go to standard error.
  """
  @type sealed ::
          {:to, [{String.t(), String.t()}]} | :passphrase | :passphrase_on_stderr

  @doc """
  The file to write: `given`, else `<default>-<date>.age`, where `default` is a path, relative to
  this directory or not. A directory is refused, and so is a file that is there, unless `force?`.
  """
  @spec output(Path.t() | nil, String.t(), boolean()) ::
          {:ok, Path.t()} | {:error, :invalid, Failure.message()}
  def output(nil, default, force?), do: output("#{default}-#{today()}.age", default, force?)

  # sobelow_skip ["Traversal.FileModule"]
  def output(path, _default, force?) do
    cond do
      File.dir?(path) ->
        {:error, :invalid, "--output #{path} is a directory. Give the path of a file."}

      File.exists?(path) and not force? ->
        {:error, :invalid,
         Failure.new("#{path} is there. ehosctl wrote nothing.",
           advice: "Give another --output, or --force to write over it."
         )}

      true ->
        {:ok, path}
    end
  end

  defp today, do: Ehosctl.Clock.current().now() |> DateTime.to_date() |> Date.to_iso8601()

  @doc """
  How `write/6` seals with a passphrase, or a refusal when what `age -p` shows would not go to a
  terminal: `age` can print a passphrase that it makes, which must not go to a file or a log. With
  `json?` its terminal goes to the standard error, which keeps the standard output for the JSON.
  The refusal names `command`, and ends with `outcome`: "ehosctl wrote nothing."
  """
  @spec by_passphrase(boolean(), String.t(), String.t()) ::
          {:ok, :passphrase | :passphrase_on_stderr} | {:error, :invalid, String.t()}
  def by_passphrase(json?, command, outcome) do
    terminal = Ehosctl.Terminal.current()

    {shown?, stream, sealed} =
      if json?,
        do: {terminal.error_terminal?(), "standard error", :passphrase_on_stderr},
        else: {terminal.output_terminal?(), "output", :passphrase}

    if shown?,
      do: {:ok, sealed},
      else:
        {:error, :invalid,
         "age asks for a passphrase, and can print one, so `#{command}` runs only at a " <>
           "terminal. Do not redirect its #{stream}. #{outcome}"}
  end

  @doc """
  The passphrase of the state of the installation `name` (`Ehosctl.Server.passphrase/2`), which the
  copy holds, or a refusal when there is none that can encrypt a state.
  """
  @spec passphrase(String.t(), keyword()) ::
          {:ok, String.t()} | {:error, :failed, String.t()}
  def passphrase(name, opts) do
    passphrase = Ehosctl.Server.passphrase(name, opts)

    if EhosPlatform.Server.valid_passphrase?(passphrase),
      do: {:ok, passphrase},
      else:
        {:error, :failed,
         "Set EHOS_STATE_PASSPHRASE to the passphrase of the state of this installation, at " <>
           "least 16 characters. The copy holds it. ehosctl wrote nothing."}
  end

  @doc """
  Checks with OpenTofu that the passphrase in `opts` opens the state of the installation `name`
  (`Ehosctl.ServerState`). `writes` says in the refusal what the command does only then: "exports a
  copy".
  """
  @spec opens(String.t(), Optimus.ParseResult.t(), String.t(), keyword()) ::
          :ok | {:error, Ehosctl.Output.kind(), Failure.message()}
  def opens(name, parsed, writes, opts) do
    case Ehosctl.ServerState.current().check(name, parsed, opts) do
      :ok ->
        :ok

      {:error, kind, message} ->
        {:error, kind,
         Failure.added(
           message,
           stop(message) <>
             " ehosctl #{writes} only when it reads the server from the state with the " <>
             "state passphrase. It wrote nothing."
         )}
    end
  end

  # `EhosPlatform.Server`'s messages end with no full stop.
  defp stop(%Failure{said: said}), do: stop(said)
  defp stop(said), do: if(String.ends_with?(said, [".", "!", "?"]), do: "", else: ".")

  @doc """
  Whether a folder whose record is `place` (`place/1`) owns the state: one that handed it over does
  not, nor does a copy.

      iex> Ehosctl.SealedCopy.owns_state?(%{"owner" => false})
      false
  """
  @spec owns_state?(map()) :: boolean()
  def owns_state?(%{"handed_over" => %{}}), do: false
  def owns_state?(%{"owner" => false}), do: false
  def owns_state?(_place), do: true

  # The installation administrator this workstation acts as, from `installation.json`, if any.
  defp administrator(dir) do
    case place(dir) do
      %{"administrator" => name} when is_binary(name) -> name
      _none -> nil
    end
  end

  @doc "What `installation.json` in `dir` records, or an empty map."
  @spec place(Path.t()) :: map()
  # sobelow_skip ["Traversal.FileModule"]
  def place(dir) do
    with {:ok, contents} <- File.read(Path.join(dir, "installation.json")),
         {:ok, %{} = place} <- JSON.decode(contents) do
      place
    else
      _none -> %{}
    end
  end

  @doc """
  What the manifest of a copy of the installation `name`, in `dir`, says, but for its format:
  `owner?` is whether the person who imports it owns the state.
  """
  @spec manifest(Path.t(), String.t(), String.t(), boolean()) :: InstallationCopy.manifest()
  def manifest(dir, name, passphrase, owner?),
    do: %{
      "installation" => name,
      "state_passphrase" => passphrase,
      "exported_at" => DateTime.to_iso8601(Ehosctl.Clock.current().now()),
      "exported_by" => administrator(dir),
      "owner" => owner?,
      "ehosctl" => Ehosctl.version()
    }

  @doc """
  Encrypts `packed` with `age` as `sealed` says, and puts the file at `output`. `unchanged` is
  called last before the file takes its name, and its refusal leaves no file.
  """
  @spec write(binary(), Path.t(), sealed(), Path.t(), boolean(), (-> result)) :: result
        when result: :ok | {:error, Ehosctl.Output.kind(), Failure.message()}
  def write(packed, age, sealed, output, force?, unchanged \\ fn -> :ok end) do
    # The directory holds the public keys and the encrypted copy.
    TmpDir.with_tmp_dir("ehos-export", fn tmp ->
      encrypted = Path.join(tmp, "copy.age")

      with :ok <- encrypted(tmp, age, sealed, packed, encrypted),
           do: placed(encrypted, output, force?, unchanged)
    end)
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

  # The passphrase that age makes when the person gives none is on its terminal, which `--json`
  # keeps out of the standard output.
  defp encrypted(_tmp, age, :passphrase_on_stderr, packed, encrypted) do
    packed
    |> NamedPipe.write(
      &{"", Ehosctl.Runner.current().foreground_on_stderr(age, ["-p", "-o", encrypted, &1], [])}
    )
    |> read_by_age()
  end

  # The encrypted copy is whole only when age succeeded and the pipe took every byte.
  defp read_by_age({:ok, {_output, 0}, :ok}), do: :ok

  defp read_by_age({:ok, {_output, 0}, {:error, _reason}}),
    do: {:error, :failed, "age did not read the whole copy. ehosctl wrote nothing."}

  defp read_by_age({:ok, {output, status}, _written}), do: age_failed(status, output)

  defp read_by_age({:error, message}),
    do: {:error, :failed, Failure.added(message, " ehosctl wrote nothing.")}

  defp age_failed(status, output),
    do:
      {:error, :failed,
       Failure.new("age stopped with status #{status}. ehosctl wrote nothing.",
         tool_output: [{"age", output}]
       )}

  # The file is made empty and readable by its owner alone before the copy goes in, and takes
  # its name only once it is whole. `File.copy/2` copies the bytes alone, not the mode.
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
       Failure.added(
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
       Failure.new("#{output} is there. ehosctl wrote nothing.",
         advice: "Give another --output, or --force to write over it."
       )}

  defp publication({:error, reason}, output),
    do: {:error, :failed, "ehosctl cannot write #{output}: #{:file.format_error(reason)}."}
end
