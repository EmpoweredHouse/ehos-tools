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

The command writes `ehos-office-recovery-kit-<date>.age` in this directory, readable by you alone.
It prints the keys that the file holds. `--output` gives another path.

If a file has that name already, the command writes nothing. With `--force`, it gives that file another
name, `<file>.before-<time>`, and prints it. Keep that file: it can hold the only copy of a key.

Then do these steps:

1. Give the file to the company that owns the installation.
2. Tell the company the passphrase by another channel, such as a call.
3. When the company has the file, remove it from this computer.

> **The file opens the installation.** Anyone who opens it can change or remove the server. With a
> copy of the data, they can also read the secret values of the applications. With the pseudonym
> key and a list of the identifiers of people, they can tell who is behind each pseudonym.

## What the file holds

- The copy of the installation that [`ehosctl server export`](server-export.md#what-the-file-holds)
  writes.
- The state passphrase.
- OpenBao's key, with its id. During a change of this key, the file also holds the previous key.
- The key of second factors.
- The pseudonym key of the role `ei`, if the cluster has one.

The command reads each key from the Secret that EHOS names in the cluster: the Secret of the chart,
or a Secret of your own. If a key is missing, the command writes no file, and names the Secret.

An installation can run without the pseudonym key, so the command does not refuse without it:

- If the role `ei` ran before and is off now, the file still holds the key. EHOS needs the same key
  when the role runs again.
- If nothing in the cluster shows that there was a key, the command says that the file holds none.
- If the key must be there and is missing, the command writes the file and warns you. Do what the
  warning says. Then write a new kit. The command warns in each of these cases:
  - The role runs.
  - EHOS names a Secret of your own for the key.
  - The Secret is there, but it holds no key that `ehosctl` takes. EHOS needs at least 32 bytes,
    without the spaces and line breaks around them. `ehosctl` takes at most 4096 bytes.
  - The last kit holds the key.

**Do not give the pseudonym key, or this file, to a recipient.** With the key and a list of the
identifiers of people, a person can tell who is behind each pseudonym.

The command writes no key to the disk before age encrypts it. No message and no JSON shows a key.

## What the file does not hold

The company also needs these to restore the installation:

- The sign-in and the token of the machine account, if the cluster pulls images with one.
- The snapshots of OpenBao and the backups of the databases. Keep them in another place than the
  file, because the keys in the file open them.

## When to write a new kit

Write a new kit:

- after each `ehosctl server up`, `allow` and `admin remove`, which change the state of the server;
- after a key changes, because an old kit does not open data that a new key encrypted;
- when the role `ei` first runs, because it then has a pseudonym key.

**Keep each earlier kit.** It can hold the only copy of a key that EHOS needs. It can also hold the
only key or state passphrase that opens an older snapshot of OpenBao or an older copy of the
governance database. A [backup of the database of EHOS](server-backup.md) is such a copy. A new kit
holds the present passphrase and keys. During a change of OpenBao's key, it also holds the previous
one.

**On a new server, keep the role `ei` off until EHOS has the pseudonym key that it took last.** If the
role is on, [turn it off](install.md#run-the-role-ei). No recipient can read while it is off.

1. Look for the key in the newest kit from the old server that holds a pseudonym key. Do not take a key
   that you replaced on purpose, for example because it leaked.
2. Put the key back, and name its Secret
   ([Take a key from the file](#take-a-key-from-the-file-without-ehosctl)).
3. Turn the role on.

The chart makes another key on the new server, and the command cannot see which key is the right one.
What occurs with another key depends on the copy of the governance database that you restore:

- If the copy is from after the first read of a recipient, EHOS refuses every read.
- If the copy is from before the first read, EHOS takes the other key and refuses nothing. Each
  recipient then gets a new pseudonym for each person. You cannot undo this.

If you replaced the key after the copy was made, EHOS can refuse the right key too. An administrator of
EHOS then [accepts that key](ei-recipients.md#show-or-replace-the-pseudonym-key).

If you restore no copy, you add the recipients again. They then get new pseudonyms with any key.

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

`status`, `install` and `upgrade` also warn when no kit is recorded. They also warn when the
pseudonym key of the role `ei` must be in the cluster and is missing.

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
3. If OpenBao's key or the key of second factors in the kit is the right one, put it back with
   [`ehosctl server restore-keys`](server-restore-keys.md). The command asks about each key. Answer
   yes only for a key that is wrong in the cluster.
4. Keep the old kit too ([When to write a new kit](#when-to-write-a-new-kit)).

The warning can also name the pseudonym key of the role `ei`:

- **The kit does not hold it.** The most common cause is that the role first ran after the last kit.
  Then write a new kit.
- **The cluster no longer holds it.** If nobody removed the key on purpose, look for it
  [in the kit](#take-a-key-from-the-file-without-ehosctl), and in the
  [other places](server-restore-keys.md#where-a-copy-of-the-key-can-be). If the role runs, its
  [pods can still have the key](server-restore-keys.md#if-the-role-runs-and-its-secret-has-no-key).
  Another warning says what to do, and what not to do before the key is back.
- **The key is another one.** To see which key EHOS takes, run `ehosctl ei-recipients pseudonym-key`
  ([Show or replace the pseudonym key](ei-recipients.md#show-or-replace-the-pseudonym-key)).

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

An `ehosctl` that does not know recovery kits, or the pseudonym key in one, refuses the file. It says to
upgrade `ehosctl`.

From 0.77.0 on, an `ehosctl` that does not know the pseudonym key writes each recovery kit without it, and
does not say so. With `--force`, it writes such a kit over a file that has the key. Upgrade `ehosctl` on
each computer that writes or opens a kit.

[`ehosctl server restore-keys`](server-restore-keys.md) puts OpenBao's key and the key of second factors
back into a cluster. It does not write the pseudonym key. You put that key back by hand, as the next
section says.

## Take a key from the file without ehosctl

Do not extract the whole file: `tar` then writes the keys to the disk as plain text, and the state
passphrase too.

This prints a key of OpenBao, encoded in Base64 as the Secret in the cluster holds it:

```sh
age -d ehos-office-recovery-kit-2026-12-28.age | tar -xzOf - ehos-keys.d/openbao-current | base64
```

The guide for OpenBao reads the fields of the Secret as JSON, such as `{"current":"<Base64>"}`.

Do not encode the two other keys, because `kubectl` encodes them. Open the tunnel to
the restored installation first. This puts the key of second factors in a new Secret there, and
writes no file. The parentheses keep the key out of your shell and out of the environment of each
program:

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

This does the same for the pseudonym key.

> **If the role `ei` runs and its Secret has no key, do not turn the role off yet.** Its pods can have a
> newer key than the kit, and the key goes with them. First
> [copy the key of its pods](server-restore-keys.md#if-the-role-runs-and-its-secret-has-no-key).

Then keep the role [off](install.md#run-the-role-ei) until you have done this step and the next one:

```sh
(
  unset key; set +ax -o pipefail
  key=$(age -d ehos-office-recovery-kit-2026-12-28.age | tar -xzOf - ehos-keys.d/ei-pseudonym | base64) &&
    [ -n "$key" ] && printf '%s' "$key" | base64 -d |
    kubectl --kubeconfig ~/.ehos/office/kubeconfig --context ehos-office -n ehos-system \
      create secret generic ehos-ei-pseudonym-key-restored \
      --from-file=key=/dev/stdin
)
```

Then name the new Secret in the chart's `ei.pseudonymKey.existingSecret` with Helm. `ehosctl install`
and `upgrade` have no option for the name, and keep it. If you do not name the Secret, the role uses the
key that the chart makes.

If age does not open the file, or the file is damaged, neither command creates a Secret. Run it again,
or use another copy of the file. If the file holds no pseudonym key, the second command also creates no
Secret.

| In the file | Field of the Secret | How to put it back |
| --- | --- | --- |
| `ehos-keys.d/openbao-current` | `current` in the Secret of OpenBao's key | [Restore OpenBao](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#backing-up-and-restoring-openbao) |
| `ehos-keys.d/openbao-previous` | `previous` in the same Secret | The same guide |
| `ehos-keys.d/second-factor` | `second-factor-key` in the Secret of the key of second factors | [Restore the key of second factors](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#back-up-the-key-of-second-factors) |
| `ehos-keys.d/ei-pseudonym` | `key` in the Secret of the pseudonym key | [Restore the pseudonym key](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#back-up-the-pseudonym-key-of-the-role-ei) |

## Limits

- The file holds the keys that the Secrets hold. If someone changed a Secret and did not restart
  OpenBao, OpenBao can still use the key from before. `ehosctl` cannot see that.
- If OpenBao's Secret holds a previous key that EHOS has no id for, the command writes the kit and
  gives a warning. The id of the current key can then be the id of the previous one.
- If a key changes, or the tunnel closes, while age asks for the passphrase, the command writes no
  file. If the pseudonym key is missing, 2 more changes can stop the command: the role `ei` starts or
  stops, or another person writes a kit. Run the command again when the tunnel is open and no install
  or upgrade of EHOS runs.
- If a change to EHOS did not succeed and names another Secret for a key, the command writes no
  file. Finish the change first.
- The copy in the file does not own the state. If no installation administrator is left, the
  company takes the state over with `--force`
  ([Take the state over](server-export.md#take-the-state-over)).

## JSON

With `--json`, the command prints one object: `installation`, `file`, `kept`, `opened_by`, `keys`
with the `name` and the `id` of each key, `recorded` and `warnings`. `kept` is the new path of the
file that `--force` kept, or `null`. `recorded` is `false` when the cluster has no record of this
kit. age asks for the passphrase on standard error, which must be a terminal. `warnings` also says
when the state in the kit can be old, and when a pseudonym key that must be there is missing. The
command exits 0 with a warning. The object does not say to keep each earlier kit. Do that each time.

## Next steps

- [Putting the keys of a recovery kit back into a cluster](server-restore-keys.md)
- [Giving an installation to another installation administrator in a file](server-export.md)
- [Handing an installation to another installation administrator](server-handover.md)
- [The server under an installation](server.md)
