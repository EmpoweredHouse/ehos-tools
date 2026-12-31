# The server under an installation

The `ehosctl server` commands make, reach, read and remove the server of an installation, in Oracle
Cloud, AWS, GCP or OVHcloud. `ehosctl doctor` checks that this machine can run them. This page is
for the installation administrator. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

Most `server` commands read the state passphrase of the installation:
[Give the state passphrase](#give-the-state-passphrase).

```sh
ehosctl doctor                        # the tools and cloud account these commands need
ehosctl server up --provider oci      # make the server; wait until k3s runs on it
ehosctl server tunnel                 # an SSH tunnel to its Kubernetes API, and a kubeconfig
ehosctl server status                 # its address, CPUs, memory and load, first boot, node and last recovery kit
ehosctl server admin list             # the installation administrators, each with a key of their own
ehosctl server adopt --provider gcp   # a new state for a server that this machine has no state of
ehosctl server down                   # remove it and all on it, after you type its name
```

These are platform commands. They act with your cloud account and your SSH key, never with a
sign-in, and they read no data of an application.

## Choose the installation

The installation is the one that `--installation` names. Else it is `EHOSCTL_INSTALLATION`, else the
installation that the project of the current directory is linked to
([Installations](installations.md#link-a-project-to-an-installation)), else the current
installation. If no installation is linked or current and this computer has the server of one
installation only, the installation is that one. Otherwise it is `trial`. The files of its server
are in `~/.ehos/<name>/`. `ehosctl` reads a server that an earlier tool made there as it is.

- `status`, `tunnel`, `down`, `install` and `upgrade` refuse a name that has no server on this
  machine, before anything runs. The refusal names the installations that have a server.
- A server made before `ehosctl login` named installations after their host is under `trial`. The
  current installation then has the name of the host, so give `--installation trial`.
- `up` makes a new server under the name that you give. Without `--installation`, it makes one under
  the current installation or `trial` only when no other installation has a server. Otherwise it
  asks for `--installation`. `up` does not take the only server of another installation: give its
  name to change it. After `down`, the folder of the installation stays. So a bare `up` makes the
  server again only for the current installation or for `trial`.
- The OpenTofu module refuses a name longer than 16 characters, so such a name cannot be the name of
  a new server.

Each command that these commands suggest, such as the tunnel after `up`, names the installation. So
it reaches the same server, whichever installation is current when you run it.

## Give the state passphrase

The state passphrase encrypts the state of OpenTofu in `~/.ehos/<name>/`. Keep it in your password
manager. `ehosctl server` reads it from `EHOS_STATE_PASSPHRASE`. If the variable is not set, it
reads the passphrase that `ehosctl server import` kept in the keychain.

Give the passphrase to one command in a subshell. In zsh, the shell of macOS:

```sh
(unset v; set +ax; IFS= read -rs 'v?State passphrase: ' && echo && EHOS_STATE_PASSPHRASE="$v" ehosctl server up --provider oci)
```

In bash:

```sh
(unset v; set +ax; IFS= read -rsp 'State passphrase: ' v && echo && EHOS_STATE_PASSPHRASE="$v" ehosctl server up --provider oci)
```

Put the command that you run in place of `ehosctl server up --provider oci`.

`read -rs` waits for you to paste the passphrase. It does not show it, and your shell does not keep
it in its history. The parentheses start a subshell, which ends with the command. No other command
of your shell gets the passphrase. `unset v` and `set +ax` keep the variable `v` out of the
environment of ehosctl and out of a trace. `IFS=` keeps the spaces at the start and end of the
passphrase.

Do not type the passphrase on the command line, and do not export it. The shell keeps a command
line in its history. An exported variable reaches each program that the shell starts after it,
such as the build script of a dependency.

## Check this machine before the first server

Run `ehosctl doctor` before the first `up`. It checks what `up` needs and changes nothing. It
prints if this machine is ready first, then a line for each item. After the name of the item, a
line has `✓` when the item is there, `✗` when the machine is not ready without it, and `·` when the
machine is ready without it. `up` needs one cloud account: if doctor finds none, each account has
`✗`. The items are:

- OpenTofu, Helm and kubectl at the versions that EHOS is tested with, and `ssh`.
- The cloud accounts that it can see, one line for each provider.
- The GitHub token that `up` reads the releases of EHOS with: `MISE_GITHUB_TOKEN`, else
  `GITHUB_TOKEN`. `doctor` recommends one, and does not count it in its exit code. Without a token,
  GitHub shows no private repository, and allows 60 requests an hour from one address.
- `GHCR_TOKEN`, which `ehosctl install` needs later if a package is private. `doctor` does not count
  it in its exit code.
- `psql`, version 16 or later, which `ehosctl db connect` starts. `doctor` does not count it in its
  exit code, because `up` does not need it.
- age 1.3.2, which `ehosctl server export`, `recovery-kit`, `restore-keys`, `import` and `backup` run.
  These commands install it with mise if it is missing. `doctor` does not count it in its exit code, because `up` does not need it.

`doctor` exits 0 when the tools and `ssh` are there, and it finds the account of
at least one provider. It does not count a refused, blocked or incomplete account. Otherwise it
exits 1, after it prints the report.

### What doctor checks on GCP

If gcloud is installed and credentials are present, `doctor` contacts Google. It asks gcloud for an
access token from the credentials, and never prints the token. With a project from `--gcp-project`,
else `GOOGLE_CLOUD_PROJECT`, it also reads the organisation policies of the project. It reads them
as the active account of gcloud (`gcloud auth login`). gcloud stops each request that Google does
not answer in 20 seconds. This limit applies to one request, not to all requests of gcloud.

- `compute.requireOsLogin`: if it is enforced, the server admits only OS Login users. `up` then
  waits for SSH that never admits its key.
- `compute.vmExternalIpAccess`: if it denies all external IP addresses, `up` cannot make the server.
  If it allows only the instances that it lists, it must list
  `projects/<project>/zones/<zone>/instances/ehos-<installation>`.

The line of a GCP account can say:

- `refused`: the credentials give no access token, or `GOOGLE_APPLICATION_CREDENTIALS` names no
  file. The line gives the command that renews them.
- `blocked`: an organisation policy stops `up`. Ask an organisation administrator to lift it for the
  project.
- `incomplete`: no project is given, or the project is not a GCP project ID.

The line of a policy can say `limits`: `compute.vmExternalIpAccess` allows an external IP address
only to the instances that it lists. The line names the instance that the list must have. A `limits`
line does not change the result.

A policy line that says "not checked" gives the reason, and the command that fixes it if there is
one. An example is the Organization Policy API, when it is off in the project. A policy that
`doctor` did not check does not change the result. If gcloud fails for a reason that is not about
the credentials, such as no network, the account still counts. The line says why `doctor` could not
check it.

## Make the server

The OpenTofu modules of a release of EHOS describe the server. `up` keeps them beside the
installation, in `~/.ehos/<name>/release/`, with the `release.json` of the release.

1. `up` uses the release that it kept, or the release that `--version` names. The first time, it
   uses the newest release.
2. `up` downloads the `release.json` and the archive of the modules from GitHub.
3. `up` checks the archive against the SHA-256 that `release.json` names, before it unpacks it. This
   check shows that the archive is the one that the release names. It does not show who published
   the release.
4. `up` keeps the release only after it succeeds.

To move a server to the modules of a newer release, run `up --version <version>`, and read the plan
that it shows.

After `up` keeps a release, `tunnel`, `status` and `down` use it with no network, and refuse another
`--version`. A server that an earlier tool made has no release kept. The first time that one of
these commands runs, it takes the newest release, or the release that `--version` names, and keeps
it. `ehosctl` reads the releases of EHOS with a GitHub token if one is set, as `ehosctl versions`
does.

`up`, `down`, `adopt`, `allow`, `admin remove` and `tunnel` run one at a time for an installation
on this computer. Each holds the file `~/.ehos/<name>.lock` while it runs, as `import`,
`recovery-kit`, `restore-keys` and `export --hand-over` do. If another of these commands runs, the command refuses at once and
changes nothing. `status` and `tunnel --close` hold no lock. If the refusal names lock files
but no `ehosctl` runs, remove those files, and then run the command again.

### The options of up

`up` takes these options:

- `--provider`: `oci`, `aws`, `gcp` or `ovh`. A new server needs it. A server stays with its
  provider.
- `--region`, `--aws-profile`, `--gcp-project`.
- `--oci-profile`: on Oracle Cloud, the profile of `~/.oci/config`. `up` records it. By default
  `up` uses the profile that it recorded, else `DEFAULT`.
- `--os-cloud`: on OVHcloud, the entry in `clouds.yaml` of OpenStack. By default `OS_CLOUD`, else
  `ovh`.
- `--ssh-key`.
- `--ssh-from`, which you can repeat: an address or block that SSH admits. `up` writes each block
  as an entry without a name. A later `up --ssh-from` replaces those entries, and keeps the named
  entries of `allow`. `up` warns that the next release of `ehosctl` removes `--ssh-from`. Use
  `allow` in its place
  ([Admit SSH from the addresses of a person](#admit-ssh-from-the-addresses-of-a-person)).
- `--administrator`: your name as the first installation administrator of a new server. If you
  do not give it, `up` uses your user name on your workstation
  ([The installation administrators of a server](server-admin.md)). With a `--provisioning-key`
  of your own that no line on the server holds, `up` names you on a server that has installation
  administrators too
  ([Get in when no installation administrator is left](server-admin.md#get-in-when-no-installation-administrator-is-left)).
- `--provisioning-key`: a `.pub` file whose key a new server takes on its first boot. Without it,
  `up` keeps the key that it recorded. On GCP, `up` changes the key in place. On Oracle Cloud,
  `up` changes the key in the metadata of the server, and the server adds it within 2 minutes. On
  AWS, OVHcloud and an Oracle Cloud server made before EHOS 0.34.0, a new key makes the server
  again, which needs `--replace`.
- `--availability-domain`, `--ocpus`, `--memory-gb`, `--instance-type`.
- `--replace`: without it, `up` refuses a plan that removes or replaces a resource, and changes
  nothing. `--replace` always makes the server again, with a new disk, without the databases on
  the old one. Check the resources that the refusal names before you choose. A copy of the state older than the last `up` is
  one cause: then do not use `--replace`. Get a copy made after the last `up` from the
  installation administrator who owns the state. If no installation administrator is left, follow
  [Get in when no installation administrator is left](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#get-in-when-no-installation-administrator-is-left).
- `--move-address`: without it, `up` refuses a plan that moves a server to a new public address,
  and changes nothing. The refusal names the old address. After the move, the console and each
  application do not answer at the old address, and each rule that admits it stops working.
  Choose a time, stop the pipelines that name the console, then run `up` again with
  `--move-address`. `up` then says the new address. If the console has a host of sslip.io,
  install EHOS again with `--host`. If it has a host of your own, change its DNS record. A server
  on Oracle Cloud that a release before EHOS 0.34.0 made has an address that changes one time. If
  a change cannot wait on such a server, such as the addresses that SSH admits, use the modules
  last applied to it: they keep the address. Run `up` without `--version` if `up` kept that
  release. A server that an earlier tool made has no release kept: give `--version` with the
  release last applied. This does not apply with `--replace`: a server made again gets a new
  address.
- `--force`: run from a copy of the installation that another installation administrator owns, or
  that you handed over
  ([Giving an installation to another installation administrator in a file](server-export.md)).
  Without it, `up` refuses, and changes nothing. With it, this copy owns the state, and every other
  copy is stale.
- `--public-certificates`: opens port 53, over UDP and TCP, for an installation that gets its
  certificates from Let's Encrypt (`ehosctl install --public-certificates`). A later `up` keeps it.
  The modules of an EHOS release before 0.27.0 cannot open port 53. `up` refuses them, and changes
  nothing: give `--version` with 0.27.0 or later.

On Oracle Cloud, `up` also refuses a plan that would take the reserved public address from the
server or delete it, with or without `--replace`, and changes nothing. The provider deletes an
address that it takes from the server, and the domain of the installation points to it. A state that an older `ehosctl server adopt` wrote is
one cause: move `~/.ehos/<installation>/` aside, and run `adopt` again.

### Log in with the right key

`up` records the path of the key that it logs in with, never the key. `tunnel`, `status`,
`server admin`, `install --switch-traefik`, `upgrade --switch-traefik` and a later `up` log in with
that key, unless you give another `--ssh-key`.

- On a new server, `up` puts the `.pub` of the key on the server. This key is the provisioning key.
- On a server that `up` made, `--ssh-key` changes nothing on the server. `up` keeps the
  provisioning key, so the `up` of another installation administrator does not replace the
  server. Only `--provisioning-key` changes it.
- An installation that `up` did not run on yet logs in with `~/.ssh/ehos_oci`.
- If the server refuses the key, the error names the key and says to give the right one with
  `--ssh-key`.

## Admit SSH from the addresses of a person

The firewall of the server admits SSH only from the addresses in its entries. Each entry has a
name, such as the name of an installation administrator or `office-vpn`, one or more blocks, and
the time it changed. The entries are in `~/.ehos/<name>/ssh_from.json`, beside the state.

- The first `up` writes the entry of the first installation administrator, with the public
  addresses of this computer.
- Each later `up` keeps every entry.
- `allow` changes one entry, and nothing else on the server.

Only the owner of the state changes the entries. A copy refuses `allow`, and prints the command
that the owner runs.

1. Admit the addresses of this computer, under your user name:

   ```sh
   ehosctl server allow --installation acme
   ```

2. Admit the addresses of another person, or of a range. Give each block of the entry: the entry
   gets these blocks alone.

   ```sh
   ehosctl server allow --installation acme --name ana --address 198.51.100.4
   ```

3. List the entries:

   ```sh
   ehosctl server allow --installation acme --list
   ```

4. Remove an entry, by its name or by the block of an entry without a name:

   ```sh
   ehosctl server allow --installation acme --remove ana
   ```

`allow` and `allow --remove` plan with OpenTofu, with the firewall rule of SSH as the target. If
the plan changes another resource, or another rule of the firewall, `allow` refuses and changes
nothing. Run `up`, which plans the whole server, then run `allow` again. `allow` needs the state
passphrase and a sign-in to the cloud account, as `up` does. `allow --list` reads only the
folder. `ehosctl` refuses to remove the last entry.

`ehosctl server admin remove` also removes the entry of the person whose name it is.

After `up`, `allow` and `allow --remove` succeed, they say to write a new
[recovery kit](server-recovery-kit.md#when-to-write-a-new-kit): an older one can hold an earlier
state of the server.

## Reach and read the server

`tunnel` opens an SSH tunnel to the Kubernetes API of the server, and writes its kubeconfig. It
takes `--port`. `tunnel` finds you by the key that you log in with, or by `--administrator`, your
name as an installation administrator. The kubeconfig holds a key of your own and a certificate
for 12 hours
([The certificate in the kubeconfig](server-admin.md#the-certificate-in-the-kubeconfig)). `status` reads the CPUs, the memory and the load of the node before it asks
Kubernetes, so it shows them when EHOS is stopped.

`status` then shows a table of the nodes: the name, the state, the version of Kubernetes and the
age of each node. The state and the age are the ones that `kubectl get nodes` shows:

- `Ready` when the node can run work, `NotReady` when it cannot, and `Unknown` when the node does
  not say.
- `SchedulingDisabled` after it when the node is cordoned.
- After that, each problem that the node reports, such as `DiskPressure`. `kubectl` does not show
  these problems.

If Kubernetes does not answer, `status` says so and shows what `kubectl` printed in place of the
table.

`status` also gives the date of the last [recovery kit](server-recovery-kit.md), or says that none
is recorded. It warns when the installation uses other keys than that kit holds. Of a key, only its
SHA-256 leaves the server. `status` compares only the keys. No warning does not mean that the kit is
current, because the state of the server can have changed since. If `status` cannot compare the keys,
it says why, and still succeeds. The comparison takes a minute at most.

## Write a new state for a server that exists

`adopt` gives back the state of OpenTofu for a server that has none on this computer. The company
that owns the installation uses it when no installation administrator is left, and its copy of
`~/.ehos/<installation>/` is old or lost. After `adopt`, `up`, `tunnel`, `status`, `server admin`
and `down` work on the server again.

Give `adopt` a new state passphrase, not the passphrase of the old copy, as
[Give the state passphrase](#give-the-state-passphrase) shows.

```sh
ehosctl server adopt --installation <name> --provider gcp --gcp-project <project> --ssh-key ~/.ssh/<name>_owner
ehosctl server adopt --installation <name> --provider oci [--oci-profile <profile>] --ssh-key ~/.ssh/<name>_owner
```

Prerequisites:

- On GCP, `gcloud`, signed in to the project with `gcloud auth login`, and the credentials that
  OpenTofu uses (`gcloud auth application-default login`). The account must be able to read the
  firewall policies in effect on a network (`compute.networks.getEffectiveFirewalls`), as the
  owner of the project can.
- On Oracle Cloud, the `oci` command, with the profile `DEFAULT` of `~/.oci/config`, or the
  profile that `--oci-profile` names. `adopt` does not record this profile. The user of the
  profile must be able to list the
  compartments of the tenancy. The user must also be able to read the network and compute
  resources of each compartment. These statements in a policy of the root compartment give the
  rights to a group that the user is a member of:

  ```text
  Allow group <group> to inspect compartments in tenancy
  Allow group <group> to read virtual-network-family in tenancy
  Allow group <group> to read instance-family in tenancy
  Allow group <group> to inspect volume-family in tenancy
  ```

  If the group is in an identity domain other than `Default`, write it as
  `group '<domain>'/'<group>'`. `adopt` needs no right to change a resource.
- A new state passphrase of at least 16 characters in `EHOS_STATE_PASSPHRASE`
  ([Give the state passphrase](#give-the-state-passphrase)).
- No state, no `server.tfvars.json` and no `installation.json` in `~/.ehos/<installation>/`. If
  the folder holds an old copy, move it aside first.

`adopt` changes nothing in the cloud account. It does these steps:

1. It takes the modules of a release, as the first `up` does: the release that `--version` names,
   else the newest.
2. It lists the resources of the account with `gcloud` or `oci`. It looks for each resource that
   the module makes, by its name `ehos-<installation>`. It also lists these resources:
   - on GCP, the firewall rules, the subnets and the instances on the network of the module, the
     network interfaces of the server on another network, and the firewall policies that apply to
     the network of the module;
   - on Oracle Cloud, in the root compartment of the tenancy and in each compartment under it, the
     gateways of each kind, the route tables, the security lists, the network security groups, the
     subnets, the DRG attachments and the instances attached to the subnet. With many
     compartments, this takes some minutes.

   On Oracle Cloud, it also reads the reserved public IP addresses of each compartment, to find
   the address of the server. It does not refuse another reserved address.
3. It refuses in three cases: a resource of the module is missing, a resource is there two times,
   or a resource of step 2 is one that the module does not make. The refusal names each resource,
   and `adopt` writes nothing. On GCP, a rule that lets traffic in from a hierarchical firewall
   policy gets a warning, because a folder or the organisation sets the policy, not the project.
   `adopt` does not list other kinds of resources, such as a route or a peering on GCP. Read the
   audit log of the account for them.
4. It writes the variables of the module from the resources:
   - the region, and the zone or availability domain;
   - the size of the server;
   - the key in the metadata of the instance;
   - the addresses that SSH admits. `--ssh-from` gives other addresses.

   It writes no SSH entry. With `--ssh-from`, it writes each block given as an entry without a
   name.

   If you give `--region`, it must be the region of the server.
5. It runs `tofu import` for each resource, into a new state that the passphrase encrypts.
6. On Oracle Cloud, it corrects the network interface of the server in the state. The import
   records the reserved address as an address of the interface itself. The module makes the
   interface without one, so the next `up` would delete the reserved address.
7. It plans with the new state. If the plan makes, removes or replaces a resource, `adopt` deletes
   the new state and refuses. Then give the release that made the server with `--version`. It also
   refuses if the plan would take the reserved address from the server. If the plan changes a
   resource in place, `adopt` warns, and names the attributes that change. The next `up` applies
   them.
8. It refreshes the state, which writes the address of the server, and changes nothing in the
   account.
9. It records the provider, the account, the region and the path of `--ssh-key` in
   `installation.json`. It does not record the profile of Oracle Cloud, which may only read the
   account.

The report shows the addresses that SSH admits now, the addresses that `--ssh-from` gave the plan
if they differ, and the provisioning key that `adopt` found. Because `adopt` writes no SSH entry,
the next `up` admits only your addresses. A person who left can have added an address to the
firewall: admit another address with `allow` only after the audit log of the account shows who
added it.

`adopt` names no installation administrator. Run `up` with `--provisioning-key` and
`--administrator` next
([Get in when no installation administrator is left](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#get-in-when-no-installation-administrator-is-left)).
On Oracle Cloud, give `up` a profile that may change the server with `--oci-profile`, unless that
profile is `DEFAULT`.
Then write a new recovery kit with
[`ehosctl server recovery-kit`](server-recovery-kit.md). Keep the old kit while you keep a copy of
the governance database or a snapshot of OpenBao from before the new kit.

`adopt` refuses AWS and OVHcloud. On these providers, a new SSH key makes the server again, without
its disk.

## Remove the server

You cannot undo `down`. EHOS makes no backups by itself. To keep a copy of the database of EHOS, run
`ehosctl server backup` first ([Backing up the database of EHOS](server-backup.md)). The copy does
not hold the databases of the applications. `down` removes:

- the server and its disk, with the database of EHOS and the database of each application on it;
- its network;
- its public address, which the provider can give to anyone. Remove the address from each rule that
  admits it, such as the rule of a mail relay.

`down` says this, with the provider, the region and the console of the installation. It removes
nothing until you type the name of the installation. A `y`, another name or no answer exits 1.

If the folder of the installation holds no state, `down` refuses, and removes nothing: the state
says what to remove. If you moved the folder or its state, move it back. If the console of the
provider shows nothing of the installation, remove the folder. If the folder holds backups of the
database of EHOS, in `backups/`, or recovery kits, in `recovery-kits/`, first move them to another
place. `status` and `tunnel` refuse such a folder too.

If the state is lost:

- On GCP and Oracle Cloud, move the folder to another place, run `ehosctl server adopt`, and then
  `down`.
- On AWS and OVHcloud, or if `adopt` refuses because a resource is missing, remove the server, its
  network and its public address in the console of the provider. On AWS and GCP, turn off the
  deletion protection of the server first.

In a copy that another installation administrator owns, or that you handed over, `down` refuses,
and changes nothing. `--force` takes the state over first.

`--yes` asks nothing. `ehosctl` accepts it only with `--installation` on the command line, so a
script names the server that it removes in its own text. If a script pipes the name in, it also
names the server.

On AWS and GCP, the modules of EHOS ask the provider to protect the server. The provider then
refuses a deletion from its console, its API or its CLI.

- On GCP, this protection also refuses a stray `tofu destroy`. So `down`, and `up --replace` when
  the plan replaces the server, lift the protection first, and change nothing else. If they stop
  after this, they say so, and give the command to run next: `down` again to finish, or `up`, which
  turns the protection on again.
- On AWS, the module of EHOS makes OpenTofu lift the termination protection when it removes the
  server (`force_destroy`).
- Oracle and OVHcloud have no such protection on an instance.

`down` keeps the folder of the installation on your computer, `~/.ehos/<installation>/`. The
folder holds the encrypted state and the variables of the server. `ehosctl server up` makes the
server again from them. `down` gives the place of the state, and a warning with the command that
removes the folder. If you do not make the server again:

1. If the folder holds backups of the database of EHOS, in `backups/`, or recovery kits, in
   `recovery-kits/`, move them to another place. `down` warns you of them. Then remove the folder.
2. Remove the copy of the folder and the state passphrase from the password manager that the
   installation administrators share. Keep the passphrase if another installation uses it, such as
   one in a folder that you moved. Keep it also while a backup of the database of EHOS opens with
   it. Keep the SSH key if you use it for another server. Keep the file that `ehosctl server
   recovery-kit` wrote while you keep a snapshot of OpenBao or a copy of the governance database: it
   holds their keys. Keep each separate copy of these keys as long. The file does not hold the
   pseudonym key of the role `ei`. If the role ran, keep this key while you keep a copy of the
   governance database. Then the company that owns the installation removes its recovery kit.
   If no other installation pulls with the machine account that the cluster pulls images with,
   revoke each of its tokens. Remove the account, or its access to the packages. Then remove its
   sign-in and its token from the shared password manager and from the recovery kit.
3. If `ehosctl` knows the installation, `down` gives a second warning with two commands. Run
   them. `ehosctl logout` removes your sign-in to the installation from this computer.
   `ehosctl installations remove` removes the installation from the list of `ehosctl`.

## Next steps

- [Install EHOS on the server](install.md)
- [Back up the database of EHOS](server-backup.md)
- [Invite the first person](server-invite.md)
- [Add and remove the installation administrators of the server](server-admin.md)
- [Admit SSH from the addresses of a person](#admit-ssh-from-the-addresses-of-a-person)
- [Hand the installation to another installation administrator](server-handover.md)
