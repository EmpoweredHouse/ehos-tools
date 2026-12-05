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
  alias EhosPlatform.Server.Administrators

  @typedoc """
  One entry: a name or none, its blocks, and the time it changed: `nil` when it is not known, as
  for the entries `EhosPlatform.Server.entries/1` reads from the `ssh_from` of an installation from
  before T-48. Such entries are written with the time of the command that writes them.
  """
  @type entry :: %{
          name: String.t() | nil,
          blocks: [String.t(), ...],
          changed_at: DateTime.t() | nil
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
  @spec unnamed([String.t()], DateTime.t() | nil) :: [entry()]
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
  Gives the entry `name` the blocks `blocks`, as `EhosPlatform.Server.allow/1` does: it replaces
  the entry's blocks in its place, or adds the entry after the others. An entry whose blocks are
  the same keeps its time. A block that an entry without a name holds moves to `name`'s entry,
  which is how an owner names it; one that another named entry holds is refused.

  `name` is an installation administrator's, as `EhosPlatform.Server.Administrators.valid_name?/1`
  takes it, or another holder's of a range, such as `office-vpn`, by the same rule.
  """
  @spec put([entry()], String.t(), [String.t(), ...], DateTime.t()) ::
          {:ok, [entry()]} | {:error, String.t()}
  def put(entries, name, blocks, at) do
    with :ok <- check_name(name),
         :ok <- not_held(entries, name, blocks) do
      others =
        Enum.reject(entries, fn entry ->
          is_nil(entry.name) and hd(entry.blocks) in blocks
        end)

      {:ok, put_named(others, %{name: name, blocks: blocks, changed_at: at})}
    end
  end

  @doc """
  Removes the entry that `name_or_block` names, or the entry without a name that holds that
  block, as `allow --remove` does. A block that a named entry holds is refused, so is a selector
  no entry answers to, and so is the last entry, which would leave SSH admitted from nowhere.
  """
  @spec remove([entry()], String.t()) :: {:ok, [entry()]} | {:error, String.t()}
  def remove(entries, name_or_block) do
    block = block(name_or_block)

    case Enum.split_with(entries, &selected?(&1, name_or_block, block)) do
      {[], _entries} -> not_removed(entries, name_or_block, block)
      {_removed, []} -> {:error, last(name_or_block)}
      {_removed, kept} -> {:ok, kept}
    end
  end

  @doc """
  `:ok` when `block` is a block as `EhosPlatform.Server.ssh_cidr/1` writes one, so the module is
  given what `up --ssh-from` would take; else why not.

      iex> EhosPlatform.Server.SshEntries.check_block("192.0.2.0/24")
      :ok

      iex> EhosPlatform.Server.SshEntries.check_block("192.0.2.4")
      {:error, "192.0.2.4 is written as 192.0.2.4/32 in an entry"}
  """
  @spec check_block(String.t()) :: :ok | {:error, String.t()}
  def check_block(block) do
    case Server.ssh_cidr(block) do
      {:ok, ^block} -> :ok
      {:ok, cidr} -> {:error, "#{block} is written as #{cidr} in an entry"}
      {:error, message} -> {:error, String.replace_prefix(message, "--ssh-from ", "")}
    end
  end

  @doc """
  Each block of `entries` that shares an address with one of `removed`, as
  `{removed block, entry name or nil, block}`: SSH still admits those addresses once the removed
  blocks are gone. Blocks are as `EhosPlatform.Server.ssh_cidr/1` writes them.
  """
  @spec overlapping([String.t()], [entry()]) :: [{String.t(), String.t() | nil, String.t()}]
  def overlapping(removed, entries) do
    for gone <- removed,
        entry <- entries,
        block <- entry.blocks,
        overlap?(gone, block),
        do: {gone, entry.name, block}
  end

  # Two blocks share an address when the wider one holds the network address of the other.
  defp overlap?(one, other) do
    {address, bits} = parsed(one)
    {other_address, other_bits} = parsed(other)
    shift = 32 - min(bits, other_bits)
    Bitwise.bsr(address, shift) == Bitwise.bsr(other_address, shift)
  end

  defp parsed(block) do
    [address, bits] = String.split(block, "/")
    {:ok, {a, b, c, d}} = :inet.parse_ipv4strict_address(String.to_charlist(address))
    <<number::32>> = <<a, b, c, d>>
    {number, String.to_integer(bits)}
  end

  @doc """
  The module's `ssh_from`: the blocks of each entry, in the entries' order.
  """
  @spec blocks([entry()]) :: [String.t()]
  def blocks(entries), do: Enum.flat_map(entries, & &1.blocks)

  @doc """
  `:ok` when `name` may name an entry: an installation administrator's name, by
  `EhosPlatform.Server.Administrators.valid_name?/1`, or another holder's of a range by the same
  rule, such as `office-vpn`.
  """
  @spec check_name(term()) :: :ok | {:error, String.t()}
  def check_name(name) do
    if Administrators.valid_name?(name),
      do: :ok,
      else:
        {:error,
         "#{inspect(name)} cannot name an entry. A name has 1 to 31 lowercase letters, digits " <>
           "and hyphens, starts with a letter, and is not shared"}
  end

  defp not_held(entries, name, blocks) do
    case Enum.find_value(blocks, &holder(entries, name, &1)) do
      nil ->
        :ok

      {block, holder} ->
        {:error,
         "#{block} is in the entry #{holder}. Give #{holder} its other blocks, or remove it, first"}
    end
  end

  defp holder(entries, name, block) do
    Enum.find_value(entries, fn entry ->
      if entry.name not in [nil, name] and block in entry.blocks, do: {block, entry.name}
    end)
  end

  defp put_named(entries, entry) do
    case Enum.find_index(entries, &(&1.name == entry.name)) do
      nil -> entries ++ [entry]
      index -> List.update_at(entries, index, &same_or(&1, entry))
    end
  end

  defp same_or(before, entry) do
    if Enum.sort(before.blocks) == Enum.sort(entry.blocks), do: before, else: entry
  end

  # `192.0.2.4` selects the entry of `192.0.2.4/32`, as `--ssh-from` reads it.
  defp block(value) do
    case Server.ssh_cidr(value) do
      {:ok, block} -> block
      {:error, _not_a_block} -> nil
    end
  end

  defp selected?(%{name: nil, blocks: blocks}, _name, block), do: blocks == [block]
  defp selected?(%{name: name}, selector, _block), do: name == selector

  defp not_removed(entries, name_or_block, block) do
    case Enum.find(entries, &(block in &1.blocks)) do
      %{name: holder} ->
        {:error,
         "#{block} is in the entry #{holder}. Remove #{holder}, or give it its other blocks"}

      nil ->
        {:error, "No entry is named #{name_or_block} or holds it"}
    end
  end

  defp last(name_or_block),
    do:
      "#{name_or_block} is the last entry: without it, SSH would be admitted from nowhere. Add " <>
        "another first"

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
    list
    |> Enum.reduce_while({:ok, []}, fn item, {:ok, entries} ->
      case entry(item) do
        {:ok, entry} -> {:cont, {:ok, [entry | entries]}}
        :error -> {:halt, :error}
      end
    end)
    |> in_order()
  end

  defp shaped(_other), do: :error

  defp in_order({:ok, entries}), do: {:ok, Enum.reverse(entries)}
  defp in_order(:error), do: :error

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
    with :ok <- each_name_valid(entries),
         :ok <- each_block_written(entries),
         :ok <- unnamed_hold_one(entries),
         :ok <- once(blocks(entries), "is in more than one entry"),
         :ok <-
           once(for(%{name: name} <- entries, name != nil, do: name), "names more than one entry") do
      {:ok, entries}
    else
      {:error, message} -> {:error, "#{path}: #{message}"}
    end
  end

  # A copy or a handover carries the file, and a name is printed, and offered in a command.
  defp each_name_valid(entries) do
    Enum.find_value(entries, :ok, fn
      %{name: nil} -> nil
      %{name: name} -> with(:ok <- check_name(name), do: nil)
    end)
  end

  defp each_block_written(entries) do
    entries
    |> blocks()
    |> Enum.find_value(:ok, fn block ->
      case check_block(block) do
        :ok -> nil
        refused -> refused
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
