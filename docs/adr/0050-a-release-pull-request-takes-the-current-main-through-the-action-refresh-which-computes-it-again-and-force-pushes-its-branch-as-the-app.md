---
status: accepted
date: 2026-12-05
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1484]
---

# T-50 · A release pull request takes the current `main` through the action `refresh`, run by hand, which computes the release again at its branch's version and force-pushes the branch as the App; a mode of the stage `open`, not a stage of its own

## Context and problem statement

[T-34](0034-d-205-s-release-workflow-is-ehos-release-a-package-and-a-reusable-workflow-tagged-ehos-release-v-that-a-repository-calls-around-its-own-costly-checks.md)
makes the release App the only author of a release pull request: the ruleset *Only the release App
pushes release branches* restricts creations and updates of `release/*`, with the App alone on its
bypass list. So no person can push to the branch, and GitHub does not offer "Update branch". Once
the stage `open` has pushed `release/<component>-X.Y.Z`, the branch keeps the `main` it was cut
from.

A release pull request sometimes needs a later change of `main` to pass its checks. A re-run of a
failed job tests the same merge again. A close and a reopen starts new checks, but they can still
test the old `main` while GitHub has not rebuilt `refs/pull/<n>/merge`. On 5 December 2026, #1480
(ehos_platform 0.25.0) needed three closes and reopens after #1481 moved the template's pin of
`ehosctl` on `main`: the second run checked out `aa23fe01`, a merge into `aff24750`, the `main`
from before #1481 ([#1484](https://github.com/EmpoweredHouse/ehos-tools/issues/1484)).

eh-os and ehos_contract call the same stages, pinned by an `ehos_release-v*` tag, and have the same
problem.

## Decision drivers

- What T-34 makes safe stays as it is: the App is the only author of a release branch, the key
  stays with the stages `open` and `tag` (`EhosRelease.Workflows`), and the job that holds it
  checks the patch before it mints the token.
- After a refresh, the checks test the current `main`, with no wait on GitHub's merge ref.
- A release a maintainer reviews does not change without a person's action.
- A caller on an earlier `ehos_release` tag keeps working until it moves its pin.

## Considered options

1. An action `refresh`, run by hand: a mode of the stage `open` that computes the release again on
   the current `main` at the version of the open pull request's branch, and force-pushes the branch
   with the App's token.
2. The same refresh, run by the workflow for every open release pull request on each push to
   `main`.
3. Close and reopen, as before.
4. Let maintainers push to `release/*`, so that "Update branch" works.

## Decision outcome

Chosen option: **"An action `refresh`, run by hand"**, because it fixes the defect with the checks
the stage `open` already has, and changes nothing that T-34 holds.

`release-pull-request.yml` gains the action `refresh`, which passes `refresh: true` to
`ehos-release-open.yml`. In that mode the stage:

- finds the component's one open pull request whose head is `release/<component>-X.Y.Z` in the same
  repository, and refuses when there is none, or more than one;
- prepares the release on the current `main` at `X.Y.Z`. `ehos_release` refuses when the fragments
  on `main` now give a version above `X.Y.Z`: the maintainer closes the pull request, deletes the
  branch and opens the release again;
- refuses when the branch holds a release of a `main` that the run's commit does not contain, as
  a run started again on an earlier commit would;
- checks the patch as `open` does, then force-pushes one commit on the current `main` to the branch;
- writes the new description into the pull request when it differs from the one there, and then
  comments that the description changed. It differs, for example, when `main` gained fragments of
  the component, when the date of the notes moved, or when an issue that a fragment names changed
  its state.

### Consequences

- Good, because the branch's parent is the current `main`, so the merge GitHub tests is the current
  `main` plus the release's commit.
- Good, because the job that holds the key runs the same checks of the patch in both modes, in one
  file.
- Good, because the input defaults to `false`: eh-os and ehos_contract keep their pin, and add the
  action when they move to the next `ehos_release` tag.
- Bad, because a maintainer still acts once for each release pull request that needs a change of
  `main`. Option 2 can be added on top of this one if that turns out to be a burden.
- Bad, because GitHub dismisses the approvals of the old head where the branch protection of
  `main` dismisses stale approvals, as it does for any push.
- Good, because the caller's concurrency group holds one open or refresh of a component at a
  time, and such a run waits for no commit's runs. Two refreshes cannot then overlap, where the
  first would push a release from an older `main`, or write its description, after the second.
- Bad, because GitHub keeps one waiting run in a group: a third run of the component cancels the
  one that waits. For two refreshes the later one wins, on the newer `main`.
- Neutral: the App needs no new permission. It already writes contents and pull requests, and the
  ruleset has no rule against a force-push.

### Confirmation

`ReleaseWorkflowTest`, in `packages/review`, holds that `release-pull-request.yml` passes
`refresh` to `open` alone, that the job that names `release-app` checks the patch before the token
in both modes, and that the force-push names the branch of the pull request it found.
`EhosRelease.Workflows` still lists the same two stages that hold the key.

## Pros and cons of the options

### An action `refresh`, run by hand

- Good, because a person decides when the release under review changes.
- Good, because a refresh on the day the release opened, with no new fragments and no issue that
  changed its state, gives the same patch and description: the only change is the new parent.
- Bad, because it needs a person's action.

### A refresh on each push to `main`

- Good, because no person acts.
- Bad, because every push to `main` runs a job that holds the App's key, also when no release is
  open.
- Bad, because each merge restarts the costly checks of every open release, also when the merge
  does not touch the release.
- Bad, because the release a maintainer reviews changes under them.

### Close and reopen

- Good, because it needs nothing new.
- Bad, because it can test the old `main`, which is the defect.

### Maintainers push to `release/*`

- Good, because GitHub's own "Update branch" works.
- Bad, because the App is no longer the only author of a release branch, which T-34 keeps on
  purpose: the patch of a release is then whatever a person pushed, not what `ehos_release`
  computed and checked.

## More information

Decided under [#1484](https://github.com/EmpoweredHouse/ehos-tools/issues/1484).

The stage `open` stays one reusable workflow, as
[T-43](0043-each-stage-of-the-release-workflow-is-a-reusable-workflow-of-its-own.md) splits them:
`refresh` is a mode of it, not a fourth stage. Revisit option 2 if maintainers refresh most release
pull requests by hand.
