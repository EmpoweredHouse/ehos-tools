# Set up a repository to release with ehos_release

This page tells a maintainer how to prepare eh-os, ehos-tools or ehos_contract for the release
workflow of `ehos_release`. You make a GitHub App for the repository, keep its key where only
`main` can read it, and protect the release branches and tags. Then you add the files that the
workflow reads, and you call the two workflows. [The README](../README.md) tells how a release
goes.

The steps use `OWNER/REPO` for the repository. Replace it with the name of your repository, such
as `EmpoweredHouse/eh-os`.

## Prerequisites

- You are an administrator of the repository and an owner of its GitHub organization.
- You have the GitHub CLI, `gh`, signed in as that administrator.
- You have [changie](https://changie.dev) 1.26.0, which reads the changelog fragments.

## Make the release App

The App opens the release pull requests and creates the release tags. Each repository has an App
of its own, so that a leaked key gives access to one repository.

1. In the settings of the organization, open **Developer settings**, then **GitHub Apps**, and
   select **New GitHub App**.
2. Name it for the repository, such as *eh-os release*.
3. Clear **Active** under **Webhook**. The App receives no events.
4. Under **Repository permissions**, set **Contents** and **Pull requests** to **Read and write**.
   Give no other permission.
5. Under **Where can this GitHub App be installed?**, select **Only on this account**.
6. Select **Create GitHub App**. Write down the **Client ID** that the page of the App shows.
7. Select **Generate a private key**. GitHub downloads the key as a `.pem` file.
8. Select **Install App**, then **Only select repositories**, and select the one repository.

Without the permission **Workflows**, GitHub refuses a push of the App that changes
`.github/workflows/`. Do not name a file in that directory as a version file of a component.

## Keep the key in the environment release-app

The release workflow reads the key from the environment `release-app` of the repository. Do these
steps in this order. If a workflow names an environment that does not exist, GitHub creates it with
no limit on its branches. A workflow on any branch can read a secret that you add before the limit.

1. Create the environment, limited to branches that you name:

   ```sh
   gh api -X PUT repos/OWNER/REPO/environments/release-app \
     -F 'deployment_branch_policy[protected_branches]=false' \
     -F 'deployment_branch_policy[custom_branch_policies]=true' \
     -F can_admins_bypass=false
   ```

2. Let `main` alone deploy to it:

   ```sh
   gh api -X POST repos/OWNER/REPO/environments/release-app/deployment-branch-policies \
     -f name=main -f type=branch
   ```

3. Read the limit back. No test sees this setting, so check it each time that you change the
   environment. A later change of the environment that leaves out its branch policy or
   `can_admins_bypass` sets them back to their defaults, with no limit.

   ```sh
   gh api repos/OWNER/REPO/environments/release-app --jq '{can_admins_bypass, deployment_branch_policy}'
   gh api repos/OWNER/REPO/environments/release-app/deployment-branch-policies --jq '.branch_policies[] | {name, type}'
   ```

   The first command prints
   `{"can_admins_bypass":false,"deployment_branch_policy":{"custom_branch_policies":true,"protected_branches":false}}`.
   The second prints one line, `{"name":"main","type":"branch"}`.

4. Add the Client ID. `gh` asks for the value:

   ```sh
   gh secret set RELEASE_APP_CLIENT_ID --env release-app --repo OWNER/REPO
   ```

5. Add the private key from the file that GitHub downloaded:

   ```sh
   gh secret set RELEASE_APP_PRIVATE_KEY --env release-app --repo OWNER/REPO < key.pem
   ```

6. Delete the `.pem` file. If you need a key again, generate a new one on the page of the App.

Do not keep the key in a repository secret. A workflow on any branch can read a repository secret.

## Protect the release branches and tags

These rulesets make the App the only author of a release pull request, and an administrator the
only person who can make it a release. Make them in the settings of the repository, under
**Rules**, then **Rulesets**.

1. Make a branch ruleset, *Only the release App pushes release branches*:
   - **Enforcement status**: Active.
   - **Bypass list**: the release App, with the mode **Always**, and nobody else.
   - **Target branches**: the pattern `release/*`.
   - **Rules**: **Restrict creations** and **Restrict updates**. Leave deletions allowed, so that
     GitHub can delete a merged release branch.
2. Make sure that the tag ruleset *Only admins create release tags* exists and is active. It
   restricts creations of the tags `<prefix>*` of each component. Its bypass list has the role
   Repository admin and the release App, both with the mode **Always**. Add the App to no other
   ruleset. Without this ruleset, a person with write access can create a release tag on any
   commit.
3. Make a tag ruleset on the pattern `main` that restricts creations, if the repository has none.
   A tag with the name of a branch can confuse a job that reads the name of a ref.
4. Make sure that the tag ruleset *Release tags stay what they were* is active and restricts
   updates and deletions. It must include the pattern `<prefix>*` of each component exactly, or
   all tags. It must have no exclude pattern that can match a release tag, and its bypass list
   must be empty. A release accepts a pin only to a tag that this ruleset protects, and it does
   not read a narrower pattern, such as `<prefix>[0-9]*`.

Add the prefix of a new component to rulesets 2 and 4 before its first tag.

Read the rulesets back:

```sh
gh api repos/OWNER/REPO/rulesets --jq '.[] | {id, name, target, enforcement}'
```

Then read each ruleset by its `id`, with `gh api repos/OWNER/REPO/rulesets/<id>`, and compare its
`conditions`, `rules` and `bypass_actors` with the list above.

The branch protection of `main` keeps the App out of `main`, because the App is not an
administrator.

## Describe the components

1. Write `.changie.yaml` at the root of the repository, with `changesDir: .changes` and one
   project for each component. `EhosRelease.ChangieConfig` lists the keys that a release accepts.
2. Write `.github/ehos-release.json` with one entry for each component. `EhosRelease.Config` gives
   the fields, with an example.
3. Check that the two files agree. Each component names changie projects that exist, and its
   changelogs are the changelogs of those projects. A release refuses to open when they do not
   agree.

A change to a component then adds a fragment with `changie new --projects <project>`, in the pull
request that makes the change.

The name of a fragment starts with its project and a hyphen, as `changie new` writes it:
`ehosctl-Fixed-20261214-093000.yaml`. A release reads the project of a fragment that it removes
from this name. If you write a fragment by hand, give it such a name and the extension `.yaml`.
If a fragment of the component has another name, the release does not open.

Under `.changes/`, a release pull request makes only two changes. It removes the fragments of the
projects that it moves, and it adds the notes of each of these projects at its new version. Each
stage refuses a release that changes another file there, such as the notes of an earlier release.

### A component of several packages, each at its own version

By default, a release gives every changie project of a component one version, and the tag names
it. If the packages of a component keep their own versions under one tag, as ehos_contract's do,
name the package whose version names the tag:

1. Set `tag_project` to that changie project, and `tag_project_alone` to the sentence its section
   says when only other packages changed, with `{released}` where the release lists them.
   changie reads the sentence as a template, so `{{` in it starts one.
2. Give each entry of `version_files` the `project` whose version it carries. Each project needs
   the line of its own version, in its own file.

A release then moves each package with fragments to its own next version, and leaves the others as
they are. It always moves the tag's package: when that package has no fragment, by a patch, with
the sentence as its section. The `version` input applies to the tag's package alone.

When a package requires another package of the same component, add the line of the requirement as
a version file of the package it requires. Set `required_by` to the package whose file holds the
line. ehos_contract's dashboard requires the engine:

```json
{"path": "packages/ehos_contract_web/mix.exs",
 "line": "  @ehos_contract_requirement \"~> {version}\"",
 "project": "ehos_contract",
 "required_by": "ehos_contract_web"}
```

If a release moves the engine, it writes the new version of the engine into this line. Without
the line, Mix refuses the next minor version of the engine, and the release fails its own checks.

A release that changes a requirement line also moves the package that holds the line:

1. The release finds the part of the version that the requirement changes. From `~> 0.19.0` to
   `~> 0.20.0` is a minor. From `~> 0.12.0` to `~> 0.12.1` is a patch.
2. The release moves the package by that part, above its latest release. If the fragments of the
   package give a higher version, the release uses that version. A package with no release yet
   gets the version its fragments give.
3. The release adds a line to the notes of the package, under **Changed**: "Requires
   `ehos_contract` 0.20.0 instead of 0.19.0." The line is breaking for a major. Below 1.0.0, it is
   breaking for a minor too.
4. If another package requires the moved package, the release moves that package too. It stops
   when no requirement changes.

So each version of a package has one content. You do not write a fragment for a requirement.

One file can hold the lines of several packages, and each line is named once. Each package needs
the line of its own version, without `required_by`. If a file holds the lines of more than one
package, each line of another package needs `required_by`. The package whose version names the
tag cannot be `required_by`, because its version comes from its own fragments and the `version`
input. The release refuses the configuration otherwise.

## Call the workflows

In eh-os and ehos_contract, pin both workflows by the commit that an `ehos_release-vX.Y.Z` tag of
ehos-tools names. A tag can move, and a commit cannot. Read the commit with:

```sh
gh api repos/EmpoweredHouse/ehos-tools/commits/refs/tags/ehos_release-vX.Y.Z --jq .sha
```

In ehos-tools, a caller names the two workflows by their local path, with no pin.

Each workflow asks for some permissions of the token of the job. The job of the caller must give
them, because a called workflow cannot get more than its caller gives. The examples below set
`permissions: {}` at the top of the calling workflow and give each job what it needs.

### Check the pins of each pull request

Call `ehos-pins.yml` from a job of the CI of the repository, on every pull request:

```yaml
pins:
  permissions:
    contents: read
  uses: EmpoweredHouse/ehos-tools/.github/workflows/ehos-pins.yml@<commit> # ehos_release-vX.Y.Z
```

It needs no secret. It fails when a pull request adds or moves a pin to a commit that is not on
the main branch of its repository.

### Release a component

One workflow of the repository, `release-pull-request.yml`, calls the three stages of the release.
Each stage is a reusable workflow of ehos-tools. It runs on `workflow_dispatch` and on a push to
`main`, and on no other event. It is the only workflow that names the secrets
`RELEASE_APP_CLIENT_ID` and `RELEASE_APP_PRIVATE_KEY`, and no workflow names the environment
`release-app`. In ehos-tools, `ehos-release-open.yml` and `ehos-release-tag.yml` name them too.
Keep a test in the repository that holds these rules, as `ReleaseWorkflowTest` in `packages/review`
of ehos-tools does.

The workflow has one job for each stage, the job `checks` and the job `merged-fails`. The stages
are:

| Stage | Reusable workflow | When | Inputs | Outputs |
| --- | --- | --- | --- | --- |
| `open` | `ehos-release-open.yml` | A maintainer starts the workflow on `main` with the action `open` or `refresh` | `component`; `version` to release a higher version than the fragments give; `refresh`, `true` for the action `refresh` | none |
| `merged` | `ehos-release-merged.yml` | A push to `main`, or a run by hand with the action `tag` | `commit`, the merge commit of the release | `release`, `component`, `version`, `refused` |
| `tag` | `ehos-release-tag.yml` | After the costly checks of the repository, when `release` is `true` and `merged` decided on the commit | `commit`, `component`, `version`, `refused`, and `checks`, the result of those checks | none |

A run shows the jobs of the stages that ran, and one box for each stage that did not run.

Give each of the three jobs that call a stage the same permissions: `contents: read`,
`pull-requests: read` and `issues: write`. These permissions cover the jobs of all three stages.

The calls of `open` and `tag` pass the two secrets by name, and `merged` takes none. The called jobs
read the values from the environment `release-app`. Do not add the secrets to the repository or the
organization: a workflow on any branch can read those.

```yaml
on:
  workflow_dispatch:
    inputs:
      action:
        required: true
        type: choice
        options: [open, refresh, tag]
      component:
        description: "open, refresh: the component"
        required: false
        type: string
      version:
        description: "open: a higher version than the fragments give"
        required: false
        type: string
      commit:
        description: "tag: the merge commit of the release"
        required: false
        type: string
  push:
    branches: [main]

permissions: {}

# One run at a time for a commit, so that a run by hand does not race the run of the push.
concurrency:
  group: >-
    ${{ (inputs.action == 'open' || inputs.action == 'refresh')
    && format('release-open-{0}-{1}', github.ref, inputs.component)
    || format('release-{0}', inputs.commit || github.sha) }}
  cancel-in-progress: false

jobs:
  open:
    if: github.event_name == 'workflow_dispatch' && (inputs.action == 'open' || inputs.action == 'refresh')
    permissions:
      contents: read
      pull-requests: read
      issues: write
    uses: EmpoweredHouse/ehos-tools/.github/workflows/ehos-release-open.yml@<commit> # ehos_release-vX.Y.Z
    with:
      component: ${{ inputs.component }}
      version: ${{ inputs.version }}
      refresh: ${{ inputs.action == 'refresh' }}
    secrets:
      RELEASE_APP_CLIENT_ID: ${{ secrets.RELEASE_APP_CLIENT_ID }}
      RELEASE_APP_PRIVATE_KEY: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}

  merged:
    if: github.event_name == 'push' || inputs.action == 'tag'
    permissions:
      contents: read
      pull-requests: read
      issues: write
    uses: EmpoweredHouse/ehos-tools/.github/workflows/ehos-release-merged.yml@<commit> # ehos_release-vX.Y.Z
    with:
      commit: ${{ inputs.commit || github.sha }}

  # `tag` does not run when `merged` ends before it decides, so this opens the issue.
  merged-fails:
    name: Report a release stage that did not decide
    needs: merged
    if: ${{ !cancelled() && (needs.merged.result == 'failure' || needs.merged.result == 'cancelled') && (needs.merged.outputs.release != 'true' || needs.merged.outputs.refused == '') }}
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    permissions:
      issues: write
    steps:
      - name: Open an issue, or comment on the open one
        env:
          GH_TOKEN: ${{ github.token }}
          GH_REPO: ${{ github.repository }}
          COMMIT: ${{ inputs.commit || github.sha }}
        run: |
          set -euo pipefail
          [[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::The commit is not a full commit"; exit 1; }
          title="The release workflow ended before it decided whether to tag a commit"
          run="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"
          body="The stage \`merged\` failed or reached its time limit on $COMMIT before it decided whether to tag the commit: $run. If the commit is the merge of a release, this run did not tag it. Repair the cause. Make sure that the tag of the release does not exist. Then run \`release-pull-request.yml\` by hand on \`main\`, with the action \`tag\` and this commit. If the commit is not the merge of a release, that run does nothing."
          # Only an issue that a workflow opened counts: anyone can open one with this title in a public
          # repository. A search that fails gives a second issue, not none.
          number=$(gh issue list --state open --search "in:title \"$title\"" --json number,title,author \
            --jq "map(select(.title == \"$title\" and .author.login == \"app/github-actions\")) | first | .number // empty") \
            || number=""
          if [ -n "$number" ]; then
            gh issue comment "$number" --body "$body"
          else
            gh issue create --title "$title" --body "$body"
          fi

  # All the costly checks of the repository, in one called workflow, on the merge commit.
  checks:
    needs: merged
    if: needs.merged.outputs.release == 'true' && needs.merged.outputs.refused == ''
    permissions:
      contents: read
    uses: ./.github/workflows/ci.yml
    with:
      commit: ${{ inputs.commit || github.sha }}
      release: true

  tag:
    needs: [merged, checks]
    if: ${{ !cancelled() && needs.merged.outputs.release == 'true' && (needs.merged.result == 'success' || needs.merged.outputs.refused != '') }}
    permissions:
      contents: read
      pull-requests: read
      issues: write
    uses: EmpoweredHouse/ehos-tools/.github/workflows/ehos-release-tag.yml@<commit> # ehos_release-vX.Y.Z
    with:
      commit: ${{ inputs.commit || github.sha }}
      component: ${{ needs.merged.outputs.component }}
      version: ${{ needs.merged.outputs.version }}
      refused: ${{ needs.merged.outputs.refused }}
      checks: ${{ needs.checks.result }}
    secrets:
      RELEASE_APP_CLIENT_ID: ${{ secrets.RELEASE_APP_CLIENT_ID }}
      RELEASE_APP_PRIVATE_KEY: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}
```

The action `refresh` runs the stage `open` with `refresh` set to `true`. The stage finds the open
release pull request of the component and computes the release again on the current `main`. Then
it force-pushes the branch of the pull request with the token of the App. The
[README](../README.md#take-the-current-main-into-a-release-pull-request) tells when to use it. A
stage pinned by an earlier `ehos_release` tag has no input `refresh`. If the caller passes it to
such a stage, GitHub refuses the whole workflow file: no job runs, also on a push to `main`, so a
merged release gets no tag. Add the action in the same change that moves the pin.

The concurrency group of the workflow holds one open or refresh of each component at a time. Such
a run does not wait for the runs of its commit. Without this group, two refreshes of a component
can overlap. The run that started first can then push a release from an older `main` over the
newer one, or write its older description after the newer push. If a third run of the component
starts while one runs and one waits, GitHub cancels the run that waits. A run started again keeps
the commit of its first start: the stage refuses it when the branch holds a release of a newer
`main`.

On a push to `main`, `github.sha` is the merge commit. On a run by hand with the action `tag`, give
the merge commit in `commit`. The issue that a refusal opens tells an administrator to do this. If
`commit` is empty, the run checks the head of `main`. If that commit is not the merge of a release,
the run does nothing.

The push trigger has no `paths` filter. A release can write a changelog with any name, and a merge
that starts no run gets no tag and no issue.

On a push that is not the merge of a release, `merged` gives `release` as `false`, and the jobs
after it are skipped. If `merged` refuses the release, `checks` is skipped and its costly checks do
not run.

If the stage `merged` fails or reaches its time limit before it decides whether to tag the commit,
`tag` does not run. The job `merged-fails` then opens an issue that names the commit and the run.
If a workflow opened that issue before and it is still open, the job adds a comment to it. This can
occur on any push to `main`, also on one that is not the merge of a release. The job needs only
`issues: write`, and it takes no secret.

No issue opens when a person cancels the run, or when the `commit` of a run by hand is not a full
SHA.

Put every costly check of the repository behind the one job `checks`, because `tag` reads its result
alone. A check in a job beside it does not stop the tag. The workflow that `checks` calls declares
`on: workflow_call` with the inputs `commit`, a string, and `release`, a boolean, and checks out
`commit`. When `inputs.release` is true, it restores no cache. Its jobs ask for no more permissions
than `checks` gives, and `checks` passes any secret that they need by name.

The stage `tag` tags the commit only when `refused` is empty and `checks` is `success`. In all other
cases it opens an issue that says why. It also opens the issue when its own job `tag` fails or
reaches its time limit. If a person cancels the run, no issue opens. The condition `!cancelled()`
lets `tag` run when `checks` fails or is skipped, so that the issue opens.

## What can go wrong

- **The job `open / collect` fails with "A release opens from main".** You started the workflow
  on another branch. Start it on `main`.
- **The job `open / pull request` or `tag / tag` fails before its first step.** If you started the
  workflow by hand on another branch, start it on `main`. Otherwise, the environment
  `release-app` does not let `main` deploy. Read the limit back with the commands in "Keep the
  key in the environment release-app". Add the branch policy for `main` again.
- **The token step fails.** One of the two secrets is missing or wrong, or the App is not installed
  on the repository.
- **The release refuses a pin.** No protected release tag names the pinned commit. Release the
  producer first, then move the pin to the commit that its tag names. If a tag names the commit,
  check ruleset 4 of "Protect the release branches and tags". It must include the prefix and
  exclude none of its tags.
- **GitHub refuses to start a called job.** The calling job does not give the permissions that
  "Release a component" names.
- **The action `refresh` fails with "has no open release pull request to refresh".** No pull
  request into `main` from `release/<component>-X.Y.Z` is open. Start the workflow with the action
  `open` instead.
- **The action `refresh` fails because the version is below the floor that the fragments give.**
  The fragments on `main` now need a higher version than the branch has. Close the pull request,
  delete its branch, and start the workflow with the action `open`.
- **The action `refresh` fails with "holds a release of a main that … does not contain".** The
  run started on an older commit than the release on the branch, as a run started again keeps its
  first commit. Start a new refresh on `main`.
- **The stage `tag` opens an issue and makes no tag.** Read the reasons in the issue. Before you
  tag by hand, make sure that the tag does not exist already.
- **The issue "The release workflow ended before it decided whether to tag a commit" opens.** The
  stage `merged` ended too early. Read the run that the issue names, and repair the cause. Make sure
  that the tag of the release does not exist. Then start the workflow on `main` with the action `tag`
  and the commit from the issue. If the commit is not the merge of a release, that run does nothing.

## Next steps

- [The README](../README.md): how a release goes, and what a pin is.
- `EhosRelease.Config`: the fields of `.github/ehos-release.json`.
