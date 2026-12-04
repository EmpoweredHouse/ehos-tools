defmodule EhosPlatform.Server.SshEntriesTest do
  use ExUnit.Case, async: true

  alias EhosPlatform.Server.SshEntries

  doctest SshEntries

  @moduletag :tmp_dir

  @before ~U[2026-11-19 12:00:00Z]
  @now ~U[2026-12-04 09:30:00Z]

  @ana %{name: "ana", blocks: ["198.51.100.4/32", "203.0.113.9/32"], changed_at: @before}
  @office %{name: "office-vpn", blocks: ["192.0.2.0/24"], changed_at: @before}
  @unnamed %{name: nil, blocks: ["198.51.100.77/32"], changed_at: @before}

  describe "write/2 and read/1" do
    test "keep the entries, their names, blocks and times, readable by their owner alone", %{
      tmp_dir: dir
    } do
      assert SshEntries.write(dir, [@ana, @office, @unnamed]) == :ok
      assert SshEntries.read(dir) == {:ok, [@ana, @office, @unnamed]}
      assert File.stat!(SshEntries.path(dir)).mode |> Bitwise.band(0o777) == 0o600

      assert dir |> SshEntries.path() |> File.read!() |> Jason.decode!() == %{
               "entries" => [
                 %{
                   "name" => "ana",
                   "blocks" => ["198.51.100.4/32", "203.0.113.9/32"],
                   "changed_at" => "2026-11-19T12:00:00Z"
                 },
                 %{
                   "name" => "office-vpn",
                   "blocks" => ["192.0.2.0/24"],
                   "changed_at" => "2026-11-19T12:00:00Z"
                 },
                 %{"blocks" => ["198.51.100.77/32"], "changed_at" => "2026-11-19T12:00:00Z"}
               ]
             }
    end

    test "read/1 says there is no file", %{tmp_dir: dir} do
      assert SshEntries.read(dir) == :none
    end

    test "read/1 refuses a file that is not a list of entries, and names it", %{tmp_dir: dir} do
      path = SshEntries.path(dir)

      for contents <- [
            "not json",
            ~s([]),
            ~s({"entries": {}}),
            ~s({"entries": [{"name": "ana", "blocks": [], "changed_at": "2026-11-19T12:00:00Z"}]}),
            ~s({"entries": [{"name": "", "blocks": ["192.0.2.0/24"], "changed_at": "2026-11-19T12:00:00Z"}]}),
            ~s({"entries": [{"name": "ana", "blocks": ["192.0.2.0/24"], "changed_at": "yesterday"}]}),
            ~s({"entries": [{"name": "ana", "blocks": ["192.0.2.0/24"]}]}),
            ~s({"entries": [{"name": "ana", "blocks": [24], "changed_at": "2026-11-19T12:00:00Z"}]})
          ] do
        File.write!(path, contents)

        assert SshEntries.read(dir) ==
                 {:error,
                  "#{path} is not a list of SSH entries, each with a name or none, one or more " <>
                    "blocks, and the time it changed"},
               contents
      end
    end

    test "read/1 refuses a block that `up` would refuse", %{tmp_dir: dir} do
      write_json(dir, [%{"name" => "ana", "blocks" => ["0.0.0.0/0"]}])

      assert {:error, message} = SshEntries.read(dir)
      assert message =~ "#{SshEntries.path(dir)}: 0.0.0.0/0 "
    end

    test "read/1 refuses a name that put/4 would refuse, as one with a control character", %{
      tmp_dir: dir
    } do
      write_json(dir, [%{"name" => "ana\e[2J", "blocks" => ["192.0.2.0/24"]}])

      assert SshEntries.read(dir) ==
               {:error,
                "#{SshEntries.path(dir)}: \"ana\\e[2J\" cannot name an entry. A name has 1 to " <>
                  "31 lowercase letters, digits and hyphens, starts with a letter, and is not shared"}
    end

    test "read/1 refuses an entry without a name that holds more than one block", %{tmp_dir: dir} do
      write_json(dir, [%{"blocks" => ["192.0.2.0/24", "198.51.100.4/32"]}])

      assert SshEntries.read(dir) ==
               {:error,
                "#{SshEntries.path(dir)}: an entry without a name holds 192.0.2.0/24, " <>
                  "198.51.100.4/32, and holds one block alone"}
    end

    test "read/1 refuses a block that two entries hold, and a name given twice", %{tmp_dir: dir} do
      write_json(dir, [
        %{"name" => "ana", "blocks" => ["192.0.2.0/24"]},
        %{"blocks" => ["192.0.2.0/24"]}
      ])

      assert SshEntries.read(dir) ==
               {:error, "#{SshEntries.path(dir)}: 192.0.2.0/24 is in more than one entry"}

      write_json(dir, [
        %{"name" => "ana", "blocks" => ["192.0.2.0/24"]},
        %{"name" => "ana", "blocks" => ["198.51.100.4/32"]}
      ])

      assert SshEntries.read(dir) ==
               {:error, "#{SshEntries.path(dir)}: ana names more than one entry"}
    end
  end

  describe "first/3" do
    test "names one entry with every block" do
      assert SshEntries.first("ana", ["198.51.100.4/32", "203.0.113.9/32"], @now) == [
               %{name: "ana", blocks: ["198.51.100.4/32", "203.0.113.9/32"], changed_at: @now}
             ]
    end

    test "without a name, makes an entry without a name of each block" do
      assert SshEntries.first(nil, ["198.51.100.4/32", "203.0.113.9/32"], @now) ==
               SshEntries.unnamed(["198.51.100.4/32", "203.0.113.9/32"], @now)
    end
  end

  test "unnamed/2 makes an entry without a name of each block, as an old ssh_from turns into" do
    assert SshEntries.unnamed(["198.51.100.4/32", "192.0.2.0/24"], @now) == [
             %{name: nil, blocks: ["198.51.100.4/32"], changed_at: @now},
             %{name: nil, blocks: ["192.0.2.0/24"], changed_at: @now}
           ]
  end

  describe "replace_unnamed/3" do
    test "replaces the entries without a name and keeps the named ones" do
      assert SshEntries.replace_unnamed([@ana, @unnamed, @office], ["192.0.2.128/25"], @now) == [
               @ana,
               @office,
               %{name: nil, blocks: ["192.0.2.128/25"], changed_at: @now}
             ]
    end

    test "keeps the time of a block it gives again" do
      assert SshEntries.replace_unnamed([@unnamed], ["198.51.100.77/32", "192.0.2.0/24"], @now) ==
               [@unnamed, %{name: nil, blocks: ["192.0.2.0/24"], changed_at: @now}]
    end

    test "leaves a block a named entry holds in that entry" do
      assert SshEntries.replace_unnamed([@ana, @unnamed], ["198.51.100.4/32"], @now) == [@ana]
    end
  end

  describe "put/4" do
    test "adds an entry of a new name after the others" do
      assert SshEntries.put([@ana], "bob", ["203.0.113.40/32"], @now) ==
               {:ok, [@ana, %{name: "bob", blocks: ["203.0.113.40/32"], changed_at: @now}]}
    end

    test "replaces the blocks of the entry of that name, in its place" do
      assert SshEntries.put([@ana, @office], "ana", ["203.0.113.40/32"], @now) ==
               {:ok, [%{name: "ana", blocks: ["203.0.113.40/32"], changed_at: @now}, @office]}
    end

    test "keeps the time of an entry whose blocks it gives again" do
      assert SshEntries.put([@ana], "ana", Enum.reverse(@ana.blocks), @now) == {:ok, [@ana]}
    end

    test "takes a block from the entry without a name that holds it" do
      assert SshEntries.put([@unnamed, @office], "ana", ["198.51.100.77/32"], @now) ==
               {:ok, [@office, %{name: "ana", blocks: ["198.51.100.77/32"], changed_at: @now}]}
    end

    test "refuses a block another named entry holds, and a name that cannot name an entry" do
      assert SshEntries.put([@ana, @office], "bob", ["192.0.2.0/24"], @now) ==
               {:error,
                "192.0.2.0/24 is in the entry office-vpn. Give office-vpn its other blocks, or " <>
                  "remove it, first"}

      for name <- ["Ana", "shared", "", "1ana"] do
        assert SshEntries.put([], name, ["192.0.2.0/24"], @now) ==
                 {:error,
                  "#{inspect(name)} cannot name an entry. A name has 1 to 31 lowercase " <>
                    "letters, digits and hyphens, starts with a letter, and is not shared"}
      end
    end
  end

  describe "remove/2" do
    test "removes the entry of a name, and the entry without a name of a block" do
      assert SshEntries.remove([@ana, @office, @unnamed], "office-vpn") ==
               {:ok, [@ana, @unnamed]}

      assert SshEntries.remove([@ana, @unnamed], "198.51.100.77") == {:ok, [@ana]}
    end

    test "refuses a block a named entry holds, and what no entry holds" do
      assert SshEntries.remove([@ana, @office], "192.0.2.0/24") ==
               {:error,
                "192.0.2.0/24 is in the entry office-vpn. Remove office-vpn, or give it its " <>
                  "other blocks"}

      assert SshEntries.remove([@ana, @office], "bob") ==
               {:error, "No entry is named bob or holds it"}
    end

    test "refuses to remove the last entry, which would admit SSH from nowhere" do
      assert SshEntries.remove([@office], "office-vpn") ==
               {:error,
                "office-vpn is the last entry: without it, SSH would be admitted from nowhere. " <>
                  "Add another first"}
    end
  end

  test "overlapping/2 names each kept block that holds addresses of a removed one" do
    wide = %{name: "office-vpn", blocks: ["198.51.100.0/24"], changed_at: @before}

    assert SshEntries.overlapping(["198.51.100.77/32", "192.0.2.0/24"], [@ana, wide]) == [
             {"198.51.100.77/32", "office-vpn", "198.51.100.0/24"}
           ]

    assert SshEntries.overlapping(["198.51.100.0/24"], [@ana, @office]) == [
             {"198.51.100.0/24", "ana", "198.51.100.4/32"}
           ]

    assert SshEntries.overlapping(["192.0.2.0/25"], [@ana, @unnamed]) == []
  end

  test "blocks/1 is the module's ssh_from: each entry's blocks, in order" do
    assert SshEntries.blocks([@ana, @office, @unnamed]) == [
             "198.51.100.4/32",
             "203.0.113.9/32",
             "192.0.2.0/24",
             "198.51.100.77/32"
           ]

    assert SshEntries.blocks([]) == []
  end

  defp write_json(dir, entries) do
    entries = Enum.map(entries, &Map.put(&1, "changed_at", "2026-11-19T12:00:00Z"))
    File.write!(SshEntries.path(dir), Jason.encode!(%{"entries" => entries}))
  end
end
