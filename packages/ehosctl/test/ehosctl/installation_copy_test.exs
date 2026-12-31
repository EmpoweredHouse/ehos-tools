defmodule Ehosctl.InstallationCopyTest do
  # The packed bytes themselves; what `export` and `import` do with them is
  # `Ehosctl.ServerExportTest`'s.
  use Ehosctl.Case, async: true

  alias Ehosctl.InstallationCopy

  @moduletag :tmp_dir

  @manifest %{"format" => 1, "installation" => "office"}

  setup %{tmp_dir: tmp_dir} do
    dir = Path.join(tmp_dir, "office")
    File.mkdir_p!(Path.join(dir, "release"))
    File.write!(Path.join(dir, "release/release.json"), "{}")
    File.write!(Path.join(dir, "terraform.tfstate"), "state")
    %{dir: dir}
  end

  test "a copy opens with its manifest and its files", %{dir: dir} do
    {:ok, packed} = InstallationCopy.pack(dir, "office", @manifest)

    assert InstallationCopy.unpack(packed) ==
             {:ok, @manifest, [{"release/release.json", "{}"}, {"terraform.tfstate", "state"}]}
  end

  # An `ehosctl` that has age write a file, 0.75.0 and earlier, reads it so, and `tar` does too.
  test "a copy is a tar.gz that an earlier ehosctl reads from a file", %{
    dir: dir,
    tmp_dir: tmp_dir
  } do
    {:ok, packed} = InstallationCopy.pack(dir, "office", @manifest)
    file = Path.join(tmp_dir, "copy.tgz")
    File.write!(file, packed)

    assert :erl_tar.extract(String.to_charlist(file), [:compressed, :memory]) ==
             {:ok,
              [
                {~c"ehos-export.json", JSON.encode!(@manifest)},
                {~c"office/release/release.json", "{}"},
                {~c"office/terraform.tfstate", "state"}
              ]}

    assert System.cmd("tar", ["-xzOf", file, "office/terraform.tfstate"]) == {"state", 0}
  end

  test "refuses a small file that inflates past the limit" do
    bomb = :zlib.gzip(:binary.copy(<<0>>, 128 * 1024 * 1024))
    assert byte_size(bomb) < 1024 * 1024

    assert InstallationCopy.unpack(bomb) == InstallationCopy.too_large()
  end

  test "refuses bytes that are no tar.gz, and one that ends too soon", %{dir: dir} do
    {:ok, packed} = InstallationCopy.pack(dir, "office", @manifest)

    for bytes <- ["", "not a copy", binary_part(packed, 0, byte_size(packed) - 9)] do
      assert InstallationCopy.unpack(bytes) ==
               {:error,
                "The file opened, but it is not a copy of an installation that `ehosctl server " <>
                  "export` or `ehosctl server recovery-kit` wrote."}
    end
  end

  # `:erl_tar` fills the holes of a sparse member in memory, and reads for ever one whose extended
  # header says that it is empty.
  @tag timeout: 10_000
  test "refuses a sparse member, before its holes are read" do
    # The size with the holes, where GNU tar's header has it: at byte 483, 218 after the magic.
    sparse = header("office/x", 0, "S", String.duplicate(<<0>>, 218) <> octal(1024 ** 3, 12))

    # `:erl_tar` reads a blank checksum as 0, and adds the bytes as signed numbers too.
    unsummed = blank_checksum(sparse)

    for tar <- [sparse, extended("size=0") <> sparse, extended("size=0") <> unsummed] do
      assert InstallationCopy.unpack(copy(tar)) ==
               {:error,
                "The copy holds a link or a special file. ehosctl reads regular files alone."}
    end
  end

  test "opens a copy written by hand, with an extended header" do
    member = extended("path=office/a long name") <> member("office/x", "state")
    assert InstallationCopy.unpack(copy(member)) == {:ok, @manifest, [{"a long name", "state"}]}
  end

  test "refuses an extended header or a manifest far larger than export writes" do
    long = String.duplicate("a", 100_000)
    assert_not_a_copy(copy(extended("path=" <> long)))
    assert_not_a_copy(packed(member("ehos-export.json", String.duplicate("[", 100_000))))
  end

  test "refuses many extended headers, and opens a copy with one before every file" do
    chained = String.duplicate(extended("comment=x"), 5_000) <> member("office/x", "")
    assert_not_a_copy(copy(chained))

    each =
      for n <- 1..999, into: "", do: extended("path=office/file #{n}") <> member("office/x", "")

    assert {:ok, @manifest, files} = InstallationCopy.unpack(copy(each))
    assert length(files) == 999
  end

  test "refuses a record that import decodes when it is far larger than a real one" do
    for name <- ["installation.json", "server.tfvars.json"] do
      nested = String.duplicate("[", 1024 * 1024 + 1)
      assert_not_a_copy(copy(member("office/" <> name, nested)))
    end
  end

  # An ehosctl that did not know the backups or the kits exported them with the folder.
  test "leaves out the backups and the kits of an earlier export, in any case of their letters" do
    backups = member("office/backups/a.age", "a backup") <> member("office/Backups/b.age", "")
    kits = member("office/recovery-kits/a.age", "a kit") <> member("office/Recovery-Kits/b", "")
    files = backups <> kits <> member("office/release/backups/x", "x") <> member("office/y", "y")

    assert InstallationCopy.unpack(copy(files)) ==
             {:ok, @manifest, [{"release/backups/x", "x"}, {"y", "y"}]}
  end

  # APFS opens `installation.json` for `in\u017Ftallation.json`, and HFS+ for one with a zero-width
  # joiner in it. A Linux directory that ignores case may do so for one with a soft hyphen.
  test "refuses a record in letters that a file system which ignores case reads as its own" do
    for name <- [
          "INSTALLATION.JSON",
          "in\u017Ftallation.json",
          "in\u017FTALLATION.json",
          "server.tfvar\u017F.json",
          "terraform.tf\uFB06ate",
          "install\u200Dation.json",
          "\uFEFFinstallation.json",
          "install\u00ADation.json"
        ] do
      assert InstallationCopy.unpack(copy(member("office/" <> name, "{}"))) ==
               {:error,
                "The copy holds a record of the installation spelled in other letters than " <>
                  "export writes it. ehosctl imports nothing from it."}
    end
  end

  test "refuses what export leaves out, in letters that a file system which ignores case reads as its own" do
    for name <- ["\u212Aubeconfig", "kubecon\uFB01g", "kube\u200Cconfig", "tunne\u200Dl.json"] do
      assert InstallationCopy.unpack(copy(member("office/" <> name, "x"))) ==
               {:error,
                "The copy holds a kubeconfig, a file of the tunnel or of OpenTofu, which " <>
                  "`ehosctl server export` leaves out. ehosctl imports nothing from it."}
    end
  end

  test "leaves out backups and kits in letters that macOS's file systems read as their own" do
    files =
      member("office/backup\u017F/a.age", "") <>
        member("office/recovery-\u212Ait\u017F/a.age", "") <>
        member("office/back\u200Dups/a.age", "") <> member("office/y", "y")

    assert InstallationCopy.unpack(copy(files)) == {:ok, @manifest, [{"y", "y"}]}
  end

  test "packs and opens a file of the user's own whose name is not ASCII", %{dir: dir} do
    for name <- [
          "Stra\u00DFe.md",
          "za\u017C\u00F3\u0142\u0107.txt",
          "\u{1F469}\u200D\u{1F4BB}.md"
        ],
        do: File.write!(Path.join(dir, name), name)

    {:ok, packed} = InstallationCopy.pack(dir, "office", @manifest)
    assert {:ok, @manifest, files} = InstallationCopy.unpack(packed)

    # In one normal form, since a file system may give a name back in another.
    assert Enum.sort(for {path, contents} <- files, do: {String.normalize(path, :nfc), contents}) ==
             Enum.sort([
               {"Stra\u00DFe.md", "Stra\u00DFe.md"},
               {"za\u017C\u00F3\u0142\u0107.txt", "za\u017C\u00F3\u0142\u0107.txt"},
               {"\u{1F469}\u200D\u{1F4BB}.md", "\u{1F469}\u200D\u{1F4BB}.md"},
               {"terraform.tfstate", "state"},
               {"release/release.json", "{}"}
             ])
  end

  test "refuses an earlier export whose backups pass a limit" do
    large = member("office/backups/a.age", :binary.copy(<<0>>, 64 * 1024 * 1024))
    assert InstallationCopy.unpack(copy(large)) == InstallationCopy.too_large()

    many = for n <- 1..1_000, into: "", do: member("office/backups/#{n}.age", "")
    assert InstallationCopy.unpack(copy(many)) == too_many()
  end

  test "packs a directory without its recovery kits", %{dir: dir} do
    File.mkdir_p!(Path.join(dir, "recovery-kits"))
    File.write!(Path.join(dir, "recovery-kits/ehos-office-recovery-kit-2026-12-28.age"), "kit")
    {:ok, packed} = InstallationCopy.pack(dir, "office", @manifest)

    # The archive itself, since `unpack/1` drops the kits too.
    assert :erl_tar.table({:binary, :zlib.gunzip(packed)}) ==
             {:ok,
              [
                ~c"ehos-export.json",
                ~c"office/release/release.json",
                ~c"office/terraform.tfstate"
              ]}
  end

  test "packs a directory whose backups pass the limits, without them", %{dir: dir} do
    File.mkdir_p!(Path.join(dir, "backups"))
    hollow_file(Path.join(dir, "backups/large.age"), 65 * 1024 * 1024)
    for n <- 1..1_000, do: File.write!(Path.join(dir, "backups/#{n}.age"), "")
    {:ok, packed} = InstallationCopy.pack(dir, "office", @manifest)

    assert InstallationCopy.unpack(packed) ==
             {:ok, @manifest, [{"release/release.json", "{}"}, {"terraform.tfstate", "state"}]}
  end

  # `ehosctl server backup` writes to a `Backups` that is there, where the file system ignores case.
  test "packs a directory without its backups and kits, in any letters that name them", %{
    dir: dir
  } do
    File.mkdir_p!(Path.join(dir, "Backups"))
    File.write!(Path.join(dir, "Backups/a.age"), "a backup")
    File.mkdir_p!(Path.join(dir, "recovery-\u212Ait\u017F"))
    File.write!(Path.join(dir, "recovery-\u212Ait\u017F/a.age"), "a kit")
    {:ok, packed} = InstallationCopy.pack(dir, "office", @manifest)

    assert {:ok, files} = :erl_tar.table({:binary, :zlib.gunzip(packed)})

    assert files == [
             ~c"ehos-export.json",
             ~c"office/release/release.json",
             ~c"office/terraform.tfstate"
           ]
  end

  # A block of a file's contents can look like a header, as in a file that is a tar itself.
  test "opens a copy with a file that is a tar with what a copy may not hold", %{dir: dir} do
    sparse = header("x", 0, "S", String.duplicate(<<0>>, 218) <> octal(1024 ** 3, 12))
    large = member("PaxHeader", String.duplicate("a", 100_000), "x")
    many = String.duplicate(extended("comment=x"), 5_000)
    tar = sparse <> large <> many
    File.write!(Path.join(dir, "release/nested.tar"), tar)
    {:ok, packed} = InstallationCopy.pack(dir, "office", @manifest)

    assert InstallationCopy.unpack(packed) ==
             {:ok, @manifest,
              [
                {"release/nested.tar", tar},
                {"release/release.json", "{}"},
                {"terraform.tfstate", "state"}
              ]}
  end

  # What follows a member is found by the size in its own header, and a directory has no contents.
  test "refuses a sparse member behind a header that says another size" do
    sparse = header("office/x", 0, "S", String.duplicate(<<0>>, 218) <> octal(1024 ** 3, 12))

    for before <- [
          extended("size=1024") <> header("office/y", 0, "0", ""),
          header("office/y", 1024, "5", ""),
          header("office/y", 1024, "2", "")
        ] do
      assert InstallationCopy.unpack(copy(before <> sparse)) ==
               {:error,
                "The copy holds a link or a special file. ehosctl reads regular files alone."}
    end
  end

  test "packs a directory at the limit of files, and refuses one over it", %{dir: dir} do
    for n <- 1..997, do: File.write!(Path.join(dir, "release/#{n}"), "")
    {:ok, packed} = InstallationCopy.pack(dir, "office", @manifest)
    assert {:ok, @manifest, files} = InstallationCopy.unpack(packed)
    assert length(files) == 999

    File.write!(Path.join(dir, "release/998"), "")
    assert InstallationCopy.pack(dir, "office", @manifest) == over(dir, "999 files")
  end

  test "packs a directory of the limit of size, and refuses one over it", %{dir: dir} do
    # The setup's files and the manifest count too.
    rest = 64 * 1024 * 1024 - byte_size("{}" <> "state" <> JSON.encode!(@manifest))
    hollow_file(Path.join(dir, "release/backup.bin"), rest)
    assert {:ok, _packed} = InstallationCopy.pack(dir, "office", @manifest)

    hollow_file(Path.join(dir, "release/backup.bin"), rest + 1)
    assert InstallationCopy.pack(dir, "office", @manifest) == over(dir, "64 MiB")
  end

  test "packs a record of the limit that import has, and refuses one over it", %{dir: dir} do
    record = Path.join(dir, "installation.json")
    hollow_file(record, 1024 * 1024)
    assert {:ok, _packed} = InstallationCopy.pack(dir, "office", @manifest)

    hollow_file(record, 1024 * 1024 + 1)

    assert InstallationCopy.pack(dir, "office", @manifest) ==
             {:error,
              "#{record} is more than 1 MiB, and ehosctl server import refuses such a record."}
  end

  test "refuses to pack what import refuses for another reason", %{dir: dir} do
    long = Map.put(@manifest, "exported_by", String.duplicate("a", 70_000))
    {:error, message} = InstallationCopy.pack(dir, "office", long)

    assert message =~
             "ehosctl server import would refuse the copy: The file opened, but it is not"

    File.write!(Path.join(dir, "Kubeconfig"), "")
    {:error, message} = InstallationCopy.pack(dir, "office", @manifest)
    assert message =~ "ehosctl server import would refuse the copy: The copy holds a kubeconfig"
  end

  test "names a file that it cannot read", %{dir: dir} do
    file = Path.join(dir, "release/root.json")
    File.write!(file, "{}")
    File.chmod!(file, 0)

    assert InstallationCopy.pack(dir, "office", @manifest) ==
             {:error, "ehosctl cannot read #{file}: permission denied."}
  end

  # A process appends while the copies are made, so some of them meet a file that changed.
  test "packs a file that grows as it was, or says that it changed", %{dir: dir} do
    file = Path.join(dir, "release/log")
    writer = spawn_link(fn -> appended(File.open!(file, [:append, :raw])) end)

    for _copy <- 1..50 do
      case InstallationCopy.pack(dir, "office", @manifest) do
        {:ok, packed} -> assert {:ok, @manifest, _files} = InstallationCopy.unpack(packed)
        refused -> assert refused == {:error, "#{file} changed while ehosctl read it. Try again."}
      end
    end

    Process.unlink(writer)
    Process.exit(writer, :kill)
  end

  test "refuses one file more than the limit, which the manifest counts to" do
    files = fn count -> for n <- 1..count, into: "", do: header("office/#{n}", 0, "0", "") end
    assert {:ok, @manifest, _files} = InstallationCopy.unpack(copy(files.(999)))
    assert InstallationCopy.unpack(copy(files.(1_000))) == too_many()
  end

  test "refuses many members before their names take memory" do
    many = String.duplicate(header(String.duplicate("a", 100), 0, "0", ""), 50_000)
    packed = copy(many)

    refused =
      Task.async(fn ->
        # In words of 8 bytes: 32 MB. The names in a table of the members take 80 MB.
        Process.flag(:max_heap_size, %{size: 4_000_000, kill: true, error_logger: false})
        InstallationCopy.unpack(packed)
      end)

    assert Task.await(refused) == too_many()
  end

  test "refuses a header with a value that is no number" do
    assert_not_a_copy(copy(extended("size=zz") <> member("office/x", "")))
  end

  # `secret-tool` takes the passphrase from its environment, which holds no NUL.
  test "refuses a state passphrase with a NUL, and opens one with another control character" do
    copy = fn passphrase ->
      manifest = JSON.encode!(Map.put(@manifest, "state_passphrase", passphrase))
      packed(member("ehos-export.json", manifest) <> member("office/terraform.tfstate", "state"))
    end

    assert InstallationCopy.unpack(copy.("a pass\0phrase")) ==
             {:error,
              "The state passphrase in the copy holds a NUL character, which no state " <>
                "passphrase can have. ehosctl reads none of the copy."}

    assert {:ok, %{"state_passphrase" => "a\tpassphrase\n"}, _entries} =
             InstallationCopy.unpack(copy.("a\tpassphrase\n"))
  end

  test "names the format of a later ehosctl, and not a number that no format has" do
    later = ~s({"format":3,"installation":"office"})
    {:error, message} = InstallationCopy.unpack(packed(member("ehos-export.json", later)))
    assert message =~ "The copy is of format 3, which a later ehosctl wrote."

    absurd = ~s({"format":#{String.duplicate("9", 50_000)},"installation":"office"})
    assert_not_a_copy(packed(member("ehos-export.json", absurd)))
  end

  describe "a recovery kit" do
    test "opens with the exact bytes of its keys, and its manifest has none of them", %{dir: dir} do
      keys = kit_keys()
      {:ok, packed} = InstallationCopy.pack_kit(dir, "office", kit_manifest(), keys)

      assert {:ok, manifest, entries, ^keys} = InstallationCopy.unpack_kit(packed)
      assert InstallationCopy.kit?(manifest)
      assert InstallationCopy.unpack(packed) == {:ok, manifest, entries}

      assert manifest["keys"] == [
               %{"name" => "openbao-current", "id" => "ehos-1"},
               %{"name" => "second-factor", "id" => nil}
             ]
    end

    test "leaves out the backups and the earlier kits of the installation", %{dir: dir} do
      File.mkdir_p!(Path.join(dir, "backups"))
      File.write!(Path.join(dir, "backups/a.age"), "a backup")
      File.mkdir_p!(Path.join(dir, "recovery-kits"))
      File.write!(Path.join(dir, "recovery-kits/an-earlier-kit.age"), "a kit")
      {:ok, packed} = InstallationCopy.pack_kit(dir, "office", kit_manifest(), kit_keys())

      assert {:ok, files} = :erl_tar.table({:binary, :zlib.gunzip(packed)})
      assert Enum.filter(files, &(to_string(&1) =~ ~r/backups|recovery-kits/)) == []
    end

    test "is not what export writes", %{dir: dir} do
      {:ok, packed} = InstallationCopy.pack(dir, "office", kit_manifest())

      assert InstallationCopy.unpack_kit(packed) ==
               {:error,
                "The file holds a copy of an installation without its keys, as `ehosctl server " <>
                  "export` writes it. It is not a recovery kit."}
    end

    test "is not packed without a key that each installation has", %{dir: dir} do
      for missing <- 0..1 do
        keys = List.delete_at(kit_keys(), missing)

        assert InstallationCopy.pack_kit(dir, "office", kit_manifest(), keys) ==
                 {:error, "ehosctl server import would refuse the copy: " <> wrong_keys()}
      end
    end

    test "is refused when its keys are not the ones of its manifest" do
      current = %{"name" => "openbao-current", "id" => "ehos-1"}
      factors = %{"name" => "second-factor", "id" => nil}
      other = %{"name" => "another", "id" => nil}

      both = [
        member("ehos-keys.d/openbao-current", "k"),
        member("ehos-keys.d/second-factor", "f")
      ]

      for {listed, members} <- [
            {[], both},
            {"no list", both},
            {[current], both},
            {[current, factors], tl(both)},
            {[current, factors], both ++ [member("ehos-keys.d/another", "x")]},
            {[current, factors, other], both ++ [member("ehos-keys.d/another", "x")]},
            {[current, factors, factors], both ++ [member("ehos-keys.d/second-factor", "g")]},
            {[current, factors], [hd(both), member("ehos-keys.d/second-factor", "")]},
            {[current, factors],
             [hd(both), member("ehos-keys.d/second-factor", String.duplicate("k", 4097))]},
            {[%{current | "id" => "a\e[2J"}, factors], both},
            {[%{"name" => "openbao-current"}, factors], both}
          ] do
        manifest = JSON.encode!(%{"format" => 2, "installation" => "office", "keys" => listed})
        packed = packed(Enum.join([member("ehos-export.json", manifest) | members]))

        assert InstallationCopy.unpack(packed) == {:error, wrong_keys()}
        assert InstallationCopy.unpack_kit(packed) == {:error, wrong_keys()}
      end
    end

    test "a copy of the first format holds no keys" do
      manifest = JSON.encode!(%{"format" => 1, "installation" => "office"})

      packed =
        packed(member("ehos-export.json", manifest) <> member("ehos-keys.d/second-factor", "f"))

      assert {:error, "The copy holds a file outside the directory of the installation" <> _rest} =
               InstallationCopy.unpack(packed)
    end
  end

  defp kit_manifest, do: %{"installation" => "office", "state_passphrase" => "a passphrase"}

  defp kit_keys,
    do: [
      %EhosPlatform.RecoveryKey{name: "openbao-current", id: "ehos-1", bytes: <<0, 255, 10>>},
      %EhosPlatform.RecoveryKey{name: "second-factor", id: nil, bytes: "a2V5"}
    ]

  defp wrong_keys,
    do: "The keys in the file are not the ones that its manifest names. ehosctl reads none of it."

  defp over(dir, limit),
    do:
      {:error,
       "#{dir} holds more than #{limit}, and ehosctl server import refuses such a copy. Move " <>
         "what does not belong to the installation out of the directory."}

  defp too_many,
    do:
      {:error,
       "The copy holds more than 1000 files, more than an installation's folder. ehosctl reads " <>
         "none of it."}

  defp appended(file) do
    :ok = :file.write(file, "a line\n")
    appended(file)
  end

  # A file of `size` bytes that takes no room on the disk.
  defp hollow_file(path, size) do
    {:ok, file} = :file.open(path, [:write, :raw])
    {:ok, ^size} = :file.position(file, size)
    :ok = :file.truncate(file)
    :ok = :file.close(file)
  end

  defp assert_not_a_copy(packed) do
    assert InstallationCopy.unpack(packed) ==
             {:error,
              "The file opened, but it is not a copy of an installation that `ehosctl server " <>
                "export` or `ehosctl server recovery-kit` wrote."}
  end

  # The manifest and `members`, as someone who writes a tar by hand would pack them.
  defp copy(members),
    do: packed(member("ehos-export.json", JSON.encode!(@manifest)) <> members)

  # A tar ends with two empty blocks.
  defp packed(members), do: :zlib.gzip(members <> :binary.copy(<<0>>, 1024))

  defp member(name, contents, type \\ "0"),
    do: header(name, byte_size(contents), type, "") <> padded(contents, 512)

  # An extended header with one record, which starts with its own length.
  defp extended(record) do
    size = byte_size(record) + 2
    digits = Enum.find(1..9, &(String.length("#{size + &1}") == &1))
    member("PaxHeader", "#{size + digits} #{record}\n", "x")
  end

  defp header(name, size, type, extra) do
    before = padded(name, 100) <> octal(0o600, 8) <> octal(0, 8) <> octal(0, 8)
    before = before <> octal(size, 12) <> octal(0, 12)
    rest = type <> padded("", 100) <> magic(type) <> extra
    rest = rest <> :binary.copy(<<0>>, 356 - byte_size(rest))
    sum = (before <> "        " <> rest) |> :binary.bin_to_list() |> Enum.sum()
    before <> String.pad_leading(Integer.to_string(sum, 8), 6, "0") <> <<0, ?\s>> <> rest
  end

  # `header` with an empty checksum, and a signed sum of 0: bytes that count as negative, after the
  # zero byte that ends the name of a link, where nothing reads them.
  defp blank_checksum(header) do
    <<before::binary-size(148), _sum::binary-size(8), type, _link::binary-size(100),
      rest::binary>> = header

    sum = Enum.sum(:binary.bin_to_list(before <> "        " <> <<type>> <> rest))
    negative = :binary.copy(<<128>>, div(sum, 128)) <> <<256 - rem(sum, 128)>>
    before <> <<0::64, type>> <> padded(<<0>> <> negative, 100) <> rest
  end

  # A sparse member is GNU tar's own.
  defp magic("S"), do: "ustar  " <> <<0>>
  defp magic(_type), do: "ustar" <> <<0>> <> "00"

  # In whole parts of `size`, at least one for a header's field.
  defp padded("", 512), do: ""

  defp padded(value, size),
    do: value <> :binary.copy(<<0>>, Integer.mod(-byte_size(value), size) + empty(value, size))

  defp empty("", size), do: size
  defp empty(_value, _size), do: 0

  defp octal(value, size),
    do: String.pad_leading(Integer.to_string(value, 8), size - 1, "0") <> <<0>>
end
