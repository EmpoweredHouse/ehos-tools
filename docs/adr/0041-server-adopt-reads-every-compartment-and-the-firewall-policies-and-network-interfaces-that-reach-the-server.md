---
status: accepted
date: 2026-11-30
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1283, EmpoweredHouse/ehos-tools#1284]
---

# T-41 · `ehosctl server adopt` reads every compartment of the tenancy, and the firewall policies and network interfaces that reach the server; amends T-39

## Context and problem statement

[T-39](0039-ehosctl-server-adopt-writes-a-new-state-for-a-server-that-exists-from-the-resources-its-module-names-in-the-cloud-account.md)
lets the company that owns an installation write a new state for a server that exists. `adopt`
refuses unless the account holds exactly the resources of the module, so that a way in that a
person who left added does not hide behind a clean plan. T-39's step 3 limits what it lists: on
Oracle Cloud the tenancy's root compartment, on GCP the firewalls, subnets and instances of the
module's network. "Other kinds, such as GCP's firewall policies, and resources in another
compartment are not listed: the guide says to read the audit log for them."

The review of `adopt` found what that limit lets through
([#1283](https://github.com/EmpoweredHouse/ehos-tools/issues/1283),
[#1284](https://github.com/EmpoweredHouse/ehos-tools/issues/1284)):

- On Oracle Cloud, a network security group on the server's VNIC, or an instance on the module's
  subnet, made in a child compartment. The module does not manage either, so the plan shows no
  change.
- On GCP, a second network interface of the server on another network, and a network firewall
  policy that applies to the module's network. A firewall policy is evaluated beside the VPC
  firewall rules that the module makes, and can admit SSH that they do not.

Each of these leaves a way in while `adopt` succeeds. The audit log of step 2 of eh-os's guide can
show them, but only to a person who knows to look.

## Decision drivers

1. **`adopt` fails closed** (T-39's driver): a resource it cannot account for is refused, not
   passed.
2. **A company with ordinary organisation settings can still adopt.** GCP organisations often set
   hierarchical firewall policies, such as rules for Identity-Aware Proxy or health checks, which
   the project does not control.
3. **What the guide itself makes on the network is not refused**: eh-os's installation guide makes
   a VPC peering to Google's service networking on the module's network for Cloud SQL.
4. **A tenancy with many compartments stays usable**: each run of Oracle's CLI takes a second or
   more.

## Considered options

1. **Read each compartment and the firewall policies; refuse what the project sets, warn of what
   the organisation sets**
2. **Refuse every firewall policy, hierarchical ones too**
3. **Keep T-39's limit, and say more in the guide**

## Decision outcome

Chosen option: **"Read each compartment and the firewall policies; refuse what the project sets,
warn of what the organisation sets"**, because it closes the ways in that the project's owners can
remove (driver 1), and keeps adopt possible under an organisation's own policies (driver 2).

T-39's step 3 changes as follows:

- **On Oracle Cloud**, every list runs in the tenancy's root compartment and in each compartment
  under it (`oci iam compartment list --compartment-id-in-subtree true`), except those already
  deleted. A compartment being made or deleted is read: one that the person may not read refuses
  the run, naming the compartment. The lists run 8 compartments at a time.
- **On GCP**, `adopt` also refuses a network interface of the server on a network other than the
  module's, and reads the firewall policies in effect on the module's network, in the server's
  region (`gcloud compute network-firewall-policies get-effective-firewalls`):
  - a policy of the project, global or regional, is refused: the module makes none;
  - a policy of a type that `adopt` does not know, or of no type, is refused;
  - a hierarchical policy, which a folder or the organisation sets, is not refused. Each of its
    rules that is not turned off and lets traffic in (`allow`, or `apply_security_profile_group`,
    which inspects it first) or mirrors it is named in a warning, with its ports and sources;
  - a system policy, which Google sets, is not counted.
- **Routes and VPC peerings are not read.** The guide's own peering would be refused, and a route
  changes where the server's traffic goes, not who reaches it.

A module resource that a person moved into a child compartment is now found where T-39 called it
missing. The plan then shows its compartment changed in place, which `adopt` says in a warning.

### Consequences

- Good, because the ways in that #1283 and #1284 name are refused or said, and the refusal names
  each one.
- Bad, because a hierarchical rule that admits SSH from anywhere passes with a warning. Mitigation:
  the warning names the rule, its ports and its sources. A person who left with rights in the
  organisation is outside what the project's owners can remove.
- Bad, because a tenancy with many compartments makes `adopt` take minutes: 13 lists for each
  compartment. Mitigation: 8 compartments at a time, and the reference page says so.
- Bad, because the person needs rights to read every compartment, and on GCP to read the effective
  firewalls. Mitigation: the refusal names the compartment, and the reference page names the
  rights.
- Neutral: a refusal for a firewall policy comes only once the resources match, since the
  policies are read in the server's region. An account with an extra firewall and a policy takes
  two runs to see both.

### Confirmation

`EhosPlatform.Server.AdoptTest`:

- "refuses a network interface of the server on another network";
- "refuses a network firewall policy that applies to the network", and "refuses a firewall policy
  of a type it does not know, or of none";
- "warns of a hierarchical firewall policy, and counts no system one";
- "lists each active compartment under the root, where a person can add to the VCN", whose mock
  answers only a list of the whole tree, and "names the compartment whose list fails".

## Pros and cons of the options

### Refuse what the project sets, warn of what the organisation sets

- Good, because every way in that the project's owners can remove is refused.
- Bad, because an organisation's rule passes with a warning only.

### Refuse every firewall policy, hierarchical ones too

- Good, because nothing that reaches the server passes without a refusal.
- Bad, because a company in an organisation with any hierarchical policy could never adopt, and
  removing an organisation's policy is not the project owners' to do.

### Keep T-39's limit, and say more in the guide

- Good, because nothing changes in the code, and adopt stays as fast as it is.
- Bad, because the safety of adopt then rests on a person who reads an audit log for kinds of
  resources they may not know exist.

## More information

- Decided under [#1283](https://github.com/EmpoweredHouse/ehos-tools/issues/1283) and
  [#1284](https://github.com/EmpoweredHouse/ehos-tools/issues/1284), found by the review of T-39's
  pull request. Accepted by Emil on 30 November 2026.
- The output of `get-effective-firewalls --format json` is the API's response object, with
  `firewallPolicys` and their types HIERARCHY, NETWORK, NETWORK_REGIONAL, SYSTEM_GLOBAL and
  SYSTEM_REGIONAL, as gcloud's own source builds it
  (`surface/compute/network_firewall_policies/get_effective_firewalls.py`).
- Related: [T-39](0039-ehosctl-server-adopt-writes-a-new-state-for-a-server-that-exists-from-the-resources-its-module-names-in-the-cloud-account.md),
  and eh-os's
  [D-208](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0208-the-company-that-owns-an-installation-owns-its-cloud-account-keeps-a-recovery-kit-and-with-no-administrator-left-gets-in-through-the-provider.md).
