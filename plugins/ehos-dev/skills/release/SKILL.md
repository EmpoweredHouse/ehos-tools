---
name: release
description: Use when a pull request changes what a user of a package sees, when the user asks to release, tag or publish EHOS, ehosctl, a package of ehos-tools (ehos_app, ehos_design, ehos_bus, …), ehos_contract or a Claude Code plugin, when a release job, the release workflow or the Changelog check fails, and after a tag is pushed — the changie fragment, the release through ehos_release's workflow, and the plugin's tag, the same in eh-os, ehos-tools and ehos_contract (eh-os D-91, D-205).
---

# Releasing EHOS and the components around it

eh-os, ehos-tools and ehos_contract release as eh-os's
[D-91](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0091-every-component-releases-the-same-way-and-says-which-interfaces-it-produces-and-accepts.md)
and
[D-205](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0205-a-release-is-one-pull-request-a-workflow-opens-from-changelog-fragments-and-tags-on-its-merge-main-keeps-the-last-released-version-and-a-component-pins-another-by-a-commit.md)
decided, and as eh-os's [docs/releases.md](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/releases.md)
describes: a pull request adds a changie fragment, a release is one pull request that a workflow
opens from the fragments and tags on its merge, and `main` keeps the last released version, with no
`-dev`. The workflow is `ehos-release.yml` of ehos-tools' `ehos_release`
([T-34](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0034-d-205-s-release-workflow-is-ehos-release-a-package-and-a-reusable-workflow-tagged-ehos-release-v-that-a-repository-calls-around-its-own-costly-checks.md)),
which each repository calls from its own `release-pull-request.yml`.

This skill is how to apply them. When it and the repository's own rules disagree, the
repository is right and this skill is fixed. Read them first: in eh-os, `docs/releases.md`, which
its `CONTRIBUTING.md` points to; in ehos-tools, `CONTRIBUTING.md`, "Versions and releases"; in
ehos_contract, `CONTRIBUTING.md`, "Changelogs and releases".

## The components

| Component | Repository | Changelog | Tag | Marked latest |
| --- | --- | --- | --- | --- |
| `ehos` | eh-os | `CHANGELOG.md` | `vX.Y.Z` | yes |
| `ehosctl` | ehos-tools | `packages/ehosctl/CHANGELOG.md` | `vX.Y.Z` | yes (mise installs the latest) |
| `ehos_app`, `ehos_design`, `ehos_diagrams`, `ehos_platform`, `ehos_tunnel`, `ehos_bus`, `ehos_release` | ehos-tools | `packages/<package>/CHANGELOG.md` | `<package>-vX.Y.Z` | no |
| `ehos_contract` and its packages | ehos_contract | each `packages/*/CHANGELOG.md` | `vX.Y.Z`, following the engine's version; each package keeps its own version | yes |
| The Claude Code plugins: `ehos-core`, `ehos-dev`, `ehos-app` (ehos-tools), `ehos-contract` (ehos_contract) | the plugin's | none | `<plugin>-vX.Y.Z` (`ehos-contract-plugin-vX.Y.Z`), with no GitHub release | — |

The component of a release is a key of the repository's `.github/ehos-release.json`: `ehos`,
`ehosctl` or another package of ehos-tools, `ehos_contract`.

## A changelog fragment, in every pull request that needs one

1. **Does a user of the package see the change?** A route, a field or a refusal of an API, a page,
   a command or its output, a chart value, a document's schema, a library's public function or
   module, what an engine verifies. If yes, it needs a fragment. Tests, docs a user does not read,
   CI and a refactor nobody can observe do not.
2. **Write it with changie**, at the root of the repository, in the pull request that makes the
   change:
   `changie new --interactive=false --projects <package> --kind <Kind> --body "<line>" --custom Breaking=<Yes|No> --custom Issue=EmpoweredHouse/<repo>#<n>`.
   It writes a file in `.changes/unreleased/`. The kind is one of Keep a Changelog's six: `Added`,
   `Changed`, `Deprecated`, `Removed`, `Fixed`, `Security`. `Issue` is an issue of eh-os,
   ehos-tools or ehos_contract, as `owner/repo#n`; the release prints it after the line. Plain
   `changie new` asks for each field. Each repository pins changie for mise, in `mise.toml` or
   `.tool-versions`.
   - **eh-os**: the package is `ehos`.
   - **ehos-tools**: a change to `ehos_platform` that `ehosctl` ships names both
     (`--projects ehos_platform,ehosctl`).
   - **ehos_contract**: one of its four packages, and every kind asks one more field: add
     `--custom MovesVerdict=<Yes|No>`, or changie refuses the fragment. `Yes` is a change that can
     move a verdict, what the conformance report or the dashboard prints; its line starts with
     `**Moves a verdict:**`, and the release raises the minor.
3. **Say what changed for the reader, in their words**: "`ehosctl installation` prints where the
   installation runs", not "Add Ehosctl.Installation". Name no internal module unless it is the
   package's public API.
4. **A breaking change** is `Breaking=Yes`, and its line says what the reader has to do. The
   release starts the line with `**Breaking:**`.
5. **No fragment?** Put `No changelog: <why>` on a line of the pull request's description. The
   Changelog check fails a pull request that changes a package's code with neither.
6. **Never edit a `CHANGELOG.md`, a file in `.changes/<package>/` or a version.** Only the release's
   pull request does. The Changelog check fails any other pull request that changes released
   notes, and in eh-os and ehos_contract one that changes a version too. To correct a line before
   its release, edit its fragment.

## Releasing a component

The user decides when to release, starts the workflow and merges the pull request. Each of these
steps needs the user's go, given for that step: start or re-run the release workflow or a release
job, close a release's pull request or delete its branch, merge, tag, push a tag. A re-run of a
tag's release job publishes the release, and a re-run of the release workflow's run tags.

1. **Start it on `main`**: `gh workflow run release-pull-request.yml --ref main -f action=open
   -f component=<component>`. The fragments give the lowest version: one that adds, changes,
   deprecates or removes something raises the minor, a fix or a security fix the patch unless it
   breaks something. Add `-f version=X.Y.Z` to release a higher version.
2. **The workflow opens `release/<component>-X.Y.Z`** with the release App's token: the version
   files, each changelog's new section, `.changes/<package>/X.Y.Z.md`, the fragments removed, and
   nothing else. Its description holds the notes of the release, with each fragment's issue and
   whether it is still open. An open issue may be unfinished work. A wrong version is not fixed in
   the pull request, which only the App may push to: on the user's go, close it, delete its
   branch, and start again with `version`.
3. **An administrator merges it.** The workflow tags only a merge by an administrator. On the push
   of the merge, it checks the merge commit again, then runs the repository's costly checks on it
   once, with no cache. If everything passes, the App tags the merge commit with an annotated tag
   whose message names the run: `ehos-release: run <id>`.
4. **The tag publishes.** The repository's release job publishes a GitHub release whose notes are
   the version's section, with `release.json`. Nothing moves to a `-dev` after it: `main` keeps the
   released version.
5. **When the workflow does not tag**, it opens an issue that says why; if it failed before it
   decided, read its run for the merge commit. First check whether the tag exists
   (`git ls-remote --tags origin <tag>`): if it does, the workflow tagged before it failed, so
   the failed jobs of the tag's release job are re-run, on the user's go. If it does not:
   - a check that failed by chance: the failed jobs of the same run are re-run, on the user's go;
   - a reason outside the commit that can change (a runner, a setting, a pin's tag): the user
     starts the tagging again on `main` with
     `-f action=tag -f commit=<the whole SHA of the merge commit>`;
   - a reason in the merge commit itself (its code fails a costly check, or someone who is not an
     administrator merged it): a new run fails the same way. The release used the fragments, so the
     next one needs them again: what the repository's `CONTRIBUTING.md` says, a pull request that
     adds the failed version's lines back as fragments, or a revert of the release's pull request.
     The failed attempt keeps no tag and no GitHub release.

   Never tag a release by hand. In eh-os and for `ehosctl`, the release job refuses a tag whose
   message does not name the release workflow's run, and publishes nothing; for another package of
   ehos-tools and in ehos_contract, it publishes a release that the costly checks never ran on. A
   plugin is the one exception ("Releasing a Claude Code plugin").
6. **The release job stops**, publishing nothing, when the tag is not of its component's form, its
   commit is not on `main`, `mix.exs` says another version, or the changelog's section is missing
   or empty. The job reads the tag's commit, so a fix on `main` does not change what it reads.
   - If the cause is outside the commit, such as, in eh-os, an image index that CI has not
     published yet, or a setting of the repository: wait for it, or the user changes the setting.
     Then ask the user to re-run the job.
   - If the cause is in the tagged commit, such as a fragment that wrote an empty section, a
     re-run fails again. Fix the cause in a pull request, never by an edit of a `CHANGELOG.md` or
     of the version: the next release's pull request writes both. The release used the
     fragments, so the same or another pull request adds the failed version's lines back as
     fragments; for `ehosctl`, see `@unpublished` in "Repository specifics". Then the user starts
     a new release, of the next version. Do not revert the release's pull request: the Changelog
     check refuses a change to released notes and the version, and its tag stays, so the workflow
     refuses the same version again.
   - If the cause is in the tag itself, its form or a commit that is not on `main`, a re-run fails
     again. Leave the tag, and tell the user. The next release must be of a higher version than
     that tag, with `-f version`; if a release's pull request used the fragments, add them back as
     in the case above; for `ehosctl`, see `@unpublished` in "Repository specifics".

   Never move or delete a pushed tag. A published release cannot change: a wrong one is corrected
   by the next version.

### Repository specifics

- **eh-os**: the component is `ehos`, and the version files are `mix.exs` and `version` and
  `appVersion` of `deploy/charts/ehos/Chart.yaml`. The costly checks are every tier of the cluster
  tests. The release job also stops when CI on `main` has published no image index for the commit:
  if the tag came first, ask the user, then re-run the job after CI finishes. It publishes the
  chart to GHCR and the archive of the OpenTofu modules with the release. The repository variable
  `RELEASE_BOT_SLUG` must name the App before the first release.
- **ehos-tools**: the costly checks are `ci.yml`: every package's gate, the binaries, and for
  `ehosctl` `e2e` on four platforms. `release-ehosctl.yml` publishes the binaries of the run the tag
  names; `release-package.yml` publishes any other package.
  - `ehosctl`:
    - From the push of its tag until the template's pin moves, `Ehosctl.TemplateTest` fails each
      pull request that runs `ehosctl`'s tests: the test asks for the pin of the newest `v*` tag
      on `main`. When the release is marked latest and installs everywhere, the job `pin` of
      `release-ehosctl.yml` starts `ehosctl-pin.yml` on `main`. That workflow checks the release
      and its binary. Then the release App opens the pull request "The template CI runs ehosctl
      X.Y.Z" from the branch `pin/ehosctl-X.Y.Z`. Do not open a second pull request by hand.
    - If an `install` job or the job `pin` fails or is cancelled, `ehosctl-pin.yml` does not
      start. No issue opens. Read the run. Then, on the user's go, run its failed or cancelled
      jobs again within 30 days.
    - If a run of `ehosctl-pin.yml` is cancelled, no issue opens. On the user's go, start it
      again on `main` with the version.
    - The person who released reviews the pin's pull request and merges it. Before the merge,
      check every item of its Review list:
      - the notes of the release change nothing that the generated CI reads;
      - the fragment says what changed for an application, and no other unreleased fragment says
        that the CI runs an older `ehosctl`;
      - the release App made every commit on `pin/ehosctl-X.Y.Z`, since a person with write
        access can push to it;
      - no pin pull request for an older version is open. Close one on the user's go;
      - the checks pass.
    - If `ehosctl-pin.yml` fails on `main`, it opens the issue "Move the template ehosctl pin to
      X.Y.Z" in place of the pull request. Read the cause in the run. Fix it. If
      `pin/ehosctl-X.Y.Z` exists with no open pull request, delete it on the user's go. Then, on
      the user's go, start the workflow again:
      `gh workflow run ehosctl-pin.yml --ref main -f version=X.Y.Z`. If it fails the same way,
      find the cause.
    - On the user's go, open the pull request by hand only when the latest run of
      `ehosctl-pin.yml` on `main` for the version allows it. A later failure opens no second
      issue: it adds a comment with its run and its checked SHA-256. Find the runs with
      `gh run list --workflow ehosctl-pin.yml --branch main`: the name of each run holds its
      version. Wait for a run that is in progress. The latest run allows it when its step of
      `collect` that checks the binary passed, and no error names `SHA256SUMS`,
      `ehosctl_linux_x64` or an attestation. `gh run view <id>` then shows the checked SHA-256 as
      a notice: pin that one. Never pin one from an earlier run, or one that you read from
      `SHA256SUMS`.
    - Before you open it, check that X.Y.Z is still the latest release:
      `gh release view --json tagName`. If a newer release is the latest, do as the next bullet
      says for a newer release.
    - Do not take the steps by hand when the latest run succeeded, or when it shows no checked
      SHA-256. Read why in its summary:
      - If a newer release is the latest, the pin moves to that release, not to X.Y.Z. Follow
        the pull request or the issue of the newer release. If neither exists, read the run of
        `release-ehosctl.yml` for the newer release. Wait while its jobs `install` and `pin` run.
        If one failed or was cancelled, do as the bullet on a failed `install` job or job `pin`
        says. If they passed, read the run of `ehosctl-pin.yml` for the newer release, and wait
        while it runs.
      - Otherwise, nothing shows that the binary passed its checks. Start the workflow again, as
        the bullet above says.
    - Open the pull request by hand from `pin/ehosctl-X.Y.Z`, so that a later start of the
      workflow opens no second one.
    - A person who did not write the pull request by hand reviews it. Do the items of the Review
      list above, except the commits of the release App. Check that the diff changes only the
      files that the steps of the issue name. Check that `PINNED_EHOSCTL_SHA256` is the SHA-256
      that the latest run checked.
    - CI keeps the release run's `ehosctl` artifact for 7 days from its build. After that,
      neither an approval of `publish` nor a re-run of `release-ehosctl.yml` can publish the tag,
      and a new run cannot replace it, since the tag names that run. The next version is the
      release, as for a fault in the tagged commit in step 6, and the tag stays.
    - A `vX.Y.Z` tag on `main` that can no longer publish goes into `@unpublished` of
      `Ehosctl.TemplateTest`, in a pull request as soon as that is known: after its artifact
      expired, a fault in its commit that stops its release job, or a fault in the tag itself,
      such as a tag made by hand. Never add a tag whose `publish` waits for approval while its
      artifact is kept: once it publishes, the test would no longer ask for its pin.
  - `ehos_app`: before its release, point `ehos-app plugin` in `packages/ehos_app/priv/pins.json`
    at the commit the `ehos-app-vX.Y.Z` tag names; the release refuses a commit no protected tag
    names. Releasing `ehos_app` is not enough for new applications: `ehosctl` pins it
    (`packages/ehosctl/priv/pins.json`), so moving that pin is a release of `ehosctl`.
  - `ehos_design`: `ehos_app` pins it for new applications, so moving that pin is a release of
    `ehos_app`.
  - `ehos_release`: eh-os and ehos_contract pin the commit its tag names, in their calls of
    `ehos-release.yml` and `ehos-pins.yml`.
- **ehos_contract**: the component is `ehos_contract`. Each package with fragments moves to its
  own next version, and every release moves the engine, whose version the tag `vX.Y.Z` is: when
  only other packages changed, the engine moves by a patch whose section says so. The costly checks
  are `ci.yml`. After a revert, the branch `release/ehos_contract-X.Y.Z` is deleted, on the user's
  go, before a new release of the same version.

### See a release before starting it

Start any run of this section only when the user asks. The release job started by hand on a
commit of `main` writes into its summary what a release of that commit would publish, and
publishes nothing:

- eh-os: `gh workflow run Release -f ref=main`;
- ehos_contract: `gh workflow run release.yml -f ref=main`;
- a package of ehos-tools: `gh workflow run release-package.yml -f package=<package> -f ref=main`.

`ehosctl` has no such job: CI builds its binaries and `release.json` from the branch it runs on,
as the run's artifact, and writes no summary (`gh workflow run CI --ref main`). That run also
starts `e2e` on four platforms, which takes about 20 minutes on macOS.

To read the notes of the next release, read the description of its pull request.

## Releasing a Claude Code plugin

A plugin is the exception: it has no changelog and no release workflow.

1. **Raise `version`** in the plugin's `.claude-plugin/plugin.json`, in the pull request that
   changes the plugin. In ehos-tools, CI's `changelog` check fails a change to a plugin under a
   version that already has its tag (`mix review.plugins`). A change to `ehos-core` raises
   `ehos-dev`'s and `ehos-app`'s versions too, and a change to `ehos-app` its version in
   `packages/ehos_app/priv/pins.json`; ehos-tools' `CONTRIBUTING.md` has the steps.
2. **Tag the merge commit**, on the user's go for the tag. `<tag>` is the plugin's tag from the
   table: `<plugin>-vX.Y.Z`, and `ehos-contract-plugin-vX.Y.Z` in ehos_contract. Take the SHA from
   the merged pull request (`gh pr view <n> --json mergeCommit`), check that
   `git merge-base --is-ancestor <sha> origin/main` succeeds after a `git fetch`, and that
   `git show <sha>:plugins/<plugin>/.claude-plugin/plugin.json` holds `X.Y.Z`. Then
   `git tag <tag> <sha>` and `git push origin refs/tags/<tag>`. Push only the plugin's tags: a
   change to `ehos-core` puts three on the same commit, each checked against its own
   `plugin.json`. A tag publishes no GitHub release. A project's marketplace `ref` names the tag,
   so it never moves.
3. **Who takes it.** `ehos-dev`, and `ehos-core` with it, reach eh-os, ehos-tools and
   ehos_contract: each moves the `ref` of its marketplace to the new `ehos-dev` tag, in a pull
   request of its own, in `.claude/settings.json` (in ehos_contract,
   `.claude/settings.team.json`). `ehos-app` and `ehos-contract` reach applications through the
   pin of `ehos_app`'s installer. The repository's `CONTRIBUTING.md` says how a machine that
   already has the marketplace takes the new tag.

## `release.json`

Every release carries it, schema `ehos.release/v1`: `component`, `version`, `commit`, the
interfaces it `produces` and `accepts` (`ehos.yaml/v2`, `ehos.api/v1`, …), what it `requires` of
other components, and per component `image`, `chart`, `modules` and `migrates` (EHOS), `pins`
(`ehosctl`) or `packages` (ehos_contract). `docs/releases.md` lists the fields. When a change makes
a component produce or accept another interface version, the code the release job reads it from
changes with it, in the same pull request; never edit a `release.json` by hand.
