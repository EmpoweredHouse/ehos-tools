defmodule Bench.Git do
  @moduledoc """
  What the benchmark reads of this repository and the worktrees it checks out, as a way out, so
  that its tests can say what the commits hold (T-20).

  Each callback raises when git fails: a run that cannot read its settings, its cases or a side's
  plugin is stopped, never run on something else.
  """

  @doc "The full id of the commit `rev` names. Raises when it names none."
  @callback commit(dir :: Path.t(), rev :: String.t()) :: String.t()

  @doc """
  The content of the file at `path`, from the repository's root, in `commit`, or `nil` when the
  commit has no such file.
  """
  @callback file(dir :: Path.t(), commit :: String.t(), path :: String.t()) :: String.t() | nil

  @doc """
  The names of the entries of the directory at `path`, from the repository's root, in `commit`,
  sorted; an empty list when the commit has no such directory.
  """
  @callback list(dir :: Path.t(), commit :: String.t(), path :: String.t()) :: [String.t()]

  @doc """
  What the commits `base..head` change: their log, with the files each changes, and their diff.
  Neither runs a program the repository's attributes or configuration name (`--no-ext-diff`,
  `--no-textconv`).
  """
  @callback range(dir :: Path.t(), base :: String.t(), head :: String.t()) ::
              %{log: String.t(), diff: String.t()}

  @doc """
  The paths, from the repository's root, of the files under `path` in `commit` that have a line
  matching the extended regular expression `pattern`.
  """
  @callback grep(dir :: Path.t(), commit :: String.t(), path :: String.t(), pattern :: String.t()) ::
              [String.t()]

  @doc "Checks `commit` out, detached, in a new worktree at `path`, replacing one already there."
  @callback add_worktree(dir :: Path.t(), path :: Path.t(), commit :: String.t()) :: :ok

  @doc "Removes the worktree at `path`, and whatever a run left in it."
  @callback remove_worktree(dir :: Path.t(), path :: Path.t()) :: :ok
end

defmodule Bench.GitImpl do
  @moduledoc false
  @behaviour Bench.Git

  # A variable that names another repository wins over `-C`: a shell that exported `GIT_DIR` would
  # have the run read other commits. They are unset for every git the run starts.
  @elsewhere Enum.map(
               ~w(GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY
                  GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_PREFIX),
               &{&1, nil}
             )

  @impl true
  def commit(dir, rev),
    do: dir |> git!(["rev-parse", "--verify", "--end-of-options", "#{rev}^{commit}"]) |> trim()

  @impl true
  def file(dir, commit, path) do
    case object(dir, commit, path) do
      nil -> nil
      object -> git!(dir, ["cat-file", "blob", object])
    end
  end

  # `--name-only` of the directory's tree, so a name is never read as a path to match.
  @impl true
  def list(dir, commit, path) do
    case object(dir, commit, path) do
      nil -> []
      tree -> dir |> git!(["ls-tree", "--name-only", tree]) |> String.split("\n", trim: true)
    end
  end

  @impl true
  def range(dir, base, head) do
    plain = ["--no-ext-diff", "--no-textconv", "--no-color", "#{base}..#{head}"]

    %{
      log: git!(dir, ["log", "--stat" | plain]),
      diff: git!(dir, ["diff" | plain])
    }
  end

  # `git grep` exits with 1 when nothing matches.
  @impl true
  def grep(dir, commit, path, pattern) do
    args = ["-C", dir, "grep", "-l", "-E", "-e", pattern, commit, "--", path]

    case System.cmd("git", args, env: @elsewhere) do
      {output, 0} ->
        output
        |> String.split("\n", trim: true)
        |> Enum.map(&String.replace_prefix(&1, "#{commit}:", ""))

      {"", 1} ->
        []

      {_output, status} ->
        raise "git grep exited with #{status}"
    end
  end

  @impl true
  def add_worktree(dir, path, commit) do
    remove_worktree(dir, path)
    # No hook: a post-checkout hook of the clone would run on the checked-out tree, after `plan/3`
    # read it and outside the review's permissions.
    git!(dir, [
      "-c",
      "core.hooksPath=/dev/null",
      "worktree",
      "add",
      "--detach",
      "--force",
      path,
      commit
    ])

    :ok
  end

  # `--force` twice, so a worktree a run left changes in, or one that is locked, still goes; then
  # `prune`, for one whose directory was removed by hand.
  @impl true
  def remove_worktree(dir, path) do
    if File.dir?(path), do: git!(dir, ["worktree", "remove", "--force", "--force", path])
    git!(dir, ["worktree", "prune"])
    :ok
  end

  defp object(dir, commit, path) do
    case git!(dir, ["ls-tree", "--full-tree", "--object-only", commit, "--", path]) do
      "" -> nil
      object -> trim(object)
    end
  end

  defp trim(output), do: String.trim(output)

  # Git's standard error is left to the terminal, so a warning is never read as output.
  defp git!(dir, args) do
    case System.cmd("git", ["-C", dir | args], env: @elsewhere) do
      {output, 0} -> output
      {_output, status} -> raise "git #{Enum.join(args, " ")} exited with #{status}"
    end
  end
end
