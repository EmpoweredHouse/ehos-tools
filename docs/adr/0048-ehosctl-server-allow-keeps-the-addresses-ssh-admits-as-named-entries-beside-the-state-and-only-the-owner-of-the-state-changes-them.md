---
status: accepted
date: 2026-12-04
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1413]
---

# T-48 · `ehosctl server allow` keeps the addresses SSH admits as named entries in a file beside the state, and only the owner of the state changes them, through a plan that targets the SSH rule alone; `up` keeps the entries, and `--ssh-from` goes over two releases

Amended by [T-49](0049-server-adopt-leaves-no-ssh-entry-so-the-next-up-admits-the-company-that-got-in-alone.md): `server adopt` leaves no SSH entry, so the next `up` admits the company that got in alone.

## Context and problem statement

The cloud's firewall admits SSH to an installation's server only from the addresses in `ssh_from`,
a list in `~/.ehos/<installation>/server.tfvars.json`. `EhosPlatform.Server.up/1` writes that list
on each run, from `--ssh-from` or else from this computer's public address, so each `up` replaces
it. Nothing records whose address an entry is. When the address of one installation administrator
changes, the owner of the state must run `up` again with every administrator's address: one left
out loses SSH, and the change of one address waits for a plan and an apply of the whole module.
The administrator whose address changed cannot do it: since
[T-45](0045-ehosctl-hands-an-installation-over-in-an-age-file-encrypted-to-the-receiver-s-ssh-key-and-a-copy-that-does-not-own-the-state-refuses-up-and-down.md)
a copy that does not own the state refuses `up`. Issue
[#1413](https://github.com/EmpoweredHouse/ehos-tools/issues/1413) asks for a command that admits
one person's address and changes nothing else, and its first comment asks that `up` change in the
same decision, so that one command owns the entries.

Three facts shape the answer, from eh-os's server modules (`deploy/tofu/<provider>/main.tf`) and
this repository's code:

- Only two of the four modules hold one cloud object per entry. AWS
  (`aws_vpc_security_group_ingress_rule.ssh`) and OVHcloud
  (`openstack_networking_secgroup_rule_v2.ssh`) make one rule per block, with a description. On
  Oracle Cloud each block is a rule inside `oci_core_security_list.this`, which also holds the
  rules for the web and DNS. On GCP `google_compute_firewall.ssh` holds every block in one
  `source_ranges`, with one description for all of them.
- The administrators of an installation are on the server, in `authorized_keys`, and are read over
  SSH (`EhosPlatform.Server.Administrators`). The person whose address changed cannot reach them.
- Until the state is shared and locked
  ([eh-os#251](https://github.com/EmpoweredHouse/eh-os/issues/251)), a change that a copy writes to
  its own state is lost to the owner, and a change it makes in the cloud without the state is
  undone by the owner's next `up`, whose variables win over what a refresh reads.

## Decision drivers

1. No `up` drops the address of another installation administrator because it was not given.
2. A change of one address changes only the SSH rule, not the rest of the server.
3. One state, one owner (T-45): nothing makes two states, or a state and the cloud, disagree.
4. No change that needs a new release of EHOS, and the same code for the four providers.

## Considered options

1. **Entries in a file beside the state; only the owner runs `allow`, through OpenTofu.**
2. **A copy runs `allow` too, through the cloud's API; the names are descriptions in the cloud.**
3. **Names kept on the server, beside the administrators' keys.**

## Decision outcome

Chosen option: **1**, because it meets every driver with no change to eh-os, and the case it leaves
open, a copy that admits its own new address, is the case eh-os#251 closes for `up` too.

- **The entries.** `~/.ehos/<installation>/ssh_from.json` lists the entries, each a name, one or
  more blocks (IPv4 CIDRs, checked as `--ssh-from` is today) and the time it changed. A name is an
  installation administrator, as `server admin list` shows them, or another holder of a range, such
  as `office-vpn`. An entry without a name holds one block, and its block selects it. A block
  belongs to one entry at most. `ssh_from` in
  `server.tfvars.json` is computed from the entries, and the module is not changed: it still takes
  `ssh_from` as a list. `export`, `import` and `handover` carry the file with the state.
- **`allow`.** `ehosctl server allow --installation <installation> [--name <name>]
  [--address <IPv4 or CIDR>]...` replaces the blocks of the entry of that name, or adds the entry.
  Without `--name` it is the user name on this workstation, as `up --administrator` takes; without
  `--address`, this computer's public addresses, as `up` finds them. A block that an entry without
  a name holds moves to the named entry, which is how an owner names it. Since `allow --name`
  replaces the blocks of that entry, the owner gives every block of the entry in one command; a block that another
  named entry holds is refused. `allow --remove <name or block>` removes an entry, the entry
  without a name selected by its block, and `allow --list` shows them. `allow` writes the
  variables, plans with `-target=<the module's SSH rule>`, and refuses a plan that changes another
  resource, or, on Oracle Cloud, any rule of the security list other than an SSH rule. An SSH rule
  admits TCP to port 22 alone, from one block: a rule that the plan removes is checked against the
  entries before `allow`, and a rule that it adds against the entries after it. A rule that admits
  port 22 with other ports is not one. `allow` names what the plan would change and tells the owner to run `up`. Then
  it applies the plan. `allow`, `allow --remove` and an `admin remove` that changes an entry take
  the lock of the installation
  ([T-47](0047-ehosctl-server-up-down-adopt-and-export-hand-over-hold-a-lock-of-the-installation-and-refuse-while-another-holds-it.md))
  before they read the entries, and let it go when they end: they write the state, as `up` does,
  and refuse at once while another command holds it. `allow --list` takes none. A copy that does
  not own the state refuses `allow`, and prints the `allow`
  command the owner runs, with the address it found.
- **`up`.** The `up` that makes the server without `--ssh-from` writes the first entry: the
  first installation administrator's name (`--administrator`, else the user name) and this
  computer's addresses. With `--ssh-from`, it writes each block given as an entry without a name,
  so that a later `up --ssh-from` replaces it as today. Every later `up` keeps the entries and
  their names. On an installation from before this record, the first `up` turns each block of
  `ssh_from` into an entry without a name.
- **`--ssh-from` goes over two releases.** In the release that brings `allow`, `up --ssh-from` still
  works: it replaces the entries without a name, keeps the named ones, and prints that it will go,
  with the `allow` command that replaces it. A script that gives `--ssh-from` to each `up` keeps
  working through that release, and moves to `allow --name <name> --address <block>` before the
  next one. The next release of `ehosctl` removes `--ssh-from` from `up`.
- **`admin remove <name>`** removes that person's entry too when the owner of the state runs it.
  From a copy it removes the key, and prints the `allow --remove` command the owner runs.

### Consequences

- Good, because an `up` can no longer drop the address of another administrator, and `allow`
  changes the SSH rule alone, in less time than an `up`.
- Good, because eh-os does not change: `allow` works with every release of EHOS whose module takes
  `ssh_from` as a list, and the four providers share one code path.
- Bad, because the administrator whose address changed still asks the owner, who runs one `allow`
  for them in place of an `up` with every address. eh-os#251, a shared and locked state, removes
  this: then each administrator owns the state, and runs `allow` for themselves.
- Bad, because `up` no longer follows the owner's own address: an owner whose address changed runs
  `allow` too. `up` says so when it cannot reach the server (`address_hint/1`).
- Bad, because the names live only in the folder of the installation. A lost folder loses them, and
  `server adopt` reads the blocks back from the cloud but not their names: its entries have no
  name, and the owner names them again with one `allow --name` for each name, which gives all of
  that name's blocks. Descriptions in the cloud would keep them, at the cost of
  option 2's module change.
- Bad, because `-target` is OpenTofu's way out, not its routine, and it warns so. `allow` checks the
  plan's resource changes before it applies, so a target that reaches further is refused rather
  than applied. On Oracle Cloud the target is the whole security list, which holds the rules for the web
  and DNS too. If one of them drifted in the cloud, the plan restores it: `allow` refuses that plan,
  names the rule, and leaves the change to `up`, which plans the whole module.
- Bad, because `allow` knows the address of each module's SSH rule: a module that renames it breaks
  `allow`, which then refuses with the resource the plan named.
- Neutral: a copy's `allow --list` shows the entries as they were when the copy was made, and says
  so.

### Confirmation

- `EhosPlatform.ServerTest`: `up` with no `--ssh-from` after two `allow`s keeps both entries; the
  first `up` writes the first administrator's entry; `up` on an installation without
  `ssh_from.json` turns `ssh_from` into entries without a name; `up --ssh-from` replaces only those
  and keeps the named ones; `allow` plans with the SSH rule as its target and refuses a plan that
  changes another resource, or a rule of Oracle Cloud's security list other than an SSH rule, one that admits port 22 with another port included; `allow --name` takes
  a block from an entry without a name, and `allow --remove` removes one by its block.
- `Ehosctl.ServerTest`: `allow` from a copy refuses and prints the owner's command; `allow`
  refuses while `up` holds the lock of the installation; `up --ssh-from`
  prints the notice and still admits the address; a first `up --ssh-from A` and a later
  `up --ssh-from B` leave B alone admitted, as before; `admin remove` removes the entry when it owns the
  state.
- `Ehosctl.ServerExportTest`: `ssh_from.json` travels with the state.
- When the next release removes `--ssh-from` from `up`, `Ehosctl.CommandTest`'s declarations show it.

## Pros and cons of the options

### Option 1: entries beside the state, the owner through OpenTofu

- Good, because the state stays the one record of what is in the cloud (T-45).
- Good, because no module changes, so no release of EHOS is needed and old releases keep working.
- Bad, because a copy cannot admit its own address until eh-os#251.
- Bad, because the names are lost with the folder, and `adopt` cannot read them back.

### Option 2: a copy too, through the cloud's API, names in the cloud

- Good, because the administrator whose address changed admits it without the owner.
- Good, because the names survive a lost folder, and `adopt` reads them back.
- Bad, because it is four implementations on four programs (`oci`, `aws`, `gcloud`, `openstack`),
  each with its own sign-in, in place of the OpenTofu that `up` already runs.
- Bad, because the module must take a name per block (a map in place of `ssh_from`), a change that
  needs a new release of EHOS and that `ehosctl` must tell apart from older modules. On GCP it means
  one firewall per entry, against the project's quota of firewalls; on AWS and OVHcloud the rules
  are made again under new keys.
- Bad, because Oracle Cloud's security list is written whole: two administrators who change it at
  once can lose each other's change, and so can a copy and the owner's `up`.
- Bad, because the owner's `up` must read the rules back from the cloud before it plans, or it
  undoes what a copy did.

### Option 3: names on the server

- Good, because the server already lists the installation administrators.
- Bad, because the server is read over SSH, which the person whose address changed cannot open:
  it fails in exactly the case `allow` is for.

## More information

Decided under [#1413](https://github.com/EmpoweredHouse/ehos-tools/issues/1413), with the user's
decisions on its four open questions: who may run `allow`, where the names live, how `up` keeps the
entries, and what eh-os's modules must change (nothing).

Revisit when eh-os#251 shares and locks the state: a copy then owns the state, and the refusal from
a copy goes. Revisit the place of the names if losing them with the folder turns out to matter, or
if eh-os's modules change their SSH rules for another reason; the descriptions in the cloud are then
cheap to add.
