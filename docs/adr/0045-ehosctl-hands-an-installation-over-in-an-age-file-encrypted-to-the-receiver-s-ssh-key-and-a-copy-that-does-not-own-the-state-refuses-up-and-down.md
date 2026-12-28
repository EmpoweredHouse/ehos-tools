---
status: accepted
date: 2026-12-03
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1105]
---

# T-45 · `ehosctl` hands an installation over in an age file encrypted to the receiver's SSH key, with the state passphrase inside, which `import` keeps in the system's keychain; an export is a copy unless `--hand-over`, and a copy that does not own the state refuses `up`, `down` and `adopt`

Amended by [T-64](0064-the-recovery-kit-is-one-age-file-of-format-2-that-holds-the-keys-of-the-installation-and-the-cluster-records-their-hashes.md): a recovery kit is a file of format 2, with the keys of the installation, and `import` opens it, writes no key and says to keep it; an export stays format 1.

## Context and problem statement

An installation administrator who gives an installation to another one, or shares it with one,
copies `~/.ehos/<installation>/` and the state passphrase by hand: `ehosctl server handover` prints
a `tar` line with three `--exclude`s, and the 1Password commands that put the copy and the
passphrase in a shared vault, and eh-os's installation guide says the same in
[Share an installation with another installation administrator](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#share-an-installation-with-another-installation-administrator).
The copy is a `tar.gz` that only the password manager protects, the passphrase travels apart from
it, and the receiver unpacks it with another line. Issue
[#1105](https://github.com/EmpoweredHouse/ehos-tools/issues/1105) asks for one command on each
side.

Three facts shape the answer. Nobody hands over an SSH key since
[eh-os D-199](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0199-each-installation-administrator-reaches-the-server-with-an-ssh-key-of-their-own-and-the-cluster-with-a-certificate-of-their-own-that-lasts-hours-and-k3s-s-admin-file-never-leaves-the-server.md):
the receiver makes a key of their own, `~/.ssh/ehos_<installation>_admin`, and sends its public
half, which the giver adds with `ehosctl server admin add`. `ehosctl` cannot read a password typed
at a terminal: it is a release without a shell, with no `:io.get_password/0`
(`Ehosctl.SecretInput`), though it can give the terminal to a program it runs
(`Ehosctl.Runner.foreground/3`). And until the state is shared and locked
([eh-os#251](https://github.com/EmpoweredHouse/eh-os/issues/251)), two copies of the state diverge,
and an `up` or a `down` from a copy that is not the owner's can make a second server or remove
resources. Today nothing but a sentence stops that, and `handover` tells every receiver to run
`up`, a person who only shares the installation too.

## Decision drivers

1. Nothing secret travels unencrypted, and in the common case nothing secret travels at all
   outside the file: no second channel for a passphrase.
2. One command on each side, a path and a name the person chooses, and nothing overwritten.
3. No cryptography written here: a standard, reviewed tool and an open format, which the receiver
   can open without `ehosctl`.
4. The copy that does not own the state cannot change the server by mistake.
5. A copy for the recovery kit of the company that owns the installation
   ([T-36](0036-the-company-that-owns-an-installation-keeps-openbao-s-key-and-a-copy-of-the-state-and-its-passphrase-in-its-recovery-kit.md))
   is made the same way, and takes nothing away from the person who makes it.

## Considered options

For the file:

1. **An [age](https://age-encryption.org/v1) file, made by the `age` program pinned through
   mise**, encrypted to the receiver's SSH public key, or with a passphrase `age` asks for itself.
2. **The age format written in Elixir.**
3. **A format of our own, with a passphrase only** (PBKDF2 and AES-GCM from `:crypto`).
4. **No encryption of our own**, a `tar.gz` that the password manager protects, as today.

For the state passphrase on the receiver's workstation:

1. **The system's keychain**, read when `EHOS_STATE_PASSPHRASE` is not set.
2. **A file readable by its owner alone**, in the installation's folder.
3. **Printed once**, for the person to put in their password manager.
4. **Not in the file**: it travels apart, as today.

For who owns the state:

1. **An export is a copy; `--hand-over` hands the state over**, and a copy that does not own the
   state refuses `up`, `down` and `adopt` without `--force`.
2. **Every export hands the state over.**
3. **No mark**: the commands say who owns the state, and refuse nothing.

## Decision outcome

Chosen: **an age file made by `age` through mise**, **the system's keychain**, and **an export is a
copy unless `--hand-over`**, because together they are the only choice that sends one file and
nothing else (drivers 1 and 2), writes no cryptography (driver 3), and stops a copy that does not
own the state before it changes the server (drivers 4 and 5).

The commands, each on one plane:

- `ehosctl server admin key --installation NAME` (local) makes `~/.ssh/ehos_<name>_admin` with
  `ssh-keygen -t ed25519` at the person's terminal, if it is not there, and prints the public key
  and its fingerprint to send.
- `ehosctl server export --installation NAME (--to KEY… | --passphrase) [--hand-over]
  [--output PATH] [--force]` (local) checks that the passphrase opens the state (`tofu output`),
  and writes `./ehos-<name>-<date>.age`, or `PATH`, readable by its
  owner alone. It never writes over a file without `--force`. `--to` takes a `.pub` file or a key
  line of type `ssh-ed25519`, and may be given more than once; `--passphrase` gives `age -p` the terminal, where an empty
  answer makes `age` generate a passphrase and print it.
- `ehosctl server import FILE [--ssh-key PATH] [--force]` (local) opens the file with the key it is
  given or each `~/.ssh/ehos_*_admin`, or with the passphrase `age` asks for, unpacks it beside
  `~/.ehos/<name>` and renames it into place, refuses an installation of that name unless
  `--force`, keeps the passphrase in the keychain, and prints the next commands for an owner or for
  a copy.

The file is age's, version 1, unarmored. Inside is a `tar.gz` of `~/.ehos/<name>/` without
`tofu/`, `tunnel.*` and `kubeconfig`, which the next commands write again, and which `import`
refuses in a file, and
`ehos-export.json`: `format` (1), `installation`, `state_passphrase`, `owner`, `exported_at`,
`exported_by` and the `ehosctl` version. OpenBao's key is not in it: the receiver reads it from the
cluster, and the copy outside the server belongs to the recovery kit.

`installation.json`, `EhosPlatform.Server`'s record, takes the mark: `"owner": false` on a copy,
and `"handed_over": {"at": …, "to": [fingerprints]}` on the giver's copy after `--hand-over`.
`EhosPlatform.Server.up/1` and `down/1` refuse either mark unless given `force: true`, which
takes the state over, and say who owns the state. `adopt/1` refuses any folder that holds a record
already, so it refuses a copy, with or without `--force`.

### Consequences

- Good, because the receiver sends one public key, which they need anyway for `admin add`, over any
  channel, and receives one file that only their key opens.
- Good, because `age` reads the passphrase and the SSH key's own passphrase at the terminal itself,
  so `ehosctl` never holds a typed secret.
- Good, because the file opens without `ehosctl`: `age -d -i ~/.ssh/ehos_<name>_admin FILE | tar
  xz`.
- Good, because a copy for the recovery kit or for a second administrator cannot run `up`, which
  would replace the addresses SSH admits from (`ssh_from` is one list that each `up` replaces) or
  make a second server.
- Bad, because `ehosctl` runs one more program. Mitigation: mise installs it, as it installs `tofu`
  ([T-13](0013-ehosctl-runs-the-platform-plane-s-tools-pinned-through-mise-and-keeps-an-installation-s-server-under-the-name-its-governed-commands-use.md)),
  pinned in `EhosPlatform.Tools` apart from the tools `server up` needs, so `ehosctl doctor`
  does not ask for it. The pin is moved by hand, as OpenTofu's is.
- Bad, because a key on a hardware token (`sk-ssh-ed25519`) is not an age recipient, and
  `export` refuses an `ssh-rsa` key, which age takes, so that every key is of the one type
  `admin key` makes. Mitigation: `--passphrase`, and `admin key` makes a plain ed25519 key.
- Bad, because the file cannot go to standard output, to a pipe into `op document create -`:
  `ehosctl` writes its standard output as text, which would change the bytes of the file, and
  under `--passphrase` `age` runs under `script`, whose output is the terminal. The person writes
  a file, and gives its path to `op`.
- Bad, because `age -o` writes over a file without asking. Mitigation: `export` writes to a new
  file of its own and renames it only when `age` succeeded and `--force` allows it.
- Bad, because the keychain is new for the state passphrase: `up`, `down`, `tunnel` and the others
  read it when the variable is not set, and on Linux without `secret-tool` nothing is kept and the
  variable stays the way. The variable always wins.
- Bad, because the marks change `ehos_platform`, so eh-os's tooling takes them with the pin of the
  next `ehos_platform` release.
- Neutral: the marks protect against a mistake, not against a person: `--force`, or editing
  `installation.json`, passes them. eh-os#251 replaces them with a lock.
- Neutral: T-30's keepers do not change. The passphrase is still "shared and the owner"; the
  keychain is where one workstation keeps its copy, as T-08 keeps a refresh token.

### Confirmation

- A round trip in `packages/ehosctl`'s tests, with a mock of the runner in place of `age`, since no
  test runs mise: `export` of an invented installation in one home, `import` in another, gives the
  same files but the three left out, with modes `0700` and `0600`; a second `import` refuses. The
  pull request that adds the commands runs the same round trip once with the real `age`, from a
  built binary, and a file encrypted to another key does not open.
- `EhosPlatform.Tools`'s doctest lists `age`.
- `EhosPlatform.Server`'s tests: `up` and `down` refuse a folder marked `owner: false` or
  `handed_over`, and pass it with `force: true`.
- `Ehosctl.ServerHandover`'s tests: no command in its sections holds `tar` or `op document`, and a
  receiver of a copy is not told to run `up`.

## Pros and cons of the options

### The file: age through mise

- Good, because it meets every driver, and the receiver's key is the one D-199 already gives them.
- Bad, because it is one more program to fetch, and `--passphrase` needs a terminal.

### The file: age written in Elixir

- Good, because `ehosctl` needs no other program.
- Bad, because OTP has no scrypt, so no passphrase file that `age` reads, and no bcrypt-pbkdf, so
  no SSH key that has a passphrase; the Ed25519 to X25519 map and HKDF would be written here. The
  one library on hex.pm, `age` 0.1.0 (2023), does X25519 only, through a NIF.

### The file: a format of our own with a passphrase

- Good, because `:crypto` has all it needs.
- Bad, because `ehosctl` cannot read the passphrase at the terminal, so it comes through a pipe or
  a file, and it is a second secret on a second channel; only `ehosctl` opens the file.

### The file: no encryption of our own

- Good, because nothing changes.
- Bad, because the copy is as safe as each place it passes through, and the passphrase still
  travels apart.

### The passphrase: the system's keychain

- Good, because the receiver never sees or pastes it, and `ehosctl` already keeps a secret there
  ([T-08](0008-ehosctl-keeps-a-sign-in-s-refresh-token-in-the-system-s-keychain-else-a-file-only-the-user-reads-and-renews-under-a-lock.md)).
- Bad, because every command of `ehosctl server` that reads the passphrase changes.

### The passphrase: a file beside the state

- Good, because it is the simplest.
- Bad, because the key then lies beside the state it encrypts, in every copy and backup of the
  folder.

### The passphrase: printed once

- Good, because no command changes.
- Bad, because the secret stays in the terminal's scrollback.

### The passphrase: not in the file

- Bad, because it is two things to send, on two channels, which is what #1105 asks to end.

### Who owns the state: a copy unless `--hand-over`

- Good, because a copy for the recovery kit takes nothing away from its maker, and a co-administrator
  cannot run `up` by mistake.
- Bad, because a mark in `installation.json` that `ehos_platform` reads, and a `--force` for the
  day the owner's workstation is lost.

### Who owns the state: every export hands it over

- Bad, because a copy for the recovery kit would lock its maker out.

### Who owns the state: no mark

- Bad, because only a sentence stands between an old copy and a second server.

## More information

Decided under [#1105](https://github.com/EmpoweredHouse/ehos-tools/issues/1105).

Revisit when eh-os#251 gives the state a shared, locked backend: the copy then holds no state, and
the marks give way to the lock. Revisit the file if `age` stops reading SSH keys, or if OTP gains
scrypt and the Ed25519 to X25519 map.
