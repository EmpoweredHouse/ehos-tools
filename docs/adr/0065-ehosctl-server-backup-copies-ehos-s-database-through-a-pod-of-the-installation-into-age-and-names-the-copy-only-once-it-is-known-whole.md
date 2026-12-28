---
status: accepted
date: 2026-12-26
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1795]
---

# T-65 · `ehosctl server backup` copies EHOS's database through a pod of the installation into `age`, and gives the copy its name only once it is known whole

## In short

An operator who upgrades EHOS cannot go back when the upgrade goes wrong, because nobody made a
copy of EHOS's database. A copy made by hand lies on the disk as plain text, and nobody knows
whether all of it arrived. With this decision, one command writes an encrypted copy to the
operator's computer. The command compares the copy with what the database sent, and removes a copy
that is not whole. Standard tools can open the copy, also without `ehosctl`. If the operator's
computer stops in the middle, the work in the cluster ends by itself in about 2 minutes. The
operator can then upgrade with a copy that they know is good.

## Context and problem statement

EHOS keeps its records in the CloudNativePG cluster `ehos-governance-db`, which EHOS's chart makes
in `ehos-system`. An upgrade can migrate that database, and an older EHOS does not read a migrated
one. The operator reaches the cluster through the tunnel `ehosctl server tunnel` opens, with
`kubectl`.

Five questions decide what a copy is worth when it is needed: which `pg_dump` makes it, where the
content travels, how a cut stream is told from a whole one, what is left when `ehosctl` is killed,
and what the operator needs later to open it.

## Decision drivers

- A copy that is not whole must never look finished: `age` and `kubectl exec` both end with 0 on
  a stream that was cut.
- The content of the database is never on a disk in plain text, and never in a log of the cluster.
- `age` and `pg_restore` alone open the copy, also when `ehosctl` or EHOS is gone.
- A backup that stops, however it stops, does not block the upgrade it was made for.
- Installed versions of EHOS can be copied, with no change to EHOS.

## Considered options

1. **The image of the pod:** 1.1 the image the database runs, read from its primary; 1.2 an image
   `ehosctl` pins; 1.3 EHOS's own image, with `pg_dump` added.
2. **What describes the copy:** 2.1 a JSON file beside it; 2.2 a header in the stream; 2.3 the
   file's name alone.
3. **How it is known whole:** 3.1 a SHA-256 the pod makes, compared with the finished copy opened
   again; 3.2 `pg_restore` of the finished copy in the pod; 3.3 both.
4. **What ends the pod when `ehosctl` is gone:** 4.1 a sign of life the pod waits for; 4.2 a
   clean-up in `install` and `upgrade`, with a limit of 4 hours; 4.3 the limit alone.

## Decision outcome

Chosen: **1.1, 2.1, 3.1 and 4.1.**

**The pod.** A Job in `ehos-system` runs the image of the database's primary, behind a network
policy that is made first and admits DNS and the database alone. Its container only waits;
`pg_dump` runs through `kubectl exec`, so its output reaches `ehosctl` and no log. It takes the
address and the password of the database from its environment, never from its arguments, which
each user of the server can read. The pod's labels are
those the database's policy admits and its own, never `app.kubernetes.io/name`, by which
EHOS's Service and other policies select.

**The stream.** `kubectl` writes into `age` on the operator's computer. `ehosctl` keeps the status
and the errors of each program apart, and hashes the bytes on the way. The pod prints the SHA-256
of what it sent. The two sums must agree.

**The copy** is `~/.ehos/<name>/backups/ehos-<name>-<version>-<time>.age`, in PostgreSQL's custom
format, encrypted by `age`. Without `--to`, the state passphrase opens it, and it must open the
installation's state before anything is made. `ehosctl` then opens the finished copy again and
compares its sum. With `--to`, the SSH keys given open it; `ehosctl` has no private key, so it
says that it did not read the copy back. Until the checks pass, the file ends in `.part`.

**The JSON file** beside it holds the installation, the time, the version and image of EHOS, the
last migration, the image of PostgreSQL, the SHA-256 of the copy and of the dump in it, and what
opens it. The version is `null`, and `unknown` in the name, when the image that runs is not the one
Helm recorded.

**The Lease.** The command holds the installation's Lease of
[T-58](0058-every-ehosctl-command-that-installs-ehos-s-chart-holds-one-lease-of-the-installation-renewed-while-it-runs.md),
though it installs nothing: an install would change the database under the dump. T-58 stands as it
is; the messages of the Lease now say "another ehosctl command". The last migration and the image
of EHOS are read before and after the dump, and a change fails the command. A Lease that was lost
after the pod was made, with neither changed, gives a warning, and the copy stays, if the dump
ended before `ehosctl` knew of the loss. `ehosctl` asks the cluster for it, since its own clock stops while the
computer sleeps.

**The end.** `ehosctl` gives the pod a sign of life every 30 seconds, and the pod ends after 2
minutes without one. Before each sign it asks the cluster whether this run still holds the Lease,
and gives none without it: the locks of its dump would block the upgrade that took the Lease. A run
that could not renew its Lease for 90 seconds gives no more signs, ends the dump and removes the pod,
before another run can take the Lease at 120 seconds. With no connection to the cluster, it cannot
remove the pod, which ends 2 minutes after its last sign: a dump can then run beside the run that
took the Lease, for less than 2 minutes. The session of `pg_dump` has PostgreSQL look every 10 seconds whether its
client is there (`client_connection_check_interval`): without it, a dump that waits for a lock kept
its own locks after its pod had ended.

A stop that `ehosctl` can see, SIGTERM or the end of the process that started it, ends the dump at
once. This extends to `server backup` what `ehosctl db` does by
[T-62](0062-ehosctl-db-cleans-up-on-a-stop-in-the-vm-which-handles-sigterm-and-watches-its-parent.md).
`ehosctl` then removes the pod and frees the Lease, leaves no copy, and exits with 143. Without it,
`kill $!` would end only the launcher, and the dump would keep the upgrade waiting to its end. A stop
that comes once the copy has its name changes nothing.

Each run's Job, network policy and `.part` file have a name of their own, so a run never uses
another's. Each backup first removes the `.part` files, and what an earlier backup left in the
cluster, which it lists by label. For both, it lists the names, asks the cluster whether this run
still holds a Lease that has not expired, and deletes the listed names alone. A run that lost the
Lease by then fails, with no pod made.

**A database that EHOS's chart did not make** is refused, by the Secret that the Deployment
`ehos-governance` reads its address from.

### Consequences

- Good, because an operator has a copy that they know is whole before they upgrade.
- Good, because the copy opens with tools that do not depend on EHOS or `ehosctl`.
- Good, because an old `ehosctl` copies a newer PostgreSQL, with no pin to raise.
- Bad, because an install and a backup of one installation exclude each other, however long the
  dump takes.
- Bad, because the copy is as safe as the state passphrase: whoever has both reads the database.
- Bad, because a run that lost its Lease while `kubectl create` ran can make its Job after the next
  backup looked for it and removed its network policy. That pod runs without the policy until its
  run removes it, or for 2 minutes. The two requests are normally
  milliseconds apart, so this needs a computer that sleeps, or a connection that stalls, between them.
- Bad, because a computer that sleeps for more than 2 minutes during a backup loses it, and the
  operator runs the command again.
- Bad, because a stop outside the dump waits for the step that runs: up to 10 seconds while the pod
  gets ready, and as long as the keychain, mise, OpenTofu, Helm or a delete in the cluster takes. A
  process manager that kills `ehosctl` before that leaves the pod and the Lease to their 2 minutes.
- Bad, because `server import --force` of the same name can move the installation's folder while a
  backup writes in it, as it can under `install` and `upgrade`
  ([T-54](0054-ehosctl-server-tunnel-and-server-import-hold-the-installation-s-lock-too.md)). The
  backup then fails, and what it wrote stays, encrypted, in the folder that was moved. The
  installation's lock would prevent it, but would refuse `allow` and `tunnel` as long as the dump
  takes.
- Bad, because with `--to` nobody has opened the finished copy until the person with the key does.
- Bad, because the copy starts on the computer that holds the installation's folder, and is lost
  with it unless the operator moves it. The command says so.
- Neutral, because the databases of applications and the key of second factors are not in the copy.

### Confirmation

- `Ehosctl.ServerBackupTest`: the names and modes, `unknown`, a refused passphrase before anything
  is made, each way the stream fails, a changed migration or image, a lost Lease, `--to`.
- `Ehosctl.BackupPodTest`: the manifest, the refusals, the clean-up; `Ehosctl.RunnerTest`, the
  stream.
- `Ehosctl.ServerBackupOnAClusterTest` and `Ehosctl.BackupPodOnAClusterTest`, tagged `:cluster` and
  not in `mix check`: on a local cluster with EHOS, the copy opened by plain `age` and loaded by
  `pg_restore` equals the source; a cut `kubectl` and a killed `ehosctl` leave no finished copy;
  a stopped one also leaves no pod and no Lease; the pod's log is empty.

## Pros and cons of the options

### 1.2 An image `ehosctl` pins, and 1.3 EHOS's own image

- Good, because the version of `pg_dump` is known when `ehosctl` is built.
- Bad, because `pg_dump` refuses a newer server, so an old `ehosctl` would copy nothing after
  EHOS moves to a newer PostgreSQL.
- Bad, for EHOS's image, because no version installed today would have a backup.

### 2.2 A header in the stream, and 2.3 the name alone

- Good, because there is one file to move.
- Bad, for a header, because plain `pg_restore` refuses it.
- Bad, for the name, because it holds no sum, and a rename loses the rest.

### 3.2 `pg_restore` in the pod, and 3.3 both

- Good, because PostgreSQL itself reads the copy.
- Bad, because the whole content travels twice, and `--to` cannot do it.
- Bad, because equal sums already show that the copy holds what `pg_dump` wrote with status 0.

### 4.2 A clean-up in `install` and `upgrade`, and 4.3 the limit alone

- Good, because no process has to give a sign.
- Bad, because two more commands change, and an install by other means still meets the locks.
- Bad, for the limit alone, because an upgrade can wait for hours.

## More information

Planned and red-teamed under
[#1795](https://github.com/EmpoweredHouse/ehos-tools/issues/1795), where the report is. The command
that puts a copy back is the second part of that issue. Revisit when EHOS supports an external
governance database in `ehosctl`, or when copies are scheduled.
