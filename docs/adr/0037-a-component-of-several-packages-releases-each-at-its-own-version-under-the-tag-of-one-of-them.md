---
status: accepted
date: 2026-11-29
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1257; EmpoweredHouse/eh-os#1982]
---

# T-37 · A component of several packages releases each package at its own version, under the tag of the one package it names, which every release moves; amends T-34

## Context and problem statement

[T-34](0034-d-205-s-release-workflow-is-ehos-release-a-package-and-a-reusable-workflow-tagged-ehos-release-v-that-a-repository-calls-around-its-own-costly-checks.md)
lets a component of `.github/ehos-release.json` name several changie projects, and gives the
component one version. `EhosRelease.Open` takes the highest floor among the projects that have
fragments, batches each of them at that version, writes it into every version file of the
component, and names the tag after it. `EhosRelease.Merged` and the two checks in
`ehos-release.yml` hold every version file to that one version. Every component in ehos-tools and
eh-os has one project, so none of them has met this.

ehos_contract has four packages and one tag. [eh-os D-205](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0205-a-release-is-one-pull-request-a-workflow-opens-from-changelog-fragments-and-tags-on-its-merge-main-keeps-the-last-released-version-and-a-component-pins-another-by-a-commit.md)
keeps that: "each package is a changie project with its own section, the engine's computed version
names the tag". Its `CONTRIBUTING.md` adds two rules. Each package keeps its own version, because an
application requires each one at its own: a generated application requires `ehos_contract_auth`
`~> 0.19.0` while the engine is at 0.18.0. And every release moves the engine, since the tag is its
version: a release of another package alone moves the engine by a patch, and its section says
"Released with ehos_contract_auth 0.1.1; nothing in the engine changed."

As built, a release of `ehos_contract_auth` alone would move it to 0.20.1 and tag `v0.20.1`, a
version the engine never had. A release of the engine and the dashboard together would move the
dashboard from 0.15.0 to the engine's 0.20.0. Step 5 of D-205's plan cannot release ehos_contract
until `ehos_release` can.

## Decision drivers

1. The tag names one version that a reader can find: the engine's, in ehos_contract.
2. A package's version changes only when the package changes, so an application's requirement of it
   holds.
3. The components of ehos-tools and eh-os release as they do today, with no change to their files.
4. The release pull request and the checks on its merge stay what T-34 makes them: the patch is
   checked with `git` and `jq` before the App's token exists, and again on the merge commit.
5. No more pull requests per release than D-205's two acts: starting it, and merging it.

## Considered options

**How the packages of one component are versioned**

1. **Each at its own version, under the tag of one package the component names.**
2. **One version for all**, as `ehos_release` 0.1.1 does; ehos_contract gives up its rule.
3. **A component per package**, each with its own tag prefix.

**A release in which the tag's package has no fragment**

1. **The release moves it by a patch**, with a sentence that names what was released instead.
2. **The release is refused**, and the maintainer merges a fragment for it first.

## Decision outcome

Chosen options: **"Each at its own version, under the tag of one package"** and **"The release
moves it by a patch"**, because they keep ehos_contract's tag and versions as its applications
read them (drivers 1 and 2), change nothing for a component that does not ask for it (driver 3),
and need no extra pull request (driver 5).

- **A component may name `tag_project`**, one of its `changie_projects`. A component that names
  none works as today: one version for all its projects and files.
- **When it names one, each version file names its project** (`"project"` beside `path` and
  `line`), and every project has at least one version file.
- **Each project with fragments is batched at its own floor**, changie's `auto` for that project,
  and its version files are written with that version. A project with no fragment keeps its
  version and gets no section.
- **The tag project is always released.** The input `version` and the rule that the version is
  above the highest tag of the prefix apply to it. With no fragment of its own, it moves by a patch
  from its latest version (`changie latest`), and changie writes its section from a sentence that
  `tag_project_alone` in the component names, through `changie batch --allow-no-changes
  --header-path`. `{released}` in that sentence is replaced by each other released project with
  its version: "Released with ehos_contract_auth 0.20.1; nothing in the engine changed."
- **The branch and the tag carry the tag project's version**: `release/<component>-X.Y.Z` and
  `<prefix>X.Y.Z`. The pull request's description lists each released project with its version.
- **On the merge commit, a project's version is the one its added `.changes/<project>/X.Y.Z.md`
  says.** `EhosRelease.Merged` and the check in `ehos-release.yml` before the tag read it from the
  pull request's files, and hold that the tag project added one at the branch's version, that each
  version file of a released project holds its project's version on its version lines alone, and
  that the pull request changes no version file of a project it does not release. The check of the
  patch in the stage `open` holds the same with `git` and `jq`.
- **`EhosRelease.ChangieConfig` accepts `additionalChoices` on a kind**, which T-34 names for
  ehos_contract's `MovesVerdict` and 0.1.1 refuses. A choice holds the same keys as a custom field.

Released as `ehos_release` 0.2.0; ehos_contract pins the commit its tag names.

### Consequences

- Good, because ehos_contract keeps one tag and four versions, and a host's requirement of a
  package breaks only when that package changes.
- Good, because ehos-tools' and eh-os's `.github/ehos-release.json` do not change, and their
  components release exactly as with 0.1.1.
- Good, because a release of a package other than the engine needs no fragment written only to
  move the engine.
- Bad, because `ehos_release` now writes one line of a changelog that no person wrote, against D-91's
  hand-written changelog. Mitigation: the repository writes the sentence once, in its
  configuration, and the release pull request shows it before anyone merges it.
- Bad, because the version files, the merged checks and both shell checks in `ehos-release.yml`
  each learn a second shape, and the shell checks are harder to test than the package. Mitigation:
  the package's tests hold both shapes, and `ReleaseWorkflowTest` holds that both shell checks read
  each version file's project.
- Bad, because a project's version on the merge commit is read from the name of a file the pull
  request adds, and the job that computes it runs the caller's dependencies. Mitigation: only the
  App can push `release/*`; the job that holds its key, `EhosRelease.Merged` and the job that tags
  each hold every version file's new version above the one it replaces, and the pull request's
  description lists each project's version for the administrator who merges it.
- Neutral: the maintainer can raise only the tag project's version by input; another package goes
  higher through its fragments' kinds, which `MovesVerdict` already uses.

### Confirmation

- `EhosRelease.OpenTest` fails when a component with `tag_project` batches two projects at one
  version, writes a version file of a project with no fragment, names the tag after a project
  other than the tag project, or does not move the tag project by a patch with the configured
  sentence when it has no fragment; and when a component without `tag_project` releases otherwise
  than with 0.1.1.
- `EhosRelease.MergedTest` fails when a merge that changes a version file of a project it does not
  release, or holds a version other than the one its `.changes/` file names, is accepted.
- `EhosRelease.ConfigTest` fails when a `tag_project` outside `changie_projects`, or a version file
  without a project in such a component, is accepted.
- `EhosRelease.ChangieConfigTest` fails when `additionalChoices` is refused.
- A dry run of `mix ehos_release.open ehos_contract` on a copy of ehos_contract with its new files,
  recorded on EmpoweredHouse/ehos-tools#1257.

## Pros and cons of the options

### Each at its own version, under the tag of one package

- Good, because it is ehos_contract's release as its `CONTRIBUTING.md` describes it today.
- Bad, because the code has two shapes of a component.

### One version for all

- Good, because `ehos_release` 0.1.1 does it with no change.
- Bad, because the verifier, now at 0.20.0, and the graph, at 0.12.0, would jump to the engine's
  line at once, and every application's requirement of them would break.
- Bad, because a package with no change would still move its version, with no section to say why.

### A component per package

- Good, because each package would be a component as ehos-tools' are.
- Bad, because ehos_contract would have four tags, against D-205's one tag, and an application pins
  the commit of one tag for all four packages.
- Bad, because the engine would not move when another package is released, so `vX.Y.Z` would no
  longer say which packages a commit holds.

### The release moves the tag's package by a patch

- Good, because a release is still two acts of the maintainer.
- Bad, because the package writes one changelog sentence. See "Consequences".

### The release is refused

- Good, because every changelog line is written by a person.
- Bad, because each release of another package first needs a pull request whose only change is a
  fragment that says the engine did not change.

## More information

Decided under [EmpoweredHouse/ehos-tools#1257](https://github.com/EmpoweredHouse/ehos-tools/issues/1257),
part of [eh-os#1982](https://github.com/EmpoweredHouse/eh-os/issues/1982), step 5 of D-205's plan.
The choice between the three ways to version the packages was the user's, on eh-os#1982. It amends
T-34's component, which T-34 keeps for every component that names no `tag_project`. Revisit if a
second repository needs a component of several packages, or if ehos_contract gives each package its
own tag.
