---
status: accepted
date: 2026-11-28
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1228; EmpoweredHouse/eh-os#1940; the two reviews of the first pull request of #1228]
---

# T-35 · `ehos-service.yml` installs the `ehosctl` whose version `packages/ehosctl/mix.exs` holds at the workflow's own commit, and only CI's build of a release pins it by that build's commit; amends T-27

## Context and problem statement

[T-27](0027-a-utility-service-s-pipeline-is-a-workflow-of-ehos-tools-released-by-ehosctl-s-tag-which-installs-the-ehosctl-of-that-tag.md)
makes `.github/workflows/ehos-service.yml` part of `ehosctl`'s release: a utility service calls it
at the commit the tag `vX.Y.Z` names, and the workflow installs that release's `ehosctl`. It decides
two details this record changes:

- the workflow names the version it installs as a literal, `PINNED_EHOSCTL_VERSION`, which a
  release's pull request moves together with `packages/ehosctl/mix.exs`;
- `ehosctl init --service` pins the workflow by its build's commit when its version has no `-dev`,
  and by the tag of the release to come when it has one.

[eh-os D-205](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0205-a-release-is-one-pull-request-a-workflow-opens-from-changelog-fragments-and-tags-on-its-merge-main-keeps-the-last-released-version-and-a-component-pins-another-by-a-commit.md),
as [T-34](0034-d-205-s-release-workflow-is-ehos-release-a-package-and-a-reusable-workflow-tagged-ehos-release-v-that-a-repository-calls-around-its-own-costly-checks.md)
builds it, breaks both. A release's pull request is opened by a GitHub App that has no `workflows`
permission, so it cannot move a literal in `.github/workflows/`. And with no `-dev`, a build from
`main` between releases has the last release's version, so "no `-dev`" no longer means "a
release's build". The first reviews of #1228 found that pinning such a build by its own commit
pairs a newer workflow with the last release's binary, and can write a commit GitHub does not have.

## Decision drivers

1. The workflow at a commit and the `ehosctl` it installs are one release, as T-27 wants.
2. A release's pull request changes nothing in `.github/workflows/` (T-34).
3. A released `ehosctl` pins by a commit, which a tag cannot move.
4. It works while `main` still moves to `-dev`, before step 3 of D-205's plan ends it here, and
   after.

## Considered options

**Where the workflow reads the version it installs**

1. **From `packages/ehosctl/mix.exs` at its own commit**, `job.workflow_sha`, through GitHub's API.
2. **A literal, moved by a pull request after each release.**
3. **The release App gets the `workflows` permission**, so the release's pull request moves the
   literal.

**How a build knows it is a release's**

1. **CI's build tells it**: `EHOSCTL_RELEASE=true` on a `v*` tag (and, once T-34's release run is
   built, in that run), read when `Ehosctl` compiles.
2. **From its version**, as T-27 does: no `-dev` means a release.
3. **`ehosctl` asks GitHub** at `init --service` which commit the tag of its version names.

## Decision outcome

Chosen options: **"From `mix.exs` at its own commit"** and **"CI's build tells it"**, because
together they keep the workflow and the binary one release with no change in a workflow at release
time, and need no network at `init` (drivers 1 to 4).

- Each install step of `ehos-service.yml` checks that `job.workflow_repository` is
  `EmpoweredHouse/ehos-tools` and `job.workflow_sha` is a commit, reads the line
  `  @version "X.Y.Z"` (or `X.Y.Z-dev`) of `packages/ehosctl/mix.exs` at that commit, drops `-dev`,
  and installs release `vX.Y.Z`, checked against its `SHA256SUMS` as T-27 says. At a release's
  commit that is the release; at a commit between releases, the release that version names.
- CI's `build` sets `EHOSCTL_RELEASE`, and `Ehosctl.Build.release?/1` reads it at compile time.
  A release's build pins `@<commit> # vX.Y.Z`, as T-27 says. Any other build pins `@vX.Y.Z`, its
  version's tag without `-dev`; the header it writes into `ehos.yml`, and what `init --service`
  prints, say that the pin is a tag and to name its commit instead. A release's build that does not
  know its commit is refused, as before.

### Consequences

- Good, because a release's pull request touches no workflow, and the workflow cannot name a
  version `mix.exs` does not.
- Good, because a build from a checkout never writes a commit that GitHub may not have, nor pairs
  a newer workflow with an older binary.
- Bad, because a build that is not a release's pins a tag, which only the ruleset "Release tags
  stay what they were" keeps from moving. Mitigation: such builds are not published, and what they
  write says to name the commit.
- Bad, because the commit of a release's merge names its version minutes before its tag publishes
  it, so a pin to that commit fails at the download in that time. Mitigation: only a release's
  build pins a commit, and its binary is published after the tag.
- Bad, because each install step makes one more API call, and `job.workflow_sha` does not exist on
  GitHub Enterprise Server. Mitigation: the step fails and says which repository and commit GitHub
  gave; EHOS's callers are on github.com.
- Bad, because the release form of the pin rests on one variable of `ci.yml`. Mitigation: a test
  holds it.

### Confirmation

- `Ehosctl.ServiceWorkflowTest` fails when the workflow keeps a version of its own, when an install
  step reads the version or checks the binary otherwise, or when `mix.exs` has no single version
  line the step reads.
- `Ehosctl.InitTest` and `InitService`'s doctests fail when a release's build pins anything but
  `<commit> # vX.Y.Z`, or another build anything but `vX.Y.Z`.
- `Ehosctl.BuildTest` fails when `ci.yml`'s `build` no longer sets `EHOSCTL_RELEASE` on a `v*` tag,
  or another job sets it.

## Pros and cons of the options

### From `mix.exs` at its own commit

- Good, because the version and the workflow are read from the same commit.
- Bad, because it is an API call and a `sed` in each install step.

### A literal, moved after each release

- Good, because nothing changes in the workflow.
- Bad, because the tag's commit would name the last release, not its own: the release and its
  workflow would never be one version.

### The App gets `workflows`

- Good, because the literal stays.
- Bad, because the key that tags could then change any workflow, which T-34 rules out.

### CI's build tells it

- Good, because it is decided where the release is built, and needs no network at `init`.
- Bad, because a variable no binary reads back carries it. A test holds it.

### From its version

- Bad, because with no `-dev` every build has a released version.

### `ehosctl` asks GitHub

- Good, because every build would pin the commit its version's tag names.
- Bad, because `init --service` would need the network, and a release's own build runs before its
  tag exists.

## More information

Decided under [EmpoweredHouse/ehos-tools#1228](https://github.com/EmpoweredHouse/ehos-tools/issues/1228),
part of [eh-os#1940](https://github.com/EmpoweredHouse/eh-os/issues/1940), step 3 of D-205's plan.
It amends T-27's two details above; T-27 keeps the rest. Once ehos-tools no longer moves to `-dev`,
the `-dev` handling in `tag/1` and the install steps has nothing to drop, and goes in a later
change. Accepted by the user on 28 November 2026. Revisit if GitHub's `job` context changes, or if a utility service needs an `ehosctl`
newer than the release its pin names.
