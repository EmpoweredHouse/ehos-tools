---
status: accepted
date: 2026-12-04
decision-makers: [Emil Wojtaszek]
consulted: []
---

# T-47 · `ehosctl server up`, `down`, `adopt` and `export --hand-over` hold a lock of the installation, and refuse while another holds it

Amended by [T-54](0054-ehosctl-server-tunnel-and-server-import-hold-the-installation-s-lock-too.md): `server tunnel` and every `server import` hold the lock too.

## Context and problem statement

[T-45](0045-ehosctl-hands-an-installation-over-in-an-age-file-encrypted-to-the-receiver-s-ssh-key-and-a-copy-that-does-not-own-the-state-refuses-up-and-down.md)
lets `ehosctl server export --hand-over` give the state of an installation to another installation
administrator, and mark the folder on this computer as handed over. From then on, `up` and `down`
refuse here. The hand-over is right only if no command changes the state after the copy is read.

#1418 made the export refuse while OpenTofu's lock file, `.terraform.tfstate.lock.info`, is in the
folder, and compare the state again right before the file takes its name. Two cases stayed
unseen ([#1422](https://github.com/EmpoweredHouse/ehos-tools/issues/1422)):

- an `up`, `down` or `adopt` that started before the export, and applies after the mark: OpenTofu
  holds its lock file only while it plans or applies, not while `up` downloads a release, asks a
  question or waits for the person to read a plan;
- an apply that ends between the last check and the mark.

In both, the command changes a state that this computer no longer owns, and the person who
imported the file holds an older one.

## Decision drivers

- A hand-over never gives a state that a command of this computer changes after it.
- A command that stopped (killed, its terminal closed, the computer off) does not block the next
  one for good, and a person can clear what it left without reading code.
- No native code: `ehosctl` is a Burrito release, and runs on macOS and Linux.
- Reuse what `ehosctl` has before writing something new.

## Considered options

1. A lock file per installation, `~/.ehos/<name>.lock`, held through `Ehosctl.FileLock` by
   `ehosctl`, which calls `EhosPlatform.Server`.
2. The same lock, held by `EhosPlatform.Server.up/1`, `down/1` and `adopt/1` themselves.
3. An OS lock (`flock`) on a file of the installation.
4. A mark in `installation.json` that the commands write when they start and remove when they end.

## Decision outcome

Chosen option: **1, a lock file per installation held by `ehosctl`**, because it reuses the lock
that [T-08](0008-ehosctl-keeps-a-sign-in-s-refresh-token-in-the-system-s-keychain-else-a-file-only-the-user-reads-and-renews-under-a-lock.md)
already takes for a sign-in and `config.json`, with its rules for a lock whose process is gone, and
changes one package.

- `up`, `down` and `adopt` take the lock right after they know the installation's name, before
  they ask a question or download a release, and let it go when they end.
- `export --hand-over` takes the same lock before it checks that the folder owns the state, and
  lets it go after it has marked the folder. `export` without `--hand-over` takes none: a copy gives
  the state to nobody.
- A command that finds the lock refuses at once, unlike a sign-in's lock, which a command waits
  for up to 2 minutes: an `up` takes many minutes, and a wait would only delay the same refusal.
- The lock is beside the folder, not in it: an export never copies it, it is there before `adopt`
  makes the folder, and `down` leaves it alone.
- A lock whose process no longer runs is broken by the next command, one breaker at a time, as
  T-08 says. A lock whose process id a restart gave to another process of the same user is not
  broken: the refusal names the two files to remove.

### Consequences

- Good, because the export and the commands that change the state exclude each other for their
  whole run, so neither case of #1422 can occur between two commands of this `ehosctl`.
- Good, because a second `up` of the same installation now refuses before it downloads anything.
  Before, it reached OpenTofu, which refused on its own lock file.
- Bad, because the lock binds only `ehosctl`. An `ehosctl` older than this one, or a program that
  calls `EhosPlatform.Server` without `ehosctl`, takes no lock. Mitigation: the export keeps the
  checks of #1418 (OpenTofu's lock file, the state compared before the file takes its name), and
  checks again that the folder owns the state after age is installed. Today no program but
  `ehosctl` calls `up`, `down` or `adopt`: eh-os's tooling keeps only `mix ehos.server.check`,
  which reads the folder and runs none of them.
- Bad, because a lock file outlives a process killed while it held it. Mitigation: the next command
  breaks it when the process no longer runs, and the refusal names the files to remove otherwise.
- Neutral: the lock holds on one computer. Two computers that each hold a copy of the state are
  T-45's marks' concern, and a shared, locked state's
  ([eh-os#251](https://github.com/EmpoweredHouse/eh-os/issues/251)).

### Confirmation

In `packages/ehosctl`'s tests:

- `Ehosctl.ServerTest`, "the installation's lock": while the platform runs `up`, `down` or
  `adopt`, `export --hand-over` refuses and writes nothing, and the lock is gone once the command
  ends; while the lock is held, each of them refuses at once, before it asks a question, downloads a
  release or calls the platform; a lock whose process is gone is taken.
- `Ehosctl.ServerExportTest`: an export with `--hand-over` holds the lock while age writes the file,
  and lets it go after the mark; one without `--hand-over` holds none.

## Pros and cons of the options

### 1. A lock file held by `ehosctl`

- Good, because `Ehosctl.FileLock` exists and is tested: exclusive create, a tag of its own, a
  stale lock broken one breaker at a time.
- Good, because one pull request in one package does it.
- Bad, because a caller of `EhosPlatform.Server` other than `ehosctl` is not bound.

### 2. The same lock in `ehos_platform`

- Good, because every caller of `up`, `down` and `adopt` would be bound.
- Bad, because `Ehosctl.FileLock` reads `Ehosctl.Clock` and `Ehosctl.OS`, which would move to
  `ehos_platform` or be written again there, and `ehos_platform` would need a release before
  `ehosctl` could use it.
- Bad, because the export, which is `ehosctl`'s, would still have to take a lock that
  `ehos_platform` owns. Today `ehosctl` is the only caller of `up`, `down` and `adopt`, so the
  gain is for a caller that does not exist.

### 3. An OS lock (`flock`)

- Good, because the system lets the lock go when its process ends, so no lock outlives a crash.
- Bad, because the BEAM has no `flock`: it needs a NIF or a program, and macOS has no `flock(1)`.

### 4. A mark in `installation.json`

- Bad, because a read, a change and a write of the record race with another command, unless a lock
  guards them, which is option 1 again.
- Bad, because the mark would be in every copy that `export` makes, and outlives a crash as a lock
  file does.

## More information

Decided under [#1422](https://github.com/EmpoweredHouse/ehos-tools/issues/1422), found in the
review of #1418. The page `packages/ehosctl/docs/commands/server-export.md` says what a person sees.

Revisit when the state is shared and locked where it is kept
([eh-os#251](https://github.com/EmpoweredHouse/eh-os/issues/251)): that lock would replace this
one and T-45's marks.
