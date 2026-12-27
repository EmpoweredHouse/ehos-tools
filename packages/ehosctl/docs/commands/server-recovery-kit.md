# Writing the recovery kit of an installation

`ehosctl server recovery-kit` writes one encrypted file from which a company can restore its
installation after it loses the server. This page is for the installation administrator who writes the file, and
for the company that owns the installation and keeps it. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

```sh
ehosctl server tunnel --installation office
ehosctl server recovery-kit --installation office
```

## Before you start

- The installation has a server on this computer, and EHOS 0.48.0 or later runs there. An earlier
  EHOS has no key of second factors, and the command writes no kit for it.
- The tunnel is open. The command reads the keys from the cluster through it.
- mise is on this computer. The command runs age 1.3.2. If mise has not installed it, the command
  installs it with mise first.
- `EHOS_STATE_PASSPHRASE` is set, or the keychain holds the state passphrase
  ([Give the state passphrase](server.md#give-the-state-passphrase)).

## Write the kit

1. Open the tunnel: `ehosctl server tunnel --installation office`.
2. Run `ehosctl server recovery-kit --installation office`.
3. Type a passphrase for the file when age asks for it. If you give none, age makes one and
   prints it. Keep the passphrase: without it, nobody can open the file.

The command writes `ehos-office-recovery-kit-<date>.age` in this directory, readable by you alone.
It prints the keys that the file holds. `--output` gives another path. The command does not write
over a file unless you give `--force`.

Then do these steps:

1. Give the file to the company that owns the installation.
2. Tell the company the passphrase by another channel, such as a call.
3. When the company has the file, remove it from this computer.

> **The file opens the installation.** Anyone who opens it can change or remove the server. With a
> copy of the data, they can also read the secret values of the applications.

## What the file holds

- The copy of the installation that [`ehosctl server export`](server-export.md#what-the-file-holds)
  writes.
- The state passphrase.
- OpenBao's key, with its id. During a change of this key, the file also holds the previous key.
- The key of second factors.

The command reads each key from the Secret that EHOS names in the cluster: the Secret of the chart,
or a Secret of your own. If a key is missing, the command writes no file, and names the Secret.

The command writes no key to the disk before age encrypts it. No message and no JSON shows a key.

## What the file does not hold

The company also needs these to restore the installation:

- The sign-in and the token of the machine account, if the cluster pulls images with one.
- The snapshots of OpenBao and the backups of the databases. Keep them in another place than the
  file, because the keys in the file open them.

## When to write a new kit

Write a new kit after each `ehosctl server up`, and after a key changes. An old kit does not open
data that a new key encrypted.

After it writes the file, the command records in the cluster the date and the SHA-256 of each key.
The record is the Secret `ehos-recovery-kit` in `ehos-system`. It holds no key. If the command cannot
write the record, it says so. The file is good in that case.

## Open the kit

On another computer, run:

```sh
ehosctl server import ehos-office-recovery-kit-2026-12-28.age
```

age asks for the passphrase. The command puts the copy of the installation in `~/.ehos`
([Import the file](server-export.md#import-the-file)). It writes no key to the computer or to the
cluster. Keep the file after the import, because it still holds the keys.

An `ehosctl` that does not know recovery kits refuses the file, and says to upgrade `ehosctl`.

`ehosctl` cannot put the keys back in a cluster yet. To do that, take them from the file by hand,
and follow the
[installation guide](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#the-recovery-kit).
In the file, `ehos-keys.d/` holds each key. To see the list of the files, run:

```sh
age -d ehos-office-recovery-kit-2026-12-28.age | tar -tzf -
```

## Limits

- The file holds the keys that the Secrets hold. If someone changed a Secret and did not restart
  OpenBao, OpenBao can still use the key from before. `ehosctl` cannot see that.
- If a change to EHOS did not succeed and names another Secret for a key, the command writes no
  file. Finish the change first.
- The copy in the file does not own the state. If no installation administrator is left, the
  company takes the state over with `--force`
  ([Take the state over](server-export.md#take-the-state-over)).

## JSON

With `--json`, the command prints one object: `installation`, `file`, `opened_by`, `keys` with the
`name` and the `id` of each key, `recorded` and `warnings`. `recorded` is `false` when the cluster has no
record of this kit. age asks for the passphrase on standard error.

## Next steps

- [Giving an installation to another installation administrator in a file](server-export.md)
- [Handing an installation to another installation administrator](server-handover.md)
- [The server under an installation](server.md)
