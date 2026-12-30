---
status: proposed
date: 2026-12-28
decision-makers: []
consulted: [EmpoweredHouse/ehos_contract#808; EmpoweredHouse/ehos-tools#1820; EmpoweredHouse/ehos-tools#1860]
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

1. **Write the kit, say that it has none, and warn where the key must be there.**
2. **Refuse, as T-64 does for the other keys.**
3. **Leave the key out of every kit, and tell the person to copy it by hand.**

For the file:

1. **Format 3 for a kit with the key, and format 2 for one without it.**
2. **Format 2 for both, with one more name.**
3. **Format 3 for every kit.**

For `--force`, where a file has the name of the new kit:

1. **Keep that file under another name.**
2. **Refuse where the new kit lacks the pseudonym key, and else write over the file.**
3. **Write over the file, as `server export --force` does.**

## Decision outcome

Chosen: **write the kit, say so, and warn where the key must be there**, **format 3 for a kit with the
key alone**, and **keep the file that is there under another name**.

**The key.** The member `ehos-keys.d/ei-pseudonym` has the exact bytes of the field `key` of the Secret
that `ei.pseudonymKey.existingSecret` names, else of the chart's, `ehos-ei-pseudonym-key`. It is in the
kit whenever the cluster has it, also while the role is off. A value counts as the key only if EHOS
takes it: at least 32 bytes, without the white space around them. Else a kit could name the key and
have none. `ehosctl` also has a limit of its own, 4096 bytes. Any other value is a missing key. The
rules of T-64 for the names stay: a name that cannot be read exactly, and a later revision that did not
succeed and names another Secret, refuse the kit. So does this key, when it changed, came or went while
`age` asked. The record in the cluster has the field `ei-pseudonym-sha256`.

**Without it.** Where the role does not run, the release names no Secret for the key, the chart's
Secret is not there, and the record in the cluster names no such key in the last kit, the command says
that the kit holds no pseudonym key. An EHOS from before the role ignores the setting that turns it on.
So where the values have nothing for the key, the Deployment of the role tells if it runs. Everywhere
else, a missing key is a warning, which `--json` has too. It names the Secret, and says to put the key
back, unless a person removed it on purpose: before an `install` or an `upgrade` where the role runs,
and before the role runs again where it is off. Without the key, the chart makes another one in its own
Secret, and the role does not start where the release names a Secret.

**The earlier kit.** The command gives no time after which a person can remove it: it can hold the only
key that opens an older snapshot of OpenBao or an older copy of the governance database. It can also hold
the only pseudonym key that the running EHOS takes, where the Secret in the cluster was replaced. So the
warnings of `status`, `install`, `upgrade`, `up`, `allow` and `admin remove` do not give such a time
either. On a new server, the command says to keep the role off until the pseudonym key that EHOS took last
is back: a recipient reads when it chooses, and not when the person is ready. The chart makes another key
there. EHOS refuses that key where the database holds the fingerprint of the first. A database from before
the first read holds none, so EHOS takes the new key with no refusal, and each recipient gets new
pseudonyms. The same database takes a key that a person replaced after a leak, so the command does not say
to put back whichever key an earlier kit holds.

**The file that is there.** The command cannot see what an encrypted file holds, and it can be the one kit
with a key. So `--force` gives it the name `<file>.before-<unix time>`, as `server import --force` keeps an
installation, and prints that name, which `--json` has as `kept`. The command looks for the file after
`age` asked, so one that came meanwhile is kept too.

**The comparison.** `server status`, `install` and `upgrade` compare this key with the last kit as they do
the others, through the kubeconfig and on the server. A missing key of the others ends the comparison, and
a missing pseudonym key does not: the others are compared, and the warning above says that it must be there.

**The import.** `server import` opens both formats, writes no key, and says which keys the file holds, and
that it holds no pseudonym key where it has none.

**The way back.** `server restore-keys`
([T-66](0066-server-restore-keys-asks-before-it-writes-each-key-of-a-recovery-kit-keeps-the-one-it-replaces-in-the-cluster-and-never-puts-it-back.md))
writes OpenBao's key and the key of second factors, and never this one. It asks OpenBao and governance
whether a key is right, and nothing on the platform plane tells which pseudonym key EHOS took last. A wrong
one can go in with no refusal, as above. So the command compares this key with the Secret that the role
reads, and says when the Secret does not hold it. The exit code is then not 0, as for each key of the kit
that is not in place. A person puts the key back by hand. Where the role runs and its Secret has no key, its
pods can hold the last copy, and the command says to copy that one first.

### Consequences

- Good, because the file also holds the one key of the role that nobody can make again. The role's other
  key, for its cursors, is not in it: with a new one, a recipient only starts a read again.
- Good, because an `ehosctl` that reads only format 2, as 0.77.0 does, says to upgrade.
- Good, because an installation without the role writes a kit that each `ehosctl` with kits opens.
- Bad, because a kit can now lack a key that the installation needs. The warning is the only guard, and
  a person can pass over it. Refusing would also keep OpenBao's key out of the company's hands.
- Bad, because whoever opens the file and has a list of the identifiers of people can tell who is behind each
  pseudonym. The command and its page say so.
- Bad, because the command reads what the Secret holds, and does not compare it with the key that EHOS
  took. A Secret with a key that EHOS refuses gives a kit with that key. In the same cluster, the comparison
  warns of it before that kit is written. On a new server, which has no record, two things guard against
  it: the words on the earlier kit, and `restore-keys`, if a person runs it with that kit. `--json` does not
  have these words: the page says them.
- Bad, because an installation that lost the chart's Secret with the role off looks like one that never
  ran the role, unless the last kit holds the key. The record then says so, and the command warns. It
  warns once: the next record says what the new kit holds, as T-64 has it, so a kit after that one has only
  the words on the earlier kit.
- Bad, because `ehosctl` 0.77.0 went out with recovery kits and without this record, as does each release
  until the first one with it. Each kit that they write lacks the key in silence, and their `--force`
  writes such a kit over one that has the key. The
  changelog and the page of the command say to upgrade `ehosctl` on each computer that writes or opens a
  kit. A later `ehosctl` warns that such a kit does not hold the key.
- Bad, because a person who gives `--force` each time gathers files. Each is encrypted, and each can hold
  a key that an older backup needs.
- Neutral: the key alone does not keep the pseudonyms. EHOS also makes them from the id of the recipient,
  which is in the governance database. After a restore with no copy of it, each recipient is added again and
  gets new pseudonyms with any key.

### Confirmation

- `Ehosctl.ServerExportAgeTest`, with the pinned `age`: the opened kit has the exact bytes of the key, and
  no file or argument has them. A kit of format 2 that `ehosctl` 0.77.0 wrote opens too.
- `Ehosctl.InstallationCopyTest`: the format of a kit with the key and of one without it, and a format for
  each key that a kit can hold.
- `EhosPlatform.RecoveryKeyTest`: the chart's Secret and one of the installation's own, the role on and
  off, a missing key, one that the last kit holds, a name that cannot be read, and a `kubectl` that fails.
- `EhosPlatform.RecoveryCheckTest`: the same answer through the kubeconfig and from the script on the server,
  for a key that is new, changed or gone, and for one that must be there and is missing.
- `Ehosctl.ServerRecoveryKitTest`: with `--force`, the file that is there stays under another name, also
  one that came while `age` asked.
- `Ehosctl.ServerRestoreKeysTest`: a pseudonym key that its Secret holds, and one that it does not hold,
  which is named and not written.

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

### Refuse only where the new kit lacks the key

- Good, because no other file stays beside the kit.
- Bad, because it guards one kit alone: the record of a kit without the key no longer names the key.
- Bad, because it does not guard a new server, whose cluster has no record, nor a cluster where the chart
  made another key. That kit lacks nothing, and goes over the one file with the key that EHOS takes.

### Write over the file

- Good, because it is what `--force` means for `server export`, whose file is a copy of this computer.
- Bad, because the only copy of a key can go, and the command cannot say so.

## More information

Decided under [ehos_contract#808](https://github.com/EmpoweredHouse/ehos_contract/issues/808). No red
team has attacked this record yet.

Revisit when EHOS gives the fingerprint of the key it took to the platform plane. `recovery-kit` could then
refuse a key that EHOS does not take, and `restore-keys` could write the right one.
