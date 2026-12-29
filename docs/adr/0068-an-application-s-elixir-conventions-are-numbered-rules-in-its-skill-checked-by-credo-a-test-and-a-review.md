---
status: proposed
date: 2026-12-29
decision-makers: []
consulted: []
---

# T-68 · An application's Elixir conventions are numbered rules in its skill, checked by Credo, a test and a review

## In short

An AI assistant writes most of the code of an application that EHOS generates. It first reads a
skill: instructions with numbered rules for the code. We found code that did not follow our Elixir
conventions, because a rule was missing, or because nothing checked the rule. This decision adds the
missing rules. In a new application, `mix precommit` fails when code breaks a rule that a tool can
check. A review reads the code for every rule. An existing application keeps its own checks, and the
installer prints a notice that says how to take the new ones.

## Context and problem statement

The plugin `ehos-app` for Claude Code has the skill `ehos-app:elixir`. It also has the skill for the
review that the assistant runs before a pull request. The Elixir package `ehos_app` is the
installer. It writes the files of a new application, with the checks of `mix precommit`.

In December 2026 we compared a written set of Elixir conventions for Phoenix applications with the
code of the two applications that were generated last. The code departed from it for two reasons:

- **The skill had no clear rule.** It did not say what `if`, `case` and `with` are each for. We
  found a `with` of one step (one `<-`), an `if` block inside a `case`, and a catch-all in an
  `else`.
- **The skill had a rule, and no tool reported a break.** The rules ask for a `@spec` on each public
  function, and one application has functions with none. The rules forbid a `case` or `with` inside
  another, and no check looked for one (#908). The installer had added a Credo check for
  `list ++ [item]`, but its priority is low, and Credo shows low priorities only in strict mode.

The most serious gap was in migrations. No rule named `mix ecto.gen.migration`, and both
applications have migrations whose version is a round time, typed by hand. Two branches can type the
same version, and Git merges them with no conflict. In a new database, Ecto then refuses to run any
migration. In a database that already ran one of the two, Ecto skips the other and says nothing.

## Decision drivers

- A rule that a tool can check gets a check.
- A new application passes `mix precommit` before anyone changes it.
- An upgrade of `ehos_app` does not make `mix precommit` fail in an existing application.
- An application gets no new dependency when the tools that it has can do the work.

## Considered options

1. Rules in the skill, strict Credo, and two new checks in `test/conventions_test.exs`
2. Option 1, with custom Credo checks in place of the two in the test
3. Option 1, with Credo's own `Refactor.Nesting` in place of the two in the test
4. Option 1, and Styler, Doctor and Dialyzer
5. Rules in the skill alone

## Decision outcome

Chosen option: **"Rules in the skill, strict Credo, and two new checks in
`test/conventions_test.exs`"**, because the assistant reads each rule before it writes, and a new
application already has the tools that check.

[The skill](../../plugins/ehos-app/skills/elixir/SKILL.md) had 12 rules. Three of them say more now:
rule 6 on forms, rule 8 on what each construct is for, and rule 11 on how a function says that it
failed. Five rules are new:

- **13.** Code says what it expects. A `case` on a value that the application itself made has no
  catch-all, so an unexpected value raises. A catch-all is for input from outside.
- **14.** Options and constants have names. A function checks its options with
  `Keyword.validate!/2`, and a number with a meaning is a module attribute.
- **15.** The database filters, sorts, limits and counts. Rows that arrive together are written in
  one statement.
- **16.** A generator makes each migration, so its version is the time when the command ran. The
  migration adds the indexes that its queries use. On a table that already has many rows, an index
  has a migration of its own, which does not hold back the writes.
- **17.** The return value of a job tells Oban that the work is done, to try again, or to give up.

| Checked by | Rules | What it finds |
| --- | --- | --- |
| Credo, now in strict mode and with 6 more checks | 8 (control flow), 11 (`@spec` and failures) | a public function with no `@spec`, a pipe into a `case` or an `if`, a step such as `{:order, o} <- {:order, get(id)}`; and, from the skill's page on style, `list ++ [item]` |
| `test/conventions_test.exs` | 5 (the owner of a table), 8 (control flow) | a query outside the module that owns the table; new: a `case`, `with`, `cond` or `if` block inside another, and a `with` of one step |
| Boundary, a library that checks when the code compiles (no change) | 12 (areas) | a page that uses the repo, a context that uses another one without naming it |
| The review | all | what no tool finds, such as a query that loads a whole table, or a typed migration version |

- **A new application** gets the new Credo configuration and test. The test skips the files in its
  list `@older_flow`, which is for code from before the rules. The list starts with one file that
  `phx.new` writes, `core_components.ex`. The test fails when a file in the list breaks no rule any
  more, so the list can only shrink.
- **An existing application** keeps its Credo configuration and its test. When it upgrades
  `ehos_app`, it gets the new version of the plugin, with the new rules and the stricter review.
- **In a review**, a broken rule in a line that the change adds becomes a P1. A P1 holds back the
  pull request until the author fixes it, or says why the rule does not fit. Before, it was a P2,
  which is a suggestion.
- **The plugin is released first**, as `ehos-app` 0.20.0, and then the installer. In the other
  order, a new application would have the new checks and the old skill.

### Left out, and why

These conventions are in the written set, and we did not take them:

- **Sagas for work of several steps.** An application describes its business to EHOS in contracts. A
  process manager, which is a part of a contract, takes each event and issues the next command.
- **A permission model and an audit log for administrators.** EHOS has roles and an event log.
- **A context for each table, and a service for each operation on several tables.** Here a context
  owns all the tables of its area, and calls another context that it names.

### Consequences

- Good, because the author learns of a break that a tool can find from `mix precommit`, before a
  review.
- Good, because the rules cover defects too, not only style: a migration that never runs, a foreign
  key with no index, a job that repeats a permanent error.
- Good, because the database does the work of a query. In the trial below, the query that finds who
  gets a reminder takes 10 ms or less, where the old code took 190 and 46 ms.
- Good, because a new application gets no new dependency. Its `mix precommit` took 3.17 s before
  this change and 3.17 s after it, the median of 5 runs on one machine.
- Good, because `mix precommit` of an existing application checks nothing new.
- Bad, because many Elixir developers write a `with` of one step, and must now change it to a
  `case`. A team that disagrees writes its own rule in its `docs/elixir.md` and changes the test.
- Bad, because Phoenix's generators write code that fails. After `mix phx.gen.json`, Credo reports
  each missing `@spec`, and the test reports three `with` of one step.
- Bad, because most rules have no tool, and none of the new ones has. A review can miss a break. No
  test can find each typed version: many end in `00`, but so does one generated version in 60.
- Bad, because the test skips a whole file in `@older_flow`, new code included. Teams add components
  to `core_components.ex`. We accept this, because the review still reads each new line.
- Bad, because reviews have more findings, also in existing applications, and authors will decline
  some. We accept this, because no tool checks rule 15, the rule behind the faster query. As a P2,
  a break of it would not hold back a pull request.
- Bad, because the skill with its reference pages grows from 40 to 64 KB. An assistant reads the
  rules and the page for the code that it writes, not every page.

### Confirmation

On each pull request that changes `ehos_app`, `Mix.Tasks.EhosApp.InstallTest.TestTools` runs the
generated test on code that breaks its rules and on code that follows them. It runs that test and
Credo on a whole new project, and checks that an existing application keeps its files. The full
`mix precommit` of a new project runs in the `e2e` job, only by hand or for a release of `ehosctl`,
the command-line tool of EHOS.

## Pros and cons of the options

### Custom Credo checks

- Good, because a comment in the code can allow one line.
- Bad, because an application would get more files, and Credo must load them. The test already
  exists, and reads the same code.
- Bad, because checks in a dependency would change `mix precommit` of an existing application when
  it upgrades.

### Credo's `Refactor.Nesting`

- Good, because Credo has it already, and a comment can allow one line.
- Bad, because it counts an `fn`, a `for` and a one-line `if` as a level. It refuses a `case` inside
  `Enum.map/2`, which our test allows, and two files that `phx.new` writes.
- Bad, because it does not look for a `with` of one step.

### Styler, Doctor and Dialyzer

- Good, because Styler corrects what Credo only reports, and Dialyzer checks that a `@spec` is true.
- Bad, because each is a new dependency and makes `mix precommit` longer. This can be a decision of
  its own later.

### Rules in the skill alone

- Good, because nothing changes in an application.
- Bad, because everything then depends on the assistant and the review, also what a tool can find.
  The skill asked for a `@spec`, and one application has functions with none.

## More information

Proposed under [#1907](https://github.com/EmpoweredHouse/ehos-tools/issues/1907). Its comments have
[the trial in detail](https://github.com/EmpoweredHouse/ehos-tools/issues/1907#issuecomment-8179301105)
and [the report of a red team](https://github.com/EmpoweredHouse/ehos-tools/issues/1907#issuecomment-8179301570)
on an earlier draft.

**What the checks find in real code.** This is the main reason for the checks. On copies of the two
applications, they found a `with` of one step and `list ++ [item]` in both. In the larger one, they
also found blocks inside blocks and public functions with no `@spec`. The applications are private,
so this record gives no counts.

**The trial.** Six assistants built the same feature, each in a new application. Two had the old
skill and checks, two had a first draft of this change, and two had a second draft. Each cell has
the results of the two. The times are medians on one machine:

| | Old skill and checks | First draft | Second draft |
| --- | --- | --- | --- |
| Places that a script marks as a possible break | 3 and 2 | 1 and 0 | 1 and 1 |
| New lines in `lib/`, without tests | 1,124 and 1,360 | 1,205 and 1,133 | 1,063 and 1,167 |
| Find who gets a reminder, in 50,000 invoices | 190 and 46 ms | 10 and 7 ms | 8 and 7 ms |
| Import 5,000 rows | 133 and 124 ms | 518 and 474 ms | 105 and 130 ms |
| Show the first page of 50,000 invoices | 3 and 11 ms | 3 and 11 ms | 11 and 11 ms |

- **The drafts broke no rule that the script looks for.** Their three marks are a catch-all for
  input from outside, which rule 13 allows. The drafts also had the new checks, so we do not know
  what the skill does alone.
- **Reminders got faster.** With the old skill, both assistants loaded every overdue invoice. With
  rule 15, the other four asked the database.
- **The import got slower at first.** The first draft led to one write for each row, so the second
  draft added the rule on rows that arrive together.
- **The first page and the size of the code show no clear change.** The two runs with the old skill
  differ by 236 lines, more than the averages of the versions do.

Six runs are a small sample. No draft had rules 16 and 17, so nobody has tried them yet.

Revisit this decision when the installer adds Styler, or when Credo's `Refactor.Nesting` can ignore
an `fn`, a `for` and a one-line `if`.
