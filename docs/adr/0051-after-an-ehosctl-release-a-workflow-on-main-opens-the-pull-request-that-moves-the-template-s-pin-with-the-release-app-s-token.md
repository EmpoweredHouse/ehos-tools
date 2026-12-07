---
status: accepted
date: 2026-12-05
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1483; EmpoweredHouse/ehos-tools#1481; GitHub's Actions documentation on events a GITHUB_TOKEN triggers, read on 5 December 2026]
---

# T-51 · After an `ehosctl` release, a workflow on `main`, `ehosctl-pin.yml`, opens the pull request that moves the template's pin, with the release App's token; the pin still has to be the newest release

## Context and problem statement

The CI that `ehos_app` writes into an application runs one `ehosctl`, named by
`PINNED_EHOSCTL_VERSION` and `PINNED_EHOSCTL_SHA256` in `ci.yml.eex`. `Ehosctl.TemplateTest`
("the template's CI runs the newest ehosctl this repository released") holds that pin to the newest
`v*` tag. The SHA-256 is that of the Linux x64 binary, which exists only once the tag's
`release-ehosctl.yml` has published it, so the release's own pull request cannot carry the pin
([T-34](0034-d-205-s-release-workflow-is-ehos-release-a-package-and-a-reusable-workflow-tagged-ehos-release-v-that-a-repository-calls-around-its-own-costly-checks.md)).
Today that workflow's job `pin` opens an issue, "Move the template's ehosctl pin to X.Y.Z", and a
person opens the pull request it asks for (ehos-tools#1252).

Between the tag and that pull request, every pull request that runs `ehosctl`'s tests fails,
release pull requests of other components among them. On 5 December 2026, ehosctl 0.67.0 (#1477)
blocked the release pull requests of ehosctl 0.68.0 (#1479) and ehos_platform 0.25.0 (#1480)
until #1481 moved the pin (#1478). The work is mechanical: two lines of `ci.yml.eex`; when an
`ehos_app` release wrote the workflow being replaced, its SHA-256 in `@earlier_ci_workflows` and
its fixture, which is `ci.yml.eex` at that `ehos_app` tag byte for byte, since the template has no
EEx tag; and a changie fragment of `ehos_app` (#1483).

Two facts shape where the automation can run. The release App's key is in the environment
`release-app`, whose one deployment branch is `main` (T-34), and `release-ehosctl.yml` runs on the
tag, so none of its jobs can mint the App's token. And a pull request opened, or a branch pushed,
with a job's `GITHUB_TOKEN` starts no workflow, so its required checks ("CI passed", "changelog",
"review section") never report; `workflow_dispatch` is the exception.

## Decision drivers

1. No pull request fails on the pin once a release is published, past the time a person needs to
   review and merge one pull request.
2. A person still reviews and merges every change to what a generated project runs.
3. The release App's key reaches only jobs that run fixed commands on inputs they check, on
   `main` (T-34, `ReleaseWorkflowTest`).
4. The template runs the newest `ehosctl` as soon as it can, since a gate `verify` gains reaches
   applications' CI only through the pin (ehos-tools#332).

## Considered options

1. **A workflow on `main` opens the pin's pull request with the release App's token**, dispatched
   by `release-ehosctl.yml`, and by hand.
2. **`release-ehosctl.yml` opens the pull request with its own `GITHUB_TOKEN`.**
3. **`Ehosctl.TemplateTest` allows the pin to lag one release**, and fails only two releases
   behind.
4. **A new action of `release-pull-request.yml`, `pin`**, the one workflow that passes the App's
   secrets today.
5. **Both 1 and 3.**

## Decision outcome

Chosen option: **"A workflow on `main` opens the pin's pull request with the release App's
token"**, because it removes the hand work behind the failures (driver 1) and keeps the pin exact
(driver 4), while a person still merges (driver 2) and the key stays on `main`, in a job held to
the same rules as T-34's (driver 3).

How it works:

- **`.github/workflows/ehosctl-pin.yml`**, on `workflow_dispatch` with a `version`, on `main`
  alone. Its first job, with no key and a read-only token, refuses a version that is not the
  release marked latest, checks the published `ehosctl_linux_x64` against its `SHA256SUMS` line and
  its build provenance attestation from `release-ehosctl.yml`, and writes the patch and the pull
  request's description as an artifact: the two lines, the hash and fixture when the newest
  `ehos_app-v*` tag's workflow is not yet in `@earlier_ci_workflows`, and a fragment of `ehos_app`
  that replaces an earlier unreleased one of the same pin.
- **Its second job, in `release-app`**, runs only a checkout, the artifact, the token action,
  `git`, `gh` and `jq`. It checks that the patch changes only those paths, mints a token with
  `contents` and `pull_requests` write, pushes `pin/ehosctl-X.Y.Z` as the App and opens the pull
  request. It stops with a notice when the branch exists, so a dispatch again opens no second one.
- **A third job, on failure**, opens the issue `release-ehosctl.yml` opens today, with the manual
  steps, using the job's own token.
- **`release-ehosctl.yml`'s `pin`** keeps its checks (the release is latest, installs everywhere,
  and its `SHA256SUMS` repeats what `release` checked), and dispatches `ehosctl-pin.yml` on `main`
  with `actions: write` in place of opening the issue.

This amends T-34: a second caller, `ehosctl-pin.yml`, names `release-app` and the
`RELEASE_APP_*` secrets.

### Consequences

- Good, because the pull request is open minutes after mise installs the release everywhere, and
  its checks run, since the App pushed it.
- Good, because the fixture and the hash come from the tag, by a rule CITest checks on the pull
  request itself ("every workflow an earlier version wrote is one it replaces").
- Good, because a dispatch by hand, `gh workflow run ehosctl-pin.yml -f version=X.Y.Z`, recovers a
  run that failed, with no shell work.
- Bad, because pull requests still fail between the tag and that pull request's merge. Mitigation:
  it is one pull request to review, opened at once; option 3 would close the window and was
  rejected for driver 4.
- Bad, because the App's key reaches a fourth workflow, so one more file can leak it if a change
  breaks the job's rules. Mitigation: `ReleaseWorkflowTest` lists the workflows that may name the
  key and holds the new keyed job to the same commands; `release-app` still admits `main` alone.
- Bad, because `pin/*` branches are not in the ruleset "Only the release App pushes release
  branches", so a person with write access can push to one. Mitigation: a person reviews the pull
  request, and every commit on it shows its author.
- Neutral: the installer's code and the template do not change; only who writes the patch does.

### Confirmation

- `ReleaseEhosctlTest` (`packages/review`): `pin` dispatches `ehosctl-pin.yml` on `main` after
  `install`, only for the latest release, and opens no issue itself.
- `ReleaseWorkflowTest` (`packages/review`): `ehosctl-pin.yml` is in the list of workflows that
  name the key; its job in `release-app` uses only the allowed actions and commands, and checks the
  patch's paths before it mints the token.
- `Mix.Tasks.EhosApp.InstallTest.CI` and `Ehosctl.TemplateTest`, on each pin pull request.
- The next `ehosctl` release: its pin pull request opens with no hand work.

## Pros and cons of the options

### A workflow on `main` opens the pin's pull request with the release App's token

- Good, because its checks run and a person merges it.
- Good, because the key stays in `release-app` on `main`.
- Bad, because it adds a workflow that names the key, and a dispatch step to the release.

### `release-ehosctl.yml` opens the pull request with its own `GITHUB_TOKEN`

- Good, because no new workflow and no key.
- Bad, because GitHub starts no workflow for that push or pull request, so the required checks
  never report until a person pushes to it, closes and reopens it, or dispatches CI.
- Bad, because a job on a tag would need `contents: write` while it runs shell on the release's
  files, which `release-ehosctl.yml` keeps to `publish` alone.

### `Ehosctl.TemplateTest` allows the pin to lag one release

- Good, because a late pin blocks nothing, and it is one line of a test.
- Bad, because the template runs an older `ehosctl` for longer, and nothing moves it until the
  next release fails again; the test could no longer tell a forgotten pin from a late one.
- Bad, because a gate `verify` gains reaches applications' CI one release later.

### A new action of `release-pull-request.yml`, `pin`

- Good, because one workflow would still pass the App's secrets, as T-34 has it.
- Bad, because that workflow's runs and jobs are the release's, and a pin is not a release of a
  component; its stages are `ehos_release`'s reusable workflows, which other repositories pin.
- Bad, because `release-pull-request.yml` changes under ehos-tools#1484 at the same time.

### Both 1 and 3

- Good, because no pull request would fail even before the pin's pull request merges.
- Bad, because it keeps option 3's cost (driver 4) for a window of one review.

## More information

Decided under [#1483](https://github.com/EmpoweredHouse/ehos-tools/issues/1483). The manual move
it replaces: [#1481](https://github.com/EmpoweredHouse/ehos-tools/pull/1481), and before it #1464
and #1406. Revisit if the pin's pull request often waits long enough to block other work: option 3
then becomes worth its cost.
