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
  EHOS has no key of second factors, and the command writes no kit for it. First back up OpenBao's
  key by hand
  ([Back up OpenBao](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#backing-up-and-restoring-openbao)).
  Then upgrade EHOS, and write the kit.
- The tunnel is open. The command reads the keys from the cluster through it.
- mise is on this computer. The command runs age 1.3.2. If mise has not installed it, the command
  installs it with mise first.
- `EHOS_STATE_PASSPHRASE` is set, or the keychain holds the state passphrase
  ([Give the state passphrase](server.md#give-the-state-passphrase)).

## Write the kit

1. Open the tunnel: `ehosctl server tunnel --installation office`.
2. Run `ehosctl server recovery-kit --installation office`.
3. Type a passphrase for the file when age asks for it. Run the command at a terminal. If you
   redirect what it prints, the command refuses, because the passphrase can be in it. If you give none, age makes one and
   prints it. Keep the passphrase: without it, nobody can open the file.

The command writes `ehos-office-recovery-kit-<date>.age` in `~/.ehos/office/recovery-kits/`. Only
you can open this folder and the file. The command prints the full path of the file and the keys
that it holds. `--output` gives another path. The command does not write over a file unless you
give `--force`.

> **Do not write the kit into a Git repository.** Git does not ignore the file, and one commit can
> publish it. The default folder is outside each repository. If you give `--output`, give a path
> outside a repository too.

A new kit and `ehosctl server export` leave out `recovery-kits/`. So a kit does not hold an earlier
kit. The folder is beside `backups/`, which holds copies of the database that the keys of the kit
open. So remove the kit from this computer when the company has it.

Then do these steps:

1. Give the file to the company that owns the installation. The command prints where the file is.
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
- The pseudonym key of the role `ei`, if the role runs or ran. Copy it by hand
  ([Back up the pseudonym key](install.md#back-up-the-pseudonym-key)).

## When to write a new kit

Write a new kit after each `ehosctl server up`, `allow` and `admin remove`, and after a key changes.
The first three change the state of the server. An old kit does not open data that a new key
encrypted.

Keep an old kit while you keep a copy of the governance database, such as a
[backup of the database of EHOS](server-backup.md), or a snapshot of OpenBao from before the new kit.
The old kit can hold the only copy of the state passphrase or of a key that they need. A new kit
holds the present passphrase and keys. During a change of OpenBao's key, it also holds the previous
one.

After it writes the file, the command records in the cluster the date and the SHA-256 of each key.
The record is the Secret `ehos-recovery-kit` in `ehos-system`. It holds no key. If the command cannot
write the record, it says so. The file is good in that case. If the cluster has the record of a later
kit, that record stays.

These commands help you to see that a kit is old:

| Command | What it says about the kit |
| --- | --- |
| `ehosctl server status` | The date of the last kit, and a warning when the installation uses other keys |
| `ehosctl install`, `ehosctl upgrade` | A warning when the installation uses other keys than the last kit holds |
| `ehosctl server up`, `allow`, `admin remove` | After they succeed, that a kit from before can be old |

`status`, `install` and `upgrade` also warn when no kit is recorded.

> **No warning does not mean that the kit is current.** `ehosctl` compares only the keys. It does
> not see that the state of the server changed after the kit.

### Why does `ehosctl` say that it did not compare the keys?

The warning gives the reason. The command itself succeeds. The most common reasons are:

- Kubernetes or Helm did not answer.
- `ehosctl` cannot read the record or a key. The warning names the Secret.
- The comparison took more than a minute.
- A change to EHOS did not succeed, and it names another Secret or id for a key. Finish the change
  first.
- EHOS before 0.48.0 runs, and it has no key of second factors. First back up OpenBao's key by hand,
  then upgrade EHOS, then write the kit ([Before you start](#before-you-start)).

### What do I do when the keys differ?

> **Do not restart OpenBao or EHOS before you know why a key differs.** If nobody changed the key on
> purpose, the kit can hold the only copy of the right key.

1. Find who changed the key, and why.
2. If the change is right, write a new kit.
3. If a key of the kit is the right one, put it back with `ehosctl server restore-keys`
   ([Putting the keys of a recovery kit back into a cluster](server-restore-keys.md)). The command
   asks about each key. Answer yes only for a key that is wrong in the cluster.
4. Keep the old kit while you keep a copy of the governance database or a snapshot of OpenBao from
   before the new kit ([When to write a new kit](#when-to-write-a-new-kit)).

> **Do not put an old key of OpenBao back.** If OpenBao's key was changed on purpose after the kit,
> OpenBao does not open its data with the key of the kit after its next restart. If
> `restore-keys` then says that the ids of the keys differ, do not run the command that it prints.
> Put the key of second factors back by hand
> ([Take a key from the file without ehosctl](#take-a-key-from-the-file-without-ehosctl)).

## Open the kit

On another computer, run:

```sh
ehosctl server import ehos-office-recovery-kit-2026-12-28.age
```

age asks for the passphrase. The command puts the copy of the installation in `~/.ehos`
([Import the file](server-export.md#import-the-file)). It writes no key to the computer or to the
cluster. Keep the file after the import, because it still holds the keys.

An `ehosctl` that does not know recovery kits refuses the file, and says to upgrade `ehosctl`.

`ehosctl server restore-keys` puts the keys back into a cluster
([Putting the keys of a recovery kit back into a cluster](server-restore-keys.md)).

## Take a key from the file without ehosctl

Do not extract the whole file: `tar` then writes the keys to the disk as plain text, and the state
passphrase too.

This prints a key of OpenBao, encoded in Base64 as the Secret in the cluster holds it:

```sh
age -d ehos-office-recovery-kit-2026-12-28.age | tar -xzOf - ehos-keys.d/openbao-current | base64
```

The guide for OpenBao reads the fields of the Secret as JSON, such as `{"current":"<Base64>"}`.

Do not encode the key of second factors, because `kubectl` encodes it. Open the tunnel to
the restored installation first. This puts the key in a new Secret there, and writes no file. The
parentheses keep the key out of your shell and out of the environment of each program:

```sh
(
  unset key; set +ax -o pipefail
  key=$(age -d ehos-office-recovery-kit-2026-12-28.age | tar -xzOf - ehos-keys.d/second-factor | base64) &&
    [ -n "$key" ] && printf '%s' "$key" | base64 -d |
    kubectl --kubeconfig ~/.ehos/office/kubeconfig --context ehos-office -n ehos-system \
      create secret generic ehos-second-factor-key-restored \
      --from-file=second-factor-key=/dev/stdin
)
```

If age does not open the file, or the file is damaged, this creates no Secret. Run it again, or use
another copy of the file.

| In the file | Field of the Secret | How to put it back |
| --- | --- | --- |
| `ehos-keys.d/openbao-current` | `current` in the Secret of OpenBao's key | [Restore OpenBao](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#backing-up-and-restoring-openbao) |
| `ehos-keys.d/openbao-previous` | `previous` in the same Secret | The same guide |
| `ehos-keys.d/second-factor` | `second-factor-key` in the Secret of the key of second factors | [Restore the key of second factors](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#back-up-the-key-of-second-factors) |

## Limits

- The file holds the keys that the Secrets hold. If someone changed a Secret and did not restart
  OpenBao, OpenBao can still use the key from before. `ehosctl` cannot see that.
- If OpenBao's Secret holds a previous key that EHOS has no id for, the command writes the kit and
  gives a warning. The id of the current key can then be the id of the previous one.
- If a key changes, or the tunnel closes, while age asks for the passphrase, the command writes no
  file. Run it again when the tunnel is open and no install or upgrade of EHOS runs.
- If a change to EHOS did not succeed and names another Secret for a key, the command writes no
  file. Finish the change first.
- The copy in the file does not own the state. If no installation administrator is left, the
  company takes the state over with `--force`
  ([Take the state over](server-export.md#take-the-state-over)).

## JSON

With `--json`, the command prints one object: `installation`, `file`, `opened_by`, `keys` with the
`name` and the `id` of each key, `recorded` and `warnings`. `recorded` is `false` when the cluster has no
record of this kit. age asks for the passphrase on standard error, which must be a
terminal. `warnings` also says when the state in the kit can be old.

## Next steps

- [Putting the keys of a recovery kit back into a cluster](server-restore-keys.md)
- [Giving an installation to another installation administrator in a file](server-export.md)
- [Handing an installation to another installation administrator](server-handover.md)
- [The server under an installation](server.md)
