defmodule Ehosctl.FileLock do
  @moduledoc """
  A lock one `ehosctl` holds against every other on the same machine, as a file: a sign-in's
  while it is kept or renewed (`Ehosctl.TokenStore.with_lock/3`, T-08), and `config.json`'s
  while it is read and written again (`Ehosctl.Config.update/2`).

  A command that holds both takes the sign-in's first, and none takes a sign-in's while it holds
  `config.json`'s, so no two commands each wait for the other. An installation's lock, which the
  `ehosctl server` commands that write `installation.json` or the state, or move the folder, hold,
  `status` excepted (T-47, T-54), is not waited for: a command that finds it refuses at once.
  """

  # How long a command waits for another, and how often it looks: longer than one renewal can
  # take, three requests of thirty seconds each, which `config.json`'s holder never makes.
  @timeout_ms 120_000
  @poll_ms 100
  @check_every 10
  # A lock file with no process id in it, which only an earlier version created, may be being
  # written, unless it is older than this.
  @unwritten_ms 10_000

  @doc """
  Runs `fun` holding the lock `lock`, a file whose directory exists, and returns what it returns.

  The lock is created with the process's id and a random tag in it, in one step that fails when
  another holds it: a hard link, which the directory's file system must support, as a home
  directory's does. It is removed when `fun` returns or raises, but only while it is still this
  one's. A command that finds it waits for up to two minutes, by `Ehosctl.Clock`, and then fails
  with `busy`, which says who holds it, and which files to remove if nobody does. With
  `wait: false` in `opts`, it fails at once, once it has seen whether the lock is stale.

  A lock whose process no longer runs is broken, one breaker at a time: under `<lock>.break`,
  itself created exclusively, the lock is read again and removed only if it is still the dead
  one. Two commands that found it stale cannot both remove it and take it in turn. A process of
  another user runs (`c:Ehosctl.OS.alive?/1`), so a lock whose id a restart gave to one is not
  broken, and the wait for it ends with `busy`. A lock left empty, which only an earlier version
  wrote, is broken ten seconds after it was written, as is one that names an id of 0 or below.
  """
  @spec with_lock(Path.t(), String.t(), (-> result), keyword()) ::
          result | {:error, :failed, Ehosctl.Failure.message()}
        when result: term()
  def with_lock(lock, busy, fun, opts \\ []) do
    timeout = if Keyword.get(opts, :wait, true), do: @timeout_ms, else: 0
    deadline = Ehosctl.Clock.current().monotonic() + timeout
    own = "#{System.pid()} #{Base.url_encode64(:crypto.strong_rand_bytes(9))}"

    with :ok <- acquire(lock, own, busy, deadline, 0) do
      try do
        fun.()
      after
        release(lock, own)
      end
    end
  end

  defp release(file, own) do
    if File.read(file) == {:ok, own}, do: File.rm(file)
  end

  defp acquire(lock, own, busy, deadline, polls) do
    case created(lock, own) do
      :ok ->
        :ok

      {:error, :eexist} ->
        # Whether its process runs is asked once a second, not on every poll: it forks `kill`.
        # A lock just broken is taken at once, so a command that does not wait takes it too.
        if rem(polls, @check_every) == 0 and break_if_stale(lock) == :broken,
          do: acquire(lock, own, busy, deadline, polls + 1),
          else: waited(lock, own, busy, deadline, polls)

      {:error, reason} ->
        {:error, :failed, "#{lock}: ehosctl cannot create it (#{:file.format_error(reason)})."}
    end
  end

  # The lock takes its name with its contents in it, by a hard link to a file written first, which
  # fails when the name is taken. One created empty and written next could be broken as one left
  # empty by a breaker that finds it ten seconds later, while its creator, stopped between the two,
  # takes it all the same: two commands would hold it. A command that halts between the write and
  # the removal leaves the file written first, which no lock reads: its name is random.
  # sobelow_skip ["Traversal.FileModule"]
  defp created(lock, own) do
    written = "#{lock}.#{Base.url_encode64(:crypto.strong_rand_bytes(6), padding: false)}.new"

    try do
      with :ok <- File.write(written, own, [:exclusive]), do: File.ln(written, lock)
    after
      File.rm(written)
    end
  end

  defp waited(lock, own, busy, deadline, polls) do
    if Ehosctl.Clock.current().monotonic() >= deadline do
      {:error, :failed, "#{busy} If no other ehosctl runs, remove #{lock} and #{lock}.break."}
    else
      Ehosctl.Clock.current().sleep(@poll_ms)
      acquire(lock, own, busy, deadline, polls + 1)
    end
  end

  defp break_if_stale(lock) do
    with {:ok, contents} <- File.read(lock),
         true <- stale?(lock, contents) do
      breaker = lock <> ".break"
      own = "#{System.pid()} #{Base.url_encode64(:crypto.strong_rand_bytes(9))}"

      # A breaker is held for a read and a removal. One left by a command that died in between is
      # never broken here, which would let two breakers in: the timeout's message names it.
      case File.open(breaker, [:write, :exclusive]) do
        {:ok, device} ->
          break(device, breaker, own, lock, contents)

        {:error, _another_breaker} ->
          :ok
      end
    end
  end

  defp break(device, breaker, own, lock, contents) do
    written = with :ok <- :file.write(device, own), do: File.close(device)

    try do
      if written == :ok and File.read(lock) == {:ok, contents} and File.rm(lock) == :ok,
        do: :broken,
        else: :kept
    after
      # Removed as its own, or, when it could not be written whole, for nobody else would.
      if written == :ok, do: release(breaker, own), else: File.rm(breaker)
    end
  end

  # A lock is stale when the process that holds it no longer runs. One with no id in it, which an
  # earlier version created empty and wrote next, may be being written, unless it has been empty
  # for longer than that takes; so is one whose id no process has, 0 or below, which `kill -0`
  # would take for a group of processes that runs.
  defp stale?(lock, contents) do
    case Integer.parse(contents) do
      # The id alone is what the first version wrote.
      {pid, rest} when pid > 0 and (rest == "" or binary_part(rest, 0, 1) == " ") ->
        not Ehosctl.OS.current().alive?(pid)

      _unwritten ->
        older_than?(lock, @unwritten_ms)
    end
  end

  # Read by `Ehosctl.Clock`, as the wait is, so a test's virtual clock ages a lock too.
  defp older_than?(file, ms) do
    case File.stat(file, time: :posix) do
      {:ok, %File.Stat{mtime: mtime}} ->
        DateTime.to_unix(Ehosctl.Clock.current().now(), :millisecond) - mtime * 1000 > ms

      {:error, _} ->
        false
    end
  end
end
