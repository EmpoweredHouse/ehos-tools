defmodule Ehosctl.PrivateFileTest do
  use Ehosctl.Case, async: true

  alias Ehosctl.PrivateFile

  @moduletag :tmp_dir

  # ehos-tools#1029: the sign-ins, the configuration and a data session's files are written
  # through `write/2`, and no `server down` reaches their directories.
  test "writes a file only the user reads, and removes what a write killed over an hour before left",
       %{tmp_dir: dir} do
    abandoned = Path.join(dir, ".sign-in.QUJDREVGR0hJ.tmp")
    File.mkdir_p!(abandoned)
    File.write!(Path.join(abandoned, "sign-in"), "an older token")
    File.touch!(abandoned, System.os_time(:second) - 2 * 3600)

    assert PrivateFile.write(Path.join(dir, "sign-in"), "the token") == :ok

    assert File.ls!(dir) == ["sign-in"]
    assert File.read!(Path.join(dir, "sign-in")) == "the token"
    assert Bitwise.band(File.stat!(Path.join(dir, "sign-in")).mode, 0o777) == 0o600
  end

  # EmpoweredHouse/ehos_contract#808: a key file of a recipient, which EHOS gives one time.
  test "makes a file only the user reads before its contents, then writes them", %{tmp_dir: dir} do
    file = Path.join(dir, "key.json")

    {:ok, created} = PrivateFile.create(file)
    assert File.read!(file) == ""
    assert Bitwise.band(File.stat!(file).mode, 0o777) == 0o600

    assert PrivateFile.fill(created, "the key") == :ok
    assert File.read!(file) == "the key"
    assert Bitwise.band(File.stat!(file).mode, 0o777) == 0o600
  end

  test "makes no file over one that is there, or through a link", %{tmp_dir: dir} do
    file = Path.join(dir, "key.json")
    File.write!(file, "mine")
    assert PrivateFile.create(file) == {:error, :eexist}
    assert File.read!(file) == "mine"

    link = Path.join(dir, "link.json")
    File.ln_s!(Path.join(dir, "elsewhere.json"), link)
    assert PrivateFile.create(link) == {:error, :eexist}
    assert File.ls!(dir) |> Enum.sort() == ["key.json", "link.json"]
  end

  test "writes nothing to what took the place of the file, and leaves it there", %{tmp_dir: dir} do
    file = Path.join(dir, "key.json")

    {:ok, created} = PrivateFile.create(file)
    File.rm!(file)
    File.write!(file, "another's")

    assert PrivateFile.fill(created, "the key") == {:error, :enoent}
    assert PrivateFile.discard(created) == :ok
    assert File.read!(file) == "another's"
  end

  test "removes the file it made when nothing came for it", %{tmp_dir: dir} do
    {:ok, created} = PrivateFile.create(Path.join(dir, "key.json"))
    assert PrivateFile.discard(created) == :ok
    assert File.ls!(dir) == []
  end
end
