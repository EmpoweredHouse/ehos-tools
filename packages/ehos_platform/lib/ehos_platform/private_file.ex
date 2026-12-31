defmodule EhosPlatform.PrivateFile do
  @moduledoc """
  Writes a file that only its owner can read, from before it holds a byte, and whole: a command
  cut short leaves the file before, never half of a new one (ehos-tools T-30). An installation's
  files in `~/.ehos/<name>/` and `ehosctl`'s configuration and sign-ins are written so.

  `create/1` makes such a file before the secret it is for, wherever a person asked for it.
  """

  import Bitwise

  @doc """
  Writes `contents` to `file` through a new file beside it, renamed over `file` once it is
  written and flushed.

  The new file is made inside a new directory, which is made `0700` while it is still empty, so
  no other user can open the file whatever the mode of `file`'s own directory; the file is `0600`
  too. A file that was at `file` is replaced, not written through, so whoever opened it keeps
  reading the old contents, and a link at `file` is replaced rather than followed. On a failure,
  what was made beside `file` is removed and `file` is left as it was.

  Once `file` is written, what an earlier write killed before its rename left beside it is
  removed too (`remove_leftovers/2`), when it is more than an hour older than `file`. A write
  takes far less; one that stalls for more than an hour, stopped or on a filesystem that hangs,
  can find its directory removed and fail with `{:error, :enoent}`, leaving `file` as it was.
  """
  @spec write(Path.t(), iodata()) :: :ok | {:error, File.posix()}
  def write(file, contents) do
    with :ok <- written_whole(file, contents) do
      remove_abandoned(file)
    end
  end

  # Measured against the file just written, so the time is the filesystem's own, the clock the
  # leftovers' times were set by.
  @abandoned_after 3600

  # sobelow_skip ["Traversal.FileModule"]
  defp remove_abandoned(file) do
    case File.lstat(file, time: :posix) do
      {:ok, %File.Stat{mtime: written, uid: owner}} ->
        remove_owned(Path.dirname(file), owner, written - @abandoned_after)

      {:error, _reason} ->
        :ok
    end
  end

  # Random rather than `System.unique_integer/1`, which repeats from one run to the next, and made
  # with `mkdir`, which fails on anything already at that path, so a file or a link there is
  # neither written through nor removed.
  # sobelow_skip ["Traversal.FileModule"]
  defp written_whole(file, contents) do
    dir = beside(file)

    with :ok <- File.mkdir(dir) do
      temporary = Path.join(dir, Path.basename(file))

      dir
      |> written(temporary, contents)
      |> renamed(temporary, file)
      |> cleaned(dir, temporary)
    end
  end

  defp beside(file),
    do:
      Path.join(
        Path.dirname(file),
        ".#{Path.basename(file)}.#{Base.url_encode64(:crypto.strong_rand_bytes(9))}.tmp"
      )

  defp written(dir, temporary, contents) do
    with :ok <- File.chmod(dir, 0o700),
         {:ok, device} <- File.open(temporary, [:write, :exclusive, :binary]) do
      written_to(device, temporary, contents)
    end
  end

  defp written_to(device, temporary, contents) do
    with :ok <- File.chmod(temporary, 0o600),
         :ok <- IO.binwrite(device, contents),
         :ok <- :file.sync(device) do
      File.close(device)
    else
      error ->
        File.close(device)
        error
    end
  end

  defp renamed(:ok, temporary, file), do: File.rename(temporary, file)
  defp renamed(error, _temporary, _file), do: error

  defp cleaned(result, dir, temporary) do
    _removed = File.rm(temporary)
    _removed = File.rmdir(dir)
    result
  end

  @typedoc "A file that `create/1` made and holds open."
  @opaque created :: {Path.t(), :file.fd(), {non_neg_integer(), non_neg_integer()}}

  @doc """
  Makes `file`, empty and readable only by its owner, and holds it open, for a secret that is given
  one time: its place is certain before the secret is asked for. Then `fill/2` it, or `discard/1`
  it.

  It is made as `write/2` makes one, inside a new directory that no other user can open, so nobody
  else can hold it open since before its mode was set. A hard link then gives it its name, and
  replaces nothing: where something has that name, a link that leads nowhere included, the answer
  is `{:error, :eexist}`.

  The answer is `{:error, :shared}` where others could read the file all the same: on a filesystem
  that keeps no mode, and in a directory where they can rename what is in it, and so put a
  directory of their own in the place of the new one. The directories above that one are not looked
  at: whoever can rename one of them can still get the secret. What the secret needs is tried here,
  before it is asked for: a filesystem that has no room, or cannot flush a file or link it, gives
  its own error.

  Where another program takes the file as soon as it has its name, the answer is
  `{:error, :enoent}`. An empty file can stay at the path then, with the mode that the umask gives
  it: nothing tells it from one of that program's, so it is not removed. No secret goes to it.
  """
  @spec create(Path.t()) :: {:ok, created()} | {:error, :shared | File.posix()}
  def create(file) do
    with :ok <- unshared(Path.dirname(file)),
         {:ok, made} <- placed(file, beside(file)),
         {:error, reason} <- held(file, made) do
      _removed = removed(file, identity(made))
      {:error, reason}
    end
  end

  # Whoever can write to a directory can rename what is in it, unless it is sticky, as `/tmp` is:
  # then only an entry's owner can, and the directory's, who must be root here. The directories
  # above it are not asked.
  # sobelow_skip ["Traversal.FileModule"]
  defp unshared(dir) do
    case File.stat(dir) do
      {:ok, %File.Stat{mode: mode}} when (mode &&& 0o022) == 0 -> :ok
      {:ok, %File.Stat{mode: mode, uid: 0}} when (mode &&& 0o1000) != 0 -> :ok
      {:ok, _others_rename_in_it} -> {:error, :shared}
      {:error, reason} -> {:error, reason}
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp placed(file, dir) do
    with :ok <- File.mkdir(dir) do
      temporary = Path.join(dir, Path.basename(file))
      linked = linked(dir, temporary, file)
      _removed = File.rm(temporary)
      alone(linked, File.rmdir(dir), file)
    end
  end

  # A name left in the directory would be a second one of the file, which nobody would look for, so
  # neither name holds a secret then.
  defp alone({:ok, made}, {:error, reason}, file) do
    _removed = removed(file, identity(made))
    {:error, left_there(reason)}
  end

  defp alone(linked, _removed, _file), do: linked

  # `rmdir` says "exists" of a directory that is not empty, as `create/1` does of a name taken.
  defp left_there(:eexist), do: :enotempty
  defp left_there(reason), do: reason

  # sobelow_skip ["Traversal.FileModule"]
  defp linked(dir, temporary, file) do
    with :ok <- File.chmod(dir, 0o700),
         {:ok, device} <- :file.open(temporary, [:write, :exclusive, :raw, :binary]),
         tried = tried(device, temporary),
         :ok <- :file.close(device),
         {:ok, made} <- tried,
         :ok <- File.ln(temporary, file),
         do: {:ok, made}
  end

  # What a secret needs of its place: a mode, room, and a flush. The bytes are random, since a
  # filesystem that compresses needs no room for zeros.
  # sobelow_skip ["Traversal.FileModule"]
  defp tried(device, temporary) do
    with :ok <- File.chmod(temporary, 0o600),
         :ok <- :file.write(device, :crypto.strong_rand_bytes(4096)),
         :ok <- :file.sync(device),
         {:ok, 0} <- :file.position(device, 0),
         :ok <- :file.truncate(device),
         do: private(device)
  end

  # The file a device holds, as it is itself, whatever has its name: only its owner reads it.
  defp private(device) do
    with {:ok, info} <- :file.read_file_info(device) do
      stat = File.Stat.from_record(info)
      if (stat.mode &&& 0o077) == 0, do: {:ok, stat}, else: {:error, :shared}
    end
  end

  # Opened by its own name, once it has no other: a network filesystem keeps a file whose name goes
  # while it is open under another one, and some number a file by its name. The name can lead to
  # another file by now, and the open makes one where it is gone, so what was opened is asked too:
  # it is private, empty and of the same owner, or no secret goes to it.
  defp held(file, made) do
    with {:ok, device} <- :file.open(file, [:read, :write, :raw, :binary]),
         do: same({file, device}, made, private(device))
  end

  defp same({file, device}, %{uid: owner}, {:ok, %{uid: owner, size: 0} = there}),
    do: {:ok, {file, device, identity(there)}}

  defp same({_file, device}, _made, {:ok, _another}), do: closed(device, :enoent)

  # `tried/2` saw that the file that was made is private, so one that is not is another.
  defp same({_file, device}, _made, {:error, :shared}), do: closed(device, :enoent)
  defp same({_file, device}, _made, {:error, reason}), do: closed(device, reason)

  defp closed(device, reason) do
    _closed = :file.close(device)
    {:error, reason}
  end

  @doc """
  Writes `contents` to the file that `create/1` made, and closes it. They go to that file alone:
  when it is at its path no more, nothing is written, not to what took its place either, and the
  answer is `{:error, :enoent}`. After any other error, the file can hold them: `discard/1` it.
  """
  @spec fill(created(), iodata()) :: :ok | {:error, File.posix()}
  def fill({file, device, identity}, contents) do
    with :ok <- in_place(file, identity),
         :ok <- :file.write(device, contents),
         :ok <- :file.sync(device),
         do: :file.close(device)
  end

  @doc """
  Closes the file that `create/1` made and removes it, with what a `fill/2` that failed wrote.
  `:ok` says that it is removed. An error says that it can be there still, as on a disk that went
  away: `{:error, :enoent}` where it is not at its path, and what took its place stays.
  """
  @spec discard(created()) :: :ok | {:error, File.posix()}
  def discard({file, device, identity}) do
    # Closed already where `fill/2` failed as it closed it.
    _closed = :file.close(device)
    removed(file, identity)
  end

  # The file of `identity` alone, never another that has its name.
  # sobelow_skip ["Traversal.FileModule"]
  defp removed(file, identity) do
    with :ok <- in_place(file, identity), do: File.rm(file)
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp in_place(file, identity) do
    with {:ok, stat} <- File.lstat(file) do
      if identity(stat) == identity, do: :ok, else: {:error, :enoent}
    end
  end

  defp identity(%File.Stat{major_device: device, inode: inode}), do: {device, inode}

  @doc """
  Removes from `dir` what a `write/2` killed before its rename left there: a directory named
  `.<file>.<12 random characters>.tmp`, owned by the owner of `dir`, that holds nothing or only a
  file named `<file>`. Nothing else is touched: no other entry of `dir`, no directory of another
  shape or owner, and no link in that place. In a `dir` that another user can write to and that
  has no sticky bit, nothing is removed: that user could put a link in the place of a leftover
  between its check and its removal.

  With `before:`, a time in seconds since the epoch, only what was last changed before it is
  removed.
  """
  @spec remove_leftovers(Path.t(), before: integer()) :: :ok
  # sobelow_skip ["Traversal.FileModule"]
  def remove_leftovers(dir, opts \\ []) do
    case File.stat(dir) do
      {:ok, %File.Stat{uid: owner}} -> remove_owned(dir, owner, Keyword.get(opts, :before))
      {:error, _reason} -> :ok
    end
  end

  # Only in a directory of `owner`'s that nobody else can rename in, as Erlang has no `unlinkat`:
  # `rm` follows no link in its last component but does in the leftover's own path, so another
  # who swapped a link in for it after its check would have `rm` remove a file of `owner`'s where
  # the link leads. Each entry is removed alone, never recursively, so a directory of that shape
  # costs one listing. `stat`, not `lstat`, as `ls` follows a link at `dir`.
  # sobelow_skip ["Traversal.FileModule"]
  defp remove_owned(dir, owner, before) do
    case File.stat(dir) do
      {:ok, %File.Stat{uid: ^owner, mode: mode}}
      when (mode &&& 0o022) == 0 or (mode &&& 0o1000) != 0 ->
        dir |> names() |> Enum.each(&remove_leftover(dir, &1, owner, before))

      _shared_or_gone ->
        :ok
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp remove_leftover(dir, name, owner, before) do
    path = Path.join(dir, name)

    with [_name, file] <- Regex.run(~r/\A\.(.+)\.[A-Za-z0-9_-]{12}\.tmp\z/, name),
         {:ok, %File.Stat{type: :directory, uid: ^owner, mtime: changed}} <-
           File.lstat(path, time: :posix),
         true <- before == nil or changed < before,
         {:ok, entries} when entries in [[], [file]] <- File.ls(path) do
      _removed = File.rm(Path.join(path, file))
      _removed = File.rmdir(path)
    end

    :ok
  end

  defp names(dir) do
    case File.ls(dir) do
      {:ok, names} -> names
      {:error, _reason} -> []
    end
  end
end
