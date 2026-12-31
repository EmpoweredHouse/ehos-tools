# Backing up the database of EHOS

`ehosctl server backup` writes an encrypted copy of EHOS's own database to your computer. The
database holds the people, the role bindings, the audit log and the deployments of the
installation. This page is for the installation administrator. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

```sh
ehosctl server tunnel --installation acme
ehosctl server backup --installation acme
```

Make a copy before you upgrade EHOS, and before you remove the server.

> **There is no command that puts a copy back.** `ehosctl` writes a copy and checks it. To read a
> copy, open it with `age` and `pg_restore`, as [Open a copy](#open-a-copy) says.

## Before you start

- The tunnel to the server is open (`ehosctl server tunnel`).
- `EHOS_STATE_PASSPHRASE` is set, or the keychain of this computer holds the state passphrase
  ([Give the state passphrase](server.md#give-the-state-passphrase)). With `--to`, the command does
  not need it.
- mise is on this computer. The command runs age 1.3.2, and installs it with mise if it is not
  there.
- EHOS uses the database that `ehosctl install` made in the cluster. The command refuses an EHOS
  that uses another database.

## Make a copy

1. Open the tunnel:

   ```sh
   ehosctl server tunnel --installation acme
   ```

2. Write the copy:

   ```sh
   ehosctl server backup --installation acme
   ```

   The command prints the paths of two files. It also says that it opened the finished copy.

3. Move both files to another place than this computer. A copy on this computer alone is lost with
   the computer.

The command makes a pod in the cluster, which reads the database while EHOS runs. EHOS stays
available. The pod and its network policy go away when the command ends.

If the command fails, it leaves no copy. The message says why. Run the command again.

## What the two files are

The files are in `~/.ehos/acme/backups/`, which only you can read:

| File | Contents |
| --- | --- |
| `ehos-acme-0.48.0-20261226T100000Z.age` | The dump of the database, encrypted with age. The name gives the installation, the version of EHOS and the time in UTC. |
| `ehos-acme-0.48.0-20261226T100000Z.json` | What the copy is: the version and image of EHOS, the last migration, the image of PostgreSQL, two SHA-256 sums, and what opens the copy. It holds no secret. |

The name says `unknown` in place of the version when the EHOS that runs is not the one that the last
install recorded.

In the JSON file, `sha256` is the sum of the encrypted file. `dump_sha256` is the sum of the dump
in it. Compare `sha256` with the file after you move it.

## Choose what opens the copy

Without `--to`, the state passphrase of the installation opens the copy. The command first checks
that the passphrase opens the state of the installation. A copy keeps the passphrase of the day on
which you made it. Keep that passphrase as long as you keep the copy.

With `--to`, the private key of a person opens the copy:

```sh
ehosctl server backup --installation acme --to ~/.ssh/ehos_acme_admin.pub
```

`--to` takes a `.pub` file or the line of the key. The key must be an `ssh-ed25519` key. Give `--to`
again for each person who may open the copy.

With `--to`, the command checks that all of the dump arrived. It cannot open the finished copy,
because it has no private key. Open the copy one time with the key.

## Open a copy

You need `age` and the `pg_restore` of the same PostgreSQL version as the installation, or a later
one. `ehosctl` and EHOS are not necessary. The commands write the dump to your disk in plain text.
Remove it when you have finished.

To open a copy that `--to` encrypted:

```sh
age -d -i ~/.ssh/ehos_acme_admin -o ehos.dump ehos-acme-0.48.0-20261226T100000Z.age
```

To open a copy with the state passphrase, run this and type the passphrase:

```sh
age -d -o ehos.dump ehos-acme-0.48.0-20261226T100000Z.age
```

To see what the dump holds:

```sh
pg_restore --list ehos.dump
```

To load the dump into an empty database, make the roles `ehos` and `ehos_app` there first. Then
run:

```sh
pg_restore --exit-on-error --dbname=ehos ehos.dump
```

## Limits

- The copy holds the database of EHOS alone. It does not hold the databases of the applications.
- The copy does not hold the key of second factors or the key of OpenBao.
  [`ehosctl server recovery-kit`](server-recovery-kit.md) writes both keys to one file. It needs
  EHOS 0.48.0 or later.
- The copy and the recovery kit do not hold the pseudonym key of the role `ei`. If the role ran, back
  up this key too ([Back up the pseudonym key](install.md#back-up-the-pseudonym-key)). If the copy is
  from after the first read of a recipient, EHOS refuses every read with another key.
- The recovery kit holds the state passphrase. Keep it in another place than the copy, because the
  two together give the whole database.
- Nothing makes copies on a schedule. Each run of the command makes one copy, and removes no
  earlier copy.
- A person who has the copy, and the passphrase or key that opens it, can read the whole database.
- The command holds the lock of the installation while it runs, as `install`, `upgrade` and
  `server restore-keys` do. Only one of them runs at a time, from any computer.
- If your computer sleeps for more than 2 minutes, the pod ends and the command fails. Run the
  command again.
- If the command cannot reach the cluster for 90 seconds, it can lose the lock. Then it ends the dump
  and leaves no copy. Its pod can run for 2 more minutes, and an `upgrade` that starts then can wait
  for it.
- The command stops if no data arrives for 5 minutes.
- If a process manager or `kill` stops the command, it ends the dump, removes its pod and leaves no
  copy. The clean-up usually takes some seconds, and can continue after `kill` returns. Until it
  ends, `install`, `upgrade` and `server restore-keys` are refused. If that occurs, run them again.
- Do not run `ehosctl server import --force` for the same installation during a backup. It moves the
  folder that the backup writes to, and the backup fails.
- `ehosctl server export` leaves the copies out of its file.
  An `ehosctl` that has no `server backup` puts them in. Before you export with it, move the copies.
  If you do not, `ehosctl server import` can refuse the file as too large. Then export again with an
  `ehosctl` that has `server backup`. If you handed the installation over, export a copy without
  `--hand-over`. The person who imports it then takes the state over:
  [Take the state over](server-export.md#take-the-state-over).

## JSON

With `--json`, the command prints what the JSON file holds, and these fields:

- `path` and `about_path`: the two files.
- `read_back`: whether the command opened the finished copy.
- `warnings`: each warning.

## Next steps

- [Upgrade EHOS on the server](upgrade.md)
- [Write the recovery kit of an installation](server-recovery-kit.md)
- [The server under an installation](server.md)
- [Give an installation to another installation administrator in a file](server-export.md)
