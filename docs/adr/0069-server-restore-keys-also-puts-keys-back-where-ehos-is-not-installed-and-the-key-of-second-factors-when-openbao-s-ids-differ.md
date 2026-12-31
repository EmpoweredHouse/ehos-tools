---
status: accepted
date: 2026-12-31
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1961]
---

# T-69 · `ehosctl server restore-keys` also puts the keys back where EHOS is not installed, and the key of second factors when the ids of OpenBao's keys differ

Supersedes [T-66](0066-server-restore-keys-asks-before-it-writes-each-key-of-a-recovery-kit-keeps-the-one-it-replaces-in-the-cluster-and-never-puts-it-back.md).

## In short

An administrator removes EHOS from a server, and the keys are removed too, but the data stays.
EHOS does not install again without its keys, and the command that puts keys back works only
where EHOS is installed. A kit whose secret store keys have other names also stops that command,
which then restores no key. With this decision, the command puts the keys back in both cases. With
no EHOS installed, it writes each key where the next install reads it, restarts nothing, and says
that the install tests the keys. When only the names differ, it still restores the key of phone
codes. Before each key it still asks, and it keeps each key that it replaces.

## Context and problem statement

T-66 decided how `ehosctl server restore-keys` puts the keys of a recovery kit
([T-64](0064-the-recovery-kit-is-one-age-file-of-format-2-that-holds-the-keys-of-the-installation-and-the-cluster-records-their-hashes.md))
back into a cluster. It left two cases out, which
[#1961](https://github.com/EmpoweredHouse/ehos-tools/issues/1961) found:

- **No deployed revision of Helm.** The command reads the names of the Secrets from the values of
  the last deployed revision (`EhosPlatform.Install.recovery_key_secrets/1`), and refuses with none.
  `helm uninstall` keeps both Secrets (`helm.sh/resource-policy: keep`), so a Secret is lost only
  when a person or a tool removed it too, as with the namespace. An uninstall that stopped
  ([#1882](https://github.com/EmpoweredHouse/ehos-tools/issues/1882)) leaves no deployed revision
  either, and usually leaves the Secrets. The chart then refuses to install over OpenBao's data with
  no key, and
  [eh-os#3047](https://github.com/EmpoweredHouse/eh-os/issues/3047) makes it refuse in the same way
  for the key of second factors. So `install` cannot come first, and the person must write each
  Secret by hand.
- **Other ids of OpenBao's keys.** T-66 refuses before it changes either key, since OpenBao finds a
  key by its id. The key of second factors has no id, and governance says itself whether its key
  is right, but the person still gets no key back until the ids are set and the command runs again.

## Decision drivers

1. No key is lost, also when the kit is the wrong one (T-66).
2. A key goes where the next step reads it: a Secret that nothing reads restores nothing.
3. No key is in a file as plain text, an argument, a log, an error or `--json` (T-64).
4. A run that stops half way is finished by a second run (T-66).

## Considered options

Where the names come from with no deployed revision:

1. **From the step that installs EHOS again.** When Helm's last revision is an uninstall, ended
   (`helm uninstall --keep-history`) or stopped, the names and ids of that revision: `ehosctl
   install` refuses to give it others and sends the person to `helm rollback`, which reads them.
   Else, with no history or after a first install that did not succeed, the chart's own names and
   the id `ehos-1`, which `ehosctl install` gives a cluster with no deployed revision.
2. **From options of the command**, names that the person gives.
3. **Refuse, as T-66 does**, and leave the Secrets to the guide's commands.

The key of second factors when the ids of OpenBao's keys differ:

1. **Offered, with its own question.** Only OpenBao's key is refused.
2. **Refused with OpenBao's, as T-66 does.**

## Decision outcome

Chosen: the first option of each. What T-66 decided stays, except where this record says
otherwise; its options and their pros and cons still hold.

`ehosctl server restore-keys FILE [--installation NAME] [--ssh-key PATH] [--json]` is on the platform
plane. It opens the kit with `age` through a named pipe, holds the installation's lock
([T-47](0047-ehosctl-server-up-down-adopt-and-export-hand-over-hold-a-lock-of-the-installation-and-refuse-while-another-holds-it.md))
from then on, and the cluster's Lease while it writes. It has no `--yes`: a person at a terminal
answers for each key, and the default is no.

**What it writes.** `kubectl` reads each object from a named pipe. A Secret that is there gets a
merge patch with the `resourceVersion` that was read, so its labels stay and a change by another
person is refused. A missing one is made with `create`, with the labels and annotations by which
Helm owns the chart's: `app.kubernetes.io/managed-by: Helm`, `meta.helm.sh/release-name: ehos` and
`meta.helm.sh/release-namespace: ehos-system`, which let the next `helm install` take it as its
own, and `helm.sh/resource-policy: keep`. After the answer it reads the cluster again, and stops if
what the question said has changed.

**What it keeps.** `<name>-replaced-<12 hexadecimal digits>`, from the SHA-256 of the fields. A key that
OpenBao's pod or governance runs with, and that is not in its Secret, is kept too, before the write
or the restart that would lose it.

**Where EHOS is installed**, as T-66: OpenBao sealed or stopped, write, restart, report; unsealed,
write, and say that only a restart tests the key. governance says whether its key is right, and
the command refuses to replace a key that is right.

**Where EHOS is not installed** (no deployed revision): the names and ids come from the first
option above, through a new function of `EhosPlatform.Install`. `recovery_key_secrets/1` stays as
it is, so `ehosctl server recovery-kit` and the check of the kit still work only where a revision
is deployed, and never record keys that nothing has tested. The command restarts nothing, since
the chart's workloads may be gone. A pod that still runs, after an uninstall that stopped, is read
as where EHOS is installed: its last copy of a key is kept first, and governance's answer counts.

Nothing can test a key before the install, so the command compares with the cluster's record of
the last kit (`ehos-recovery-kit`, which Helm does not own and an uninstall leaves). The record
holds the hashes of the keys of the last kit written, and no ids: that they agree says only that
this is the last kit. When a Secret in place holds the key that the record names and the kit holds
another, the command refuses that key, since the kit is then most likely the wrong one; a person
who knows the record is old changes the Secret by hand. A cluster whose namespace was removed has
no history and no record: the chart's names apply, and the question says that no record is there.
The Lease makes the namespace, and `ehosctl install` accepts it.

The command then names the next step: `ehosctl install` where the names are the chart's; `helm
rollback` to the uninstalled revision where they are not, as `ehosctl install` says; and first the
end of a stopped uninstall, with `--keep-history`. OpenBao and governance read the keys when they
start. Helm takes each Secret that the command made: the chart reads an existing Secret of each key
back with `lookup`, and keeps its data.

**When the ids differ** from those that EHOS reads, or reads at its next install: it refuses
OpenBao's key, and prints the command that puts it in with no plain file, and the order of the
steps: the keys first, then the ids. It still asks for the key of second factors. The exit code
stays non-zero, since OpenBao's key of the kit is not in place.

### Consequences

- Good, because after an uninstall that lost the Secrets, one command and the step that it names
  (`ehosctl install`, or `helm rollback`) bring EHOS back with its data, and the guide's long manual commands are no longer the only way.
- Good, because a kit whose ids differ still gives back the key of the phones' codes.
- Bad, because with no EHOS installed nothing tests a key before the install. The record of the
  last kit is the one check before: it stops a kit that is not the last one where a Secret is still
  there, and says nothing of ids or of a key changed after the last kit. A wrong kit with no Secret
  and no record is found only when OpenBao stays sealed or governance refuses the codes; no key is
  lost, since the command keeps what it replaces.
- Bad, because no test installs the chart over a Secret that the command made. That Helm takes it
  and keeps its data was read from the chart of eh-os, not shown on a cluster.
- Bad, because with no history ehosctl cannot know that the company had a Secret of its own. It
  writes the chart's, which is the one that `ehosctl install` reads; the company's stays as it is.
- Bad, because `ehosctl install` gives a cluster with no deployed revision the chart's id of
  OpenBao's key. A kit with another id is refused for that key, and the person installs with Helm
  and the kit's ids, as the page of the command says.
- Bad, as T-66 says: replaced keys stay until a person removes them, an unsealed OpenBao can run for
  weeks with a wrong key in its Secret, and the last copy needs SSH and a path that Kubernetes does
  not promise.
- Neutral: no script can run the command. A restore is rare, and a wrong yes is what loses data.

### Confirmation

- `Ehosctl.ServerRestoreKeysTest`: each state of both keys, the race with another writer, the ids
  with the key of second factors still offered, a cluster with no deployed revision (with no
  history, after an uninstall with other names, with a pod that still runs, with and against the
  record of the last kit), the Secrets of the company's own, and that no output holds a key or its
  hash.
- `EhosPlatform.InstallTest`: the names and ids where EHOS is not installed, from an uninstalled or
  stopped revision, and the chart's with no history or after a first install that failed.
- `Ehosctl.ServerExportAgeTest`, with the pinned `age`, as T-66.

## Pros and cons of the options

### From options of the command

- Good, because a person who knows the names needs no history.
- Bad, because a name that nothing reads at the next install restores nothing, and a typing error
  makes a Secret that no one reads.

### Refuse, as T-66 does

- Good, because the command stays smaller.
- Bad, because the person builds each Secret, its labels and Helm's annotations by hand, on the day
  that matters most.

### The key of second factors refused with OpenBao's

- Good, because one decision covers both keys.
- Bad, because the key of second factors has no id, so the refusal protects nothing, and the person
  must run the command again for it.

## More information

Decided under [#1961](https://github.com/EmpoweredHouse/ehos-tools/issues/1961), whose two
directions the user chose. A red team read this record before it was proposed for acceptance; its
report is on the issue.

Revisit when `ehosctl install` can give OpenBao the ids of a kit, or when `ehosctl` restores
OpenBao's snapshot itself.
