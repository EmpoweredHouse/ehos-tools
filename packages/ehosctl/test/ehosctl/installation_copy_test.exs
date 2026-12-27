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
                "The file opened, but it is not a copy of an installation that ehosctl server " <>
                  "export wrote."}
    end
  end

  # `:erl_tar` fills the holes of a sparse member in memory, and reads for ever one whose extended
  # header says that it is empty.
  @tag timeout: 10_000
  test "refuses a sparse member, before its holes are read" do
    sparse = header("office/x", 0, "S", String.duplicate(<<0>>, 226) <> octal(1024 ** 3, 12))

    for tar <- [sparse, extended("size=0") <> sparse] do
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

  test "refuses a header with a value that is no number" do
    assert_not_a_copy(copy(extended("size=zz") <> member("office/x", "")))
  end

  test "names the format of a later ehosctl, and not a number that no format has" do
    later = ~s({"format":2,"installation":"office"})
    {:error, message} = InstallationCopy.unpack(packed(member("ehos-export.json", later)))
    assert message =~ "The copy is of format 2, which a later ehosctl wrote."

    absurd = ~s({"format":#{String.duplicate("9", 50_000)},"installation":"office"})
    assert_not_a_copy(packed(member("ehos-export.json", absurd)))
  end

  defp assert_not_a_copy(packed) do
    assert InstallationCopy.unpack(packed) ==
             {:error,
              "The file opened, but it is not a copy of an installation that ehosctl server " <>
                "export wrote."}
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
