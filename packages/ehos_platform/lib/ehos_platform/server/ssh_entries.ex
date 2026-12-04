defmodule EhosPlatform.Server.SshEntries do
  @moduledoc """
  Reads and writes the SSH entries of an installation, `ssh_from.json` in its folder beside the
  state: the addresses the cloud's firewall admits SSH from, each block in an entry that says
  whose it is, and when it changed (ehos-tools T-48).

  An entry has a name, an installation administrator or another holder of a range such as
  `office-vpn`, or none; one or more IPv4 CIDR blocks, each as `EhosPlatform.Server.ssh_cidr/1`
  writes it; and the time it changed. An entry without a name holds one block, which selects it. A
  block is in one entry at most, and a name names one entry at most.

  The server module still takes `ssh_from` as a list: `blocks/1` makes it from the entries.

      {
        "entries": [
          {"name": "ana", "blocks": ["198.51.100.4/32"], "changed_at": "2026-12-04T09:30:00Z"},
          {"blocks": ["192.0.2.0/24"], "changed_at": "2026-11-19T12:00:00Z"}
        ]
      }
  """

  alias EhosPlatform.PrivateFile
  alias EhosPlatform.Server

  @typedoc "One entry: a name or none, its blocks, and the time it changed."
  @type entry :: %{
          name: String.t() | nil,
          blocks: [String.t(), ...],
          changed_at: DateTime.t()
        }

  @file_name "ssh_from.json"

  @doc """
  The path of the entries in the installation's folder `dir`.

      iex> EhosPlatform.Server.SshEntries.path("/home/ana/.ehos/trial")
      "/home/ana/.ehos/trial/ssh_from.json"
  """
  @spec path(Path.t()) :: Path.t()
  def path(dir), do: Path.join(dir, @file_name)

  @doc """
  Reads the entries of the installation's folder `dir`. `:none` when it holds no file of them, as
  an installation from before T-48 does until its next `up`.

  A file that is not entries, a block that `EhosPlatform.Server.ssh_cidr/1` refuses or writes
  otherwise, an entry without a name that holds more than one block, a block in two entries and a
  name given to two entries are refused, with the file's path.
  """
  @spec read(Path.t()) :: {:ok, [entry()]} | :none | {:error, String.t()}
  # sobelow_skip ["Traversal.FileModule"]
  def read(dir) do
    path = path(dir)

    case File.read(path) do
      {:ok, contents} -> parse(path, contents)
      {:error, :enoent} -> :none
      {:error, reason} -> {:error, "#{path} cannot be read: #{:file.format_error(reason)}"}
    end
  end

  @doc """
  Writes `entries` in the installation's folder `dir`, readable by its owner alone, and whole
  (`EhosPlatform.PrivateFile`). An entry without a name is written without the key.
  """
  @spec write(Path.t(), [entry()]) :: :ok | {:error, String.t()}
  def write(dir, entries) do
    path = path(dir)
    json = Jason.encode_to_iodata!(%{"entries" => Enum.map(entries, &encoded/1)}, pretty: true)

    case PrivateFile.write(path, json) do
      :ok -> :ok
      {:error, reason} -> {:error, "#{path} cannot be written: #{:file.format_error(reason)}"}
    end
  end

  @doc """
  The entries of the `up` that makes the server: one entry of `name`, the first installation
  administrator, with every block; without a name, an entry without a name of each block.
  """
  @spec first(String.t() | nil, [String.t()], DateTime.t()) :: [entry()]
  def first(nil, blocks, at), do: unnamed(blocks, at)
  def first(name, blocks, at), do: [%{name: name, blocks: blocks, changed_at: at}]

  @doc """
  An entry without a name of each block, as `up` makes of `--ssh-from`, and of the `ssh_from` an
  installation from before T-48 recorded.
  """
  @spec unnamed([String.t()], DateTime.t()) :: [entry()]
  def unnamed(blocks, at), do: Enum.map(blocks, &%{name: nil, blocks: [&1], changed_at: at})

  @doc """
  Replaces the entries without a name with an entry of each block in `blocks`, as `up --ssh-from`
  does, and keeps the named entries before them. A block given again keeps the time of its entry;
  a block that a named entry holds stays in it.
  """
  @spec replace_unnamed([entry()], [String.t()], DateTime.t()) :: [entry()]
  def replace_unnamed(entries, blocks, at) do
    {unnamed, named} = Enum.split_with(entries, &is_nil(&1.name))
    held = MapSet.new(blocks(named))
    before = Map.new(unnamed, fn %{blocks: [block]} = entry -> {block, entry} end)

    given =
      for block <- blocks,
          not MapSet.member?(held, block),
          do: Map.get(before, block, %{name: nil, blocks: [block], changed_at: at})

    named ++ given
  end

  @doc """
  The module's `ssh_from`: the blocks of each entry, in the entries' order.
  """
  @spec blocks([entry()]) :: [String.t()]
  def blocks(entries), do: Enum.flat_map(entries, & &1.blocks)

  defp encoded(%{name: name, blocks: blocks, changed_at: at}) do
    %{"blocks" => blocks, "changed_at" => DateTime.to_iso8601(at)}
    |> maybe_put("name", name)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp parse(path, contents) do
    case shaped(Jason.decode(contents)) do
      {:ok, entries} ->
        checked(path, entries)

      :error ->
        {:error,
         "#{path} is not a list of SSH entries, each with a name or none, one or more blocks, " <>
           "and the time it changed"}
    end
  end

  defp shaped({:ok, %{"entries" => list}}) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn item, {:ok, entries} ->
      case entry(item) do
        {:ok, entry} -> {:cont, {:ok, entries ++ [entry]}}
        :error -> {:halt, :error}
      end
    end)
  end

  defp shaped(_other), do: :error

  defp entry(%{"blocks" => [_ | _] = blocks, "changed_at" => at} = item) when is_binary(at) do
    name = Map.get(item, "name")

    with true <- name == nil or (is_binary(name) and name != ""),
         true <- Enum.all?(blocks, &is_binary/1),
         {:ok, changed_at, _offset} <- DateTime.from_iso8601(at) do
      {:ok, %{name: name, blocks: blocks, changed_at: changed_at}}
    else
      _not_an_entry -> :error
    end
  end

  defp entry(_other), do: :error

  defp checked(path, entries) do
    with :ok <- each_block_written(entries),
         :ok <- unnamed_hold_one(entries),
         :ok <- once(blocks(entries), "is in more than one entry"),
         :ok <-
           once(for(%{name: name} <- entries, name != nil, do: name), "names more than one entry") do
      {:ok, entries}
    else
      {:error, message} -> {:error, "#{path}: #{message}"}
    end
  end

  # As `up --ssh-from` writes a block, so the module is given what `up` would accept.
  defp each_block_written(entries) do
    entries
    |> blocks()
    |> Enum.find_value(:ok, fn block ->
      case Server.ssh_cidr(block) do
        {:ok, ^block} -> nil
        {:ok, cidr} -> {:error, "#{block} is written as #{cidr} in an entry"}
        {:error, message} -> {:error, String.replace_prefix(message, "--ssh-from ", "")}
      end
    end)
  end

  defp unnamed_hold_one(entries) do
    case Enum.find(entries, &(is_nil(&1.name) and length(&1.blocks) > 1)) do
      nil ->
        :ok

      %{blocks: blocks} ->
        {:error,
         "an entry without a name holds #{Enum.join(blocks, ", ")}, and holds one block alone"}
    end
  end

  defp once(values, said) do
    case values -- Enum.uniq(values) do
      [] -> :ok
      [twice | _more] -> {:error, "#{twice} #{said}"}
    end
  end
end
