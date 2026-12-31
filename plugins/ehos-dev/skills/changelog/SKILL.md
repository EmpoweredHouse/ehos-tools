---
name: changelog
description: Use when a pull request in eh-os, ehos-tools or ehos_contract changes what a user of a package sees, or the Changelog check fails on one: whether it needs a changie fragment, the command, and the line. Not for a release itself (`ehos-dev:release`).
---

# A changelog fragment, in every pull request that needs one

A pull request that changes what a user of a package sees adds a changie fragment. A release
collects the fragments into the changelog ([eh-os D-205](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0205-a-release-is-one-pull-request-a-workflow-opens-from-changelog-fragments-and-tags-on-its-merge-main-keeps-the-last-released-version-and-a-component-pins-another-by-a-commit.md)).
`ehos-dev:release` says how a release uses them. When this skill and the repository's own rules
disagree, the repository is right and this skill is fixed.

1. **Does a user of the package see the change?** A route, a field or a refusal of an API, a page,
   a command or its output, a chart value, a document's schema, a library's public function or
   module, what an engine verifies. If yes, it needs a fragment. Tests, docs a user does not read,
   CI and a refactor nobody can observe do not. A workflow that a package's tag releases, such as
   `ehos_release`'s four or `ehosctl`'s `ehos-service.yml`, is not CI: the Changelog check reads a
   change to it as a change to that package's code.
2. **Write it with changie**, at the root of the repository, in the pull request that makes the
   change:
   `changie new --interactive=false --projects <package> --kind <Kind> --body "<line>" --custom Breaking=<Yes|No> --custom Issue=EmpoweredHouse/<repo>#<n>`.
   It writes a file in `.changes/unreleased/`. The kind is one of Keep a Changelog's six: `Added`,
   `Changed`, `Deprecated`, `Removed`, `Fixed`, `Security`. `Issue` is an issue of eh-os,
   ehos-tools or ehos_contract, as `owner/repo#n`; the release prints it after the line. Plain
   `changie new` asks for each field. Each repository pins changie for mise, in `mise.toml` or
   `.tool-versions`.
   - **eh-os**: the package is `ehos`.
   - **ehos-tools**: a change to `ehos_platform` or `ehos_tunnel` that `ehosctl` ships names
     that package and `ehosctl` (`--projects ehos_tunnel,ehosctl`).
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
   Changelog check fails a pull request that changes a package's code with neither. In
   ehos-tools, that line answers for one package alone. When more than one needs an answer, name
   each: `No changelog (ehos_tunnel, ehosctl): <why>`.
6. **Never edit a `CHANGELOG.md`, a file in `.changes/<package>/` or a version.** Only the release's
   pull request does. The Changelog check fails any other pull request that changes released
   notes, and in eh-os and ehos_contract one that changes a version too. To correct a line before
   its release, edit its fragment. The one exception is the revert of a release that no tag
   names, where the repository allows it: `ehos-dev:release`, "When the workflow does not tag".
