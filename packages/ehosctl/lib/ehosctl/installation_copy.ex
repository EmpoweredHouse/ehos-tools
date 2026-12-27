defmodule Ehosctl.InstallationCopy do
  @moduledoc """
  The copy of an installation that one installation administrator hands another (T-45), before
  `age` encrypts it and after `age` opens it: a `tar.gz` of `~/.ehos/<name>/` and a manifest,
  `ehos-export.json`, which holds the state passphrase. It is packed and unpacked in memory, so
  that `Ehosctl.NamedPipe` can take it to and from `age` with no plain copy on the disk.

  The copy leaves out what the next commands write again on the other workstation: OpenTofu's
  working directory (`tofu/`, with the provider's program for this one), the tunnel's files and the
  kubeconfig, the cluster's administrator credential. A copy that is read back holds only regular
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
  # What the tar around the files may add to them: a header for each, a second one for a long path,
  # and the padding of both to whole blocks.
  @max_tar_bytes @max_bytes + @max_files * 4_096
  # A long path or a file's attributes take far less than this in a member's extended header, and
  # the manifest holds a few short values.
  @max_header_bytes 16 * 1024
  # All of them together, with a block for each: room for one before every file.
  @max_headers_bytes 2 * 1024 * 1024
  @max_manifest_bytes 64 * 1024
  # The records that `import` decodes hold a few KB.
  @records ~w(installation.json server.tfvars.json)
  @max_record_bytes 1024 * 1024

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
  def left_out?("tunnel." <> _rest), do: true
  def left_out?("kubeconfig"), do: true
  def left_out?("adopt." <> _rest), do: true
  def left_out?(".terraform.tfstate.lock.info"), do: true

  def left_out?("." <> _rest = path),
    do: path |> String.split("/") |> hd() |> String.ends_with?(".tmp")

  def left_out?(path), do: String.ends_with?(path, ".tfplan")

  @doc """
  The most bytes a packed copy may have. A reader of one stops there, and answers `too_large/0`.
  """
  @spec max_packed_bytes() :: pos_integer()
  def max_packed_bytes, do: @max_tar_bytes

  @doc "The refusal of a copy larger than an installation's folder."
  @spec too_large() :: {:error, String.t()}
  def too_large,
    do:
      {:error,
       "The copy holds more than #{mib(@max_bytes)} MiB, more than an " <>
         "installation's folder. ehosctl reads none of it."}

  @doc """
  The copy of the installation `name`, whose directory is `dir`, with `manifest`, as the bytes of a
  `tar.gz`. A link or a special file in the directory is refused: the copy holds regular files
  alone. So is a directory over a limit of `unpack/1`: the receiver could not open the copy.
  """
  @spec pack(Path.t(), String.t(), manifest()) :: {:ok, binary()} | {:error, String.t()}
  def pack(dir, name, manifest) do
    manifest = JSON.encode!(manifest)

    with {:ok, files} <- files(dir, ""),
         :ok <- within_limits(dir, [{@manifest, byte_size(manifest)} | files]) do
      members = [
        {manifest, @manifest}
        | Enum.map(files, fn {path, _size} ->
            {String.to_charlist(Path.join(dir, path)), "#{name}/#{path}"}
          end)
      ]

      case tar(members) do
        {:ok, tar} -> {:ok, :zlib.gzip(tar)}
        {:error, :efbig} -> over(dir, "holds", "#{mib(@max_bytes)} MiB")
        {:error, reason} -> {:error, "ehosctl cannot write the copy: #{inspect(reason)}."}
      end
    end
  end

  defp within_limits(dir, files) do
    record =
      Enum.find(files, fn {path, size} -> path in @records and size > @max_record_bytes end)

    cond do
      record ->
        over(Path.join(dir, elem(record, 0)), "is", "#{mib(@max_record_bytes)} MiB")

      length(files) > @max_files ->
        over(dir, "holds", "#{@max_files - 1} files")

      Enum.sum_by(files, &elem(&1, 1)) > @max_bytes ->
        over(dir, "holds", "#{mib(@max_bytes)} MiB")

      true ->
        :ok
    end
  end

  defp over(path, verb, limit),
    do:
      {:error,
       "#{path} #{verb} more than #{limit}, and ehosctl server import refuses such a copy. " <>
         "Move what does not belong to the installation out of its directory."}

  defp mib(bytes), do: div(bytes, 1024 * 1024)

  # `:erl_tar` writes to a file or to what `init/3` is given: here, a file in memory. A member is
  # its contents, a binary, or the path of its file, a charlist, and its name in the tar.
  # A file can grow after its size was read, so what is written is bounded too: `in_memory/2` throws,
  # since `:erl_tar` crashes on the error of a write.
  defp tar(members) do
    with {:ok, memory} <- :file.open("", [:ram, :read, :write, :binary]) do
      added = added(memory, members)
      _closed = :file.close(memory)
      added
    end
  end

  defp added(memory, members) do
    with {:ok, tar} <- :erl_tar.init(memory, :write, &in_memory/2),
         :ok <- add_all(tar, members),
         :ok <- :erl_tar.close(tar),
         {:ok, size} <- :file.position(memory, :eof),
         do: :file.pread(memory, 0, size)
  catch
    {:error, :efbig} -> {:error, :efbig}
  end

  defp in_memory(:write, {memory, bytes}) do
    {:ok, position} = :file.position(memory, :cur)

    if position + IO.iodata_length(bytes) > @max_tar_bytes,
      do: throw({:error, :efbig}),
      else: :file.write(memory, bytes)
  end

  defp in_memory(:position, {memory, position}), do: :file.position(memory, position)
  defp in_memory(:close, _memory), do: :ok

  defp add_all(tar, members) do
    Enum.reduce_while(members, :ok, fn {contents, name}, :ok ->
      case :erl_tar.add(tar, contents, String.to_charlist(name), []) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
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
      {:ok, :regular, size} -> {:cont, {:ok, acc ++ [{path, size}]}}
      {:ok, :directory, _size} -> directory(dir, path, acc)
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
      {:ok, %File.Stat{type: type, size: size}} when type in [:regular, :directory] ->
        {:ok, type, size}

      {:ok, %File.Stat{type: type}} ->
        {:error,
         "#{Path.join(dir, path)} is a #{type}, not a file. ehosctl copies regular files alone. " <>
           "Move it out of the directory."}

      {:error, reason} ->
        {:error, "ehosctl cannot read #{Path.join(dir, path)}: #{:file.format_error(reason)}."}
    end
  end

  @doc """
  Reads the copy in `packed`, the bytes `pack/3` gives: its manifest, and each file under the
  installation's directory, by its path there. A copy of another format, one whose manifest names no
  installation that may be a server's, one that holds anything but regular files under that
  installation's directory, or one of more than 64 MiB or 1000 files is refused. Whoever has the
  receiver's public key can write the file, so what it inflates to is bounded before it is read.
  """
  @spec unpack(binary()) :: {:ok, manifest(), [entry()]} | {:error, String.t()}
  def unpack(packed) do
    with {:ok, tar} <- inflated(packed),
         :ok <- readable(tar),
         {:ok, members} <- members(tar),
         :ok <- regular(members),
         :ok <- bounded(members),
         {:ok, files} <- extracted(tar),
         {:ok, manifest} <- manifest(files),
         {:ok, name} <- name(manifest) do
      entries(List.keydelete(files, @manifest, 0), name, manifest)
    end
  end

  # A small file can inflate to any size, so it is inflated a part at a time, up to the limit.
  defp inflated(packed) do
    zlib = :zlib.open()

    try do
      # The window's 15 bits, and 16 for gzip's header.
      :ok = :zlib.inflateInit(zlib, 31)
      inflated(zlib, :zlib.safeInflate(zlib, packed), 0, [])
    rescue
      # Bytes that are not gzip's, or that end too soon.
      ErlangError -> not_a_copy()
    after
      :zlib.close(zlib)
    end
  end

  defp inflated(zlib, {more, part}, size, parts) do
    size = size + IO.iodata_length(part)

    cond do
      size > @max_tar_bytes -> too_large()
      more == :continue -> inflated(zlib, :zlib.safeInflate(zlib, []), size, [parts, part])
      true -> whole(zlib, [parts, part])
    end
  end

  # `inflateEnd/1` raises when the stream stopped before its end.
  defp whole(zlib, parts) do
    :ok = :zlib.inflateEnd(zlib)
    {:ok, IO.iodata_to_binary(parts)}
  end

  # What `:erl_tar` would read without a bound: a sparse member of a few bytes, whose holes it
  # fills in memory or reads for ever, and an extended header of any size. The members are walked as
  # it walks them, by the size in each one's own header, which an extended header does not change
  # there. The contents of a file are skipped: a file may be a tar itself.
  defp readable(tar), do: readable(tar, 0)

  # The first empty block ends a tar, or makes `:erl_tar` refuse it.
  defp readable(<<0::size(512)-unit(8), _rest::binary>>, _headers), do: :ok

  defp readable(<<block::binary-size(512), rest::binary>>, headers) do
    with true <- header?(block),
         {:ok, type, size} <- member(block),
         headers = headers + extended(type, size),
         true <- headers <= @max_headers_bytes do
      readable(after_contents(rest, size), headers)
    else
      :sparse -> special_file()
      _too_large_or_no_header -> not_a_copy()
    end
  end

  defp readable(_end, _headers), do: :ok

  # The type of a member, and how many bytes of contents follow its header.
  defp member(<<_name::binary-size(156), ?S, _rest::binary>>), do: :sparse

  defp member(
         <<_name::binary-size(124), size::binary-size(12), _times::binary-size(20), type,
           _rest::binary>>
       ) do
    case octal(size) do
      {:ok, size} when type in ~c"xgLK" and size > @max_header_bytes -> :too_large
      # A link or a directory has no contents, whatever its size says.
      {:ok, _size} when type in ~c"125" -> {:ok, type, 0}
      {:ok, size} -> {:ok, type, size}
      :error -> :error
    end
  end

  # The bytes of an extended header, its own block among them.
  defp extended(type, size) when type in ~c"xgLK", do: 512 + size
  defp extended(_type, _size), do: 0

  # Contents take whole blocks.
  defp after_contents(rest, size) do
    blocks = size + Integer.mod(-size, 512)

    case rest do
      <<_contents::binary-size(^blocks), rest::binary>> -> rest
      _cut_short -> ""
    end
  end

  # A header holds the sum of its bytes, in which the sum's own 8 count as spaces. Some programs
  # add the bytes as signed numbers.
  defp header?(<<before::binary-size(148), sum::binary-size(8), rest::binary>>) do
    bytes = :binary.bin_to_list(before) ++ ~c"        " ++ :binary.bin_to_list(rest)
    signed = Enum.sum_by(bytes, &if(&1 > 127, do: &1 - 256, else: &1))
    octal(sum) in [{:ok, Enum.sum(bytes)}, {:ok, signed}]
  end

  # As `:erl_tar` reads a number: spaces and zero bytes count for nothing, wherever they are, and a
  # field of nothing else is 0, also a checksum.
  defp octal(field) do
    case Integer.parse("0" <> String.replace(field, [" ", <<0>>], ""), 8) do
      {number, ""} -> {:ok, number}
      _other -> :error
    end
  end

  # `:erl_tar` raises on some values it cannot read, such as a time that is no number.
  defp members(tar) do
    case :erl_tar.table({:binary, tar}, [:verbose]) do
      {:ok, members} -> {:ok, members}
      {:error, _reason} -> not_a_copy()
    end
  rescue
    _unreadable -> not_a_copy()
  end

  defp regular(members) do
    if Enum.all?(members, &(elem(&1, 1) in [:regular, :directory])),
      do: :ok,
      else: special_file()
  end

  defp special_file,
    do: {:error, "The copy holds a link or a special file. ehosctl reads regular files alone."}

  defp bounded(members) when length(members) > @max_files,
    do:
      {:error,
       "The copy holds more than #{@max_files} files, more than an installation's folder. " <>
         "ehosctl reads none of it."}

  defp bounded(members) do
    if Enum.sum_by(members, &elem(&1, 2)) <= @max_bytes,
      do: :ok,
      else: too_large()
  end

  defp extracted(tar) do
    case :erl_tar.extract({:binary, tar}, [:memory]) do
      {:ok, files} ->
        {:ok, Enum.map(files, fn {path, contents} -> {to_string(path), contents} end)}

      {:error, _reason} ->
        not_a_copy()
    end
  rescue
    _unreadable -> not_a_copy()
  end

  defp manifest(files) do
    with {_path, contents} when byte_size(contents) <= @max_manifest_bytes <-
           List.keyfind(files, @manifest, 0),
         {:ok, %{"format" => @format} = manifest} <- JSON.decode(contents) do
      {:ok, manifest}
    else
      {:ok, %{"format" => format}}
      when is_integer(format) and format > @format and format < 1_000 ->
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

      Enum.any?(entries, fn {path, contents} ->
        path in @records and byte_size(contents) > @max_record_bytes
      end) ->
        not_a_copy()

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
