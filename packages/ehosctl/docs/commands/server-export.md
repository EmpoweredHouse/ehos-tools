# Giving an installation to another installation administrator in a file

`ehosctl server export` writes one file that holds a copy of an installation and its state
passphrase. `ehosctl server import` puts the copy on the computer of the other installation
administrator. The file is encrypted to the SSH key of that person, so you can send it by any
channel. This page is for the two installation administrators. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

```sh
ehosctl server admin key --installation office
ehosctl server export --installation office --to ehos_office_admin.pub
ehosctl server import ehos-office-2026-12-03.age
```

The three commands contact no server. `export` reads the state with OpenTofu, which needs no
cloud credential.

## Before you start

- The installation has a server on the computer that exports it.
- mise is on both computers. `export` and `import` run age 1.3.2. If mise has not installed it,
  the command installs it with mise first.
- `EHOS_STATE_PASSPHRASE` is set on the computer that exports, or its keychain holds the state
  passphrase ([Give the state passphrase](server.md#give-the-state-passphrase)).

If mise cannot install age, the command stops and shows what mise printed. If mise could not
reach a server, try again from another network. If mise is old, update it.

Before you hand an installation over, run `ehosctl doctor` on the computer that imports it. It
shows whether age is installed there. If it is not, run
`mise install aqua:FiloSottile/age@1.3.2` there first. Else the import can stop on that computer
after this one has handed the installation over.

## Make the key of the person

The person who receives the installation runs this on their computer:

```sh
ehosctl server admin key --installation office
```

If `~/.ssh/ehos_office_admin` is not there, `ssh-keygen` makes it, and asks for a passphrase of the
key. The command prints the public key file, its fingerprint, and the commands that you run with
it. The person sends you `~/.ssh/ehos_office_admin.pub`. The private key stays on their computer.

Add the person to the server with this key, as
[The installation administrators of a server](server-admin.md) says. Compare the fingerprint that
`ehosctl server admin add` prints with the one that the person sees.

## Give a copy, or hand the installation over

OpenTofu keeps the state of the server in a file on the computer that ran `ehosctl server up`. Two
copies of the state diverge. Only the owner of the state runs `ehosctl server up` and
`ehosctl server down`.

- To keep the state, give a copy:

  ```sh
  ehosctl server export --installation office --to ehos_office_admin.pub
  ```

  The person runs `ehosctl server tunnel`, but `ehosctl` refuses `up` and `down` in their copy. A
  copy is current until the next `up`. After each `up`, export it again.

- To give the state to the person, hand the installation over:

  ```sh
  ehosctl server export --installation office --to ehos_office_admin.pub --hand-over
  ```

  After this, `ehosctl` refuses `up` and `down` on your computer. The person owns the state.

The command writes `ehos-office-<date>.age` in this directory, readable by you alone. `--output`
gives another path. The command does not write over a file unless you give `--force`. Give `--to`
again for each person who may open the file. `--to` takes a `.pub` file or the line of the key.
A value that does not start with the type of a key, such as `ssh-ed25519`, is a file. If the
file is not there, the command says so. age encrypts only to an `ssh-ed25519` key.

`--passphrase`, in place of `--to`, encrypts the file with a passphrase. age asks for it at the
terminal. If you give none, age makes one and prints it. Run the command at a terminal, and do not
redirect its output: the passphrase can be in it. If you redirect the output, the command refuses
and writes nothing. With `--json`, age asks on standard error, and the same rule applies to
standard error ([JSON](#json)). Tell the person the passphrase by another channel than the file.

For the recovery kit of the company that owns the installation, use
[`ehosctl server recovery-kit`](server-recovery-kit.md). Its file also holds the keys of the
installation.

Before it writes the file, `export` reads the server from the state with the state passphrase. If
the passphrase does not open the state, or the state has no server, the command writes nothing.

`export --hand-over` refuses while a `server up`, `down`, `adopt`, `allow`, `admin remove`, `tunnel`,
`recovery-kit`, `restore-keys` or `import` of the installation runs on this computer. While the export runs, those commands
refuse. When the other command has finished, run your command again. Each of these commands
holds the file `~/.ehos/<installation>.lock` while it runs. If a command stopped, the next
command removes its lock file.

If the lock file stays but no `ehosctl` runs, the refusal names the files to remove. This can
occur after a restart of the computer. Remove the files, and then run the command again.

An earlier version of `ehosctl` does not hold this lock. Do not run `up`, `down`, `adopt`,
`tunnel` or `import` of an earlier version while the export runs.

If a command stopped before it ended, end its work, and then run the export again:

- If `up` stopped, run the same `ehosctl server up` again. An `up` with other options can change
  the addresses that the server admits on SSH.
- If `down` stopped, run `ehosctl server down` for the installation again. Then the installation
  has no server, and `export` writes nothing.
- If `adopt` stopped, delete `~/.ehos/<installation>/adopt.tfstate` if it is there: it holds the
  state in plain text. Then move `~/.ehos/<installation>/` aside, and run the same
  `ehosctl server adopt` again.

`export --hand-over` refuses while the lock file of OpenTofu is in the folder, which a command
that stopped while OpenTofu applied a change leaves. The lock file does not say which command left
it, so the refusal gives the step for each of the three commands.

> **The file holds the state passphrase.** Anyone who opens it can change or remove the server.
> With `--to`, only the private key of each person that
> `--to` gives opens the file. If one of those keys leaks, the file opens for whoever has it.
> Remove the file from this computer, and from the channel that it went by, when the person has
> imported it.
>
> With `--passphrase`, anyone who knows the passphrase opens the file. Send the file only to the person, and remove it when they have imported it. Tell the
> passphrase by another channel than the file.

## What the file holds

The file holds the files of `~/.ehos/office/`, the state passphrase, and a manifest: the
installation, who exported it, when, and whether it is a hand-over. The copy leaves out what the
next commands of the person write again, and what holds a credential of this computer:

- `tofu/`, the working directory of OpenTofu, with its providers.
- `kubeconfig`, which holds the certificate of this computer.
- The files of the tunnel, `tunnel.*`.
- `backups/`, the copies of the database of EHOS that `ehosctl server backup` wrote. They stay on
  this computer.
- `recovery-kits/`, the files that `ehosctl server recovery-kit` wrote. They hold the keys of the
  installation.
- What a command that stopped can leave: `adopt.tfstate` and `adopt.tfplan`, a plan
  (`*.tfplan`), the lock file of OpenTofu (`.terraform.tfstate.lock.info`), and a directory
  `.<file>.<random>.tmp` of a write that did not finish.

`export` makes the copy in memory and gives it to age through a named pipe. `import` reads what age
opens in the same way. Neither command writes the unencrypted archive to the disk. After age opens
the file, `import` writes the files of the installation to `~/.ehos/office/`.

A copy holds at most 64 MiB and 1000 files, and one of them is the manifest that `export` adds.
`installation.json` and `server.tfvars.json` hold at most
1 MiB each. If the installation passes a limit, `export` writes no file, and says which limit it is.
Move the files that do not belong to the installation out of the directory, then run `export` again.
`export` also refuses each other thing that `import` refuses, such as a file named `Kubeconfig`.

## Import the file

The person runs this on their computer:

```sh
ehosctl server import ehos-office-2026-12-03.age
```

The command opens the file with each `~/.ssh/ehos_<name>_admin`, or with the key that `--ssh-key`
gives. A file with a passphrase opens with the passphrase that age asks for. The copy goes to
`~/.ehos/office`, readable by the person alone. The command keeps the state passphrase in macOS's
keychain, or in the Secret Service on Linux when `secret-tool` is installed. `ehosctl server` reads
it from there when `EHOS_STATE_PASSPHRASE` is not set. If the variable is set and the keychain keeps
another passphrase for the installation, `ehosctl server` uses the variable, and says so: to compare
them, it reads the keychain also when the variable is set. If the computer has no keychain that
`ehosctl` can use, or the command cannot read it, the command says how to read the passphrase from
the file. It then writes nothing to the keychain. If the copy holds no passphrase, the command says
to ask the person who exported it.

The keychain can have another passphrase for that name when the computer has no folder of the
installation. This occurs after you remove or move the folder. The command then keeps that
passphrase apart, under the name `office.before-import-<time>`, before it writes the one of the
copy. It prints how to read that passphrase with the tool of the system, and how to remove it.
Remove it only if no folder that you moved, no copy of that installation and no backup of its
database needs it. If the keychain cannot keep it apart, the command imports the copy, and does not
write over that passphrase. It then says how to read the passphrase of the copy from the file.

On Linux, unlock the keyring before you import. If you dismiss the question that unlocks it,
`ehosctl` can read the keyring as one that has no passphrase for the name. The import can then write
over that passphrase.

If the computer has an installation of that name, the command imports nothing. With `--force`, it
moves the one there to `~/.ehos/office.before-import-<time>`, and imports the copy. Before it moves
the folder, it keeps the state passphrase that the keychain has for `office` under the name of the
new folder. If the command cannot read the keychain, the keychain cannot keep the passphrase, or
that folder exists, the command moves nothing. The command prints how to read that passphrase with
the tool of the system, and how to remove it. No ehosctl command removes it. `ehosctl` cannot check
that the passphrase opens the moved folder. The keychain can have had it for another folder that you
moved before. Remove it when you remove the moved folder, and only if no other folder, copy or
backup of its database needs it. If the copy cannot be written, the command puts the installation
that was there back. If the keychain keeps the same passphrase under the name of the installation,
the command prints how to remove the copy that it kept. Otherwise, as when another import wrote
there, it prints how to read the copy. Keep the copy. If `ehosctl server` cannot open the
installation, set `EHOS_STATE_PASSPHRASE` to it. If the command cannot put the installation back, it
prints where the installation is, and how to read the passphrase. Move the folder back to
`~/.ehos/office` when nothing else is there. Keep the passphrase until `ehosctl server` opens the
installation there with `EHOS_STATE_PASSPHRASE` not set. An import of that name by an earlier
version of `ehosctl` can write over the passphrase under its own name. The command prints each of
these commands only if it is safe to paste into a shell. Otherwise it prints only the name under
which the keychain keeps the passphrase.

`import` also opens a recovery kit. It writes the copy of the installation in the same way, and
writes no key. It then says to keep the file, because the file holds the keys
([Open the kit](server-recovery-kit.md#open-the-kit)).

The keychain keeps the passphrase after `ehosctl server down`, because `up` makes the server again
from the folder. If `down` used that passphrase, it prints the command that removes it. A folder
that you moved, or a backup of its database, can need the passphrase. If none does, remove it when
you remove the folder. Do not run that command after you import the installation again: it then
removes the passphrase of that import. If the folder holds no state and the keychain keeps a
passphrase for its name, that passphrase is from a folder that was removed or moved. `ehosctl server
up` and `ehosctl server adopt` then refuse to write a state with it. Set `EHOS_STATE_PASSPHRASE` to
a new passphrase. If no folder that you moved and no backup of its database uses the old passphrase,
remove it with the command that they print. If the variable is set to another passphrase, a command
uses the variable, warns, and prints that command. If the folder holds only backups of the database,
or a backup or a copy of a state, or `ehosctl` cannot read the folder, the commands refuse or warn,
and say to keep the passphrase. `ehosctl server down` refuses each folder with no state.

The command reads the file as a file from another person. It imports nothing when the copy holds:

- a path outside the directory of the installation, or a path with a `.` or an empty segment;
- a link, or a file that is not a regular file;
- a file that `export` leaves out, in any case of its letters. The lock file of OpenTofu is the
  exception, as are `backups/` and `recovery-kits/`: `import` leaves them out of the copy that it
  writes;
- `installation.json`, `server.tfvars.json` or `terraform.tfstate` in other letters than `export`
  writes them. In this check and the one before it, `import` compares names as a file system that
  ignores case does, such as those of macOS. For them, `inſtallation.json` is `installation.json`;
- a state passphrase with a NUL character, which no state passphrase can have;
- more than 64 MiB, or more than 1000 files. A folder of an installation without `tofu/` is less
  than 1 MB. The backups that an earlier version of `ehosctl` exported count too. If they pass a
  limit, export again with this version, which leaves them out. After a hand-over, export a copy
  without `--hand-over`. The person who imports it then [takes the state over](#take-the-state-over).

The command then prints the next commands:

- After a hand-over, an `allow` that admits the addresses of the person on SSH, then a `tunnel`
  that writes a kubeconfig with a certificate of their own.
- For a copy, a `tunnel` alone. The person sends their public IPv4 address to the owner of the
  state, whose `allow` admits it.

The copy records the key that the person logs in with, so the next commands need no `--ssh-key`.
The copy records one of these keys:

- The key that `--ssh-key` gives, if it gives one key.
- The one key in `~/.ssh` that opened the file, if `~/.ssh` has one key and `--ssh-key` gives none.
- `ehos_office_admin`, if `--ssh-key` gives several keys or `~/.ssh` has several keys, and it is one
  of them.
- `~/.ssh/ehos_office_admin`, if the file has a passphrase, `--ssh-key` gives no key, and
  `~/.ssh` has it.

For a file with a passphrase, the copy records a key that `--ssh-key` gives only if the key is a
file on this computer.

Otherwise the copy records no key, and the `tunnel` command gives `--ssh-key`. For several keys, it
says `KEY` and lists the keys that it can be. For a file with a passphrase and no `--ssh-key`, it
names `~/.ssh/ehos_office_admin`. Otherwise it says `KEY`.

The copy does not record the sender as the administrator who logs in. The first `tunnel` finds who
the person is from the line of their key on the server.

`import` refuses while another `ehosctl server` command of the same installation runs on this
computer, such as `up`, `tunnel` or `export --hand-over`. It then moves nothing and imports
nothing. When the other command has finished, run `import` again. `import` holds the lock file
`~/.ehos/<installation>.lock` after age opens the file, until the copy is in its place. An earlier
version of `ehosctl` does not hold this lock. Do not run an import of an earlier version while
another import of the same installation runs. With `--force`, each can write over the state
passphrase that the other keeps in the keychain. The keychain can then keep no copy of the
passphrase of one installation.

## Take the state over

If the owner of the state cannot run `up` or `down` any more, a copy can take the state over:

```sh
ehosctl server up --installation office --force
```

`--force` removes the mark of the copy before anything changes. This copy then owns the state, and
every other copy is stale. Do this only when the owner agrees, or when no owner is left.

## Limits

- The file cannot go to standard output. Write it to a file, and put that file in a password
  manager.
- A copy does not follow the state. After each `up`, the owner exports it again.
- The marks protect against a mistake, not against a person: `--force` takes the state over.
- The file does not prove who sent it. Anyone with your public key can make a file that opens with
  your key, and its "Exported by" is what that person wrote. If that value or the time of the
  export holds a character that a terminal acts on, the command shows it as "not known". Import a
  file only when you know where it came from.

## JSON

With `--json`, `export` prints the installation, the file, whether it is a hand-over, and who may
open it: the fingerprint of each key, or `passphrase`. With `--passphrase`, age asks for the
passphrase on standard error, which must be a terminal. Standard output holds only the JSON, so you
can redirect it.

`import` prints the installation, the
directory, whether it owns the state, the directory that it kept aside, who exported it and when,
and the keychain that keeps the state passphrase. `recovery_kit` is true when the file is a
[recovery kit](server-recovery-kit.md). `kept_state_passphrase_as` is the name under which the
keychain keeps an earlier passphrase apart. That is the passphrase that the keychain had for the
name before the import. The field is null when the command kept no passphrase apart. If
`state_passphrase_kept_in` is null, the command did not keep the passphrase of the copy, and the
keychain can have another one for the name. Set `EHOS_STATE_PASSPHRASE` for the commands of `ehosctl
server`. Neither prints a secret.

## Next steps

- [Handing an installation to another installation administrator](server-handover.md)
- [The installation administrators of a server](server-admin.md)
- [The server under an installation](server.md)

## Background

- [T-45](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0045-ehosctl-hands-an-installation-over-in-an-age-file-encrypted-to-the-receiver-s-ssh-key-and-a-copy-that-does-not-own-the-state-refuses-up-and-down.md):
  the file, the keychain, and the copy that does not own the state.
- [T-47](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0047-ehosctl-server-up-down-adopt-and-export-hand-over-hold-a-lock-of-the-installation-and-refuse-while-another-holds-it.md):
  the lock of the installation.
- [T-54](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0054-ehosctl-server-tunnel-and-server-import-hold-the-installation-s-lock-too.md):
  `tunnel` and `import` hold the lock too.
