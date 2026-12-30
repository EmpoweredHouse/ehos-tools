# Putting the keys of a recovery kit back into a cluster

`ehosctl server restore-keys` puts OpenBao's key and the key of second factors from a recovery kit
back into the cluster of an installation. This page is for the installation administrator who
restores an installation, or whose cluster lost a key. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

```sh
ehosctl server restore-keys ehos-office-recovery-kit-2026-12-28.age --installation office
```

> **The command restores no data.** The snapshot of OpenBao and the backups of the databases are
> steps of your own. If the kit holds the pseudonym key of the role `ei`, you also put that key back by
> hand.

## Before you start

- You have the recovery kit and its passphrase
  ([Writing the recovery kit of an installation](server-recovery-kit.md)).
- EHOS runs in the cluster of the installation.
- The tunnel is open: `ehosctl server tunnel --installation office`.
- You are at a terminal. The command asks questions there, and has no option that answers them.
- mise is on this computer. The command runs age 1.3.2, and installs it with mise if it is missing.
- If the Secret of OpenBao's key is not in the cluster, ehosctl also needs the state passphrase
  ([Give the state passphrase](server.md#give-the-state-passphrase)) and your SSH key. `--ssh-key`
  gives another key than the usual one.

If the role `ei` ran on the old server, keep it [off](install.md#run-the-role-ei) until its pseudonym key
is back. The command says [whether it is](#what-the-command-does-with-the-pseudonym-key).

If you restore a lost installation, first restore the data:

1. Restore the backup of the governance database. `ehosctl server backup` can have written it
   ([Open a copy](server-backup.md#open-a-copy)).
2. Force the snapshot of OpenBao into the new installation
   ([Back up and restore OpenBao](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#backing-up-and-restoring-openbao)).
   OpenBao needs the key of that snapshot after its next restart.

`ehosctl server up` and `ehosctl install` can tell you to write a new recovery kit. Keep the old
kit, and write the new one after you put the keys back.

## Put the keys back

1. Run `ehosctl server restore-keys FILE --installation office`.
2. Type the passphrase of the kit when age asks for it.
3. Read what ehosctl says about OpenBao's key. Type `y` to continue. Any other answer changes
   nothing.
4. Do the same for the key of second factors.
5. If you restored the snapshot of OpenBao and ehosctl did not restart OpenBao, restart it with the
   command below. Then run `ehosctl server restore-keys` again. It says whether OpenBao is unsealed.

```sh
kubectl --kubeconfig ~/.ehos/office/kubeconfig --context ehos-office -n ehos-system rollout restart deployment/ehos-openbao
```

If the kit is of another installation, each question gives both names.

ehosctl says how each key ended. The exit code is 0 only if each key of the kit is in its Secret and
no check says that it is wrong.

You can run the command again at any time. It does not write a key that is there already.

## What the command does with OpenBao's key

OpenBao reads its key only when it starts. So the command first asks OpenBao whether it is sealed.

| OpenBao | The Secret | What ehosctl does after your yes |
| --- | --- | --- |
| Sealed, or does not run | Another key, or no Secret | It writes the key and restarts OpenBao. Then it says whether OpenBao is unsealed |
| Sealed, or does not run | The key of the kit | It restarts OpenBao, and says whether OpenBao is unsealed |
| Unsealed | Another key, or no Secret | It writes the key, and does not restart OpenBao |
| Unsealed | The key of the kit | It asks nothing and changes nothing |

If OpenBao is unsealed, it works with the key that it started with. The command cannot test the new
key then. Only a restart tests it, and a wrong key leaves OpenBao sealed.

If OpenBao stays sealed after the restart, the key is not the key of its data. ehosctl does not put
the old key back. Run the command again with the kit of the installation that the data is from.

### If the Secret is not in the cluster

The pod of OpenBao can then hold the last copy of the right key, and a new Secret replaces that copy.
ehosctl compares the copy with the kit on the server, over SSH. If they differ, ehosctl first keeps
the copy in the cluster. The key does not leave the server.

If ehosctl cannot read the copy, the question says so. Answer no, and keep the copy yourself. Log in
to the server, and run these commands there:

```sh
uid=$(sudo k3s kubectl -n ehos-system get pods -l app.kubernetes.io/name=ehos,app.kubernetes.io/component=openbao -o jsonpath='{.items[0].metadata.uid}')
```

```sh
sudo k3s kubectl -n ehos-system create secret generic ehos-openbao-seal-by-hand --from-file=current=/var/lib/kubelet/pods/$uid/volumes/kubernetes.io~secret/seal/current
```

If a change of OpenBao's key was not complete, do the same for the file `previous`, in another
Secret. Then run `ehosctl server restore-keys` again, and answer yes.

### If the ids of the keys differ

OpenBao finds a key by its id. If the ids in the kit are not the ids that EHOS has, ehosctl changes
nothing, and shows both sets. Do these steps in this order:

1. Run the command that ehosctl prints. It puts the keys of the kit in the Secret.
2. Set `secrets.seal.currentKeyId` and `secrets.seal.previousKeyId` to the ids of the kit with Helm,
   in one change. Use `--set-string`. OpenBao restarts.
3. Run `ehosctl server restore-keys` again. It says whether OpenBao is unsealed, unless the key is in a
   Secret of your own. It then continues with the key of second factors.

> **Do not set the ids first.** An id with no key keeps OpenBao from starting.

If the kit has a previous key with no id, the id of the current key can be wrong. Make sure of both
ids before you set them.

## What the command does with the key of second factors

governance reads this key only when it starts. The command asks governance whether its key reads the
phone that a person added last.

| The answer of governance | What ehosctl does |
| --- | --- |
| Its key is right, and is not the key of the kit | It refuses. The key of the kit would refuse the codes of the phones |
| Its key is wrong, and is the key of the kit | It asks nothing and changes nothing. The kit is of another installation |
| Its key is wrong, and is another key | It asks you, writes the key, restarts governance, and asks governance again |
| Nobody has a phone | The same, and it says that nothing proves the key |
| This EHOS cannot check the key | The same, and it says that ehosctl cannot check the key |
| Its key is right, and ehosctl cannot read which key it is | It refuses. Run the command again |

governance can run with the key of the kit while its Secret does not hold that key. The command then
writes the key, and does not restart governance.

If the Secret holds the key of the kit already, but governance did not start with it, the command only
restarts governance. The console does not answer for a short time during the restart.

governance can run with a key that its Secret does not hold, and then has the last copy. Before a
restart, ehosctl keeps that key in the cluster. If that key is right, ehosctl does not restart
governance, and prints a command that puts it back in the Secret. Do not restart governance before
you run it.

## What the command does with the pseudonym key

A kit can also hold the pseudonym key of the role `ei`
([Back up the pseudonym key](install.md#back-up-the-pseudonym-key)). The command does not write this
key, because it cannot see which key EHOS took last. It compares the key of the kit with the Secret that
the role reads:

| The Secret | What ehosctl does |
| --- | --- |
| The key of the kit | It says that the Secret holds the key already |
| Another key, or no key | It says that the Secret does not hold the key, and the exit code is 1 |
| ehosctl cannot read its name from the Helm release | It says so, and the exit code is 1 |

> **If the role runs and its Secret has no key, do not stop or restart the role.** First
> [copy the key of its pods](#if-the-role-runs-and-its-secret-has-no-key).

If the Secret does not hold the key of the kit, find out which key EHOS took last
([When to write a new kit](server-recovery-kit.md#when-to-write-a-new-kit)):

- **EHOS took the key of the kit last.** Turn the role [off](install.md#run-the-role-ei), or keep it off,
  until you put that key back by hand
  ([Take a key from the file without ehosctl](server-recovery-kit.md#take-a-key-from-the-file-without-ehosctl)).
  Then run `ehosctl server restore-keys` again.
- **You replaced the key on purpose, for example because it leaked.** Do not put the key of the kit back.

The role reads the key only when it starts. If you write the key in the Secret that the role uses
already, restart the role.

A kit can hold no pseudonym key, for example one from before the role first ran. If the other keys are in
place, ehosctl says so, and the exit code is 0. If the role ran before and the cluster does not have its
key, look for that key in another kit.

### If the role runs and its Secret has no key

The pods of the role can then be the only place that still has the key that EHOS took last. The key goes
with them if you stop or restart the role, or if you run `ehosctl install`, `ehosctl upgrade` or
`helm upgrade`. A command that changes the
[list of databases outside the installation](add-database.md#what-the-command-does) installs EHOS again, so
the key goes then too. A value that EHOS cannot read counts as no key: EHOS needs at least 32 bytes,
without the spaces and line breaks around them.

First copy the key. Log in to the server, and run these commands there. They take no key off the server.

```sh
uid=$(sudo k3s kubectl -n ehos-system get pods -l app.kubernetes.io/name=ehos,app.kubernetes.io/component=ei --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.uid}')
```

```sh
key=/var/lib/kubelet/pods/$uid/volumes/kubernetes.io~secret/pseudonym-key/key
```

```sh
sudo cat "$key" | python3 -I -c 'import sys; sys.exit(len(sys.stdin.buffer.read().strip()) < 32)' && sudo k3s kubectl -n ehos-system create secret generic ehos-ei-pseudonym-key-by-hand --from-file=key="$key"
```

The third command makes the Secret `ehos-ei-pseudonym-key-by-hand` only if the file has a key that EHOS
can read. The role read its key when it started, and Kubernetes writes each later change of its Secret in
the file. So the file can have another key than the role uses.

If the command made the Secret, compare its key with the key that EHOS takes. Do this before the role
uses the Secret. `ehosctl ei-recipients pseudonym-key` shows the fingerprint of the key that EHOS takes. The
[installation guide](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#back-up-the-pseudonym-key-of-the-role-ei)
says how to print the fingerprint of the key in a Secret.

- **The fingerprints are the same, or EHOS has no pseudonym key yet.** Name the new Secret in the chart's
  `ei.pseudonymKey.existingSecret` with Helm. The role restarts with it, and nothing changes for the
  recipients.
- **The fingerprints are not the same.** Do not name the new Secret. The key that EHOS takes can then be only
  in the memory of the role: do as in the last case below.

If the command made no Secret, see what it says:

- **kubectl says that the Secret exists.** An earlier run of the command made it. It can have another key
  than the pods now, or none. Run the third command again with another name for the Secret. Then compare the
  key of that Secret.
- **`cat` finds no file.** The first command can have failed. Run this command:

  ```sh
  sudo k3s kubectl -n ehos-system get pods -l app.kubernetes.io/name=ehos,app.kubernetes.io/component=ei --field-selector=status.phase=Running
  ```

  If it says `No resources found`, no pod has the key. Look for the key in the
  [other places](#where-a-copy-of-the-key-can-be). If it says something else, start again with the first
  command.
- **There is no message.** The file has no key. The key can then be only in the memory of the role, and it
  goes if a pod restarts. Do not stop or restart the role. Look for the key in the
  [other places](#where-a-copy-of-the-key-can-be).

### Where a copy of the key can be

If the Secret of the role does not have the key that EHOS takes, look for the key in these places:

- each recovery kit;
- the Secret that the role used before;
- the earlier revisions of the Helm release `ehos`, if the chart made the key. Helm keeps the last 10
  revisions. If the role was on in a revision, the revision has the key that the chart's Secret had then.

The [installation guide](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#back-up-the-pseudonym-key-of-the-role-ei)
has the command that takes the key from a revision, and the one that prints the fingerprint of a key. Do
not print a whole revision: it has other secrets of EHOS.

If no copy of the key is left, [give the role a new key](ei-recipients.md#give-the-role-a-new-key).

## The keys that ehosctl replaced

ehosctl keeps each key that it replaces in a Secret of `ehos-system`. The name is the name of the old
Secret, `-replaced-` and 12 characters. ehosctl does not write over such a Secret, and does not
remove it.

A replaced key still opens the snapshots of OpenBao and the copies of the governance database from its
time. When the company keeps none of them, the installation administrator removes the Secret:

```sh
kubectl --kubeconfig ~/.ehos/office/kubeconfig --context ehos-office -n ehos-system delete secret NAME
```

## If a key is in a Secret of your own

The chart can take OpenBao's key and the key of second factors from Secrets that you made
([Keep the other keys of EHOS in Secrets of your own](install.md#keep-the-other-keys-of-ehos-in-secrets-of-your-own)).
ehosctl does not write such a Secret. If the Secret holds the key of the kit already, ehosctl says so. It does
not ask OpenBao or governance. If not, ehosctl prints a command that puts the key of the kit in that
Secret. Run it in bash or zsh. The command writes no key to a file. If the Secret is there, the command first
copies it to `<name>-before-restore`. If that copy exists already, the command stops and changes
nothing.
Do not delete the copy: it holds the key from before the first run. To run the command again, first
copy it to a Secret with another name.

Then restart what reads the key. If OpenBao is unsealed, a restart with a wrong key seals it.

```sh
kubectl --kubeconfig ~/.ehos/office/kubeconfig --context ehos-office -n ehos-system rollout restart deployment/ehos-openbao
```

```sh
kubectl --kubeconfig ~/.ehos/office/kubeconfig --context ehos-office -n ehos-system rollout restart deployment/ehos-governance
```

If another program writes that Secret from a store of your own, change the key in the store.

## Limits

- The command does not compare the kit with the data before it writes. A sealed OpenBao shows
  whether the key is right only after the restart.
- The check of the key of second factors reads one phone, the one that a person added last.
- The command writes no key to the disk of this computer or of the server. The cluster keeps its
  Secrets on the disk of the server, encrypted by k3s.
- While the command writes, no `ehosctl install`, `upgrade` or `server backup` runs, from any
  computer. If one of them runs already, the command does not change the key. Run it again when the
  other command ended. It cannot stop a person who changes the cluster with Helm. If a Secret changed after the question, ehosctl does not write to it.

## JSON

With `--json`, the command still asks its questions, on standard error. It prints one object:
`installation` and `keys`. Each entry of `keys` has `name`, `secret`, `result` and `kept`,
the Secrets that keep what ehosctl replaced. `secret` is `null` when ehosctl cannot read the name of the
Secret of the pseudonym key. If a key is not in place, the error has the same `keys`. No key and no hash
of a key is in the output.

| `result` | Meaning |
| --- | --- |
| `restored` | The key is in place, and EHOS says that it is right |
| `written` | ehosctl wrote OpenBao's key, and did not restart OpenBao |
| `unproven` | The key of second factors is in place, and nothing proves that it is right |
| `unchanged` | The key was in place already |
| `sealed` | The key is in place, and OpenBao is sealed |
| `wrong` | governance runs with the key of the kit, which does not read the phone that a person added last |
| `not-restarted` | The key is in the Secret, and the restart did not pass. The message says why |
| `not-started` | The key is in place, and OpenBao or governance did not start in time |
| `refused` | ehosctl did not write the key. The message says why |
| `declined` | You did not answer yes |

## Next steps

- [Writing the recovery kit of an installation](server-recovery-kit.md): write a new kit when the
  installation works again
- [The server under an installation](server.md)
- [Installing EHOS on a server](install.md)
