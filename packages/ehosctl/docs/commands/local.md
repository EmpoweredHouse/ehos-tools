# Running EHOS on your computer

`ehosctl local` runs a released EHOS on your computer, in Docker. Use it to try EHOS, or an
application on EHOS, before you have a server. Only your computer reaches it, at
`https://ehos.localhost`. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

```sh
ehosctl local up --email ada@example.com
ehosctl login https://ehos.localhost
ehosctl whoami --installation local
ehosctl local setup
```

The EHOS on your computer is for trials. Real data belongs on a server:
[The server under an installation](server.md) says how to make one.

## Prerequisites

- Docker on this computer: Docker Desktop, OrbStack, Colima or Docker Engine. On Linux, Docker
  Engine 28 or later. A Docker host on another computer, such as one that `DOCKER_HOST` names
  over SSH, is refused.
- Docker has 4952 MiB of memory, 2 CPUs and 20 GB of disk for EHOS. If it has less, `up` warns
  you and continues.
- Ports 443 and 5111 of this computer are free. EHOS uses 443, and its registry uses 5111.
- No other Docker network uses addresses in 10.249.0.0/24. The cluster `ehos-local` always
  makes its Docker network on that subnet.
- mise, installed as the
  [golden path](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/golden-path.md)
  says. `ehosctl local` installs k3d, Helm and kubectl with it.

## Start EHOS

1. Run `ehosctl local up --email` with your email address.
2. `up` checks Docker, the ports, the subnet and the release. Then it lists what it adds to
   this computer: the tools, the cluster `ehos-local` and the directory `~/.ehos/local`.
3. Answer `y` to add them. `up` installs the newest release of EHOS. This takes some minutes.
4. `up` prints a link that signs you in one time, within 15 minutes. Open it in your browser.
   You are now the administrator of this EHOS.
5. Within 10 minutes, open your account in EHOS and set a password. The link sets no password,
   and `ehosctl login` asks for one. EHOS shows "You changed your password." After 10 minutes,
   EHOS asks you to sign in again: run `ehosctl local invite EMAIL` for a new link.
6. Run `ehosctl login https://ehos.localhost` to sign in with `ehosctl`. It opens EHOS's log-in
   page in your browser, where you type the password.

Copy the link only to your browser. Whoever opens it first becomes the administrator.

With `--yes`, `up` asks nothing and prints no link. A link is also not printed when the output of
`up` is not a terminal, such as in a log. Then run `ehosctl local invite EMAIL` in a terminal of
your own.

`--version` installs another release, such as `--version 0.51.0`. `up` refuses a release that
does not name the oldest Kubernetes it runs on. It also refuses a release that needs a later
Kubernetes than this `ehosctl` makes.

If `up` stops before it ends, run it again. It continues with the cluster that it made. To stop
it yourself, read [Stop a command before it ends](#stop-a-command-before-it-ends).

## Reach the EHOS on your computer

The installation `local` is never the current installation. So a command that you type for a
server never goes to your computer by accident, and the reverse. A command reaches `local` only
when one of these names it:

- `--installation local`
- the variable `EHOSCTL_INSTALLATION=local`
- the link of a project, which `ehosctl link --installation local` makes

With a link, you do not type the option in the folder of the project. The link replaces an earlier
link of that project. If a command finds no link, it goes to the current installation, which can be
a server of your company. So give `--installation local` to a command that writes a secret or
removes something. [Link a project to an installation](installations.md#link-a-project-to-an-installation)
says when a project has a link.

`ehosctl login https://ehos.localhost` gives the name `local` to this address. Any other address
on this computer gets the name `localhost`.

## Prepare it for applications

Before you deploy an application, run `ehosctl local setup` once. It acts as you, with the
sign-in of `ehosctl login https://ehos.localhost`. It changes only what is missing:

1. It classifies the resource `trial`, the PostgreSQL server in the cluster, for non-production
   environments.
2. It makes sure that one environment template is the default. If none is, it makes `sandbox` the
   default, and creates `sandbox` if it is not there.
3. It gives `trial` for PostgreSQL in the default environment template. An ephemeral environment
   from that template then gets its database on `trial`.

`setup` prints a line for each item, and a `✓` for each item that it changed. A second run changes
nothing. `setup` always goes to `local`: it does not accept `--installation`.

If you made another environment template the default, `setup` uses it. If the default gives
another resource for PostgreSQL, `setup` keeps it, and prints the command that gives `trial`
instead. If `trial` serves production, `setup` refuses. Production data belongs on a server.

If `ehosctl` knows `local` at another address than `https://ehos.localhost`, `setup` refuses and
changes nothing. The message gives the commands that remove that installation.

## Deploy an application

The cluster has a registry of its own. Send the image of your application there, then deploy it
with the reference that `push` prints.

1. Build the image in Docker, such as `docker build -t shop:local .`.
2. Run `ehosctl local push shop:local`. `push` gives the image the tag `local` in the registry and
   prints its reference, with its digest.
3. Run the `ehosctl deploy` command that `push` prints. Replace `APPLICATION` with the
   application, `ENV` with the environment, and `BUNDLE` with the bundle of the application.

The name in the registry is the last part of the name of the image, such as `shop`. `--name` gives
another name. A name has lowercase letters, digits, and `.`, `_` or `-` between them. `--json`
prints the reference and the digest as JSON.

The registry is on this computer only. A server cannot pull an image from it.

## Move it to a later release

`ehosctl local upgrade` moves the EHOS on your computer to the newest release of EHOS. `--to`
names another release, such as `--to 0.52.0`. The data stays.

Copy out the data that you must keep before you upgrade. `upgrade` runs the migrations of the new
release, and a migration cannot be undone.

1. Run `ehosctl local upgrade`.
2. `upgrade` says from which release to which release it moves EHOS. Answer `y`. `--yes`
   answers for a script.
3. `upgrade` installs the release and waits until EHOS is ready.

`upgrade` refuses in these cases, and changes nothing:

- The release is earlier than the release that runs. Migrations do not run backwards. To go back,
  run `ehosctl local down`, then `ehosctl local up --version` with the release.
- The release needs a later Kubernetes than the cluster runs. k3d cannot move a cluster to another
  Kubernetes. Make the cluster again with `ehosctl local down` and `ehosctl local up`.
- The release does not name the oldest Kubernetes that it runs on.

If an earlier move to a later release stopped before it ended, such as when your computer
stopped, the database can be at that release. Then `upgrade` refuses a release earlier than that
one too, and ends the move with that release or a later one.

If the release runs already, `upgrade` changes nothing. If an earlier `ehosctl` made the cluster,
`upgrade` warns you that the cluster lacks something that this `ehosctl` adds, and continues.

## Stop and start it again

`ehosctl local stop` stops the cluster and gives its memory back. The data stays.

`ehosctl local start` starts it again. After a restart of your computer or of Docker, the cluster
stays stopped until you run `ehosctl local start`. The data stays. The node of the cluster keeps
one address in Docker. If the load balancer or the registry of the cluster holds that address,
`start` stops it and starts the node first.

If an upgrade stopped before it ended, such as when your computer stopped, `start` and `up`
install the release of that upgrade again. If that release is older than the one that ran before,
they install the release that ran before: that EHOS may have changed the database.

To end it with `ehosctl local upgrade`, give the release that `start` installs with
`--to VERSION`. Without `--to`, `upgrade` moves EHOS to the newest release, which can be a later
one.

`ehosctl local status` shows the cluster, if it runs, the release of EHOS, the pods of EHOS and
the disk that its containers use. It changes nothing.

## Stop a command before it ends

Ctrl-C stops `ehosctl` at once, with exit code 130. `ehosctl` says nothing after Ctrl-C. So
before `up`, `upgrade` or `start` installs EHOS, it tells you what to do after Ctrl-C: run the
same command again to finish it.

Helm, the tool that installs EHOS, runs apart from `ehosctl`. After Ctrl-C, Helm can continue and
finish the install, or stop before it ends. The command that you run next does this:

- It refuses for 2 minutes at most, while the stopped command still holds the Lease of the
  installation. The Lease lets one install run at a time. The message says when it expires.
- If the change of Helm is not finished, it refuses until the time that it names. Then no Helm
  of the stopped command can still run.
- Then it ends the change that stopped. If Helm finished the install, it keeps that EHOS.

To stop a command and Helm together, send SIGTERM to `ehosctl`, for example with `kill`. `ehosctl`
then ends Helm, frees the Lease, and exits with code 143. Helm marks its change as failed when it
ends. So the command that you run next usually does not refuse for the Lease, or until a time. If
Helm does not end within 10 seconds, `ehosctl` ends it by force. Then the next command refuses as
after Ctrl-C. The page [Output and exit codes](output.md#exit-code-143) gives the steps.

## Remove it

`ehosctl local down` deletes the cluster with EHOS and all its data. It asks first, and `--yes`
answers for a script. It deletes only the files that `up` made in `~/.ehos/local`. It keeps the
address of `local` and the links of projects to it. So a command in such a project does not go
to another installation.

These stay on your computer, and `down` gives the command that removes each:

- the sign-in to `local`: `ehosctl logout --installation local`
- the installation in `ehosctl`: `ehosctl installations remove local`
- the images of k3s, k3d and the registry in Docker
- the tags that `ehosctl local push` gave your images in Docker
- the tools that mise installed

## What can go wrong

| Message | Cause | What to do |
| --- | --- | --- |
| The name local is taken. | `ehosctl` knows another installation `local`, at another address or as a server. | Run the commands that the message gives. To keep that installation, sign in to it again under another name first. |
| `ehosctl local` needs ports 443 and 5111. | Another program uses port 443 or 5111, such as the developer's cluster of eh-os. | Stop that program. For the developer's cluster, run `mix ehos.cluster stop` in eh-os. |
| The container … holds …, the address of the node of ehos-local. | k3d gives the node of the cluster a fixed address in its Docker network. Another container on that network has the address now. | Run the `docker network disconnect` command that the message gives. Then run `ehosctl local start` again. |
| `ehosctl local` needs the subnet 10.249.0.0/24 for its Docker network, and another network holds a part of it. | Another Docker network uses some or all of these addresses, such as the network of another k3d cluster. Docker makes no network on a subnet that overlaps another. | Run the `docker network inspect` command that the message gives, to see what uses the network. Remove it only if you do not need what runs on it: this can delete data. If it belongs to a cluster, remove that cluster with its own tool. |
| `k3d` failed … Docker refused the network of the cluster. | Another Docker network took a part of 10.249.0.0/24 after `up` checked it. | Run `docker network ls` to find it, then do as for the message above. |
| `ehosctl local` runs EHOS only on the Docker of this computer. | `DOCKER_HOST` or the Docker context names another computer. | Use a Docker on this computer. |

## Next steps

- [Signing in](login.md)
- [Linking a project to an installation](installations.md)
- [The server under an installation](server.md), for real data

## Background

- [eh-os D-268](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0268-ehosctl-local-runs-a-released-ehos-in-a-k3d-cluster-of-its-own-on-a-person-s-computer-with-the-code-that-mix-ehos-cluster-uses.md):
  why `ehosctl local` runs a released EHOS in a cluster of its own.
