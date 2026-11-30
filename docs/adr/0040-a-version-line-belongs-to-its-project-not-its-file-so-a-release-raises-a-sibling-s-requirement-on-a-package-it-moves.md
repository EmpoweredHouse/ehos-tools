---
status: accepted
date: 2026-11-30
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1288; EmpoweredHouse/eh-os#1982]
---

# T-40 · A version line belongs to its project, not its file, so a release raises a sibling's requirement on a package it moves; amends T-38

## Context and problem statement

[T-38](0038-a-component-of-several-packages-releases-each-at-its-own-version-under-the-tag-of-one-of-them.md)
gives each version file of a component with a `tag_project` the project whose version it carries.
`EhosRelease.Open` writes each entry of `version_files` with its own project's version. But
`EhosRelease.Merged` and both checks in `ehos-release.yml` read one project per file: `Merged`
maps each path to one version, and the jq programs take a path's project with `first(...)`. A file
whose lines carry two projects' versions is held to one of them.

ehos_contract needs such files. Its dashboard requires the engine and the graph renderer, and its
verifier the engine, in their `mix.exs`:

```elixir
@version "0.15.0"
@ehos_contract_requirement "~> 0.19.0"
@ehos_contract_graph_requirement "~> 0.12.0"
```

Mix holds a requirement to the sibling's version even when it finds the sibling by path. With the
engine moved to 0.20.0, `mix deps.loadpaths` in the dashboard stops with "the dependency does not
match the requirement "~> 0.19.0", got "0.20.0"". So a release that raises the engine's minor,
which any `Added`, `Changed`, `Deprecated` or `Removed` fragment does, fails its own checks on the
merge commit and gets no tag. The release pull request may not touch the requirement: `merged`
refuses a change to a file beyond its version lines. A pull request before the release cannot
raise it either, because `~> 0.20.0` does not resolve while the engine is still at 0.19.0. Under
`-dev`, the pull request after a release fixed it by hand; [eh-os D-205](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0205-a-release-is-one-pull-request-a-workflow-opens-from-changelog-fragments-and-tags-on-its-merge-main-keeps-the-last-released-version-and-a-component-pins-another-by-a-commit.md)
leaves no such pull request.

## Decision drivers

1. A release of ehos_contract passes its own checks whatever its fragments raise.
2. A package's requirement on a sibling names the versions it was tested with, so that a host
   cannot pair it with a sibling of another minor before 1.0.
3. The release pull request still changes only what the release writes, and the checks hold each
   line of it, before the App's token exists and on the merge commit (T-34).
4. Components that hold one project's lines per file release as they do today, with no change to
   their files.

## Considered options

1. **A version line belongs to its project.** An entry of `version_files` may name a file of
   another project; the release writes each line with its own project's version.
2. **A separate list of requirements** in the component, each a file, a line and the project it
   requires, beside `version_files`.
3. **Looser requirements in ehos_contract**, `~> 0.19` instead of `~> 0.19.0`, and no change to
   `ehos_release`.

## Decision outcome

Chosen option: **"A version line belongs to its project"**, because it keeps the requirements exact
(driver 2), needs no new key, since T-38's `project` already says whose version a line carries, and
changes only the checks that read a file as one version (drivers 3 and 4).

- **A file may hold the lines of several projects.** Each entry of `version_files` names its path,
  its line and its project, as T-38 has it. The same path with the same line twice is refused.
- **A release writes the lines of each project it moves**, each with that project's version, and
  leaves the lines of the others as they are. `EhosRelease.Open` does so already.
- **A file changes on those lines alone.** `EhosRelease.Merged` and both checks in
  `ehos-release.yml` hold, for each version file the pull request changes, that every removed line
  is a line of a released project with a version below its new one, and every added line is that
  line with the project's new version. A line of a project the release does not move stays as it
  was; a file none of whose lines belongs to a released project does not change.
- **Each line is read with its project's version** on the merge commit, where `Merged` checks that
  the file holds it.

ehos_contract names its requirements in `.github/ehos-release.json`:

```json
{"path": "packages/ehos_contract_web/mix.exs",
 "line": "  @ehos_contract_requirement \"~> {version}\"",
 "project": "ehos_contract"}
```

and a release that moves the engine to 0.20.0 writes `~> 0.20.0` into the dashboard and the
verifier, even when it does not release them.

Released as `ehos_release` 0.3.0; ehos_contract moves its pins to the commit its tag names.

### Consequences

- Good, because every release of ehos_contract resolves, and a package's requirement on a sibling
  follows the sibling's release without a pull request of its own.
- Good, because T-38's configuration gains no key, and ehos-tools' and eh-os's components do not
  change.
- Bad, because a release now changes a package's `mix.exs` without releasing that package: the
  dashboard at 0.15.0 on `main` requires an engine 0.20.0 that its published 0.15.0 did not.
  Mitigation: what a host installs is the tag's commit, where both agree; the dashboard's next
  release carries the requirement it was tested with.
- Bad, because a patch of the engine raises the requirement to `~> 0.19.1`, narrower than the
  dashboard needs. Mitigation: the packages are released and installed together, at one tag.
- Bad, because the shell checks in `ehos-release.yml` grow from a file's project to each line's,
  and they are harder to test than the package. Mitigation: `ReleaseWorkflowTest` runs both on a
  file that holds two projects' lines.

### Confirmation

- `EhosRelease.MergedTest` fails when a merge is accepted that changes the line of a project it does
  not release, leaves a released project's line unchanged in a file it changes, or moves a line's
  version back; or when one that raises a requirement line with its project is refused.
- `EhosRelease.OpenTest` fails when a release that moves one project of a file writes the other
  project's line.
- `EhosRelease.ConfigTest` fails when the same path with the same line twice is accepted.
- `ReleaseWorkflowTest` in `packages/review` fails when either shell check holds a file with two
  projects' lines to one version.
- A dry run of `mix ehos_release.open ehos_contract` on a copy of ehos_contract with an engine
  fragment that raises the minor, recorded on EmpoweredHouse/ehos-tools#1288.

## Pros and cons of the options

### A version line belongs to its project

- Good, because T-38's `project` already says it, so the configuration reads as it does.
- Bad, because a version file is no longer one project's, and the checks read it line by line.

### A separate list of requirements

- Good, because a version file stays one project's, and a requirement is named as one.
- Bad, because it is a second key whose entries hold the same three fields as `version_files`,
  checked by the same code.

### Looser requirements in ehos_contract

- Good, because no tool changes.
- Bad, because before 1.0 a minor can break a host, and `~> 0.19` would accept a dashboard with an
  engine 0.25.0 that it was never tested with, once the packages are on Hex.

## More information

Decided under [EmpoweredHouse/ehos-tools#1288](https://github.com/EmpoweredHouse/ehos-tools/issues/1288),
part of [eh-os#1982](https://github.com/EmpoweredHouse/eh-os/issues/1982), step 5 of D-205's plan.
The choice between changing `ehos_release` and loosening the requirements was the user's, on
eh-os#1982. It amends T-38's version files, which T-38 gave one project each. Revisit if a
requirement needs a form other than `{version}` on one line, such as a range of two versions.
