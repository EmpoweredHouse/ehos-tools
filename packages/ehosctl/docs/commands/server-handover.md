# Handing an installation to another installation administrator

`ehosctl server handover` prints what another installation administrator needs to take over an
installation, and the commands that each of you runs. This page is for the installation
administrator who gives the installation. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

```sh
ehosctl server handover --installation acme --email ada@example.com
ehosctl server handover --installation acme --json
```

The command reads the files of the installation in `~/.ehos/<name>/` and the configuration of
`ehosctl`. It contacts nothing, changes nothing and shows no secret. The commands are for a POSIX
shell, such as sh, bash or zsh. fish reads them in another way. The copy of the installation goes
in a file that `ehosctl server export` encrypts to the key of the person
([Giving an installation to another installation administrator in a file](server-export.md)).

## Before you start

- The installation has a server on this machine: `ehosctl server up` made it here, or you restored
  a copy of the installation.
- Give `--email` with the email of the person. Without it, the commands say `EMAIL` in its place.

## What the command prints

The sections come in this order:

1. **If the person needs to be an installation administrator.** An installation administrator gets
   root on the server and administrator access to the cluster. `ehosctl server admin remove` takes
   back their own key, and takes their user out of each binding. It does not take back the key that every
   administrator shared while the server has it, a copy of the state, or access that the person
   made. It also does not take back a kubeconfig with the administrator certificate of k3s that
   `tunnel` wrote for the person with the shared key: that certificate works for up to a year
   wherever the API server of the cluster answers, on the server and from inside the cluster. A
   developer who deploys applications does not need it. Invite a developer as a person, and
   give them the CA file only.
2. **What goes in the shared password manager:** the state passphrase, and the token of the
   machine account that the cluster pulls images with. The company that owns the installation gets
   a copy of each for its recovery kit. You do not hand over an SSH key.
3. **The company that owns the installation keeps a recovery kit of its own.** The company owns
   the cloud account, and only its people change the roles there. A server in an account that is
   not the company's moves to the company's account only as a new server. The section gives
   the `ehosctl server recovery-kit` that writes the kit as one encrypted file. The file holds the
   state passphrase, a copy of the installation, OpenBao's key and the key of second factors
   ([Writing the recovery kit of an installation](server-recovery-kit.md)). The file does not hold
   the pseudonym key of the role `ei`. If the role runs, or ran, the company also keeps a backup of
   this key. The company also keeps
   the sign-in and token of the machine account that the cluster pulls images with. The company keeps it apart from the password manager of the installation administrators,
   and uses it when no installation administrator is left. On Google Cloud, and on Oracle Cloud from EHOS 0.34.0, the server then
   keeps its disk. On AWS and OVHcloud, the section says that a new key makes the server again.
4. **How to add the person to the server.** The person makes an SSH key of their own with
   `ehosctl server admin key`, in `~/.ssh/ehos_<installation>_admin`, and sends you its `.pub`
   file. You run
   `ehosctl server admin add` with it, and compare the fingerprint with theirs. If this workstation
   has no installation administrator of its own yet, the section first gives the commands that add
   you. It also gives the `admin remove` that the person runs if you leave, and the
   `admin remove shared` that ends the shared key once each administrator has a key of their own,
   and the steps that replace the token of the machine account after you leave
   ([The installation administrators of a server](server-admin.md)). On Google Cloud, the `up`
   before it keeps the address of the person, so that SSH still admits them.
5. **OpenBao's key, which you do not hand over.** The person reads it from the cluster with their
   kubeconfig. The copy outside the server is a backup for a lost server, in the recovery kit of
   the company that owns the installation. If `ehosctl install` did not warn you of the key on this
   machine, the section says that `ehosctl server recovery-kit` writes the backup. The command needs
   EHOS 0.48.0 or later. With an earlier one, the section says to back up the key by hand first, and
   then to upgrade.
6. **The key of second factors, which you do not hand over.** EHOS 0.48.0 or later has this key. The
   person reads it from the cluster with their kubeconfig. The copy outside the server is a backup,
   in the recovery kit of the company that owns the installation. If EHOS runs on a restored
   governance database without this key, it refuses every code from an app. If `ehosctl` did not
   warn you of the key on this machine, the section says that `ehosctl server recovery-kit` writes
   the backup.
7. **The pseudonym key of the role `ei`, which you do not hand over.** The installation has this key
   if the role runs, or ran. The person reads it from the cluster with their kubeconfig. The copy
   outside the server is a backup, in the recovery kit of the company that owns the installation.
   The file that `ehosctl server recovery-kit` writes does not hold this key. If the key is lost
   after a recipient has read, EHOS refuses every read of every recipient. If `ehosctl` did not warn
   you of the key on this machine, the section gives the command that makes the backup.
8. **What the person makes for themselves:** a sign-in to the cloud account, and a
   `GITHUB_TOKEN` of their own, which GitHub needs only for private releases or many requests. If the
   cluster pulls with the token of a machine account, the person runs `ehosctl install` with it as
   `GHCR_TOKEN`. A person of the company that owns the installation gives the
   sign-in the role that the provider needs, such as `roles/compute.admin` on Google Cloud. On Oracle Cloud, the section names the profile of
   `~/.oci/config` that their `server up` reads, with the tenancy and the region of the server.
9. **How to let the person into EHOS:** an invitation, and the role `ehos.administrator` on the
   whole platform.
10. **The certificates.** With certificates from Let's Encrypt, the person signs in with no CA file.
   With the own CA of the installation, the section gives the CA file and its SHA-256 fingerprint,
   which you send over another channel.
11. **Hand over the installation, or give a copy.** Only the owner of the state runs
   `ehosctl server up` and `down`, and `ehosctl` refuses them in a copy. The section first gives
   the addresses that SSH admits now, and the `up` that adds the address of the person. Run it
   before you give a copy. Then the section gives the `export --hand-over` that gives the state to
   the person, and the `export` that gives a copy.
12. **What the person runs on their machine:** `server import` with the file, then
   `install --version` with the version that runs, and `login`. `import` prints the `allow` and the
   `tunnel` of a hand-over, or the `tunnel` of a copy. Their `server tunnel` writes a kubeconfig
   with a certificate of their own.
13. **The steps in the password manager.** If the 1Password CLI, `op`, is on the path, the section
   gives its commands. The state passphrase goes to `op` through a pipe, from
   `EHOS_STATE_PASSPHRASE`, so it shows on no command line. If the variable is not set or is
   empty, `op` makes no item. Without `op`, the section gives the steps in the 1Password app and
   in Apple Passwords.

## Limits

- `ehosctl` does not know the version of EHOS that runs without the cluster. The command says
  `VERSION`, and `ehosctl versions` shows it.
- For the same reason, `ehosctl` does not know if the installation runs the role `ei`.
- `ehosctl` also does not know if the installation names a Secret of its own for the pseudonym key.
  The command that makes the backup reads the Secret that EHOS makes. If the installation names
  another Secret, put its name in the command.

## JSON

With `--json`, the command prints one object with the facts of the installation and the sections.
The facts are the provider and its place, the SSH key, the addresses that SSH admits, the
installation administrator of this workstation, the certificates, the host of the console and the email. Each section has an `id`, a `title` and its `parts`. Each part has a `text` and its
`commands`.

## Next steps

- [Giving an installation to another installation administrator in a file](server-export.md)
- [Writing the recovery kit of an installation](server-recovery-kit.md)
- [The server under an installation](server.md)
- [Inviting a person as the operator](server-invite.md)
- [The installation administrators of a server](server-admin.md)
- [Share an installation with another installation administrator](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#share-an-installation-with-another-installation-administrator),
  in the installation guide of eh-os
