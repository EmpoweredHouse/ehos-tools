# Upgrading EHOS on the server

`ehosctl upgrade` moves EHOS on the server of an installation to another release. This page is for
the installation administrator. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

```sh
ehosctl server tunnel --installation acme
ehosctl upgrade --installation acme                # to the newest release, after its notes
ehosctl upgrade --installation acme --to 0.6.0     # to the release that --to names
```

## What upgrade does

1. `upgrade` reads what runs, as `install` does.
2. It prints the notes of each release after the one that runs, up to the target, as `changelog`
   prints them.
3. It installs the target, as `install` does. It needs `GHCR_TOKEN` only for
   [private packages](install.md#give-a-token-for-private-packages).

`upgrade` keeps these settings of the EHOS that runs, unless you give others:

- the host of the console. `--host` gives another. `upgrade` refuses to keep an sslip.io host that
  names an address that the server no longer has.
- the sign-in limits, from EHOS 0.10.0. `--sign-in-absolute` and `--sign-in-idle` give others.
- four eyes on promotions. `--four-eyes` or `--no-four-eyes` change it.
- if the role `ei` runs, from EHOS 0.52.0. `--ei` or `--no-ei` change it. After a change to the role
  that failed, `upgrade` needs one of them. On the version that runs, it names the command that
  takes them. A move to an older EHOS stops the role. The recipients,
  their keys and the pseudonym key stay.
- the SMTP server that EHOS sends mail through. `--smtp-*`, `--mail-from` and `--no-mail` change it.
- the domains of your company that a person can map, from EHOS 0.27.0. `--allowed-domain` and
  `--no-allowed-domains` change them.
- the prefixes that the images of your applications can come from. `--allowed-image-prefix`,
  `--remove-allowed-image-prefix` and `--no-allowed-image-prefixes` change them.
- the databases outside the installation, from EHOS 0.30.0. `upgrade` refuses to move to an older
  EHOS while the installation lists one. It leaves out a database whose managing role is not in
  the Secret `ehos-external-<name>`, and says so. Before a move to an EHOS older than 0.43.0, it
  warns that this EHOS and its applications do not bind the sign-in to these databases to TLS. It names each
  `channelBinding` that the move keeps. It does not refuse the move.
- the GitHub App through which people link their GitHub accounts, from EHOS 0.40.0. `upgrade`
  refuses to move to an older EHOS while the installation has one. `--github-app` registers a new
  app on GitHub after you confirm the move.
- the Secret of your own that holds the key of second factors, from EHOS 0.48.0. No option changes
  it: name it in the chart's `governance.secondFactorKey.existingSecret` with Helm.
- your own Secrets for the other keys of EHOS, and the ids of the keys of OpenBao.
  [Installing EHOS on the server](install.md#keep-the-other-keys-of-ehos-in-secrets-of-your-own)
  lists them.

[Installing EHOS on the server](install.md) says what each of these settings does.

## What upgrade asks or refuses

Before `upgrade` changes anything:

- It refuses a lower version, unless you give `--allow-downgrade`. Migrations do not run backwards,
  so the older code meets the database that the newer code left.
- If the target is the version that runs, `upgrade` changes nothing. To install it again, run
  `install`, which also takes `--sign-in-*`, `--four-eyes`, `--no-four-eyes`, `--ei`, `--no-ei`, the
  mail options, the allowed domains and `--github-app`. It also gives the warning of
  [the key of second factors](install.md#back-up-the-key-of-second-factors), and of
  [the pseudonym key](install.md#back-up-the-pseudonym-key) if the role `ei` runs. It gives a
  warning that `ehosctl` did not give on this computer. It also gives one if an earlier run made a
  new key and stopped before it said so. A warning repeats until the configuration of `ehosctl` on
  this computer has the installation, which `login` or `install` adds. As after an upgrade, `upgrade`
  also compares the keys with
  [the last recovery kit](server-recovery-kit.md#when-to-write-a-new-kit), and gives the same
  warnings as `install`.
- It asks first when a release on the way changes the governance database, because EHOS keeps no
  backup of that database, and you cannot go back after a change. To write a copy first, answer no
  and run `ehosctl server backup` ([Backing up the database of EHOS](server-backup.md)). The
  `release.json` of a release says this with `migrates`. A release that does not say counts as a
  change. `upgrade` also asks before each downgrade, and when it could not check each failed change
  with Helm ([Keep the other keys of EHOS](install.md#keep-the-other-keys-of-ehos-in-secrets-of-your-own)).
- It refuses an installation that has a database of your own for EHOS, or a Secret of your own for
  its database, set with Helm: `ehosctl` cannot keep these settings yet
  ([A database of your own for EHOS](install.md#a-database-of-your-own-for-ehos)).
- `--yes` answers the question. A run with no answer changes nothing.
- After its question, `upgrade` takes the lock of the installation, a Lease in the cluster, and
  holds it until its work on the cluster ends. While another `ehosctl` command, such as `install` or
  `server backup`, holds it, from any computer,
  `upgrade` changes nothing and registers no GitHub App. The refusal says who holds the lock and
  until when. Run it again once that command ended. A run that stopped holds the lock for
  2 minutes at most. If a computer whose clock is ahead of this one holds the lock, the refusal
  gives the `kubectl` command that deletes it. Run it only when you know that the command on that
  computer ended. Kubernetes refuses the delete once that command renewed the lock again.
- If `upgrade` loses the lock after Helm installed the chart, it stops before its next step. It
  names the steps that did not run, such as the restarts. Run `ehosctl install` with the version
  it gives, once no other command holds the lock: it does those steps. `upgrade` to the same version
  changes nothing.
- After it takes the lock, and again after a GitHub App is registered, `upgrade` reads the release of
  EHOS again. If another command installed or upgraded EHOS since the first read, `upgrade`
  changes nothing. Run it again: it then keeps the settings that the other command wrote.
- Before it names a new host in the cluster, and just before it installs the chart, `upgrade` reads
  the release of EHOS once more. If the release changed, `upgrade` does not install the chart.
  What it wrote before stays, such as the prerequisites, and possibly the secrets you gave it. After a switch from the Traefik of k3s,
  the console is down until a command installs the chart. Run it again, with the secrets you gave
  it, such as `SMTP_PASSWORD`. A change that starts after the last read is not seen.

## Move a server that runs the Traefik of k3s

A server made from the modules of eh-os before 0.15.0 runs the Traefik of k3s, and EHOS installs its
own. `install` and `upgrade` refuse such a server and change nothing, unless you give
`--switch-traefik`. With the flag:

1. `ehosctl` first checks everything that can still refuse the move.
2. It restarts k3s over SSH without its Traefik. The console and its applications stop for about a
   minute.
3. It installs the Traefik of EHOS before the chart.

`--switch-traefik` needs `EHOS_STATE_PASSPHRASE`
([Give the state passphrase](server.md#give-the-state-passphrase)). It also needs `--ssh-key` if another key made the
server than the key that `ehosctl server up` recorded, or than `~/.ssh/ehos_oci` when it recorded
none.

## Why PostgreSQL clusters restart

After the chart is installed, `install` and `upgrade` compare the pods of each PostgreSQL cluster in
`ehos-system` and `ehos-data` with the cluster. CloudNativePG gives a changed priority class only to
a new pod. So `ehosctl` restarts each cluster whose pods do not run with its class, one at a time.

- A cluster of one instance stops until its new pod is ready, usually 1 to 3 minutes.
- `ehosctl` checks a cluster at most 120 times, 5 seconds apart.
- The console stops while the database of the governance plane restarts. The applications of an
  instance stop while their instance restarts.
- `ehosctl` says this before the first restart, and prints each restart.
- `ehosctl` does not restart a cluster whose pods already match.
- If a cluster is not healthy just before its restart, `ehosctl` does not restart it, and says so.
  The next run restarts it when it is healthy.

## Move an EHOS that has no recorded version

An EHOS installed with `mix ehos.install` recorded no version. `upgrade` compares the digest of its
image with the images of the releases. If one matches, that release runs. If none matches, the EHOS
can be a build of a later commit. `upgrade` then moves it only with `--allow-unrecorded`, after the
question. From then on, EHOS records its version.

## Next steps

- [See what is in use, and what is newer](versions.md)
- [Read what the installation uses](status.md)
