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
end
