---
status: accepted
date: 2026-12-28
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1820; EmpoweredHouse/eh-os#2889]
---

# T-64 · The recovery kit is one age file, of the copy's format 2, that holds the state passphrase, OpenBao's key and the key of second factors, read from the Secrets that the running EHOS names, and the cluster records their hashes; amends T-36 and T-45

## In short

A company that owns an installation keeps a recovery kit, in case it loses the server. Today a
person makes the kit by hand, from an encrypted copy and two keys that they read from the cluster.
If they forget a key, nobody sees it until the day of the restore, and the data is then lost.
With this decision, `ehosctl server recovery-kit` writes the whole kit as one encrypted file with
one passphrase. The command refuses to write a kit that lacks a key. The cluster then records
which keys the last kit holds, so that a later command can warn when a key has changed. The file
and its passphrase open everything, so the company must protect both.

## Context and problem statement

[T-36](0036-the-company-that-owns-an-installation-keeps-openbao-s-key-and-a-copy-of-the-state-and-its-passphrase-in-its-recovery-kit.md)
gives the company that owns an installation a recovery kit, and says what it holds.
[T-45](0045-ehosctl-hands-an-installation-over-in-an-age-file-encrypted-to-the-receiver-s-ssh-key-and-a-copy-that-does-not-own-the-state-refuses-up-and-down.md)
writes a part of it, with `ehosctl server export --passphrase`, and leaves OpenBao's key out: "the
copy outside the server belongs to the recovery kit". The key of second factors came after both
records, and is lost in the same way.

So the kit is made of three things that a person makes one at a time. `ehosctl server handover`
prints a `kubectl` line for each key, whose name of the Secret is the chart's, not the one that the
installation may have of its own, and which writes the key to a plain file for the person to
remove. Nothing says whether the kit is whole, or whether it still opens the data after a key
changed. [eh-os#2889](https://github.com/EmpoweredHouse/eh-os/issues/2889) asks that a company can
restore an installation from one file and its passphrase.

## Decision drivers

1. A kit that lacks a key, or that holds a key that EHOS does not use, is never written in silence.
2. No key and no passphrase is in a file as plain text, on the workstation or the server, nor in an
   argument of a program, a log, an error or `--json`.
3. One file and one passphrase, which open without `ehosctl` too.
4. An `ehosctl` that does not know of keys does not treat a kit as a copy, whose file it says to
   remove after an import.
5. A later command can tell that a key changed since the last kit, with no key read out of the
   cluster.

## Considered options

For the file:

1. **A copy of format 2**: the archive of T-45, with each key as a member of its own.
2. **The keys in the manifest of format 1.** An older `ehosctl` would import the kit, ignore the
   keys, and say to remove the file.
3. **A second file for the keys**, beside the copy.

For where the keys are read:

1. **The Secrets that the values of the last deployed Helm revision name.**
2. **The chart's names, and an option for others.**
3. **The Secrets that the running pods mount.**

For the record of the last kit:

1. **A Secret in `ehos-system` with the SHA-256 of each key and the date.**
2. **A file in `~/.ehos/<name>/`.**
3. **No record.**

## Decision outcome

Chosen: **a copy of format 2**, **the Secrets that the deployed values name**, and **a Secret with
the hashes**.

`ehosctl server recovery-kit --installation NAME [--output PATH] [--force] [--json]` is on the
platform plane, since it reads the cluster through the tunnel's kubeconfig. It checks that the state
passphrase opens the state, reads the keys, packs the archive in memory, gives it to `age -p` through
a named pipe, puts the file in place, and only then writes the record. Before the file takes its
name, it reads the keys again: when one changed while `age` asked, or cannot be read, it writes no
file. It holds the installation's lock ([T-47](0047-ehosctl-server-up-down-adopt-and-export-hand-over-hold-a-lock-of-the-installation-and-refuse-while-another-holds-it.md)).

**The file.** `ehos-export.json` has `"format": 2` and `keys`, a list with the `name` and the `id` of
each key, never its bytes. The keys are the members `ehos-keys.d/openbao-current`,
`ehos-keys.d/openbao-previous` (while OpenBao's Secret has a previous key) and
`ehos-keys.d/second-factor`, each with the exact bytes of the Secret's field. No installation has a
name with a `.`, so the directory is no installation's. A kit without the first or the last of them is
refused when it is packed and when it is opened. `server export` goes on writing format 1.

**The keys.** The names of the Secrets and the ids of OpenBao's keys come from the values of the last
deployed revision, with the chart's defaults. The command refuses when a Secret or a field is
missing, when a name cannot be read, and when a later revision, one that failed or has not ended,
names other keys: either can then be the one in use.

**The record.** The Secret `ehos-recovery-kit` in `ehos-system` has `written-at` and, for each key,
`<name>-sha256`. Each kit replaces it whole, but the record of a later kit stays, and so does one
that changes at the same time. When it cannot be written, the command succeeds
with a warning: the file is good, and a person who throws it away loses more than the record.

**The import.** `server import` opens both formats. Of a kit, it writes the installation's files and
keeps the state passphrase as for a copy, writes no key, and says to keep the file.

This amends T-36: the company's backups of the two keys are in the one file. It amends T-45: an
`ehosctl` file can hold OpenBao's key, and the kit is no longer an `export --passphrase`. Both
records stay in force for the rest.

### Consequences

- Good, because a kit is whole when it is written, whichever Secrets the installation uses.
- Good, because an older `ehosctl` refuses a kit and says to upgrade. 0.75.0 does so already.
- Good, because `age -d` and `tar` open the kit without `ehosctl`.
- Bad, because one file and one passphrase now open everything: the server, and with a copy of the
  data, the secret values too. T-36 kept OpenBao's key apart from its snapshots, and that stays: the
  kit says to keep the backups in another place. Accepted with the plan.
- Bad, because the kit needs an EHOS that has the key of second factors, 0.48.0 or later. An older
  one is refused, with what to do.
- Bad, because the command reads what the Secret holds, and cannot see that a running OpenBao
  started with another key. The page of the command says so.
- Bad, because the hashes are readable to whoever reads Secrets in `ehos-system`. Each key is 32
  random bytes, so its hash does not help to find it, and that person can read the keys themselves.
- Neutral: with a passphrase that the person leaves empty, `age` makes one and prints it on the
  terminal. Under `--json` it goes to standard error. The command refuses when that stream is not a
  terminal, so the passphrase does not go to a file or a log.
- Neutral: a previous key of OpenBao that EHOS has no id for can mean that the current key has the
  wrong id. The kit holds both keys, and the command warns, since a key left from an ended rotation
  looks the same.

### Confirmation

- `Ehosctl.ServerExportAgeTest`, with the pinned `age`: a kit opens to the exact bytes of the
  cluster's keys, no path that `age` or `kubectl` is given is a regular file that holds one, a wrong
  passphrase ends the import, and the import writes no key.
- `Ehosctl.InstallationCopyTest`: the two formats, and a kit whose keys are not those of its
  manifest.
- `EhosPlatform.RecoveryKeyTest`: the chart's Secrets, the installation's own, a rotation, each
  missing key, and the record's fields.

## Pros and cons of the options

### The keys in the manifest of format 1

- Good, because no format changes.
- Bad, because `ehosctl` 0.75.0 would import the kit and print the `rm` of the only copy of the keys.

### A second file for the keys

- Good, because the copy stays what T-45 made it.
- Bad, because one of two files is lost or old, which is what the kit has to end.

### The chart's names, and an option for others

- Good, because it reads one thing less from the cluster.
- Bad, because the person has to know that the option is needed, and a chart's Secret that stayed
  behind gives a kit with a key that opens nothing.

### The Secrets that the running pods mount

- Good, because it is nearest to what runs.
- Bad, because it reads the shape of the chart's pods, which eh-os may change, and OpenBao's ids are
  in its configuration alone.

### A file in `~/.ehos/<name>/` as the record

- Good, because it needs no write to the cluster.
- Bad, because another installation administrator's computer does not have it, so their commands
  could not warn.

## More information

Decided under [#1820](https://github.com/EmpoweredHouse/ehos-tools/issues/1820), whose
[red team](https://github.com/EmpoweredHouse/ehos-tools/issues/1820#issuecomment-8125906363)
covers these decisions. The command that puts the keys back in a cluster, and the warning that
compares the record, are later pull requests of that issue.

Revisit when OpenBao's key can be rotated by `ehosctl`, or when the state is shared and locked
([eh-os#251](https://github.com/EmpoweredHouse/eh-os/issues/251)).
