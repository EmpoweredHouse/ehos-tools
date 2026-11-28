defmodule ReleaseEhosctlTest do
  # T-34: ehosctl's `e2e` runs once, in the release run on the merge commit, and the `v*` tag
  # publishes the binaries that run built and tested. So `ci.yml` runs on no tag, restores no cache
  # into a release, and `release-ehosctl.yml` takes the binaries of the run its tag names only after
  # it checks that run. This holds against a mistake, not against a change to this test.
  use ExUnit.Case, async: true

  @workflows Path.expand("../../../.github/workflows", __DIR__)
  @ci Path.join(@workflows, "ci.yml")
  @release Path.join(@workflows, "release-ehosctl.yml")

  test "a v* tag runs no build and no e2e: ci.yml runs on no tag, and the tag's workflow builds nothing" do
    refute Map.has_key?(workflow(@ci)["on"]["push"], "tags")
    assert workflow(@release)["on"] == %{"push" => %{"tags" => ["v*"]}}
    assert Enum.sort(Map.keys(jobs(@release))) == ["install", "publish", "release"]

    for {name, job} <- jobs(@release), step <- job["steps"], step["run"] do
      refute step["run"] =~ ~r/(^|[\s;&|(])mix\s/m, "#{name} runs mix"
    end
  end

  test "release checks the run its tag names before it takes that run's binaries" do
    steps = jobs(@release)["release"]["steps"]

    {before, [download | _after]} =
      Enum.split_while(steps, &(action(&1["uses"]) != "actions/download-artifact"))

    checks = Enum.map_join(before, "\n", &(&1["run"] || ""))

    for check <- [
          ~s(.path == ".github/workflows/release-pull-request.yml"),
          ~s(.repository.full_name),
          ~s(.event == "push" or .event == "workflow_dispatch"),
          ~s(git merge-base --is-ancestor "$GITHUB_SHA" origin/main),
          ~s(" / build"),
          ~s(" / e2e \\\\(")
        ] do
      assert checks =~ check, "release does not check #{check} before the download"
    end

    assert download["with"]["run-id"] == "${{ steps.run.outputs.run }}"
    assert Enum.any?(steps, &(&1["run"] && &1["run"] =~ ~s(.commit == $commit)))
  end

  test "publish takes the binaries of the run release checked" do
    downloads =
      for step <- jobs(@release)["publish"]["steps"],
          action(step["uses"]) == "actions/download-artifact",
          step["with"]["name"] == "ehosctl",
          do: step["with"]["run-id"]

    assert downloads == ["${{ needs.release.outputs.run }}"]
  end

  test "in a release, ci.yml restores no cache into what it builds and tests" do
    build = jobs(@ci)["build"]["steps"]
    e2e = jobs(@ci)["e2e"]["steps"]

    assert Enum.find(build, &(action(&1["uses"]) == "jdx/mise-action"))["with"]["cache"] ==
             "${{ !inputs.release }}"

    for step <- e2e, action(step["uses"]) in ["actions/cache", "actions/cache/restore"] do
      assert step["if"] =~ "!inputs.release", inspect(step)
    end
  end

  test "in a release, ci.yml checks out the release's commit in every job" do
    for {name, job} <- jobs(@ci),
        step <- Map.get(job, "steps", []),
        action(step["uses"]) == "actions/checkout" do
      assert step["with"]["ref"] == "${{ inputs.commit }}", name
    end
  end

  defp action(nil), do: nil
  defp action(uses), do: uses |> String.split("@") |> hd()

  defp jobs(path), do: workflow(path)["jobs"]

  defp workflow(path), do: YamlElixir.read_from_file!(path)
end
