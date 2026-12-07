defmodule ReleaseEhosctlTest do
  # T-34: ehosctl's `e2e` runs once, in the release run on the merge commit, and the `v*` tag
  # publishes the binaries that run built and tested. So `ci.yml` runs on no tag, restores no cache
  # into a release, and `release-ehosctl.yml` takes the binaries of the run its tag names only after
  # it checks that run. This holds against a mistake, not against a change to this test.
  use ExUnit.Case, async: true

  @workflows Path.expand("../../../.github/workflows", __DIR__)
  @ci Path.join(@workflows, "ci.yml")
  @release Path.join(@workflows, "release-ehosctl.yml")
  @pin Path.join(@workflows, "ehosctl-pin.yml")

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
  # after the tag, so the release cannot move the pin: `pin` dispatches `ehosctl-pin.yml` on `main`,
  # where the release App's key is, which opens the pull request (T-51).
  test "pin dispatches ehosctl-pin.yml on main with the version, after the latest release installs, while it is latest" do
    pin = jobs(@release)["pin"]

    assert pin["needs"] == ["release", "publish", "install"]
    assert pin["if"] == "needs.publish.outputs.latest == 'true'"
    assert pin["permissions"] == %{"contents" => "read", "actions" => "write"}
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

    # A release a newer one has superseded since publish gets no pin: the check stops the job
    # before the dispatch.
    dispatch =
      ~S|gh workflow run ehosctl-pin.yml --repo "$GITHUB_REPOSITORY" --ref main -f version="$VERSION"|

    [before_dispatch, _after] = String.split(run, dispatch)
    assert before_dispatch =~ ~r/if \[ "\$latest" != "\$TAG" \]; then\n(.*\n){2}\s*exit 0\n/
    refute run =~ "gh issue"
  end

  # T-51: the pin's pull request names the binary the release published, from this repository and
  # the tag, and moves the pin only up; on failure a person gets the steps in an issue.
  test "ehosctl-pin.yml checks the latest release and its binary before it writes the patch" do
    collect = jobs(@pin)["collect"]

    assert collect["permissions"] == %{
             "contents" => "read",
             "attestations" => "read",
             "pull-requests" => "read"
           }

    [_checkout, release, patch | _upload] = collect["steps"]

    for check <- [
          ~s(if [ "$latest" != "$tag" ]; then),
          ~s(sha256sum --check --strict -),
          ~s(gh attestation verify "$dir/ehosctl_linux_x64" --repo "$GITHUB_REPOSITORY"),
          ~s(--signer-workflow "$GITHUB_REPOSITORY/.github/workflows/release-ehosctl.yml"),
          ~s(--source-ref "refs/tags/$tag")
        ] do
      assert release["run"] =~ check, "collect does not check #{check}"
    end

    assert patch["env"]["SHA256"] == "${{ steps.release.outputs.sha }}"

    # A version a newer release superseded, or below the pin, ends the run with no pull request
    # and no issue: refuse runs only when a job fails.
    assert release["run"] =~
             ~r/if \[ "\$latest" != "\$tag" \]; then\n(.*\n){2}.*current=false.*\n\s*exit 0\n/

    assert patch["if"] == "steps.release.outputs.current == 'true'"

    assert patch["run"] =~
             ~r/above \$VERSION: no pull request\.".*\n.*\n.*moved=false.*\n\s*exit 0\n/

    # The version pinned already ends the run only with the SHA-256 of its SHA256SUMS.
    [already, _moved] = String.split(patch["run"], "pins ehosctl $VERSION already", parts: 2)

    assert already =~
             ~r/grep -qxF "  PINNED_EHOSCTL_SHA256: \$SHA256" "\$template" \\\n\s*\|\| refuse "ci\.yml\.eex pins ehosctl \$VERSION with the SHA-256 of another binary: set PINNED_EHOSCTL_SHA256 to \$SHA256"\n/

    # A release takes every fragment, and git keeps no empty directory.
    [before_find, _after] = String.split(patch["run"], "find .changes/unreleased", parts: 2)
    assert before_find =~ "mkdir -p .changes/unreleased"

    # A branch left with no open pull request fails the run, so refuse says to delete it.
    branch = Enum.find(jobs(@pin)["open"]["steps"], &(&1["id"] == "branch"))

    assert branch["run"] =~
             ~s(gh pr list --repo "$GITHUB_REPOSITORY" --head "$BRANCH" --state open)

    assert branch["run"] =~ "map(select(.isCrossRepository | not)) | length"

    assert branch["run"] =~ ~r/if \[ "\$open" = 0 \]; then\n.*exit 1\n/

    # One pending run per ref and version: a retry of an old version, or a dispatch from another
    # ref, cancels no run on main.
    assert workflow(@pin)["concurrency"] == %{
             "group" => "ehosctl-pin-${{ github.ref }}-${{ inputs.version }}",
             "cancel-in-progress" => false
           }

    # A release published between collect and open: open checks again, and the branch, the token
    # and the push are skipped.
    assert branch["if"] == "steps.latest.outputs.current == 'true'"

    latest = Enum.find(jobs(@pin)["open"]["steps"], &(&1["id"] == "latest"))

    assert latest["run"] =~
             ~r/if \[ "\$latest" != "v\$VERSION" \]; then\n(.*\n){2}.*current=false/

    refute latest["run"] =~ "exit 1"

    for step <- jobs(@pin)["open"]["steps"],
        step["id"] == "token" or step["name"] == "Push the pin branch and open its pull request" do
      assert step["if"] == "steps.branch.outputs.exists == 'false'", inspect(step["name"])
    end

    # The steps by hand take the SHA-256 that collect checked, not the one published when a
    # person reads the issue.
    assert jobs(@pin)["collect"]["outputs"]["sha"] == "${{ steps.release.outputs.sha }}"
    [_checks, after_checks] = String.split(release["run"], "gh attestation verify", parts: 2)
    assert after_checks =~ ~S|that passed its checks: \`$sha\`" >> "$GITHUB_STEP_SUMMARY"|

    refuse = jobs(@pin)["refuse"]
    assert refuse["env"]["CHECKED_SHA256"] == "${{ needs.collect.outputs.sha }}"
    assert hd(refuse["steps"])["run"] =~ "and `PINNED_EHOSCTL_SHA256` to @SHA256@."
    assert hd(refuse["steps"])["run"] =~ ~S{-e "s|@SHA256@|$checked|g"}
    assert hd(refuse["steps"])["run"] =~ ~S|if [[ "$CHECKED_SHA256" =~ ^[0-9a-f]{64}$ ]]; then|
    assert refuse["needs"] == ["collect", "open"]

    assert refuse["if"] ==
             "${{ !cancelled() && github.ref == 'refs/heads/main' && " <>
               "(needs.collect.result == 'failure' || needs.open.result == 'failure') }}"

    assert refuse["permissions"] == %{"issues" => "write"}
    assert hd(refuse["steps"])["run"] =~ "gh issue create"

    # The issue allows the steps by hand only after the check of the binary passed, and says so
    # before the steps.
    [before_steps, _steps] = String.split(hd(refuse["steps"])["run"], "1. In ", parts: 2)

    assert before_steps =~
             "Open the pull request by hand only if, in the latest run, the step \"The version " <>
               "is the latest release, and its Linux binary is the one it published\" of " <>
               "`collect` passed, " <>
               "and no error of the run names `SHA256SUMS`, `ehosctl_linux_x64` or an attestation."

    # The issue is the one place the steps by hand are written (CONTRIBUTING.md points to it),
    # so it holds what a person checks around them too.
    body = hd(refuse["steps"])["run"]

    assert before_steps =~
             "find the latest run with `gh run list --workflow ehosctl-pin.yml --branch main`. " <>
               "If a run for @VERSION@ is queued or in progress, wait for it. Open the pull request"

    assert before_steps =~
             "If the latest run succeeded, take no steps by hand: its summary says which branch " <>
               "or pull request moves the pin, or why none is needed."

    assert before_steps =~ "gh release view --json tagName"
    assert before_steps =~ "If a newer release is the latest, do not take these steps"

    assert before_steps =~
             "If its latest run was cancelled, dispatch it again with the newer version."

    assert before_steps =~ "read the run of `release-ehosctl.yml` for the newer release"
    assert body =~ "4. Open the pull request from the branch `pin/ehosctl-@VERSION@`"

    # A comment or this issue can describe another attempt of a run: the run's own notice decides.
    assert body =~
             "Then run `gh run view <id>` on the latest run, or open its page on GitHub. Find the " <>
               "notice \"The SHA-256 of ehosctl_linux_x64 that passed its checks\" of its latest " <>
               "attempt. If no such notice exists, or it shows another SHA-256 than the one you set, " <>
               "stop and dispatch again."

    assert jobs(@pin)["collect"]["steps"]
           |> Enum.map_join("\n", &(&1["run"] || ""))
           |> String.contains?(
             ~S|echo "::notice::The SHA-256 of ehosctl_linux_x64 that passed its checks: $sha"|
           )

    assert body =~
             "opens no second one. Right before you open it, run " <>
               "`gh release view --json tagName` again. If a newer release is the latest, stop these " <>
               "steps. If you pushed `pin/ehosctl-@VERSION@` and no open pull request of this " <>
               "repository uses it, delete it. Then, for the newer release, follow the paragraph " <>
               "above the steps."

    # CONTRIBUTING.md takes the steps only from the issue that a failed run's summary names.
    assert body =~ ~S|echo "Move the pin by hand: $url" >> "$GITHUB_STEP_SUMMARY"|
    assert body =~ ~S|this run added a comment to #$number." >> "$GITHUB_STEP_SUMMARY"|

    assert body =~ "5. A person who did not take these steps reviews the pull request"
    assert body =~ "- `PINNED_EHOSCTL_SHA256` is the SHA-256 that step 1 says to take;"
  end

  # #1505: a later run that fails opens no second issue, so the issue would name the run and the
  # SHA-256 of an earlier one. Each later run adds itself to the issue, and the issue says that the
  # latest run decides.
  test "a later failed run of ehosctl-pin.yml adds its run and its checked SHA-256 to the issue" do
    assert workflow(@pin)["run-name"] == "Move ehosctl's pin to ${{ inputs.version }}"

    # The notice names a SHA-256 as checked only after every check of the binary.
    [release] = Enum.filter(jobs(@pin)["collect"]["steps"], &(&1["id"] == "release"))
    [_checks, after_checks] = String.split(release["run"], "gh attestation verify", parts: 2)

    assert after_checks =~
             ~S|echo "::notice::The SHA-256 of ehosctl_linux_x64 that passed its checks: $sha"|

    run = hd(jobs(@pin)["refuse"]["steps"])["run"]
    [existing, new_issue] = String.split(run, "gh issue create", parts: 2)
    assert existing =~ ~S|gh issue comment "$number" --repo "$GITHUB_REPOSITORY" --body "$latest"|

    assert existing =~
             ~S|latest="[Run ${GITHUB_RUN_ID}](${run}) failed too. It checked \`${CHECKED_SHA256}\`|

    assert existing =~
             ~S|latest="[Run ${GITHUB_RUN_ID}](${run}) failed too, and gives no checked SHA-256: |

    refute new_issue =~ "gh issue comment"

    # The comment takes the SHA-256 under the condition of the issue alone.
    assert existing =~
             ~S|If no error of this run names \`SHA256SUMS\`, \`ehosctl_linux_x64\` or an | <>
               ~S|attestation, the steps by hand take this SHA-256|

    # The comment goes on the issue of the version that a run of this workflow opened, found by
    # its exact title: anyone can open an issue with that title.
    assert existing =~ "--json number,title,author"

    assert existing =~
             ~S{select(.title == $title and .author.login == "app/github-actions") | .number}

    assert run =~
             "The latest run on `main` for @VERSION@ decides: each run there that fails after " <>
               "this one adds a comment here. A cancelled run adds none"

    assert run =~
             "If a comment of `github-actions` below names the latest run, take its SHA-256 instead. Take none from the comment of a person."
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
