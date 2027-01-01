---
status: accepted
date: 2027-01-01
decision-makers: [Emil Wojtaszek]
consulted: []
---

# T-71 · The commands that install and upgrade EHOS on a server are under `ehosctl server`, and the old names are refused from the same release

## In short

A person can run EHOS on their own computer or on a server. On the computer, each command starts
with `ehosctl local`. On a server, some commands start with `ehosctl server`, but the install and
the upgrade do not. So `ehosctl upgrade` does not say which kind of EHOS it changes, and a new person
must learn an exception. The new names are `ehosctl server install` and `ehosctl server upgrade`.
Then the first word says where EHOS runs. The old names stop working in the same release, with no
transition, because the product is at an early stage. What the commands do does not change.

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
(10 lines in 9 files of eh-os's `lib/`), and the published notes of its releases name
`ehosctl upgrade`. An EHOS that is already installed keeps those texts, while the person's `ehosctl`
moves on.

## Decision drivers

1. **The name says which kind of place changes:** this computer, or a server. It does not say which
   server; `--installation`, or what stands in for it, does.
2. **One rule to learn.** People and AI agents both guess a command from its neighbours.
3. **One name for each command.** The product is at an early stage, and nobody runs EHOS in
   production yet (1 January 2027). Changes of this kind are normal now, and a second name is code,
   tests and help that somebody must later remove.

## Considered options

1. `install` and `upgrade` move under `ehosctl server`, and the old names are refused at once
2. The same move, with the old names working for a time
3. The names stay, and the help texts say more
4. One `ehosctl install` and one `ehosctl upgrade` for both places, chosen by `--installation`
5. `ehosctl server up` also installs EHOS, as `ehosctl local up` does
6. The names stay, and `ehosctl upgrade` always asks, with the installation's name and host

## Decision outcome

Chosen option: **1**, because it is the only one that meets the three drivers.

- **The rule.** The first word says where EHOS runs or that it does not matter:
  - `ehosctl local …`: the EHOS on this computer;
  - `ehosctl server …`: a server, the EHOS on it reached from outside EHOS, and what this computer
    keeps for them, as `server export` and `server handover` read;
  - every other command is not tied to one of the two places. Most reach a running EHOS through its
    API, the same for both. Others need no EHOS, such as `init`, `verify`, `versions` and `doctor`.
- **The new names** are `ehosctl server install` and `ehosctl server upgrade`. They take the same
  options, give the same output and exit codes, and hold the same Lease
  ([T-58](0058-every-ehosctl-command-that-installs-ehos-s-chart-holds-one-lease-of-the-installation-renewed-while-it-runs.md)).
  Their modules are mounted under `server`, as `server backup` is.
- **The old names are refused** as unknown commands, as `ehosctl trust` was when it became
  `ehosctl trusts`. There is no alias, no notice and no transition. The changelog marks the change
  `Breaking` and gives the new names.
- **`ehosctl --help` still says how EHOS gets on a server.** The summary of `server` becomes "Make a
  server, and install, upgrade and reach EHOS on it."
- **What prints a command prints the new name**: `ehosctl`'s advice, `ehos_platform`'s messages,
  the documentation, and then EHOS itself.
- **Not decided here:**
  - `ehosctl resources add-database`, `remove-database` and `mark-gone`, which also act on the
    server from outside EHOS and break the rule above. They stay, because their neighbours under
    `resources` are about the same thing. A test lists them as the exceptions.
  - Whether `server upgrade` always asks before it starts (option 6). It can be added to this one.

### Consequences

- Good, because `local` and `server` read as a pair: `up`, `invite` and `upgrade` are in both.
- Good, because the commands of a server are in one help, and each has one name.
- Bad, because an EHOS released before its texts change tells a person to run a command that a newer
  `ehosctl` refuses as unknown, and the notes of published releases do the same. So do eh-os's pages
  for a security update, the replacement of a token and a recovery, until their pull request merges,
  right after the release of `ehosctl`. We accept this: the installations of today are few and not
  in production. EHOS's texts change in the first release of EHOS after the `ehosctl` with the new
  names, so that the gap is short.
- Bad, because an EHOS that prints a new name can meet an `ehosctl` that is too old for it. So EHOS
  changes its texts only after that release of `ehosctl`, and each new text names the first `ehosctl`
  that has the command. The texts that ask for "ehosctl 0.37 or later" now must name that version too.
- Bad, because scripts that call the old names fail until somebody changes them. eh-os's server check
  is one: it installs and upgrades a real server with them.
- Bad, because the new name prevents no upgrade of the wrong server. An ordinary upgrade asks
  nothing when each release on the way says that it does not change the database. When no
  installation is named, `EHOSCTL_INSTALLATION`, the link of the repository or the current
  installation chooses the server.
- Bad, because `server upgrade` can be read as an upgrade of the machine. Its help says in the first
  sentence that it upgrades EHOS, and that `server up` changes the machine.
- Bad, because the pair is not complete: `local up` installs EHOS, and `server up` does not.
  `server up` already names its next step, `server tunnel`. After it, `server up` also says: if EHOS
  is not installed on this server yet, run `ehosctl server install --installation NAME`, with the name
  of this server, because another installation can be the current one. It does not look whether EHOS
  is there.
- Bad, because the texts are many. With the full names only, they are about 100 lines in
  `packages/ehosctl` (code and pages), 17 in `ehos_platform`'s code, 51 in eh-os's current
  documentation and 10 in its `lib/`, besides tests, the chart's comments and eh-os's developer
  tools. The pages also use the short forms `install` and `upgrade`, which are not counted.

### Confirmation

To write with the change:

- `Ehosctl.CommandTest` lists `server install` and `server upgrade` on the platform plane, and has no
  top-level `install` or `upgrade`. It holds `resources add-database`, `remove-database` and
  `mark-gone` as the only platform commands under `resources`.
- A test runs `ehosctl install` and `ehosctl upgrade`, and expects the refusal of an unknown command.
- A test holds that the line of `server` in `ehosctl --help` names install and upgrade.
- A test holds that `server up` names `ehosctl server tunnel` and then `ehosctl server install`, each
  with `--installation` and the name of the server it made.
- A test finds no `ehosctl install` or `ehosctl upgrade` in the texts of `packages/ehosctl`,
  `packages/ehos_platform` and `docs/golden-path.md`, outside the changelogs. It also reads the
  fragments that no release holds yet, except the one of this change. It joins strings and lines
  that are split before it searches: one message of `ehos_platform` splits the name today. It cannot
  judge a short form, so the review of the change reads those.
- After the release of `ehosctl`, one run of eh-os's server check installs and upgrades EHOS on a real
  server with the new names. The `e2e-local` job proves nothing here: it runs `ehosctl local`.

## Pros and cons of the options

### 1. Under `ehosctl server`, old names refused at once

- Good, because there is one name from the first day, as in earlier renames, and nothing to remove
  later.
- Bad, because an EHOS that is already installed prints a command that `ehosctl` then refuses.

### 2. The same, old names for a time

- Good, because the advice of a released EHOS still works.
- Bad, because it needs a mechanism that `ehosctl` does not have, a command that runs and is not in
  the help, for installations that are few and not in production.
- Bad, because the end only delays the refusal: a released EHOS prints the old names forever.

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
- Bad, because the steps between the two are a person's: with public certificates, the first
  install stops with the DNS records to make, the person makes them, and then runs it again.
- Bad, because `server up` rents a machine that costs money, and a failure of one part would leave
  a person unsure which part to repeat. It can be added later, on top of option 1.

### 6. The names stay, and `upgrade` always asks

- Good, because it is the only option that gives a person the chance to stop an upgrade of the wrong
  server, and it changes no text.
- Bad, because the exception in the names stays, and a question is no help to a person who looks for
  the command.
- Bad, because each script must add `--yes`. It changes what the command does, so it is a decision of
  its own, and it fits with option 1.

## More information

- **Decided under:** no issue. The work gets one of its own, and no code has changed yet.
- **eh-os:** D-92 names the two commands, and
  [D-87](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0087-ehosctl-is-one-tool-for-the-developer-and-the-operator-with-a-governed-plane-through-the-api-and-a-platform-plane-outside-it.md)
  lists `install` in the platform plane. Each needs one line under its title that points here. After
  the release of `ehosctl`, a pull request to eh-os changes the texts of EHOS, `docs/INSTALLING.md`,
  the other current pages, the chart's comments, and the server check together with the version of
  `ehosctl` that it pins (`tools/ehos_dev`): either one alone breaks it.
- **Here:** the "Confirmation" of
  [T-13](0013-ehosctl-runs-the-platform-plane-s-tools-pinned-through-mise-and-keeps-an-installation-s-server-under-the-name-its-governed-commands-use.md)
  lists `install` and `upgrade` as commands of their own; it has an "Amended by" line.
- **Order of work:** after the open work on `install.ex`, `server.ex` and the stop of children
  ([#1821](https://github.com/EmpoweredHouse/ehos-tools/issues/1821),
  [#2005](https://github.com/EmpoweredHouse/ehos-tools/issues/2005),
  [#2006](https://github.com/EmpoweredHouse/ehos-tools/issues/2006)), which changes the same files.
- **Red team:** run on this record before its acceptance, one round, nine findings. Each one changed
  the text above; the pull request that added this record lists them. The user then chose option 1
  over the transition that the first draft proposed.
- **Revisit:** when a third place for EHOS appears, such as a cluster that the company already has.
