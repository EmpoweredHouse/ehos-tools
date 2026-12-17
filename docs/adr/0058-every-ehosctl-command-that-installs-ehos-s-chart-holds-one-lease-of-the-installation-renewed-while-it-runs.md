---
status: proposed
date: 2026-12-17
decision-makers: []
consulted: [EmpoweredHouse/ehos-tools#1674, EmpoweredHouse/ehos-tools#1688, EmpoweredHouse/ehos-tools#1687]
---

# T-58 · Every `ehosctl` command that installs EHOS's chart holds one Lease of the installation in the cluster, renewed while it runs, and refuses while another run holds it

## In short

Three settings of EHOS keep a password in a separate object: a database outside the
installation, the mail server and the GitHub App. `ehosctl` writes the password first, then
installs EHOS with the setting. When two administrators install at the same moment, from two
computers, one install always loses. Today it loses late, after it already wrote its password and
changed the cluster. EHOS can then keep the setting of one run and the password of another.
It then cannot sign in to the database, send mail or reach GitHub. With this decision, each install
takes one lock of the installation in the cluster before it changes anything. A second install
stops at once and says when to try again.

## Context and problem statement

`ehosctl` writes three kinds of Secret beside EHOS's Helm release, each of which goes with a value
the release holds:

| Secret | Written by | Goes with, in the release |
| --- | --- | --- |
| `ehos-data/ehos-external-<name>`, a database's managing role | `resources add-database`; deleted by `resources remove-database` | the database's entry in `dataResources.external` |
| `ehos-system/ehos-smtp`, the SMTP password (eh-os D-36) | `install`, `upgrade` given a password that differs from the one held | the SMTP server and user |
| `ehos-system/ehos-github-app`, the GitHub App's client secret (eh-os D-222) | `install`, `upgrade` given an app that differs from the one held | the app's client id |

`EhosPlatform.Install.server/1` decides whether it writes each Secret by comparing what it is given
with what the Secret holds. It writes them after its last read of the release's history before the
cluster changes (`:expected_mark`), reads the history again just before Helm, and Helm has no
compare-and-set. After Helm, a run restarts the governance plane for a Secret marked
`restart-pending` and removes the mark, whether it wrote that Secret or not. So two installs that
overlap interleave their reads and writes:

- **Two writers.** Both pass the read, both write, the second write wins; the first one's Helm
  makes the revision and the second is refused.
- **A writer and a run that keeps the Secret.** B writes a new SMTP user's password; A, an
  ordinary upgrade that keeps the mail, makes its revision first; B is refused before its Helm. The
  release keeps the old user, and the Secret holds the new password. A may also restart the plane
  with B's password and remove B's mark.
- **A removal and an addition.** `remove-database` installs the chart without the entry, then
  deletes the Secret at no version. An `add-database` of the same name that starts once the
  removal's revision is deployed replaces the Secret and installs its entry, and the removal's
  delete then takes the new Secret.

Two installs of one installation never both succeed today: the second is refused by the history
read, or by Helm's refusal of a pending release. What the race decides is only how late the loser
is refused, and what it changed before: the switch from k3s's Traefik, the prerequisites, the pull
credential, a Secret.
[#1674](https://github.com/EmpoweredHouse/ehos-tools/issues/1674) found it for a database, and
[#1687](https://github.com/EmpoweredHouse/ehos-tools/pull/1687) made `add-database` say after the
install when the Secret changed. A Lease of each Secret, taken only by the runs that write it, was
weighed first: it left the run that keeps a Secret, which still reads it, restarts for it and
unmarks it, outside the lock, and the put-back it then needed could not tell whether Helm had made
a revision.

The installation's lock of [T-47](0047-ehosctl-server-up-down-adopt-and-export-hand-over-hold-a-lock-of-the-installation-and-refuse-while-another-holds-it.md)
and [T-54](0054-ehosctl-server-tunnel-and-server-import-hold-the-installation-s-lock-too.md) is a
file in `~/.ehos/`, and stays: it orders the commands of one computer that change the files there,
some of which run when no cluster answers (`server up`, `server down`). Two administrators of one
installation work from two computers, and the platform plane's commands reach the cluster through
`ehosctl server tunnel` from each.

## Decision drivers

- Each Secret above and the deployed release's value it goes with hold one run's values, whichever
  computers the runs start from.
- An install that would lose loses before it changes the cluster.
- No run waits for another without saying so, and a run that stopped blocks the next one for no
  more than a few minutes.
- Nothing EHOS's chart or its operator reads changes: the decision is `ehosctl`'s.
- No new program, and no object the installation administrator must make by hand.
- One rule, held in one place, which a reviewer can check.

## Considered options

1. One Lease of the installation, held by every command that installs the chart, renewed by the run
   while it lives.
2. A Lease of each Secret written beside the release, taken by the platform for the Secrets it
   decided to write, with the Secret put back when the run is refused before Helm.
3. A Secret of each run, which the release's value names, so the pair holds by construction and no
   lock is needed.
4. The installation's lock file of T-47.
5. A mark of the run on each Secret: an annotation with the run, the release's mark it read and a
   time, which a run that finds a recent one refuses.

## Decision outcome

Chosen option: **1, one Lease of the installation**, because two installs of one installation
exclude each other already, and the Lease makes the loser lose before it changes anything. With
every install under one lock, a Secret is never read, written, restarted for or unmarked by two
runs at once, so nothing needs to be put back.

- **The Lease.** `ehosctl-install` in `ehos-system`, `coordination.k8s.io/v1`. Its `holderIdentity`
  is a random id of the run with the computer's host name and the person's user, which only a
  refusal shows, through `Ehosctl.Refusal.shown/1`. Its `leaseDurationSeconds` is 120.
- **Where it is held.** `Ehosctl.Install.install/4`, the one function through which every command
  installs the chart (`install`, `upgrade`, `resources add-database`, `remove-database`,
  `mark-gone`), takes the Lease before it calls `EhosPlatform.Install.server/1`, and frees it when
  that returns, passed, refused, failed or raised: in an `after` entered before the take. A command
  that changes the cluster after the install under the same decision, as `remove-database` deletes
  the Secret, gives that step to `install/4` as a function to run before the free. Before the Lease
  is made, the Namespace is applied as `apply_secret` applies it, so a first install has it.
- **Renewed while the run lives.** Once taken, a process linked to the run renews the Lease every
  30 seconds, at the version it holds, with a request timeout of 10 seconds. A run that ends,
  however it ends, stops renewing: a run killed with the computer, or with Ctrl-C, blocks the next
  one for 2 minutes at most. When a renewal is refused, because another run took the expired Lease,
  the run has lost it. The platform asks before each step that changes the cluster, through a
  function `install/4` passes as `:held`, whether the Lease is still held, and the run is refused
  there, saying what it did before. A computer that sleeps through the expiry loses the Lease, and
  learns so at its next step.
- **Every write is a compare-and-set.** The Lease is made with `kubectl create`, which Kubernetes
  refuses when one exists. Taking an existing one, renewing it and freeing it are `kubectl replace`
  of a manifest that carries the `metadata.resourceVersion` the run holds, which Kubernetes refuses
  when another run changed it since. An existing Lease is taken only when it is free (no holder) or
  expired: its `renewTime` plus its duration is before the taker's clock. Expiry is judged on two
  computers' clocks; NTP keeps them within a second, and the decision needs them within 30 seconds.
- **Refusing.** A run that finds the Lease held refuses before it changes the cluster, with the
  holder and the time the Lease expires unless renewed, and says that another install of this
  installation runs: run the command again once it ended. `install` and `upgrade` that registered a
  GitHub App before the install name the app to delete, as their failures after a registration
  already do. The refusal does not suggest deleting the Lease, since a delete during a live run
  reopens the race.
- **What stays.** The history read of `:expected_mark` and the refusal of a pending release stay,
  for an `ehosctl` before this decision and for a run whose Lease expired in its sleep. A database's
  Secret stays written at the version read, and `remove-database` deletes it at the version it read
  before its install, with a precondition in the delete's options (`kubectl delete --raw` with a body
  of `DeleteOptions`), which also keeps an older `ehosctl`'s addition from a new removal. That
  `kubectl` sends the body is checked when the code is written.

### Consequences

- Good, because two installs of one installation exclude each other from before either changes the
  cluster until the first one ends, restarts and the removal's delete included, from any computer.
- Good, because the loser loses at once, with nothing changed: no Traefik switched, no Secret
  written, no app's mark removed.
- Good, because the rule is one sentence held in one function: every install of the chart holds the
  installation's Lease.
- Good, because a run that stopped blocks the next one for 2 minutes at most.
- Good, because the chart, the operator and older releases of EHOS are untouched.
- Bad, because a run of an `ehosctl` before this decision takes no Lease, and races as before.
  Mitigation: the history read and Helm's pending refusal still refuse it, late; an `ehosctl` from
  the release that carries #1674's fix says after `add-database` when the Secret changed; the
  delete's precondition keeps an older addition's Secret from a new removal.
- Bad, because a run killed between its write of a Secret and Helm's revision leaves that Secret
  beside the revision that ran before, as today; the next install that gives both values repairs it.
- Bad, because an install waits for no other: a second one, such as `add-database` while an
  `upgrade` runs, is refused and must be run again, where today one of the two is refused later.
- Bad, because a run that cannot reach the cluster for 2 minutes, through a tunnel that stalls,
  loses the Lease, and is refused at its next step.
- Bad, because a free Lease of the installation stays in `ehos-system`. It holds no secret.
- Neutral: the installation administrator's kubeconfig must be allowed to create and replace Leases
  in `ehos-system`. The one `ehosctl server tunnel` writes is the cluster's administrator's, so a
  narrower one later must keep that.
- Neutral: commands that change the cluster without installing the chart take no Lease.

### Confirmation

- `EhosPlatform.InstallTest`:
  - the Lease is made with `create`, after the Namespace on a first install; each manifest given to
    `replace` carries the `metadata.resourceVersion` held; a take is refused while the Lease is held
    and not expired, and succeeds on a free or expired one; kubectl prints no object;
  - `server/1` asks `:held` before each step that changes the cluster, and is refused, with nothing
    after it run, when it answers that the Lease is lost;
  - the delete of a database's Secret sends its version as a precondition.
- `Ehosctl.InstallTest`:
  - `install/4` takes the Lease before the platform's first call, renews it while the platform runs,
    and frees it after a passed, a refused, a failed and a raised run, and after the step given to
    run before the free;
  - a refusal at the Lease, after a GitHub App was registered, names the app to delete.
- Two runs interleave against a fake kubectl that keeps the Lease, the Secrets and the release's
  history with Kubernetes's versions, refusing a `create` of an object there and a `replace` at a
  stale version: of two `add-database` runs, of an `upgrade` that writes the SMTP password beside
  one that keeps it, and of a `remove-database` beside an `add-database` of that name, the second
  run is refused before any write, and the Secrets and the release hold the first run's values.
- A run whose renewal process sees a refused renewal is refused at its next step.

## Pros and cons of the options

### 1. One Lease of the installation

- Good, because it matches what is true already: two installs of one installation cannot both
  succeed.
- Good, because one lock covers every Secret, the restarts and the marks, with nothing to put back.
- Good, because the renewal keeps the expiry short, so a crash costs minutes.
- Bad, because two installs that would not have touched the same Secret, such as two additions of
  different databases, still exclude each other; one of them was refused before too.
- Bad, because a renewal process is a moving part, and two clocks judge the expiry.

### 2. A Lease of each Secret, with the Secret put back

- Good, because only runs that write the same Secret exclude each other.
- Bad, because a run that keeps a Secret still reads it, restarts the governance plane for it and
  removes its mark, outside the lock.
- Bad, because the put-back must know whether Helm made a revision, which `server/1` cannot tell from
  the failure it gets, and whose version `apply_secret`, which writes twice, does not return.

### 3. A Secret of each run

- Good, because the pair holds whatever the order, with no lock and no expiry.
- Bad, because the chart names the SMTP and GitHub App Secrets itself, so they would need a change
  to EHOS's chart; for a database, an `ehosctl` before it reads back only an entry whose
  `managingRoleSecret` is `ehos-external-<name>`, and drops one with a suffix at its next install.
- Bad, because each lost race leaves, by design, a Secret that holds a password and that nothing
  names, until a later command finds and removes it.

### 4. The installation's lock file

- Good, because it exists and is tested.
- Bad, because it excludes runs of one computer only.

### 5. A mark of the run on each Secret

- Good, because it needs no new object, and any revision of the release makes a mark stale without
  a clock.
- Bad, because the mark goes with the Secret: a removal's delete takes it.
- Bad, because a run that stops before its Helm leaves a mark that still matches the release, so the
  mark needs a time, and with it an expiry.
- Bad, because it changes the metadata of Secrets that EHOS reads.

## More information

Decided under [#1688](https://github.com/EmpoweredHouse/ehos-tools/issues/1688), where the red team
of the record is. Leader election in Kubernetes's client-go holds a Lease the same way, renewed
before it expires. T-47 kept its lock out of `ehos_platform` because that lock is a file of
`ehosctl`'s computer; this Lease is taken by `ehosctl` too, and the platform only asks whether it is
still held. Revisit when a command installs the chart without `Ehosctl.Install.install/4`, or when
two installs of one installation are meant to run at once.
