defmodule EhosPlatform.PrivateFileTest do
  use ExUnit.Case, async: true

  alias EhosPlatform.PrivateFile

  @moduletag :tmp_dir

  test "writes a file only its owner reads, and leaves nothing beside it", %{tmp_dir: dir} do
    file = Path.join(dir, "kubeconfig")

    assert PrivateFile.write(file, ["the ", "credential"]) == :ok

    assert File.read!(file) == "the credential"
    assert mode(file) == 0o600
    assert File.ls!(dir) == ["kubeconfig"]
  end

  test "replaces a file others read, so whoever opened it keeps the contents before",
       %{tmp_dir: dir} do
    file = Path.join(dir, "kubeconfig")
    File.write!(file, "before")
    File.chmod!(file, 0o644)
    {:ok, reader} = File.open(file, [:read, :binary])

    assert PrivateFile.write(file, "the credential") == :ok

    assert IO.binread(reader, :eof) == "before"
    assert File.read!(file) == "the credential"
    assert mode(file) == 0o600
  end

  test "replaces a link rather than writing where it leads", %{tmp_dir: dir} do
    elsewhere = Path.join(dir, "elsewhere")
    File.write!(elsewhere, "untouched")
    file = Path.join(dir, "kubeconfig")
    File.ln_s!(elsewhere, file)

    assert PrivateFile.write(file, "the credential") == :ok

    assert File.read!(elsewhere) == "untouched"
    assert File.read!(file) == "the credential"
    assert File.lstat!(file).type == :regular
  end

  test "leaves the file before, and nothing beside it, when it cannot be renamed",
       %{tmp_dir: dir} do
    # A directory with something in it cannot be renamed over.
    file = Path.join(dir, "kubeconfig")
    File.mkdir_p!(Path.join(file, "in it"))

    assert {:error, reason} = PrivateFile.write(file, "the credential")
    assert reason in [:eexist, :eisdir, :enotempty]

    assert File.ls!(dir) == ["kubeconfig"]
    assert File.ls!(file) == ["in it"]
  end

  test "says why when the directory is not there", %{tmp_dir: dir} do
    assert PrivateFile.write(Path.join([dir, "gone", "kubeconfig"]), "x") == {:error, :enoent}
  end

  # EmpoweredHouse/ehos_contract#808: a file made before the secret it is for, which is given once.
  describe "create/1" do
    # Whatever the umask of who runs the tests.
    setup %{tmp_dir: dir}, do: File.chmod!(dir, 0o755)

    test "makes an empty file only its owner reads, which fill/2 then writes", %{tmp_dir: dir} do
      file = Path.join(dir, "key.json")

      {:ok, created} = PrivateFile.create(file)
      assert {File.read!(file), mode(file), File.ls!(dir)} == {"", 0o600, ["key.json"]}

      assert PrivateFile.fill(created, ["the ", "key"]) == :ok
      assert {File.read!(file), mode(file), File.ls!(dir)} == {"the key", 0o600, ["key.json"]}
    end

    # Whoever opened the file before its mode was set would read the secret through it later.
    test "has the file at its path never while others could open it", %{tmp_dir: dir} do
      files = for n <- 1..200, do: Path.join(dir, "key-#{n}")
      watcher = Task.async(fn -> Enum.map(files, &first_mode/1) end)
      for file <- files, do: {:ok, _created} = PrivateFile.create(file)

      assert watcher |> Task.await(:infinity) |> Enum.uniq() == [0o600]
    end

    test "makes nothing over what has the name, a link that leads nowhere included",
         %{tmp_dir: dir} do
      file = Path.join(dir, "key.json")
      File.write!(file, "mine")
      link = Path.join(dir, "link.json")
      File.ln_s!(Path.join(dir, "nowhere"), link)

      assert PrivateFile.create(file) == {:error, :eexist}
      assert PrivateFile.create(link) == {:error, :eexist}
      assert File.read!(file) == "mine"
      assert dir |> File.ls!() |> Enum.sort() == ["key.json", "link.json"]
    end

    # They could put a directory of their own in the place of the new one between two steps, and
    # open the file in it first.
    test "makes nothing where others can rename what is in the directory", %{tmp_dir: dir} do
      # The last is sticky, but not root's: its owner can rename what is in it. The program sets it,
      # since Erlang leaves the sticky bit out.
      for mode <- ~w(775 757 777 1777) do
        {"", 0} = System.cmd("chmod", [mode, dir])
        assert Integer.to_string(Bitwise.band(File.stat!(dir).mode, 0o7777), 8) == mode
        assert {mode, PrivateFile.create(Path.join(dir, "key.json"))} == {mode, {:error, :shared}}
        assert File.ls!(dir) == []
      end
    end

    # The name can be gone as the file is opened by it, and the open then makes one that others read.
    # The directory is private, so it is not what is wrong.
    test "holds no other file than the one it made, and says that this one is gone",
         %{tmp_dir: dir} do
      # A round in which no name went in time proves nothing, so another follows it.
      assert Enum.any?(1..20, fn round ->
               files = for n <- 1..300, do: Path.join(dir, "key-#{round}-#{n}")
               remover = Task.async(fn -> Enum.each(files, &remove/1) end)

               filled =
                 for file <- files,
                     do: with({:ok, made} <- PrivateFile.create(file), do: fill(made))

               Task.await(remover, :infinity)
               assert Enum.uniq(filled) -- [:private, {:error, :enoent}] == []
               {:error, :enoent} in filled
             end)
    end

    test "says why when the directory is not there", %{tmp_dir: dir} do
      assert PrivateFile.create(Path.join(dir, "missing/key.json")) == {:error, :enoent}
    end
  end

  describe "fill/2 and discard/1" do
    setup %{tmp_dir: dir}, do: File.chmod!(dir, 0o755)

    test "leave what took the place of the file", %{tmp_dir: dir} do
      file = Path.join(dir, "key.json")
      {:ok, created} = PrivateFile.create(file)
      File.rm!(file)
      File.write!(file, "another's")

      assert PrivateFile.fill(created, "the key") == {:error, :enoent}
      assert PrivateFile.discard(created) == {:error, :enoent}
      assert File.read!(file) == "another's"
    end

    test "remove the file, also once it is closed, as after a close that failed", %{tmp_dir: dir} do
      {:ok, empty} = PrivateFile.create(Path.join(dir, "empty.json"))
      assert PrivateFile.discard(empty) == :ok

      {:ok, filled} = PrivateFile.create(Path.join(dir, "filled.json"))
      assert PrivateFile.fill(filled, "the key") == :ok
      assert PrivateFile.discard(filled) == :ok

      assert File.ls!(dir) == []
    end

    # The file can hold the whole key then: a caller that says nobody has it says so wrongly.
    test "say why when the file cannot be removed, or looked at", %{tmp_dir: dir} do
      on_exit(fn -> File.chmod!(dir, 0o700) end)

      for {name, mode} <- [{"removed.json", 0o500}, {"looked-at.json", 0o600}] do
        {:ok, created} = PrivateFile.create(Path.join(dir, name))
        File.chmod!(dir, mode)
        assert {name, PrivateFile.discard(created)} == {name, {:error, :eacces}}
        File.chmod!(dir, 0o700)
      end
    end
  end

  test "removes what a killed write left, and nothing else", %{tmp_dir: dir} do
    left = Path.join(dir, ".kubeconfig.Zm9vYmFyYmF6.tmp")
    File.mkdir_p!(left)
    File.write!(Path.join(left, "kubeconfig"), "the credential")

    for name <- ~w(kubeconfig .notes.tmp .kubeconfig.short.tmp),
        do: File.write!(Path.join(dir, name), "kept")

    assert PrivateFile.remove_leftovers(dir) == :ok

    assert Enum.sort(File.ls!(dir)) == ~w(.kubeconfig.short.tmp .notes.tmp kubeconfig)
  end

  # ehos-tools#1029: a write killed before its rename left a copy that nothing removed in
  # ehosctl's own directories, which no `server down` reaches.
  test "removes what a write killed over an hour before left, and not one still running",
       %{tmp_dir: dir} do
    abandoned = leftover(dir, ".token.QUJDREVGR0hJ.tmp")
    running = leftover(dir, ".token.TU5PUFFSU1RV.tmp")
    File.touch!(abandoned, System.os_time(:second) - 3601 - 60)

    assert PrivateFile.write(Path.join(dir, "token"), "the token") == :ok

    assert Enum.sort(File.ls!(dir)) == [Path.basename(running), "token"]
  end

  test "removes only what was changed before the time it is given", %{tmp_dir: dir} do
    old = leftover(dir, ".token.QUJDREVGR0hJ.tmp")
    new = leftover(dir, ".token.TU5PUFFSU1RV.tmp")
    File.touch!(old, 1_000)
    File.touch!(new, 3_000)

    assert PrivateFile.remove_leftovers(dir, before: 2_000) == :ok

    assert File.ls!(dir) == [Path.basename(new)]
  end

  # A directory another made in that shape is walked by no recursive remove, and what it holds is
  # kept.
  test "keeps a directory named as a leftover that holds anything else", %{tmp_dir: dir} do
    other = Path.join(dir, ".token.QUJDREVGR0hJ.tmp")
    File.mkdir_p!(Path.join(other, "inside"))
    File.write!(Path.join(other, "token"), "kept")
    linked = Path.join(dir, ".notes.TU5PUFFSU1RV.tmp")
    File.ln_s!(other, linked)

    assert PrivateFile.remove_leftovers(dir) == :ok

    assert Enum.sort(File.ls!(other)) == ["inside", "token"]
    assert File.lstat!(linked).type == :symlink
  end

  # Another who can write the directory could swap a link in for a leftover between its check
  # and its removal, and have a file of the user's removed where the link leads.
  test "removes nothing from a directory others can write to, unless it is sticky",
       %{tmp_dir: dir} do
    shared = Path.join(dir, "shared")
    File.mkdir_p!(shared)
    left = leftover(shared, ".token.QUJDREVGR0hJ.tmp")

    File.chmod!(shared, 0o777)
    assert PrivateFile.remove_leftovers(shared) == :ok
    assert File.exists?(left)

    # Erlang's chmod drops the sticky bit on macOS; the system's sets it.
    {"", 0} = System.cmd("chmod", ["1777", shared])
    assert PrivateFile.remove_leftovers(shared) == :ok
    refute File.exists?(left)
  end

  test "removes nothing from a directory that is not there", %{tmp_dir: dir} do
    assert PrivateFile.remove_leftovers(Path.join(dir, "gone")) == :ok
  end

  # A directory a write killed before its rename left, with the file it was writing.
  defp leftover(dir, name) do
    path = Path.join(dir, name)
    File.mkdir_p!(path)
    File.write!(Path.join(path, "token"), "a copy")
    path
  end

  defp mode(path), do: Bitwise.band(File.stat!(path).mode, 0o777)

  # Removes `file` once, as soon as it is there.
  defp remove(file) do
    case :file.delete(file, [:raw]) do
      :ok -> :ok
      {:error, :enoent} -> remove(file)
    end
  end

  # Fills the file, and says if only its owner can read what holds the key, wherever its name is.
  defp fill({_file, device, _identity} = created) do
    {:ok, info} = :file.read_file_info(device)

    with :ok <- PrivateFile.fill(created, "the key") do
      if Bitwise.band(File.Stat.from_record(info).mode, 0o077) == 0, do: :private, else: :readable
    end
  end

  # The mode of `file` as soon as it is there.
  defp first_mode(file) do
    case :file.read_file_info(file, [:raw]) do
      {:ok, info} -> Bitwise.band(File.Stat.from_record(info).mode, 0o777)
      {:error, :enoent} -> first_mode(file)
    end
  end
end
