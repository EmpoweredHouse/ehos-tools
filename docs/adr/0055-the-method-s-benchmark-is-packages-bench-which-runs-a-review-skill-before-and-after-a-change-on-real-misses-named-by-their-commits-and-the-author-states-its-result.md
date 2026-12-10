---
status: accepted
date: 2026-12-10
decision-makers: [emil]
consulted: []
---

# T-55 · The method's benchmark is `packages/bench`, which runs a review skill before and after a change on real misses named by their commits, and the author states its result

## Context and problem statement

[T-33](0033-one-way-of-working-for-ehos-s-repositories-and-its-applications-a-method-plugin-they-pull-plugins-by-domain-and-lessons-sent-to-their-owner.md),
"A judge for the method", asks for a benchmark in ehos-tools, beside the plugins. It holds cases of
a review that missed what a later fix found, runs a procedure on a sample of them before and after
a change, and reports what each side caught and what the run cost in time and tokens. T-33 asks that a pull
request that changes a procedure state that result, and that CI check it. A run uses only the cases and settings on the base branch, and runs a case's code with no
write token. T-33's build order makes it step 4, before `pre-pr-review` and `pull-request` move into
`ehos-core` (#1507), so that the move is judged by it.

The procedure with cases today is `pre-pr-review`, still forked in `ehos-dev` and `ehos-app`. Step
3 of T-33's order, a first `retro` over closed work that was to give the first cases' leads, had
not run in ehos-tools. ehos-tools' own history gives the leads instead: pull requests whose head
passed both reviews, where CodeRabbit then found a defect that a later commit of the same pull
request fixed.

Claude Code ships a tool for this kind of measurement, `claude plugin eval`, which runs cases
against a plugin and scores them with graders. `AGENTS.md` prefers a standard tool to one we
write, so this record says why the benchmark does not use it.

## Decision drivers

- What a pull request states is what each side caught on the same cases, and the cost in time and
  tokens, as T-33 asks.
- A change cannot choose the cases or the budget it is judged by.
- A case is reviewed like code, holds no private code, and is data to the procedure.
- No key reaches a place where a pull request's own skill files run.
- The cost stays bounded, and is paid only when a procedure changes.

## Considered options

1. `packages/bench`, a Mix project that runs `claude -p` itself, with cases that name commits.
2. `claude plugin eval`, with the cases inside the plugin.
3. `claude plugin eval`, wrapped in a Mix task.

## Decision outcome

Chosen option: **"`packages/bench`"**, because it is the one that compares a base with a change, on
cases read from the base, with the cost of each run.

- **The package.** `packages/bench` is never released, like `packages/review`. `mix bench run` reads
  `settings.yaml` and `cases/` from the base commit through git, never from the working tree. It
  checks out the base and the head, and each case's `head`, in worktrees under the system's
  temporary directory, outside every checkout, so that no `CLAUDE.md` of the author's checkout is
  read.
- **A case** is a YAML file that names a pull request, its `base`, its `head` (the commit the review
  read) and its `fix`, the class of the defect, its file, the defect in a few sentences and what a
  report must say to find it. It copies no code. A control, `expect: clean`, is a change in which
  nobody found a defect later. The first are 7 cases and 2 controls, from pull requests of
  ehos-tools under 500 changed lines.
- **A run** starts the whole skill, `/<plugin>:pre-pr-review`, told to skip the steps that need a
  branch and a base (1 to 3) and to stop after step 6 with the pooled findings, so that a change to
  `SKILL.md` or `procedure.md` shows in the result. It runs as
  `claude -p --setting-sources "" --plugin-dir <side>/plugins/<each> --tools … --allowedTools
  … --permission-mode dontAsk --max-budget-usd …`: only the side's plugins load, with no hook or
  permission of the machine. The review has Read, Grep, Glob, Skill and Agent, and no Bash; it
  reads only its case's checkout, its range and its side's plugins, since the side's tree holds
  every case's answer and the reports the other side's. The run
  writes the range's log and diff to files, and the review reads them in place of running git. No
  list of allowed and refused commands keeps git and a shell safe: git runs a program through
  `difftool -x`, `--config-env` or an abbreviated `--open-files`, reaches the network through
  `ls-remote`, and a shell writes a file with `>`; a review that had git found its cases no more
  often than one that read files. A side whose plugins carry hooks, or MCP or LSP servers, in
  their files, their manifest or a front matter, is not run, since they run outside the
  permissions. `--bare` would load less, but accepts only an API key, not the login a
  maintainer uses. The skill is looked for in the plugins `settings.yaml` lists, in order, on each
  side, so the move of #1507 is a side that finds it in `ehos-core`.
- **The model** is the one maintainers review with, pinned by its full id; `settings.yaml` holds it,
  the judge's model, the sample, the runs of each case, and the budget of a review and of a run. The
  sample is drawn with a seed taken from the base commit, one control among it.
- **A judge model** reads each report with the case's defect and criterion, which the review never
  sees, and answers in JSON whether the report found it, quoting the words that did. For a control
  it counts the findings of high or medium weight, which are reported, not scored.
- **The author runs it when they choose**, with their own Claude credential, and copies the
  `Benchmark:` line it prints into the pull request's description. CI neither runs it nor asks for
  the line. A sample of a few cases, one run each, gives a weak signal, and a full run costs about
  $20 at the API's list price; a check that demanded it of every change to the review would cost
  more than it tells. This departs from T-33, which asked that CI read the result.

### Consequences

- Good, because a change to the review shows its effect on defects the review really missed, before
  and after, on the same cases, with what it cost.
- Good, because the cases are a few lines of YAML each, reviewed like code, and point at public
  history that a reader can check out.
- Good, because no Anthropic key is in CI, so no pull request's skill files can reach one.
- Bad, because the review runs on the author's own machine and login, and a model reads the
  procedure and the cases of the head, which can tell it what to do. Mitigation: it has no Bash,
  only reading, a plugin with hooks or servers is refused, the worktrees are removed at the end,
  and whoever runs the benchmark on a branch reads it first. It can still read any file the author
  can, with nothing to send it out with.
- Bad, because the review reads the range from files and cannot run git as the procedure says,
  so the benchmark judges the procedure a little apart from how it runs. Mitigation: the prompt
  says so, and the first runs, whose Bash was refused, caught as many cases as those that had it.
- Bad, because nothing makes the author run it, and the result is the author's word. Mitigation:
  `.claude/review.md` asks a change to the review to say how it was judged, and a reviewer runs
  `mix bench run` on the same base and gets the same sample.
- Bad, because a run costs time and tokens: on a subscription, its limits; with an API key, money.
  The cost the line gives is `claude`'s price at the API's list. The first measured run is in "More
  information".
  Mitigation: the sample, `--max-budget-usd` on each review and a ceiling on the run, all set on
  the base branch.
- Bad, because one run of each case on each side is noisy: a model can find a defect on one run and
  miss it on the next. The line says `n=1`, and `--runs` raises it within the ceiling.
- Bad, because a judge can be wrong. Mitigation: each verdict quotes the words it found, and each
  report stays on disk for a person to read.
- Bad, because a case needs a clone with the whole history. CI's checkout of the package fetches
  it.
- Bad, because we keep a runner of our own. Mitigation: it is small, and the condition under which
  to look again at `claude plugin eval` is below.
- Neutral: `plan` and `retro` have no cases yet. A change to either states that, and stays judged by
  the two reviews and the user, as T-33 says.

### Confirmation

- `Bench.CasesTest` fails when a case does not parse, names a commit this repository lacks, or names
  a file its head does not have.
- `BenchTest` fails when a run reads its settings or cases from anywhere but the base, loads a
  plugin other than its side's, or lets the review use Bash or read beyond its case, its range and
  its side's plugins.

## Pros and cons of the options

### `packages/bench`

- Good, because it compares the base and the change, reads the cases from the base, and reports the
  cost and the tokens of each run from `claude -p`'s JSON.
- Good, because a case can name commits, so nothing is copied.
- Bad, because it is about 600 lines of Elixir and tests that we keep.

### `claude plugin eval`, the cases inside the plugin

- Good, because it is Claude Code's own, with graders, a cost ceiling and a report.
- Bad, because it refuses an eval directory outside the plugin's, so every repository and
  application that installs the plugin would get the cases.
- Bad, because it reports one cost estimate and one wall time for the whole suite, with no tokens.
- Bad, because its comparison is the plugin against no plugin, not a base against a change, and it
  has no way to read cases from the base branch.
- Bad, because a case's checkout needs a scaffold script that runs outside its sandbox.
- Bad, because it is marked experimental.

### `claude plugin eval`, wrapped

- Good, because Mix stays the entry point.
- Bad, because it keeps every limit of the option before, and adds a layer.

## More information

Decided under [#1560](https://github.com/EmpoweredHouse/ehos-tools/issues/1560), one comment for
each decision.

At first CI's `review section` check failed a change to the review whose description had no
`Benchmark:` line. The maintainer dropped that requirement before the pull request merged, after
the measured runs below showed how weak and how costly one run is.

The first measured runs, on 10 December 2026, with the same `pre-pr-review` on both sides
(`ehos-dev` 0.21.0):

- At the API's list price, one review of a case cost $1.64 to $3.46 and took 2 to 4 minutes.
  The sample of 4 cases, on both sides, cost $21.73 and took about 25 minutes, with 40.5 million tokens, most of them read from
  the cache.
- Before and after, the same procedure caught 3 of 3 and 2 of 3: the review of #1516 found its
  defect on one side and missed it on the other. That is the noise of one run, which the line's
  `n=1` names.
- The judge, given each case's fix commit as a report, found the defect in 5 of 7 and refused all 7
  fix commits of other cases. It reads "now fixed" as no finding, which a real report does not
  write.
- `claude -p`'s own `duration_ms` leaves out the subagents' time: it said 4 minutes for that run.
  The runner measures each call itself.
- `--bare` would load no setting at all, but it accepts only an API key, so a run uses
  `--setting-sources ""`, which loaded no plugin of the machine in a check.
- The reviews of the pull request found that `Bash(git *)` let a review push or run any program,
  and then that a list of allowed git commands with a list of refused ones still did, in four ways
  they ran. The review lost Bash.

Revisit when `claude plugin eval` reports each run's tokens and lets the cases live outside the
plugin, or when a run's cost is larger than the misses it shows, as T-33 says.
