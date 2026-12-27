defmodule Ehosctl.InstallationCopy do
  @moduledoc """
  The copy of an installation that one installation administrator hands another (T-45), before
  `age` encrypts it and after `age` opens it: a `tar.gz` of `~/.ehos/<name>/` and a manifest,
  `ehos-export.json`, which holds the state passphrase.

  The copy leaves out what the next commands write again on the other workstation: OpenTofu's
  working directory (`tofu/`, with the provider's program for this one), the tunnel's files and the
  kubeconfig, the cluster's administrator credential. It leaves out the backups of EHOS's database
  too (`Ehosctl.ServerBackup`), which can be larger than all the rest. A copy that is read back holds only regular
  files under one directory, the installation's, so that it cannot write anywhere else, and none
  of those: a kubeconfig or a tunnel's record from the sender would point the receiver's commands
  at a cluster of the sender's choice.
  """

  @manifest "ehos-export.json"
  @format 1
  # An installation's folder holds a state, its records and a release's modules: a few MB. The
  # copy is read into memory, so a file that inflates past this is refused before it is.
  @max_bytes 64 * 1024 * 1024
  # An installation's folder without `tofu/` holds a few dozen files.
  @max_files 1_000

  @typedoc """
  What `ehos-export.json` holds: the format of the copy, the installation's name, the state
  passphrase, whether the copy owns the state, when and by whom it was made, and the `ehosctl`
  that made it.
  """
  @type manifest :: %{required(String.t()) => String.t() | integer() | boolean() | nil}

  @typedoc "A file of the copy: its path under the installation's directory, and its contents."
  @type entry :: {Path.t(), binary()}

  @doc "The name of the manifest in the copy."
  @spec manifest_name() :: String.t()
  def manifest_name, do: @manifest

  @doc "The format of the copy this `ehosctl` writes and reads."
  @spec format() :: pos_integer()
  def format, do: @format

  @doc """
  Whether the file at `path`, relative to the installation's directory, stays out of the copy.

      iex> Ehosctl.InstallationCopy.left_out?("tofu/providers/registry.opentofu.org/x")
      true

      iex> Ehosctl.InstallationCopy.left_out?("tofu/terraform.tfstate")
      true

      iex> Ehosctl.InstallationCopy.left_out?("tunnel.pid")
      true

      iex> Ehosctl.InstallationCopy.left_out?("terraform.tfstate")
      false

  The backups of EHOS's database stay on the computer that made them:

      iex> Ehosctl.InstallationCopy.left_out?("backups/ehos-office-0.48.0-20261226T100000Z.age")
      true

  A command that stopped can leave a plan, the plain state of an `adopt`, or the directory of a
  write that `EhosPlatform.PrivateFile` had not finished, which may hold the kubeconfig:

      iex> Ehosctl.InstallationCopy.left_out?("adopt.tfstate")
      true

      iex> Ehosctl.InstallationCopy.left_out?("up.tfplan")
      true

      iex> Ehosctl.InstallationCopy.left_out?(".kubeconfig.AbCdEfGhIjKl.tmp/kubeconfig")
      true

  OpenTofu's lock file says that a plan or an apply runs on this computer, which is not true of
  the copy (`ehosctl server export --hand-over` refuses while it is there):

      iex> Ehosctl.InstallationCopy.left_out?(".terraform.tfstate.lock.info")
      true
  """
  @spec left_out?(Path.t()) :: boolean()
  def left_out?("tofu"), do: true
  def left_out?("tofu/" <> _rest), do: true
  def left_out?("backups"), do: true
  def left_out?("backups/" <> _rest), do: true
  def left_out?("tunnel." <> _rest), do: true
  def left_out?("kubeconfig"), do: true
  def left_out?("adopt." <> _rest), do: true
  def left_out?(".terraform.tfstate.lock.info"), do: true

  def left_out?("." <> _rest = path),
    do: path |> String.split("/") |> hd() |> String.ends_with?(".tmp")

  def left_out?(path), do: String.ends_with?(path, ".tfplan")

  @doc """
  Writes to `tar` the copy of the installation `name`, whose directory is `dir`, with `manifest`.
  A link or a special file in the directory is refused: the copy holds regular files alone.
  """
  # sobelow_skip ["Traversal.FileModule"]
  @spec pack(Path.t(), String.t(), manifest(), Path.t()) :: :ok | {:error, String.t()}
  def pack(dir, name, manifest, tar) do
    with {:ok, files} <- files(dir, "") do
      entries =
        [{~c"#{@manifest}", JSON.encode!(manifest)}] ++
          Enum.map(
            files,
            &{String.to_charlist("#{name}/#{&1}"), String.to_charlist(Path.join(dir, &1))}
          )

      case :erl_tar.create(String.to_charlist(tar), entries, [:compressed]) do
        :ok -> :ok
        {:error, reason} -> {:error, "ehosctl cannot write the copy: #{inspect(reason)}."}
      end
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp files(dir, under) do
    case File.ls(Path.join(dir, under)) do
      {:ok, names} ->
        names
        |> Enum.sort()
        |> Enum.map(&(Path.join(under, &1) |> String.trim_leading("/")))
        |> Enum.reject(&left_out?/1)
        |> Enum.reduce_while({:ok, []}, &add(dir, &1, &2))

      {:error, reason} ->
        {:error, "ehosctl cannot read #{Path.join(dir, under)}: #{:file.format_error(reason)}."}
    end
  end

  defp add(dir, path, {:ok, acc}) do
    case kind(dir, path) do
      {:ok, :regular} -> {:cont, {:ok, acc ++ [path]}}
      {:ok, :directory} -> directory(dir, path, acc)
      {:error, message} -> {:halt, {:error, message}}
    end
  end

  defp directory(dir, path, acc) do
    case files(dir, path) do
      {:ok, files} -> {:cont, {:ok, acc ++ files}}
      error -> {:halt, error}
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp kind(dir, path) do
    case File.lstat(Path.join(dir, path)) do
      {:ok, %File.Stat{type: type}} when type in [:regular, :directory] ->
        {:ok, type}

      {:ok, %File.Stat{type: type}} ->
        {:error,
         "#{Path.join(dir, path)} is a #{type}, not a file. ehosctl copies regular files alone. " <>
           "Move it out of the directory."}

      {:error, reason} ->
        {:error, "ehosctl cannot read #{Path.join(dir, path)}: #{:file.format_error(reason)}."}
    end
  end

  @doc """
  Reads the copy in `tar`: its manifest, and each file under the installation's directory, by its
  path there. The backups that an export of an `ehosctl` that did not know them holds are left
  out, unread. A copy of another format, one whose manifest names no installation that may be a
  server's, or one that holds anything but regular files under that installation's directory, is
  refused.
  """
  @spec unpack(Path.t()) :: {:ok, manifest(), [entry()]} | {:error, String.t()}
  def unpack(tar) do
    with {:ok, members} <- members(tar),
         :ok <- regular(members),
         members = Enum.reject(members, &backup?(elem(&1, 0))),
         :ok <- bounded(members),
         {:ok, files} <- extracted(tar, Enum.map(members, &elem(&1, 0))),
         {:ok, manifest} <- manifest(files),
         {:ok, name} <- name(manifest) do
      entries(List.keydelete(files, @manifest, 0), name, manifest)
    end
  end

  defp members(tar) do
    case :erl_tar.table(String.to_charlist(tar), [:compressed, :verbose]) do
      {:ok, members} -> {:ok, members}
      {:error, _reason} -> not_a_copy()
    end
  end

  defp regular(members) do
    if Enum.all?(members, &(elem(&1, 1) in [:regular, :directory])),
      do: :ok,
      else:
        {:error, "The copy holds a link or a special file. ehosctl reads regular files alone."}
  end

  # In any case of its letters, as macOS's file system reads it.
  defp backup?(path) do
    case path |> to_string() |> String.downcase() |> String.split("/") do
      [_installation, "backups" | _rest] -> true
      _other -> false
    end
  end

  defp bounded(members) when length(members) > @max_files,
    do:
      {:error,
       "The copy holds more than #{@max_files} files, more than an installation's folder. " <>
         "ehosctl reads none of it."}

  defp bounded(members) do
    if Enum.sum_by(members, &elem(&1, 2)) <= @max_bytes,
      do: :ok,
      else:
        {:error,
         "The copy holds more than #{div(@max_bytes, 1024 * 1024)} MiB, more than an " <>
           "installation's folder. ehosctl reads none of it."}
  end

  defp extracted(tar, paths) do
    case :erl_tar.extract(String.to_charlist(tar), [:compressed, :memory, files: paths]) do
      {:ok, files} ->
        {:ok, Enum.map(files, fn {path, contents} -> {to_string(path), contents} end)}

      {:error, _reason} ->
        not_a_copy()
    end
  end

  defp manifest(files) do
    with {_path, contents} <- List.keyfind(files, @manifest, 0),
         {:ok, %{"format" => @format} = manifest} <- JSON.decode(contents) do
      {:ok, manifest}
    else
      {:ok, %{"format" => format}} when is_integer(format) and format > @format ->
        {:error,
         "The copy is of format #{format}, which a later ehosctl wrote. Upgrade ehosctl, then " <>
           "import it again."}

      _other ->
        not_a_copy()
    end
  end

  defp name(%{"installation" => name}) when is_binary(name) do
    if EhosPlatform.Server.valid_name?(name), do: {:ok, name}, else: not_a_copy()
  end

  defp name(_manifest), do: not_a_copy()

  defp entries(files, name, manifest) do
    prefix = name <> "/"
    inside = Enum.all?(files, fn {path, _contents} -> inside?(path, prefix) end)

    # A copy written during an apply, by an ehosctl that did not leave it out yet, holds OpenTofu's
    # lock file: it says only that the apply ran there, so it is dropped rather than refused.
    entries =
      files
      |> Enum.map(fn {path, contents} -> {String.replace_prefix(path, prefix, ""), contents} end)
      |> Enum.reject(fn {path, _contents} ->
        String.downcase(path) == ".terraform.tfstate.lock.info"
      end)

    cond do
      not inside ->
        {:error,
         "The copy holds a file outside the directory of the installation #{name}. ehosctl " <>
           "imports nothing from it."}

      # macOS's file system ignores case: `KUBECONFIG` there is the file `kubeconfig` opens.
      Enum.any?(entries, fn {path, _contents} -> path |> String.downcase() |> left_out?() end) ->
        {:error,
         "The copy holds a kubeconfig, a file of the tunnel or of OpenTofu, which " <>
           "`ehosctl server export` leaves out. ehosctl imports nothing from it."}

      # On macOS, `INSTALLATION.JSON` would be the record that the import marks as a copy,
      # unmarked.
      Enum.any?(entries, fn {path, _contents} -> respelled?(path) end) ->
        {:error,
         "The copy holds a record of the installation spelled in other letters than export " <>
           "writes it. ehosctl imports nothing from it."}

      true ->
        {:ok, manifest, entries}
    end
  end

  defp respelled?(path) do
    lower = String.downcase(path)
    lower != path and lower in ~w(installation.json server.tfvars.json terraform.tfstate)
  end

  # A path that leaves the directory, through `..` or from `/`, is not inside it. `.` and an empty
  # segment are refused too: `:erl_tar` normalizes them in an ordinary header, but keeps the path
  # of a PAX header as it is written, and `left_out?/1` reads the path as it is.
  defp inside?(path, prefix) do
    String.starts_with?(path, prefix) and path != prefix and
      Enum.all?(String.split(path, "/"), &(&1 not in ["", ".", ".."]))
  end

  defp not_a_copy,
    do:
      {:error,
       "The file opened, but it is not a copy of an installation that ehosctl server export " <>
         "wrote."}
end
