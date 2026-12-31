---
name: release
description: Use when the user asks to release, tag or publish a component of eh-os, ehos-tools or ehos_contract, or a Claude Code plugin, when a release job, the release workflow or a pin after a release fails, and after a tag is pushed. Not for the changelog fragment of a pull request (`ehos-dev:changelog`).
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

## A changelog fragment

A pull request that changes what a user of a package sees adds a changie fragment.
`ehos-dev:changelog` says when and how.

## Releasing a component

The user decides when to release, starts the workflow and merges the pull request. Each of these
steps needs the user's go, given for that step:

- start or re-run the release workflow, a release job, or a workflow that a release starts;
- close a release's pull request, or one that a workflow of a release opened, or delete its branch;
- merge, tag, or push a tag.

A re-run of a tag's release job publishes the release, and a re-run of the release workflow's run
tags. In ehos-tools, `ehosctl-pin.yml` starts after an `ehosctl` release, and pushes a branch and
opens a pull request with the release App's token.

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
   - a reason in the merge commit itself (its code fails a costly check, someone who is not an
     administrator merged it, or a fragment merged after the release opened): a new run fails the
     same way. The failed attempt keeps no tag and no GitHub release. The release used the
     fragments, so the next one needs them again. Do what the repository's `CONTRIBUTING.md` says.
     Where its `changelog` check passes the revert of a release that no tag names, and its
     release workflow takes over the branch of a merged release (in ehos-tools), do this, in this
     order:
     1. Wait for the issue that says the release was not tagged, or for the run of the stage
        `tag` to end with no tag. Do not revert before: while that stage runs, it can still tag
        and publish the release. After the revert, never start `action=tag` for the old merge
        commit.
     2. Open a pull request that reverts the merge of the release, on the user's go:
        `git revert -m 1 <the merge commit>`. The revert removes the version's section and its
        `.changes/<package>/X.Y.Z.md`, sets the version back, and adds the fragments back.
     3. The `changelog` check passes this revert while no tag of the version exists, and the
        revert adds back at least one fragment of the package. If the check fails, the revert
        changes more than the release, or the tag exists: do not merge it over the check. Find
        the cause.
     4. Fix the cause of the refusal in the same or another pull request, if `main` still has it.
     5. Merge the pull requests as any other, after their review and checks.
     6. Start the release again with `action=open`, on the user's go. The fragments give the
        version, usually the same one. For the same version, the workflow takes over the branch
        `release/<component>-X.Y.Z` of the merged pull request. It refuses the branch when the
        branch has an open pull request, a commit that the merged pull request did not have, or
        no merged pull request. Then, on the user's go, close its open pull request, if it has
        one, delete the branch, and start again.

     Elsewhere, a pull request adds the failed version's lines back as fragments, and the next
     release is of the next version.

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
     fragments; for `ehosctl`, see `@unpublished` in ehos-tools' `CONTRIBUTING.md`. Then the user starts
     a new release, of the next version. Do not revert the release's pull request: the Changelog
     check refuses a change to released notes and the version, and its tag stays, so the workflow
     refuses the same version again.
   - If the cause is in the tag itself, its form or a commit that is not on `main`, a re-run fails
     again. Leave the tag, and tell the user. The next release must be of a higher version than
     that tag, with `-f version`; if a release's pull request used the fragments, add them back as
     in the case above; for `ehosctl`, see `@unpublished` in ehos-tools' `CONTRIBUTING.md`.

   Never move or delete a pushed tag. A published release cannot change: a wrong one is corrected
   by the next version.

### Repository specifics

Each repository's `CONTRIBUTING.md` holds what is its own: the version files, the costly checks,
what the release job publishes, and what to do when one of its own workflows fails.

- **eh-os**: the component is `ehos`. Read [`docs/releases.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/releases.md),
  which its `CONTRIBUTING.md` points to.
- **ehos-tools**: one component for each package, and `ehosctl`. Read
  [`CONTRIBUTING.md`, "Versions and releases"](https://github.com/EmpoweredHouse/ehos-tools/blob/main/CONTRIBUTING.md#versions-and-releases).
  After an `ehosctl` release, a workflow moves the template's pin of `ehosctl`; its part,
  "Releasing `ehosctl`", says what to do when that does not happen.
- **ehos_contract**: the component is `ehos_contract`, whose tag follows the engine's version. Read
  [`CONTRIBUTING.md`, "Changelogs and releases"](https://github.com/EmpoweredHouse/ehos_contract/blob/main/CONTRIBUTING.md#changelogs-and-releases).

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
   `ehos-dev`'s and `ehos-app`'s versions too; ehos-tools' `CONTRIBUTING.md` has the steps. In
   ehos-tools, do not move a pin in `packages/ehos_app/priv/pins.json` in this pull request. A test
   with the network fails until the pinned version has its tag.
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
4. **Move the pins of applications**, in ehos-tools, after an `ehos-app` tag. Open a pull request
   of its own. It moves the `ehos-app plugin` and `ehos-core plugin` pins in
   `packages/ehos_app/priv/pins.json` to the commit of the `ehos-app` tag. Each pin takes the
   version that its `plugin.json` has at that commit. `ehos-core`'s version is new only when
   `ehos-core` changed. Add a changie fragment of `ehos_app`. On the user's go, merge the pull
   request before `ehos_app` is released.

## `release.json`

Every release carries a `release.json`, which eh-os's
[`docs/releases.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/releases.md) describes.
The release job writes it from the code: never edit one by hand.
