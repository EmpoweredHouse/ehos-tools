---
status: accepted
date: 2026-11-29
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1250]
---

# T-37 · The cluster pulls with the token of a machine account, which the installation administrators share and the recovery kit holds; amends T-30's keeper of the pull credential

## Context and problem statement

[T-30](0030-a-command-that-makes-or-keeps-a-secret-says-where-it-is-what-a-leak-or-a-loss-does-and-who-keeps-it.md)
puts the pull credential, the token that `ehosctl install` puts into the cluster, under the keeper
"Own": "Keep it to yourself. Do not share it." The token then was each person's own classic token,
and `ehosctl server handover` told the person who takes over to make one and run `install` with
it.

eh-os's installation guide now says the opposite
([A token for the cluster](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#a-token-for-the-cluster)).
The cluster pulls with the token of a machine account that sees only the packages of the
installation. The installation administrators share that token, and the recovery kit of the company
that owns the installation holds it with the sign-in of the account
([T-36](0036-the-company-that-owns-an-installation-keeps-openbao-s-key-and-a-copy-of-the-state-and-its-passphrase-in-its-recovery-kit.md),
eh-os's D-208). A person's own token reads every package that person sees, and the cluster loses it,
or keeps it, when the person leaves.

`install` and `handover` still say "Own"
([#1250](https://github.com/EmpoweredHouse/ehos-tools/issues/1250)), so a person who reads the
output and not the guide puts their own token into the cluster.

## Decision drivers

1. **The output and the guide say the same thing** (T-30's driver 2).
2. **The cluster does not depend on one person's token**, so a person who leaves takes nothing the
   cluster needs, and their token reads nothing of the installation's.
3. **One sentence per keeper** (T-30's driver 3): no new keeper when one fits.

## Considered options

1. **The pull credential takes T-36's keeper "Shared and the owner"**, with a note that names the
   machine account
2. **Keep "Own"**, and change only what `handover` says
3. **A new keeper for tokens of a machine account**

## Decision outcome

Chosen option: **"The pull credential takes T-36's keeper 'Shared and the owner'"**, because it is
where the guide keeps the token (driver 1), and T-36's sentence says it in words that the state
already uses (driver 3).

The pull credential's entry in `EhosPlatform.Secret` becomes:

| Field | Value |
| --- | --- |
| Weight | The cluster pulls the images of EHOS with this GitHub token until an ehosctl install or upgrade gives it another token. |
| Keeper | Shared and the owner: "Keep it in the password manager that the installation administrators share, and give a copy to the recovery kit of the company that owns the installation." |
| Note | Use the token of a machine account, not a token of your own. Give the account access only to the packages of the installation. Anyone who may read Secrets in an environment can read the token. |
| Guide | [A token for the cluster](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#a-token-for-the-cluster) |

`ehosctl server handover` puts the machine account's token in the section of what the
installation administrators share, and the person who takes over runs `install` with it as
`GHCR_TOKEN`. It no longer lists `GHCR_TOKEN` among what the person makes for themselves. When
the cluster still pulls with the giver's own token, it says to make a machine account first. It
tells the person who takes over to replace the token after the giver leaves, as the guide does, and
to put the token in the password manager that it shares.

When the warning is given does not change: on an `install` whose token differs from the one in the
cluster (T-30).

### Consequences

- Good, because `install`, `handover` and the guide name one token, and the cluster's access does
  not end or stay behind when a person leaves.
- Bad, because the token is in the shared password manager, so each installation administrator,
  present or past, can read it, and whoever holds the sign-in of the machine account can make
  another. Mitigation: a machine account set up as the guide says reads only the packages of the
  installation. The guide's "If an installation administrator leaves", and `handover`'s step for a
  giver who leaves, replace the token and revoke each other token of the account, and change its
  password and its second factor when the person could sign in as it. `handover` then puts the new
  token in the shared password manager and in the recovery kit.
- Bad, because an installation that pulls with a person's token today sees the new sentence only on
  its next `install` with another token. Mitigation: the guide's "If an installation administrator
  leaves" says to move to the machine account's token.
- Neutral: a `--json` result would name the keeper `shared_and_owner` in place of `own`; `install`
  has no `--json`.

### Confirmation

- `EhosPlatform.SecretTest` asserts the keeper of `:pull_credential` and its warning, which
  `ehosctl install` prints as it is.
- `Ehosctl.OutputTest` asserts the keeper `shared_and_owner` of the pull credential under `--json`.
- `Ehosctl.ServerHandoverTest` asserts that the shared section names the machine account's token,
  that the person's own section names no `GHCR_TOKEN`, that the receiver's `install` uses the
  machine account's, that a giver who leaves has the token replaced, and that the password
  manager's steps hold the token.

## Pros and cons of the options

### T-36's keeper "Shared and the owner"

- Good, because it is where the guide keeps the token, in words the output already uses.
- Bad, because the keeper's sentence does not say "machine account", so the note must.

### Keep "Own", and change only `handover`

- Good, because no keeper changes, and no record is needed.
- Bad, because `install` would still say "Keep it to yourself. Do not share it" about a token the
  guide shares.

### A new keeper for tokens of a machine account

- Good, because its sentence could name the machine account.
- Bad, because it says the same place as "Shared and the owner", with a second sentence for one
  kind of secret.

## More information

- Decided under [#1250](https://github.com/EmpoweredHouse/ehos-tools/issues/1250), found by the
  review of eh-os#1966. Accepted by Emil on 29 November 2026.
- Related: T-36 (the keeper "Shared and the owner"), and eh-os's
  [D-208](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0208-the-company-that-owns-an-installation-owns-its-cloud-account-keeps-a-recovery-kit-and-with-no-administrator-left-gets-in-through-the-provider.md)
  (the recovery kit).
