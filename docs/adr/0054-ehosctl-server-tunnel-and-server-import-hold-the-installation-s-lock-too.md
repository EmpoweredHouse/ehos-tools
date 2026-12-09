---
status: accepted
date: 2026-12-09
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1439, EmpoweredHouse/ehos-tools#1440, EmpoweredHouse/ehos-tools#1541]
---

# T-54 · `ehosctl server tunnel` and every `ehosctl server import` hold the installation's lock too, and refuse while another holds it; amends T-47

## Context and problem statement

[T-47](0047-ehosctl-server-up-down-adopt-and-export-hand-over-hold-a-lock-of-the-installation-and-refuse-while-another-holds-it.md)
gives each installation a lock, `~/.ehos/<name>.lock`, which `up`, `down`, `adopt` and
`export --hand-over` hold, so that a hand-over never gives away a state that a command of this
computer changes after it. [T-48](0048-ehosctl-server-allow-keeps-the-addresses-ssh-admits-as-named-entries-beside-the-state-and-only-the-owner-of-the-state-changes-them.md)
added `allow` and `admin remove`. Two more commands read the installation's folder and then write
it, and held no lock:

- `ehosctl server tunnel` reads `installation.json`, changes the administrator it records, and
  writes the file back whole (`EhosPlatform.Server`'s `act_as/2`). It also refreshes the state
  with `tofu apply -refresh-only`, and writes the server's address and the kubeconfig. If
  `export --hand-over` marks the folder between the read and the write, the tunnel writes over the
  mark, and a later `up` here runs on a state that was handed over
  ([#1439](https://github.com/EmpoweredHouse/ehos-tools/issues/1439)).
- `ehosctl server import --force` moves `~/.ehos/<name>` aside and renames the imported copy into
  its place. During an `up`, the folder moves out from under OpenTofu
  ([#1440](https://github.com/EmpoweredHouse/ehos-tools/issues/1440)). During a hand-over, the
  hand-over sends the old state but marks the new copy, and the old copy, kept aside, still says
  that it owns the state ([#1541](https://github.com/EmpoweredHouse/ehos-tools/issues/1541)).
  An `import` without `--force` checks that the name is free, then writes the folder and the
  keychain: an `adopt` or an `up` of the same name can start in between.

## Decision drivers

- No command of this computer writes `installation.json`, its mark or the state, or moves the
  folder, while another one reads and then writes them.
- One rule for those commands, which a reviewer can check by the list of commands that take the
  lock.
- What T-47 already rejected stays rejected: no lock in `ehos_platform`, no native code.

## Considered options

1. The installation's lock (T-47) for `tunnel` and for every `import`.
2. A lock of `installation.json` alone, which a command waits for, as `config.json`'s.
3. The installation's lock for `import --force` alone, and option 1 or 2 for `tunnel`.

## Decision outcome

Chosen option: **1, the installation's lock for `tunnel` and every `import`**, because it closes the
three races with the rule T-47 already has, in one package, and also covers the state and the files
that `tunnel` writes beside `installation.json`.

- `ehosctl server tunnel` holds the lock for its whole run, once its installation is settled, as
  `up` does. `tunnel --close` holds none: it asks the tunnel's SSH process to stop and removes the
  tunnel's record, and writes neither `installation.json` nor the state. A close while a tunnel
  opens can leave the record of a closed tunnel, and that `tunnel` says the tunnel is open: the
  next `tunnel` replaces the record.
- `ehosctl server import` holds the lock of the name in the file, with or without `--force`, from
  right after `age` opens the file to after the copy and its passphrase are in place. The name is
  known only once the file is open, and `age` may ask for a passphrase at the terminal: that wait is
  never under the lock.
- Both refuse at once while another command holds the lock, as T-47's commands do, and the others
  refuse while they hold it.
- `ehosctl server status` also refreshes the state with `tofu apply -refresh-only`, and takes no
  lock. It stays so here: a lock would refuse it while `up` runs, which is when a person checks the
  server. It is a follow-up, where a refresh that writes no state is an option.

### Consequences

- Good, because a hand-over, an import and a tunnel of one installation now exclude each other and
  every command of T-47 and T-48, while each holds the lock: the mark is never written over, the folder
  never moves under a command that holds the lock, and a hand-over marks the copy it exported.
- Good, because the rule is one sentence: a command that reads and then writes `installation.json`
  or the state, or moves the folder, holds the lock, `status` excepted.
- Bad, because other commands still write in the folder without the lock, and `import --force` can
  move it under them: `status` the state; `ehosctl install` and `upgrade` the record of what they
  installed; `tunnel --close` the tunnel's record; `status`, `admin`, `doctor` and `export`
  without `--hand-over` the kept release, `release/` and `release.next/`, which `up` plans from;
  and the last four OpenTofu's working directory, `tofu/`, which `tofu init` makes again. Mitigation:
  none writes `installation.json`; a follow-up weighs the others.
- Bad, because `tunnel` refuses while an `up` of the same installation runs. Before, OpenTofu's own
  lock refused it while `up` planned or applied, but not while `up` downloaded a release, asked a
  question or waited after the apply. Mitigation: the refusal says to run the command again when the
  other has finished.
- Bad, because an `import` without `--force` that meets a running `up` of the same name gets the
  lock's refusal, not "this computer has the installation already". Both refuse, and import nothing.
- Neutral: as T-47 says, the lock binds only `ehosctl`, on one computer.

### Confirmation

In `packages/ehosctl`'s tests:

- `Ehosctl.ServerTest`, "the installation's lock": while the lock is held, `tunnel` refuses at
  once, calls no platform and leaves `installation.json` as it was; while `tunnel` runs,
  `export --hand-over` refuses; `tunnel --close` holds no lock.
- `Ehosctl.ServerExportTest`, the import's tests: while the lock is held, `import` and
  `import --force` refuse at once and move nothing; while `import` writes the copy,
  `export --hand-over` and `up` refuse; the lock is gone once it ends.

## Pros and cons of the options

### 1. The installation's lock for `tunnel` and every `import`

- Good, because it reuses T-47's lock, its stale-lock rules and its refusal.
- Good, because it covers everything `tunnel` writes: `installation.json`, the state, the address,
  the kubeconfig.
- Bad, because `tunnel` refuses during the parts of an `up` that OpenTofu did not lock.

### 2. A lock of `installation.json` alone

- Good, because `tunnel` would wait milliseconds for a write, and never refuse during an `up`.
- Bad, because the writes of `installation.json` are `EhosPlatform.Server`'s, so the lock would
  move to `ehos_platform` or be handed to it, which T-47 rejected as its option 2.
- Bad, because it covers neither the state that `tunnel` refreshes nor the folder that
  `import --force` moves.

### 3. The lock for `import --force` alone

- Good, because it is the least that #1440 and #1541 ask.
- Bad, because an `import` without `--force` keeps its window between the check of the name and
  the write, and a flag would decide whether a command takes a lock.

## More information

Decided under [#1439](https://github.com/EmpoweredHouse/ehos-tools/issues/1439),
[#1440](https://github.com/EmpoweredHouse/ehos-tools/issues/1440) and
[#1541](https://github.com/EmpoweredHouse/ehos-tools/issues/1541), found in the reviews of #1438 and
#1522; the class of race is
[#1556](https://github.com/EmpoweredHouse/ehos-tools/issues/1556).

Revisit with T-47: when the state is shared and locked where it is kept
([eh-os#251](https://github.com/EmpoweredHouse/eh-os/issues/251)).
