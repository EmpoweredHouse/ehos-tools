---
name: red-team
description: Use after a plan's decisions are settled and before its phases are proposed, before a decision record is accepted, and when the user asks to red-team, stress-test or attack a plan or a decision, in an EHOS repository or an application built on EHOS. Two read-only subagents argue the plan or the record against the code, at most two rounds, every surviving claim is checked or marked unverified, and each finding ends as a change, an accepted risk or a drop with proof. Not for a code diff before its pull request (that is the review before a pull request), nor for teaching the user.
argument-hint: "<the plan or the decision record>"
---

# Red team

Target: $ARGUMENTS (the text after the skill name). If empty, take the plan or the decision
record this conversation is writing; if there is none, ask which one.

A plan and a decision record are cheapest to change before the code exists. This skill attacks
one of them before it is approved: a **Red** subagent looks for what is wrong in it, a **Blue**
subagent answers with the author's reasons, and you moderate. You end with each finding settled
in one of three outcomes, so the plan or the record either changes or says why it did not.

## When it runs, and when it is skipped

This section is the one place that says when the red team runs; `ehos-core:plan` and
`ehos-dev:write-adr` point here.

- **A plan**: after its decisions are settled with the user, before you propose its phases
  (`ehos-core:plan`, step 3), when one of its decisions costs more than a day to reverse, or a
  reasonable engineer could have chosen differently.
- **Below that threshold**, skip it, and the plan says why in one sentence, under "Red team":
  "Skipped: the plan changes one test helper and every decision is undone in one commit."
- **A decision record**: before you ask the user to accept it. Every record is past the threshold,
  since a decision below it gets no record.
  - If the plan's run read the record in about its final text, that report covers the record:
    link it, and run nothing more.
  - If the record was written or rewritten after that run, run on the record alone: its four
    seams (step 1), one round.
- **When the user asks**, on any plan or record.

The user receives the result. Do not ask the user the subagents' questions, and do not teach.

## First, read what this repository owns

This skill is the method; the facts are the repository's, and they win where the two differ.

- The root `AGENTS.md`, and the nested `AGENTS.md` of each directory the target touches.
- **eh-os, ehos-tools, ehos_contract:** the decision records in `docs/adr/` that the target
  names or contradicts, `CONTRIBUTING.md`, and `.claude/review.md`.
- **An application built on EHOS:** the documents its `AGENTS.md` lists under "Where to read",
  and the decisions of the doc of each area the target touches.
- **Where the result goes**: the plan's record, as `ehos-core:plan`, step 5, names it (the step's
  issue in EHOS's repositories, the plan's file in an application's `.plans/`), and the record's
  own text for a decision record.

## 1. Pin the target and its seams

1. Read the target in full, then the code and the records it names. Stay read-only: change no
   file until the user agrees to a change.
2. Collect **the author's intent** for Blue: what the plan or the record does not write itself,
   such as the discussion on the issue, the user's words in this conversation and what they
   stressed. Red does not get it. Both get the target as written, with its decisions and the
   options that lost.
3. Split the target into 3 to 5 **seams**, the places where it can be wrong. For a plan, take
   these first:
   - each decision past the threshold, with the options that lost;
   - each fact the plan states about the code, a tool or a library;
   - the judge: does it show the outcome, or something near it?
   - the phases, if the plan has them yet: does each commit pass the gate alone, and what breaks
     between two phases? The run from `ehos-core:plan` comes before the phases, so it has none.
   - what is out of scope, and what that leaves broken for someone.

   For a decision record, take its drivers, its considered options, its consequences and its
   confirmation.

## 2. Launch Red and Blue

Write into files of your scratch directory what the two sides read: the target and the seams in
one, the author's intent in another, the output of each `git log`, `git show` or `git diff` the
target needs, and each record it cites from another repository. Start both sides in parallel as
`ehos-core:reader`, a subagent of this plugin that has only Read, Grep and Glob: no shell, no
`gh`, nothing that writes. A subagent with a shell could read the issue's discussion or post as
the user, and you would not see it. A check that needs a command or a test is yours, in step 4.
If your harness cannot start a subagent with only those tools, run Red first in this session,
from the target and the code only, write its findings down, and then run Blue; say in the report
that one session played both sides.

**Red** gets the paths of the file with the target and the seams, of the other files you wrote
for it, and of the code and the records in the checkout. It does not get the author's intent, so
it attacks what is written, not what was meant. Its prompt:

> You are the red team for the plan (or decision record) in `<target file>`. Find what is wrong with
> it: a fact about the code that is false, a decision that fails one of its own drivers, a cheaper
> option nobody considered, a judge that passes while the outcome fails, a phase that cannot pass
> the gate alone, a consequence that is not written. Read the code; do not guess. For each finding
> give: the seam, the claim in one sentence, the evidence (a file and line, from the checkout or the
> files you were given), what goes wrong and for whom, a severity (high: the work fails its outcome
> or costs more than a day to undo; medium: it costs rework; low: it costs a little), and one sharp
> question the author must answer. Give at most 10 findings, the strongest first. Read only the
> target given and the code, not the discussion around the target. Do not change any file.

**Blue** gets the same paths, and the path of the file with the author's intent. Its prompt:

> You are the blue team for the plan (or decision record) in `<target file>`, written with the
> intent in `<intent file>`. Map what it protects: the invariants, the trade-offs it makes on
> purpose, and the weaknesses you already see, and return that map. The red team's questions come
> next, in the same conversation. Do not change any file.

Send round 1 to the same Blue subagent (in Claude Code, with SendMessage). If your harness cannot
continue a subagent, start Blue again with its map, the intent and the paths you gave it first.
For Red in round 2, start it again with the paths you gave it first, its findings and Blue's
answers, never the intent.

A weakness Blue names that Red did not find becomes a finding of its own (B1, B2, …), and goes
through steps 4 and 5 like Red's.

## 3. Cross-examine, at most two rounds

- **Round 1, to Blue**: send every Red finding with its question. For each, Blue concedes and
  gives the smallest change to the target, concedes at a lower severity, or defends with proof: a
  file and line, a record, a test, a measurement. An intent alone is not proof.
- **Round 2, to Red**: send Blue's defences, downgrades and changes. Red counters a defence it
  can break, and checks each proposed change for what it breaks or leaves open.
- **When a side answers vaguely**, ask a narrower question that shows the gap in its reasoning:
  not "Is the judge enough?" but "Which line of the test fails if the plugin loads in no
  session?". This is the Socratic method of Jane Street's
  [socratic-tutor](https://github.com/janestreet/agent_skills/tree/45a7e47ad18b692e0df94df5619bc38b482f3d51/socratic-tutor)
  (MIT), which `ehos-core:socratic-tutor` carries.
- Do not let Blue defend a real defect because the author wrote it, and do not let Red keep a
  claim that the code or a record already answers.
- Stop after the last round, also when the two sides still disagree: round 2, or round 1 for a
  record checked alone.

## 4. Check what survives

A claim is proved, not argued.

1. For each finding that is still open after the last round, and each one at high severity, run the
   smallest read-only check that settles it: read the code path, run a test or a command, read the
   documentation of the tool at the version the repository pins.
2. If no check can settle it in this session, mark it **unverified** and say what would settle it.
3. Drop what the check disproves. When in doubt about a severity, take the lower one.

## 5. Settle each finding in one of three outcomes

Each finding ends in exactly one outcome, with its evidence:

| Outcome | When | What follows |
| --- | --- | --- |
| **Changes the plan** | The defect is real, or unverified, and the change is worth it. | The plan or the record changes, on the user's go. The report says what changed. |
| **Risk accepted and recorded** | The defect is real, or unverified, and the user decides to keep the choice. | A line "Risk accepted: …, because …" under the decision it belongs to, where the plan records its decisions (the table's row, or the decision's comment on the issue); in a record, a "Bad, because …" in its Consequences. |
| **Dropped with proof** | The check or Blue's proof shows the claim is false or answered. | The report cites the proof: the file and line, the command and its output, the record. |

You propose the outcome. Only the user accepts a risk or approves a change to the plan: present
the findings that need their decision one at a time, as `ehos-core:plan`, step 3, presents a
decision. An unverified finding is not dropped: it changes the plan, or the user accepts it as a
risk, and the line that records the risk says it is unverified and what would settle it.

Once every finding is settled, make the changes together, then read each changed file whole: a
change made for one finding must not contradict another part of the same file. Run the gate the
repository names for those files.

## 6. Report

Write the report in your scratch directory first. Then put it where the repository keeps the plan's
record (see "First, read"), and give the user the link once it exists; keep the scratch copy until
then. Where that place is outside this checkout, such as an issue, post it only on the user's go. A
plan that is written down only once it is approved, such as an application's file in `.plans/`,
takes the report when it is written; a plan kept nowhere keeps the report in the conversation. It
holds:

1. Two sentences: what was attacked, and what changed because of it.
2. Each finding at high or medium severity: the claim, the evidence, the outcome, and the change
   or the reason.
3. The low ones in a short table.
4. A scorecard of every finding:

   ```text
   Finding                     Red      Blue                Check          Outcome
   ---------------------------------------------------------------------------------------------
   R1 judge skips loaded check  high     conceded high       test written   changes the plan
   R2 tag order on release      medium   defended (T-34)     —              dropped with proof
   R3 no Windows path           medium   conceded low        unverified     risk accepted and recorded
   ```

5. What ran: subagents or one session, the number of rounds, and each check with its command.

The plan's "Red team" section, or a line in the record's "More information", links the report,
or holds it where the plan has no place to link to.

## Rules

- The report is written in English.
- Stay read-only until the user agrees to a change. Then change only what the user approved: the
  target, the records it names, and the report. Leave the rest of the working tree as you found
  it: the scratch files stay outside it.
- Never mark a finding settled without one of the three outcomes and its evidence.
