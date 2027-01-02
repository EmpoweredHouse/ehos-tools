---
name: red-team
description: Use after a plan's decisions are settled and before its phases are proposed, before a decision record is accepted, and when the user asks to red-team, stress-test or attack a plan or a decision, in an EHOS repository or an application built on EHOS. Two read-only subagents argue the plan or the record against the code, at most two rounds, every surviving claim is checked or marked unverified, and each finding ends as a change, an accepted risk or a drop with proof, except one kept private because it may be a security defect. Not for a code diff before its pull request (that is the review before a pull request), nor for teaching the user.
argument-hint: "<the plan or the decision record>"
---

# Red team

Target: $ARGUMENTS (the text after the skill name). If empty, take the plan or the decision
record this conversation is writing; if there is none, ask which one.

A plan and a decision record are cheapest to change before the code exists. This skill attacks
one of them before it is approved: a **Red** subagent looks for what is wrong in it, a **Blue**
subagent answers with the author's reasons, and you moderate. You end with each finding settled
in one of three outcomes, so the plan or the record either changes or says why it did not. One
kind of finding goes another way: "A finding that may be a security defect", below.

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

1. For each finding that is still open after the last round, each one at high severity, and each
   one that may be a security defect, run the smallest read-only check that settles it: read the
   code path, run a test or a command, read the documentation of the tool at the version the
   repository pins.
2. If no check can settle it in this session, mark it **unverified** and say what would settle it.
3. Drop what the check disproves. When in doubt about a severity, take the lower one.

## 5. Settle each finding in one of three outcomes

First take out each finding that "A finding that may be a security defect", below, keeps private:
it is settled there, not here. Each other finding ends in exactly one outcome, with its evidence:

| Outcome | When | What follows |
| --- | --- | --- |
| **Changes the plan** | The defect is real, or unverified, and the change is worth it. | The plan or the record changes, on the user's go. The report says what changed. |
| **Risk accepted and recorded** | The defect is real, or unverified, and the user decides to keep the choice. | A line "Risk accepted: …, because …" under the decision it belongs to, where the plan records its decisions (the table's row, or the decision's comment on the issue); in a record, a "Bad, because …" in its Consequences. If the risk may be a security defect, first ask the user whether it may be public, as the section below says. |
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
then. Before it goes to a public place, check that nothing in it shows a finding kept private
("A finding that may be a security defect", below). Where that place is outside this checkout, such
as an issue, post it only on the user's go. A plan that is written down only once it is approved,
such as an application's file in `.plans/`, takes the report when it is written; a plan kept nowhere
keeps the report in the conversation. It holds:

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

A report with no finding to list, for whatever reason, says what was attacked and what ran. It has
no scorecard, and no sentence about findings.

The plan's "Red team" section, or a line in the record's "More information", links the report,
or holds it where the plan has no place to link to.

## A finding that may be a security defect

A public place shows an unfixed vulnerability to everyone before a user can take the fix. In a
public repository (`gh repo view --json visibility` says which it is), these are public places: the
plan and its issue, the report and its scorecard, a decision record, a commit message and a pull
request. A private repository is not a public place.

**A weakness of the design alone** is settled at step 5 as any other finding, since nobody runs it.
A finding is such a weakness only when all of these are true:

- No default branch, release or deployed system has the weakness. Search the default branch, and
  any code or pattern that the design copies or builds on, for the same cause. A record can also
  describe code that exists already.
- The finding can be told without a defect that exists. A design that fails because today's code
  lacks a check shows that missing check.
- The plan does not keep the weakness. If the user accepts it as a risk, the code ships with it, so
  tell them that. Write the line in a public place only if they say that the weakness may be
  public, as a limit that the documentation states. Otherwise it is kept private. Draft its private
  report now, to send once the code exists, and tell the user that whoever builds and merges the
  change must know of it, since the plan does not say it.

**A defect that only an unmerged change has** is fixed in that change, and told as any other finding
once the fix is pushed. First search the default branch, and the repository the code was copied
from, for the same cause: a defect that is there too is kept private. So is one that the user
leaves unfixed. A credential that was pushed is fixed only once it is revoked: tell the user at
once.

**A known limit** can be told as any other finding, in no more detail than the public text that
states it, once the user confirms it. That text is the owner's documentation or decision record,
which accepts the limit on purpose, or a published advisory. An issue, a comment, a pull request or
a plan that shows a defect is not such a text.

**Every other one is kept private**: a possible security defect of a default branch, a release or a
deployed system, in this repository or another. Whether a defect is a security one, or belongs only
to the design, is not the assistant's call alone: in doubt, ask the user, and keep it private until
they answer.

For a finding kept private:

1. **Tell the user in the conversation**: the claim, the evidence, and what it means for the plan.
   Present it apart from the findings of step 5. If the plan already shows the defect in a public
   place, say so at once, and add nothing there.
2. **Report it to the repository that owns the defect**, through its private vulnerability report,
   as its `SECURITY.md` says. For eh-os, ehos-tools and ehos_contract that is
   `https://github.com/EmpoweredHouse/<repository>/security/advisories/new`. If the repository has
   no private report, give the user the draft and send nothing. Show the user each report first,
   and send it on their go. GitHub publishes the report as the advisory once the fix is released.
   So it holds no credential, personal data, configuration or log line, and nothing of a private
   repository: not its name, code, paths or data. A report from eh-os to another repository follows
   eh-os's `CONTRIBUTING.md`, "What leaves eh-os", too.
3. **Until its fix is released, write it in no public place.** A defect of a dependency stays
   private until its owner has released the fix, and this repository has released with it. Leave
   the finding out of the report, the scorecard, the list of what ran, and every line of the plan
   or the record. Number the other findings without a gap, and name only the changes that a listed
   finding made. Do not write that a finding was left out, and do not write "no findings" or a
   count that is then false.
4. **Keep its fix out of the plan.** A public phase or commit that fixes the defect shows it too.
   The fix is made where the private report is handled, such as the private fork of its advisory.
5. **Do not build on a defect that exists.** If the plan copies, worsens or depends on it, the user
   chooses: take that part out of the plan, or wait until the fix is released. Do not say in public
   why.

The plan of a private repository can name a defect of that repository, which is settled at step 5.
Of a defect of another repository, that plan names only the class and the private report. Code that
the template wrote is ehos-tools' to fix too: report the defect there privately, as item 2 says.

A run with no user sends nothing, and puts the draft in its report to whoever started it. Where that
report is public, such as a CI log, it leaves the finding out, and says that a run with the user is
needed, but not why.

## Rules

- The report is written in English.
- Stay read-only until the user agrees to a change. Then change only what the user approved: the
  target, the records it names, and the report. Leave the rest of the working tree as you found
  it: the scratch files stay outside it.
- Never mark a finding settled without one of the three outcomes and its evidence. One kept
  private is settled once the user knows of it and has its draft or its report.
- Never write a finding kept private in a public place before its fix is released ("A finding that
  may be a security defect").
