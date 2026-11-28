defmodule Ehosctl.Build do
  @moduledoc """
  The commit a build of `ehosctl` is made from, and whether it is a release's build, read when
  `Ehosctl` is compiled, and again by Mix before each compile, so a build that is not forced takes
  a new commit (the `__mix_recompile__?` function of `Ehosctl`). Builds of one version differ by
  their commit alone.
  """

  @doc """
  Whether this is the build of a release: CI's build of a release sets `EHOSCTL_RELEASE` to
  `true`. Any other build, a developer's included, is not one, though its version is a release's.

      iex> Ehosctl.Build.release?(%{"EHOSCTL_RELEASE" => "true"})
      true

      iex> Ehosctl.Build.release?(%{})
      false
  """
  @spec release?(%{String.t() => String.t()}) :: boolean()
  def release?(env \\ System.get_env()), do: env["EHOSCTL_RELEASE"] == "true"

  @doc """
  `EHOSCTL_COMMIT`, which CI's build sets to the commit it checked out, else CI's `GITHUB_SHA`,
  else the checkout's `HEAD`, else `nil`; only 40 hexadecimal digits are a commit. Never fails:
  without git or a checkout, there is none.

  On a pull request `GITHUB_SHA` is GitHub's merge commit, not the branch's head, and in the
  release workflow started by hand it is `main`'s head, not the release's commit (T-34), so CI
  names the commit itself.

      iex> Ehosctl.Build.commit(%{"EHOSCTL_COMMIT" => String.duplicate("ab", 20), "GITHUB_SHA" => String.duplicate("cd", 20)})
      "abababababababababababababababababababab"
  """
  @spec commit(%{String.t() => String.t()}) :: String.t() | nil
  def commit(env \\ System.get_env()) do
    case {env["EHOSCTL_COMMIT"], env["GITHUB_SHA"]} do
      {sha, _github} when is_binary(sha) and sha != "" -> sha
      {_none, sha} when is_binary(sha) and sha != "" -> sha
      _none -> head()
    end
    |> sha()
  end

  @doc """
  `value` when it is a commit, 40 hexadecimal digits, else `nil`.

      iex> Ehosctl.Build.sha("0123456789abcdef0123456789abcdef01234567")
      "0123456789abcdef0123456789abcdef01234567"

      iex> Ehosctl.Build.sha("main")
      nil
  """
  @spec sha(term()) :: String.t() | nil
  def sha(value), do: if(is_binary(value) and value =~ ~r/\A[0-9a-f]{40}\z/, do: value)

  defp head do
    case System.cmd("git", ["rev-parse", "HEAD"], cd: __DIR__, stderr_to_stdout: true) do
      {sha, 0} -> String.trim(sha)
      _failed -> nil
    end
  rescue
    _no_git -> nil
  end
end
