---
status: accepted
date: 2026-12-04
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1413]
---

# T-49 · `ehosctl server adopt` leaves no SSH entry, so the next `up` admits the company that got in alone, under its first installation administrator's name; amends T-48

## Context and problem statement

[T-48](0048-ehosctl-server-allow-keeps-the-addresses-ssh-admits-as-named-entries-beside-the-state-and-only-the-owner-of-the-state-changes-them.md)
keeps the addresses SSH admits as entries in `ssh_from.json`, and makes every `up` keep them. Its
consequences say what `server adopt` leaves: it "reads the blocks back from the cloud but not
their names: its entries have no name, and the owner names them again with one `allow --name` for
each name".

[T-39](0039-ehosctl-server-adopt-writes-a-new-state-for-a-server-that-exists-from-the-resources-its-module-names-in-the-cloud-account.md)
and [eh-os D-208](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0208-the-company-that-owns-an-installation-owns-its-cloud-account-keeps-a-recovery-kit-and-with-no-administrator-left-gets-in-through-the-provider.md)
made `adopt` for the company that owns an installation when no installation administrator is
left. A person who left can have added their address to what the firewall admits. Before T-48,
the `up` that follows `adopt` admitted this machine's addresses alone, and dropped every block the
cloud held; `adopt`'s report and `ehosctl`'s guide promise that.

The review of #1413's first pull request found that T-48 as written breaks that promise. `adopt`
records the cloud's blocks in `server.tfvars.json`, the next `up` finds no `ssh_from.json`, turns
each block into an entry without a name, and keeps them all: the departed person's block among
them.

## Decision drivers

1. The company that gets in after `adopt` is the only one admitted by SSH once its first `up` is
   done (eh-os D-208).
2. `adopt` changes nothing in the cloud account (T-39): until that `up`, the firewall admits what
   `adopt` found.
3. One rule for every installation from before T-48: its `ssh_from` turns into entries without a
   name, as T-48 says.

## Considered options

1. **`adopt` writes `ssh_from.json` with no entry**; with `--ssh-from`, an entry without a name of
   each block given.
2. **`adopt` writes the cloud's blocks as entries without a name**, as T-48 says, and its report
   tells the company to remove the ones it does not know with `allow --remove`.
3. **`adopt` writes no file**, and `up` tells an adopted folder apart from one from before T-48 by
   a mark in `installation.json`.

## Decision outcome

Chosen option: **1**, because it keeps D-208's promise with no step the company can miss, and
`up` needs no rule of its own for an adopted folder: an empty list is the case of the first `up`,
which writes the first installation administrator's entry from this machine's addresses.

- `adopt` writes `ssh_from.json` before the variables, so a run killed between the two leaves no
  folder from which `up` keeps the cloud's blocks. It refuses a folder that holds the file
  already, as it refuses one with a state.
- With `--ssh-from`, the company names the blocks it means: each is an entry without a name, which
  the next `up` keeps.
- `entries` lists no entry for an adopted folder until its first `up`, though the firewall admits
  what `adopt` found; `adopt`'s report still names those blocks.

This replaces T-48's sentence on `adopt` quoted above. The rest of T-48 holds: the names live
only in the folder, and a lost folder loses them.

### Consequences

- Good, because a block a person who left added is gone after the company's first `up`, whatever
  the company does or skips.
- Good, because `up` keeps one rule: no entry means the first `up`.
- Bad, because a company that wants to keep an address the cloud admits gives it again, with
  `adopt --ssh-from` or with `allow` after `up`. `adopt`'s report names the blocks found, so it
  can.
- Neutral: between `adopt` and the first `up`, `entries` shows none of what the firewall admits.
  On Oracle Cloud an `allow` then refuses, since the plan removes rules of no entry, and says to
  run `up`; on GCP it replaces the firewall's blocks with the entry it gives.

### Confirmation

- `EhosPlatform.Server.AdoptTest`: `adopt` writes `ssh_from.json` with no entry, or with
  `--ssh-from`'s blocks as entries without a name, and refuses a folder that holds the file.
- `EhosPlatform.ServerTest`: `up` with an empty `ssh_from.json` and the cloud's blocks in the
  variables admits this machine alone.

## Pros and cons of the options

### Option 1: no entry

- Good, because it meets D-208 with no step left to the company.
- Bad, because an address the company wants to keep is given again.

### Option 2: the cloud's blocks as entries without a name

- Good, because what the firewall admits and what `entries` lists agree from the start.
- Bad, because the departed person's block stays admitted until the company removes it, and
  nothing tells it apart from the company's own.

### Option 3: no file, and a mark

- Good, because it writes nothing new in the folder.
- Bad, because `up` needs a rule for one more kind of folder, and a mark in `installation.json`
  travels with every copy of the folder.

## More information

Decided under [#1413](https://github.com/EmpoweredHouse/ehos-tools/issues/1413), from a finding of
the review of its first pull request, which the user accepted.

Revisit with T-48, when eh-os#251 shares and locks the state.
