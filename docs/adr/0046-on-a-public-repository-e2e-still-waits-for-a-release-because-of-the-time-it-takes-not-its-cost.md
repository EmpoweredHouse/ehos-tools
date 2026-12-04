---
status: accepted
date: 2026-12-04
decision-makers: [Emil Wojtaszek]
consulted: []
---

# T-46 · On a public repository, `e2e` still waits for a release of `ehosctl` or a run started by hand, because of the time it takes, not its cost

Amends [T-04](0004-ci-runs-only-what-a-change-or-a-release-needs.md): the decision stays, and its
reason changes.

## Context and problem statement

[T-04](0004-ci-runs-only-what-a-change-or-a-release-needs.md) made CI try the binaries end to end
(`e2e`) only for a release or a run started by hand. Its reason was money: the repository was
private, GitHub billed a minute of a hosted macOS runner as ten Linux minutes, and the two macOS
`e2e` jobs were close to 90% of each run's billed minutes. T-04's "More information" asked to
revisit the decision when the repository is public, and its option 5 was to keep CI as it was
until then. [T-34](0034-d-205-s-release-workflow-is-ehos-release-a-package-and-a-reusable-workflow-tagged-ehos-release-v-that-a-repository-calls-around-its-own-costly-checks.md)
moved a release's `e2e` into the release workflow's run, on the merge commit.

The repository is public now. GitHub does not bill the standard hosted runners `ci.yml` uses
(`macos-15`, `macos-15-intel`, `ubuntu-24.04`, `ubuntu-24.04-arm`) on a public repository, so
T-04's reason no longer holds. #1408 said so in `CONTRIBUTING.md` and left the revisit open.

`e2e` still takes time. In the successful release runs of 2 and 3 December 2026,
`e2e (macos_x64)` took 15 to 37 minutes, `e2e (macos_arm64)` 5.5 to 8.5, and each Linux target
about 6 to 7. A run waits for its slowest job, and GitHub runs at most five macOS jobs of an
account at once on its plans below Enterprise. Each `e2e` run takes two, so three pull requests
that each ran `e2e`, or two and a release, would fill them, and GitHub gives a release no priority.
A new push to a pull request cancels its older run, which shortens the queue but does not remove
it.

## Decision drivers

- A release is never published without its binaries having been tried on every platform it
  supports (T-04's first driver, unchanged).
- A pull request gets its result in minutes, so review and merge are not paced by the slowest
  runner.
- A release is not delayed by pull requests that hold the macOS runners.
- A runner that costs no money is still a shared, limited resource: CI spends it where it can find
  something.

## Considered options

1. Keep T-04's rule: `e2e` for a release of `ehosctl` and for a run started by hand
2. Run `e2e` on every pull request
3. Run `e2e` on a pull request that changes what goes into a binary (the paths of
   `Ehosctl.BuildPathsTest`)
4. Run `e2e` on Linux on every pull request, and on macOS only for a release

## Decision outcome

Chosen option: **"Keep T-04's rule"**, because the time `e2e` takes, not its cost, is now what
matters: up to 37 minutes on macOS x64 on every pull request would pace review and delay releases,
for a path that changes only when what goes into the binary, or `ehos_app`, does. A run started
by hand (`gh workflow run CI --ref <branch>`) still tries a change that needs it before its
release.

### Consequences

- Good, because a pull request keeps its result in minutes, and a release does not wait for
  runners that pull requests hold.
- Good, because nothing in CI changes: `ci.yml` and T-34's release run stay as they are.
- Bad, because a bug that only `e2e` finds is still found at the release, not in review, as T-04
  says. Mitigation (T-04's, unchanged): run CI by hand on a pull request that changes how `init`
  runs or what the template generates.
- Neutral: the reason in `CONTRIBUTING.md` ("CI") and in `ci.yml`'s header comment is this
  record's. T-04's text about cost stays as history.

### Confirmation

On a pull request, `e2e` shows as skipped. In a release of `ehosctl`, `CI passed` fails unless
`e2e` succeeded, `release-pull-request.yml`'s `tag` tags only when that run succeeded, and
`release-ehosctl.yml`'s `release` refuses a tag whose run lacks four passing `e2e` jobs (T-34).
`Ehosctl.TargetsTest` still fails if `ci.yml` stops running a target end to end.

## Pros and cons of the options

### Keep T-04's rule

- Good, because pull requests stay fast, and releases keep the runners when they need them.
- Bad, because platform bugs surface at the release unless someone runs CI by hand.

### `e2e` on every pull request

- Good, because every change is tried on every platform before it merges, at no cost in money.
- Bad, because every pull request, documentation included, waits up to 37 minutes and holds two
  macOS runners.
- Bad, because anyone can open a pull request from a fork, and each would hold two of the
  account's macOS runners for up to 37 minutes. A fork's code already runs in `check` and `build`
  with a read-only token and no secrets, so the cost is the queue, not trust.

### `e2e` on a pull request that changes what goes into a binary

- Good, because it tries the changes that can break a binary, and skips the rest.
- Bad, because those are most pull requests to `ehosctl` and `ehos_platform`, which then wait for
  macOS x64.
- Bad, because `ehos_app`, the template `e2e` tries, is not in those paths, so the change it would
  catch most often still waits for the release or a run by hand.

### Linux `e2e` on every pull request, macOS only for a release

- Good, because the Linux path, where the platform-specific bugs so far were found, by hand
  ([`docs/spike.md`](../spike.md#linux-and-ci)), is tried on every pull request, in about 7
  minutes.
- Bad, because it still builds the binaries and runs two `e2e` jobs on every push, for a path that
  changes only when what goes into the binary, or `ehos_app`, does.

## More information

No issue: decided by the user after #1408, which said that T-04's cost reason no longer holds.

Revisit if a platform bug reaches a release that a run on the pull request would have caught, or
if `e2e` on macOS x64 gets much faster. A merge queue, which GitHub offers on a public repository,
is a separate decision.
