defmodule MiseActionTest do
  # `jdx/mise-action` before v5.0.1 could run a mise restored from its cache before it checked it,
  # and before v5.1.1 gave the job's token to every later step (ehos-tools#1336). A step that needs
  # the token sets it itself.
  use ExUnit.Case, async: true

  @workflows Path.wildcard(Path.expand("../../../.github/workflows/*.yml", __DIR__))

  test "every workflow runs one commit of mise-action, of v5.1.1 or later" do
    uses = Enum.flat_map(@workflows, &uses/1)

    assert [[_commit, version]] = Enum.uniq(uses)
    assert Version.compare(version, "5.1.1") != :lt
    assert length(uses) == @workflows |> Enum.flat_map(&mise_steps/1) |> length()
  end

  test "no workflow gives the action's token to a later step" do
    for path <- @workflows, step <- mise_steps(path) do
      assert (step["with"] || %{})["persist_github_token"] in [nil, false], Path.basename(path)
    end
  end

  # The commit, and the version that the comment beside it names.
  defp uses(path) do
    Regex.scan(
      ~r/uses: jdx\/mise-action@([0-9a-f]{40}) # v(\d+\.\d+\.\d+)$/m,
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
