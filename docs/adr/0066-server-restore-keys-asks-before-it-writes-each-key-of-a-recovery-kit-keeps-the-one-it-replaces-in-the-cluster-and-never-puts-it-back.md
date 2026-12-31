---
status: superseded by T-69
date: 2026-12-28
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1820]
---

# T-66 · `ehosctl server restore-keys` asks before it writes each key of a recovery kit, keeps the key that it replaces in the cluster, and never puts it back

Superseded by [T-69](0069-server-restore-keys-also-puts-keys-back-where-ehos-is-not-installed-and-the-key-of-second-factors-when-openbao-s-ids-differ.md).

## In short

A company that lost its server has a recovery kit, one encrypted file with the keys of the
installation. Today a person must take each key from the file and put it into the new cluster by
hand. A mistake there can destroy the last copy of the right key, and the data is then lost. With
this decision, `ehosctl server restore-keys` puts the keys back. It says what it found, and asks
before each key. It keeps each key that it replaces in the cluster. It then says whether the new key
is right, if EHOS can tell. The person still restores the data by hand, and removes the kept keys
when no old data needs them.

## Context and problem statement

[T-64](0064-the-recovery-kit-is-one-age-file-of-format-2-that-holds-the-keys-of-the-installation-and-the-cluster-records-their-hashes.md)
writes the kit, and leaves the way back to a person with `age`, `tar` and `kubectl`. Two keys have to
go back, and each has a trap:

- OpenBao reads its key when it starts. While it runs unsealed, nothing in the cluster shows that its
  Secret is wrong or gone. With the Secret gone, the file that the kubelet mounted into the pod can be
  the last copy of the right key, and the kubelet replaces it with whatever a new Secret holds.
- governance reads the key of second factors when it starts. With another key, it refuses the codes of
  every phone. If its key is right and the kit is old, a restore breaks what works.

## Decision drivers

1. No key is lost, also when the kit is the wrong one.
2. No key is in a file as plain text, on the workstation or the server, nor in an argument, a log, an
   error or `--json` (T-64).
3. A running installation is not broken to test a key.
4. A run that stops half way is finished by a second run.

## Considered options

For a key that is replaced:

1. **Kept in the cluster under a name from its hash, and never put back.**
2. **Kept, and put back when OpenBao stays sealed.**
3. **Shown to the person, who keeps it.**

For OpenBao while it is unsealed:

1. **Write the key, and restart nothing.**
2. **Restart it, to test the key.**
3. **Refuse, and leave a deleted Secret to the person.**

For the last copy, in the pod:

1. **Read on the server over SSH, with `sudo`, and kept by the server's own `kubectl`.**
2. **Read through `kubectl exec`.** OpenBao's image has no shell.
3. **A pod of ehosctl's own that mounts the host's directory.**

For a Secret of the company's own:

1. **Not written, and a command printed that writes it with no plain file.**
2. **Written as the chart's.**

## Decision outcome

Chosen: the first option of each.

`ehosctl server restore-keys FILE [--installation NAME] [--ssh-key PATH] [--json]` is on the platform
plane. It opens the kit with `age` through a named pipe, and holds the installation's lock
([T-47](0047-ehosctl-server-up-down-adopt-and-export-hand-over-hold-a-lock-of-the-installation-and-refuse-while-another-holds-it.md))
from then on, and the cluster's Lease
while it writes. It has no `--yes`: a person at a terminal answers for each key, and the default is no.

**What it writes.** `kubectl` reads each object from a named pipe. A Secret that is there gets a merge
patch with the `resourceVersion` that was read, so its labels stay and a change by another person
is refused. A missing one is made with `create`, with the labels and annotations by which Helm owns the
chart's. After the answer it reads the cluster again, and stops if what the question said has changed.

**What it keeps.** `<name>-replaced-<12 digits>`, from the SHA-256 of the fields. Two keys have two
names, the same key has one, and nothing is written over. A key that OpenBao's pod or governance runs
with, and that is not in its Secret, is kept too, before the write or the restart that would lose it.

**OpenBao.** Sealed or stopped: write, restart, report. Unsealed: write, and say that only a restart
tests the key. If the ids of the keys in the kit are not those of the deployed values, it refuses
before any change of either key, since OpenBao finds a key by its id: the keys go in first, then the
ids.

**The key of second factors.** governance says whether its key is right, and with which key it runs
(as a hash). It refuses to replace a key that is right. After the restart it asks a new pod again.

### Consequences

- Good, because a wrong kit loses no key, and a second run with the right one ends well.
- Good, because a run that stopped after it wrote is ended by the next one, which only restarts.
- Bad, because replaced keys stay in the cluster until a person removes them, and each opens old
  snapshots. The command names each, and says who removes it and when.
- Bad, because an OpenBao that was unsealed can run for weeks with a wrong key in its Secret. The
  command says that only a restart tests it.
- Bad, because the last copy is read from the kubelet's directory, a path that Kubernetes does not
  promise. If it is not there, the question says that the copy could not be read.
- Bad, because the last copy needs SSH and the state passphrase, which the rest of the command does not.
- Bad, because the last copy of the key of second factors goes through the memory of the workstation:
  governance's container has it in its environment alone.
- Neutral: no script can run the command. A restore is rare, and a wrong yes is what loses data.

### Confirmation

- `Ehosctl.ServerRestoreKeysTest`: each state of both keys, the race with another writer, the ids, the
  Secrets of the company's own, and that no output holds a key or its hash.
- `Ehosctl.ServerExportAgeTest`, with the pinned `age`: a kit goes back to the exact keys, a wrong
  passphrase changes nothing, and no path that `age` or `kubectl` is given is a file that holds a key.

## Pros and cons of the options

### Kept, and put back when OpenBao stays sealed

- Good, because the cluster ends as it was.
- Bad, because OpenBao was sealed with the old key too, and a second restart hides which key was tried.

### Restart OpenBao to test the key

- Good, because the answer is there at once.
- Bad, because a wrong kit then seals an installation that worked.

### A pod that mounts the host's directory

- Good, because it needs no SSH.
- Bad, because it asks the cluster to run a privileged pod in the namespace of EHOS, and pulls an image
  on the day of a restore.

### Write the company's own Secret as the chart's

- Good, because one command does everything.
- Bad, because another program can own that Secret and write the old key back, and ehosctl cannot see it.

## More information

Decided under [#1820](https://github.com/EmpoweredHouse/ehos-tools/issues/1820), decisions 4 to 7,
whose [red team](https://github.com/EmpoweredHouse/ehos-tools/issues/1820#issuecomment-8125906363)
read them.

Revisit when `ehosctl` can rotate OpenBao's key, or when it restores OpenBao's snapshot itself.
