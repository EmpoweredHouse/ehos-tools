---
name: release
description: Use when a pull request changes what a user of a package sees, when the user asks to release, tag or publish EHOS, ehosctl, ehos_app, ehos_design or ehos_contract, when a release job, the release workflow or the Changelog check fails, and after a tag is pushed — the changelog line (a changie fragment in ehos-tools), the release through ehos_release's workflow in ehos-tools, and the old way of a release and the move to the next -dev in eh-os and ehos_contract until they move (eh-os D-91, D-205).
---

# Releasing EHOS and the components around it

eh-os, ehos-tools and ehos_contract release as eh-os's
[D-91](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0091-every-component-releases-the-same-way-and-says-which-interfaces-it-produces-and-accepts.md)
decided and [docs/releases.md](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/releases.md)
describes, and they move one by one to
[D-205](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0205-a-release-is-one-pull-request-a-workflow-opens-from-changelog-fragments-and-tags-on-its-merge-main-keeps-the-last-released-version-and-a-component-pins-another-by-a-commit.md):
a release is one pull request that a workflow opens from changelog fragments and tags on its
merge, and `main` keeps the last released version. This skill is how to apply both. When it and the
repository's `CONTRIBUTING.md` disagree, `CONTRIBUTING.md` is right and this skill is fixed.

| Repository | How it releases now |
| --- | --- |
| ehos-tools | D-205: changie fragments, `release-pull-request.yml`, no `-dev` ([T-34](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0034-d-205-s-release-workflow-is-ehos-release-a-package-and-a-reusable-workflow-tagged-ehos-release-v-that-a-repository-calls-around-its-own-costly-checks.md)) |
| eh-os, ehos_contract | D-91 alone: `## [Unreleased]`, a release pull request by hand, a tag by hand, the next `-dev` (until step 4 and step 5 of D-205's plan move them) |

Read the repository's `CONTRIBUTING.md`, "Versions and releases", to know which applies.

## The components

| Component | Repository | Changelog | Tag | Marked latest |
| --- | --- | --- | --- | --- |
| `ehos` | eh-os | `CHANGELOG.md` | `vX.Y.Z` | yes |
| `ehosctl` | ehos-tools | `packages/ehosctl/CHANGELOG.md` | `vX.Y.Z` | yes (mise installs the latest) |
| `ehos_app`, `ehos_design`, `ehos_diagrams`, `ehos_platform`, `ehos_tunnel`, `ehos_release` | ehos-tools | `packages/<package>/CHANGELOG.md` | `<package>-vX.Y.Z` | no |
| `ehos_contract` and its packages | ehos_contract | each `packages/*/CHANGELOG.md` | `vX.Y.Z`, following the engine's version; each package keeps its own version | yes |

## A changelog line, in every pull request that needs one

1. **Does a user of the package see the change?** A route, a field or a refusal of an API, a page,
   a command or its output, a chart value, a document's schema, a library's public function or
   module. If yes, it needs a line. Tests, docs, CI and a refactor nobody can observe do not.
2. **Write it where the repository keeps unreleased lines**, in the pull request that makes the
   change, as one of `Added`, `Changed`, `Deprecated`, `Removed`, `Fixed`, `Security`:
   - **ehos-tools**: a changie fragment, never `CHANGELOG.md`:
     `changie new --interactive=false --projects <package> --kind <Kind> --body "<line>" --custom Breaking=<Yes|No> --custom Issue=EmpoweredHouse/<repo>#<n>`.
     A change to `ehos_platform` that `ehosctl` ships names both projects (`--projects
     ehos_platform,ehosctl`). `Issue` is an issue of eh-os, ehos-tools or ehos_contract; the
     release prints it after the line. changie is pinned in the root `mise.toml`.
   - **eh-os, ehos_contract**: a line under `## [Unreleased]` of the package's `CHANGELOG.md`, in
     its subsection; create the subsection if it is missing.
3. **Say what changed for the reader, in their words**: "`ehosctl installation` prints where the
   installation runs", not "Add Ehosctl.Installation". Under `## [Unreleased]`, add the issue or
   record in brackets and wrap at 100 columns; a fragment's `Issue` field does both.
4. **A breaking change** is `Breaking=Yes` in a fragment, or starts with `**Breaking:**` under
   `## [Unreleased]`, and says what the reader has to do.
5. **No line?** Put `No changelog: <why>` on a line of the pull request's description. The
   Changelog check fails a pull request that changes a package's code with neither.

Never change a package's version in a feature's pull request.

## Releasing a component of ehos-tools

The user decides when to release, starts the workflow and merges the pull request. Do not start
the workflow, merge or tag without being asked to.

1. **Start it on `main`**: `gh workflow run release-pull-request.yml --ref main -f action=open
   -f component=<component>`. Add `-f version=X.Y.Z` to release a higher version than the
   fragments give; before 1.0 a breaking line or an addition raises the minor, and a fix the
   patch.
2. **The workflow opens `release/<component>-X.Y.Z`** with the release App's token: the version in
   `mix.exs`, the section written into `CHANGELOG.md` and `.changes/<component>/X.Y.Z.md`, the
   fragments removed. Read its description: each fragment's issue and whether it is still open.
   An open issue may be unfinished work. A wrong version is not fixed in the pull request, which
   only the App may push to: close it, delete its branch, and start again with `version`.
3. **An administrator merges it.** On the push of the merge, the workflow checks the merge commit
   again, then runs `ci.yml` on it once: every package's gate, the binaries, and for `ehosctl`
   `e2e` on four platforms. If everything passes, the App tags the merge commit, and the tag
   names that run.
4. **The tag publishes.** `release-ehosctl.yml` publishes the binaries of the run the tag names;
   `release-package.yml` publishes any other package. Nothing moves to a `-dev` after it.
5. **When the workflow does not tag**, it opens an issue that says why and what to do: re-run a
   check that failed by chance on the same run; start the tagging again on `main` with
   `-f action=tag -f commit=<merge commit>` when the reason can change; revert the release pull
   request when the reason is in the merge commit itself. Never tag by hand: a tag without the
   run in its message publishes no `ehosctl`.
6. **Repository specifics:**
   - `ehos_app`: releasing it is not enough for new applications. `ehosctl` pins it
     (`Ehosctl.Template`), so moving that pin is a release of `ehosctl`.
   - `ehos_design`: `ehos_app` pins it for new applications, so moving that pin is a release of
     `ehos_app`.
   - `ehos_release`: eh-os and ehos_contract pin the commit its tag names, in their calls of
     `ehos-release.yml` and `ehos-pins.yml`.

## Releasing eh-os or ehos_contract, until they move

1. **Branch** `release/<component>-X.Y.Z` from `main`.
2. **Pick the version.** Before 1.0, a breaking line makes it a minor release; otherwise a minor
   for anything added and a patch for fixes only. The version on `main` is the next minor's
   `-dev`; a patch release drops to `X.Y.Z` of the current minor.
3. **Set it**: `X.Y.Z` in the package's `mix.exs` (and in eh-os, `deploy/charts/ehos/Chart.yaml`'s
   `version` and `appVersion`; in ehos_contract, each package whose changelog has lines under
   Unreleased gets its own next version; the tag follows the engine's).
4. **Move the lines**: rename `## [Unreleased]` to `## [X.Y.Z] - YYYY-MM-DD`, today's date, and put
   a new empty `## [Unreleased]` above it. Read the section as release notes: whoever upgrades
   reads it, and nothing else, to decide.
5. **Repository specifics:**
   - eh-os: once merged, wait for CI on `main` to pass Publish index for the merge commit; the
     release names that image.
   - ehos_contract: each package whose changelog has lines under Unreleased gets its own next
     version; the tag follows the engine's. Each package's section is part of the notes.
6. **Open the pull request** with `No issue: release of <component> X.Y.Z` unless an issue asked
   for it, review it as any change, and let the user merge it.
7. **The user tags the merge commit and pushes the tag.** If asked to do it:
   `git tag <tag> <merge commit>` and push that tag alone.
8. **Watch the release job.** It stops, publishing nothing, when the tag is not of its form, its
   commit is not on `main`, `mix.exs` says another version, the changelog's section is missing or
   empty, or (eh-os) no image was published for the commit. If the tag came before CI on `main`
   published the commit's image, ask the user, then re-run the job once it has: a re-run of a
   tag's job publishes the release. Otherwise fix the cause in a new pull request; never move a
   pushed tag.
9. **Move to the next `-dev`** in a pull request right after: `X.(Y+1).0-dev` in the same files.

The release job can be started by hand on a commit of main, and then writes into its summary what
a release of that commit would publish, and publishes nothing: in eh-os,
`gh workflow run release.yml -f ref=main`. In ehos-tools, `release-package.yml` started by hand
shows the section of the version in `mix.exs`.

## `release.json`

Every release carries it, schema `ehos.release/v1`: `component`, `version`, `commit`, the
interfaces it `produces` and `accepts` (`ehos.yaml/v2`, `ehos.api/v1`, …), what it `requires` of
other components, and per component `image` (EHOS), `pins` (`ehosctl`) or `packages`
(ehos_contract). `docs/releases.md` lists the fields. When a change makes a component produce or
accept another interface version, the code the release job reads it from changes with it, in the
same pull request; never edit a `release.json` by hand.
