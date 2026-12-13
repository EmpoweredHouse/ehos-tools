defmodule EhosRelease.Workflows do
  @moduledoc """
  The check that a caller keeps the release App's key to the one workflow that releases (eh-os
  D-205, "The workflow and its access"; T-34): no workflow but `release-pull-request.yml`, and in
  ehos-tools the two stages that hold the key, `ehos-release-open.yml` and `ehos-release-tag.yml`,
  and `ehosctl-pin.yml`, which opens the pull request of `ehosctl`'s pin (T-51), names the
  secrets `RELEASE_APP_CLIENT_ID` and `RELEASE_APP_PRIVATE_KEY` or the environment `release-app`.
  The environment's branch rule admits any workflow on `main`, so the key stays with those
  workflows only while no other names it.

  This holds against a mistake, as eh-os's test of D-197 does: a workflow that passes every secret
  (`secrets: inherit`, `toJSON(secrets)`) names neither.
  """

  alias EhosRelease.Source

  @dir ".github/workflows"
  @caller ".github/workflows/release-pull-request.yml"
  # ehos-tools calls its own copies of the reusable workflows; the stages that hold the key name
  # the environment, and `merged` holds none. `ehosctl-pin.yml` mints the App's token so that the
  # checks run on the pin's pull request (T-51).
  @keyed [
    ".github/workflows/ehos-release-open.yml",
    ".github/workflows/ehos-release-tag.yml",
    ".github/workflows/ehosctl-pin.yml"
  ]
  @names ~r/RELEASE_APP_|release-app/i

  @doc """
  A refusal for each workflow of `source`, the checkout of `repository`, that names the key or its
  environment, and may not.
  """
  @spec key_refusals(Source.t(), String.t()) :: [String.t()]
  def key_refusals(%Source{} = source, repository) do
    allowed =
      if String.downcase(repository) == "empoweredhouse/ehos-tools",
        do: [@caller | @keyed],
        else: [@caller]

    case Source.list(source, @dir, [".yml", ".yaml"]) do
      {:ok, files} ->
        for file <- files, file not in allowed, names?(source, file) do
          "#{file} names the release App's key or the environment release-app, " <>
            "which only #{allowed |> Enum.map(&Path.basename/1) |> in_words()} may"
        end

      {:error, reason} ->
        [reason]
    end
  end

  defp in_words([one]), do: one
  defp in_words(files), do: Enum.join(Enum.drop(files, -1), ", ") <> " and " <> List.last(files)

  defp names?(source, file) do
    case Source.read(source, file) do
      {:ok, contents} -> contents =~ @names
      _missing_or_error -> true
    end
  end
end
