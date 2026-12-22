---
status: accepted
date: 2026-12-22
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1754]
---

# T-60 · Every `ehosctl` command answers in T-28's shapes: a record in fields, a command to run under `Next:`, and text is for people; amends T-28

## In short

Some `ehosctl` commands print a clear result: a mark, the values on lines of their own, and the
next command apart from the text. Other commands print a paragraph. For example,
`ehosctl people invite` prints one sentence with no mark. An operator must then read every word to
find what happened and what to do next. This decision adds the missing shapes. A record shows its
values as labelled fields. An empty list gets a mark. The next commands and each warning get an
empty line above them. After this, every command can print its result, values and next command in
the same way. A script reads the JSON output and the exit code, not the words.

## Context and problem statement

[T-28](0028-ehosctl-says-everything-in-a-few-shared-shapes-built-as-tagged-data-and-colours-them-only-on-a-terminal-without-no-color.md)
gave `ehosctl` a few shared shapes, built as Owl tagged data in `Ehosctl.Output`, and moved the
commands onto them one group at a time. An audit of the 56 command modules on
[#1754](https://github.com/EmpoweredHouse/ehos-tools/issues/1754) found 12 that use only the
shapes, 31 that use them in part, and 13 that build their text by hand. The causes repeat:

- `Ehosctl.Api.write/4` prints its callback's text as it is, and many callbacks return a bare
  sentence, with no mark. `Api.write/4` cannot add one: only the command knows whether the write
  changed anything.
- About 40 empty lists are plain sentences. T-28's `·` means "nothing changed", and an empty list
  changed nothing because it did nothing.
- 52 calls of `Output.offered/2` put the command to run inside a sentence. T-28 puts a command to
  run under `Next:`, and has no shape for a sentence that only refers to a command.
- Record views (`license show`, `people show`, `builds`, `call`, `db tunnel`, `apps`, `doctor`)
  pad their labels by hand, each in its own style. `Output.values/1` is for a few bold values under
  an outcome, not for 15 values with no outcome above them.
- `Output.table/2` indents each line by one space, the space Owl's `padding_x` puts before a
  cell. Values indent by two, and text by none.
- `Output.lines/1` adds an empty line only where a caller puts `""`, so some commands run their
  blocks together and others do not.

T-28 also rests on two things that no longer hold. Its first driver, "Scripts see nothing new",
kept output into a pipe or a file as it was; the shapes change that output for every command they
reach. And it says `ehosctl` is `ehos_platform`'s only consumer; eh-os now pins `ehos_platform`
([eh-os D-92](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0092-the-installation-code-is-a-package-in-ehos-tools-and-ehos-s-release-carries-the-chart-and-modules-it-installs.md)).

## Decision drivers

1. **A person finds the outcome, the values and the next command without reading a paragraph**
   (T-28's driver 3).
2. **One shape for each kind of message**, so a test can hold every command to them (T-28's
   driver 4).
3. **A script has a stable interface**: `--json` and the exit codes, as `Ehosctl.Output`'s
   contract states.
4. **No new function where an existing one can do the job**, and no second function for one role.

## Considered options

1. **Amend T-28 with the missing shapes and rules**, and move every command onto them.
2. **Supersede T-28 with one record** that states all the shapes again.
3. **Change the commands without a record**, under T-28 as it stands.

## Decision outcome

Chosen option: **1, amend T-28**, because T-28's context (#979, Owl, the colour rule, the
escaping before colour) still holds and would be repeated or lost in a new record, while the
change is past the threshold for a record: it changes what every command prints and one of T-28's
drivers. T-28 stays as it is, except where this record says otherwise.

1. **`·` means "nothing changed or nothing to show".** An empty list is an outcome:
   `· No decisions.`, with the explanation indented under it and a command under `Next:`. `verify`
   already prints `· skipped` and `· not run`.
2. **Each command says its own outcome.** The callback a command gives to `Api.write/4` returns
   `Output.outcome(:done | :unchanged, …)`. `Api.write/4` does not add a mark.
3. **A command to run goes under `Next:`** or a warning's commands. A sentence that only refers to
   a command, such as what closes a tunnel, writes it with `Output.mentioned/2`, which checks it as
   `Output.offered/2` does and takes the same fallback sentence. `Output.next/2` takes a fallback
   sentence for when no command is left to paste, by the rule `what_to_do/2` follows through
   `Ehosctl.Failure.pasted/2`.
4. **A table starts at the left edge.** `Output.table/2` removes the one space Owl puts before each
   line. `verify` keeps its own two-space indent on stderr.
5. **A record view is `Output.fields/1`**: each label at the left edge and dim, each value plain
   and aligned with the others, groups apart with an empty line, each group with an optional
   heading. `Output.values/1` stays for a few bold values under an outcome.
6. **`Output.lines/1` puts an empty line above `Next:` and above each warning**, unless it is the
   first line, and makes two empty lines one. It knows them by the data `next/1` and `warning/2`
   build, never by their text, which a server may have written.
7. **Text is for people.** T-28's first driver is amended: the words a command prints, into a pipe
   or a file too, can change in any version. A script reads `--json` and the exit code, which keep
   their contract. T-28's premise that `ehosctl` is `ehos_platform`'s only consumer no longer holds:
   eh-os pins it (D-92), so a change to what `ehos_platform` returns is released with its own
   changelog fragment and a note for eh-os's pin.

### Consequences

- Good, because every command can say its outcome, its values and its next command in the same
  few shapes, and a test can fail a command that does not.
- Good, because a record view, an empty list and a referred command each have one function, so a
  command no longer pads labels or writes backquotes by hand.
- Bad, because a script that reads the words of a command breaks when a command moves onto the
  shapes. Mitigation: `--json` and the exit codes do not change, the `ehosctl` changelog marks
  the change Breaking, and `docs/commands/output.md` sends scripts to `--json`.
- Bad, because about 172 expected outputs change when tables move to the left edge, and every
  command's tests change when it moves. Mitigation: the moves go one group of commands at a time,
  each in its own pull request, in the order #1754 gives.
- Bad, because `ehos_platform`'s reports change shape where its warnings become data, and eh-os
  pins it. Mitigation: that change is released with its own fragment, marked Breaking where its
  data changes, and eh-os moves its pin when it takes the release.
- Neutral: `·` has a second meaning. The two read the same to a person: nothing to act on.

### Confirmation

Two layers, run by `mix check` in `packages/ehosctl`:

1. **On the code**: `Ehosctl.ConventionsTest` fails a command module that calls
   `Output.offered/2`, `String.pad_trailing/2` or `IO.puts`, except a named list, with a reason
   for each.
2. **On the rendered text**: `assert_shaped/2`, called from `ehosctl/2` in `test/support/case.ex`
   and from `Ehosctl.PlatformReportTest`. It fails when stdout's first line does not start with an
   outcome mark, a table header or a field line; when a line starts with exactly one space; when
   `Next:` has no empty line above it; when a subcommand of `ehosctl` appears outside `Next:`,
   `What to do:` and backquotes; or when a block on stderr does not start as a shape does.

`Ehosctl.CommandTest` fails a command with no test through `ehosctl/2`. Until both layers exist,
`Ehosctl.OutputTest` and the doctests of `Ehosctl.Output` hold each shape.

## Pros and cons of the options

### Amend T-28

- Good, because T-28's context and reasons stay in one place, and this record holds only what
  changed.
- Bad, because a reader reads two records to know the shapes. Mitigation: `Ehosctl.Output`'s
  moduledoc lists every shape and links both.

### Supersede T-28 with one record

- Good, because one record would hold every shape.
- Bad, because T-28's context (#979, Owl, the colour rule) would be repeated or lost, and most of
  it did not change.

### Change the commands without a record

- Good, because there is no record to write.
- Bad, because the change amends one of T-28's drivers and what every command prints, which is past
  the threshold for a record. A later reader would find code that goes against T-28 with no reason.

## More information

- Decided under [#1754](https://github.com/EmpoweredHouse/ehos-tools/issues/1754), whose Decisions
  table holds each choice and the options it rejected, and whose Red team section holds the
  findings that changed the plan.
- Revisit if `ehosctl` gains an output for scripts other than `--json`, or if Owl changes how it
  pads a table.
