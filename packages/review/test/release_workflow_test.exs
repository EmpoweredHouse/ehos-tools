defmodule ReleaseWorkflowTest do
  # T-34, as eh-os D-197 does for its CI App: the release App's key can tag and push release
  # branches, and the environment `release-app` that holds it admits any workflow on `main`. So the
  # key stays with the release workflows, and the pin of ehosctl that T-51 opens with it, only while
  # no other workflow names it, and is safe there only while the jobs that name the environment run
  # nothing but a checkout, git, gh, jq and GitHub's token action, on inputs that reach them through
  # `env:` alone, and check what they act on before they mint the token. This holds against a
  # mistake, not against a change to this test.
  use ExUnit.Case, async: true

  @workflows Path.expand("../../../.github/workflows", __DIR__)
  # T-43: a reusable workflow per stage, so that a run draws the jobs of the stages it ran alone.
  @stages %{
    "open" => Path.join(@workflows, "ehos-release-open.yml"),
    "merged" => Path.join(@workflows, "ehos-release-merged.yml"),
    "tag" => Path.join(@workflows, "ehos-release-tag.yml")
  }
  @release Map.values(@stages)
  @pins Path.join(@workflows, "ehos-pins.yml")
  @caller Path.join(@workflows, "release-pull-request.yml")
  # T-51: the pull request that moves the template's pin of ehosctl after its release.
  @pin Path.join(@workflows, "ehosctl-pin.yml")

  # The two stages that hold the key, their one caller, which passes it by name, and the pin.
  @naming_the_key [
    "ehos-release-open.yml",
    "ehos-release-tag.yml",
    "ehosctl-pin.yml",
    "release-pull-request.yml"
  ]

  # What the jobs that hold the key may use, and what their `run:` may not: a program that runs
  # other code, a shell started again, or a file of the checkout run as a program.
  @keyed_actions ~w(actions/checkout actions/download-artifact actions/create-github-app-token)
  @not_in_keyed_runs [
    ~r/\b(mix|changie|mise|elixir|erl|iex|node|npm|npx|python3?|pip|ruby|perl|curl|wget|eval|source|sudo|bash|sh|zsh|env|xargs|exec|docker|make|go|cargo|deno|bun)\b/,
    # A file run by its path, quoted or from a variable, or with the dot builtin.
    ~r/(^|[\s;|&("])\.{0,2}\/(?!dev\/null(?![\w.\/]))[\w.-]/m,
    ~r/(^|[;|&(]|\bthen|\bdo)\s*"?\$\{?\w+\}?\//m,
    ~r/^\s*[\w.-]+\/[\w.\/-]+/m,
    # (`. as $x` is jq's, not the shell's.)
    ~r/(^|[;|&(])\s*\.\s+(?!as\b)\S/m,
    # git and gh have ways of their own to run a program.
    ~r/\bgh\s+(extension|ext|alias)\b|\bgit\s+(config\b|-c\s+(alias|core)\.)/
  ]

  test "no workflow but the stages open and tag, their caller and the pin names the release App's " <>
         "key or the environment release-app" do
    naming =
      for path <- Path.wildcard(Path.join(@workflows, "*.{yml,yaml}")),
          File.read!(path) =~ ~r/RELEASE_APP_|release-app/i,
          do: Path.basename(path)

    assert naming == @naming_the_key
  end

  test "no workflow passes every secret, which would pass the key unnamed" do
    for path <- Path.wildcard(Path.join(@workflows, "*.{yml,yaml}")) do
      # GitHub reads an expression's functions in any case.
      refute File.read!(path) =~ ~r/secrets:\s*["']?inherit|tojson\(\s*secrets\s*\)/i,
             Path.basename(path)
    end
  end

  test "the key's secrets are read by the token steps alone" do
    # `secrets.NAME` or `secrets['NAME']`.
    secret = ~r/secrets\s*[.\[]/

    for {name, job} <- release_jobs(), step <- job["steps"] do
      named = inspect(step) =~ secret
      token = action(step["uses"]) == "actions/create-github-app-token"
      assert named == token and (not named or inspect(step["with"]) =~ secret), "#{name}"
    end

    for {name, job} <- release_jobs() do
      refute inspect(Map.delete(job, "steps")) =~ secret, "#{name} names a secret"
    end

    for path <- @release do
      refute inspect(Map.delete(workflow(path), "jobs")) |> String.replace("secrets:", "") =~
               secret,
             Path.basename(path)
    end
  end

  # GitHub draws every job of a called workflow for each call, the skipped ones too, as
  # `<caller job> / <called job>`: a stage's file holds its own jobs alone, and their names leave
  # the stage to the caller's job.
  test "each stage's workflow holds its own jobs alone, named without the stage, and declares " <>
         "the inputs and secrets they read" do
    stages =
      Map.new(@stages, fn {stage, path} ->
        on = workflow(path)["on"]["workflow_call"]
        jobs = jobs(path)

        {stage,
         {Enum.sort(Map.keys(jobs)), Enum.sort(Map.keys(on["inputs"])),
          Enum.sort(Map.keys(on["secrets"] || %{})), Enum.sort(Map.keys(on["outputs"] || %{}))}}
      end)

    key = ["RELEASE_APP_CLIENT_ID", "RELEASE_APP_PRIVATE_KEY"]

    assert stages == %{
             "open" => {["collect", "open"], ["component", "refresh", "version"], key, []},
             "merged" =>
               {["check", "find", "verdict"], ["commit"], [],
                ["component", "refused", "release", "version"]},
             "tag" =>
               {["refuse", "tag"], ["checks", "commit", "component", "refused", "version"], key,
                []}
           }

    for {name, job} <- release_jobs() do
      refute job["name"] =~ ~r/^(open|merged|tag), /, "#{name} names its stage"
      refute inspect(job) =~ "inputs.stage", "#{name} reads an input stage"
    end
  end

  test "the jobs that name release-app are open and tag, which use a checkout, the artifact and " <>
         "the token action, and run no program that runs other code" do
    keyed = for {name, job} <- release_jobs(), environment(job) != nil, do: name
    assert Enum.map(keyed, &environment(release_jobs()[&1])) |> Enum.uniq() == ["release-app"]
    assert Enum.sort(keyed) == ["open", "tag"]

    for name <- keyed, do: assert_keyed_steps(name, release_jobs()[name]["steps"])
  end

  test "the pin's one job in release-app is open, which checks the patch before it mints a token " <>
         "for pushes and pull requests alone, and runs no program that runs other code" do
    pin = workflow(@pin)
    assert Map.keys(pin["on"]) == ["workflow_dispatch"]
    assert pin["permissions"] == %{}

    keyed = for {name, job} <- pin["jobs"], environment(job) != nil, do: {name, environment(job)}
    assert keyed == [{"open", "release-app"}]

    open = pin["jobs"]["open"]
    assert_keyed_steps("open", open["steps"])

    {before, [token | _after]} =
      Enum.split_while(open["steps"], &(action(&1["uses"]) != "actions/create-github-app-token"))

    checks = Enum.map_join(before, "\n", &(&1["run"] || ""))

    for check <- [
          ~s([ "$GITHUB_REF" = "refs/heads/main" ] || refuse),
          "git apply --summary",
          "git apply --numstat",
          ~s(refuse "The patch changes $path, which is not a file of the pin"),
          "git apply --index",
          ~s(gh release download "v$version" --repo "$GITHUB_REPOSITORY" --pattern SHA256SUMS),
          ~s(|| refuse "The SHA256SUMS of v$version cannot be downloaded"),
          ~s(ehosctl_linux_x64$' "$RUNNER_TEMP/sums/SHA256SUMS" || true; }),
          ~s(refuse "The patch pins another SHA-256 than the SHA256SUMS of v$version"),
          ~s(if [ "$latest" != "v$VERSION" ]; then)
        ] do
      assert checks =~ check, "open does not check #{check} before it mints the token"
    end

    assert token["with"] == %{
             "client-id" => "${{ secrets.RELEASE_APP_CLIENT_ID }}",
             "private-key" => "${{ secrets.RELEASE_APP_PRIVATE_KEY }}",
             "repositories" => "${{ github.event.repository.name }}",
             "permission-contents" => "write",
             "permission-pull-requests" => "write"
           }

    secret = ~r/secrets\s*[.\[]/

    for {name, job} <- pin["jobs"], step <- job["steps"] do
      named = inspect(step) =~ secret
      assert named == (step == token), "#{name} names a secret outside the token step"
    end

    for {name, job} <- pin["jobs"] do
      refute inspect(Map.delete(job, "steps")) =~ secret, "#{name} names a secret"
    end

    refute inspect(Map.delete(pin, "jobs")) =~ secret, "ehosctl-pin.yml names a secret"
  end

  test "the open job checks the patch, and the tag job checks the pull request, before the token" do
    assert before_token("open") =~ "git apply -z --numstat"
    assert before_token("open") =~ "git apply --summary"

    tag = before_token("tag")

    for check <- ["merge_commit_sha", "merged_by", "collaborators/", "/files", "compare/main..."] do
      assert tag =~ check, "the tag job does not check #{check} before it mints the token"
    end
  end

  test "each job mints the App's token for the calling repository alone, with what it needs" do
    tokens =
      for {name, job} <- release_jobs(),
          step <- job["steps"],
          action(step["uses"]) == "actions/create-github-app-token",
          into: %{},
          do: {name, step["with"]}

    common = %{
      "client-id" => "${{ secrets.RELEASE_APP_CLIENT_ID }}",
      "private-key" => "${{ secrets.RELEASE_APP_PRIVATE_KEY }}",
      "repositories" => "${{ github.event.repository.name }}",
      "permission-contents" => "write"
    }

    assert tokens == %{
             "open" => Map.put(common, "permission-pull-requests", "write"),
             "tag" => common
           }
  end

  test "no job's own token may write but the refusal's, which opens an issue" do
    for {name, job} <-
          Map.to_list(release_jobs()) ++ Map.to_list(jobs(@pins)) ++ Map.to_list(jobs(@pin)) do
      writes = for {scope, "write"} <- Map.get(job, "permissions", %{}), do: scope
      expected = if name == "refuse", do: ["issues"], else: []
      assert writes == expected, "#{name} asks its token for #{inspect(writes)}"
    end

    for path <- [@pins, @pin | @release],
        do: assert(workflow(path)["permissions"] == %{}, Path.basename(path))
  end

  # A jq program sits between the shell's single quotes in a `run:`, so a quote mark in it ends
  # the quote. An odd number of them is a syntax error, which stopped the open job at its check of
  # the patch on the first release that ran it, after the step ran the command before it; an even
  # number can split the program with no error, and jq runs what is left of it. `bash -n` sees the
  # first. The second is a quote mark that closes a quote before a letter or opens one after a
  # letter ("file's", "steps' outputs"). The walk reads quotes, double quotes and comments as bash
  # does, and not a heredoc's body, `$(...)` inside double quotes, `$'...'` or `#` after `|`; a
  # step with one of those can be refused for nothing or let a split through.
  test "bash parses every run of every workflow, and no quote mark sits inside a word" do
    for path <- Path.wildcard(Path.join(@workflows, "*.{yml,yaml}")),
        {job, %{"steps" => steps}} <- jobs(path),
        step <- steps,
        script = step["run"],
        script != nil do
      where = "#{Path.basename(path)}, #{job}, #{step["name"] || "an unnamed step"}"
      {output, status} = System.cmd("bash", ["-n", "-c", script], stderr_to_stdout: true)

      assert status == 0, "#{where}: #{output}"
      assert quotes_in_words(script) == [], "#{where}: a quote mark inside a word ends a quote"
    end
  end

  test "a forced push is found in every form git takes it, and a plain push is not" do
    forced = [
      ~S(git push --force origin "HEAD:refs/heads/$BRANCH"),
      ~S(git push -f origin x),
      ~S(git push -uf origin x),
      ~S(git push origin "+HEAD:refs/heads/$BRANCH"),
      ~S(git push origin +main),
      ~S(git -C caller push --force-with-lease=refs/heads/x:abc origin x),
      "GIT_CONFIG_COUNT=1 \\\n  git push \\\n  --force origin x"
    ]

    plain = [
      ~S(git push origin "HEAD:refs/heads/$BRANCH"),
      ~S(git -c user.name="x[bot]" commit -q -m "Release a 1.0.0"),
      ~S(git push origin "HEAD:refs/heads/$BRANCH"; echo "--force is refused")
    ]

    assert Enum.reject(forced, &forced_push?/1) == []
    assert Enum.filter(plain, &forced_push?/1) == []
  end

  test "the walk of quotes finds a quote mark that splits a program, and nothing in valid shell" do
    # Each passes `bash -n`: the pairs split the program without a syntax error. "steps' " closes
    # before a space, which the walk lets pass; "jobs'" opens after a letter, which it finds.
    assert quotes_in_words("jq -en '\n  # the file's header and the job's name\n  true'") == [
             2,
             2
           ]

    assert quotes_in_words("jq -r '\n  # the steps' outputs, and the jobs' too\n  .a' f.json") ==
             [2]

    assert quotes_in_words(~S|echo "it's fine" # and it's a comment| <> "\n" <> ~S|echo don\'t|) ==
             []

    assert quotes_in_words("jq -en '\n  # no quote mark here\n  true' > /dev/null") == []
  end

  test "every input reaches a step through env:, never through ${{ }} in a run" do
    for path <- [@pins, @pin | @release],
        {name, job} <- jobs(path),
        step <- job["steps"],
        step["run"] do
      refute step["run"] =~ ~r/\$\{\{/, "#{Path.basename(path)}: #{name} has ${{ }} in a run"
    end
  end

  test "every action is pinned by a commit, with its tag in a comment" do
    for path <- [@pins, @pin | @release],
        line <- String.split(File.read!(path), "\n"),
        line =~ ~r/^\s*(-\s+)?uses:/ do
      assert line =~ ~r/uses: [\w.-]+\/[\w.\/-]+@[0-9a-f]{40} # v\d+\.\d+\.\d+$/,
             "#{Path.basename(path)}: #{String.trim(line)}"
    end
  end

  test "every checkout leaves no credentials behind" do
    for path <- [@pins, @pin | @release],
        {name, job} <- jobs(path),
        step <- job["steps"],
        action(step["uses"]) == "actions/checkout" do
      assert step["with"]["persist-credentials"] == false, "#{Path.basename(path)}: #{name}"
    end
  end

  # GitHub gives a job that its time limit ends the result `cancelled`, not `failure` (#1966).
  # `!cancelled()` reads the run, so it still leaves out a run that a person cancels.
  test "the refusal's issue follows the tag job, and opens when that job fails or reaches its " <>
         "time limit" do
    refuse = release_jobs()["refuse"]
    assert refuse["needs"] == "tag"

    assert refuse["if"] ==
             "${{ !cancelled() && (inputs.refused != '' || inputs.checks != 'success' || " <>
               "needs.tag.result == 'failure' || needs.tag.result == 'cancelled') }}"
  end

  test "the check of pins names no secret and no environment" do
    refute File.read!(@pins) =~ ~r/secrets\.|environment:/
  end

  test "release-pull-request.yml alone calls the release's stages, on a dispatch or a push to main" do
    callers =
      for path <- Path.wildcard(Path.join(@workflows, "*.{yml,yaml}")),
          File.read!(path) =~ ~r/uses:.*ehos-release[\w-]*\.yml/,
          do: Path.basename(path)

    assert callers == ["release-pull-request.yml"]

    caller = workflow(@caller)
    assert Map.keys(caller["on"]) == ["push", "workflow_dispatch"]
    assert caller["on"]["push"] == %{"branches" => ["main"]}
    assert caller["permissions"] == %{}
  end

  # On a `merged` that ends early, it runs exactly when `tag`, which reports a verdict, does not
  # (#1980). It is no called stage, so its keys are held here: no environment, secret or action.
  test "release-pull-request.yml opens an issue when merged fails or reaches its time limit " <>
         "before it decides" do
    report = jobs(@caller)["merged-fails"]

    assert report["needs"] == "merged"

    assert report["if"] ==
             "${{ !cancelled() && (needs.merged.result == 'failure' || " <>
               "needs.merged.result == 'cancelled') && (needs.merged.outputs.release != 'true' || " <>
               "needs.merged.outputs.refused == '') }}"

    assert jobs(@caller)["tag"]["if"] ==
             "${{ !cancelled() && needs.merged.outputs.release == 'true' && " <>
               "(needs.merged.result == 'success' || needs.merged.outputs.refused != '') }}"

    assert Enum.sort(Map.keys(report)) ==
             ["if", "name", "needs", "permissions", "runs-on", "steps", "timeout-minutes"]

    assert report["permissions"] == %{"issues" => "write"}
    assert [%{"env" => env, "run" => run} = step] = report["steps"]
    assert Enum.sort(Map.keys(step)) == ["env", "name", "run"]

    assert env == %{
             "GH_TOKEN" => "${{ github.token }}",
             "GH_REPO" => "${{ github.repository }}",
             "COMMIT" => "${{ inputs.commit || github.sha }}"
           }

    refute run =~ "${{"
    assert run =~ ~S([[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]])
    assert run =~ "app/github-actions"
    assert run =~ ~s(gh issue comment "$number")
    assert run =~ ~s(gh issue create --title "$title")
  end

  test "release-pull-request.yml calls each stage's workflow, passes the key by name to open and " <>
         "tag, and checks reads alone" do
    key = %{
      "RELEASE_APP_CLIENT_ID" => "${{ secrets.RELEASE_APP_CLIENT_ID }}",
      "RELEASE_APP_PRIVATE_KEY" => "${{ secrets.RELEASE_APP_PRIVATE_KEY }}"
    }

    stages = %{"contents" => "read", "pull-requests" => "read", "issues" => "write"}

    calls = Map.delete(jobs(@caller), "merged-fails")

    for {name, job} <- calls do
      {uses, secrets, permissions} =
        case name do
          "checks" ->
            {"./.github/workflows/ci.yml", nil,
             %{"contents" => "read", "pull-requests" => "read"}}

          "merged" ->
            {"./.github/workflows/ehos-release-merged.yml", nil, stages}

          keyed ->
            {"./.github/workflows/ehos-release-#{keyed}.yml", key, stages}
        end

      assert {job["uses"], job["secrets"], job["permissions"]} == {uses, secrets, permissions},
             name
    end

    assert Enum.sort(Map.keys(calls)) == ["checks", "merged", "open", "tag"]
    assert jobs(@caller)["tag"]["with"]["checks"] == "${{ needs.checks.result }}"

    for {name, job} <- calls,
        do: refute(Map.has_key?(job["with"], "stage"), "#{name} passes an input stage")
  end

  # T-50: a refresh is the stage open, which the caller runs in that mode for the action refresh.
  test "release-pull-request.yml passes refresh to open alone, true for the action refresh, " <>
         "and runs one open of a component at a time" do
    assert workflow(@caller)["on"]["workflow_dispatch"]["inputs"]["action"]["options"] ==
             ["open", "refresh", "tag"]

    open = jobs(@caller)["open"]
    assert open["if"] =~ "inputs.action == 'refresh'"
    assert open["with"]["refresh"] == "${{ inputs.action == 'refresh' }}"

    for {name, job} <- Map.delete(jobs(@caller), "merged-fails"),
        name != "open",
        do: refute(Map.has_key?(job["with"], "refresh"), "#{name} passes refresh")

    # Two refreshes of a component that overlap could push or describe an older main last. The
    # group is the workflow's: a refresh that waited in its commit's group first could still start
    # after a later one.
    refute Map.has_key?(open, "concurrency")

    assert workflow(@caller)["concurrency"] == %{
             "group" =>
               "${{ (inputs.action == 'open' || inputs.action == 'refresh') " <>
                 "&& format('release-open-{0}-{1}', github.ref, inputs.component) " <>
                 "|| format('release-{0}', inputs.commit || github.sha) }}",
             "cancel-in-progress" => false
           }
  end

  # T-50: the open job pushes a new branch and opens its pull request, or, in a refresh, reads the
  # one open pull request of the branch before the token and force-pushes over the head it read
  # alone. No other step forces a git push.
  test "a refresh reads the branch's open pull request before the token, and replaces its head " <>
         "alone" do
    steps = release_jobs()["open"]["steps"]
    by_name = Map.new(steps, &{&1["name"], &1})

    assert before_token("open") =~ "pulls?state=open&base=main&head="

    # A run started again keeps its first commit: it refuses a branch on a main its commit lacks.
    assert before_token("open") =~
             ~S|parent=$(gh api "repos/$GITHUB_REPOSITORY/commits/$head" --jq '.parents[0].sha')|

    assert before_token("open") =~ ~S(compare/$parent...$GITHUB_SHA)

    assert before_token("open") =~
             ~S(if [ "$status" != "ahead" ] && [ "$status" != "identical" ]; then)

    # Every check before the token runs in both modes: a step the refresh skipped would let the
    # App push a patch nobody checked.
    moded = for step <- steps_before_token("open"), step["if"] != nil, do: step["name"]

    assert moded == [
             "The release branch is new, or its merged pull request's",
             "The release branch has one open pull request to refresh"
           ]

    assert Enum.map(
             [
               "The release branch is new, or its merged pull request's",
               "The release branch has one open pull request to refresh",
               "Push the release branch and open its pull request",
               "Force-push the release branch and update its pull request"
             ],
             &by_name[&1]["if"]
           ) == [
             "${{ !inputs.refresh }}",
             "inputs.refresh",
             "${{ !inputs.refresh }}",
             "inputs.refresh"
           ]

    forced =
      for {name, job} <- release_jobs(),
          step <- job["steps"],
          run = step["run"],
          run != nil and forced_push?(run),
          do: {name, step["name"]}

    # ehos-tools#1996: the push of a new release replaces a branch only at the head the check
    # before the token read, and creates one only where none exists.
    assert forced == [
             {"open", "Push the release branch and open its pull request"},
             {"open", "Force-push the release branch and update its pull request"}
           ]

    assert by_name["Push the release branch and open its pull request"]["run"] =~
             ~S(git push --force-with-lease="refs/heads/$BRANCH:${LEASE:-}" origin "HEAD:refs/heads/$BRANCH")

    assert by_name["Force-push the release branch and update its pull request"]["run"] =~
             ~S(git push --force-with-lease="refs/heads/$BRANCH:$HEAD_SHA" origin "HEAD:refs/heads/$BRANCH")
  end

  test "the tag job refuses a run that is not on main, and a release that leaves out a version " <>
         "file, before the token" do
    assert before_token("tag") =~ ~s([ "$GITHUB_REF" = "refs/heads/main" ] || refuse)

    assert before_token("tag") =~
             "all($comp.version_files[]; .path as $p | want == null or any($files[]"
  end

  test "both checks read each version line's project in a component with a tag project " <>
         "(T-38, T-40)" do
    for job <- ["open", "tag"] do
      assert before_token(job) =~ "tag_project",
             "the #{job} job does not read the component's tag project before the token"

      assert before_token(job) =~ ~r/\.project as \$project \| first\(\$added\[\]/,
             "the #{job} job does not read each version line's project before the token"

      assert before_token(job) =~ "def below($new):",
             "the #{job} job does not hold each version above the one it replaces"
    end
  end

  # A release removes its fragments and adds its notes, which say the same: git, left to find
  # renames, reports notes like a removed fragment as renamed, and a list of the added files leaves
  # them out.
  @tag :tmp_dir
  test "the open job lists the notes it adds, also when they read like a fragment it removes",
       %{tmp_dir: repo} do
    command =
      "git diff --cached" <> between(before_token("open"), "added=$(git diff --cached", " \\\n")

    # changie writes a body of several lines into the notes as one item, whose later lines are
    # indented as in the fragment.
    body = [
      "The installer writes the health check into a new project.",
      "It writes the runtime configuration from the variables of the installation.",
      "It writes the license, and a second run changes nothing in the project."
    ]

    git!(repo, ["init", "--quiet", "--initial-branch=main"])
    fragment = Path.join(repo, ".changes/unreleased/shop-Added-1.yaml")
    File.mkdir_p!(Path.dirname(fragment))

    File.write!(
      fragment,
      Enum.join(
        ["project: shop", "kind: Added", "body: |-" | Enum.map(body, &("  " <> &1))],
        "\n"
      )
    )

    git!(repo, ["add", "--all"])

    git!(repo, [
      "-c",
      "user.name=Test",
      "-c",
      "user.email=test@example.com",
      "commit",
      "--quiet",
      "-m",
      "a fragment"
    ])

    File.rm!(fragment)
    notes = Path.join(repo, ".changes/shop/0.5.0.md")
    File.mkdir_p!(Path.dirname(notes))

    File.write!(
      notes,
      Enum.join(
        ["## 0.5.0", "### Added", "- " <> hd(body) | Enum.map(tl(body), &("  " <> &1))],
        "\n"
      )
    )

    git!(repo, ["add", "--all"])

    assert git!(repo, ["diff", "--cached", "-M", "--name-status"]) =~ ~r/^R\d+\t/

    assert System.cmd("bash", ["--noprofile", "--norc", "-eo", "pipefail", "-c", command],
             cd: repo,
             env: [{"BASH_ENV", nil}],
             stderr_to_stdout: true
           ) == {".changes/shop/0.5.0.md\0", 0}
  end

  @plain_shop %{
    "tag_prefix" => "v",
    "changie_projects" => ["shop"],
    "changelogs" => ["packages/shop/CHANGELOG.md"],
    "version_files" => [
      %{"path" => "packages/shop/mix.exs", "line" => ~s(  @version "{version}")}
    ]
  }

  describe "the open job's check of the patch, run on a patch of a checkout" do
    # ehos-tools#1614: under .changes/, a release removes the fragments of the projects it moves
    # and adds their notes at the versions it moves them to, and nothing else.
    @tag :tmp_dir
    test "passes a release that removes its fragments and adds its notes, and refuses any other " <>
           "change under .changes/",
         %{tmp_dir: dir} do
      assert open_patch(dir, "release", @plain_shop, &release/1) == :pass

      # Git quotes a name with a byte outside ASCII unless it writes names NUL-separated
      # (ehos-tools#1623).
      assert open_patch(
               dir,
               "outside_ascii",
               @plain_shop,
               released_and(&File.rm!(Path.join(&1, ".changes/unreleased/shop-Zürich.yaml")))
             ) == :pass

      for {name, change} <- [
            released_notes_deleted: &File.rm!(Path.join(&1, ".changes/shop/0.4.0.md")),
            released_notes_changed: &File.write!(Path.join(&1, ".changes/shop/0.4.0.md"), "x\n"),
            another_fragment: &File.rm!(Path.join(&1, ".changes/unreleased/shop_ui-b.yaml")),
            fragment_without_project: &File.rm!(Path.join(&1, ".changes/unreleased/a.yaml")),
            yml_fragment: &File.rm!(Path.join(&1, ".changes/unreleased/shop-c.yml")),
            fragment_changed:
              &File.write!(Path.join(&1, ".changes/unreleased/shop-d.yaml"), "x\n"),
            fragment_added: &write!(&1, ".changes/unreleased/shop-e.yaml"),
            header_left: &write!(&1, ".changes/unreleased/ehos-release-shop.md"),
            template_changed: &File.write!(Path.join(&1, ".changes/header.tpl.md"), "x\n"),
            notes_at_another_version: &write!(&1, ".changes/shop/0.6.0.md"),
            notes_of_another_project: &write!(&1, ".changes/shop_ui/0.5.0.md"),
            # bash's read trims a tab at either end of the last field it splits on tabs.
            tab_before_changes: &write!(&1, "\t.changes/shop/0.7.0.md"),
            tab_after_changelog: &write!(&1, "packages/shop/CHANGELOG.md\t"),
            newline_in_fragment:
              &File.rename!(
                Path.join(&1, ".changes/unreleased/shop-d.yaml"),
                Path.join(&1, ".changes/unreleased/shop-d\n.yaml")
              )
          ] do
        assert open_patch(dir, Atom.to_string(name), @plain_shop, released_and(change)) ==
                 :refused,
               "#{name}"
      end
    end

    @tag :tmp_dir
    test "reads a fragment's project by the longest project of the component its name starts " <>
           "with, and moves only the projects whose notes a component with a tag project adds",
         %{tmp_dir: dir} do
      tagged = %{
        "tag_prefix" => "v",
        "tag_project" => "shop",
        "changie_projects" => ["shop", "shop-ui"],
        "changelogs" => ["packages/shop/CHANGELOG.md"],
        "version_files" => [
          %{
            "path" => "packages/shop/mix.exs",
            "line" => ~s(  @version "{version}"),
            "project" => "shop"
          }
        ]
      }

      assert open_patch(dir, "own", tagged, &release/1) == :pass

      assert open_patch(
               dir,
               "hyphen",
               tagged,
               released_and(&File.rm!(Path.join(&1, ".changes/unreleased/shop-ui-x.yaml")))
             ) == :refused

      assert open_patch(
               dir,
               "outside",
               tagged,
               released_and(&write!(&1, ".changes/other/1.0.0.md"))
             ) == :refused
    end
  end

  @head String.duplicate("a", 40)
  @other String.duplicate("b", 40)

  describe "the open job's check of a release branch that exists, run with a stand-in gh" do
    # ehos-tools#1996: a release merged and not tagged leaves its branch, and the next open of the
    # same version takes it over. Only a branch whose head a merged pull request into main from
    # this repository holds, with no open pull request, is taken over.
    @tag :tmp_dir
    test "creates a branch that does not exist, and replaces one whose head a merged pull " <>
           "request holds",
         %{tmp_dir: dir} do
      assert branch_check(dir, "new", nil, []) == {:pass, ""}

      assert branch_check(dir, "merged", @head, [pull("closed", @head, merged: true)]) ==
               {:pass, @head}

      # A pull request closed before, then one merged from the same branch.
      assert branch_check(dir, "closed_then_merged", @head, [
               pull("closed", @other),
               pull("closed", @head, merged: true)
             ]) == {:pass, @head}
    end

    @tag :tmp_dir
    test "refuses a branch with an open pull request, with a commit the merged pull request did " <>
           "not have, or with no merged pull request of this repository into main",
         %{tmp_dir: dir} do
      for {name, pulls} <- [
            open: [pull("open", @head)],
            open_after_merged: [pull("closed", @head, merged: true), pull("open", @head)],
            commit_after_merge: [pull("closed", @other, merged: true)],
            no_pull_request: [],
            closed_unmerged: [pull("closed", @head)],
            from_a_fork: [pull("closed", @head, merged: true, repo: "someone/ehos-tools")],
            into_another_base: [pull("closed", @head, merged: true, base: "next")]
          ] do
        assert {:refused, _output} = branch_check(dir, Atom.to_string(name), @head, pulls),
               "#{name}"
      end

      assert {:refused, output} = branch_check(dir, "unreadable_branch", :unreadable, [])
      assert output =~ "cannot be read"

      assert {:refused, output} = branch_check(dir, "unreadable_pulls", @head, :unreadable)
      assert output =~ "cannot be read"
    end

    @tag :tmp_dir
    test "the push creates the branch only where none exists, and replaces it only at the head " <>
           "the check read",
         %{tmp_dir: dir} do
      origin = Path.join(dir, "origin.git")
      work = Path.join(dir, "work")
      git!(dir, ["init", "--quiet", "--bare", origin])
      git!(dir, ["clone", "--quiet", origin, work])

      git!(
        work,
        ~w(-c user.name=Test -c user.email=test@example.com commit --quiet --allow-empty -m one)
      )

      git!(work, ["push", "--quiet", "origin", "HEAD:refs/heads/release/shop-0.5.0"])
      left = git!(work, ["rev-parse", "HEAD"])

      git!(
        work,
        ~w(-c user.name=Test -c user.email=test@example.com commit --quiet --allow-empty -m two)
      )

      assert push(work, "") == :refused
      assert push(work, String.duplicate("0", 40)) == :refused
      assert push(work, left) == :pass

      # A lease read before another push moved the branch.
      git!(
        work,
        ~w(-c user.name=Test -c user.email=test@example.com commit --quiet --allow-empty -m three)
      )

      assert push(work, left) == :refused
      assert git!(work, ["ls-remote", "origin", "refs/heads/release/shop-0.6.0"]) == ""
      assert push(work, "", "release/shop-0.6.0") == :pass
    end
  end

  defp pull(state, sha, opts \\ []) do
    %{
      "state" => state,
      "merged_at" => if(opts[:merged], do: "2026-12-31T10:00:00Z"),
      "base" => %{"ref" => Keyword.get(opts, :base, "main")},
      "head" => %{
        "ref" => "release/shop-0.5.0",
        "sha" => sha,
        "repo" => %{"full_name" => Keyword.get(opts, :repo, "EmpoweredHouse/ehos-tools")}
      }
    }
  end

  # The open job's step that reads the release branch, run as the workflow holds it, with a gh
  # that answers the branch's head (`nil` when it does not exist) and its pull requests, split
  # over two pages as `--paginate` gives them. `{:pass, lease}` gives the head the push may
  # replace, "" when the branch must not exist.
  defp branch_check(dir, name, head, pulls) do
    root = Path.join(dir, name)
    bin = Path.join(root, "bin")
    File.mkdir_p!(bin)
    File.write!(Path.join(root, "branch"), branch_answer(head))
    File.write!(Path.join(root, "pulls"), pulls_answer(pulls))
    File.write!(Path.join(root, "github_env"), "")
    gh = Path.join(bin, "gh")

    File.write!(gh, """
    #!/bin/bash
    for arg in "$@"; do
      case "$arg" in
        */branches/*) answer="$FAKE/branch" ;;
        */pulls\?*) answer="$FAKE/pulls" ;;
      esac
    done
    read -r first < "$answer"
    if [ "$first" = "fail" ]; then tail -n +2 "$answer" >&2; exit 1; fi
    cat "$answer"
    """)

    File.chmod!(gh, 0o755)

    step =
      Enum.find(
        release_jobs()["open"]["steps"],
        &(&1["name"] == "The release branch is new, or its merged pull request's")
      )

    case System.cmd("bash", ["--noprofile", "--norc", "-c", step["run"]],
           env: [
             {"BASH_ENV", nil},
             {"PATH", bin <> ":" <> System.get_env("PATH")},
             {"FAKE", root},
             {"GITHUB_ENV", Path.join(root, "github_env")},
             {"GITHUB_REPOSITORY", "EmpoweredHouse/ehos-tools"},
             {"GITHUB_REPOSITORY_OWNER", "EmpoweredHouse"},
             {"BRANCH", "release/shop-0.5.0"}
           ],
           stderr_to_stdout: true
         ) do
      {_output, 0} ->
        ["LEASE=" <> lease] =
          root |> Path.join("github_env") |> File.read!() |> String.split("\n", trim: true)

        {:pass, lease}

      {output, 1} ->
        assert output =~ "::error::", output
        {:refused, output}

      {output, status} ->
        flunk("the step exited with #{status}: #{output}")
    end
  end

  defp branch_answer(nil), do: "fail\ngh: Not Found (HTTP 404)\n"
  defp branch_answer(:unreadable), do: "fail\ngh: Server Error (HTTP 500)\n"
  defp branch_answer(head), do: JSON.encode!(%{"commit" => %{"sha" => head}})

  defp pulls_answer(:unreadable), do: "fail\ngh: Server Error (HTTP 502)\n"

  defp pulls_answer(pulls) do
    {first, second} = Enum.split(pulls, 1)
    JSON.encode!(first) <> JSON.encode!(second)
  end

  # The open job's push, as the workflow holds it, of `work`'s HEAD to `branch` in its origin.
  defp push(work, lease, branch \\ "release/shop-0.5.0") do
    [line] =
      Regex.run(
        ~r/^\s*git push --force-with-lease=.*$/m,
        Enum.find(
          release_jobs()["open"]["steps"],
          &(&1["name"] == "Push the release branch and open its pull request")
        )["run"]
      )

    case System.cmd("bash", ["--noprofile", "--norc", "-c", "set -euo pipefail; " <> line],
           cd: work,
           env: [{"BASH_ENV", nil}, {"BRANCH", branch}, {"LEASE", lease}],
           stderr_to_stdout: true
         ) do
      {_output, 0} ->
        :pass

      {output, _status} ->
        assert output =~ "stale info", output
        :refused
    end
  end

  # A release of shop 0.5.0, as the open stage writes it: its fragments removed, its notes added,
  # its changelog and version line written.
  defp release(checkout) do
    File.rm!(Path.join(checkout, ".changes/unreleased/shop-a.yaml"))
    write!(checkout, ".changes/shop/0.5.0.md")
    File.write!(Path.join(checkout, "packages/shop/CHANGELOG.md"), "# Changelog\n\n## 0.5.0\n")
    File.write!(Path.join(checkout, "packages/shop/mix.exs"), ~s(  @version "0.5.0"\n))
    true
  end

  defp released_and(change) do
    fn checkout ->
      release(checkout)
      change.(checkout)
    end
  end

  defp write!(checkout, path) do
    file = Path.join(checkout, path)
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, "#{path}\n")
    true
  end

  # The open job's step that checks the patch, run as the workflow holds it, in a checkout of
  # main with `component`: the patch is the change `change` makes to a copy of it, written as the
  # open stage writes it (EhosRelease.GitImpl.patch/1).
  defp open_patch(dir, name, component, change) do
    root = Path.join(dir, name)
    caller = Path.join(root, "caller")
    work = Path.join(root, "work")
    temp = Path.join(root, "runner")

    files = %{
      ".github/ehos-release.json" => JSON.encode!(%{"components" => %{"shop" => component}}),
      "packages/shop/mix.exs" => ~s(  @version "0.4.0"\n),
      "packages/shop/CHANGELOG.md" => "# Changelog\n",
      ".changes/header.tpl.md" => "# Changelog\n",
      ".changes/shop/0.4.0.md" => "## 0.4.0\n",
      ".changes/unreleased/shop-a.yaml" => "project: shop\n",
      ".changes/unreleased/shop-c.yml" => "project: shop\n",
      ".changes/unreleased/shop-d.yaml" => "project: shop\n",
      ".changes/unreleased/shop-Zürich.yaml" => "project: shop\n",
      ".changes/unreleased/a.yaml" => "project: shop\n",
      ".changes/unreleased/shop_ui-b.yaml" => "project: shop_ui\n",
      ".changes/unreleased/shop-ui-x.yaml" => "project: shop-ui\n"
    }

    for {path, text} <- files do
      File.mkdir_p!(Path.dirname(Path.join(caller, path)))
      File.write!(Path.join(caller, path), text)
    end

    git!(caller, ["init", "--quiet", "--initial-branch=main"])
    git!(caller, ["add", "--all"])
    git!(caller, ~w(-c user.name=Test -c user.email=test@example.com commit --quiet -m main))
    git!(root, ["clone", "--quiet", caller, work])
    change.(work)
    git!(work, ["add", "--all"])

    patch =
      git!(work, ~w(diff --cached --binary --no-renames --no-ext-diff --no-textconv)) <> "\n"

    File.mkdir_p!(Path.join(temp, "release"))
    File.write!(Path.join(temp, "release/release.patch"), patch)

    step =
      Enum.find(
        release_jobs()["open"]["steps"],
        &(&1["name"] == "The patch changes the release's files alone")
      )

    case System.cmd("bash", ["--noprofile", "--norc", "-c", step["run"]],
           cd: caller,
           env: [
             {"BASH_ENV", nil},
             {"COMPONENT", "shop"},
             {"VERSION", "0.5.0"},
             {"RUNNER_TEMP", temp}
           ],
           stderr_to_stdout: true
         ) do
      {_output, 0} ->
        :pass

      {output, 1} ->
        assert output =~ "::error::", output
        :refused

      {output, status} ->
        flunk("the step exited with #{status}: #{output}")
    end
  end

  @version ~s(  @version "{version}")

  describe "the keyed jobs' checks of version lines, run with jq (T-38)" do
    @tagged %{
      "tag_project" => "shop",
      "changie_projects" => ~w(shop shop_ui shop_api),
      "changelogs" => ["packages/shop/CHANGELOG.md"],
      "version_files" =>
        for project <- ~w(shop shop_ui shop_api) do
          %{
            "path" => "packages/#{project}/mix.exs",
            "line" => ~s(  @version "{version}"),
            "project" => project
          }
        end
    }

    test "the tag job passes each released project's version moved up, and refuses one moved " <>
           "back, kept, written with a leading zero, or of a project it does not release" do
      passes = &(tag_check(@tagged, "0.5.0", &1) == :pass)

      assert passes.(tagged_files("0.2.0", "0.2.1"))
      assert passes.(tagged_files("0.2.1-dev", "0.2.1"))
      refute passes.(tagged_files("0.2.0", "0.1.9"))
      refute passes.(tagged_files("0.2.0", "0.2.0"))
      refute passes.(tagged_files("0.2.0", "0.02.1"))

      refute passes.(
               tagged_files("0.2.0", "0.2.1") ++ [version_file("shop_api", "0.9.0", "1.0.0")]
             )

      refute passes.(Enum.reject(tagged_files("0.2.0", "0.2.1"), &(&1["filename"] =~ "shop/")))
    end

    # GitHub lists notes that read like the fragment the release removes as that fragment
    # renamed (ehos-tools#1610).
    test "the tag job passes notes GitHub lists as a fragment renamed, and refuses any other " <>
           "rename" do
      renamed = fn files, from ->
        Enum.map(files, fn
          %{"filename" => ".changes/shop/0.5.0.md"} = notes ->
            Map.merge(notes, %{"status" => "renamed", "previous_filename" => from})

          file ->
            file
        end)
      end

      assert tag_check(
               @tagged,
               "0.5.0",
               renamed.(tagged_files("0.2.0", "0.2.1"), ".changes/unreleased/shop-a.yaml")
             ) ==
               :pass

      assert tag_check(@tagged, "0.5.0", renamed.(tagged_files("0.2.0", "0.2.1"), "lib/shop.ex")) ==
               :refused

      version_file =
        Map.merge(version_file("shop_ui", "0.2.0", "0.2.1"), %{
          "status" => "renamed",
          "previous_filename" => ".changes/unreleased/shop_ui-b.yaml"
        })

      assert tag_check(
               @tagged,
               "0.5.0",
               [
                 version_file
                 | Enum.reject(tagged_files("0.2.0", "0.2.1"), &(&1["filename"] =~ "shop_ui/"))
               ]
             ) == :refused
    end

    # ehos-tools#1614: under .changes/, a release removes the fragments of the projects it moves
    # and adds their notes at the versions it moves them to, and nothing else.
    test "the tag job allows under .changes/ only the fragments the release removes and the " <>
           "notes it adds" do
      files =
        tagged_files("0.2.0", "0.2.1") ++
          [
            change(".changes/unreleased/shop-a.yaml", "removed"),
            change(".changes/unreleased/shop_ui-b.yaml", "removed")
          ]

      assert tag_check(@tagged, "0.5.0", files) == :pass

      for {name, status} <- [
            {".changes/shop/0.4.0.md", "removed"},
            {".changes/shop/0.4.0.md", "modified"},
            {".changes/unreleased/shop_api-a.yaml", "removed"},
            {".changes/unreleased/other-a.yaml", "removed"},
            {".changes/unreleased/a.yaml", "removed"},
            {".changes/unreleased/shop-c.yml", "removed"},
            {".changes/unreleased/shop-d.yaml", "modified"},
            {".changes/unreleased/shop-d.yaml", "changed"},
            {".changes/unreleased/shop-e.yaml", "added"},
            {".changes/unreleased/ehos-release-shop.md", "added"},
            {".changes/header.tpl.md", "modified"},
            {".changes/other/1.0.0.md", "added"},
            {".changes/shop/../1.0.0.md", "added"}
          ] do
        assert tag_check(@tagged, "0.5.0", files ++ [change(name, status)]) == :refused,
               "#{name} #{status}"
      end
    end

    test "the tag job refuses notes renamed from the fragment of a project it does not move" do
      renamed =
        Enum.map(tagged_files("0.2.0", "0.2.1"), fn
          %{"filename" => ".changes/shop/0.5.0.md"} = notes ->
            Map.merge(notes, %{
              "status" => "renamed",
              "previous_filename" => ".changes/unreleased/shop_api-a.yaml"
            })

          file ->
            file
        end)

      assert tag_check(@tagged, "0.5.0", renamed) == :refused
    end

    test "the tag job reads a fragment's project by the longest project key its name starts with" do
      component = Map.update!(@tagged, "changie_projects", &(&1 ++ ["shop-ui"]))
      files = tagged_files("0.2.0", "0.2.1")

      assert tag_check(
               component,
               "0.5.0",
               files ++ [change(".changes/unreleased/shop-x.yaml", "removed")]
             ) ==
               :pass

      assert tag_check(
               component,
               "0.5.0",
               files ++ [change(".changes/unreleased/shop-ui-x.yaml", "removed")]
             ) ==
               :refused
    end

    test "the tag job holds a component without a tag project to one version, moved up" do
      plain = %{
        @tagged
        | "version_files" => Enum.map(@tagged["version_files"], &Map.delete(&1, "project"))
      }

      plain = Map.delete(plain, "tag_project")

      files = fn api ->
        [
          notes("shop", "0.5.0"),
          version_file("shop", "0.4.0", "0.5.0"),
          version_file("shop_ui", "0.4.0", "0.5.0"),
          version_file("shop_api", api, "0.5.0")
        ]
      end

      assert tag_check(plain, "0.5.0", files.("0.4.0")) == :pass
      assert tag_check(plain, "0.5.0", files.("0.9.0")) == :refused

      assert tag_check(plain, "0.5.0", files.("0.4.0") ++ [notes("shop_ui", "0.5.0")]) == :pass
      assert tag_check(plain, "0.5.0", files.("0.4.0") ++ [notes("shop", "0.6.0")]) == :refused
    end

    test "the open job passes a version line moved up, and refuses one moved back or kept" do
      ui = fn from, to -> open_check(@tagged, [{@version, from, to}], [{"shop_ui", to}]) end

      assert ui.("0.2.0", "0.2.1") == :pass
      assert ui.("0.19.1-dev", "0.19.1") == :pass
      assert ui.("0.2.0", "0.2.0") == :refused
      assert ui.("0.10.0", "0.9.0") == :refused
    end
  end

  describe "a file with two projects' lines, with jq (T-40)" do
    @requirement ~s(  @shop_requirement "~> {version}")
    @requirements Map.update!(
                    @tagged,
                    "version_files",
                    &(&1 ++
                        [
                          %{
                            "path" => "packages/shop_ui/mix.exs",
                            "line" => ~s(  @shop_requirement "~> {version}"),
                            "project" => "shop"
                          }
                        ])
                  )

    # Each line moved to its own project's version passes; a line of a project the release
    # leaves out, a requirement it leaves behind, or one moved back is refused.
    test "the tag job holds each line to its own project's version" do
      check = &tag_check(@requirements, "0.5.0", &1)

      both = [
        notes("shop", "0.5.0"),
        notes("shop_ui", "0.2.1"),
        version_file("shop", "0.4.0", "0.5.0")
      ]

      alone = [notes("shop", "0.5.0"), version_file("shop", "0.4.0", "0.5.0")]

      assert check.(
               both ++ [ui_file([{@version, "0.2.0", "0.2.1"}, {@requirement, "0.4.0", "0.5.0"}])]
             ) ==
               :pass

      assert check.(alone ++ [ui_file([{@requirement, "0.4.0", "0.5.0"}])]) == :pass

      assert check.(
               alone ++
                 [ui_file([{@version, "0.2.0", "0.2.1"}, {@requirement, "0.4.0", "0.5.0"}])]
             ) ==
               :refused

      assert check.(alone) == :refused
      assert check.(both ++ [ui_file([{@version, "0.2.0", "0.2.1"}])]) == :refused
      assert check.(alone ++ [ui_file([{@requirement, "0.6.0", "0.5.0"}])]) == :refused
    end

    # Each line moved to its own project's version passes; a line of a project the release
    # leaves out, a requirement it leaves behind, or one moved back is refused.
    test "the open job holds each line to its own project's version" do
      both = [{"shop", "0.5.0"}, {"shop_ui", "0.2.1"}]
      alone = [{"shop", "0.5.0"}]

      assert open_check(
               @requirements,
               [{@version, "0.2.0", "0.2.1"}, {@requirement, "0.4.0", "0.5.0"}],
               both
             ) ==
               :pass

      assert open_check(@requirements, [{@requirement, "0.4.0", "0.5.0"}], alone) == :pass

      assert open_check(
               @requirements,
               [{@version, "0.2.0", "0.2.1"}, {@requirement, "0.4.0", "0.5.0"}],
               alone
             ) ==
               :refused

      assert open_check(@requirements, [{@version, "0.2.0", "0.2.1"}], both) == :refused
      assert open_check(@requirements, [{@requirement, "0.6.0", "0.5.0"}], alone) == :refused
      assert open_check(@requirements, [], [{"shop_api", "0.9.1"}]) == :untouched
    end

    # A line of the file that starts with "-- " or "++ " shows in the diff as "--- " or "+++ ",
    # as the header does: it is a change all the same.
    test "the open job counts a changed line that looks like the diff's header" do
      change = [{@requirement, "0.4.0", "0.5.0"}]

      assert open_check(@requirements, change, [{"shop", "0.5.0"}]) == :pass

      assert open_check(@requirements, change, [{"shop", "0.5.0"}], ["--- old", "+++ evil"]) ==
               :refused
    end

    # Overlapping templates count "v0.4.0-x" for both, which left room for one removed line that
    # is neither; each removed line must be a version line of a moved project.
    test "the open job refuses a removed line that is no version line, where two lines' " <>
           "templates overlap" do
      overlapping =
        Map.put(@tagged, "version_files", [
          %{"path" => "packages/shop_ui/mix.exs", "line" => "v{version}", "project" => "shop"},
          %{"path" => "packages/shop_ui/mix.exs", "line" => "v{version}-x", "project" => "shop"}
        ])

      assert open_check(overlapping, [], [{"shop", "0.5.0"}], [
               "-v0.4.0-x",
               "-evil",
               "+v0.5.0",
               "+v0.5.0-x"
             ]) ==
               :refused
    end

    test "the tag job refuses a removed line that is no version line, where two lines' " <>
           "templates overlap" do
      overlapping =
        Map.put(@tagged, "version_files", [
          %{"path" => "packages/shop_ui/mix.exs", "line" => "v{version}", "project" => "shop"},
          %{"path" => "packages/shop_ui/mix.exs", "line" => "v{version}-x", "project" => "shop"}
        ])

      ui = %{
        "filename" => "packages/shop_ui/mix.exs",
        "status" => "modified",
        "patch" => "@@ -1,2 +1,2 @@\n-v0.4.0-x\n-evil\n+v0.5.0\n+v0.5.0-x"
      }

      assert tag_check(overlapping, "0.5.0", [notes("shop", "0.5.0"), ui]) == :refused
    end

    test "the open job holds a component without a tag project to one version, moved up" do
      plain =
        @tagged
        |> Map.delete("tag_project")
        |> Map.update!("version_files", fn files ->
          Enum.map(files, &Map.delete(&1, "project"))
        end)

      assert open_check(plain, [{@version, "0.4.0", "0.5.0"}], []) == :pass
      assert open_check(plain, [{@version, "0.4.0", "0.4.1"}], []) == :refused
      assert open_check(plain, [{@version, "0.6.0", "0.5.0"}], []) == :refused
    end
  end

  # shop_ui's `mix.exs` in the pull request, as GitHub lists it: each line's old and new version.
  defp ui_file(changes) do
    %{
      "filename" => "packages/shop_ui/mix.exs",
      "status" => "modified",
      "patch" => Enum.join(["@@ -1,2 +1,2 @@" | lines(changes)], "\n")
    }
  end

  defp lines(changes) do
    Enum.flat_map(changes, fn {line, from, to} ->
      [
        "-" <> String.replace(line, "{version}", from),
        "+" <> String.replace(line, "{version}", to)
      ]
    end)
  end

  defp tagged_files(ui_from, ui_to) do
    [
      notes("shop", "0.5.0"),
      notes("shop_ui", ui_to),
      version_file("shop", "0.4.0", "0.5.0"),
      version_file("shop_ui", ui_from, ui_to)
    ]
  end

  defp change(name, status), do: %{"filename" => name, "status" => status, "patch" => "x"}

  defp notes(project, version),
    do: %{"filename" => ".changes/#{project}/#{version}.md", "status" => "added", "patch" => "+x"}

  defp version_file(project, from, to) do
    %{
      "filename" => "packages/#{project}/mix.exs",
      "status" => "modified",
      "patch" => "@@ -1 +1 @@\n-  @version \"#{from}\"\n+  @version \"#{to}\""
    }
  end

  # The tag job's jq program over the pull request's files, as the workflow holds it.
  defp tag_check(component, version, files) do
    program =
      between(before_token("tag"), ~s(--argjson cfg "$config" '), ~s(' "$RUNNER_TEMP/files.json"))

    config = JSON.encode!(%{"components" => %{"c" => component}})
    file = Path.join(System.tmp_dir!(), "files-#{System.unique_integer([:positive])}.json")
    File.write!(file, JSON.encode!(files))

    try do
      jq([
        "-e",
        "--arg",
        "c",
        "c",
        "--arg",
        "v",
        version,
        "--argjson",
        "cfg",
        config,
        program,
        file
      ])
    after
      File.rm(file)
    end
  end

  # The open job's two jq programs over shop_ui's staged diff: the lines the release moves, from
  # the notes it adds, then the check of the diff against them. `:untouched` when it moves none.
  defp open_check(component, changes, added, extra \\ []) do
    job = before_token("open")

    moves =
      between(
        job,
        ~s(--arg p "$path" --arg v "$VERSION" --argjson added "$added" --slurpfile cfg "$config" '),
        "')\n"
      )

    check =
      between(job, ~s(jq -en --argjson moved "$moved" --arg diff "$diff" '), "' > /dev/null")

    path = "packages/shop_ui/mix.exs"
    config = Path.join(System.tmp_dir!(), "config-#{System.unique_integer([:positive])}.json")
    File.write!(config, JSON.encode!(%{"components" => %{"c" => component}}))
    added = JSON.encode!(Enum.map(added, fn {p, v} -> %{"p" => p, "v" => v} end))

    diff =
      Enum.join(
        ["--- a/#{path}", "+++ b/#{path}", "@@ -1,2 +1,2 @@" | lines(changes) ++ extra],
        "\n"
      )

    try do
      {moved, 0} =
        System.cmd("jq", [
          "-nc",
          "--arg",
          "c",
          "c",
          "--arg",
          "p",
          path,
          "--arg",
          "v",
          "0.5.0",
          "--argjson",
          "added",
          added,
          "--slurpfile",
          "cfg",
          config,
          moves
        ])

      case String.trim(moved) do
        "[]" -> :untouched
        moved -> jq(["-en", "--argjson", "moved", moved, "--arg", "diff", diff, check])
      end
    after
      File.rm(config)
    end
  end

  # The lines where a single quote opens a quote of the shell after a letter, or closes one before
  # a letter, read as bash reads quotes: none inside double quotes or a comment, `\'` escaped
  # outside.
  defp quotes_in_words(script), do: quotes(String.graphemes(script), :plain, nil, 1, [])

  defp quotes([], _state, _last, _line, found), do: Enum.reverse(found)

  defp quotes([c | rest], state, last, line, found) do
    line = if c == "\n", do: line + 1, else: line
    {state, delimiter?} = quote_state(state, c, last)

    in_word? =
      delimiter? and
        ((state == :single and letter?(last)) or (state == :plain and letter?(List.first(rest))))

    found = if in_word?, do: [line | found], else: found
    quotes(rest, state, c, line, found)
  end

  defp quote_state(:plain, "'", last) when last != "\\", do: {:single, true}
  defp quote_state(:plain, "\"", last) when last != "\\", do: {:double, false}

  defp quote_state(:plain, "#", last) when last in [nil, " ", "\n", "\t", ";", "("],
    do: {:comment, false}

  defp quote_state(:single, "'", _last), do: {:plain, true}
  defp quote_state(:double, "\"", last) when last != "\\", do: {:plain, false}
  defp quote_state(:comment, "\n", _last), do: {:plain, false}
  defp quote_state(state, _c, _last), do: {state, false}

  defp letter?(nil), do: false
  defp letter?(c), do: c =~ ~r/\A\p{L}\z/u

  defp between(text, from, to) do
    [_before, rest] = String.split(text, from, parts: 2)
    [program, _after] = String.split(rest, to, parts: 2)
    program
  end

  defp git!(repo, args) do
    {output, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)
    String.trim(output)
  end

  defp jq(args) do
    case System.cmd("jq", args, stderr_to_stdout: true) do
      {_output, 0} -> :pass
      {_output, 1} -> :refused
      {output, status} -> flunk("jq exited with #{status}: #{output}")
    end
  end

  # A job that holds the key uses the allowed actions alone, and runs no program that runs other
  # code.
  defp assert_keyed_steps(name, steps) do
    for step <- steps, step["uses"] do
      assert action(step["uses"]) in @keyed_actions, "#{name}: #{step["uses"]}"
    end

    for step <- steps, step["run"], pattern <- @not_in_keyed_runs do
      refute step["run"] =~ pattern, "#{name} runs #{inspect(Regex.run(pattern, step["run"]))}"
    end
  end

  defp before_token(job), do: Enum.map_join(steps_before_token(job), "\n", &(&1["run"] || ""))

  defp steps_before_token(job) do
    Enum.take_while(
      release_jobs()[job]["steps"],
      &(action(&1["uses"]) != "actions/create-github-app-token")
    )
  end

  # A git push, with git's own options before `push` and its lines joined where a backslash ends
  # one, that forces: --force or --force-with-lease, a bundle of short options with f, or a refspec
  # that starts with +, quoted or not.
  defp forced_push?(run) do
    String.replace(run, "\\\n", " ") =~
      ~r/\bgit\b(?:\s+-\S+(?:\s+[^-\s]\S*)?)*\s+push\b[^\n;|&]*(?:\s--force|\s-[a-zA-Z]*f[a-zA-Z]*\b|[\s"']\+)/
  end

  # GitHub takes an environment as a name, or as a map with one.
  defp environment(%{"environment" => %{"name" => name}}), do: name
  defp environment(%{"environment" => name}), do: name
  defp environment(_job), do: nil

  defp action(nil), do: nil
  defp action(uses), do: uses |> String.split("@") |> hd()

  defp jobs(path), do: workflow(path)["jobs"]

  # The jobs of the three stages. A name two stages share would hide one job from the key's
  # checks, so it fails here.
  defp release_jobs do
    @release
    |> Enum.map(&jobs/1)
    |> Enum.reduce(
      &Map.merge(&1, &2, fn name, _, _ -> flunk("two stages have a job #{name}") end)
    )
  end

  defp workflow(path), do: YamlElixir.read_from_file!(path)
end
