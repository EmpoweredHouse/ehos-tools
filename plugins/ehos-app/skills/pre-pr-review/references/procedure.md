# The procedure

How a change is reviewed before its pull request: run two reviews in parallel, settle what they
find, prove it, record it. `ehos-dev:pre-pr-review` and `ehos-app:pre-pr-review` both follow it.
Each plugin is installed alone, so each carries a copy of this file; ehos-tools' `packages/review`
holds the two copies equal.

The skill that sent you here fills in two things:

- **The repository's part**: a file whose sections, by heading, say what this procedure leaves to
  the repository. A step that names a section reads it there. Where the part has no "The base",
  the base is `main`; any other section a step needs and the part lacks: stop and ask the user
  rather than taking another repository's answer.
- **The two reviews**: what each looks for, which skills each invokes, and what its report
  holds. Every skill a review invokes comes with the plugin, and none is optional.

## Steps

1. **Commit everything.** The review reads committed history, and the record covers one commit.
2. **Find the base.** The open pull request's (`gh pr view --json baseRefName`), or the one the
   part's "The base" names: a stacked change is reviewed against its parent branch. Before the
   branch is first pushed, rebase onto it (`git fetch origin && git rebase origin/<base>`), so the
   review covers only this change. Once it is pushed, rebasing rewrites what others may have, so
   merge the base instead (`git fetch origin && git merge origin/<base>`), or ask the user; never
   force-push on your own.
3. **Documentation alone?** If the change is documentation alone as the part's "Documentation
   alone" defines it (check with `git diff --stat origin/<base>...HEAD`), neither review has code to
   read: check every claim the documentation makes against the code instead, say in the pull
   request how, and skip steps 4 to 7. "The checks" still run where they cover what the change
   touches, and the gate still asks for the record.
4. **Review the exact range with the two reviews, in parallel.** They look for different things,
   and each misses what the other finds. Start both as subagents in one message, each told to
   report findings and change nothing, to read every changed file in full at `HEAD`, and to read
   the part's "What reviews of this repository keep finding" and look for those on purpose. Give
   each the absolute path of the checkout and the range, `origin/<base>...HEAD` (in a later round,
   at step 7 or after the pull request is open, the new commits and the commit the last review
   ended at, as `correctness.md` says): the session may run in another repository, so each runs
   its git commands as `git -C <checkout> …`, and stops when the range shows no change or another
   one. Each is also told to invoke its skills through the Skill tool, never to do a skill's work
   from what it remembers of it, and to open its report with the skills it invoked and any it
   could not.
5. **Check each report** before settling anything. A report that does not name each skill the
   skill file gives its review, without saying the session lacks it, did that part from memory;
   one that lacks what the skill file says its report holds has not done that review. Send that
   subagent back, once, for both at once. When a review says it could not invoke a skill, try it
   yourself: if that works, the subagent lacked the Skill tool, so run that review again with it.
   If this session does not know it either, its plugin did not load, or the machine holds an
   older version of the plugin than the repository pins (the review gate's `plugins` command,
   where the repository has it, says which, and how to move the machine): tell the user, and in a
   run with no user, stop and report it. A review does not go on without a skill it names.
6. **Pool what both return, drop duplicates, and settle every finding.** First take out each one
   that may be a security defect and that "A finding that may be a security defect", below, keeps
   private: it is settled there, not here. Settle each of the others as one of:
   - **fixed**: a real problem. Fix it in its own commit, with a message stating the failure
     scenario, and a test that fails on the old code. Check that it does in reverse: undo the fix in
     the working tree alone, committing nothing, run the test's file, and watch that test fail for
     the defect the fix removes (at its assertion, or by raising the error the finding names), not
     at an error the mutation itself brings (a compile failure, a half-applied substitution), and
     any other in it that fails do so for the same defect. Where the test calls something the fix
     adds, keep that, and undo only the behaviour. Then restore it (`git restore <files>`), and
     check that `git status --porcelain` prints nothing. The mutation has to apply in full: a
     substitution that matches half of a change, or a Perl pattern that interpolates
     `@module_attribute` as an empty array, breaks the code rather than undoing the fix, and
     whatever fails then proves nothing. Check the mutated file's diff, or mutate with a tool that
     does not interpolate.
   - **no change needed**: the finding is wrong. Write down why in one sentence.
   - **skipped**: real but out of scope, or of low weight, and not a security defect that only this
     change has. File it as the part's "A finding skipped" says, and say so in the pull request,
     with why.

   Follow the part's "Before a fix" first, where it asks something. Where the session has the
   ReportFindings tool, report the outcomes with it (`fixed` / `no_change_needed` / `skipped`);
   the pull request's Review section records them in any case, except one kept private.
7. **Review the fixes the same way.** A fix is a change like any other: the commits that fix
   findings go through both reviews before the pull request is opened. **Two rounds are the
   most:** what the second finds beyond a defect in those fixes is skipped and filed, except a
   security defect that only this change has, which is fixed all the same.
8. **Pass "The checks"**, checking each command's own exit code, never `tail`'s:
   `out=$(<command> 2>&1); rc=$?; echo "$out" | tail -30; echo $rc`.
9. **Verify for real** what the tests cannot see, as "Verifying for real" says. Note what you ran
   and what you saw.
10. **Record the review** as "Recording the review" says. Uncommitted changes are not covered, so
    `git status --porcelain` must print nothing first.
11. **Open the pull request** with the `pull-request` skill of the same plugin, as "The pull
    request" says, once the user has asked for the pull request. If they asked for the review
    alone, stop after step 10 and ask. Its section on testing says what you ran; its Review section names the skills
    each review invoked, and lists what each of the two reviews found and what became of each
    finding, or says the change is documentation alone. The skill also puts that list on the
    issue, where the work runs through one. In a public repository, a finding kept private is in
    neither.

## A finding that may be a security defect

A public place shows an unfixed vulnerability to everyone before a user can take the fix. This
section holds also where the repository's part does not say it, and for a finding of any step, a
check of documentation, a review comment and a weakness listed outside the change included.

**A defect that only this change has**, on no default branch and in no release, is fixed in this
change, whatever its weight; only the user can decide otherwise. In a stacked change, one that the
unmerged parent has is fixed in the parent. Say nothing of the defect in public before the fix is
pushed. Then report it as any other finding, since nobody runs it. First search the default branch,
and the repository the code was copied from, for the same cause: a defect that is there too is kept
private. A credential that was pushed is fixed only once it is revoked: tell the user at once.

**Every other one is kept private**: a defect of the default branch or of a release, also when this
change could fix it, and a defect of another repository.

**No change goes out with a security defect.** While this change has one that is not fixed, copies
or worsens one that is kept private, or has one in doubt, do not open the pull request. If it is
open, tell the user that it must not merge. For a copied or worsened one, the user chooses: take
that part out of the change, or wait until the private fix is released and is in this change. Do
not say in public why.

If the user decides to go on without the fix of a defect that only this change has, the pull request
can open, and the defect is kept private from then on: draft its private report before the pull
request opens, and tell the user that whoever merges must know of it outside the pull request. In a
private repository, name it in the pull request and file it as a skipped finding instead. A copied or
worsened defect that is kept private has only the two ways above.

Whether a defect is a security one, or is only this change's, is not the assistant's call alone: in
doubt, ask the user, and keep it private until they answer.

For a finding kept private:

1. **Report it to the repository that owns it**, through its private vulnerability report. For
   eh-os, ehos-tools and ehos_contract that is
   `https://github.com/EmpoweredHouse/<repository>/security/advisories/new`; for another
   repository, what its `SECURITY.md` says. If it has none, give the user the draft and send
   nothing. Show the user each report first, and send it on their go. A run with no user sends
   nothing, and puts the draft in its report to whoever started it; where that report is public,
   such as a CI log, it says only that a run with the user is needed.
2. **Write the report as a text that will be public**: GitHub publishes it as the advisory once the
   fix is released. It holds no credential, personal data, configuration or log line, and nothing
   of a private repository: not its name, code, paths or data. A report from eh-os to another
   repository follows eh-os's `CONTRIBUTING.md`, "What leaves eh-os", too.
3. **Until its fix is released, write it in no public place**: no issue, comment, pull request,
   commit message, CI log, or file of a public repository (a code comment, a test, a rule, a list of
   what reviews find). Do not write that a finding was left out, and do not write "no findings" or
   a count that is then false: name the skills each review used, and list the other findings. A
   public commit that fixes the defect shows it too, so the fix is made where the report is
   handled, such as the private fork of its advisory, and not in this change.
4. **Tell the user** what was kept private and where it went.

A private repository is not a public place (`gh repo view --json visibility` says which it is). A
defect of its own that its default branch already has is settled at step 6, as its part says. Where
it meets a defect of another repository, its pull request may name the class of the defect and the
report.

## After the pull request is open

After review comments or a failed CI run, fix, commit, and go through steps 4 to 10 again, both
reviews included, for the new commits before pushing them, and add what they found to the
description's Review section. The gate guards only the command that opens a pull request, not
later pushes: this part is yours to keep.

Before any push to an existing pull request, check it is still open: a commit pushed to a merged
pull request's branch never reaches its base. Test the state itself, since `gh pr view` exits 0
for a merged pull request too:

```bash
[ "$(gh pr view <number> --json state --jq .state)" = OPEN ] && git push
```
