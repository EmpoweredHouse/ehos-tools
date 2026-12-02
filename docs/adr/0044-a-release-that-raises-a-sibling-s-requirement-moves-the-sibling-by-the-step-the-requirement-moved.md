---
status: accepted
date: 2026-12-02
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1354; EmpoweredHouse/ehos_contract#729]
---

# T-44 · A release that raises a sibling's requirement moves the sibling, by the step the requirement moved; amends T-40

## Context and problem statement

[T-40](0040-a-version-line-belongs-to-its-project-not-its-file-so-a-release-raises-a-sibling-s-requirement-on-a-package-it-moves.md)
lets one file hold the version lines of several projects, so that a release that moves
ehos_contract's engine also writes `~> 0.20.0` into the requirement of the dashboard and the
verifier. It accepted a cost: the release changes a package's `mix.exs` without releasing that
package. Its mitigation was that a host installs the tag's commit, where both agree.

That mitigation does not hold for a version. In ehos_contract's release 0.20.0
([EmpoweredHouse/ehos_contract#729](https://github.com/EmpoweredHouse/ehos_contract/pull/729)),
`ehos_contract_auth` had no fragment and stayed at 0.20.0, while its requirement on the engine moved
from `~> 0.19.0` to `~> 0.20.0`. So `ehos_contract_auth` 0.20.0 has two contents, one at the tag
`v0.19.0` and one at `v0.20.0`. A host that pins it by version cannot tell them apart, and Hex
refuses to publish a second content under a published version. Before the shared workflow, a
release moved such a sibling by hand, with a section that said the engine is now required at the
new version, under `**Breaking:**`.

[EmpoweredHouse/ehos-tools#1354](https://github.com/EmpoweredHouse/ehos-tools/issues/1354) left
the way out to the maintainers: move the sibling, or refuse the release until it has a fragment.

## Decision drivers

1. One published version of a package has one content.
2. A release of a component needs no step by hand: a requirement that follows its sibling does not
   need a fragment of its own (T-40's driver 1).
3. The version says what the change does to a host: a requirement that drops a minor of the
   sibling, before 1.0, is breaking.
4. Components with no requirement lines release as they do today, with no change to their files.

## Considered options

1. **The release moves the sibling**, by the step the requirement moved, with a sentence in its
   section that says why.
2. **The release refuses to open** and names the sibling that needs a fragment.

## Decision outcome

Chosen option: **"The release moves the sibling"**, because it keeps one content per version
(driver 1) without a fragment someone has to remember (driver 2).

- **A requirement line names whose file it is.** An entry of `version_files` that carries another
  project's version in a package's file names that package in `requirement_of`. A path alone does
  not say it: the dashboard's `mix.exs` holds the lines of the dashboard, the engine and the graph.
  In a file that holds the lines of several projects, every line of a project other than the
  file's own names it, or the configuration is refused, so that no requirement is written without
  its package. A component with such lines names `requirement_raised`, the sentence its sections say, with
  `{required}` where the release lists the projects required and their new versions.
- **The step is the requirement's.** When a release writes a requirement line whose version moves
  from `X.Y.Z` to a version with another major, the sibling moves its major; another minor, its
  minor; otherwise its patch, also when the line holds the new version already. The step is taken
  from the sibling's latest release, and the sibling takes the higher of that and the floor of its
  own fragments. A sibling with no release yet takes the floor of its fragments.
- **The sentence is written in either case.** A sibling with fragments has it before its
  fragments' kinds; one without has it alone. It goes through changie's header file, as the tag
  project's `tag_project_alone` does (T-38).
- **A moved sibling can raise another.** The release moves siblings until no requirement line it
  writes is in the file of a project it does not move.
- **The tag project is not moved this way.** Its version names the tag and is chosen first; when a
  requirement in its own file needs more than that version, the release refuses and names the
  version to give as input.
- **`merged` holds it.** `EhosRelease.Merged` refuses a release pull request that moves a project
  whose requirement line sits in a project's file it does not release.

ehos_contract names its requirements so:

```json
"requirement_raised": "Requires {required}, which this release moved.",
"version_files": [
  {"path": "packages/ehos_contract_auth/mix.exs",
   "line": "  @ehos_contract_requirement \"~> {version}\"",
   "project": "ehos_contract", "requirement_of": "ehos_contract_auth"}
]
```

and a release that moves the engine from 0.19.0 to 0.20.0 moves `ehos_contract_auth` from 0.20.0 to
0.21.0, with that sentence as its section.

### Consequences

- Good, because every version of a sibling has one content, and a host or Hex can pin it.
- Good, because no release waits on a fragment written by hand.
- Bad, because a component with requirement lines must name `requirement_of` on each and a
  `requirement_raised` sentence, or a release refuses its configuration: ehos_contract changes its
  `.github/ehos-release.json` when it moves to this release of `ehos_release`. Mitigation: the
  refusal names the file; ehos_contract is the one component with such lines.
- Bad, because a patch of the engine moves every package that requires it by a patch, with a
  release whose code did not change. Mitigation: that is what the requirement `~> X.Y.Z` says; a
  looser requirement (T-40's option 3) would avoid it, at the cost T-40 gave.
- Bad, because the sentence is one per component, not per kind: a repository whose changie
  sections are grouped by kind gets it before the kinds, not under one. Mitigation: it reads as the
  section's first line, and the repository words it so.
- Neutral: the shell checks of `ehos-release.yml` need no change, since a moved sibling adds its
  notes as any released project does. They do not refuse a release that leaves the sibling, which
  `merged` alone does, after the merge; `open` never writes such a release.

### Confirmation

- `EhosRelease.OpenTest` fails when a release that raises a sibling's requirement leaves the
  sibling's version, with and without fragments of its own; when a minor of the required project
  moves the sibling by a patch; or when a sibling moved this way does not raise the sibling that
  requires it.
- `EhosRelease.MergedTest` fails when a merge is accepted that releases a project and leaves a
  project whose file holds its requirement.
- `EhosRelease.ConfigTest` fails when `requirement_of` names a project outside the component or the
  line's own project, when a component has requirement lines and no sentence, or when a file
  holds the lines of several projects and one of another project names no `requirement_of`.

## Pros and cons of the options

### The release moves the sibling

- Good, because it is what a release of ehos_contract did by hand before the shared workflow.
- Bad, because `ehos_release` decides a version no fragment asked for, and writes a section no
  person wrote.

### The release refuses to open

- Good, because a person writes the sibling's section, with its kind and whether it is breaking.
- Bad, because every release that moves the engine stops for a fragment whose content is always
  the same, and the release of ehos_contract cannot be opened from fragments alone.

## More information

Decided under [EmpoweredHouse/ehos-tools#1354](https://github.com/EmpoweredHouse/ehos-tools/issues/1354),
found in the release of ehos_contract 0.20.0. The choices between moving and refusing, the step,
and naming the owner explicitly were the user's. It amends T-40's consequence "a release now
changes a package's `mix.exs` without releasing that package". Revisit if a requirement needs a
range or a form other than `{version}` on one line, as T-40 says.
