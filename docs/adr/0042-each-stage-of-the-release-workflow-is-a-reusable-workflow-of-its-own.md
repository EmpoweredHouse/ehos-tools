---
status: accepted
date: 2026-11-30
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1301; EmpoweredHouse/eh-os#1982]
---

# T-42 · Each stage of the release workflow is a reusable workflow of its own, `ehos-release-open.yml`, `ehos-release-merged.yml` and `ehos-release-tag.yml`, holding only that stage's jobs; amends T-34, T-38 and T-40

## Context and problem statement

[T-34](0034-d-205-s-release-workflow-is-ehos-release-a-package-and-a-reusable-workflow-tagged-ehos-release-v-that-a-repository-calls-around-its-own-costly-checks.md)
builds D-205's release workflow as one reusable workflow, `ehos-release.yml`, with three stages
chosen by an input `stage`. A repository's `release-pull-request.yml` calls it three times: `open`,
`merged` and `tag`, with its own costly checks between `merged` and `tag`.

GitHub draws every job of a called workflow for each call that runs, the jobs its `if:` skips too,
and names each one `<caller job> / <called job>`. `ehos-release.yml` has seven jobs. A run of
`action=open` therefore draws the seven jobs under `open`, of which two run, and the graph of a
release's merge draws seven under `merged` and seven under `tag`. Since the called jobs carry the
stage in their names as well, a box reads `open / merged, find the release`: a job of the stage
`merged`, skipped in the call `open`. On 30 November 2026, a run of ehos-tools'
`release-pull-request.yml` with `action=open` listed 10 jobs, of which 2 ran, and the run of
`ehosctl` 0.57.0's merge listed 38, of which 26 ran, the costly checks of `ci.yml` among them. A
maintainer who reads the run to see what the release did, or why it stopped, has to find the jobs
that ran among the ones that never could.

[T-38](0038-a-component-of-several-packages-releases-each-at-its-own-version-under-the-tag-of-one-of-them.md)
and [T-40](0040-a-version-line-belongs-to-its-project-not-its-file-so-a-release-raises-a-sibling-s-requirement-on-a-package-it-moves.md)
name `ehos-release.yml` where they describe the two shell checks before the token: the one in the
stage `open` and the one in the stage `tag`.

## Decision drivers

- What T-34 makes safe stays exactly as it is: the jobs that name the environment `release-app`,
  what they run, what they check before they mint the App's token, and the one caller workflow
  that passes the key by name.
- A run's graph shows the jobs of the stage it ran, named without words the caller job's name
  already says.
- A caller changes as little as it can: the same caller jobs, inputs, outputs and secrets.

## Considered options

1. One reusable workflow per stage, each holding only its own jobs
2. One reusable workflow, as today, with shorter job names
3. One reusable workflow called once, which runs every stage

## Decision outcome

Chosen option: **"One reusable workflow per stage"**, because it is the only one of the three that
draws a run's jobs alone, without moving the caller's costly checks or any rule of T-34.

- **`ehos-release.yml` becomes three files**: `ehos-release-open.yml` (the jobs `collect` and
  `open`), `ehos-release-merged.yml` (`find`, `check` and `verdict`, and the workflow's outputs
  `release`, `component`, `version` and `refused`) and `ehos-release-tag.yml` (`tag` and
  `refuse`). Each job keeps its steps, permissions, environment and checks as they were. The input
  `stage` and the `if: inputs.stage == …` that each job read go: a file is its stage. Each file
  declares only the inputs its jobs read, and only `open` and `tag` declare the App's two secrets.
- **A job's name drops the stage**, which the caller job's name says: `open / collect`,
  `open / pull request`, `merged / find the release`, `merged / check the merge commit`,
  `merged / verdict`, `tag / tag`, `tag / refused`.
- **A caller's jobs stay as T-34 lists them**, each calling its stage's file without the input
  `stage`. A caller job whose `if:` is false draws one skipped box, so a run of `action=open` shows
  `open`'s two jobs and one box each for `merged`, `checks` and `tag`.
- **`ehos-release.yml` is deleted.** A caller pins it by a commit whose tag names it, which GitHub
  still serves, so eh-os and ehos_contract keep releasing at their pin until they move, each in a
  pull request of its own. `EhosRelease.Producers` keeps its path beside the three new ones, under
  the same prefix `ehos_release-v`, so that their pin checks pass meanwhile.
- **The key's rule names two files instead of one** in ehos-tools: no workflow but
  `release-pull-request.yml`, `ehos-release-open.yml` and `ehos-release-tag.yml` names the secrets
  or the environment `release-app`. `ehos-release-merged.yml` holds no key, and the rule now says
  so. `EhosRelease.Workflows` holds this in a release's checks, and `ReleaseWorkflowTest` on every
  pull request.

Where T-34, T-38 and T-40 say `ehos-release.yml`, read the file of the stage they describe: the
check of the patch is `ehos-release-open.yml`'s, the check of the pull request before the tag is
`ehos-release-tag.yml`'s. Nothing else in them changes.

### Consequences

- Good, because a run's graph shows the stage it ran: two jobs and three skipped boxes for
  `action=open`, and for a merge the jobs of `merged`, the caller's checks and the jobs of `tag`.
- Good, because each file is shorter and reads only its own inputs, and the file that holds no key
  is no longer allowed to name it.
- Bad, because the change is breaking for every caller: its three `uses:` lines name new files, and
  the `with:` of each loses `stage`. eh-os and ehos_contract move in pull requests of their own;
  until then they release with the version they pin, and a fix in a later `ehos_release` does not
  reach them.
- Bad, because the steps the stages share, the checkout of ehos-tools at `job.workflow_sha` and the
  build of `ehos_release`, were already written twice, once in `collect` and once in `check`, and
  now sit in two files. A composite action would share them, but it is a third kind of file that a
  caller fetches and the key's rule would have to read; two copies in the files a test reads are
  simpler.
- Neutral: a release of ehos-tools calls its own three files at the commit being released, as it
  called its own `ehos-release.yml`.

### Confirmation

`ReleaseWorkflowTest` in `packages/review` fails if a stage's file holds a job of another stage or
an input `stage`, if a workflow but `release-pull-request.yml`, `ehos-release-open.yml` and
`ehos-release-tag.yml` names the key or `release-app`, if a job that names `release-app` runs
anything but a checkout, `git`, `gh`, `jq` and the token action, or mints the token before its
checks, and if `release-pull-request.yml` calls a stage with another file than its own.
`EhosRelease.WorkflowsTest` fails if a release's check of the key allows another file.
A doctest of `EhosRelease.Producers` holds a pin of a stage's file to `ehos_release-v`. The first run of
`release-pull-request.yml` with `action=open` after the change shows the graph described above.

## Pros and cons of the options

### One reusable workflow per stage

- Good, because GitHub draws only the called file's jobs, and a skipped call as one box.
- Good, because no rule of T-34 moves: the same jobs, run the same way.
- Bad, because callers change three `uses:` lines and drop an input.

### One reusable workflow, as today, with shorter job names

- Good, because no caller changes.
- Bad, because GitHub still draws the seven jobs for each call that runs: `open / find the
  release` reads better than `open / merged, find the release`, but it is still a box for a job
  that could not run.

### One reusable workflow called once, which runs every stage

- Good, because one call draws each job once.
- Bad, because the caller's costly checks run between `merged` and `tag`, and a called workflow
  cannot call back into its caller: the checks would have to move inside ehos-tools' workflow,
  which would then know each repository's CI. T-34 keeps them the caller's own.
- Bad, because `open` runs on a dispatch and `merged` on a push: one call would still skip most of
  its jobs on each event.

## More information

Decided under [EmpoweredHouse/ehos-tools#1301](https://github.com/EmpoweredHouse/ehos-tools/issues/1301), part of
[eh-os#1982](https://github.com/EmpoweredHouse/eh-os/issues/1982), D-205's plan. The choice of one
file per stage over shorter names was the maintainer's, during step 5 of D-205's plan.
Revisit if GitHub stops drawing a called workflow's skipped jobs, which would make one file enough
again.
