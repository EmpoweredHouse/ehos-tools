---
status: proposed
date: 2026-12-17
decision-makers: []
consulted: [EmpoweredHouse/ehos-tools#1674, EmpoweredHouse/ehos-tools#1688, EmpoweredHouse/ehos-tools#1687]
---

# T-58 · The installer holds a Lease in the cluster of each Secret it writes beside EHOS's Helm release, from before it changes the cluster until Helm records its revision, puts the Secret back when it is refused before Helm, and `remove-database` deletes a database's Secret under that Lease at the version it read

## In short

Three settings of EHOS keep a password in a separate object: a database outside the
installation, the mail server and the GitHub App. `ehosctl` writes the password first, then
installs EHOS with the setting. Two administrators can change one setting at the same
moment, from two computers, or a run can stop after it wrote the password. The cluster then keeps
the setting of one run and the password of another. EHOS cannot sign in to the database, send
mail or reach GitHub. With this decision, each run takes a lock for each password it writes. It
puts the old password back when it stops before the install. A second run that finds the lock
stops before it changes anything.

## Context and problem statement

`ehosctl` writes three kinds of Secret beside EHOS's Helm release, each of which goes with a value
the release holds:

| Secret | Written by | Goes with, in the release |
| --- | --- | --- |
| `ehos-data/ehos-external-<name>`, a database's managing role | `resources add-database`; deleted by `resources remove-database` | the database's entry in `dataResources.external` |
| `ehos-system/ehos-smtp`, the SMTP password (eh-os D-36) | `install`, `upgrade` given a password that differs from the one held | the SMTP server and user |
| `ehos-system/ehos-github-app`, the GitHub App's client secret (eh-os D-222) | `install`, `upgrade` given an app that differs from the one held | the app's client id |

`EhosPlatform.Install.server/1` decides whether it writes each Secret by comparing what it is given
with what the Secret holds, before it changes the cluster. It writes them after its last read of
the release's history before the cluster changes (`:expected_mark`), reads the history again just
before Helm, and Helm has no compare-and-set. So a run is refused after its write whenever another
run's Helm makes a revision in between, and a run can fail between its write and its Helm. Either
leaves the Secret it wrote beside a release that holds another run's value:

- **Two writers.** Both pass the read, both write, the second write wins; the first one's Helm
  makes the revision and the second is refused.
- **A writer and a run that keeps the Secret.** B writes a new SMTP user's password; A, an
  ordinary upgrade that keeps the mail, makes its revision first; B is refused before its Helm. The
  release keeps the old user, and the Secret holds the new password.
- **A failure.** The chart's pull, the console's certificate or the image pull credential fails
  between the write and Helm.

The SMTP password and the GitHub App's secret are written with `kubectl apply`, at no version. A
database's Secret is written at the version the command read, which narrows the race between two
additions and does not close it. A database's Secret written by an addition is named by no
deployed entry until that addition's Helm lands, so a write left behind there is harmless.
[#1674](https://github.com/EmpoweredHouse/ehos-tools/issues/1674) found the race for a database,
and [#1687](https://github.com/EmpoweredHouse/ehos-tools/pull/1687) made `add-database` say after
the install when the Secret changed; a write after that read cannot repair it.

`remove-database` installs the chart without the entry, then reads the Secret and deletes it,
narrowed by its name and the installer's label but at no version. An `add-database` of the same
name can start once the removal's revision is deployed, replace the Secret and install its entry.
The removal's delete then takes the new Secret, and the release lists the database with no Secret.

The installation's lock of [T-47](0047-ehosctl-server-up-down-adopt-and-export-hand-over-hold-a-lock-of-the-installation-and-refuse-while-another-holds-it.md)
and [T-54](0054-ehosctl-server-tunnel-and-server-import-hold-the-installation-s-lock-too.md) is a
file in `~/.ehos/`, and stays: it orders the commands of one computer that change the files there,
some of which run when no cluster answers (`server up`, `server down`). Two administrators of one
installation work from two computers, and the platform plane's commands reach the cluster through
`ehosctl server tunnel` from each.

## Decision drivers

- Each Secret above and the deployed release's value it goes with hold one run's values, whichever
  computers the runs start from, whatever else installs meanwhile, and after a run that fails
  before Helm.
- No run waits for another without saying so, and a run that stopped leaves nothing that blocks the
  next one for good.
- Nothing EHOS's chart or its operator reads changes: the decision is the installer's.
- No new program, and no object the installation administrator must make by hand.
- One rule, which a reviewer can check against the list of Secrets written beside the release.

## Considered options

1. A Lease of each such Secret, `coordination.k8s.io/v1`, beside it, taken by the platform for the
   Secrets it decided to write and by `remove-database` for the one it deletes, with the Secret put
   back when the run is refused before Helm.
2. A Secret of each run, which the release's value names, so the pair holds by construction and no
   lock is needed.
3. One Lease of the installation, held by every command that installs the chart.
4. The installation's lock file of T-47.
5. A mark of the run on each Secret: an annotation with the run, the release's mark it read and a
   time, which a run that finds a recent one refuses.
6. Option 1 with the Leases taken by `ehosctl` before it calls the platform.

## Decision outcome

Chosen option: **1, a Lease of each Secret written beside the release, taken where the write is
decided, with the Secret put back on a refusal before Helm**, because it closes the races between
computers and the writes left by a refusal, survives the delete of a Secret, and changes nothing
that EHOS reads.

- **The Leases.** Each is in the namespace of its Secret: `ehosctl-external-<name>` in `ehos-data`,
  `ehosctl-smtp` and `ehosctl-github-app` in `ehos-system`. Its `holderIdentity` is a random id of
  the run with the computer's host name and the person's user, which only a refusal shows, through
  `Ehosctl.Refusal.shown/1`; its `leaseDurationSeconds` is 1800, and `acquireTime` and `renewTime`
  the time it was taken.
- **Every write is a compare-and-set.** A Lease is made with `kubectl create`, which Kubernetes
  refuses when one exists. Taking, renewing, freeing and deleting one are `kubectl replace` or a
  delete of a manifest that carries the `metadata.resourceVersion` the run holds, which Kubernetes
  refuses when another run changed it since. A Lease that exists is taken only when it is free (no
  holder) or expired: `renewTime` plus its duration is before the taker's clock. Computers whose
  clocks differ by less than a few minutes, as NTP keeps them, leave the margin of 30 minutes nearly
  whole.
- **The platform takes them.** `EhosPlatform.Install.server/1` takes the Lease of each Secret it
  decided to write, right after that decision and before it changes the cluster: before the switch
  from k3s's Traefik, the prerequisites and the installation's CA. A Secret it keeps takes no
  Lease, so an upgrade that keeps every Secret never waits. For a database, the caller names the
  Secret its callback writes (`:leases`), and the platform takes its Lease at the same point. Before
  a Lease in `ehos-system` is made, the platform applies the Namespace as `apply_secret` does, so a
  first install has it. Several Leases are taken in one fixed order; a run refused at one frees those
  it took.
- **Renewing.** Right before it writes the Secrets, after its last read of the release before the
  cluster changes, the platform renews each Lease it holds, at the version it holds. A run that lost
  one, because it ran past the expiry, is refused there and writes no Secret.
- **Putting the Secret back.** The platform reads the SMTP and GitHub App Secrets whole before it
  decides, and keeps what they held. When the run is refused or fails after it wrote one and before
  Helm makes a revision, it puts back what the Secret held, or deletes it where there was none, at
  the version it wrote, while it still holds the Lease. A Secret Helm already used is left: once
  Helm made a revision, failed or not, its objects may run with the new value, and the run says to
  run the command again with both. A database's Secret is left as it is, since no deployed entry
  names it.
- **Freeing.** The platform frees each Lease it took when `server/1` ends, passed, refused, failed
  or raised: in an `after` entered before its first take, with `kubectl replace` at the version it
  holds and no holder. From Helm's revision on, the release's revision refuses every later run (the
  history read of `:expected_mark`, and the refusal of a pending release), so an expiry during
  Helm's wait or after it opens nothing. A free that Kubernetes refuses, because another run took the
  expired Lease, or that cannot reach the cluster, is said beside the outcome and never fails a
  passed run. The Lease object stays, free, for the next run.
- **Refusing.** A run that finds a Lease held refuses before it changes the cluster, with what the
  Lease guards, the holder and the time it expires, and says to run the command again after that
  time. A refusal at renewal comes later, and says what the run did before it, as the refusal of a
  release that moved does. When `install` or `upgrade` registered a GitHub App before, the refusal
  names the app to delete, as their failures after a registration already do. A Lease that a stopped
  run left is free once it expires.
- **`remove-database`.** It takes its database's Lease itself, through the platform's functions,
  before its install, and reads the Secret's version then. After its install, it renews the Lease,
  deletes the Secret at the version it read, with a precondition in the delete's options
  (`kubectl delete --raw` with a body of `DeleteOptions`), then deletes the Lease at the version it
  holds. A Secret that changed since its read is left, and the run says so. Its advice when the
  delete fails becomes to run `remove-database` again, not a plain `kubectl delete`. That `kubectl`
  sends the body is checked when the code is written.

### Consequences

- Good, because two runs that write the same Secret exclude each other from before either changes
  the cluster until Helm records a revision, from any computer.
- Good, because a run refused or failing before Helm leaves the SMTP and GitHub App Secrets as they
  were, so a run that keeps them can land its revision in between without breaking the pair.
- Good, because every write to a Lease is a compare-and-set, so two runs never both hold it, and a
  run that lost it learns so before its write.
- Good, because the chart, the operator and older releases of EHOS are untouched, and runs that write
  none of these Secrets take no Lease.
- Bad, because a run of an `ehosctl` before this decision takes no Lease and puts nothing back, and
  races as before. Mitigation: an `ehosctl` from the release that carries #1674's fix says after
  `add-database` when the Secret changed; earlier ones neither say it nor take the Lease. The
  delete's precondition keeps an older addition's Secret from a new removal. The SMTP password and
  the GitHub App's secret stay written with `kubectl apply`: a version would not stop an older
  `ehosctl`, which applies without one, and the Lease orders the runs that take it.
- Bad, because a run killed between its write and Helm's revision, or a computer that sleeps there,
  puts nothing back, and the next run that writes both values repairs it. A run killed while it holds
  a Lease blocks that Secret's change for 30 minutes: an upgrade that writes the SMTP password, for
  example, waits for it. Mitigation: the refusal says when the Lease expires. It does not suggest
  deleting the Lease, since a delete during a live run's write reopens the race.
- Bad, because a run whose Helm failed leaves the Secret it wrote beside the revision that ran
  before; the failure says to run the command again with both values.
- Bad, because a free Lease stays in the cluster for each Secret ever written: one for the SMTP
  password, one for the GitHub App, and one for each database until `remove-database` deletes it.
  They hold no secret.
- Bad, because the platform now reads the SMTP and GitHub App Secrets' data to keep it for the put
  back, where it read only a comparison before; it stays in memory, never printed, and is written
  only through `apply_secret`'s private file.
- Neutral: the installation administrator's kubeconfig must be allowed to create, replace and
  delete Leases in `ehos-data` and `ehos-system`. The one `ehosctl server tunnel` writes is the
  cluster's administrator's, so a narrower one later must keep that.
- Neutral: runs that change only values in the release still exclude each other through the
  release's revision, as before; the Lease is not needed for that.

### Confirmation

- `EhosPlatform.InstallTest`:
  - a Lease is made with `create`, after the Namespace on a first install; each manifest given to
    `replace` or a delete carries the `metadata.resourceVersion` held; a take is refused while the
    Lease is held and not expired; kubectl prints no object;
  - a run takes the Lease only of a Secret it decided to write, before the switch from Traefik, and
    takes none when it keeps every Secret;
  - a run renews each Lease before it writes, and writes no Secret when a renewal is refused;
  - a run refused at the history read before Helm, or failing at the chart's pull, puts the SMTP
    password back as it was, and deletes it where there was none;
  - a run frees each Lease after a passed, a refused, a failed and a raised run, and after a refusal
    at its second Lease frees its first.
- Two runs interleave against a fake kubectl that keeps the Leases, the Secrets and the release's
  history with Kubernetes's versions, refusing a `create` of an object there and a write at a stale
  version:
  - two writers of the SMTP password: afterwards the Secret holds the password of the run whose
    revision the release has;
  - a writer and a run that keeps it, whose revision lands between the writer's write and its Helm:
    afterwards the Secret holds the password it held before;
  - two `add-database` runs of one name: the second is refused at the Lease, and afterwards the
    Secret holds the first run's role and the release lists its entry.
- `Ehosctl.ResourcesRemoveDatabaseTest`: a removal takes the Lease and reads the version before its
  install, renews before its delete, deletes the Secret at that version and leaves one that changed,
  and deletes the Lease after it.
- `Ehosctl.UpgradeTest` and `Ehosctl.InstallTest`: a refusal at a Lease after a GitHub App was
  registered names the app to delete.

## Pros and cons of the options

### 1. A Lease of each Secret, taken where the write is decided

- Good, because a Lease is Kubernetes's object for this, with a holder, a duration and a renewal,
  and `kubectl` makes and replaces it as any object.
- Good, because the lock is narrow: only runs that write the same Secret wait.
- Good, because the platform knows what it writes, holds every version it needs to free, and can
  refuse before the cluster changes.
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
- Bad, because runs that write none of these Secrets would wait for any run that does, and a writer
  refused before Helm puts its Secret back anyway.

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

### 6. The Leases taken by `ehosctl`

- Good, because the choice of locks stays with the command.
- Bad, because the platform decides whether a Secret is written only once it read it, so `ehosctl`
  would take the Lease whenever a password is given, and an upgrade that keeps it would wait.
- Bad, because the platform renews the Lease and the new version would have to travel back to
  `ehosctl` on every path, raises included, for the free to pass.
- Bad, because on a first install `ehos-system` does not exist before the platform makes it.

## More information

Decided under [#1688](https://github.com/EmpoweredHouse/ehos-tools/issues/1688), where the red team
of the record is. T-47 kept its lock out of `ehos_platform` because that lock is a file of
`ehosctl`'s computer; a Lease is an object of the cluster, as the Secrets are. Revisit when the
installer writes another Secret beside the release, or when EHOS's chart takes a Secret's name from
a run.
