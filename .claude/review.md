# Reviewing a change to ehos-tools

This repository's half of the `ehos-dev:pre-pr-review` skill: the skill holds the procedure and
reads this file first. `CONTRIBUTING.md`, "Commits and pull requests", has the same rules for a
person.

## Recording the review

`cd packages/review && mix review record` marks `HEAD` as reviewed. It refuses while changes are
uncommitted. The mark is a file in the repository's common git directory, so every worktree sees
it; it is never committed.

A Claude Code hook (`.claude/settings.json`) runs `mix review gate` in `packages/review` before the
command that opens a pull request (`gh pr create` or `gh pr new`), from the checkout it runs in, and
refuses it while that checkout's `HEAD` has no mark. It also refuses one that names another branch
or repository (`--head`, `--repo`), or that commits, checks out or rebases before it opens the pull
request: commit, record, then open it on its own. While `HEAD` is unreviewed it refuses any other
Bash command that names the one that opens a pull request, a `grep` included, and, whatever `HEAD`
is, a `git commit` whose message names it; write such text through a file (`git commit -F <file>`).
It does not see a push to an open pull request, or one opened through the API.

`mix review record` and the gate also refuse while this machine holds an older tag of a
marketplace than `.claude/settings.json` pins, only an older version of its plugin, or no install
that a session in this checkout loads of a plugin the settings enable (`mix review plugins`,
T-22, T-53): the reviews ran with older skills than the ones this repository asks for, or
without some of them. A later tag passes. A `SessionStart` hook runs the same check at the start of
each session and prints the commands that move the machine.

## Documentation alone

Markdown that no code reads but `mix review.diagrams --check`, and that sets no rule a review or
an agent follows: `README.md`, and `docs/` except `docs/adr/`, `docs/diagrams/` and `docs/img/`.
That check fails on a page that adds a Mermaid block, drops the link to a diagram or links an
image that does not exist, and `changelog.yml` runs it on every pull request. In `docs/adr/`, a fix of a typo or a link in a record is
documentation alone, and so is a row of the table of records in its `README.md`.

Everything else is reviewed, though some of it starts no package's `check` job in CI. That is
anything not Markdown (`.claude/settings.json` and its hook, `.tool-versions`, `.gitattributes`,
every file under `.github/workflows/`, `release-package.yml` included); everything under
`packages/`, whose READMEs, changelogs, templates and `SOURCE.md` its code, its workflows or ExDoc
read; everything under `plugins/` and `.claude-plugin/`, since the `ehos-dev` plugin is what eh-os,
ehos-tools and ehos_contract run; what sets the rules a review checks against: `AGENTS.md`,
`CONTRIBUTING.md`, `.claude/skills/`, `docs/adr/README.md` (its "Writing a record") and this
file; and a new or changed decision record, which the correctness review reads against the code it
decides, or against the code there is when none is written yet (#1446, #1468).

## Security and performance

Secrets and tokens (in CI, in a Dockerfile, in what a generated project commits), trust in fetched
code and pins (a tag can move, a commit cannot), what a generated application serves and which
cookies, authentication and sign-in, unbounded work, work repeated on every run of the installer.

## The checks

`mix check` in every package the change touches. Run `ehos_app`'s from a checkout whose path has no
dot directory (`AGENTS.md`, "Traps already found").

## Verifying for real

A change to `ehos_app` generates a project and runs its `mix precommit`; a change to `ehosctl`
builds the binary and runs `init` with it (`AGENTS.md`, "Trying a change end to end").

`init` runs none of a `server` command. A change to what one does on a server or in a cloud
account, or to the `ehos_platform` code it runs, runs that command from the binary on a new server
of one provider this machine can reach, as #1475 did on Oracle Cloud:

- Only on the user's go: it costs money. With no go, or no user to ask, the pull request says so.
- Every command takes `--installation` with a name of this run's own, such as `review-` and the
  date, used by no folder in `~/.ehos/` and no server in the account. `adopt` runs only on a server
  this run's `up` made. Never use a real installation, or a local k3d cluster that other work
  shares.
- After the run, a failed `up` included, `server down --installation NAME --yes` removes it. If
  `down` fails, stop and tell the user the name and the provider: the server still costs money.
- The pull request names the provider, the commands and what each did, and quotes nothing else of
  their output; or it names the provider it could not reach and why.

## A finding skipped

A GitHub issue labelled `follow-up`, naming the pull request that found it. The
`ehos-dev:triage-follow-ups` skill works through the open ones.

A skipped finding that may be a security one is never an issue, and the pull request does not name
it. Show it to the user and, on their go, send it through the private vulnerability report of the
repository it is about, ehos-tools, eh-os or ehos_contract:
`https://github.com/EmpoweredHouse/<repository>/security/advisories/new`. In doubt whether it is
one, ask the user (`CONTRIBUTING.md`, "From an issue to `main`"). The same holds for a finding that
is not skipped, when the defect is on `main` or in a release (the procedure, "A finding that may be
a security defect").

## The pull request

The `ehos-dev:pull-request` skill writes the description and opens the pull request. This section
gives the rules that are this repository's own. `.claude/settings.json` pins a tag of `ehos-dev`
that has the skill, and `ehos-core` comes from the same tag. If the session does not have it, its
plugin did not load or Claude Code still holds an older version: tell the user, who restarts
Claude Code. In a run with no user, stop and report it, as `AGENTS.md` says for a skill the
session does not know. How a machine moves to the pinned tag, and installs `ehos-core`:
`CONTRIBUTING.md`, "Releasing the `ehos-dev` plugin".

- **The base** is `main`, and the pull request is not a draft.
- **The title** is a short sentence that says what changes for a reader, as a commit subject is
  (`CONTRIBUTING.md`, "Commits and pull requests").
- **The first line** names the issue and, for a step's part, the eh-os step: "Closes #110. Part of
  EmpoweredHouse/eh-os#371 (Stage 7, step 14)." (`CONTRIBUTING.md`, "From an issue to `main`").
- **A changelog fragment.** A change a user of `ehosctl`, `ehos_app`, `ehos_design`, `ehos_diagrams`,
  `ehos_platform`, `ehos_tunnel`, `ehos_bus` or `ehos_release` can see adds a changie fragment of that package.
  Otherwise the description has a line `No changelog (<package>, …): <why>`, at the end of
  "What", which CI's `changelog` check reads. A line with no package passes only when one package
  is missing.
- **A change to a procedure of `ehos-core`**, or to `pre-pr-review` in a domain plugin, says in
  "How it was tested" how it was judged: the `Benchmark:` line that `mix bench run`, in
  `packages/bench`, prints, run on the branch as it is reviewed (its `README.md` says how), or that
  the two reviews and the user judged it. Running the benchmark is the author's choice; it is worth
  its cost for a change that may make the review find more or less. The same holds for a change to
  this repository's part of `plan` or `retro`: a move of the `ref` in `.claude/settings.json`,
  which can bring a new `ehos-core`, or a change to this file, to `AGENTS.md`, "Execution
  discipline", or to `CONTRIBUTING.md`, "Where the work is recorded" or "From an issue to
  `main`". No check reads this; the review does.
- **No sections of its own** beyond the template's.

CI's `review section` check fails while `## Review` is missing or empty, and runs again when the
description is edited.

## Before a fix

Nothing beyond the procedure.

## What reviews of this repository keep finding

Look for these on purpose; each one has already happened here. A mistake that a test or a check
now catches is not listed: its test says it. Before you remove a rule, here or in `AGENTS.md` or
`CONTRIBUTING.md`, list what else it stops, as `ehos-core:retro`, "What can go", says: a guard
rarely fires. The steps for running a fork's change here existed for the CI App's key, and also
kept a fork's code from a run whose `github.token` can write releases (#1169).

Each area below names its paths. Read "Every change" for each change. Then read each area that
names a path the change touches, the old path of a renamed file included:
`git diff --name-only --no-renames <range>` lists them, for the range the review reads. Also
read an area whose paths hold code that calls what the change changes, or that a decision record
in the change decides. Add a new item to the area
that names the paths it is about, or to "Every change" when it applies to every change.

### Every change

- Documentation says what the code does. A commit message that claims a fix the code makes only
  in part costs the next round; the review compares the two.
- A changie fragment describes the change for a reader of the package, and a link in it is a
  GitHub URL, since the section becomes the release's notes. Its `body` is a block scalar
  (`body: |-`, the text indented under it). A body written on the `body:` line breaks the YAML at
  the first `: ` in it, such as `` `applied: nil` ``, and the release cannot read the fragment; it
  is also cut, with no error, at the first ` #`, such as "(see #12)" (#1261).
- A change edits a fragment only while it is in `.changes/unreleased/`. A release cut while the
  pull request is open removes it, and a merge that keeps the edited file brings it back as a new
  fragment of a release that has it already (#576). No check sees that yet: read a conflict on a
  fragment as a sign of it.
  CI's `changelog` check fails such a pull request when the release is on `main` as it runs, and
  `main` after the merge when it was not (#585). Before merging a pull request whose package was
  released since the check last ran, merge `main` into it, so the check runs on the release.
- A page that tells a maintainer how to set up GitHub (an environment, a ruleset, a caller of a
  reusable workflow) is read against what the workflows and the checks read, and against the live
  settings with read-only `gh api` calls. A setting the page names may not exist yet; a ruleset
  is read as the check reads it (active, the exact pattern, excludes, bypass); and a caller gives
  the permissions of every job of the called workflow, since GitHub checks them all when the call
  starts, the skipped ones too.

### Elixir in any package

Paths: every `*.ex`, `*.exs` and `*.eex` file.

- A new result or a new check of a function that several paths share reaches every caller:
  `execute/3` gained `:changed`, and `up`'s first administrator, which called it directly,
  returned the bare atom, on which ehosctl crashed (eh-os#1836); a refusal of a link at `_build`,
  meant for a utility service's repository, refused every application whose `_build` is a link
  (#917). Find each caller of a function whose results or checks change, and test the other path.
- New code follows [T-20] as `ehos-dev:elixir`, rules 1 to 4, says. `ConventionsCase` holds most
  of it, but not in `ehos_app`, and not randomness, a function in `opts` for a test, or a test
  that swaps an implementation through `Application.put_env` or `System.put_env`: look for those.
  Not a finding: `mix.exs`, `config/*.exs` and a Mix task reading the environment, and the code
  the installer writes into a project. Code written before the rule is not either, even where a
  change touches it, until its area moves.
- A fake answer in a test is the real program's own, read in its source: EHOS's status, code and
  sentence in eh-os's controller and `docs/*-api.md`, and what a program on the server prints. A
  refusal code EHOS never sends (`no_application` for its `not_found`) made a test pass while a
  real EHOS failed the command (#917). A check for "warn" undid every rotation on a real server
  while the tests passed, since k3s's `token rotate` always warns (eh-os#1836).
- A process started with `start_link` from another's callback has that process as its parent:
  when the parent exits, `gen_server` calls `terminate/2` and never `handle_info/2`, even when the
  child traps exits. A goodbye written in `handle_info({:EXIT, …})` never runs (#935).
- A process that holds a credential (a private key in `:ssl` options, a token) redacts it in
  `format_status/1`: a crash report prints the state and the last message (#935).
- A secret never reaches the arguments of a program, `grep` included: any user on the host reads
  `/proc/<pid>/cmdline`. A script on the server matches it with the shell's own `case`, and gives
  it to the program that needs it in that program's environment (eh-os#1836). A command offered to
  read a secret in the person's shell keeps it out of every environment: in a subshell, after
  `unset v; set +a`, since an exported `v` or `allexport` sent the value into ehosctl's
  environment and every program it starts (#315).
- `Regex.replace/3` with a string replacement reads `\1` followed by digits as a larger group
  number: when the inserted text can start with a digit, replace with a function.
- A test of a split, a limit or a timeout must be able to fail against what really happens. A
  loopback read is about 9 KB, so a test that writes 3 MiB never sees a read split into frames
  (#935). A test that runs a clock faster than the real one, to shorten a socket's timeout,
  shortens every wait read from that clock: a limit the test asserts on real time must still be
  able to fail within the wait, or the test checks nothing and flakes on a slow runner
  (ehos-tools#571).
- A test that reads compiled code (`:beam_lib`, `debug_info`) or picks modules by their source
  path works under `mix test --cover`, where `:code.which/1` names no file, and from a checkout
  anywhere, a path under a `lib/` directory included, and fails, rather than checking nothing,
  when no module matches (ehos-tools#571).
- A `receive` whose `after` waits for a program to end starts again with each message, so output
  that keeps coming never reaches it: count the wait from a deadline. On it, kill the program by
  its OS pid, since a release's `stop` needs distribution, which a generated project turns off
  (#882).
- A test that writes to the filesystem does it under its own `tmp_dir`.
- Code that reads a shell command to tell data from what runs (`EhosApp.Review.Shell`) is
  attacked with the shell's own rules, in bash and in zsh, which the Bash tool may run: a `#`
  that is not a comment inside `$(…)#` or `(( … ))`, a subscript or `printf -v` that runs a
  quoted `$(…)`, an assignment that changes which program a name runs, a program that a copy or
  an alias stands in for. Two rounds of review found such a bypass in each rule written to allow
  one more case; a rule that refuses whatever the shell expands held (#1803).
- A parser given text from outside (a release's notes, a document) has a bound on its size and
  its time, together for all the texts one command reads, and catches what it raises: 4 KB of
  nested brackets kept EarmarkParser busy for 13 seconds, a byte that is not UTF-8 raised, and
  `upgrade` hung or crashed before its question (#1754). On the bound, the text is shown as
  written, escaped.

### The installer

Paths: `packages/ehos_app/`.

- A second run changes nothing. A file the developer owns is written once (`write_rendered/3`;
  `AGENTS.md`, "Traps already found"), and what the developer removed or declined is never brought
  back: a declined design system, a moved sign-in link, a tuned daisyUI theme.
- A project from an earlier version is a separate case from a new one, with its own test: what it
  already has (a migration that went to an earlier version, a workflow from 0.2, a package on a
  commit no version pinned) decides what the run adds. Test the project moved by hand before the
  run as well as the one left as it was.
- Code is read as code. A regular expression over source matched a call in a comment and missed
  one split over lines; parse it (`Code.string_to_quoted/2`) instead, and say what a file that
  does not parse means.
- A notice says what the developer has to do, in words that match what the run did.
- A warning fires only on a project that needs the step. A check that matters only when the run
  rewrites a line (whether the line's options can be written back) runs after the check that says
  no rewrite is needed; in the other order a project that needs nothing gets the same wrong
  warning on every run.
- What the installer writes from a newer release of a dependency (a module, a child, a route) is
  written only where the project is on that release: one kept on a commit of its own may not have
  it, and a child or a forward naming a module it lacks fails the boot (`contract_pins/1`, #882).
- A `use` an installer adds goes after the module's own `use`s: Igniter finds a repo by the first
  `use` in its module (`select_repo/2`), so a `use Boundary` above `use Ecto.Repo` made a second
  run find none (ehos-tools#506). A test case, which nothing finds by its `use`, may take one
  first, as `ConnCase`'s Boundary does, before the setup the run put after its own.

### The platform

Paths: `packages/ehos_platform/`, and `packages/ehosctl/lib/ehosctl/server*.ex`.

- A step before the prerequisites runs on a new server too, where cert-manager, CloudNativePG and
  Traefik are not installed: a `kubectl get` of one of their kinds there exits 1 with "the server
  doesn't have a resource type", which `--ignore-not-found` does not cover. Ask for the kind's CRD
  first, an object the API server answers for, as `bundled_traefik` does: kubectl's "no resource
  type" says the same of a running installation whose kind is not served yet after a restart. The
  tests answer every call with exit 0 unless told; test the new server's answer (eh-os#1236).
- kubectl's `-o json` is indented over many lines: never parse it line by line, as helm's one-line
  JSON is (`last_json/1`). A Secret that was there was never read, so a run again was refused. Read
  it as `kubectl_json/2` does, and answer with `Jason.encode!(value, pretty: true)` in its test
  (ehos-tools#992).
- A value that can be large, such as a CA's PEM, never goes into one argument: Linux takes at most
  128 KiB in one, and an RDS bundle is about 160 KB. Give it to Helm in a values file only this user
  reads, as `with_private_json/3` writes one (ehos-tools#992).
- An answer that may be "cannot tell" (`nil`) is decided by the fewest reads it needs: a read
  added for one answer (`false`) goes after the answers that do not need it, or a failure of that
  read turns them into `nil` too, and its calls run where they cannot change the answer. Bound
  any read per Helm revision: the history can list 256 (ehos-tools#1262).
- In `ehos_platform`, an error of a failed `tofu`, `helm`, `kubectl` or `ssh` is an
  `EhosPlatform.Failure`, not a string. A clause `{:error, message} when is_binary(message)` before
  a catch-all drops it without a word: `Server.pin/1` let `up` succeed with the account not
  recorded (#979). Match the Failure too, and give the test a fake that answers one.
- A script ehosctl runs on the server keeps what it read until it has read it all, so that a
  failure prints no keys and no email addresses. It catches a failure inside `$(…)`
  (`v=$(…) || exit`), which otherwise reads as an empty value. And since sh has no pipefail, it
  captures what a command printed, with its own status, before any pipeline reads it (#1157,
  eh-os#1836).
- A step of `EhosPlatform.Install.server/1` that changes the cluster runs after every check that
  can still refuse, the chart's pull and GHCR's answers included: a refusal after it leaves the
  cluster changed, and an uninstall leaves it with no release (eh-os#3003). A step for one
  installation alone, such as `local`, says what that installation needs, never a server's
  remedy such as GHCR_TOKEN or a tunnel.
- A new step of `EhosPlatform.Install.server/1` that changes the cluster asks `held(opts, …)`
  first, and is added to the list under `:held` in its `@doc`, in T-58 and in the test that asks `:held`
  before each step in order. Without it, a run that lost the installation's Lease changes the
  cluster while another run holds it (#1688).

### The server's administrators (`EhosPlatform.Server.Administrators`, eh-os D-199)

Paths: `packages/ehos_platform/lib/ehos_platform/server.ex`,
`packages/ehos_platform/lib/ehos_platform/server/`, `packages/ehosctl/lib/ehosctl/server*.ex`,
`packages/ehosctl/lib/ehosctl/installation_copy.ex`,
`packages/ehosctl/lib/ehosctl/state_passphrase.ex` and
`packages/ehos_platform/lib/ehos_platform/source.ex`.

- A record copied from another workstation (`installation.json` in a handover) names another
  person: check it against the server before acting as them, as `tunnel` does.
- A mark in `installation.json` travels with every copy of the folder, a handover's included: a
  mark that lets a command act without being told (`administrator_pending`, which lets `up` name
  a person by default) says whose it is, and is honoured only for them. In the same way, a key
  already on the server without a name can be the key every administrator shares: never give it a
  person's name.
- A command run on the server over SSH has its own time limit (`kubectl --request-timeout`): SSH's
  keepalive holds a session open while the remote command waits for ever.
- What `up` recorded (the place in `installation.json`) does not say a server is there: it is
  written before the apply, and kept by an apply that failed and by `down`. Read the plan.
- A check that a removed key is gone reads every line of every user's `authorized_keys`, and GCP's
  metadata, by text, as sshd and GCP's guest agent read them, not as ehosctl's parser does. A
  record ehosctl leaves in the file (`# ehos-administrator-removed:`) is read narrowly, since
  anyone who writes the file can forge one (ehos-tools#1155, #1157).
- A change to what `up` keeps reaches every path that writes the folder before it: `adopt` writes
  the variables from what the cloud admits, which a person who left can have added, and once `up`
  kept the addresses SSH admits, it kept theirs too. Read what each writer of the folder promises
  of the next `up` (eh-os D-208, #1413).
- A printed `ehosctl server up` keeps what the server has: `--ssh-from` replaces the SSH entries
  without a name with the blocks it is given (T-48), and a new SSH key makes the server again on
  AWS, Oracle and OVHcloud. A procedure that prints one gives the recorded blocks and the shared
  key (#1105).
- A command that unpacks a file someone else made into `~/.ehos/` reads it as hostile: it checks
  each entry's path and type and the total size before it writes, refuses what the sender's copy
  leaves out (a planted `tofu/` or `kubeconfig` is code or a credential the next command runs),
  and writes beside the place and renames into it. What `--force` moves aside is put back when
  the write fails, and whatever it held elsewhere, such as a keychain item kept under its name,
  goes with it. A secret kept by name in a keychain outlives the folder of that name, and a later
  installation of the same name reads a stale passphrase: a command that moves or removes the
  folder says what happens to the item (#1105).

### `ehosctl`'s commands

Paths: `packages/ehosctl/` and `packages/ehos_platform/`.

- A read that follows a decision needs its own capability, which the person who decided may not
  hold: a process owner approves a promotion with `ehos.release.approve` alone, and may not read
  production's deployments. Such a refusal after the decision is not the decision's, and advice
  to run the command again holds only for a command that has changed nothing yet (#246, #979).
- An id EHOS answers is in lower case whatever case it was asked in (`Ecto.UUID`): compare what it
  answers with an id sent in lower case, not with the one the person typed (#246).
- An error's message is a string or an `Ehosctl.Failure`. Code that uses it as a binary (`<>`, a
  `String` function, `is_binary/1`) fails on a Failure; use `Failure.added/2`, `Failure.said/1`
  or `Failure.sentence/1`. A fake that answers a string where `Ehosctl.HTTPImpl` gives a Failure
  hid a crash that printed no error at all (#979).
- A command a person pastes, under `Next:` or `What to do:` or in a sentence such as a `look:`,
  runs in a shell only what ehosctl meant (#979, #1047, #1061, #1062, #1063, #1081, #1105):
  - Each value in it that ehosctl did not write itself, a name EHOS echoes above all, is quoted
    with `EhosPlatform.Shell.word/1`, never `Refusal.shown/1`, which escapes for a terminal and
    whose double quotes let a shell expand `$(…)`. A value in an address is a segment built with
    `Api.segment/1`. A word to replace is in capitals, never `<word>`.
  - It passes `Output.pastable?/1`, which reads its words as a POSIX shell does: a value that holds
    `\` is left out, since fish reads it inside single quotes, and so is a quoted value that starts
    with `-`, which the command reads as an option. `pastable?` lets an unquoted word that starts
    with `-` through, as the command's own option. So write each value into a command only through
    `Shell.word/1`, which quotes every value that starts with `-`, and never quote an option of the
    command. A command printed as a program ran it (`init`'s steps) writes its own options
    unquoted.
  - It is printed only through `Output.next/1` or `what_to_do/2` (an `Ehosctl.Failure`'s
    `to_do`, which a refusal hook of `Api.write/4` may give through `Refusal.added/2`), through
    `Output.commands/2` under a sentence of its own, such as a warning's, which checks only the
    commands, so its sentence shows no outside value that is not `Output.printable?/1`, or, in a
    sentence that only refers to it, through `Output.mentioned/2`, whose caller gives each
    command as `{:command, command}` apart from the words, never between backquotes of its own:
    a backquote in a value shown in the words would move where the command starts. These leave
    it out when a value is not `Output.printable?/1`: `Output.render` prints a line with such a
    value in double quotes, where a shell expands the `$(…)` that `Shell.word` kept in single
    quotes, and doubles the `\` of `'\''`. A `look:` is the bare command.
  - Advice that ends in a colon goes with its commands when none can be printed: advice a person
    needs without the command ends in a full stop (`Failure.pasted/2`).
  - A command left out of the words is left out of `--json` too: filter once, where the result is
    built, and keep the sentence that introduced it.
  - `Output.mentioned/2` with no `otherwise` gives `""` when it leaves a command out: give the
    sentence without the command as `otherwise` wherever the words matter without it, or an
    empty sentence drops an explanation, or leaves `, .` in the sentence around it (#1754).
- A governed command's offered command names its installation through `Config.command/2`, never
  `--installation #{name}` by hand: in a GitHub Actions job the name is `EHOSCTL_URL`, which no
  kept installation has, and the pasted command failed (#1148). That holds for a command named
  in a sentence through `Output.mentioned/2` too, such as one a preview or a warning names.
- A date a person reads goes through `Output.date/1`, which also takes `nil` and text that is not
  ISO 8601, and a value that is not there is `Output.none/0` (`<none>`), never `none`, `-`, an
  empty cell or words in brackets. `Ehosctl.ValuesTest` and `Ehosctl.Case.ehosctl/2` fail on a raw
  date, `(none)` and `(not set)`, but not on `none`, `-` or an empty cell, nor on a question asked
  through `Ehosctl.Terminal`: look for those, since a seed profile can be named `none`. A value
  that is there but not known, or that has a meaning (`never`, `n/a`), says so in words (#979).
- What a command opens at EHOS, such as a data session, is ended on every way out: each answer
  the command refuses, an exception (`try … after`), and an answer of a shape it cannot read,
  where a `FunctionClauseError` from a parse skipped the end. A cleanup in a `with`'s `else` does
  not see a value its clauses bound, so a listener bound in the `with` stayed open (#924).
- A new place an installation comes from, such as a project's link, reaches every path that
  chooses or changes one: `up`'s refusal of a name nobody gave, a bare `login`, and what a
  sign-in writes besides (`current`). A link chose the installation for `up`, which then made a
  server, and `login` made the link's installation current for every directory (#1555).
- What `Ehosctl.Runner.run/3` returns holds stderr too, a warning git wrote before its answer
  among it, and git prints a path as it is, a newline in a directory's name included: a path
  read from a program is one line, and absolute, or none (#1555).
- A page that the loopback listener serves, and that holds what proves a callback (a `state`), is
  read by any local program, and by a web page whose name was rebound to `127.0.0.1`: serve it once,
  at a random path, to the listener's own `Host` alone. The path is in the browser opener's
  arguments, which another user of the computer can read, so check what the callback brings back
  (the app's owner, not only its name) against what was asked for, or show it and ask (#1581).
- A secret written before a step that can fail outlives the failure, and the next run keeps it:
  record what it belongs to (a client id), refuse to keep it for anything else, and read again what
  runs before advice after a failure says to undo something (#1581).
- A program a person uses on the terminal (psql) runs through `Ehosctl.Runner.foreground/3`:
  under Burrito `ehosctl`'s stdout is a pipe, where psql shows no prompt, and Ctrl-C reaches the
  launcher and the VM, which stops in its break menu (#924).
- A step that repairs what a concurrent run did assumes it knows which run won. A read of the
  release before the write does not settle it: another install can land after any read, and
  Helm has no compare-and-set. Without a lock, such a step says what it found and writes
  nothing (#1674).
- A program can read the words or the lines that a command prints. T-60 sends scripts to
  `--json`. A program reads a command with no `--json` as text. It can also read the words
  inside `--json`, such as `.error.message`. Only the names of the fields, the codes in them
  (`.error.code`, `.error.kind`) and the exit codes are stable (`Ehosctl.Output.error/4`).
  Before the review calls a change of words a change for people alone, search for the command
  and its words in three places:
  - this repository's `.github/workflows/`, where `ehos-service.yml` matches a refusal's sentence;
  - `packages/ehos_app/priv/templates/`, where `ci.yml.eex` matches the same sentence;
  - eh-os, with `gh search code --repo EmpoweredHouse/eh-os '<command>'` or a checkout of `main`.

  In 0.75.0 the data sessions test of eh-os read the old lines of `db tunnel`, and only the
  review of eh-os's pin move found it (#1754, #1802).
- **A check of a signal on the binary reads the VM, not the launcher.** Burrito's launcher
  installs no handler: SIGINT or SIGTERM to the group ends it with the signal's code whatever the
  VM does, and what the VM prints on stdout then goes to the launcher's ended pipe. A test that
  reads only the status of `$!` or that output passes with the VM still running, or stopped in
  OTP's break menu. Find the VM (`pgrep -s "$session" -x beam.smp`) and check that it ended, with
  a standard input that stays open, where a menu would wait (#2000).

### Pins, releases and workflows

Paths: `.github/`, `packages/ehos_release/`, `packages/review/`, `.changie.yaml`, either
`priv/pins.json`, `packages/ehosctl/lib/ehosctl/template.ex`,
`packages/ehosctl/lib/ehosctl/build.ex`, the dependencies or the version in a `mix.exs`,
`packages/ehos_app/lib/mix/tasks/ehos_app.install.ex`, `packages/ehos_app/priv/templates/`, and
`CONTRIBUTING.md`, "Versions and releases", which says how to move a pin.

- A dependency from GitHub is pinned to a commit, with the tag it carries in a comment: a tag can
  move ([T-11]). Pins live where `AGENTS.md`, "Rules that are easy to break", says, and nowhere
  else.
- A CI check of what a pull request changes reads its merge commit, the checkout's `HEAD`
  against `HEAD^1`, not `base.sha` against `head.sha`: a branch cut before a release lacks the
  release, which merging carries in (#585).
- A version on `main` is a released one, and a build of it is not that release: code that tells a
  release's build apart reads what CI says of it (`Ehosctl.Build.release?/1`), not its version
  (T-35).

### Skills and plugins

Paths: `plugins/`, `.claude-plugin/` and `.claude/`.

- A skill's rule is one its subagent can follow and the agent that runs it can check. "Only read"
  told to a subagent that holds `gh` and the user's token is neither: the parent never sees its
  calls, and `gh api` posts once given `-f`. Fetch what the subagent needs into files, and name
  the tools it uses, the ones its own steps call for included (#1176).
- Naming the tools is not limiting them. Claude Code's Agent tool takes no list of tools: a
  subagent has the tools of its type, and the built-in types keep a shell. A skill that limits a
  subagent starts it as an agent type that a plugin ships with only those tools, such as
  `ehos-core:reader`, and says what to do where the harness cannot. A shell allowed for one
  command is a shell: `git -C … diff --output` writes a file and `-c core.pager=…` runs a program
  (#1530).
- A Claude Code permission is as wide as its pattern, and git and a shell are wider than any
  list of them. `Bash(git *)` allows `git push` and `git -c core.pager=<program>`;
  `Bash(git -C * diff *)` with `git push` refused still allows `git -C x difftool -x sh … diff`,
  `--config-env` and `ls-remote`; `Bash(cat *)` allows `cat f > file`. A run that reads what it
  must not obey gets no Bash: give it what it needs in files. A plugin's hooks and MCP servers,
  and a skill's front matter `hooks`, run outside the permissions (#1560).
- A process id read again later may be another process's. Code that signals what a command
  started reads where each signal goes once, while the program runs, and asks whether it still
  runs through its port as well as its id. It never looks up an ended program's child again. An
  answer that suspends processes lists them again until no new one appears, since a task started
  meanwhile escapes the first list (#1821).

[T-11]: ../docs/adr/0011-a-generated-project-pins-eh-os-contract-s-release-by-the-commit-its-tag-names.md
[T-20]: ../docs/adr/0020-code-in-ehos-tools-and-the-applications-it-generates-is-behaviour-driven-with-hammox-mocks.md
