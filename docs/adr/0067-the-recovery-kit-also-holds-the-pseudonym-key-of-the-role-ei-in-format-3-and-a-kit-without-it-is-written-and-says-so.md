---
status: proposed
date: 2026-12-28
decision-makers: []
consulted: [EmpoweredHouse/ehos_contract#808; EmpoweredHouse/ehos-tools#1820]
---

# T-67 · The recovery kit also holds the pseudonym key of the role ei where the cluster has one, in the copy's format 3, and a kit without it is written and says so; amends T-64

## In short

The recovery kit is one file from which a company restores its installation after it loses the
server. EHOS can now also give data to outside systems, with a pseudonym in place of each person.
One key makes these pseudonyms, and it is lost with the server. Without it, each outside system must
start again with new pseudonyms, for good. With this decision, the kit holds this key too. Many
installations have no such key, so the command then writes the kit and says that the key is not there.
If the key must be there and is missing, the command warns. An older version of the tool refuses the
new file and says to upgrade.

## Context and problem statement

[T-64](0064-the-recovery-kit-is-one-age-file-of-format-2-that-holds-the-keys-of-the-installation-and-the-cluster-records-their-hashes.md)
names the keys that a kit holds: OpenBao's, its previous one, and the key of second factors. It refuses
to write a kit that lacks one, and refuses to open a kit whose manifest names another.

`ehosctl install --ei` turns on EHOS's role `ei`
([ehos_contract#808](https://github.com/EmpoweredHouse/ehos_contract/issues/808)). The chart makes the
role's pseudonym key in a Secret, and EHOS takes the key of the first read and refuses every read with
another. After a lost server, the only other way on is to accept a new key, which gives every recipient
new pseudonyms and cannot be undone. So the key belongs in the kit. It differs from the others in one
way: an installation that never ran the role has none, and one that turned the role off keeps it for
the next time.

## Decision drivers

1. No kit lacks the pseudonym key in silence.
2. A missing pseudonym key does not keep a company from a kit with the keys that open its data.
3. An `ehosctl` that does not know the key says to upgrade, and not that the file is wrong.
4. An installation without the role writes the same kit as before.

## Considered options

For a kit without the key:

1. **Write the kit, say that it has none, and warn where the role runs.**
2. **Refuse, as T-64 does for the other keys.**
3. **Leave the key out of every kit, and tell the person to copy it by hand.**

For the file:

1. **Format 3 for a kit with the key, and format 2 for one without it.**
2. **Format 2 for both, with one more name.**
3. **Format 3 for every kit.**

## Decision outcome

Chosen: **write the kit, say so, and warn where the role runs**, and **format 3 for a kit with the
key alone**.

**The key.** The member `ehos-keys.d/ei-pseudonym` has the exact bytes of the field `key` of the
Secret that `ei.pseudonymKey.existingSecret` names, else of the chart's, `ehos-ei-pseudonym-key`. It is
in the kit whenever the cluster has it, also while the role is off. The rules of T-64 for the names stay:
a name that cannot be read exactly, and a later revision that did not succeed and names another
Secret, refuse the kit. So does this key, when it changed, came or went while `age` asked. The record in
the cluster has the field `ei-pseudonym-sha256`.

**Without it.** Where the role does not run and the cluster has no such Secret, the command says that the
kit holds no pseudonym key. Where the role runs, or the Secret has no key in its field, a warning
names the Secret and says not to restart the role before the key is back. `--json` has the warning too.

**The import.** `server import` opens both formats, writes no key, and names the keys that the file holds.

### Consequences

- Good, because the file also holds the one key of the role that nobody can make again. The role's other
  key, for its cursors, is not in it: with a new one, a recipient only starts a read again.
- Good, because an `ehosctl` that reads only format 2 says to upgrade.
- Good, because an installation without the role writes a kit that each `ehosctl` with kits opens.
- Bad, because a kit can now lack a key that the installation needs. The warning is the only guard, and
  a person can pass over it. Refusing would also keep OpenBao's key out of the company's hands.
- Bad, because whoever opens the file and has a list of the identifiers of people can tell who is behind each
  pseudonym. The command and its page say so.
- Bad, because the command reads what the Secret holds, and does not compare it with the key that EHOS
  took. A Secret with a key that EHOS refuses gives a kit with that key.

### Confirmation

- `Ehosctl.ServerExportAgeTest`, with the pinned `age`: the opened kit has the exact bytes of the key, and
  no file or argument has them.
- `Ehosctl.InstallationCopyTest`: the format of a kit with the key and of one without it.
- `EhosPlatform.RecoveryKeyTest`: the chart's Secret and one of the installation's own, the role on, off
  and never run, a missing key, a name that cannot be read, and a `kubectl` that fails.

## Pros and cons of the options

### Refuse a kit without the key

- Good, because no kit lacks a key.
- Bad, because an installation that never ran the role has none to give.
- Bad, because where the role runs and its key is lost, the company gets no kit at all until it accepts a new
  key.

### Tell the person to copy the key by hand

- Good, because the kit does not change.
- Bad, because it is what T-64 ended: a key that somebody forgets is missed on the day of the restore.

### Format 2 with one more name

- Good, because no format changes.
- Bad, because an `ehosctl` that knows only the first names says that the keys in the file are not the ones
  of its manifest, which reads as damage.

### Format 3 for every kit

- Good, because one format is simpler.
- Bad, because a kit with nothing new in it stops opening with an `ehosctl` that could read it.

## More information

Decided under [ehos_contract#808](https://github.com/EmpoweredHouse/ehos_contract/issues/808). No red
team has attacked this record yet.

The later commands of [#1820](https://github.com/EmpoweredHouse/ehos-tools/issues/1820), which put the
keys back in a cluster and compare the record, are to take this key as one more name. Until they do, a
person puts it back by hand, as the page of `ehosctl server recovery-kit` says.

Revisit when EHOS gives the fingerprint of the key it took to the platform plane: the command could then
refuse a key that EHOS does not take.
