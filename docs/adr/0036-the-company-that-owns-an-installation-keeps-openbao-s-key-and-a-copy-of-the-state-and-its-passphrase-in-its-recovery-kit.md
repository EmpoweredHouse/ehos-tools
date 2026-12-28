---
status: accepted
date: 2026-11-29
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1249; EmpoweredHouse/eh-os#1974]
---

# T-36 · The company that owns an installation keeps OpenBao's key, and a copy of the state and its passphrase, in its recovery kit; amends T-30's keepers

Amended by [T-64](0064-the-recovery-kit-is-one-age-file-of-format-2-that-holds-the-keys-of-the-installation-and-the-cluster-records-their-hashes.md): one command, `ehosctl server recovery-kit`, writes the kit as one encrypted file, which also holds the key of second factors, and the cluster records the hash of each key in it.

## Context and problem statement

[T-30](0030-a-command-that-makes-or-keeps-a-secret-says-where-it-is-what-a-leak-or-a-loss-does-and-who-keeps-it.md)
gives each kind of secret one keeper, and each keeper one sentence that every command prints. It
puts four kinds under the keeper "Shared", the password manager that the installation
administrators share: the state passphrase, the copy of the encrypted state, the shared SSH key and
OpenBao's key.

eh-os's [D-208](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0208-the-company-that-owns-an-installation-owns-its-cloud-account-keeps-a-recovery-kit-and-with-no-administrator-left-gets-in-through-the-provider.md)
adds a person T-30 did not name: the company that owns the installation. It keeps a recovery kit
apart from the installation administrators, so that it can change the server when none of them is
left. eh-os's installation guide now says what the kit holds
([The recovery kit](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#the-recovery-kit)):

- the state passphrase and a copy of the installation's folder, which the installation
  administrators also keep, so that one of them can restore the installation;
- the backup of OpenBao's key, which the installation administrators no longer share: with the key
  and a snapshot of OpenBao, a person who left reads every secret, and `ehosctl` cannot rotate the
  key yet ([eh-os#1115](https://github.com/EmpoweredHouse/eh-os/issues/1115)).

The commands still print T-30's sentence. `ehosctl install` tells the person to put OpenBao's key
in the shared password manager, which the guide now says not to do
([#1249](https://github.com/EmpoweredHouse/ehos-tools/issues/1249)). `ehosctl server up` names only
the shared password manager for the state and its passphrase, with no word of the recovery kit: the
real run of eh-os's recovery on GCP showed it
([eh-os#1974](https://github.com/EmpoweredHouse/eh-os/issues/1974)). A person who reads the output
and not the guide leaves the company without a way back in.

## Decision drivers

1. **The output and the guide say the same thing**, at the moment the secret is made (T-30's
   driver 2).
2. **OpenBao's key leaves the shared password manager**, so that a person who leaves takes no
   copy of it.
3. **The state stays where an installation administrator restores it from**, as the guide's
   "Share an installation" keeps it, until the state is shared and locked
   ([eh-os#251](https://github.com/EmpoweredHouse/eh-os/issues/251)).
4. **One sentence per keeper, one keeper per kind**, as T-30 decided: no kind gets words of its
   own for who keeps it.

## Considered options

1. **Two new keepers**: "Shared and the owner" for the state passphrase and the copy of the
   state, and "The owner" for OpenBao's key
2. **One new keeper, "The owner"**, for all three kinds
3. **Keep T-30's keepers**, and add the recovery kit to each kind's `note`

## Decision outcome

Chosen option: **"Two new keepers"**, because it is the only option that keeps the state where an
installation administrator restores it from (driver 3) and takes OpenBao's key out of the shared
password manager (driver 2), with one sentence per keeper (driver 4).

T-30's table of keepers changes in two rows, and gets one more:

| Keeper | What the warning tells the person | Kinds |
| --- | --- | --- |
| Shared | Keep it in the password manager that the installation administrators share | the shared SSH key |
| Shared and the owner | Keep it in the password manager that the installation administrators share, and give a copy to the recovery kit of the company that owns the installation | the state passphrase, the copy of the encrypted state |
| The owner | Give it to the recovery kit of the company that owns the installation. Do not keep it in the password manager that the installation administrators share | OpenBao's key (away from its snapshots, as before) |

The keeper's sentence still comes before the kind's `note` and the link to the guide. The warning
that `down` gives about the folder it keeps names the recovery kit too. The keepers
in `EhosPlatform.Secret` are `:shared_and_owner` and `:owner`, and a `--json` result names them
`shared_and_owner` and `owner`. The rest of T-30 holds: when a warning is given, how a run finds
that a secret is new, and how the list travels in a report.

The keeper "Shared" keeps only the shared SSH key, which eh-os's D-199 replaces with a key for each
installation administrator.

### Consequences

- Good, because `up`, `down` and `install` now say what the guide and `ehosctl server handover`
  say, and a person who reads only the output gives the company its recovery kit.
- Good, because OpenBao's key is no longer in a place that each installation administrator,
  present or past, can read.
- Bad, because the warnings of the state and its passphrase get longer by one clause. Mitigation:
  they are given only on an `up` that changed the server (T-30).
- Bad, because an installation made before this record has OpenBao's key in the shared password
  manager, and no command moves it. Mitigation: the mark that `config.json` keeps for the warning
  of OpenBao's key gets a new name, `openbao_key_owner`, so `install` and `upgrade` give the new
  warning once on a machine that T-30's mark, `openbao_key`, made quiet. The guide's "Share an
  installation" and `ehosctl server handover` say to move the key to the recovery kit.
- Bad, because the company must keep the copy of the state current, which no command checks: an
  old copy makes the company's `up` act on an old state, which can make a second server. `up`
  refuses a plan that removes or replaces a resource, but not one that makes one. Mitigation: the
  guide says to check the date of the copy against the audit log of the cloud account before that
  `up`, and to get in without the copy when it is old
  ([eh-os#1967](https://github.com/EmpoweredHouse/eh-os/issues/1967)).
- Neutral: a `--json` result that gave `shared` for these three kinds now gives
  `shared_and_owner` or `owner`. `server` and `install` have no `--json`, so no command's result
  changes today.

### Confirmation

- `EhosPlatform.SecretTest` asserts the keeper of each kind, and the warning of the state
  passphrase, the copy of the state and OpenBao's key, with the new sentences.
- `EhosPlatform.SecretTest` asserts that each keeper with a sentence gives it: "Shared" for the
  shared SSH key.
- `Ehosctl.ServerTest` and `Ehosctl.InstallTest`, where they compare the output of `up` and
  `install`, assert the new sentences. `Ehosctl.InstallTest` asserts that a machine with T-30's
  mark is warned once more, and keeps the new mark.
- `EhosPlatform.ServerTest` asserts that the warning of `down` names the recovery kit.

## Pros and cons of the options

### Two new keepers

- Good, because each kind says where it goes, with words shared by each kind of the same keeper.
- Bad, because the list of keepers grows from six to eight.

### One new keeper, "The owner", for all three kinds

- Good, because the list grows by one keeper only.
- Bad, because the state and its passphrase leave the shared password manager, and an installation
  administrator whose workstation is lost has no copy to restore from: the guide's "Share an
  installation" would be wrong.

### Keep T-30's keepers, and add the recovery kit to each kind's note

- Good, because no keeper changes, and no record is needed.
- Bad, because OpenBao's key keeps the sentence "Keep it in the password manager that the
  installation administrators share", which the guide now forbids, and a note after it would
  contradict it.
- Bad, because the same words for the recovery kit would be repeated in three notes, which T-30
  chose one list of keepers to avoid.

## More information

- Decided under [#1249](https://github.com/EmpoweredHouse/ehos-tools/issues/1249), with the gap
  that the real run of [eh-os#1974](https://github.com/EmpoweredHouse/eh-os/issues/1974) found for
  the state. Accepted by Emil on 29 November 2026.
- Related: eh-os's
  [D-208](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0208-the-company-that-owns-an-installation-owns-its-cloud-account-keeps-a-recovery-kit-and-with-no-administrator-left-gets-in-through-the-provider.md)
  (the owner and the recovery kit), and
  [D-199](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0199-each-installation-administrator-reaches-the-server-with-an-ssh-key-of-their-own-and-the-cluster-with-a-certificate-of-their-own-that-lasts-hours-and-k3s-s-admin-file-never-leaves-the-server.md)
  (a key for each installation administrator).
- Revisit when the state is shared and locked
  ([eh-os#251](https://github.com/EmpoweredHouse/eh-os/issues/251)), as T-30 says, or when
  `ehosctl` can rotate OpenBao's key ([eh-os#1115](https://github.com/EmpoweredHouse/eh-os/issues/1115)).
