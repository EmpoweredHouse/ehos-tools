---
status: proposed
date: 2026-12-17
decision-makers: []
consulted: [EmpoweredHouse/ehos-tools#1674, EmpoweredHouse/ehos-tools#1688, EmpoweredHouse/ehos-tools#1687]
---

# T-58 · `ehosctl` holds a Lease in the cluster of each Secret it writes or deletes beside EHOS's Helm release, from before its last read of the release until Helm records its revision, and refuses while another run holds it

## In short

Some settings of EHOS are in two places in the cluster: the setting in EHOS's installation, and its
password in a separate object: a database outside the installation, the mail server, the GitHub
App. `ehosctl` writes the password first, then installs EHOS with the setting.
Two administrators can change the same setting at the same moment, from two computers. The
cluster can then keep the setting of one and the password of the other. EHOS then cannot sign in to the database, send
mail or reach GitHub. With this decision, each run takes a lock in the cluster for each password
it writes. A second run that finds the lock stops before it writes anything, and says when the
lock expires.

## Context and problem statement

`ehosctl` writes three kinds of Secret beside EHOS's Helm release, each of which goes with a value
the release holds:

| Secret | Written by | Goes with, in the release |
| --- | --- | --- |
| `ehos-data/ehos-external-<name>`, a database's managing role | `resources add-database`; deleted by `resources remove-database` | the database's entry in `dataResources.external` |
| `ehos-system/ehos-smtp`, the SMTP password (eh-os D-36) | `install`, `upgrade` with an SMTP password | the SMTP server and user |
| `ehos-system/ehos-github-app`, the GitHub App's client secret (eh-os D-222) | `install`, `upgrade` that register an app | the app's client id |

`EhosPlatform.Install` reads the release's history again right before it writes these Secrets and
again before Helm (`:expected_mark`). Helm has no compare-and-set, and the Secret and the release
are two objects. Two runs can both pass the read before either one's Helm makes a revision. Both
write the Secret, the second write wins, then the first run's Helm makes its revision and the second
run is refused before its own. The release then holds the first run's value, and the Secret the
second run's. A failed install leaves the same pair. The SMTP password and the GitHub App's secret
are written with `kubectl apply`, at no version. A database's Secret is written at the version the
command read, which narrows the race and does not close it: a run that read after the first run's
write replaces it at that version.
[#1674](https://github.com/EmpoweredHouse/ehos-tools/issues/1674) found it for a database, and
[#1687](https://github.com/EmpoweredHouse/ehos-tools/pull/1687) made `add-database` read the Secret
again after the install and say when it changed. A write after that read cannot repair it, since
another install can land after any read.

`remove-database` installs the chart without the entry, then deletes the Secret, narrowed by its
name and the installer's label but at no version. An `add-database` of the same name can start once
the removal's revision is deployed, replace the Secret and install its entry. The removal's delete
then takes the new Secret, and the release lists the database with no Secret.

The installation's lock of [T-47](0047-ehosctl-server-up-down-adopt-and-export-hand-over-hold-a-lock-of-the-installation-and-refuse-while-another-holds-it.md)
and [T-54](0054-ehosctl-server-tunnel-and-server-import-hold-the-installation-s-lock-too.md) is a
file in `~/.ehos/`, and stays: it orders the commands of one computer that change the files there,
some of which run when no cluster answers (`server up`, `server down`). Two administrators of one
installation work from two computers, and the platform plane's commands reach the cluster through
`ehosctl server tunnel` from each.

## Decision drivers

- Each Secret above and the release's value it goes with hold one run's values, whichever
  computers the runs start from, and after a failed install too.
- No run waits for another without saying so, and a run that stopped leaves nothing that blocks the
  next one for good.
- Nothing EHOS's chart or its operator reads changes: the decision is `ehosctl`'s.
- No new program, and no object the installation administrator must make by hand.
- One rule, which a reviewer can check against the list of Secrets written beside the release.

## Considered options

1. A Lease of each such Secret, `coordination.k8s.io/v1`, beside it, taken, renewed and freed by
   compare-and-set, held by every command that writes or deletes the Secret.
2. A Secret of each run, which the release's value names, so the pair holds by construction and no
   lock is needed.
3. One Lease of the installation, held by every command that installs the chart.
4. The installation's lock file of T-47.
5. A mark of the run on each Secret: an annotation with the run, the release's mark it read and a
   time, which a run that finds a recent one refuses.

## Decision outcome

Chosen option: **1, a Lease of each Secret written beside the release**, because it closes the
races between computers with an object made for it, survives the delete of a Secret, changes
nothing that EHOS reads, and leaves runs that write none of these Secrets as they are.

- **The Leases.** Each is in the namespace of its Secret: `ehosctl-external-<name>` in `ehos-data`,
  `ehosctl-smtp` and `ehosctl-github-app` in `ehos-system`, beside `ehos-smtp` and `ehos-github-app`. Its `holderIdentity` is a random id of
  the run with the computer's host name and the person's user, which only a refusal shows, through
  `Ehosctl.Refusal.shown/1`; its `leaseDurationSeconds` is 1800, and `acquireTime` and `renewTime`
  the time it was taken.
- **Who takes which.** A run takes the Lease of each Secret it will write or delete, and no other:
  `install` and `upgrade` the SMTP Lease only when they write the password, and the GitHub App's only
  when they write its secret; `add-database` and `remove-database` the Lease of their database. A
  run that writes none takes none, so an upgrade that keeps every Secret never waits.
- **Taking.** After the question and its read of the release's revision, before it reads or writes
  any of these Secrets, the run makes each Lease with `kubectl create`, which Kubernetes refuses when
  one exists. A Lease that exists is taken only when it is free (no holder) or expired (`renewTime`
  plus its duration is before the taker's clock), with `kubectl replace` of a manifest that carries
  the `metadata.resourceVersion` read, which Kubernetes refuses when another run changed it since.
  Several Leases are taken in one fixed order, so two runs never wait on each other in a circle.
  Expiry is judged on the taker's clock against the holder's: computers whose clocks differ by less
  than a few minutes, as NTP keeps them, leave the margin of 30 minutes nearly whole.
- **Renewing.** Right before the Secrets are written, after the platform's last read of the release
  before the cluster changes, the run renews each Lease it holds, again at the version it holds. A
  run that lost one, because it ran past the expiry, is refused there and writes nothing. The
  Leases guard from that read until Helm records its revision. From then on, the release's revision
  refuses every later run (the history read of `:expected_mark`, and the refusal of a pending
  release), so an expiry during Helm's wait or after it opens nothing.
- **Deleting.** `remove-database` deletes the Secret while it holds the Lease, and at the version it
  read, with a precondition in the delete's options (`kubectl delete --raw` with a body of
  `DeleteOptions`), so that an `ehosctl` that takes no Lease cannot have its new Secret deleted
  either. That `kubectl` sends the body is checked when the code is written.
- **Freeing.** The run frees each Lease when it ends, passed, refused or raised: in an `after` around
  everything from the take, with `kubectl replace` at the version it holds and no holder. The Lease
  object stays, free, for the next run, and `remove-database` deletes its database's once it
  deleted the Secret. A free that Kubernetes refuses, because another run took the expired Lease, or
  that cannot reach the cluster, is said beside the outcome and never fails a passed run.
- **Refusing.** A run that finds a Lease held refuses before it writes, with what the Lease guards,
  the holder and the time it expires, and `ehosctl` changed nothing. It says to run the command again
  after that time. A Lease that a stopped run left is free once it expires.
- **Where the code is.** The Lease's create, take, renew, free and delete are kubectl calls in
  `EhosPlatform.Install`, beside the Secrets they guard, and the platform renews the Leases it is
  given (`:leases`) before it writes. Which Leases a run takes, and the refusal, are `ehosctl`'s.
  T-47 kept its lock out of `ehos_platform` because that lock is a file of `ehosctl`'s computer; a
  Lease is an object of the cluster, as the Secrets are.

### Consequences

- Good, because two runs that write the same Secret exclude each other from the platform's last
  read of the release until Helm records a revision, from any computer: the second one is refused at
  the Lease, then by the release's revision.
- Good, because every write to a Lease is a compare-and-set, so two runs never both take it, and a
  run that lost it learns so before its write.
- Good, because the chart, the operator and older releases of EHOS are untouched, and runs that write
  none of these Secrets take no Lease.
- Bad, because a run of an `ehosctl` before this decision takes no Lease, and races as before.
  Mitigation: an `ehosctl` from the release that carries #1674's fix says after `add-database` when
  the Secret changed; earlier ones neither say it nor take the Lease. The delete's precondition keeps
  an older addition's Secret from a new removal. The SMTP password and the GitHub App's secret stay
  written with `kubectl apply`: a version would not stop an older `ehosctl`, which applies without
  one, and the Lease orders the runs that take it.
- Bad, because a run that stops between its Lease and its Helm, killed or with its computer asleep,
  blocks that Secret's change for 30 minutes: an upgrade that writes the SMTP password, for example,
  waits for it. Mitigation: the refusal says when the Lease expires. It does not suggest deleting
  the Lease, since a delete during a live run's write reopens the race.
- Bad, because a free Lease stays in the cluster for each Secret ever written: one for the SMTP
  password, one for the GitHub App, and one for each database until `remove-database` deletes it.
  They hold no secret.
- Bad, because a run refused after its Secret write, at the read of the history before its Helm,
  leaves that Secret as it wrote it. For a database the Secret has no entry until the next addition
  replaces it. For the SMTP password or the GitHub App's secret, the release keeps the value of the
  run before, beside the new password, until a run writes both again; the refusal says so. The
  Lease does not change this, and it is the case today.
- Neutral: the installation administrator's kubeconfig must be allowed to create and replace Leases
  in `ehos-data` and `ehos-system`. The one `ehosctl server tunnel` writes is the cluster's
  administrator's, so a narrower one later must keep that.
- Neutral: runs that change only values in the release still exclude each other through the
  release's revision, as before; the Lease is not needed for that.

### Confirmation

- `EhosPlatform.InstallTest`: a Lease is made with `create`; each manifest given to `replace` to
  take, renew or free it carries the `metadata.resourceVersion` read; a take is refused while the
  Lease is held and not expired; the platform renews each Lease it is given before it writes a
  Secret, and writes none when a renewal is refused; the delete of a database's Secret sends its
  version as a precondition; and kubectl prints no object.
- `Ehosctl.ResourcesAddDatabaseTest`: a run that finds the Lease held refuses before it reads the
  Secret, with the holder and the expiry; a run frees the Lease after a passed, a failed, a refused
  and a raised run. Two runs interleave against a fake kubectl that keeps the Lease and the Secret
  with Kubernetes's versions, refusing a `create` of an object there and a `replace` at a stale
  version: the second run takes its turn while the first one is in its Secret write, and afterwards
  the Secret holds the first run's role and the release lists the first run's entry.
- `Ehosctl.ResourcesRemoveDatabaseTest`: a removal takes and frees the Lease, deletes the Secret at
  the version read, and deletes the free Lease after it.
- `Ehosctl.UpgradeTest` and `Ehosctl.InstallTest`: a run that writes the SMTP password or the GitHub
  App's secret takes that Lease and is refused while another holds it; a run that writes neither
  takes none.

## Pros and cons of the options

### 1. A Lease of each Secret

- Good, because a Lease is Kubernetes's object for this, with a holder, a duration and a renewal,
  and `kubectl` makes and replaces it as any object.
- Good, because the lock is narrow: only runs that write the same Secret wait.
- Good, because a Lease outlives the Secret it guards, so it orders a delete as well as a write.
- Bad, because an expiry must be chosen, and two clocks judge it. The renewal before the write, and
  the release's revision after Helm, leave only a short span that the expiry must cover.

### 2. A Secret of each run

- Good, because the pair holds whatever the order, with no lock and no expiry.
- Bad, because the chart names the SMTP and GitHub App Secrets itself, so they would need a change
  to EHOS's chart; for a database, an `ehosctl` before it reads back only an entry whose
  `managingRoleSecret` is `ehos-external-<name>`, and drops one with a suffix at its next install.
- Bad, because each lost race leaves, by design, a Secret that holds a password and that nothing
  names, until a later command finds and removes it.

### 3. One Lease of the installation

- Good, because it orders every command that installs the chart with one object.
- Bad, because the runs that write none of these Secrets are ordered already by the release's
  revision, and would then wait for any run that adds a database or writes a password.

### 4. The installation's lock file

- Good, because it exists and is tested.
- Bad, because it excludes runs of one computer only.

### 5. A mark of the run on each Secret

- Good, because it needs no new object and leaves nothing behind, and any revision of the release
  makes a mark stale without a clock.
- Bad, because the mark goes with the Secret: a removal's delete takes it, so it does not order a
  removal against an addition.
- Bad, because a run that stops before its Helm leaves a mark that still matches the release, so the
  mark needs a time, and with it the expiry and the two clocks of option 1.
- Bad, because it changes the metadata of Secrets that EHOS reads, and that the installer already
  marks.

## More information

Decided under [#1688](https://github.com/EmpoweredHouse/ehos-tools/issues/1688), where the red team
of the record is. Revisit when `ehosctl` writes another Secret beside the release, or when EHOS's
chart takes a Secret's name from a run.
