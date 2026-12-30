defmodule Review.EhOs do
  @moduledoc """
  Hands a pull request opened in a checkout of eh-os to eh-os's own review gate, for a session
  started in ehos-tools (T-63).

  A session here can work in a checkout of eh-os, whose review marks and rules are eh-os's.
  ehos-tools' gate is `EhosApp.Review.gate/2`, which runs its own checks first and then asks this
  module about a tree of another repository (`EhosApp.Review.OtherRepository`). This module runs
  `mix ehos.review gate` with the hook's input in eh-os's main working tree, as eh-os's own hook
  does from the project its session started in, and its verdict is this gate's. eh-os's gate
  does the same for a checkout of ehos-tools. Any other repository is refused.
  """

  @behaviour EhosApp.Review.OtherRepository

  @origin ~r{\A(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)EmpoweredHouse/eh-os(?:\.git)?\z}
  @tools "tools/ehos_dev/mix.exs"

  @doc """
  Returns `:ok` when eh-os's gate lets through the pull request the hook's input `json` opens
  from `dir`, a working tree of another repository than ehos-tools. Otherwise `{:error, message}`:
  the command does not name `gh pr create`, the one phrase eh-os's gate checks; the repository is
  not eh-os (its `origin` is not EmpoweredHouse/eh-os, or its main working tree holds no
  `tools/ehos_dev`); eh-os's gate refused it, did not answer within 60 seconds, or failed to run.
  The message never holds what eh-os's gate printed, only where to run it to see why.

  `opts` takes `:checkout`, the `Review.Checkout` it reads the checkout through,
  `Review.CheckoutImpl` unless given.
  """
  @impl true
  @spec check(Path.t(), String.t(), keyword()) :: :ok | {:error, String.t()}
  def check(dir, json, opts) do
    checkout = Keyword.get(opts, :checkout, Review.CheckoutImpl)

    with :ok <- names_the_phrase(json, dir),
         {:ok, main} <- checkout.main_worktree(dir),
         :ok <- eh_os(checkout, main) do
      main |> checkout.gate(json) |> verdict(dir, main)
    end
  end

  # eh-os's gate checks a command that holds `gh pr create`, and lets any other through: `gh pr
  # new`, or the words apart, would pass there unchecked.
  defp names_the_phrase(json, dir) do
    case JSON.decode(json) do
      {:ok, %{"tool_input" => %{"command" => command}}} when is_binary(command) ->
        if String.contains?(command, "gh pr create"),
          do: :ok,
          else:
            {:error,
             "eh-os's review gate checks a command that names `gh pr create` alone; open the " <>
               "pull request in #{dir} with `gh pr create`"}

      _other ->
        {:error, "the hook's input has no command"}
    end
  end

  defp eh_os(checkout, main) do
    if (checkout.origin(main) || "") =~ @origin and File.regular?(Path.join(main, @tools)),
      do: :ok,
      else:
        {:error,
         "#{main} is a checkout of another repository than this session's, and not of " <>
           "EmpoweredHouse/eh-os: this gate hands a checkout of another repository only to " <>
           "eh-os's review gate"}
  end

  defp verdict(:ok, _dir, _main), do: :ok

  defp verdict(:refused, dir, _main),
    do:
      {:error,
       "eh-os's review gate refused this pull request. To see why, run `mix ehos.review check` " <>
         "and `mix ehos.review plugins` in #{dir}, then open it again."}

  defp verdict({:error, :timeout}, _dir, main),
    do:
      {:error,
       "eh-os's review gate, `mix ehos.review gate` in #{main}, did not answer within " <>
         "#{Review.Checkout.timeout_seconds()} seconds. Build it there first " <>
         "(`mix deps.get && mix compile`), with Elixir #{System.version()} if neither asdf nor " <>
         "mise has its shims in `PATH`, then open the pull request again."}

  defp verdict({:error, :not_installed}, _dir, _main),
    do: {:error, "`env` is not installed, so eh-os's review gate cannot run"}

  defp verdict({:error, {:exit, status}}, _dir, main),
    do:
      {:error,
       "eh-os's review gate, `mix ehos.review gate` in #{main}, failed to run (exit status " <>
         "#{status}). Run it there to see the error, then open the pull request again."}
end
