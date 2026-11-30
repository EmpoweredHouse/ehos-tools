---
status: accepted
date: 2026-11-29
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/eh-os#1991]
---

# T-39 · `ehosctl server adopt` writes a new state for a server that exists, from the resources its module names in the cloud account, on GCP and Oracle Cloud, under a new passphrase

Amended by [T-41](0041-server-adopt-reads-every-compartment-and-the-firewall-policies-and-network-interfaces-that-reach-the-server.md): `adopt` reads every compartment of the tenancy, refuses a network interface of the server on another network and a firewall policy of the project on its network, and warns of the rules of a hierarchical one.

## Context and problem statement

eh-os's [D-208](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0208-the-company-that-owns-an-installation-owns-its-cloud-account-keeps-a-recovery-kit-and-with-no-administrator-left-gets-in-through-the-provider.md)
lets the company that owns an installation get back in when no installation administrator is left.
It restores the copy of `~/.ehos/<installation>/` from its recovery kit
([T-36](0036-the-company-that-owns-an-installation-keeps-openbao-s-key-and-a-copy-of-the-state-and-its-passphrase-in-its-recovery-kit.md))
and runs `ehosctl server up --provisioning-key …`. The installation guide first checks the copy
against the audit log of the cloud account
([Get in when no installation administrator is left](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#get-in-when-no-installation-administrator-is-left)).
When the copy is old, or when the copy or its passphrase is lost, the guide gives the company root
on the server by hand: a key in the metadata of the instance, a firewall rule, SSH as `ubuntu`.

After that, no command of `ehosctl` reaches the server again. `up`, `tunnel`, `server admin` and
`down` need a state of OpenTofu that describes the server, and there is none that is current. Each
later change of the server, and its removal, is by hand in the console of the provider
([eh-os#1991](https://github.com/EmpoweredHouse/eh-os/issues/1991)). An `up` from the old copy is
not a way back: without `--replace`, it refuses a plan that removes a resource
(`EhosPlatform.Server.allow_removal/3`), and with `--replace` it makes the server again without its
disk. It does not refuse a plan that makes a resource, so it can make a second server.

OpenTofu can put a resource that exists into a state: `tofu import`, or an `import` block. The
addresses of the resources are in eh-os's modules, `deploy/tofu/<provider>/main.tf`, and the import
id of each depends on the provider. This record decides how the company does it.

## Decision drivers

1. **No change to the server.** The way back must not stop, make again or remove the server, and
   must not change what reaches it. The disk holds every database and OpenBao.
2. **The state describes the server that is there, and only it.** A resource the module does not
   make, or one that is missing, must stop the adoption, not end in a state that the next `up`
   acts on in a way nobody planned.
3. **The company can do it without the people who built the installation**, with what the guide
   already asks it to have: a sign-in to the cloud account, the CLI of the provider, and the
   recovery kit.
4. **After it, every server command works as before**: `up`, `tunnel`, `server admin`, `status`
   and `down`, with the same refusals.
5. **What a person leaves behind does not stay valid**: the passphrase of a lost or old copy is
   one more secret that a person who left can hold.

## Considered options

1. **A command, `ehosctl server adopt`**, that finds the resources, imports them into a new state
   and checks the result with a plan
2. **A section of the guide** that runs `tofu import` for each resource of the module, for each
   provider
3. **An option of `up`, `--adopt`**, that imports what it finds before its plan

## Decision outcome

Chosen option: **"A command, `ehosctl server adopt`"**, because it is the only option that checks
what it finds against the module before it writes a state (driver 2), and leaves the cloud account
unchanged (driver 1). The guide's way is long, different for each provider, and a mistake in one id
gives a state that the next `up` acts on (drivers 2 and 3).

```sh
export EHOS_STATE_PASSPHRASE=…   # a new passphrase, never the one of the old copy
ehosctl server adopt --installation <name> --provider gcp --gcp-project <project> --ssh-key ~/.ssh/<name>_owner
ehosctl server adopt --installation <name> --provider oci --ssh-key ~/.ssh/<name>_owner
```

### What adopt does

1. **It refuses before it reads the account** when `~/.ehos/<installation>/` holds a state, so it
   never writes over one. The person moves the old copy aside first.
2. **It takes the modules of a release** as `up` does the first time: the one that `--version`
   names, else the newest, checked against its `release.json`. It keeps the release only when it
   succeeds.
3. **It finds the resources with the CLI of the provider**, read-only, with the sign-in of the
   person: `gcloud` on GCP, `oci` on Oracle Cloud. The guide already asks for both. The OpenTofu
   providers have no data source that lists the instances or the firewalls of a GCP project, and on
   Oracle Cloud a display name is not unique, so an import id must come from a list. For each type
   of resource the module makes, adopt lists:
   - the resources of that type with the name that the module gives it (`ehos-<installation>`, and
     `ehos-<installation>-ssh`, `-web` and `-dns` for GCP's firewalls), in every region and zone of
     the project or the tenancy's root compartment;
   - the resources that hang on the module's network, whatever their name: the firewalls, the
     subnets and the instances on GCP's network; and the subnets, route tables, security lists,
     internet gateways, network security groups, NAT, service and local peering gateways, DRG
     attachments, and instances attached to the subnet, of Oracle's VCN. The route table and the
     security list that Oracle makes with each VCN, its defaults, are not counted: the module does
     not manage them. On Oracle Cloud, the lists are of the tenancy's root compartment, where the
     module makes everything. Other kinds, such as GCP's firewall policies, and resources in
     another compartment are not listed: the guide says to read the audit log for them.

   Terminated instances, which Oracle lists for a time after their removal, are not counted.
4. **It refuses unless it finds exactly one resource for each address of the module**, with no
   other resource on the module's network. The refusal names each resource that is missing and
   each one that is more, with its id, and writes nothing. The DNS firewall of GCP and the port 53
   rules of Oracle are the only optional parts, since the module makes them only with
   `public_certificates`: adopt sets that variable from what it finds.
5. **It writes the variables from the resources**: the provider's account and region, the
   availability domain or zone as the index the module reads, the size of the server, the
   addresses that SSH admits, the key in the metadata of the instance, and `public_certificates`.
   So the variables say what the server has now, as the guide says an `up` from a copy must be
   told.
6. **It imports each resource with `tofu import`**, one address at a time, into a new state
   encrypted under the passphrase in `EHOS_STATE_PASSPHRASE`. `tofu import` writes the state and
   changes nothing in the account (driver 1). An `import` block would need an apply, which also
   applies any difference between the module and the server.
7. **It checks the new state with `tofu plan`**. A plan that makes, removes or replaces a resource
   means that the module and the server differ in a way that the next `up` would act on: adopt
   deletes the new state and the variables, and refuses, naming each such resource. A plan that
   changes a resource in place is reported with the attributes it changes, and the state stays.
   The next `up` then shows the same plan. A refresh (`apply -refresh-only`), which changes only
   the state, then writes the module's outputs, which `tunnel` and `status` read.
8. **It records `installation.json`** as `up` does: the provider, the account, the region and the
   path of `--ssh-key`. It names no installation administrator: the guide's next step, `up
   --provisioning-key … --administrator …`, does that, as for a copy that is current.

The report names the new passphrase and the new state as secrets, new on this run
([T-30](0030-a-command-that-makes-or-keeps-a-secret-says-where-it-is-what-a-leak-or-a-loss-does-and-who-keeps-it.md)),
with T-36's keeper "Shared and the owner": the company puts both in its recovery kit, in place of the
old copy.

### Which providers

GCP, and Oracle Cloud on a server made with EHOS 0.34.0 or later, first: these are the providers on
which D-208's way in keeps the disk, so a state that adopt writes leads to a server that is kept. On
AWS and OVHcloud, a new provisioning key makes the server again, so the company loses the disk
whether it adopts or not. There `adopt` refuses and names the guide. A later record can add them
when a way in that keeps the disk exists there. On an Oracle Cloud server made before EHOS 0.34.0,
adopt imports the server, and its plan changes the extended metadata in place; the guide's way in
there still makes the server again, which the next `up` asks `--replace` for.

### The passphrase

Adopt reads the passphrase from `EHOS_STATE_PASSPHRASE`, as every server command does, and refuses
one shorter than 16 characters (`EhosPlatform.Server.valid_passphrase?/1`). It cannot tell a new
passphrase from the old one; the guide says to make a new one (driver 5). The old copy, and the
passphrase that opens it, then describe nothing that `ehosctl` acts on.

### Consequences

- Good, because the company gets back a state from the cloud account alone, without the copy and
  without the people who built the installation, and every server command works on it.
- Good, because adopt changes nothing in the cloud account: a refusal at any step leaves the
  account and the server as they were, and no state is left behind.
- Good, because a resource that someone added by hand on the module's network, such as a firewall
  rule that admits SSH from anywhere, stops the adoption, and the person sees it.
- Bad, because adopt knows each type of resource that eh-os's modules make on GCP and Oracle
  Cloud, and how to list it and its import id. Mitigation: adopt reads the resources of the
  release's module before it reads the account, and refuses one it does not know
  (`EhosPlatform.Server.Adopt.known/2`), so a later module stops it before anything is written.
  No test of ehos-tools reads eh-os's modules, so CI does not see such a module first.
- Bad, because adopt needs `gcloud` or `oci` on the machine, which no other server command needs.
  Mitigation: the guide already asks for them in its prerequisites, and adopt names the missing
  program before anything runs.
- Bad, because a resource that someone changed by hand, such as a firewall that admits more
  addresses, is adopted as it is: the variables carry what the account has. Mitigation: adopt
  prints the variables it wrote, and the guide's next `up` with `--ssh-from` sets the addresses
  again.
- Neutral: the old copy in the recovery kit is no longer of use after an adoption. The guide tells
  the company to replace it with the new folder and passphrase.

### Confirmation

- `EhosPlatform.Server.AdoptTest`, with Hammox mocks of `EhosPlatform.CommandRunner`, asserts that
  adopt:
  - refuses when the folder holds a state, and when the provider is AWS or OVHcloud, before it
    runs any program;
  - refuses a missing resource, a second one with the same name, and a resource on the module's
    network that the module does not make, naming each, and writes no state;
  - runs `tofu import` for each address with the id it found, and the passphrase only in the
    environment of OpenTofu;
  - deletes the state and refuses when the plan makes, removes or replaces a resource;
  - refuses a module that makes a resource it does not know, before it reads the account.
- `Ehosctl.ServerTest` asserts the command's options and its refusals.
- A real adoption of a test server on GCP, made and removed for the purpose, followed by `up`,
  `tunnel` and `down`, is recorded on eh-os#1991. It is not on the installation of eh-os's own
  recovery run.

## Pros and cons of the options

### A command, `ehosctl server adopt`

- Good, because it checks what it finds against the module, and refuses before it writes.
- Good, because it writes the variables, `installation.json` and the state as `up` would, so the
  other commands need no change.
- Bad, because it is code that knows the types of resources of two providers, and the import ids
  of each, and must follow the modules.

### A section of the guide that runs `tofu import`

- Good, because no code is needed, and the person sees each import.
- Bad, because the person must find each id by hand, write `server.tfvars.json` and
  `installation.json` in the shape `ehosctl` reads, and run OpenTofu with the module's variables:
  more than twenty commands for each provider, easy to get wrong, at a time of stress.
- Bad, because nothing checks that the account holds no more and no fewer resources than the
  module makes.

### An option of `up`, `--adopt`

- Good, because it is one command less, and the adoption and the new provisioning key happen in
  one run.
- Bad, because `up` then both imports and applies: a mistake in what it found changes the server
  in the same run, against driver 1.
- Bad, because `up`'s options and refusals already have many cases (D-208's way in, `--replace`,
  the first administrator), and an import adds a state that none of them was written for.

## More information

- Decided under [eh-os#1991](https://github.com/EmpoweredHouse/eh-os/issues/1991), found by the
  review of eh-os#1989 in the plan "An owner recovers an installation". Accepted by Emil on 29
  November 2026.
- Related: eh-os's
  [D-208](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0208-the-company-that-owns-an-installation-owns-its-cloud-account-keeps-a-recovery-kit-and-with-no-administrator-left-gets-in-through-the-provider.md),
  [D-77](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0077-the-server-under-an-installation-is-described-in-opentofu-and-k3s-is-installed-by-cloud-init.md)
  (OpenTofu makes the server), [T-30](0030-a-command-that-makes-or-keeps-a-secret-says-where-it-is-what-a-leak-or-a-loss-does-and-who-keeps-it.md)
  and [T-36](0036-the-company-that-owns-an-installation-keeps-openbao-s-key-and-a-copy-of-the-state-and-its-passphrase-in-its-recovery-kit.md).
- Revisit when the state is shared and locked
  ([eh-os#251](https://github.com/EmpoweredHouse/eh-os/issues/251)), which can make a lost copy
  rare, or when AWS or OVHcloud get a way in that keeps the disk.
