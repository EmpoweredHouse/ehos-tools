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
    assert Enum.sort(Map.keys(jobs(@release))) == ["install", "pin", "publish", "release"]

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
          ~s(git merge-base --is-ancestor "$head" origin/main),
          ~s(git merge-base --is-ancestor "$GITHUB_SHA" "$head"),
          ~s(.event == "push" and .head_sha == $sha),
          ~s(.event == "workflow_dispatch" and .head_branch == "main"),
          ~s(actions/runs/$run/artifacts?name=ehosctl),
          ~s{(.artifacts[0].created_at | fromdateiso8601) <= ($built | fromdateiso8601)},
          ~s(" / build"),
          ~s(" / e2e \\\\(")
        ] do
      assert checks =~ check, "release does not check #{check} before the download"
    end

    assert download["with"]["run-id"] == "${{ steps.run.outputs.run }}"
    assert Enum.any?(steps, &(&1["run"] && &1["run"] =~ ~s(.commit == $commit)))
  end

  # Every job of a release run can replace its artifact, so every action ci.yml runs is pinned.
  test "every action that builds, tests or publishes a release is pinned by a commit" do
    steps =
      Enum.flat_map(Map.merge(jobs(@ci), jobs(@release)), fn {_name, job} ->
        Map.get(job, "steps", [])
      end)

    for step <- steps, step["uses"] do
      assert step["uses"] =~ ~r/@[0-9a-f]{40}$/, step["uses"]
    end

    for line <- String.split(File.read!(@release), "\n"), line =~ ~r/^\s*(-\s+)?uses:/ do
      assert line =~ ~r/@[0-9a-f]{40} # v\d+\.\d+\.\d+$/, String.trim(line)
    end
  end

  test "publish, in the environment release, publishes the files release checked" do
    publish = jobs(@release)["publish"]
    assert publish["environment"] == "release"
    assert Enum.any?(publish["steps"], &(&1["run"] && &1["run"] =~ "sha256sum --check --strict"))

    for {scope, "write"} <- jobs(@release)["release"]["permissions"],
        do: flunk("release may write #{scope}")
  end

  test "publish takes the binaries of the run release checked" do
    downloads =
      for step <- jobs(@release)["publish"]["steps"],
          action(step["uses"]) == "actions/download-artifact",
          step["with"]["name"] == "ehosctl",
          do: step["with"]["run-id"]

    assert downloads == ["${{ needs.release.outputs.run }}"]
  end

  # The template's CI pins the newest ehosctl by the SHA-256 of its Linux binary, which exists only
  # after the tag, so the release cannot move the pin: `pin` names it in an issue (ehos-tools#1252).
  test "pin opens an issue with the SHA-256 release checked, after the latest release installs, while it is latest" do
    pin = jobs(@release)["pin"]

    assert pin["needs"] == ["release", "publish", "install"]
    assert pin["if"] == "needs.publish.outputs.latest == 'true'"
    assert pin["permissions"] == %{"contents" => "read", "issues" => "write"}
    assert jobs(@release)["publish"]["outputs"]["latest"] == "${{ steps.publish.outputs.latest }}"

    [download, %{"run" => run}] = pin["steps"]
    assert action(download["uses"]) == "actions/download-artifact"
    assert download["with"] == %{"name" => "ehosctl-notes", "path" => "${{ runner.temp }}/notes"}

    assert run =~ ~S|$2 == "ehosctl_linux_x64"|
    assert run =~ ~S|sha=$(linux_x64 "$RUNNER_TEMP/notes/checked.sha256")|
    assert run =~ ~S|[[ "$sha" =~ ^[0-9a-f]{64}$ ]]|
    assert run =~ ~S|[ "$(linux_x64 "$RUNNER_TEMP/SHA256SUMS")" != "$sha" ]|

    assert run =~
             ~S|latest=$(gh release view --repo "$GITHUB_REPOSITORY" --json tagName --jq .tagName)|

    # A release a newer one has superseded since publish gets no issue: the check stops the job
    # before the issue is created.
    [before_issue, _after] = String.split(run, "gh issue create")
    assert before_issue =~ ~r/if \[ "\$latest" != "\$TAG" \]; then\n(.*\n){2}\s*exit 0\n/
    assert run =~ ~S|issues=$(gh issue list --repo "$GITHUB_REPOSITORY" --state all|
    assert run =~ ~S|any(.[]; .title == $title)|
    assert run =~ ~s(PINNED_EHOSCTL_VERSION: @VERSION@)
    assert run =~ ~s(PINNED_EHOSCTL_SHA256: @SHA256@)
    assert run =~ "gh issue create"
  end

  test "in a release, ci.yml restores no cache into what it builds and tests" do
    build = jobs(@ci)["build"]["steps"]
    e2e = jobs(@ci)["e2e"]["steps"]

    assert Enum.find(build, &(action(&1["uses"]) == "jdx/mise-action"))["with"]["cache"] ==
             "${{ !inputs.release }}"

    assert Enum.find(build, &(action(&1["uses"]) == "mlugg/setup-zig"))["with"]["use-cache"] ==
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
