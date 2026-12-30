---
status: accepted
date: 2026-12-27
decision-makers: [Emil Wojtaszek]
consulted: []
---

# T-63 · A pull request opened in a checkout of eh-os, from a session started here, is handed to eh-os's own review gate

## In short

An assistant that works in this repository must sometimes open a pull request in a copy of eh-os.
Before a pull request opens, a check makes sure that the change was reviewed. The check of this
repository looked for its own review in the copy of eh-os. It did not find it, and refused. A
person then had to open the pull request by hand. Now the check of this repository first does its
own checks, then asks the check of eh-os, which reads the review of eh-os. The assistant sees only
the answer, not the text of the eh-os check. A copy of any other repository is refused, as before.

## Context and problem statement

The hook in `.claude/settings.json` runs `mix review gate` (`packages/review`), which is
`EhosApp.Review.gate/2` with this repository's options ([T-17](0017-an-application-s-review-gate-is-ehos-app-s-tasks-a-hook-its-installer-writes-and-a-skill-an-assistant-runs.md)).
Claude Code runs the hooks of the project a session started in, for every Bash command of that
session, also one that changes into a checkout of another repository. The gate found the
working tree the command runs in, then looked for a mark under `ehos-tools-review/` there. eh-os
records its marks under `ehos-review/` with `mix ehos.review record`, so a reviewed pull request
in an eh-os checkout was always refused. During the release of 23 December 2026 the user opened
[eh-os#2884](https://github.com/EmpoweredHouse/eh-os/pull/2884) by hand for this reason
([#1803](https://github.com/EmpoweredHouse/ehos-tools/issues/1803)).

eh-os's gate (`Ehos.Dev.Review` in eh-os's `tools/ehos_dev`) already solves the mirror case: for
a checkout of ehos-tools, it hands the hook's input to `mix review gate` in `packages/review` of
ehos-tools' main working tree, and its refusal is eh-os's. eh-os's own hook does not run in a
session started here, so if this gate let another repository's pull request through, nothing
would check it.

eh-os's gate is narrower than this one. It checks a command only when the command holds the
literal `gh pr create`, so `gh pr new` or `gh pr --draft create` pass there unchecked, and it
does not refuse `--head`, `--repo`, `GH_REPO` or a move of `HEAD` before the pull request opens.

## Decision drivers

- The gate fails closed: what it cannot tell, it refuses ([T-17](0017-an-application-s-review-gate-is-ehos-app-s-tasks-a-hook-its-installer-writes-and-a-skill-an-assistant-runs.md), `EhosApp.Review.gate/2`).
- Each repository's review and rules are that repository's own: its marks, its pins, its reading.
- Text from another repository's settings must not reach an assistant as commands
  ([#848](https://github.com/EmpoweredHouse/ehos-tools/issues/848)): the gate reads the pins of
  the project the session started in.
- The hook has 120 seconds; one that runs longer lets the command through.

## Considered options

1. Hand the mark check to eh-os's gate, after this gate's own checks.
2. Read eh-os's mark directly, `ehos-review/<commit>` in the tree's common git directory.
3. Let a tree of any other repository through, and leave it to that repository's hook.

## Decision outcome

Chosen option: **"Hand the mark check to eh-os's gate, after this gate's own checks"**, because
eh-os then judges its own review with its own rules and pins, as eh-os already does for a
checkout of ehos-tools, and every check of this gate still runs.

- `EhosApp.Review.gate/2` takes `:other_repository`, an `EhosApp.Review.OtherRepository`. For a
  working tree whose git common directory is not the project's, and only once the command passes
  the gate's other checks, the module decides instead of the mark.
- `Review.EhOs` is this repository's. It refuses a command without the literal `gh pr create`,
  which eh-os's gate would let through unchecked. It finds the repository's main working tree
  (`git worktree list`), and requires its `origin` to be EmpoweredHouse/eh-os and
  `tools/ehos_dev/mix.exs` to be there. It then runs `mix ehos.review gate` from that tree's root,
  as eh-os's own hook does: the input goes in a file only the user reads, `MIX_*` is unset, and
  it waits 60 seconds. Where asdf or mise starts `mix` through its shims, eh-os's gate runs with
  the Elixir and Erlang that eh-os pins
  ([#1964](https://github.com/EmpoweredHouse/ehos-tools/issues/1964)). Any other repository is
  refused.
- Only the verdict passes. eh-os's output is dropped, and a refusal says where to run
  `mix ehos.review check` and `mix ehos.review plugins` to see why.

### Consequences

- Good, because an assistant in a session started here can open a reviewed pull request in eh-os.
- Good, because a change to eh-os's gate needs no change here.
- Good, because `--head`, `--repo`, a move of `HEAD` and a directory change are still refused here
  before eh-os is asked.
- Bad, because the gate runs code from another checkout, chosen by its `origin` and one file.
  The gate guards against an honest mistake, not an adversary, and eh-os accepts the same risk
  the other way.
- Bad, because the first hand-off may compile eh-os's tools, which can take longer than 60
  seconds. The refusal then says to build them in that checkout. The time adds up to Mix's start
  here, 60 seconds for eh-os, and this gate's own plugin check (up to 20 seconds for each call to
  `claude`), under the hook's 120.
- Bad, because with no shim in `PATH`, as `mise activate` leaves it, eh-os's gate still runs with
  this repository's Elixir. The refusal names that version, to build eh-os with.
- Bad, because the assistant must run one more command to learn why eh-os refused.
- Neutral: a checkout of ehos_contract or of any other repository is still refused. T-17 expects
  eh-os to move onto `EhosApp.Review`; if it does, it can pass `marks: "ehos-review"`, and this
  hand-off can then check the mark directly.

### Confirmation

`Review.EhOsTest` in `packages/review`: a pull request in an eh-os checkout passes when eh-os's
gate passes, is refused with the fixed message when it refuses, does not answer or fails to run;
`gh pr new` and `-R` there are refused without asking eh-os; any other repository is refused.
`EhosApp.ReviewTest` in `packages/ehos_app`: `:other_repository` is asked only for another
repository's tree, and only after the gate's own checks pass.

## Pros and cons of the options

### Hand the mark check to eh-os's gate

- Good, because eh-os's marks, pins and rules decide, and stay eh-os's.
- Good, because it mirrors what eh-os does for ehos-tools.
- Bad, because it runs another checkout's code, and can be slow the first time.

### Read eh-os's mark directly

- Good, because it runs no other code and takes milliseconds.
- Bad, because it copies the name of eh-os's marks' directory here, and skips eh-os's own pins
  and rules; it drifts as eh-os's gate changes.

### Let another repository's tree through

- Good, because it is the least code.
- Bad, because nothing checks the pull request: eh-os's hook does not run in a session started
  here. The gate would fail open.

## More information

Decided under [#1803](https://github.com/EmpoweredHouse/ehos-tools/issues/1803), whose plan and
red-team report are comments on the issue.

eh-os's gate, which hands a checkout of ehos-tools to this one:
[`tools/ehos_dev/lib/ehos/dev/review.ex`](https://github.com/EmpoweredHouse/eh-os/blob/main/tools/ehos_dev/lib/ehos/dev/review.ex).
Revisit when eh-os's gate moves onto `EhosApp.Review`, or when another EHOS repository gets a
gate of its own.
