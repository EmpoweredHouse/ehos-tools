---
status: accepted
date: 2026-12-14
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1614]
---

# T-57 · Under `.changes/`, a release removes only the fragments of the projects it moves and adds only their notes, and each stage finds a fragment's project by its file name; `merged` also reads it at the commit before the merge; amends T-34

## In short

A release pull request could add, change or delete any file in the changes directory, and still get its tag. For example, a release of one package could delete the notes of an earlier release of another package. Now each of the three stages of a release accepts only two changes there. One is a removed fragment of a package that the release moves. The other is the new notes of that package at its new version. A stage finds the package of a removed fragment from the start of its file name. The stage after the merge also reads the fragment as it was before the merge, so a wrong name cannot hide another package's fragment.

## Context and problem statement

[T-34](0034-d-205-s-release-workflow-is-ehos-release-a-package-and-a-reusable-workflow-tagged-ehos-release-v-that-a-repository-calls-around-its-own-costly-checks.md)
lets the `open` stage's patch change "a file under `.changes/`", and the stages `merged` and `tag`
accepted any added, modified or removed file there. What a release writes there is narrower: it
removes the fragments of the projects it releases from `.changes/unreleased/`, and adds
`.changes/<project>/X.Y.Z.md` for each of them. A mistake or a hand edit on a release branch, such
as a deleted section of another package's released notes, passed all three stages
([#1614](https://github.com/EmpoweredHouse/ehos-tools/issues/1614), found in the review of #1611).

A removed fragment is gone from the merge commit, so a stage that checks it must find whose it
was. changie names a fragment `<project>-<kind>-<time>.yaml`, and every fragment in ehos-tools,
eh-os and ehos_contract is named so (checked on 2026-12-14), but nothing refused one named
otherwise.

## Decision drivers

- The same rule holds in `open`, `merged` and `tag`, also for a rename under `.changes/`, which
  #1611 reads as a removal and an addition.
- A release as it is today still passes: ehos-tools #1589, eh-os's `ehos` 0.41.0, ehos_contract's
  0.22.0, a component with a tag project.
- The jobs that hold the release App's key run `gh`, `git` and `jq` alone (T-34).
- What ties a fragment's name to its project is checked outside the job `collect`, which runs the
  caller's dependencies.

## Considered options

1. Each stage finds a removed fragment's project by its file name; `merged` also reads the
   fragment at the merge commit's first parent, through GitHub's API.
2. Each stage reads the removed fragment's `project:`: `open` from its checkout, `merged` and `tag`
   from GitHub.
3. The file name alone, in all three stages.

## Decision outcome

Chosen option: **"The file name in each stage, and the fragment's text in `merged`"**, because it
holds the same rule in the three stages with what each already reads, and the one stage that may
run Elixir checks that the name tells the truth with `Fragment`'s own parser.

Under `.changes/`, each stage accepts only:

- a **removed** `.changes/unreleased/<project>-….yaml` of a project the release moves;
- an **added** `.changes/<project>/X.Y.Z.md` of a project the release moves, at the version it
  moves to.

A project the release moves is, in a component of one version, each of its `changie_projects` at
the release's version, and in a component with a tag project (T-38), each of its
`changie_projects` whose notes the release adds. A fragment's project, from its name, is the
longest project key it starts with, before a hyphen: in `merged` and `Fragment.read/3`, of every
key in `.changie.yaml`; in `open` and `tag`, which read `.github/ehos-release.json` alone, of the
component's projects. `Fragment.read/3` refuses a fragment of the projects it is asked for whose
name does not start with its project, and every fragment of those projects that ends in `.yml`, which no stage lets a release remove, so `open` stops
such a release before its pull request exists, and `changelog.yml` refuses one on an ordinary pull request of ehos-tools.

### Consequences

- Good, because a release can no longer delete or change another package's notes or fragments,
  or its own released notes, at any stage.
- Good, because the rule reads the same in the three stages, and a test of each holds it.
- Bad, because a fragment named otherwise than changie names it is refused: its release stops at
  `open` until it is renamed. ehos-tools refuses one on its pull request; eh-os and
  ehos_contract do so once their own changelog checks are changed.
- Bad, because `open` and `tag` hard-code `.changes/unreleased/`, and `merged` reads the directory
  from `.changie.yaml`. A repository with another `unreleasedDir` is refused by `open`, so nothing
  is deleted; all three repositories use `unreleased`. Risk accepted on #1614.
- Bad, because `open` and `tag` know the component's project keys alone. A key with a hyphen of
  another component that starts with a key of this one (`shop-ui` beside `shop`) is read as this
  one's there; `merged`, which knows every key and reads the fragment, refuses it. No key of the
  three repositories has a hyphen.
- Neutral: eh-os and ehos_contract keep the old rule until they move all three stages to the
  `ehos_release` tag that carries this one.

### Confirmation

- `EhosRelease.MergedTest` and `EhosRelease.FragmentTest`, in `packages/ehos_release`.
- `ReleaseWorkflowTest` in `packages/review`: the `tag` job's jq through `tag_check`, and the
  `open` job's step run on a patch of a checkout.
- `ChangelogWorkflowTest` in `packages/review`, for the name check on a pull request.

## Pros and cons of the options

### The file name in each stage, and the fragment's text in `merged`

- Good, because `open` and `tag` stay `git` and `jq`, and `merged` reads with the parser the
  release already uses.
- Bad, because `merged` asks GitHub for one file for each removed fragment.

### The fragment's `project:` in each stage

- Good, because no stage trusts a name.
- Bad, because it needs a YAML reader in the shell of `open` and `tag`, which hold the key, and
  GitHub leaves the patch text out of a large file.

### The file name alone

- Good, because it is the smallest change.
- Bad, because only `collect`, which runs the caller's dependencies, would tie a name to its
  project, and the changelog checks of eh-os and ehos_contract do not refuse a misnamed fragment.

## More information

Decided under [#1614](https://github.com/EmpoweredHouse/ehos-tools/issues/1614), whose plan and red
team report hold the discussion. Amends T-34, whose `open` stage allows "a file under
`.changes/`".
