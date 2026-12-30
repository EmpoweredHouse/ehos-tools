defmodule MiseActionTest do
  # `jdx/mise-action` before v5 could run a mise restored from its cache before it checked it, and
  # gave the job's token to every later step (ehos-tools#1336). A step that needs the token sets it
  # itself.
  use ExUnit.Case, async: true

  @workflows Path.wildcard(Path.expand("../../../.github/workflows/*.yml", __DIR__))

  test "every workflow runs one commit of mise-action, of v5 or later" do
    uses = Enum.flat_map(@workflows, &uses/1)

    assert [[_commit, major]] = Enum.uniq(uses)
    assert String.to_integer(major) >= 5
    assert length(uses) == @workflows |> Enum.flat_map(&mise_steps/1) |> length()
  end

  test "no workflow gives the action's token to a later step" do
    for path <- @workflows, step <- mise_steps(path) do
      refute Map.has_key?(step["with"] || %{}, "persist_github_token"), Path.basename(path)
    end
  end

  # The commit, and the major version that the comment beside it names.
  defp uses(path) do
    Regex.scan(
      ~r/uses: jdx\/mise-action@([0-9a-f]{40}) # v(\d+)\.\d+\.\d+$/m,
      File.read!(path),
      capture: :all_but_first
    )
  end

  defp mise_steps(path) do
    for {_name, job} <- YamlElixir.read_from_file!(path)["jobs"],
        %{"uses" => "jdx/mise-action@" <> _commit} = step <- Map.get(job, "steps", []),
        do: step
  end
end
