defmodule EhosApp.Review.OtherRepository do
  @moduledoc """
  What `EhosApp.Review.gate/2` asks about a working tree of another repository than the session's
  project, given as its `:other_repository` option.

  A session can work in a checkout of another repository, whose marks and rules are that
  repository's. The gate's own checks still run first: the command opens a pull request from the
  tree's `HEAD`, without `--head`, `--repo` or `GH_REPO`, moves no `HEAD` before it, and changes
  directory in a way the gate can follow. Only the mark is left to the module, which may hand the
  hook's input to that repository's own gate. ehos-tools' `Review.EhOs` is one (ehos-tools T-62).
  """

  @doc """
  Returns `:ok` when the pull request the hook's input `json` opens from `dir`, a working tree of
  another repository, may be opened, or `{:error, message}` saying why not, which the hook shows
  the assistant. `opts` are the second element of the gate's `:other_repository` option.
  """
  @callback check(dir :: Path.t(), json :: String.t(), opts :: keyword()) ::
              :ok | {:error, String.t()}
end
