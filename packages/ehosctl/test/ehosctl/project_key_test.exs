defmodule Ehosctl.ProjectKeyTest do
  use Ehosctl.Case, async: true

  alias Ehosctl.ProjectKey

  doctest ProjectKey

  @moduletag :tmp_dir

  # Reads repositories of its own with the real git: what git answers is what is tested.
  setup do
    stub_with(Ehosctl.RunnerMock, Ehosctl.RunnerImpl)
    :ok
  end

  describe "of/1" do
    test "is the origin's host and path, in the repository, a directory of it and its worktree",
         %{tmp_dir: tmp_dir} do
      dir = repository!(tmp_dir, "shop")
      git!(dir, ["remote", "add", "origin", "git@github.com:Acme/shop.git"])
      File.mkdir_p!(Path.join(dir, "lib/shop"))
      worktree = worktree!(dir, Path.join(tmp_dir, "shop-topic"))

      assert ProjectKey.of(dir) == {:ok, "github.com/Acme/shop"}
      assert ProjectKey.of(Path.join(dir, "lib/shop")) == {:ok, "github.com/Acme/shop"}
      assert ProjectKey.of(worktree) == {:ok, "github.com/Acme/shop"}
    end

    test "is git's common directory without an origin, the same from a worktree",
         %{tmp_dir: tmp_dir} do
      dir = repository!(tmp_dir, "notes")
      worktree = worktree!(dir, Path.join(tmp_dir, "notes-topic"))
      {:ok, common} = ProjectKey.of(dir)

      assert Path.basename(common) == ".git"
      assert common == Path.join(real_path!(dir), ".git")
      assert ProjectKey.of(worktree) == {:ok, common}
    end

    test "is git's common directory when the origin is a path on the disk",
         %{tmp_dir: tmp_dir} do
      dir = repository!(tmp_dir, "notes")
      git!(dir, ["remote", "add", "origin", "/srv/git/notes.git"])

      assert ProjectKey.of(dir) == {:ok, Path.join(real_path!(dir), ".git")}
    end

    test "is none for git's common directory with a control character, which no link can keep",
         %{tmp_dir: tmp_dir} do
      dir = repository!(tmp_dir, "no\ttes")

      assert ProjectKey.of(dir) == :none
    end

    test "is none for a path git cut over lines, which a newline in a directory's name does" do
      expect(Ehosctl.RunnerMock, :run, 2, fn
        "git", ["-C", "/srv/x\n/shop" | ["remote" | _]], [] ->
          {"error: No such remote 'origin'\n", 2}

        "git", ["-C", "/srv/x\n/shop", "rev-parse" | _], [] ->
          {"/srv/x\n/shop/.git\n", 0}
      end)

      assert ProjectKey.of("/srv/x\n/shop") == :none

      expect(Ehosctl.RunnerMock, :run, fn "git", ["-C", "/srv/x\n/shop" | _], [] ->
        {"/srv/x\n/shop\n", 0}
      end)

      assert ProjectKey.top("/srv/x\n/shop") == nil
    end

    test "reads the origin from git's last line, after a warning git wrote first" do
      expect(Ehosctl.RunnerMock, :run, fn "git",
                                          ["-C", "/srv/shop", "remote", "get-url", "origin"],
                                          [] ->
        {"warning: unable to access '/home/someone/.config/git/attributes': Permission denied\n" <>
           "git@github.com:Acme/shop.git\n", 0}
      end)

      assert ProjectKey.of("/srv/shop") == {:ok, "github.com/Acme/shop"}
    end

    test "is none outside a repository" do
      # A directory outside this checkout, which the test's own tmp_dir is in.
      dir =
        Path.join(System.tmp_dir!(), "ehosctl-project-key-#{System.unique_integer([:positive])}")

      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)

      assert ProjectKey.of(dir) == :none
    end
  end

  describe "remote/1" do
    test "gives one key for the forms of one repository's URL, and keeps no secret" do
      for url <- [
            "git@github.com:Acme/shop.git",
            "github.com:Acme/shop",
            "https://github.com/Acme/shop",
            "https://github.com/Acme/shop.git/",
            "https://x-access-token:ghs_secret@GITHUB.com/Acme/shop.git",
            "ssh://git@github.com/Acme/shop.git",
            "ssh://git@github.com:22/Acme/shop.git",
            "git+ssh://git@github.com/Acme/shop"
          ] do
        assert ProjectKey.remote(url) == "github.com/Acme/shop", url
      end
    end

    test "keeps a port of HTTP, which is part of where the repository is" do
      assert ProjectKey.remote("https://git.example.com:8443/team/shop.git") ==
               "git.example.com:8443/team/shop"

      assert ProjectKey.remote("https://git.example.com:443/team/shop.git") ==
               "git.example.com/team/shop"
    end

    test "is none for a path on the disk, or a URL with no host or no path" do
      for url <- [
            "/srv/git/shop.git",
            "../shop",
            "./shop.git",
            "file:///srv/git/shop.git",
            "C:/git/shop",
            "https://github.com/",
            "git@github.com:",
            "https://github.com/Acme/sh\e[2Jop"
          ] do
        assert ProjectKey.remote(url) == nil, url
      end
    end
  end

  # A repository of its own; test_helper.exs keeps the machine's git configuration out. git
  # looks for no repository above the test's directory.
  defp repository!(tmp_dir, name) do
    dir = Path.join(tmp_dir, name)
    File.mkdir_p!(dir)
    git!(dir, ["init", "-q", "-b", "main"])
    git!(dir, ["commit", "--allow-empty", "-q", "-m", "Start"])
    dir
  end

  defp worktree!(dir, path) do
    git!(dir, ["worktree", "add", "-q", "-b", "topic", path])
    path
  end

  defp real_path!(dir) do
    {out, 0} = System.cmd("/bin/pwd", ["-P"], cd: dir)
    String.trim(out)
  end

  defp git!(dir, args) do
    env = [
      {"GIT_CEILING_DIRECTORIES", Path.dirname(dir)},
      {"GIT_AUTHOR_NAME", "Ada Lovelace"},
      {"GIT_AUTHOR_EMAIL", "ada@example.com"},
      {"GIT_COMMITTER_NAME", "Ada Lovelace"},
      {"GIT_COMMITTER_EMAIL", "ada@example.com"}
    ]

    {out, 0} = System.cmd("git", ["-C", dir | args], env: env, stderr_to_stdout: true)
    String.trim(out)
  end
end
