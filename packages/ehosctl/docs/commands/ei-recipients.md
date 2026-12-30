# The recipients of the role `ei`

A company can let a system outside its installation read what its production applications export,
such as Empowered Intelligence. Such a system is a recipient. It reads through the role `ei` of
EHOS, and proves itself with a key. `ehosctl ei-recipients` lists the recipients, adds and removes
them, and adds and removes their keys. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page, and
[`docs/installation-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/installation-api.md)
describes the API that the commands use.

```sh
ehosctl ei-recipients
ehosctl ei-recipients add "Empowered Intelligence" --key-file ei-key.json
ehosctl ei-recipients keys add "Empowered Intelligence" --key-file ei-key-2.json --expires-in-days 90
ehosctl ei-recipients keys remove "Empowered Intelligence" KEY
ehosctl ei-recipients remove "Empowered Intelligence"
```

## Before you start

- The installation must run the role `ei`. The installation administrator turns it on, as
  [Run the role `ei`](install.md#run-the-role-ei) says.
- You must hold the role `ehos.administrator` for the whole platform. Without it, EHOS refuses each
  command and records the refusal.
- Production data leaves the installation to a recipient. Make sure first that the data processing
  agreement of your company covers the recipient. EHOS does not check this.
- To add a recipient, the installation needs an Enterprise license that turns on the feature
  `empowered_intelligence_export`. [The license of the installation](license.md) tells how to get
  one.

## What a recipient reads

- A recipient reads each view that an application in production exports. The application decides
  what it exports: a view leaves only when its contract marks it.
- It also reads the business description of each application that exports a view. It can read each
  earlier change of the description that EHOS recorded, also from before the first view left.
- If an application marks no view, a recipient reads nothing of that application.
- Each recipient reads the same views. If an application in production starts to export a view, each
  recipient can read that view too. You cannot limit one recipient to some applications.
- EHOS puts a pseudonym in place of each identifier of a person. A recipient gets the same
  pseudonym for that person in each read. Two recipients get different ones.
- EHOS decides each read and records it.

If the Enterprise license ends, a recipient reads until its last key ends.

## Add a recipient

1. Select a path on your own computer where no file exists.
2. Run `ehosctl ei-recipients add NAME --key-file PATH`. NAME is a name that you select, such as the
   name of the system.
3. Give the file, over a private channel, to the person who connects the recipient. In Empowered
   Intelligence, that person connects the installation with this file.
4. If the installation uses its own CA, give the person the certificate of the CA too. The recipient
   must trust it before it can read. Send the SHA-256 fingerprint of the certificate over another
   channel. The installation administrator has the file, `~/.ehos/<installation>/ca.crt`.
5. Remove the key file from your computer.

`ehosctl` prints the place of the file, the id of the key, its end and the address of the role:

```text
✓ Added the recipient Empowered Intelligence with its first key.
  Key file   ei-key.json
  Key        nPzL5s0c7n0o2V4m1S8yqkq3vZ0b8uT6w1xR9dHfJkM
  Ends       15 April 2030, 10:00 UTC
  Role ei    https://ei.ehos.client.example/

! The key file is a password for the person who connects the recipient: with it, a system reads what production applications export, until its key ends.
  Give it only to that person. Then remove it from this computer. EHOS gives it one time. If you lose it, remove the key and add another one.
```

- `ehosctl` makes the file, readable only by you, before it asks EHOS for the key. It writes over no
  file. The file holds the private key, and `ehosctl` prints it nowhere else.
- `ehosctl` makes no file in a folder that its group or others can write to, or on a disk that keeps
  no permissions, as most USB sticks. EHOS then makes no key. Use your home folder.
- `ehosctl` does not look at the folders above that one. Do not use a folder inside one that others can
  write to.
- On macOS, the access list of a folder can still let another user of the computer read the file. So can
  an external disk that ignores ownership. Keep the file in your home folder.
- A key lives 365 days. `--expires-in-days` gives another number, from 1 to 365.
- If the license in force does not turn on the feature, EHOS refuses as `enterprise_required`.
- If EHOS does not answer, a key can exist that nobody has. `ehosctl` then says how to find it.
  Remove that key, and add another one.

## Give a recipient a new key

Give a recipient a new key before its key ends. A recipient has at most 2 keys that did not end, so
it can change from one to the other without a stop.

1. Run `ehosctl ei-recipients keys add NAME --key-file PATH`.
2. Give the new file to the person who connects the recipient. Then remove it from your computer.
3. When the recipient reads with the new key, remove the older key. `ehosctl` prints the command.

If the new key ends later than each key that the recipient ever had, the installation needs an
Enterprise license. If you have no license, give an `--expires-in-days` that ends no later.

If you lost the key file, do the same: remove the key, and add another one. Do not remove the
recipient. If you add it again, it gets other pseudonyms, and it cannot connect them to the ones that
it has.

## Remove a key or a recipient

```sh
ehosctl ei-recipients keys remove "Empowered Intelligence" KEY
ehosctl ei-recipients remove "Empowered Intelligence"
```

`KEY` is the id that `ehosctl ei-recipients` shows. EHOS refuses the next read with a removed key, and
the next read of a removed recipient. You cannot undo this. The recipient keeps what it read before.

`ehosctl` asks first. Give `--yes` to remove without a question. Without a terminal and without
`--yes`, `ehosctl` removes nothing. A removal needs no license.

## List the recipients

`ehosctl ei-recipients` shows each key of each recipient, with its end, and the address where the
recipients read:

```text
RECIPIENT               KEY                                          ADDED                       ENDS
Empowered Intelligence  nPzL5s0c7n0o2V4m1S8yqkq3vZ0b8uT6w1xR9dHfJkM  15 January 2030, 10:00 UTC  15 April 2030, 10:00 UTC

The recipients read at https://ei.ehos.client.example/.
```

A key that ended stays in the list as `ended`, until you remove it. If a recipient has no live key, a
line under the table says so. It also says when a new key must end without an Enterprise license, or
that a new key needs one. If the installation does not run the role, the list says so.

## See what applications export

`ehosctl ei-exports` shows each application in production, with the views that leave and the names of
the fields that leave. If a view or a field in the export document does not leave, the command gives
the reason:

```text
planning in production
Version          sha256:1a2b3c4d5e6f
State            The views below and the business description leave to each recipient
Leaves           orders: order_id, due_on
Does not leave   drafts: the view has no table

stock in production
Version          sha256:2b3c4d5e6f70
State            The deployment has no export document, so nothing of the application leaves
```

The export document of a deployment lists the views that the contracts of the application mark. The
command does not show a view without a mark. For example, a deployment has no export document in
these cases:

- No contract of the application marks a view.
- None of the marked views can leave: they have no table, or the check of the contracts refuses them.
- The version came to EHOS without its bundle, or before EHOS took export documents. Then
  [deploy](deploy.md) a new build with its bundle, and [promote](promotions.md) it.

If EHOS refused the export document, no view and no business description leaves from that environment.
The reasons say what to correct. Recipients see that the export is paused, but not the reasons.

The command needs no license.

## Show or replace the pseudonym key

EHOS remembers the fingerprint of the key that it makes pseudonyms with, and refuses every read with
another key. `ehosctl ei-recipients pseudonym-key` shows the fingerprint. It never shows the key.

If EHOS refused the last read because of another key, the command shows that key as offered. What you
do then depends on why the key changed:

- **Nobody replaced the key on purpose.** Look for the key that EHOS takes in the recovery kit, and
  in the [other places](server-restore-keys.md#where-a-copy-of-the-key-can-be). If you find it, restore
  it, and restart the role. The
  [installation guide](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#back-up-the-pseudonym-key-of-the-role-ei)
  says how. Nothing then changes for the recipients. If the role has that key again, do not accept the
  offered one, also if another person restored the key. The command shows the offered key until a
  recipient reads again.
- **A person replaced the key on purpose, for example because it leaked, or the key that EHOS takes is
  lost.** Run `ehosctl ei-recipients pseudonym-key accept FINGERPRINT`.

**`accept` gives each recipient a new pseudonym for each person.** Each recipient must then read every
view again from the start, so tell its owner. It cannot connect the new pseudonyms to the old ones.
You cannot undo this, and EHOS does not take the replaced key again. `ehosctl` asks first. Give `--yes`
to accept without a question.

After `accept`, an installation administrator writes a new recovery kit with
`ehosctl server recovery-kit` ([Writing the recovery kit of an installation](server-recovery-kit.md)).
The last kit can hold the replaced key. The new kit takes the key from the Secret of the role. First
make sure that the key there has the fingerprint that EHOS takes. The Secret can have another key, for
example because a person restored the replaced one. The
[installation guide](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#back-up-the-pseudonym-key-of-the-role-ei)
says how to print the fingerprint of a key.

EHOS does not take a key that it replaced before. If the role offers such a key:

1. If the Secret of the role holds it, restore the key that EHOS takes.
2. Restart the role. A pod can still run with the replaced key.
3. If the key that EHOS takes is lost, [give the role a new key](#give-the-role-a-new-key).

The command shows the offered key until a recipient reads again.

### Give the role a new key

Do this only in these cases:

- You must replace the key that EHOS takes, for example because it leaked.
- No copy of that key is left. First look in
  [each place that can have one](server-restore-keys.md#where-a-copy-of-the-key-can-be).

If a recipient has read, each recipient gets new pseudonyms at the end. You cannot undo this.

1. Give the role the new key. The way depends on the Secret. If EHOS uses a
   [database of your own](install.md#a-database-of-your-own-for-ehos), or a Secret of your own for its
   database, `ehosctl install` refuses. Take the second way then, and do not delete the Secret of the chart.
   - **The chart made the Secret, `ehos-ei-pseudonym-key`.** Delete it, then install the version that
     runs again. The chart keeps any value that the Secret has, so an install alone changes nothing.
     After the Secret is gone, the chart makes a new key, and the role restarts with it. If the role is
     off, the chart makes the new key when you turn the role [on](install.md#run-the-role-ei).

     ```sh
     kubectl --kubeconfig ~/.ehos/office/kubeconfig --context ehos-office -n ehos-system delete secret ehos-ei-pseudonym-key
     ```

     ```sh
     ehosctl install --installation office --version VERSION
     ```

   - **The Secret is your own, and `ei.pseudonymKey.existingSecret` names it.** The chart makes no key in
     it. Make another Secret, with a new key:

     ```sh
     openssl rand -base64 32 | kubectl --kubeconfig ~/.ehos/office/kubeconfig --context ehos-office -n ehos-system create secret generic ehos-ei-pseudonym-key-new --from-file=key=/dev/stdin
     ```

     Then name it in `ei.pseudonymKey.existingSecret` with Helm. The role restarts with the new key.

   If the install or the Helm command stops, and you roll the release back, the role gets the old key
   again. A new install keeps that key. Do this step again from its start.
2. If no recipient has read before, go to step 4. EHOS takes the new key at the first read.
3. Let a recipient read. EHOS refuses this read, and `ehosctl ei-recipients pseudonym-key` shows the new
   key as offered. Accept it with `ehosctl ei-recipients pseudonym-key accept FINGERPRINT`.
4. Write a new [recovery kit](server-recovery-kit.md). The last one does not have the new key.

## JSON

- `ehosctl ei-recipients --json` gives `recipients`, each as EHOS gives it: `id`, `name`,
  `clientId`, `address`, `pseudonymGeneration`, `lastEnd` and `keys`. Each key has a `kid`, `notAfter`
  and `addedAt`. `lastEnd` is the latest end of each key that the recipient ever had.
- `add --json` and `keys add --json` give the `recipient`, the `kid`, `notAfter` and `roleAddress`.
  `secrets` gives the place of the key file. No field gives the private key.
- `remove --json` gives the recipient as it was, and `keys remove --json` gives the key.
- `ehosctl ei-exports --json` gives `exports`, each with its `environment`, `application`,
  `deployment`, `version`, `state`, `reasons`, `views` and `notExported`. If `state` is `exported`,
  the business description of the application leaves too. No field names it.
- `pseudonym-key --json` and `accept --json` give `pinned`, `pinnedAt`, `offered`, `offeredAt` and
  `acceptable`. If the role offered another key, `pseudonym-key --json` also gives `warnings`, which say
  what to do. Read them before a script accepts a key. The `warnings` of `accept --json` first say what
  changes for the recipients, and then to write a new recovery kit.

## Next steps

- [Run the role `ei`](install.md#run-the-role-ei)
- [Back up the pseudonym key](install.md#back-up-the-pseudonym-key)
- [The license of the installation](license.md)
- [How a command answers](output.md)
