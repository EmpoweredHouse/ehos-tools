defmodule Ehosctl.NamedPipe do
  @moduledoc """
  Gives a secret to a program, or takes one from it, where the program reads or writes a path: the
  path is a named pipe, so the secret is in memory alone and never in a file on the disk. The
  copy of an installation goes to and from `age` so (T-45).

  The pipe is in a directory of its own that only this user may enter
  (`EhosPlatform.TmpDir.with_tmp_dir/2`), and both are removed before the call returns, also when
  the function raises.

  Each function calls `fun` with the pipe's path, and `fun` runs the program and waits for it. The
  answer has what `fun` returned and what became of the bytes. The caller accepts them only when
  the program succeeded too: a program that stopped early can leave a part of them.
  """

  alias Ehosctl.Failure
  alias EhosPlatform.TmpDir

  @chunk 65_536

  @doc """
  Gives `contents` to the program that `fun` runs, which reads them once from the pipe.

  Returns what `fun` returned, and `:ok` when the pipe took every byte, or `{:error, :epipe}` when
  the program ended before that, or never opened the pipe. The pipe takes some 64 KB ahead of the
  program, so `:ok` alone does not say that the program read them: its own success does. `{:error, message}` says that there is
  no pipe, and then `fun` was not called.
  """
  @spec write(binary(), (Path.t() -> result)) ::
          {:ok, result, :ok | {:error, :file.posix() | :badarg | :terminated}}
          | {:error, Failure.message()}
        when result: term()
  def write(contents, fun) do
    with_pipe(fn pipe ->
      writer = Task.async(fn -> pipe |> written(contents) |> closed_again(pipe) end)

      result =
        try do
          fun.(pipe)
        catch
          kind, reason ->
            _written = ended(writer, pipe)
            :erlang.raise(kind, reason, __STACKTRACE__)
        end

      {:ok, result, ended(writer, pipe)}
    end)
  end

  @doc """
  Reads what the program that `fun` runs writes to the pipe, up to `max_bytes`.

  Returns what `fun` returned, and `{:ok, bytes}`, which are empty when the program never opened
  the pipe, or `{:error, :too_large}` when it wrote more than `max_bytes`: the rest is read and
  dropped, so that the program ends. `{:error, message}` says that there is no pipe, and then
  `fun` was not called.
  """
  @spec read(non_neg_integer(), (Path.t() -> result)) ::
          {:ok, result,
           {:ok, binary()} | {:error, :too_large | :file.posix() | :badarg | :terminated}}
          | {:error, Failure.message()}
        when result: term()
  def read(max_bytes, fun) do
    with_pipe(fn pipe ->
      # Held open both ways while the program runs, which never waits for another side: the
      # reader opens at once, the bytes of a program that ends before they are read are kept, and
      # the reader comes to the end when this closes, whether the program opened the pipe or not.
      # If macOS does not tell the reader of that close, another one does, as in `closed_again/2`.
      with {:ok, held} <- opened(pipe, [:read, :write]),
           {:ok, result, reader} <- while_held(held, pipe, max_bytes, fun),
           do: {:ok, result, let_through(reader, pipe)}
    end)
  end

  defp while_held(held, pipe, max_bytes, fun) do
    with {:ok, reader} <- reader(pipe, max_bytes), do: {:ok, fun.(pipe), reader}
  after
    :file.close(held)
  end

  defp opened(pipe, modes) do
    with {:error, reason} <- :file.open(pipe, [:raw, :binary | modes]),
         do: {:error, "ehosctl cannot open a pipe: #{:file.format_error(reason)}."}
  end

  defp with_pipe(fun) do
    TmpDir.with_tmp_dir("ehos-pipe", fn dir ->
      pipe = Path.join(dir, "pipe")
      with :ok <- made(Ehosctl.OS.current().find_executable("mkfifo"), pipe), do: fun.(pipe)
    end)
  end

  defp made(nil, _pipe),
    do:
      {:error,
       "ehosctl cannot find mkfifo, with which it passes a secret to a program without a file " <>
         "on the disk."}

  defp made(mkfifo, pipe) do
    case Ehosctl.Runner.current().run(mkfifo, ["-m", "600", pipe], []) do
      {_output, 0} ->
        :ok

      {output, status} ->
        {:error,
         Failure.new("ehosctl cannot make a pipe: mkfifo stopped with status #{status}.",
           tool_output: [{"mkfifo", output}]
         )}
    end
  end

  # Each side opens the pipe `:raw`: a pipe's open waits for the other side, and any other open
  # waits in the VM's one file server, where it would hold up every other use of a file.
  defp written(pipe, contents) do
    with {:ok, file} <- :file.open(pipe, [:write, :raw, :binary]) do
      written = unless_abandoned(file, contents)
      closed = :file.close(file)
      with :ok <- written, do: closed
    end
  end

  # An open that `ended/2` let through has no program behind it: what the pipe's buffer took would
  # count as read.
  defp unless_abandoned(file, contents) do
    receive do
      :ended -> {:error, :epipe}
    after
      0 -> :file.write(file, contents)
    end
  end

  # On macOS, about one program in some thousands that reads a pipe does not see that this side
  # closed it, though it has every byte, and waits for good. The close of a pipe that was opened
  # again reaches it. A program that saw the end loses nothing by it.
  defp closed_again(written, pipe) do
    receive do
      :ended -> written
    after
      100 ->
        passed(pipe)
        closed_again(written, pipe)
    end
  end

  # The program has ended, and the writer is told so. A program that read to the end leaves a
  # writer that is done, and one that stopped on the way gives the writer `:epipe`. One that never
  # opened the pipe leaves the writer in its open, where no message reaches it, until `passed/1`
  # lets it through. That is tried again until the writer ends.
  defp ended(writer, pipe) do
    send(writer.pid, :ended)

    case Task.yield(writer, 100) do
      {:ok, written} ->
        written

      nil ->
        passed(pipe)
        ended(writer, pipe)
    end
  end

  # The program has ended, and this side has closed the pipe: the reader ends too.
  defp let_through(reader, pipe) do
    case Task.yield(reader, 100) do
      {:ok, read} ->
        read

      nil ->
        passed(pipe)
        let_through(reader, pipe)
    end
  end

  # Opens the pipe both ways, which waits for nobody, and closes it: a side that waits in its open
  # goes on, and one that reads comes to the end.
  defp passed(pipe) do
    {:ok, both_ways} = :file.open(pipe, [:read, :write, :raw])
    :ok = :file.close(both_ways)
  end

  # Returns once the reader has the pipe open, so that none of the bytes can go before it. It says
  # so when it cannot open it: `ehosctl` traps exits, so a crash there would leave this waiting.
  defp reader(pipe, max_bytes) do
    caller = self()
    ref = make_ref()

    reader =
      Task.async(fn ->
        opened = opened(pipe, [:read])
        send(caller, {ref, elem(opened, 0)})
        read_and_closed(opened, max_bytes)
      end)

    receive do
      {^ref, :ok} -> {:ok, reader}
      {^ref, :error} -> Task.await(reader)
    end
  end

  defp read_and_closed({:ok, file}, max_bytes) do
    read = read_all(file, max_bytes, 0, [])
    _closed = :file.close(file)
    read
  end

  defp read_and_closed({:error, message}, _max_bytes), do: {:error, message}

  defp read_all(file, max_bytes, size, parts) do
    case :file.read(file, @chunk) do
      {:ok, part} when size + byte_size(part) > max_bytes -> dropped(file)
      {:ok, part} -> read_all(file, max_bytes, size + byte_size(part), [parts, part])
      :eof -> {:ok, IO.iodata_to_binary(parts)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp dropped(file) do
    case :file.read(file, @chunk) do
      {:ok, _part} -> dropped(file)
      _ended -> {:error, :too_large}
    end
  end
end
