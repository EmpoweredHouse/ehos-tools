---
status: accepted
date: 2026-12-17
decision-makers: [Emil Wojtaszek]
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
credential, a Secret, a GitHub App registered.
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
- An install that would lose loses before it changes the cluster or registers a GitHub App.
- No run waits for another without saying so, and a run that stopped blocks the next one for no
  more than a few minutes.
- Nothing EHOS's chart or its operator reads changes: the decision is `ehosctl`'s.
- No new program, and no object the installation administrator must make by hand.
- One rule a reviewer can check: no `ehosctl` command installs the chart without the Lease.

## Considered options

1. One Lease of the installation, held by every `ehosctl` command that installs the chart, renewed
   by the run while it lives.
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
  refusal shows, through `Ehosctl.Refusal.shown/1`. Its `leaseDurationSeconds` is 120. When
  `ehos-system` does not exist, as on a first install, the run applies it first, as `apply_secret`
  applies it; a Namespace that exists is not written.
- **Where it is held.** Each command that installs the chart (`install`, `upgrade`,
  `resources add-database`, `remove-database`, `mark-gone`) takes the Lease once its question is
  answered, and holds it until the command ends:
  - before it registers a GitHub App, so a run refused at the Lease leaves no app on GitHub;
  - before its last read of the release (`Install.unmoved`, or `unmoved_after_app` where an app was
    registered), which refuses when another run installed since the command's first read;
  - through `Ehosctl.Install.install/4` and what the command does after it: `add-database`'s check
    of its Secret, `remove-database`'s delete of the Secret.

  It frees the Lease when the command ends, passed, refused, failed or raised, in an `after`
  entered as soon as the Lease is taken. `install/4` takes the Lease from its options and raises without one, so
  a command that installs without it fails its first test. A person who leaves the question open
  holds nothing, nor one who leaves open the question whether `--github-app` replaces the app the
  installation has, which is asked before the Lease too.
- **Renewed while the run lives.** Once taken, a process of its own renews the Lease every
  30 seconds, at the version it holds, with a request timeout of 10 seconds. The run and the
  renewer monitor each other rather than link: a renewer that fails does not kill the run, which is
  refused at its next step, and a run that ends stops the renewer. A run killed with the computer,
  or with Ctrl-C, blocks the next one for 2 minutes at most.
- **Asked before each step.** The platform asks a function `install/4` passes as `:held` whether the
  Lease is still held, before each step of `server/1` that changes the cluster: the pull
  credential, for the installation `local` the end of a change that stopped (eh-os D-268), on
  each run the restart of what passed its progress deadline (ehos-tools#2004), the removal of an earlier Service, the Traefik switch, the prerequisites, the
  installation's authority, the public certificates' accounts, the Secrets' write, the cluster's
  name, the console's certificate, Helm, and the restarts: before they start, before each
  PostgreSQL cluster's restart, before the governance plane's restart, and before the unmark that
  follows its rollout, so a run that lost the Lease during a long wait does not clear a mark
  another run made since. A move to a new host
  also asks before the console's Certificate for that host is applied and deleted, before the
  cluster names that host, and before the installation's CA is removed. `:held` answers yes only while the renewer runs and
  its last successful renewal is younger than 90 seconds on the run's monotonic clock. Before that 90-second deadline, no other run can take
  the 120-second Lease, as in client-go's leader election. When `:held` answers no, the run is
  refused there, saying what it did before. A caller of the platform that passes no `:held`, such
  as eh-os's tools for a local cluster, takes no Lease and is not asked.
- **Every write is a compare-and-set.** The Lease is made with `kubectl create`, which Kubernetes
  refuses when one exists. Taking an existing one, renewing it and freeing it are `kubectl replace`
  of a manifest that carries the `metadata.resourceVersion` the run holds, which Kubernetes refuses
  when another run changed it since. When a write is refused for its version, or times out, the run
  reads the Lease again: one whose `holderIdentity` is the run's own is held, at the version read.
  A renewal moves the 90-second deadline only when that read shows the `renewTime` it wrote. For
  the take and for each renewal alike, the deadline counts from the moment before the write.
- **Expiry.** An existing Lease is taken only when it is free (no holder) or expired: its
  `renewTime` plus its duration is before the taker's clock. A Lease whose `renewTime` is more than
  its duration after the taker's clock is refused as held, saying that the two computers' clocks
  differ. The decision needs the clocks within 20 seconds: the 30 seconds between the deadline and
  the expiry, less a request's 10. NTP keeps them within one.
- **Freed.** The run stops the renewer and waits for it, so no renewal is under way, and takes the
  version it last held. It then frees the Lease by `replace` at that version, with no holder. A free
  refused for its version, or one whose renewer already ended, reads the Lease: its own, it frees
  at the version read; another run's, it says the Lease was lost. A free that fails is said beside the command's outcome, never fails a
  command that passed, and leaves the Lease to expire.
- **Refusing.** A run that finds the Lease held refuses before it changes the cluster, with the
  holder and the time the Lease expires unless renewed, and says that another install of this
  installation runs: run the command again once it ended. The refusal does not suggest deleting the
  Lease, since a delete during a live run reopens the race.
- **What stays.** The history read of `:expected_mark` and the refusal of a pending release stay,
  for an `ehosctl` before this decision and for a run that lost the Lease during a long step. A
  database's Secret stays written at the version read. `remove-database` reads the Secret's version
  before its install and deletes it at that version, with a precondition in the delete's options
  (`kubectl delete --raw` with a body of `DeleteOptions`); a Secret that changed is left, and said.
  `add-database`'s check of its Secret after the install stays, now under the Lease, for a run of
  an older `ehosctl`.

### Consequences

- Good, because two installs of one installation exclude each other from before either registers an
  app or changes the cluster until the first one ends, restarts and the removal's delete included,
  from any computer.
- Good, because the loser loses at once, with nothing changed: no app registered, no Traefik
  switched, no Secret written, no mark removed.
- Good, because the rule is one sentence a test holds: `install/4` raises without the Lease.
- Good, because a run that stopped blocks the next one for 2 minutes at most.
- Good, because the chart, the operator and older releases of EHOS are untouched.
- Bad, because a run of an `ehosctl` before this decision takes no Lease, and races as before.
  Mitigation: the history read and Helm's pending refusal still refuse it, late; an `ehosctl` from
  the release that carries #1674's fix says after `add-database` when the Secret changed; the
  delete's precondition keeps an older addition's Secret from a new removal. An older removal can
  still delete the Secret of a new addition of the same name: risk accepted, since it needs two
  administrators on two releases of `ehosctl` removing and adding one database within minutes.
- Bad, because a run that loses the Lease during a long step, such as Helm's 10-minute wait on a
  computer that sleeps, does not stop that step. A run that takes the Lease meanwhile is refused
  late, as today, by the history read or Helm's pending refusal.
- Bad, because a run stopped with Ctrl-C during Helm leaves Helm running on the computer, and the
  release pending for up to 10 minutes. The next run takes the Lease after 2 minutes, then is
  refused because the release is pending.
- Bad, because `--github-app` registers the app under the Lease, in the browser, and then may ask
  whether to install with an app GitHub made for another owner: a person who leaves the page or
  that question open holds the Lease, renewed, until they answer or stop the command. Taking it
  after the registration would leave an app on GitHub for each run refused at the Lease.
- Bad, because a run killed between its write of a Secret and Helm's revision leaves that Secret
  beside the revision that ran before, as today; the next install that gives both values repairs it.
- Bad, because an install waits for no other: a second one, such as `add-database` while an
  `upgrade` runs, is refused and must be run again, where today one of the two is refused later.
- Bad, because a run that cannot reach the cluster for 90 seconds, through a tunnel that stalls,
  loses the Lease, and is refused at its next step.
- Bad, because the platform asks `:held` at a list of steps, and a step added later must be added
  to it; `.claude/review.md` names the list for reviewers.
- Bad, because the Lease shows the host name and user of the computer that holds it to anyone who
  can read Leases in `ehos-system`, who is the installation's administrator.
- Bad, because a free Lease of the installation stays in `ehos-system`. It holds no secret.
- Neutral: the installation administrator's kubeconfig must be allowed to get, create and update
  Leases in `ehos-system`, and to get Namespaces. The one `ehosctl server tunnel` writes is the
  cluster's administrator's, so a narrower one later must keep that.
- Neutral: commands that change the cluster without installing the chart take no Lease.

### Confirmation

- `EhosPlatform.InstallTest`:
  - `server/1` asks `:held` before each step named above, in order, and is refused there, with
    nothing after it run, when it answers no; it asks nothing when given no `:held`;
  - the delete of a database's Secret sends its version as a precondition.
- The Lease's own tests, against a mocked kubectl:
  - the Lease is made with `create`, after the Namespace only when `get` finds none; each manifest
    given to `replace` carries the `metadata.resourceVersion` held;
  - a take is refused while the Lease is held and not expired, refused when its `renewTime` is
    ahead of the clock by more than its duration, and succeeds on a free or expired one;
  - a refused or timed-out write followed by a read of the run's own `holderIdentity` keeps the
    Lease;
  - `:held` answers no once the last successful renewal is 90 seconds old on a monotonic clock the
    test gives, and when the renewer ended; a renewal with no answer counts only once the Lease
    shows the `renewTime` it wrote;
  - the free waits for a renewal under way and uses the version it returned; kubectl prints no
    object.
- `Ehosctl.InstallTest` and each command's tests: `install/4` raises without the Lease; `install`,
  `upgrade`, `add-database`, `remove-database` and `mark-gone` take it after the question and
  before a GitHub App's registration and the last read of the release, and free it after a passed,
  a refused, a failed and a raised run; a refusal at the Lease registers no app.
- Two runs meet against a Lease kept as the cluster keeps it, with a version each write moves, a
  `create` refused while one exists and a `replace` refused at a stale version: an `add-database`
  started while another installs, a `remove-database` started while another removes, and an
  `upgrade` with `--github-app` while another holds the Lease. The second run is refused before
  it reads its Secret, writes anything or registers an app, and the Lease is free once the first
  run ends.
- That `kubectl delete --raw` sends its `DeleteOptions` body, and Kubernetes refuses the delete at
  a stale version, is to be checked in eh-os's Cluster job against a real API server
  (EmpoweredHouse/eh-os#2658).

## Pros and cons of the options

### 1. One Lease of the installation

- Good, because it matches what is true already: two installs of one installation cannot both
  succeed.
- Good, because one lock covers every Secret, the restarts and the marks, with nothing to put back.
- Good, because the renewal keeps the expiry short, so a crash costs minutes.
- Bad, because two installs that would not have touched the same Secret, such as two additions of
  different databases, still exclude each other; one of them was refused before too.
- Bad, because a renewer and a deadline are moving parts, and two clocks judge the expiry.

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

Decided under [#1688](https://github.com/EmpoweredHouse/ehos-tools/issues/1688), where the report
of the red team's four rounds is. Leader election in Kubernetes's client-go also renews a Lease
before a deadline shorter than its duration; it judges expiry on the observer's own clock, which
needs a wait, where this decision judges `renewTime` against the taker's clock to refuse at once.
T-47 kept its lock out of `ehos_platform` because that lock is a file of `ehosctl`'s computer; this
Lease is taken by `ehosctl` too, and the platform only asks whether it is still held.
`EhosPlatform.Install.chart/2` and `server/1` without `:held` take no Lease, for eh-os's tools on a
local cluster. Revisit when an `ehosctl` command installs the chart without the Lease, or when two
installs of one installation are meant to run at once.
