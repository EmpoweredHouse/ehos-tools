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
> steps of your own.

## Before you start

- You have the recovery kit and its passphrase
  ([Writing the recovery kit of an installation](server-recovery-kit.md)).
- The cluster of the installation runs. EHOS does not have to be installed in it
  ([If EHOS is not installed](#if-ehos-is-not-installed)).
- The tunnel is open: `ehosctl server tunnel --installation office`.
- You are at a terminal. The command asks questions there, and has no option that answers them.
- mise is on this computer. The command runs age 1.3.2, and installs it with mise if it is missing.
- If the Secret of OpenBao's key is not in the cluster, ehosctl also needs the state passphrase
  ([Give the state passphrase](server.md#give-the-state-passphrase)) and your SSH key. `--ssh-key`
  gives another key than the usual one.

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

OpenBao finds a key by its id. If the ids in the kit are not the ids that EHOS has, ehosctl does not
change OpenBao's key, and shows both sets. It still asks about the key of second factors. Do these
steps in this order:

1. Run the command that ehosctl prints. It puts the keys of the kit in the Secret.
2. Set `secrets.seal.currentKeyId` and `secrets.seal.previousKeyId` to the ids of the kit with Helm,
   in one change. Use `--set-string`. OpenBao restarts.
3. Run `ehosctl server restore-keys` again. It says whether OpenBao is unsealed, unless the key is in a
   Secret of your own.

> **Do not set the ids first.** An id with no key keeps OpenBao from starting.

If the kit has a previous key with no id, the id of the current key can be wrong. Make sure of both
ids before you set them.

If EHOS is not installed, ehosctl compares the kit with the ids that the next install gives
OpenBao. Then do step 1, and set the ids with `--set-string` when you install the Helm release
`ehos`. `ehosctl install` gives OpenBao no other ids than `ehos-1`.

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

## If EHOS is not installed

After `helm uninstall ehos`, or after an install that failed, no revision of EHOS is deployed. The
Secrets of the keys can be gone too. The command then puts the keys where the next install reads
them.

- If the last revision of Helm is an uninstall, ehosctl uses the names of the Secrets and the ids
  of that revision. If not, it uses what `ehosctl install` gives: the Secrets `ehos-openbao-seal`
  and `ehos-governance-second-factor-key`, and the id `ehos-1`.
- ehosctl makes a Secret that is missing with the labels of Helm. The next install takes the
  Secret over and keeps its key.
- ehosctl restarts nothing. If OpenBao or governance still runs, ehosctl asks it, as where EHOS
  is installed. Nothing tests the keys before EHOS starts.
- ehosctl compares the kit with the record of the last recovery kit in the cluster, and says the
  result. If a Secret holds the key that the record names and the kit holds another key, ehosctl
  refuses that key. The kit is then most likely not the last one.
- If governance still runs, because the uninstall did not end, ehosctl keeps its key first. If
  ehosctl cannot read that key, it refuses the key of second factors and names no next step. Do
  not end the uninstall before you know that key.
- If a change did not end, or failed after an uninstall, such as a rollback, ehosctl uses its
  Secrets. If they are not the Secrets of `ehosctl install`, ehosctl refuses. Run the
  `ehosctl install` that it names, which says what to do with that change.

At the end, ehosctl says the next step:

| Helm | The next step |
| --- | --- |
| No revision, or no revision that was deployed | `ehosctl install` |
| The last revision is an uninstall, with the Secrets and ids of `ehosctl install` | `ehosctl install` |
| The last revision is an uninstall, with other Secrets or ids | Roll the Helm release `ehos` back to that revision, as `ehosctl install` says |
| An uninstall did not end | End the uninstall with the command that ehosctl prints, which keeps the Secrets. Then run `ehosctl install` |

When EHOS runs again, run `ehosctl server restore-keys` again. It says whether OpenBao is unsealed,
and whether the key of second factors is right.

## The keys that ehosctl replaced

ehosctl keeps each key that it replaces in a Secret of `ehos-system`. The name is the name of the old
Secret, `-replaced-` and 12 characters. ehosctl does not write over such a Secret, and does not
remove it.

A replaced key can be the only copy of the right key. If the kit was the wrong one, EHOS can show this
late:

- An unsealed OpenBao does not test the key that ehosctl wrote. OpenBao shows a wrong key only at its
  next restart.
- If nobody has a phone, or this EHOS cannot check the key of second factors, nothing proves that key.

Do not remove a replaced key before EHOS shows that the new key is right:

- **OpenBao's key.** OpenBao restarted after ehosctl wrote the key, and is unsealed. ehosctl says so
  when it restarts OpenBao itself. If it did not restart OpenBao,
  [test the key with a restart](#test-openbaos-key-with-a-restart).
- **The key of second factors.** Run `ehosctl server restore-keys` again. It asks governance, and
  says "The key is right" when the key reads the phone that was added last. If it says anything
  else, keep the replaced key.

A replaced key also opens the snapshots of OpenBao and the copies of the governance database from its
time. When EHOS shows that the new key is right, and the company keeps none of them, the installation
administrator removes the Secret:

```sh
kubectl --kubeconfig ~/.ehos/office/kubeconfig --context ehos-office -n ehos-system delete secret NAME
```

### Test OpenBao's key with a restart

A restart stops OpenBao for a short time. If the new key is wrong, OpenBao stays sealed until you put
the right key back.

1. Make sure that the Secret of the replaced key is in the cluster. ehosctl named it when it replaced
   the key. If there is no such Secret, do not restart OpenBao, and keep the kit. The right key can
   then be only in the memory of OpenBao. Also do not restart OpenBao if a person changed the Secret
   of OpenBao's key by hand after OpenBao started, or if you kept the key of the pod in a Secret
   by hand, such as `ehos-openbao-seal-by-hand`
   ([If the Secret is not in the cluster](#if-the-secret-is-not-in-the-cluster)). This test does not
   use that Secret.
2. Restart OpenBao:

   ```sh
   kubectl --kubeconfig ~/.ehos/office/kubeconfig --context ehos-office -n ehos-system rollout restart deployment/ehos-openbao
   ```

3. Wait for OpenBao. OpenBao is ready only when it is unsealed:

   ```sh
   kubectl --kubeconfig ~/.ehos/office/kubeconfig --context ehos-office -n ehos-system rollout status deployment/ehos-openbao --timeout=3m
   ```

   If kubectl says that the deployment rolled out, OpenBao is unsealed, and the new key is right.
4. If kubectl stops after 3 minutes, find the cause before you change a Secret. Wait until the pod
   of OpenBao has run for 30 seconds or more. Then ask OpenBao whether it is sealed:

   ```sh
   kubectl --kubeconfig ~/.ehos/office/kubeconfig --context ehos-office -n ehos-system exec deployment/ehos-openbao -c openbao -- bao status -format=json
   ```

   If OpenBao is sealed, kubectl also says `command terminated with exit code 2`. Read the JSON
   above that line. Ask again after 30 seconds.
   - If both answers have `"initialized": true` and `"sealed": true`, OpenBao started and cannot
     open its data with the new key. Go to step 5.
   - If not, nothing shows that the new key is wrong. Do not change the Secret.
     `kubectl describe pod` and the log of OpenBao say why it does not start.
5. Put the replaced key back in the Secret of OpenBao's key. First choose the replaced Secret. This
   command lists the replaced Secrets of OpenBao's key:

   ```sh
   kubectl --kubeconfig ~/.ehos/office/kubeconfig --context ehos-office -n ehos-system get secrets | grep ehos-openbao-seal-replaced-
   ```

   OpenBao read its key when it started before the restart of step 2. Each run of
   `ehosctl server restore-keys` names the Secrets that it kept. Start with the first Secret that
   ehosctl named after that start. Do not choose by the age in the list: ehosctl uses a Secret again
   when it holds the same key.

   Replace `NAME` in the command below with that name, and run it:

   ```sh
   (
     unset data; set +ax
     data=$(kubectl --kubeconfig ~/.ehos/office/kubeconfig --context ehos-office -n ehos-system get secret NAME -o jsonpath='{.data}') &&
       [ -n "$data" ] && printf '[{"op":"replace","path":"/data","value":%s}]' "$data" |
       kubectl --kubeconfig ~/.ehos/office/kubeconfig --context ehos-office -n ehos-system \
         patch secret ehos-openbao-seal --type json --patch-file /dev/stdin
   )
   ```

   Then do steps 2 and 3 again. If OpenBao is unsealed then, the replaced key is the right one. Keep
   the kit, and do not put its key of OpenBao back. If OpenBao is still sealed, try the other
   replaced Secrets of OpenBao's key the same way. If no key opens the data, restore the kit of the
   installation that the data is from. Do not copy `ehos-openbao-seal-by-hand` with this command: it holds
   one field, and the command replaces all the fields.

Run the command in bash or zsh, while no `ehosctl server restore-keys` runs. It writes no key to a file. If
kubectl cannot read the replaced Secret, or it holds no key, the command changes nothing.

## If a key is in a Secret of your own

The chart can take a key from a Secret that you made
([Keep the other keys of EHOS in Secrets of your own](install.md#keep-the-other-keys-of-ehos-in-secrets-of-your-own)).
ehosctl does not write that Secret. If the Secret holds the key of the kit already, ehosctl says so. It does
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
`installation`, `installed` and `keys`. `installed` is `false` when no revision of EHOS is
deployed. Each entry of `keys` has `name`, `secret`, `result` and `kept`,
the Secrets that keep what ehosctl replaced. If a key is not in place, the error has the same `keys`. No
key and no hash of a key is in the output.

| `result` | Meaning |
| --- | --- |
| `restored` | The key is in place, and EHOS says that it is right |
| `written` | ehosctl wrote the key, and nothing read it yet. OpenBao or governance reads it when it starts |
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
