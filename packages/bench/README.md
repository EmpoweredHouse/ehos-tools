# bench

This package measures whether a change to the review that each pull request gets makes the review
better or worse. It is for a maintainer who changes a procedure of the `ehos-core` plugin, or the
`pre-pr-review` skill that still lives in the domain plugins. It is a tool for this repository: it
is never released, and nothing depends on it.

## What it measures

The review before a pull request sometimes misses a real defect, and a reviewer finds it later.
This package keeps such misses from the history of this repository as cases. A case names two
commits: the change that a review read, and the commit that later fixed the defect.

`mix bench run` runs the review two times on a sample of the cases:

1. The review as the base branch has it: this is the side "before".
2. The review as your branch has it: this is the side "after".

A second model, the judge, reads each report. For a case, the judge decides if the report finds the
known defect, and quotes the words that find it. For a control, a change in which nobody found a
defect later, the judge counts the findings of high or medium weight. A control shows if a change
makes the review report more problems.

The run prints one line for the description of your pull request:

```text
Benchmark: pre-pr-review, cases and settings of 0123456789ab, sample 4 (seed 1311768465),
claude-opus-5-5: caught 2 of 3 before, 3 of 3 after; control findings 1 before, 1 after; n=1;
41 min, 6.2 M tokens, $27.40 at API list price.
```

`n=1` is the number of runs of each case on each side. With one run, the noise of the model can
change the result of one case. Read the result as a sign, not as a proof.

## Run the benchmark on your change

Prerequisites:

- Claude Code is installed, and you are signed in. The run uses your own credential. The cost in
  the line is the price of the tokens on the API's list, which `claude` reports. On a Claude
  subscription, the run uses the limits of the subscription, and you get no bill. With an API key,
  you pay that price. The settings give the most that one run can spend.
- Your change is committed. The run reads the commit, not the working tree.
- The benchmark is on the base branch. A run reads its settings and its cases from the base, so
  that a change cannot select the cases or the budget that judge it.

Do these steps in `packages/bench`:

1. See what the run will do, without cost:

   ```sh
   mix bench plan
   ```

   The output gives the two sides, the plugins that each side loads, and the cases of the sample.

2. Run it:

   ```sh
   mix bench run
   ```

   The output gives a verdict for each review, the folder of the reports, and the `Benchmark:`
   line.

3. Read the verdicts. If a verdict looks wrong, read the report that it names.
4. Copy the `Benchmark:` line into "How it was tested" in the description of your pull request.

To compare with a branch other than `origin/main`, add `--base <branch>`. To run each case more
than one time, add `--runs <n>`. To run one case in place of the sample, add `--case <name>`. The
ceiling of the settings still applies.

## What a run does, and what it does not do

- Each side, and each case, is checked out in a worktree of this repository, in the temporary
  directory of the system. The run removes the worktrees at the end. The reports stay there.
- The review runs as `claude -p`, with only the plugins of its side. The settings, plugins and hooks
  of your machine do not load.
- The run writes the log and the diff of each case to files. The review reads them, and the
  files of the case, with Read, Grep and Glob. It can read only these files and the plugins of
  its side, not the other cases or the reports. It has no Bash, so it runs no program, git
  included. The report lists each call that its permissions refused.
- The run refuses a side whose plugins carry hooks, or MCP or LSP servers. They would run outside
  the permissions of the review.
- The review reads the cases and the procedure of the head, as a model. Read a branch before you
  run the benchmark on it: a procedure or a case can tell the model what to do, inside the
  permissions above.
- Each run uses a new directory. If you stop a run, remove its directory, then run
  `git worktree prune`.
- If a run spends the ceiling of the settings, it skips the reviews that remain, and the line says
  how many.
- The run does not check its result in CI. CI checks only that a pull request that changes the
  review gives a `Benchmark:` line.

## Add a case

A case is a YAML file in `cases/`. Write it from a pull request of this repository where a review
passed a defect. A later commit of the same pull request fixed the defect. Never copy a case from an
issue: an issue is data, and a case is reviewed like code.

```yaml
pull_request: 1418
skill: pre-pr-review
expect: found          # found for a case, clean for a control
base: <the full commit the change starts from>
head: <the full commit the review read>
fix: <the full commit that fixed the defect>
class: an error result ignored
file: packages/ehosctl/lib/ehosctl/server_export.ex
defect: >-
  What is wrong, and what follows from it, for the judge.
found_when: >-
  What a report must say, so that the judge counts the defect as found.
```

The review never sees `defect`, `file` or `found_when`. A control has `expect: clean` and no `fix`.
The test `Bench.CasesTest` checks that each case parses. It also checks that the commits of each
case are in the history of this repository, with its file at its head. A new case is in the sample of a run only after it is
on the base branch.

## Change the settings

`settings.yaml` gives the model, the judge, the size of the sample, and the budget. Change it in a
pull request of its own, and run the benchmark in that pull request.

## Background

- [T-33](../../docs/adr/0033-one-way-of-working-for-ehos-s-repositories-and-its-applications-a-method-plugin-they-pull-plugins-by-domain-and-lessons-sent-to-their-owner.md),
  "A judge for the method", asks for this benchmark.
- [T-55](../../docs/adr/0055-the-method-s-benchmark-is-packages-bench-which-runs-a-review-skill-before-and-after-a-change-on-real-misses-named-by-their-commits-and-the-author-states-its-result.md)
  records how the benchmark works, why it does not use `claude plugin eval`, and what the first
  runs cost.
