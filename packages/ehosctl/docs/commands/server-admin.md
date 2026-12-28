# The installation administrators of a server

Each installation administrator reaches the server with an SSH key of their own. So you can take
the access of one person away and keep the access of the others. The `ehosctl server admin`
commands add, remove and list the installation administrators of a server. This page is for the
installation administrator. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

```sh
ehosctl server admin list                              # who can reach the server, and how
ehosctl server admin add bob --public-key bob.pub      # give bob access with a key of their own
ehosctl server admin remove bob                        # take the access of bob away
```

These are platform commands. They change the server over SSH, with the key that you log in with.
They read the address of the server from the state, so they need the state passphrase. `add` and
`list` need no cloud account. `remove` needs a sign-in to it when it removes the SSH entry of the
person.

## What an installation administrator has on the server

An installation administrator has a name, an id of 8 hexadecimal digits that `ehosctl` makes, and
one public SSH key. A name has 1 to 31 lowercase letters, digits and hyphens, and starts with a
letter. The server keeps each installation administrator in two places:

- A line in `/home/ubuntu/.ssh/authorized_keys`: `<key> ehos-administrator:<name>:<id>`. With this
  line, the person logs in to the server as `ubuntu`, who has `sudo`.
- A ClusterRoleBinding `ehos-administrator-<name>-<id>`, which binds the Kubernetes user
  `ehos-administrator:<name>:<id>` to `cluster-admin`.

If you remove a person and add them again with the same name, they get a new id. So the new
person is a new Kubernetes user.

## Name the first installation administrator of a new server

When you make a server, `up` makes you its first installation administrator. After the first boot,
`up` adds you with the key that you log in with. By default, your name is your user name on your
workstation, from `USER`, else `LOGNAME`:

- `up` writes the name in lowercase.
- Each character other than a letter, a digit or a hyphen becomes a hyphen.
- The name starts at the first letter, and has 31 characters or fewer.

To give another name, use `--administrator`:

```sh
ehosctl server up --provider oci --administrator ada
```

If `up` cannot make a name from your user name, for example `1001`, it refuses to make a new
server, before it changes anything, and asks for `--administrator`. If `up` makes the server again,
as after `down`, it refuses after the apply. Run `ehosctl server up --administrator NAME` then.

Without `--administrator`, `up` names nobody:

- on a server that an `up` with another user name made, as in a folder copied from another
  workstation;
- on a server that has an installation administrator already;
- on a server that an earlier version of `ehosctl` made.

On a server that an `up` with another user name made, `up --administrator` refuses too. Ask an
installation administrator to add you with `admin add`. If none is left, see
[Get in when no installation administrator is left](#get-in-when-no-installation-administrator-is-left). `up` tells the person who made the server
from another person by the user name alone: two people with the same user name, such as `ubuntu`,
are one person to it.

The report shows your name and your Kubernetes user. `up` then warns that one installation
administrator remains. Add a second one: if the only one loses their key, nobody can reach the
server over SSH.

## Add an installation administrator

Prerequisites:

- You are an installation administrator of the server, with the folder of the installation and the
  state passphrase.
- The new person has a workstation with `ehosctl`.

1. The new person makes a new key on their workstation:
   `ssh-keygen -t ed25519 -f ~/.ssh/ehos_<installation>`. If the shared key is in that file, they
   choose another name.
2. The new person sends you the `.pub` file. The `.pub` file is a public key. The private key stays
   on their workstation.
3. Run `ehosctl server admin add <name> --public-key <file>`. `ehosctl` takes one `ssh-ed25519` or
   `ecdsa-sha2-nistp256` key, with no options such as `from=`.
4. Compare the fingerprint that the report shows with the fingerprint of the person:
   `ssh-keygen -l -f ~/.ssh/ehos_<installation>.pub`. If the two differ, remove the person at once.
5. Give the person a copy of the folder of the installation and the state passphrase, as
   `ehosctl server handover` says.
6. The new person runs `ehosctl server tunnel --ssh-key ~/.ssh/ehos_<installation>`.
   `ehosctl` finds the person by their key on the server, records the name and the id on their
   workstation, and writes a kubeconfig with a certificate of their own.

`add` first writes the line in `authorized_keys`, then makes the ClusterRoleBinding. If `add`
stops between the two, run it again with the same name and key: it makes the ClusterRoleBinding
only.

## Remove an installation administrator

Run `ehosctl server admin remove <name>`. `ehosctl` first removes the line of the person in
`authorized_keys`. Then it removes the user of the person from each ClusterRoleBinding and
RoleBinding. It deletes a binding when no other subject is left in it. The certificates of the
person stop working at once, because no binding names their user any more.

If an SSH entry has the name of the person, `remove` then removes that entry too
([Admit SSH from the addresses of a person](server.md#admit-ssh-from-the-addresses-of-a-person)).
This step plans with OpenTofu, so it needs a sign-in to the cloud account, and it holds the lock
of the installation. Give `--region`, `--aws-profile`, `--gcp-project`, `--oci-profile` or
`--os-cloud` as for `up`, if your sign-in is not the one `up` recorded. `remove` keeps the entry
and warns in these cases:

- This computer does not own the state. The warning gives the `allow --remove` command that the
  owner of the state runs.
- The entry is the last one. `ehosctl` keeps at least one. Admit SSH from another entry with
  `allow`, then run the command that the warning gives.
- The plan or the apply fails. The warning says why, and gives the command to run later. What
  OpenTofu printed shows below it. If the change may already be on the firewall, the warning gives
  `allow --list` in its place, to see the entries that are left.

If `remove` stops after the server confirmed the file without the line, the person cannot log in
over SSH with their key. A ClusterRoleBinding or RoleBinding of the person can stay. The person can
use it through an SSH tunnel that is still open, or with another key that the server accepts, such
as the shared key. Run the command again: it removes the ClusterRoleBindings and RoleBindings that
are left.

### What occurs when the guest agent of GCP can put the key back?

On GCP, the guest agent of GCP writes each key in the metadata of the instance and of the project
to the server. It makes a user with `sudo` for each user in the metadata. So `remove` first reads
that metadata on the server, with no credential of GCP. It also reads the `authorized_keys` of
each other user on the server, where the agent writes such a key. The key can come back in four
cases:

- The metadata holds a key of the person, for any user.
- The `authorized_keys` of another user holds a key of the person. The agent removes it on its next
  run after the metadata no longer holds it.
- A line of the agent in `authorized_keys` holds a key of the person, and the metadata does not.
- `remove` cannot read the metadata.

In each case, `remove` removes the line and the ClusterRoleBindings and RoleBindings of the person.
It keeps a comment with their key in `authorized_keys`, which sshd does not read. Then it fails, and
says which case it found. The person can still log in over SSH until you do the step that it gives:

1. Do the step for the case that `remove` found:
   - Remove the key from the metadata in GCP.
   - Wait until the agent removes the key from the server.
   - Make sure that `curl` and `base64` run on the server.
2. Run `ehosctl server admin remove <name>` again. It reads the comment, and checks the metadata
   again. When the key cannot come back, it removes the comment and succeeds.

`admin list` warns while such a removal is not finished. `admin add` refuses the same name until it
is finished.

When the key cannot come back, `remove` reads `authorized_keys` again 2 seconds after it changes
the ClusterRoleBindings and RoleBindings. If a key of the person is back on a line, `remove` fails,
says what it did before, and says what to do.

After `remove` succeeds, it says to write a new
[recovery kit](server-recovery-kit.md#when-to-write-a-new-kit). On a computer that does not own the
state, it says to ask the owner for one.

### What does `remove` refuse?

`remove` refuses:

- the last installation administrator. An installation always has at least one. When one remains,
  `up`, `tunnel`, `admin list` and `doctor` warn.
- on GCP, the person whose key is the provisioning key. The guest agent of GCP writes that key
  back from the metadata of the instance. First give the key of another installation
  administrator to `up --provisioning-key`, then remove the person.
- a change that removes the key that you log in with. Ask another installation administrator to
  remove you.

`remove` does not end the other ways in of the person:

- an SSH session that is open;
- their access to the cloud account, which can put a key on the server or make the server again;
- their copy of the state and its passphrase;
- an address that SSH admits in an entry of another name, or without a name. `remove` removes
  only the entry with their name. `ehosctl server allow --list` shows the entries;
- access that they made while they were an installation administrator, such as a binding or a
  ServiceAccount. `admin list` shows each binding to `cluster-admin`;
- a kubeconfig with the administrator certificate of k3s, which `tunnel` wrote for them with
  `ehosctl` 0.49.0 or earlier, or with the shared key. That certificate is in the group
  `system:masters`, which no binding grants, so `remove` cannot take it back. It works for up to
  a year, and `admin list` cannot show it. The API server of the cluster answers only on the
  server and from inside the cluster: without an SSH key that the server takes, the certificate
  does not reach it from a workstation, once the SSH sessions they have open close.

## See who can reach the server

`ehosctl server admin list` shows:

- each installation administrator, with the fingerprint of their key and their ClusterRoleBinding;
- each line in `authorized_keys` that names nobody, with the lines of the guest agent of GCP;
- each other subject bound to `cluster-admin`, or to a role that gives each verb on each resource.
  The subjects of k3s are not shown;
- each certificate signing request that the cluster still lists;
- a warning for a person who is in one place but not in the other.

`ehosctl doctor` shows the same, after its checks of this machine, for the installation that
`--installation` or `EHOSCTL_INSTALLATION` names. If neither names one, `doctor` reads no server.
It does not count what it reads in its exit code.

## Get in when no installation administrator is left

The company that owns an installation keeps the folder of the installation and the state
passphrase. If no installation administrator is left, the company can name itself one with those
and its role in the cloud account: on GCP, and on an Oracle Cloud server made with EHOS 0.34.0 or
later.

Prerequisites:

- A copy of the folder of the installation, made after the last `up`, and the state passphrase.
  An `up` from an older copy can make a second server. It refuses a plan that removes or replaces
  a resource: do not answer that refusal with `--replace`, which makes the server again without its
  disk. [Get in when no installation administrator is left](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#get-in-when-no-installation-administrator-is-left)
  says how to check the copy against the audit log of the cloud account.
- On GCP, a role in the project that changes its roles, such as Owner. `roles/compute.admin`
  changes the instance, but cannot remove the roles of the people who left.
- On Oracle Cloud, membership of the group `Administrators` of the tenancy, or a policy that
  manages instances, users and groups.
- A new SSH key of your own, which the server does not have yet.

1. Remove the access of each person who left to the cloud account. On GCP, remove their roles in
   the project. On Oracle Cloud, remove them from the groups of the tenancy, and delete their API
   keys.
2. Make the key of the company the provisioning key, and name yourself with it:

   ```sh
   ehosctl server up --installation acme --ssh-key ~/.ssh/acme_owner \
     --provisioning-key ~/.ssh/acme_owner.pub --administrator owner
   ```

   `up` changes the key in the metadata of the instance, and the server keeps its disk. On GCP,
   the guest agent of GCP writes the key, and removes its line with the provisioning key from
   before. On Oracle Cloud, a timer on the server adds the key on a line `ehos-provisioning-key`
   within 2 minutes, and `up` waits for it. The key from before still logs in from the line of an
   installation administrator, or from `shared`, until step 3 removes it. If you made the folder
   again with `adopt`, it has no SSH entry: SSH admits your addresses in place of the addresses
   from before. Otherwise, `up` keeps the entries, and you remove an entry of a person who left
   with `ehosctl server allow --remove`.

3. Add the new installation administrator with `admin add`, and remove each person who left with
   `admin remove`. If `admin list` shows `shared`, remove it with `admin remove shared`.

`up` names you beside the installation administrators the server has only when the provisioning
key is the public key of `--ssh-key`, and no line on the server holds it but the line of the guest
agent of GCP or the line `ehos-provisioning-key`. Otherwise `up` refuses, because another person
can hold that key. It refuses after
the apply: the provisioning key is then the key that you gave. If `up` stops after the apply, run
it again with the same options to finish.

The list shows the keys in the file of the user `ubuntu` only. A person who left had root on the
server, and can have left access in another place. If you do not trust them, make a new server.

You stay an installation administrator with the provisioning key. On GCP, `admin remove` refuses
to remove you while your key is the provisioning key: first move the provisioning key to the key of
another installation administrator with `up --provisioning-key FILE`. On Oracle Cloud, the server
adds a key from the metadata only when the key there changes: a provisioning key that `admin
remove` took off comes back only after another key was the provisioning key. Whoever may update
the instance in Oracle Cloud (`use instances`) can put a key on the server this way.

On AWS, OVHcloud and an Oracle Cloud server made before EHOS 0.34.0, a new provisioning key
makes the server again, and everything on it is lost. On such an Oracle Cloud server, `up` refuses
the key unless you give `--replace`.

## Move an installation made before

On an installation made before, each installation administrator has the same key, the shared key.
The shared key is the provisioning key, the key that the server took on its first boot.

1. Run `admin add` for each person, each with a new key of their own. The first `add` names the
   line of the shared key `ehos-administrator:shared`. On GCP, it adds a line with that name beside
   the line of the guest agent.
2. Each person runs `ehosctl server tunnel --ssh-key <their new key>`. This replaces the
   kubeconfig with the shared certificate of k3s on their workstation.
3. When each person has access of their own, remove the shared key: `admin remove shared`. On GCP,
   first give the key of one installation administrator to `up --provisioning-key`.

After step 3, `tunnel` refuses a key that is on the line of no person.

Step 3 does not end the copies of the administrator certificate of k3s that `tunnel` wrote before.
Each still works for up to a year. After step 3:

- Each person deletes the shared private key on their workstation.
- Each person deletes a kubeconfig that `tunnel` wrote with the shared key or with `ehosctl` 0.49.0
  or earlier, and runs `tunnel` again with their own key.

`admin remove shared` refuses while no person has access of their own.

A copy of the administrator certificate of k3s that someone kept reaches the API server only from
the server or from inside the cluster. Once the shared key is gone, a person without a key of their
own cannot open a new SSH session, or a new tunnel. An SSH session that is open, and its tunnel,
last until it closes: end it on the server, for example with `sudo pkill -u ubuntu sshd`, which
also ends your own. This does not end a process that the person started, such as a `tmux` session,
a job under `sudo` or a timer: look for these with `ps -eo user,pid,lstart,cmd` and
`systemctl list-timers`.

`ehosctl` 0.51.0 to 0.54.0 could rotate the client CA of the cluster. If such a rotation stopped
part way on your server, EHOS can be stopped and a copy of the keys of k3s can be on its disk. On
the server, `sudo test -e /var/lib/ehosctl/client-ca` succeeds then. Finish or undo it first with
`ehosctl server rotate-client-ca --installation <name>` of 0.54.0, for that installation. Run
that version with `mise exec github:EmpoweredHouse/ehos-tools@0.54.0 -- ehosctl …`.

## The certificate in the kubeconfig

`ehosctl server tunnel` writes a kubeconfig with a key and a certificate of your own, when a line
on the server names you and holds the key that you log in with:

1. It makes an Ed25519 key on your workstation. The key does not leave it.
2. It makes a certificate signing request for your Kubernetes user, with no group, for 12 hours.
3. It checks the request that the cluster made, and approves it on the server, as root.
4. It checks that the certificate is for your key and lasts no longer than 12 hours, with
   10 minutes for the clock of the cluster, and writes the kubeconfig.

`tunnel` keeps the certificate while it has 1 hour or more left, and while the CA of the cluster
signed it. Else it issues a new one. If your kubeconfig is stolen, the thief has access for
12 hours at most, or until an installation administrator removes you.

`tunnel` reads the lines on the server each time, and records the name and the id of the person
whose line holds your key. So a folder of the installation that you copied from another
workstation does not give you the certificate of that person. If a person was removed and added
again, `tunnel` records their new id. With `--administrator <name>`, `tunnel` checks that the line
of that name holds your key.

If `tunnel` cannot read the lines, as while k3s restarts, it keeps the certificate in your
kubeconfig when these are true:

- your workstation records you, and you log in with the key whose line named you;
- the CA of the cluster signed the certificate, and it has 1 hour or more left.

Then it opens the tunnel, and warns. Otherwise it fails. It does not copy the administrator
certificate of k3s while it cannot read the lines.

If the key that you log in with is on the line of no person, and the server still has the shared
key, `tunnel` copies the administrator certificate of k3s, and warns. The server still has the
shared key when one of these is true:

- it has a line named `shared`;
- the provisioning key is on a line that names nobody, and on no person's line;
- no installation administrator has a key on the server yet.

That certificate is the same for each person, and works for a year. Ask an installation
administrator to add you, then run `tunnel` with your own key.

If the server has no shared key, `tunnel` refuses a key on the line of no person. So `tunnel` does
not copy the administrator certificate of k3s from a server where each person has a key of their
own. A person who can log in can still read that file on the server with `sudo`.

## What occurs when ehosctl writes authorized_keys

The guest agent of GCP, cloud-init and, on Oracle Cloud, the timer that adds a new provisioning
key also write `authorized_keys`. The timer takes the same lock as `ehosctl`. `ehosctl` keeps the
lines of the guest agent of GCP as they are, and writes the file with care:

1. It takes a lock on the server. If another `ehosctl` holds the lock for 2 minutes, it stops, and
   changes nothing.
2. It writes the file only if the file did not change after `ehosctl` read it. If the file
   changed, `ehosctl` reads the server again and makes the change again from the new file. It keeps
   the lines that another program wrote. It tries the write 3 times at most, 2 seconds apart. It
   stops, and changes nothing, if the line of an installation administrator or of `shared`
   changed, or if the file changed each time. Run the command again.
3. It keeps the previous file, and puts the new file in place.
4. It logs in again with your key. If the server refuses the key, the server puts the previous file
   back within 60 seconds.
5. It checks that the file is still the file that it wrote. The guest agent of GCP takes no lock,
   and can write the file again right after `ehosctl`. If the file changed, `ehosctl` reads it
   again:
   - If each line of an installation administrator and of `shared` is as `ehosctl` wrote it,
     `ehosctl` goes on with the next step.
   - If not, `ehosctl` makes the change again from step 2, within the same 3 attempts. It changes
     no ClusterRoleBinding or RoleBinding before the change is in the file.

## Next steps

- [The server under an installation](server.md)
- [Hand the installation to another installation administrator](server-handover.md)
