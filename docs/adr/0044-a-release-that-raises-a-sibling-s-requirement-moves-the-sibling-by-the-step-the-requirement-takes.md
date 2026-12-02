---
status: accepted
date: 2026-12-02
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1354; EmpoweredHouse/ehos_contract#729]
---

# T-44 · A release that raises a sibling's requirement moves the sibling by the step the requirement takes, and a requirement line names the project that requires it; amends T-40

## Context and problem statement

[T-40](0040-a-version-line-belongs-to-its-project-not-its-file-so-a-release-raises-a-sibling-s-requirement-on-a-package-it-moves.md)
lets a version file hold the lines of several projects, so that a release raises a package's
requirement on a sibling it moves. It writes that line even when it does not release the package
whose file holds it, and it named the cost: the package's `mix.exs` changes under a version it
already released.

The first release of ehos_contract through the shared workflow,
[ehos_contract 0.20.0](https://github.com/EmpoweredHouse/ehos_contract/pull/729), showed what that
costs. It moved the engine from 0.19.0 to 0.20.0 and wrote `~> 0.20.0` into the verifier
`ehos_contract_auth`, which had no fragment and kept 0.20.0. That version was already tagged
with `~> 0.19.0`. So `ehos_contract_auth` 0.20.0 has two contents, and a host that pins it by
version cannot tell them apart. Once the packages are on Hex, the second content cannot be
published: Hex refuses a version it already has.

The configuration cannot say which package holds a requirement line. An entry of `version_files`
names the project whose version the line carries, not the project whose file it is, and the
dashboard's `mix.exs` holds lines of three projects.

## Decision drivers

1. One version of a package has one content.
2. A release of ehos_contract needs no hand-written fragment for what the workflow already knows.
3. A host reads in the package's notes why it moved, and whether it has to act.
4. The checks of a merged release (`EhosRelease.Merged`, `ehos-release.yml`) keep holding each
   line to its project's version, unchanged.

## Considered options

1. **Move the sibling.** A release that writes a requirement line also moves the project that
   holds it, by the step the requirement takes, with a line in its notes.
2. **Refuse to open.** A release that would write a requirement line of a project it does not move
   refuses, and names the project that needs a fragment.

## Decision outcome

Chosen option: **"Move the sibling"**, because every minor of the engine would otherwise need
hand-written fragments in the dashboard and the verifier that say only what the workflow knows
(driver 2), and a refusal still leaves the person to choose the step.

- **A requirement line names `required_by`**, the project whose file holds it, beside `project`,
  the project whose version it carries. Each entry names its file's own version line too. A file
  that holds the lines of more than one project names `required_by` on every line but its own
  project's; otherwise `EhosRelease.Config` refuses the configuration, so a repository cannot keep
  T-40's lines without saying whose they are.
- **A release refuses what it could not move from**: a requirement on a project outside the
  component, a project that requires itself, two lines of one project's requirement on another,
  and a requirement of the tag project, whose version T-38 chooses apart from its fragments and
  the input. A file that holds the own version lines of two projects, neither requiring the other,
  is refused too: no file of ehos-tools or ehos_contract holds such lines.
- **The step is the part of the version the requirement changes.** From `~> 0.19.0` to
  `~> 0.20.0` is a minor, from `~> 0.12.0` to `~> 0.12.1` a patch, a change of the first number a
  major. The project that requires moves by that step above its latest release, or to its own
  floor when its fragments give more. A project with no release yet takes its floor.
- **A move is marked breaking** when the step is a major, or a minor of a project below 1.0.0,
  where a minor may break what the version before offered (CONTRIBUTING, "Versions").
- **The release writes the line as a fragment** before `changie batch`: kind `Changed`, "Requires
  `ehos_contract` 0.20.0 instead of 0.19.0.", with `Breaking` as above and, as its `Issue`, the
  issues of the required project's fragments, or of every fragment of the release when that
  project has none of its own. changie then writes the notes and the changelog as for any
  fragment.
- **A requirement above the version the release gives its project is refused**, since writing it
  would move the line back.
- **The release repeats until nothing more moves.** A moved package may itself be required: the
  graph renderer moves the dashboard. Each pass only raises a version, and a version is bounded by
  a major above its latest release, so the repetition ends; a cycle of requirements needs no
  refusal.

`EhosRelease.Merged` and the checks in `ehos-release.yml` need no change: the moved project's
notes are added, so its lines are held to its new version.

### Consequences

- Good, because a version of a package has one content, and the next release of ehos_contract
  moves `ehos_contract_auth` to 0.21.0.
- Good, because the notes of the moved package say what it requires and whether a host has to act.
- Bad, because ehos_contract's `.github/ehos-release.json` must add `required_by` to its three
  requirement lines when it moves its pins to this release of `ehos_release`. Mitigation: the
  configuration is refused until it does, with a message that names the file.
- Bad, because a patch of the engine now also releases the dashboard and the verifier, with a
  line that says only that the requirement moved. Mitigation: T-40 already ties the requirement to
  the engine's patch; the packages are released together, at one tag.
- Neutral: the issue of a generated line is the issue of the change that caused it, not of a
  change in the package itself.

### Confirmation

- `EhosRelease.OpenTest` fails when a release that moves the engine's minor leaves
  `ehos_contract_auth`, which has no fragment, at its version, or moves it by other than a minor
  marked breaking; when a release that moves a project by a patch moves its dependant by more than
  a patch; and when a project moved for a requirement does not move the project that requires it.
- `EhosRelease.ConfigTest` fails when a file with the lines of two projects and no `required_by`
  is accepted, or when `required_by` names a project whose version line is not in the file.

## Pros and cons of the options

### Move the sibling

- Good, because the workflow writes what it knows, and nobody writes a fragment by hand for it.
- Bad, because it adds a key to T-38's configuration, and generated lines to a package's notes.

### Refuse to open

- Good, because no line in a changelog is written by the tool, and the configuration does not
  change.
- Bad, because every minor of the engine stops the release until two fragments are written and
  merged, each saying what the refusal already said.

## More information

Decided under [EmpoweredHouse/ehos-tools#1354](https://github.com/EmpoweredHouse/ehos-tools/issues/1354),
found in the release of [ehos_contract 0.20.0](https://github.com/EmpoweredHouse/ehos_contract/pull/729),
part of [eh-os#1982](https://github.com/EmpoweredHouse/eh-os/issues/1982), step 5 of D-205's plan.
It amends T-40's consequence that a release changes a package's `mix.exs` without releasing it.
Revisit if a requirement needs a form whose step is not the part of a version it changes, such as
a range of two versions.
