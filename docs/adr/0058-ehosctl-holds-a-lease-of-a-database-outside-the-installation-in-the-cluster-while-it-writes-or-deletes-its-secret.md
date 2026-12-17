---
status: proposed
date: 2026-12-17
decision-makers: []
consulted: [EmpoweredHouse/ehos-tools#1674, EmpoweredHouse/ehos-tools#1688, EmpoweredHouse/ehos-tools#1687]
---

# T-58 · `ehosctl resources add-database` and `remove-database` hold a Lease of the database in the cluster while they write or delete its Secret, and refuse while another run holds it

## In short

An installation administrator adds a database outside the installation with
`ehosctl resources add-database`. The command writes the database's password into the cluster,
then installs EHOS again with the database's settings. Two administrators can add the same
database at the same moment, from two computers. The cluster can then keep the settings of one
run and the password of the other, and EHOS cannot sign in to that database. A removal of the
database can also delete the password that a new addition just wrote. With this decision, each
run takes a lock of that database in the cluster before it writes. A second run that finds the
lock stops before it writes anything, and says when the lock expires.

## Context and problem statement

`add-database` writes the managing role's Secret `ehos-data/ehos-external-<name>`, then installs
the chart with the database's entry in `dataResources.external`. The two writes are to different
objects, and Helm has no compare-and-set on a release. `EhosPlatform.Install` reads the release's
history again just before it writes the Secret and again before Helm (`:expected_mark`), and the
Secret is written at the version the command read. Each narrows the race and none closes it. A
second run can read the Secret after the first run wrote it and pass its own read of the history
before the first run's Helm makes a revision. It then replaces the Secret at the version the
first run made, and is refused before its own Helm. The release then lists the first run's entry,
and the Secret holds the second run's password.
[#1674](https://github.com/EmpoweredHouse/ehos-tools/issues/1674) found it, and
[#1687](https://github.com/EmpoweredHouse/ehos-tools/pull/1687) made the command read the Secret
again after the install and say when it changed. A write after that read cannot repair it, since
another install can land after any read: the review of #1687 showed it.

`remove-database` installs the chart without the entry, then deletes the Secret, narrowed by its
name and the installer's label but at no version. An `add-database` of the same name can start once
the removal's revision is deployed, replace the Secret, and install its entry. The removal's delete
then takes the new Secret, and the release lists the database with no Secret.

The installation's lock of [T-47](0047-ehosctl-server-up-down-adopt-and-export-hand-over-hold-a-lock-of-the-installation-and-refuse-while-another-holds-it.md)
and [T-54](0054-ehosctl-server-tunnel-and-server-import-hold-the-installation-s-lock-too.md) is a
file in `~/.ehos/`. It excludes the commands of one computer. Two administrators of one
installation work from two computers, and the platform plane's commands reach the cluster through
`ehosctl server tunnel` from each.

## Decision drivers

- The release's entry of a database and the Secret it names hold one run's values, whichever
  computers the runs start from, and after a failed install too.
- No run waits for another without saying so, and a run that stopped leaves nothing that blocks the
  next one for good.
- Nothing EHOS's chart or its operator reads changes: the decision is `ehosctl`'s.
- No new program, and no object the installation administrator must make by hand.

## Considered options

1. A Lease of each database, `coordination.k8s.io/v1`, in `ehos-data`, taken, renewed and freed by
   compare-and-set, held by `add-database` and `remove-database`.
2. A Secret of each run, `ehos-external-<name>-<suffix>`, which the run's entry names, so the pair
   holds by construction and no lock is needed.
3. One Lease of the installation, held by every command that installs the chart.
4. The installation's lock file of T-47.
5. A mark of the run on the Secret itself: an annotation with the run, the release's mark it read
   and a time, which a run that finds a recent one refuses.

## Decision outcome

Chosen option: **1, a Lease of each database**, because it closes both races between computers
with an object made for it, survives the delete of the Secret, changes nothing that EHOS reads, and
leaves every other command as it is.

- The Lease is `ehosctl-external-<name>` in `ehos-data`. Its `holderIdentity` is a random id of
  the run with the computer's host name and the person's user, which only a refusal shows, through
  `Ehosctl.Refusal.shown/1`; its `leaseDurationSeconds` is 1800, and `acquireTime` and `renewTime`
  the time it was taken.
- A run takes it after the question and its read of the release's revision, before it reads the
  Secret. It makes the Lease with `kubectl create`, which Kubernetes refuses when one exists. A
  Lease that exists is taken only when it is free (no holder) or expired (`renewTime` plus its
  duration is before the taker's clock), with `kubectl replace` of a manifest that carries the
  `metadata.resourceVersion` read, which Kubernetes refuses when another run changed it since.
  Expiry is judged on the taker's clock against the holder's: computers whose clocks differ by less
  than a few minutes, as NTP keeps them, leave the margin of 30 minutes nearly whole.
- Right before its Secret write or its Helm, in the callback the platform runs after its last read
  of the release, the run renews the Lease, again at the version it holds. A run whose Lease
  another took over, because it ran past the expiry, is refused there and writes nothing. The Lease
  guards from the read of the Secret until Helm records its revision. From then on, the release's
  revision refuses every later run (the history read of `:expected_mark`, and the refusal of a
  pending release), so an expiry during Helm's wait or after it opens nothing.
- `remove-database` deletes the Secret while it holds the Lease, and at the version it read, with a
  precondition in the delete's options (`kubectl delete --raw` with a body of `DeleteOptions`), so
  that an `ehosctl` that takes no Lease cannot have its new Secret deleted either. That `kubectl`
  sends the body is checked when the code is written.
- The run frees the Lease when it ends, passed, refused or raised: in an `after` around everything
  from the take, with `kubectl replace` at the version it holds and no holder. The Lease object
  stays, free, for the next run, and `remove-database` deletes it once it deleted the Secret. A free
  that Kubernetes refuses, because another run took the expired Lease, or that cannot reach the
  cluster, is said beside the outcome and never fails a passed run.
- A run that finds the Lease held refuses before it writes, with the holder and the time the Lease
  expires, and `ehosctl` changed nothing. It says to run the command again after that time. A Lease
  that a stopped run left is free once it expires.

### Consequences

- Good, because two runs for one database, of either command, exclude each other from the read of
  the Secret until Helm records a revision, from any computer: the second one is refused at the
  Lease, then by the release's revision.
- Good, because every write to the Lease is a compare-and-set, so two runs never both take it, and a
  run that lost it learns so before its write.
- Good, because the chart, the operator and older releases of EHOS are untouched.
- Bad, because a run of an `ehosctl` before this decision takes no Lease, and races as before.
  Mitigation: an `ehosctl` from the release that carries #1674's fix says after the install when the
  Secret changed; earlier ones neither say it nor take the Lease. The delete's precondition keeps an
  older addition's Secret from a new removal.
- Bad, because a run that stops between its Lease and its Helm, killed or with its computer asleep,
  blocks that database for 30 minutes. Mitigation: the refusal says when the Lease expires. The
  refusal does not suggest deleting the Lease, since a delete during a live run's write reopens the
  race.
- Bad, because a free Lease of each database listed stays in `ehos-data` until `remove-database`
  deletes it. It holds no secret.
- Bad, because a run refused after its Secret write, at the read of the history before its Helm,
  leaves that Secret with no entry until the next addition replaces it. The Lease does not change
  this.
- Neutral: the installation administrator's kubeconfig must be allowed to create and replace Leases
  in `ehos-data`. The one `ehosctl server tunnel` writes is the cluster's administrator's, so a
  narrower one later must keep that.
- Neutral: runs for two different databases still exclude each other through the release's
  revision, as before; the Lease is not needed for that.

### Confirmation

- `EhosPlatform.InstallTest`: the Lease is made with `create`; each manifest given to `replace` to
  take, renew or free it carries the `metadata.resourceVersion` read; a take is refused while the
  Lease is held and not expired; the delete of a database's Secret sends its version as a
  precondition; and kubectl prints no object.
- `Ehosctl.ResourcesAddDatabaseTest`: a run that finds the Lease held refuses before it reads the
  Secret, with the holder and the expiry; a run whose renewal is refused writes no Secret and runs
  no Helm; a run frees the Lease after a passed, a failed, a refused and a raised run. Two runs
  interleave against a fake kubectl that keeps the Lease and the Secret with Kubernetes's versions,
  refusing a `create` of an object there and a `replace` at a stale version: the second run takes
  its turn while the first one is in its Secret write, and afterwards the Secret holds the first
  run's role and the release lists the first run's entry.
- `Ehosctl.ResourcesRemoveDatabaseTest`: a removal takes and frees the Lease, deletes the Secret at
  the version read, and deletes the free Lease after it.

## Pros and cons of the options

### 1. A Lease of each database

- Good, because a Lease is Kubernetes's object for this, with a holder, a duration and a renewal,
  and `kubectl` makes and replaces it as any object.
- Good, because the lock is narrow: only runs for the same database wait.
- Good, because the Lease outlives the Secret it guards, so it orders a delete as well as a write.
- Bad, because an expiry must be chosen, and two clocks judge it. The renewal before the write, and
  the release's revision after Helm, leave only a short span that the expiry must cover.

### 2. A Secret of each run

- Good, because the pair holds whatever the order, with no lock and no expiry.
- Bad, because an `ehosctl` before it reads back only an entry whose `managingRoleSecret` is
  `ehos-external-<name>`, and drops one with a suffix at its next install: the upgrade is then
  refused while a resource binding names the entry, and the database leaves the list where none
  does.
- Bad, because each lost race leaves, by design, a Secret with another name than the entry's, which
  holds a managing role's password, until a later command finds and removes it.

### 3. One Lease of the installation

- Good, because it also orders `install` and `upgrade`.
- Bad, because those write no database's Secret, are ordered already by the release's revision,
  and the lock would refuse an upgrade while any database is added.

### 4. The installation's lock file

- Good, because it exists and is tested.
- Bad, because it excludes runs of one computer only.

### 5. A mark of the run on the Secret

- Good, because it needs no new object and leaves nothing behind, and any revision of the release
  makes a mark stale without a clock.
- Bad, because the mark goes with the Secret: a removal's delete takes it, so it does not order a
  removal against an addition.
- Bad, because a run that stops before its Helm leaves a mark that still matches the release, so the
  mark needs a time, and with it the expiry and the two clocks of option 1.
- Bad, because it changes the metadata of a Secret that EHOS reads, and that the installer's label
  and annotation already mark as the installer's.

## More information

Decided under [#1688](https://github.com/EmpoweredHouse/ehos-tools/issues/1688). Its red team, one
round, is on the issue. Revisit when another command writes or deletes a database's Secret, or
when EHOS's chart takes the Secret's name from a run.
