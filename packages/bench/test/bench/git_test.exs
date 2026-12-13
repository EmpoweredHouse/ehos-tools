defmodule Bench.GitTest do
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    repo = Path.join(tmp_dir, "repo")
    File.mkdir_p!(Path.join(repo, "cases"))
    File.write!(Path.join(repo, "cases/b.yaml"), "b: 1\n")
    File.write!(Path.join(repo, "cases/a.yaml"), "a: 1\n")
    git!(repo, ["init", "--quiet", "--initial-branch=main"])
    git!(repo, ["add", "."])
    git!(repo, ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "--quiet", "-m", "one"])
    %{repo: repo, commit: String.trim(git!(repo, ["rev-parse", "HEAD"]))}
  end

  test "names a commit in full, and raises for a name of none", %{repo: repo, commit: commit} do
    assert Bench.GitImpl.commit(repo, "main") == commit
    assert_raise RuntimeError, fn -> Bench.GitImpl.commit(repo, "nothing") end
  end

  test "reads a file and a directory of a commit, or nothing", %{repo: repo, commit: commit} do
    assert Bench.GitImpl.file(repo, commit, "cases/a.yaml") == "a: 1\n"
    assert Bench.GitImpl.file(repo, commit, "cases/none.yaml") == nil
    assert Bench.GitImpl.list(repo, commit, "cases") == ["a.yaml", "b.yaml"]
    assert Bench.GitImpl.list(repo, commit, "none") == []
  end

  test "checks a commit out in a worktree, again over one left behind, and removes it",
       %{repo: repo, commit: commit, tmp_dir: tmp_dir} do
    tree = Path.join(tmp_dir, "tree")

    assert Bench.GitImpl.add_worktree(repo, tree, commit) == :ok
    File.write!(Path.join(tree, "cases/a.yaml"), "changed\n")
    assert Bench.GitImpl.add_worktree(repo, tree, commit) == :ok
    assert File.read!(Path.join(tree, "cases/a.yaml")) == "a: 1\n"

    assert Bench.GitImpl.remove_worktree(repo, tree) == :ok
    refute File.exists?(tree)
    assert git!(repo, ["worktree", "list"]) |> String.split("\n", trim: true) |> length() == 1
  end

  test "runs no hook of the clone when it checks a commit out",
       %{repo: repo, commit: commit, tmp_dir: tmp_dir} do
    hook = Path.join([repo, ".git", "hooks", "post-checkout"])
    File.write!(hook, "#!/bin/sh\ntouch #{tmp_dir}/hook-ran\n")
    File.chmod!(hook, 0o755)

    assert Bench.GitImpl.add_worktree(repo, Path.join(tmp_dir, "tree"), commit) == :ok
    refute File.exists?(Path.join(tmp_dir, "hook-ran"))
  end

  test "gives a range's log and diff, with no program of the repository's attributes run",
       %{repo: repo, commit: commit} do
    File.write!(Path.join(repo, ".gitattributes"), "*.yaml diff=shout\n")
    git!(repo, ["config", "diff.shout.textconv", "tr a-z A-Z"])
    File.write!(Path.join(repo, "cases/a.yaml"), "a: 2\n")
    git!(repo, ["add", "."])
    git!(repo, ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "--quiet", "-m", "two"])

    %{log: log, diff: diff} = Bench.GitImpl.range(repo, commit, "HEAD")

    assert log =~ "two"
    assert log =~ "cases/a.yaml"
    refute log =~ "one"
    assert diff =~ "-a: 1\n+a: 2\n"
    refute diff =~ "A: 2"
  end

  test "lists the files under a path with a matching line, or none", %{repo: repo, commit: commit} do
    assert Bench.GitImpl.grep(repo, commit, "cases", "^a[[:space:]]*:") == ["cases/a.yaml"]
    assert Bench.GitImpl.grep(repo, commit, "cases", "^hooks:") == []
  end

  defp git!(dir, args) do
    {output, 0} = System.cmd("git", ["-C", dir | args])
    output
  end
end
