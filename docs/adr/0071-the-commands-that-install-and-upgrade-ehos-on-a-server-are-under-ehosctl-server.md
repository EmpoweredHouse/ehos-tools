---
status: proposed
date: 2026-12-31
decision-makers: []
consulted: []
---

# T-71 · The commands that install and upgrade EHOS on a server are under `ehosctl server`, and their old names work until `ehosctl` 1.0

## In short

A person can run EHOS on their own computer or on a server. On the computer, each command starts
with `ehosctl local`. On a server, some commands start with `ehosctl server`, but the install and
the upgrade do not. So `ehosctl upgrade` does not say which EHOS it changes, and a new person must
learn an exception. We propose the names `ehosctl server install` and `ehosctl server upgrade`.
Then the first word says where EHOS runs. The old names still work until version 1.0 of `ehosctl`,
and each run shows the new name. What the commands do does not change.

## Context and problem statement

`ehosctl server` first held what makes and reaches a machine, and `ehosctl install` and
`ehosctl upgrade` held what puts EHOS on it. The names of the last two come from eh-os
([D-92](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0092-the-installation-code-is-a-package-in-ehos-tools-and-ehos-s-release-carries-the-chart-and-modules-it-installs.md),
"the installer is `ehosctl install`, and the upgrade is `ehosctl upgrade`"). D-92 decides where the
code lives; it does not discuss the names.

Two things have changed since:

- **`server` is no longer only the machine.** `server invite`, `server backup`,
  `server recovery-kit` and `server restore-keys` act on the EHOS that runs on it
  ([T-65](0065-ehosctl-server-backup-copies-ehos-s-database-through-a-pod-of-the-installation-into-age-and-names-the-copy-only-once-it-is-known-whole.md),
  [T-69](0069-server-restore-keys-also-puts-keys-back-where-ehos-is-not-installed-and-the-key-of-second-factors-when-openbao-s-ids-differ.md)).
- **There is a second place where EHOS runs.** `ehosctl local`
  ([eh-os D-268](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0268-ehosctl-local-runs-a-released-ehos-in-a-k3d-cluster-of-its-own-on-a-person-s-computer-with-the-code-that-mix-ehos-cluster-uses.md))
  has its own `up`, `invite` and `upgrade`. `ehosctl local upgrade` and `ehosctl upgrade` now stand
  side by side, and the second one does not say "server".

Released software prints the old names. The console and the refusals of EHOS tell a person to run
`ehosctl upgrade --github-app`, `ehosctl upgrade --allowed-image-prefix` and `ehosctl install`
(10 lines in 9 files of eh-os's `lib/`). An EHOS that is already installed keeps those texts, while
the person's `ehosctl` moves on.

## Decision drivers

1. **The name says which EHOS changes.** An upgrade can migrate a database, so a wrong target costs
   more than a longer name.
2. **A command that a released EHOS prints works.** A person who follows a refusal must not meet
   "unknown command".
3. **One rule, with no exception to learn.** People and AI agents both guess a command from its
   neighbours.
4. **Now is cheaper than later.** Nobody runs EHOS in production yet (31 December 2026).

## Considered options

1. `install` and `upgrade` move under `ehosctl server`, and the old names work for a time
2. The same move, with the old names refused at once
3. The names stay, and the help texts say more
4. One `ehosctl install` and one `ehosctl upgrade` for both places, chosen by `--installation`
5. `ehosctl server up` also installs EHOS, as `ehosctl local up` does

## Decision outcome

Proposed option: **1**, because it is the only one that meets the first three drivers together.

- **The rule.** The first word says where EHOS runs or that it does not matter:
  - `ehosctl local …`: the EHOS on this computer;
  - `ehosctl server …`: a server, and the EHOS on it, reached from outside EHOS;
  - every other command: a running EHOS through its API, the same for both, or this computer and
    project alone, such as `init`, `verify` and `doctor`.
- **The new names** are `ehosctl server install` and `ehosctl server upgrade`. They take the same
  options, give the same output and exit codes, and hold the same Lease
  ([T-58](0058-every-ehosctl-command-that-installs-ehos-s-chart-holds-one-lease-of-the-installation-renewed-while-it-runs.md)).
- **The old names** run the same modules. They print one line on stderr with the new name, so
  what a script reads on stdout does not change. `ehosctl --help` does not list them;
  `ehosctl help install` still answers, and names the new command.
- **They end with `ehosctl` 1.0**, in a release whose changelog marks it `Breaking`. An
  EHOS from before the change of its texts still prints the old names then. So the refusal of an
  old name goes on to name the new command.
- **What prints a command prints the new name**: `ehosctl`'s advice, `ehos_platform`'s messages,
  the documentation, and then EHOS itself.
- **Not decided here:** `ehosctl resources add-database`, `remove-database` and `mark-gone`, which
  also act on the server from outside EHOS and break the rule above. They stay, because their
  neighbours under `resources` are about the same thing. A test lists them as the exceptions.

### Consequences

- Good, because `local` and `server` read as a pair: `up`, `invite` and `upgrade` are in both.
- Good, because `ehosctl --help` loses two lines, and the commands of a server are in one help.
- Bad, because the pair is not complete: `local up` installs EHOS, and `server up` does not.
  `server up` must therefore say that EHOS is not installed yet, and name `server install`.
- Bad, because two names for one command live side by side until 1.0. A test holds them to one
  module, so that they cannot drift.
- Bad, because an EHOS that prints a new name can meet an `ehosctl` that is too old for it. So
  EHOS changes its texts only after the release of `ehosctl` with the new names, and an old
  `ehosctl` answers "unknown command" until the person updates it.
- Bad, because the texts are many: about 100 lines in `packages/ehosctl` (code and pages), 17 in
  `ehos_platform`'s code, 53 in eh-os's documentation and 10 in its code, besides tests.
- Neutral: this differs from earlier renames, such as `ehosctl trust` to `ehosctl trusts`, which
  refused the old name at once. Those names were not in the texts of a released EHOS that tells a
  person what to run.

### Confirmation

To write with the change:

- `Ehosctl.CommandTest` lists `server install` and `server upgrade` on the platform plane, and its
  list of commands has no top-level `install` or `upgrade` except as old names.
- A test runs each old name and its new name with the same arguments, and compares stdout and the
  exit code; stderr of the old one has the new name.
- A test finds no `ehosctl install` or `ehosctl upgrade` in the texts of `packages/ehosctl` and
  `packages/ehos_platform`, outside the changelogs and the old names' own module.
- The platform part of the `e2e-local` job does not change: it runs `ehosctl local`.

## Pros and cons of the options

### 1. Under `ehosctl server`, old names for a time

- Good, because the target is in the name and a released EHOS's advice still works.
- Bad, because of the double names until 1.0.

### 2. The same, old names refused at once

- Good, because there is one name from the first day, as in earlier renames.
- Bad, because an installed EHOS tells a person to run a command that `ehosctl` then refuses.

### 3. The names stay

- Good, because nothing changes for anyone.
- Bad, because the help text explains an exception that the name creates. `ehosctl upgrade` can
  also be read as an upgrade of `ehosctl` itself.

### 4. One command for both places

- Good, because there is one verb, as for `login` and `deploy`.
- Bad, because the target hides in the current installation or in a flag. eh-os D-268 keeps `local`
  from ever being the current installation, to prevent that kind of mistake.
- Bad, because the two take different options: a server has a host, certificates, mail and a GitHub
  App, and `local` has none of them.

### 5. `server up` also installs

- Good, because the pair with `local up` would be complete.
- Bad, because the steps between the two are a person's: with public certificates, the DNS records
  are made after the server has its address, and before the install.
- Bad, because `server up` rents a machine that costs money, and a failure of one part would leave
  a person unsure which part to repeat. It can be added later, on top of option 1.

## More information

- **Decided under:** no issue yet. If the record is accepted, the work gets one.
- **eh-os:** D-92 names the two commands, so an accepted T-71 needs one line under D-92's title
  that points here, in a pull request to eh-os. The same pull request, or one after it, changes the
  texts of EHOS, `docs/INSTALLING.md` and the start guide.
- **Here:** the "Confirmation" of
  [T-13](0013-ehosctl-runs-the-platform-plane-s-tools-pinned-through-mise-and-keeps-an-installation-s-server-under-the-name-its-governed-commands-use.md)
  lists `install` and `upgrade` as commands of their own; it gets an "Amended by" line.
- **Order of work:** after the open work on `install.ex`, `server.ex` and the stop of children
  (#1821, #2005, #2006), which changes the same files.
- **Revisit:** when `ehosctl` 1.0 is planned, or when a third place for EHOS appears, such as a
  cluster that the company already has.
