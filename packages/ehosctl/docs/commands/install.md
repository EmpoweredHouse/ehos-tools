# Installing EHOS on the server

`ehosctl install` installs a release of EHOS on the server of an installation. This page is for the
installation administrator, who made the server with `ehosctl server up`. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

## Install EHOS the first time

```sh
ehosctl server tunnel --installation acme
ehosctl install --installation acme         # the newest release; --version 0.5.0 for another
ehosctl server invite you@example.com --installation acme   # the first person: the administrator
ehosctl login --installation acme           # signs in, trusting the CA of the installation
```

1. `install` reads the image and the chart from the `release.json` of the release, each by digest.
   You do not copy a digest.
2. `install` installs the prerequisites, the CA of the installation and the chart, through the
   kubeconfig that `tunnel` wrote.
3. When EHOS runs, `ehosctl` keeps the installation in `config.json` under its name, with the
   address of the console and the CA of the installation. `ehosctl login --installation <name>` then
   needs no `EHOSCTL_CA_FILE`.

`install` keeps the settings that EHOS has, as each section below says. Before it registers a GitHub
App or changes the cluster, `install` takes the lock of the installation, a Lease in the cluster. It
holds the lock until its work on the cluster ends. While another `ehosctl` command, such as `upgrade` or `server backup`,
holds it, from any computer, `install` changes nothing. The refusal says who holds the lock and
until when: run `install` again once that command ended. If a computer whose clock is ahead of this
one holds the lock, the refusal gives the `kubectl` command that deletes it. Run it only when you
know that the command on that computer ended. Kubernetes refuses the delete once that command
renewed the lock again. If `install` loses the lock after Helm installed the chart, it stops before
its next step, names the steps that did not run, and gives the command that installs the same
version again, which does them. If an older `ehosctl` installs or upgrades EHOS while `install`
runs, `install` does not write over it. It reads the release of EHOS again before it names a new
host in the cluster, and just before it installs the chart. It stops there if the release changed.
What `install` wrote before stays, such as the prerequisites, and possibly the secrets you gave it.
After a switch from the Traefik of k3s, the console is down until a command installs the chart. Run
the command again, with the secrets you gave it, such as `SMTP_PASSWORD`: it then keeps the settings
that the other command installed. A change that starts after the last read is not seen.

## Give a token for private packages

`install` needs no token for public packages. Without `GHCR_TOKEN`, it first pulls the chart. If the
cluster has no pull credential, it also asks GHCR, the registry of GitHub, if each image of EHOS is
public. If GHCR refuses a package, the package is private or does not exist. `install` then stops
before it changes the cluster.

Set `GHCR_TOKEN` when a package is private: a package of EHOS, or the image of one of your
applications. It is a classic GitHub token with `read:packages` only. Give it to one command in a
subshell. In zsh, the shell of macOS:

```sh
(unset v; set +ax; IFS= read -rs 'v?GHCR token: ' && echo && [ -n "$v" ] && GHCR_TOKEN="$v" ehosctl install --installation acme)
```

In bash:

```sh
(unset v; set +ax; IFS= read -rsp 'GHCR token: ' v && echo && [ -n "$v" ] && GHCR_TOKEN="$v" ehosctl install --installation acme)
```

If the token is empty, `install` does not start: run the command again.

- **With `GHCR_TOKEN`**, Helm pulls the chart with it. The cluster keeps it as its pull credential,
  and pulls the images of EHOS and of your applications with it. A new token replaces the old one.
- **Without it**, `install` keeps the pull credential that the cluster holds. If the cluster holds
  none, it pulls every image without a credential, so it cannot run a private image of an
  application. To add a credential later, run `install` again with `GHCR_TOKEN`.

`install` does not check the credential that the cluster holds. If its token expired, GHCR can refuse
it for a public package too, and the install fails after 10 minutes. Run `install` with a new token.
If every package is public, you can remove the credential instead. Delete the Secret
`ehos-pull-credential` in the namespaces `ehos-system` and `ehos-data`, and then run `install`
without a token. If nothing else uses the token, revoke it on GitHub.

Use the token of a machine account, not a token of your own. The machine account sees only the
packages of the installation.
[A token for the cluster](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#a-token-for-the-cluster)
says how to make it.

`install` reads the releases of EHOS from GitHub, with `MISE_GITHUB_TOKEN`, else `GITHUB_TOKEN`, if
one is set ([Before you start](versions.md#before-you-start)).

## Give the server enough CPU and memory

EHOS needs a server with at least 2 CPUs and 4952 MiB of memory. A server that a provider sells
with 6 GB of memory has enough. `install` and `upgrade` read what the nodes of the cluster have.
If it is less, they show a warning and continue.

On a smaller server, these problems can occur:

- With fewer CPUs, Kubernetes can leave a deployment of an application waiting.
- With less memory, the memory can run out during an upgrade or a deployment. Kubernetes then stops
  pods.

The warning gives the size that the server needs. For a server on Oracle Cloud, it also gives the
command that changes the size, such as
`ehosctl server up --memory-gb 6 --installation acme`. That command stops the server and starts it
again. The console and each application do not answer during that time.

This minimum is for one application and its environments. Each application or environment that you
add needs more memory. `install` does not calculate how much.

## Choose the address of the console

By default, the host of the console is `ehos.<address>.sslip.io`, from the address of the server.
`--host` gives another host. Give it a DNS record that points to the server. A later `install` or
`upgrade` keeps the host that EHOS serves.

If the server gets a new address, `install` refuses to keep an sslip.io host that names the old
address. This occurs, for example, when a server on Oracle moves to a reserved address. Give
`--host` to move the console. The address of each application moves with it.

## Get the certificates from Let's Encrypt

By default, the installation signs its certificates with a CA of its own, and a browser shows a
warning until a person trusts that CA. With `--public-certificates`, the console and each
application get certificates from Let's Encrypt, which every browser trusts. This needs a host of
your company's own, such as `ehos.client.example`, and the company's DNS.

1. Make the server with port 53 open: `ehosctl server up --public-certificates`. Port 53 is where
   Let's Encrypt asks acme-dns, a DNS server on the server, for the certificate of the console.
2. Run `ehosctl install --installation acme --host ehos.client.example --public-certificates`.
   `install` installs the prerequisites and acme-dns, makes the two Let's Encrypt accounts, and
   stops. It prints seven DNS records, each with its value and what it is for.
3. Make the seven records at the DNS of your company. The
   [guide to the records](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#make-the-dns-records-for-public-certificates)
   tells how for each DNS provider.
4. Run the same command again. `install` asks the name servers of your zone for each record. If
   one is missing or wrong, it says what to change, and installs nothing. If each is correct, it
   installs EHOS.

When EHOS runs, `ca.crt` beside the installation holds the roots of Let's Encrypt, for the
`EHOSCTL_CA_FILE` of a pipeline. The CI that `ehos_app` generates needs no CA: leave the variable
`EHOSCTL_CA_PEM` of its repository empty. A later `install` or `upgrade` keeps the public
certificates, the acme-dns account and both account keys, without the flag. If a record changed,
it shows a warning. If acme-dns or a Let's Encrypt account is not ready, it shows a warning and
upgrades EHOS. The console's certificate cannot be renewed until they are ready again.

`install` refuses `--public-certificates`:

- for a host under sslip.io, which is not your company's;
- for a registered domain, such as `client.example`: give a host under it;
- on a server that `up` made without `--public-certificates`;
- on a server where acme-dns does not answer on port 53 from your machine. To find the cause,
  read [Find why acme-dns does not answer on port 53](#find-why-acme-dns-does-not-answer-on-port-53).

On an installation that runs with its own CA, `--public-certificates` moves EHOS to the host and
to certificates from Let's Encrypt. The installation answers at its old host until the
certificate of the console for the new host is issued. If the move ends before EHOS answers at
the new host, you can cancel the move: run `install` without `--public-certificates`. `install` then
removes what the move made, except acme-dns and the account keys. It tells how to remove them.

When the move ends, `install` gives the `gh` commands for each repository of an application:

- If the host changed, set `EHOSCTL_URL` to the new host. The CI that `ehos_app` generates reads
  it.
- Delete `EHOSCTL_CA_PEM`. The old CA no longer signs the console.

`install` acts without your sign-in, so it cannot list the repositories.
`ehosctl trusts list --app <application>` lists them.

`install` also refuses another `--host` for an installation with public certificates.

### Find why acme-dns does not answer on port 53

`install` asks acme-dns on the server for its SOA record before it waits for Let's Encrypt. If no
answer comes from acme-dns, one of these causes applies:

- **The server keeps port 53 closed.** A server that `up` made from an EHOS release before 0.27.0
  keeps port 53 closed. Run
  `ehosctl server up --public-certificates --version <0.27.0 or later>`, then run `install` again.
  A firewall that you added in the cloud of the server can also keep port 53 closed.
- **The network of your machine answers DNS itself.** Some networks answer each DNS question for
  any address, also for the server. `install` then cannot tell if port 53 of the server is open.
  `install` asks 198.51.100.53, an address where no DNS server runs, to find this. If that
  address answers, the refusal says so.

To check the two causes yourself, run these commands from your machine:

```sh
dig example.com @198.51.100.53
dig SOA _acme-dns.ehos.client.example @<the address of the server>
```

- On a network that does not answer DNS itself, the first command gets no answer.
- If port 53 of the server is open, the second command gives the SOA record of
  `_acme-dns.ehos.client.example`.

If the network of your machine answers DNS itself, run `install` from another network, such as the
hotspot of a phone. If you know that port 53 of the server is open, add `--skip-port-53-check`.
`install` then shows a warning and continues. If Let's Encrypt cannot reach acme-dns, the console
gets no certificate.

## Allow domains of your company

A person can map a domain of your company to a production application, such as
`ledger.client.example`. First, the installation must allow the domain, or a domain above it.

```sh
ehosctl install --allowed-domain client.example --allowed-domain client.co.uk
```

- Give `--allowed-domain` once for each domain. The list replaces the list that EHOS has.
- `--no-allowed-domains` removes all allowed domains. Remove each mapped domain first: EHOS
  refuses a route for a domain that is not allowed.
- `install` and `upgrade` keep the list that EHOS has unless you give another. Both take
  `--allowed-domain` and `--no-allowed-domains`. `install` installs the version that runs, or the
  newest on a new server, and `upgrade` moves EHOS to another version.
- The installation needs public certificates and EHOS 0.27.0 or later.

`install` refuses, before it changes anything:

- a domain on the [Public Suffix List](https://publicsuffix.org), such as `co.uk` or `github.io`,
  because names under it belong to many owners;
- the host of the console, or a name under it;
- a domain that is not in lowercase, or has fewer than two labels. Give an internationalized
  domain as its A-label (`xn--…`).

[Domains of your company](domains.md) says how to map a domain.

## Allow the images of your applications

An environment runs an application only from an image that the installation allows. EHOS allows
its own images, from `ghcr.io/empoweredhouse/`, always. If your applications publish their images
to another registry or GitHub organization, allow its prefix. If you do not, EHOS 0.42.0 and later
refuse the build and the deployment, and name the prefixes that the installation allows. An
earlier EHOS accepts the deployment, but the application does not start, and after 10 minutes the
deployment fails.

```sh
ehosctl install --allowed-image-prefix ghcr.io/client-org/
```

- Give `--allowed-image-prefix` once for each prefix. The list replaces the list that EHOS has.
- `--no-allowed-image-prefixes` allows the images of EHOS alone. An application from another
  prefix then cannot start.
- `--remove-allowed-image-prefix` takes a prefix out of the list that EHOS has, and the other
  prefixes stay. Give it once for each prefix. `install` refuses a prefix that the list does not
  hold.
- `install` and `upgrade` keep the list that EHOS has unless you give another. Both take
  `--allowed-image-prefix`, `--remove-allowed-image-prefix` and `--no-allowed-image-prefixes`.

From EHOS 0.42.0, the images of the organization that `--github-app-owner` names are allowed in
every environment, with no prefix in the list. An app under your own account allows no images.

ehosctl adds the prefix of the old owner to the list in two cases:

- a new app of another owner replaces the app;
- you move to an EHOS before 0.42.0.

Applications that run images of the old owner then keep running. ehosctl prints the command that
removes the prefix. It also prints it when the install fails after Helm wrote the prefix. If
ehosctl cannot tell whether Helm wrote it, it says so, and prints the command to run once the
Helm release is deployed again:

```sh
ehosctl install --installation acme --version 0.42.0 --remove-allowed-image-prefix ghcr.io/old-org/
```

Run it when no application uses images under that prefix. Until then, each image under the prefix
can run in every environment, also after another person takes the name of the organization on
GitHub.

A prefix is a registry host, a path and a slash at the end, in lowercase, such as
`ghcr.io/client-org/` or `registry.client.example:5000/team/`. The host has a dot or a port, or is
`localhost`. `install` refuses another prefix before it changes anything. EHOS accepts an image
only when the deployment pins it by its digest.

## Set how long a sign-in lasts

`--sign-in-absolute` sets how long a sign-in of a person to an application lasts after the person
signs in at EHOS. `--sign-in-idle` sets how long the sign-in lasts when the person does not use it.

- Format: hours or days, such as `30d` or `14d`.
- Defaults: 12 hours and 1 hour.
- Limits: at most 366 days. The idle limit is at most the absolute limit.

`install` and `upgrade` keep the limits that EHOS uses unless you give others. They refuse a wrong
value before they change anything. Raise the limits only when each application runs
`ehos_contract_auth` 0.4.0 or later.

## Require a second person for a promotion

From EHOS 0.9.0, `--four-eyes` stops the person who deployed a candidate, or asked for its
promotion, from approving that promotion. Use it for an installation of several people.
`--no-four-eyes` lets them approve. EHOS records each such approval as a self-approval.

- A new installation of EHOS 0.14.0 or later runs without four eyes, unless you give `--four-eyes`.
- A new installation before 0.14.0 runs with four eyes.
- From 0.14.0, a reinstall keeps what the installation had. If the chart cannot tell, four eyes are
  on.

`install` and `upgrade` keep the setting that EHOS uses unless you give one of the two flags. This
includes a value that a person set with Helm.

## Run the role `ei`

A system outside the installation, such as Empowered Intelligence, can read what production
applications export. Such a system is a recipient, and it reads through the role `ei` of EHOS. EHOS
runs the role only after you turn it on. The role needs EHOS 0.52.0 or later, and adds 2 pods to the
cluster.

Production data then leaves the installation. Before you turn the role on, make sure that the data
processing agreement of your company covers the recipient. EHOS does not check this.

1. To keep the version of EHOS that runs, run
   `ehosctl install --installation acme --version VERSION --ei`.
   `ehosctl versions --installation acme` shows VERSION. To move to a newer release at the same time,
   run `ehosctl upgrade --installation acme --ei`.
2. If `ehosctl` prints a DNS record under the address of the role, make that record at your DNS
   provider. Recipients cannot reach the role before it exists.
3. Back up the [pseudonym key](#back-up-the-pseudonym-key).
4. Ask an administrator of EHOS to [add a recipient](ei-recipients.md#add-a-recipient). This needs
   an Enterprise license. The role itself needs none.

`ehosctl` prints the address of the role, `https://ei.<host>/`, after each install. A host of
sslip.io needs no DNS record, and the DNS records of public certificates cover the address. If this
EHOS does not have the role, `ehosctl` gives a warning in place of the address. It cannot tell this
if the cluster has a pseudonym key from before, or if you named a Secret of your own for that key.

`install` and `upgrade` keep the role on or off unless you give `--ei` or `--no-ei`. They also keep the
names of its Secrets, and no other value under `ei` that a person set with Helm.

If a change to the role failed, `ehosctl` cannot tell if the role runs. `install` and `upgrade` then
refuse until you give `--ei` or `--no-ei`. The commands that change the
[list of databases outside the installation](add-database.md#what-the-command-does) refuse too. They
do the same if the role runs and they could not read each later revision of Helm.

If a change stopped before it ended, `ehosctl` says how to end it with a rollback. If that change
turned the role on or off, it also says which revision of Helm runs the role. After the rollback,
give `--ei` or `--no-ei`.

`--no-ei` stops the role, and no recipient can read. The recipients, their keys and the pseudonym key
stay, so they read again after you turn the role on. A recipient then starts an interrupted read
again. If you give `--no-ei` after a change to the role that failed or stopped, the pods of the role
can stay in the cluster. No recipient can read through them. Helm does not remove them, because the
last revision that it deployed does not have them.

If EHOS uses a [database of your own](#a-database-of-your-own-for-ehos), or a Secret of your own for its
database, `ehosctl` refuses `--ei` and `--no-ei`. Turn the role on or off with Helm then. Set the value
`ei.enabled` of the chart to `true` or `false`, and give the chart every other value that the release has
now.

If you move EHOS to another host, the address of the role changes too. Each key file names the old
address, so [give each recipient a new key](ei-recipients.md#give-a-recipient-a-new-key).

## Send mail from EHOS

`--smtp-host` and `--mail-from` give EHOS the SMTP server that it sends mail through, and the
address that it sends from. With them, the invitations of the console arrive by email. Without them,
a person must pass on each link.

The command below works in zsh and in bash:

1. Paste the command. If `SMTP password:` does not show, press Enter.
2. When `SMTP password:` shows, paste the password of the SMTP user, then press Enter.

```sh
(unset v; set +ax; printf 'SMTP password: ' && IFS= read -rs v && echo && [ -n "$v" ] &&
  SMTP_PASSWORD="$v" ehosctl install --installation acme --smtp-host smtp.example.com \
    --smtp-username ehos --mail-from ehos@example.com)
```

The terminal does not show the password, and the shell does not keep it in its history. If the
password is empty, `install` does not start: run the command again.

- `--smtp-port` is 587 for STARTTLS by default. Give 465 for TLS from the first byte.
- `--smtp-username` is the user that EHOS signs in as. Give `""` for none, and run
  `ehosctl install` without `SMTP_PASSWORD`.
- TLS is always on and verified.
- The host is a DNS name. The sender and the user are printable ASCII.

`install` reads the password of the user from `SMTP_PASSWORD` only, never from an option. It writes
the password into the Secret `ehos-smtp` in `ehos-system`, and the governance plane restarts to use
it. If `SMTP_PASSWORD` is empty, the cluster keeps the password that it holds, but only for the host
and the user that it was given for.

`install` and `upgrade` keep the SMTP server that EHOS uses unless you give other values.
`--no-mail` stops the mail of EHOS. Give the domain of the sender the SPF and DKIM records of its
provider. Without them, mail servers take the mail for spam.

### Give the relay a user

If the SMTP server has no user, `install` and `upgrade` show a warning and continue. If the relay
admits the server by its address, it admits each application on the server. An application that
names the host of the relay under `needs.egress` can then send as anyone in the domain of the
company. Its mail agreement does not stop it. If applications of others run on the installation,
give EHOS a user of the relay. Then make the relay require that user, not the address of the server.

## Let people link their GitHub accounts

EHOS deploys from a GitHub Actions job only for a person who linked the GitHub account that
started the job. A person links an account with `ehosctl github link`
([GitHub Actions](github-actions.md)), through a GitHub App of the installation. `--github-app`
registers that app on GitHub. It needs EHOS 0.40.0 or later.

```sh
ehosctl install --installation acme --github-app --github-app-owner acme-corp
```

1. ehosctl opens a page in the browser. Select **Continue to GitHub**.
2. On GitHub, select **Create GitHub App**. GitHub makes the app under the organization that
   `--github-app-owner` names. Without the option, GitHub makes it under your own account.
3. Without `--github-app-owner`, ehosctl names the account that GitHub made the app under, and
   asks before it installs EHOS with it. With the option, ehosctl refuses an app of another account.
   Check the account: another user of this computer can make an app of the same name.
4. ehosctl installs EHOS with the app, and prints the page of the app on GitHub.

If another command installed or upgraded EHOS while the browser was open, ehosctl installs nothing
and names the new app. Delete it on GitHub, and run the command again.

The page in the browser works once. If you reload it, or go back to it, ehosctl stops: run the
command again.

The app asks for no permission, and its webhook is off. Other people can authorize it, so that
developers outside the organization can link their accounts. ehosctl writes the client secret of
the app into the Secret `ehos-github-app` in `ehos-system`, and the governance plane restarts to use
it. ehosctl does not keep the secret, the private key or the webhook secret that GitHub gives.

`install` and `upgrade` keep the app that EHOS uses. If you give `--github-app` again, ehosctl asks
before the new app replaces the old one. `--yes` answers yes to this question and to the question
about the account. The accounts that people linked stay linked. Delete the old app on GitHub, under Settings, Developer settings, GitHub Apps.

If you move EHOS to a new host, the callback URL of the app on GitHub still names the old one, and
no one can link an account. Change the callback URL on GitHub, under the app's settings, to
`https://<new host>/github-accounts/callback`. Or register a new app with `--github-app`.

If you make a new client secret on GitHub, give it to EHOS. The command below works
in zsh and in bash:

1. Paste the command. If `Client secret:` does not show, press Enter.
2. When `Client secret:` shows, paste the client secret, then press Enter.

```sh
(unset v; set +ax; printf 'Client secret: ' && IFS= read -rs v && echo && [ -n "$v" ] && GITHUB_APP_CLIENT_SECRET="$v" ehosctl install --installation acme)
```

The terminal does not show the client secret, and the shell does not keep it in its history. If the
client secret is empty, `install` does not start: run the command again.

If the install fails after GitHub made the app, ehosctl says whether EHOS runs with the new app.
If it does not, delete the new app on GitHub, and run the command again. ehosctl registers the app
before the platform checks the install, so an install that the platform refuses also leaves the app
on GitHub.

`install` refuses to keep a client secret that the cluster holds for another app than the one EHOS
runs with. Give `GITHUB_APP_CLIENT_SECRET` or `--github-app`.

## Back up the key of second factors

A person can protect their account with a code from an app on their phone. From EHOS 0.48.0, EHOS
encrypts the secret of each phone with the key of second factors. The chart makes this key and
keeps it. If you lose the server, you lose the key also.

`install` and `upgrade` name the Secret that holds the key. They warn you to back up the key the
first time that they see it from your computer, and each time that their run makes or changes it.
To back it up, write the recovery kit with `ehosctl server recovery-kit`, and give the file to the
company that owns the installation
([Writing the recovery kit of an installation](server-recovery-kit.md)). Do not keep it beside a
copy of the governance database.

After `install` or `upgrade` succeeds, `ehosctl` compares the keys that EHOS uses with the last
recovery kit. It warns when they differ, when no kit is recorded, and when it cannot compare them.
The warning does not make the command fail. If you change a key with Helm or `kubectl`, `ehosctl`
sees it at the next `install`, `upgrade` or `ehosctl server status`. If you changed the key on
purpose, write a new kit at once, and keep the old one. If nobody changed it on purpose, find the
cause before you write a kit: the old kit can hold the only copy of the right key.
`ehosctl` compares only the keys: no warning does not mean that the kit is current
([When to write a new kit](server-recovery-kit.md#when-to-write-a-new-kit)).

## Keep the key of second factors in a Secret of your own

If you restore a copy of the governance database, EHOS needs the key that wrote the copy.
With another key, EHOS refuses every code from an app that people added before.

To give EHOS that key, first make a Secret from the file that holds it. The file holds 32 bytes in
Base64, as EHOS made them. EHOS does not start with another form of the key. With the tunnel open,
run this command. Replace `acme` with the name of your installation, and `PATH` with the full path
of the file, without `~`:

```sh
kubectl --kubeconfig ~/.ehos/acme/kubeconfig --context ehos-acme -n ehos-system create secret generic ehos-second-factor-key-restored --from-file=second-factor-key=PATH
```

kubectl says that it created the Secret. Make sure that the recovery kit of the company that owns the
installation also holds the key: if you lose the server, that copy is the only one. Then delete the
file from your computer. Do not keep the key beside a copy of the governance database: together,
they give the secrets of the phones.

After the Secret exists, name it in the chart's `governance.secondFactorKey.existingSecret` with
Helm. `install` and `upgrade` have no option for the name. They keep the name that the installation
has.

## Back up the pseudonym key

A recipient of the role `ei` gets a pseudonym in place of each identifier of a person. EHOS makes the
pseudonyms with the pseudonym key. The chart makes this key when the role first runs, and keeps it,
also after `--no-ei`. If you lose the server, you lose the key also.

EHOS takes the key of the first read, and refuses every read with another key. So write the recovery
kit with `ehosctl server recovery-kit` before a recipient reads
([Writing the recovery kit of an installation](server-recovery-kit.md)). Give the file to the company
that owns the installation. Do not give the key to a recipient. A person who has the key and a list of
identifiers can tell who is behind each pseudonym.

`install` and `upgrade` name the Secret that holds the key while the role runs. They warn you to back
up the key the first time that they see it from your computer. They warn you again each time that
their run makes or changes the key. After they succeed, `ehosctl` also compares this key with the
last recovery kit, as [it does with the other keys](#back-up-the-key-of-second-factors).

If you restore a copy of the governance database on a new server, EHOS needs the pseudonym key that it
took last. Put it in a Secret of your own
([Take a key from the file](server-recovery-kit.md#take-a-key-from-the-file-without-ehosctl)). Then name
the Secret in the chart's `ei.pseudonymKey.existingSecret` with Helm. `install` and `upgrade` have no
option for the name. They keep it, as the next section says.

**Keep the role off until you have done this.** If the copy is from before the first read, EHOS takes
any key, and refuses nothing. With a new key, each recipient then gets a new pseudonym for each person.
You cannot undo this.

If the key is lost for good, [accept a new one](ei-recipients.md#show-or-replace-the-pseudonym-key).

## Keep the other keys of EHOS in Secrets of your own

The chart can also take these keys from Secrets that you make.

If EHOS runs already, first copy its present key into your Secret. With another key, OpenBao cannot
open its data, and EHOS refuses the credentials that it signed before. Do not change the key of
OpenBao with Helm by hand: `ehosctl` cannot change that key yet.

Name each Secret with Helm in the value of the chart. The README of the chart says which fields each
Secret has:

| Value of the chart | What the Secret holds |
| --- | --- |
| `secrets.seal.existingSecret` | the key that unseals OpenBao |
| `governance.signingKeys.existingSecret` | the keys that sign the credentials of EHOS |
| `governance.secretKeyBase.existingSecret` | the key that signs the sessions of the console |
| `mcp.requestState.existingSecret` | the key that the pods of the MCP server share |
| `telemetry.store.existingSecret` | the passwords of the telemetry store |
| `ei.pseudonymKey.existingSecret` | the pseudonym key of the role `ei` |
| `ei.cursorKey.existingSecret` | the key that the pods of the role `ei` share |

`install`, `upgrade` and the commands that change the list of external databases keep these names.
They also keep `secrets.seal.currentKeyId` and `secrets.seal.previousKeyId`, the ids of the keys of
OpenBao.

Give each name to Helm with `--set-string`. Helm can store a value from `--set` as a number, and a
long number can change. If `ehosctl` cannot read a name exactly, it refuses and changes nothing.

The commands take the names from the last revision that Helm deployed. If a later revision failed
and set another name, they warn you and do not keep that name. If that revision changed the key of
OpenBao, or left its Secret or an id out, the commands refuse and change nothing: OpenBao can use
the new key already.

Helm keeps 10 revisions by default, and the commands read the last 20 at most. If they could not
read each revision after the last deployed one, they warn you and ask before they go on. With
`--yes`, they do not ask. A run with no answer changes nothing.

## What install refuses

Before it changes anything, `install` reads the version, the image and the chart from the Helm
release, in its last deployed revision.

- If the same version runs, `install` installs it again. This changes nothing in place.
- If another version runs, `install` refuses. Run `ehosctl upgrade` to move to another version.
- If the same version runs, but its release now names other digests, `install` refuses.
- If EHOS has a GitHub App, `install` refuses an EHOS before 0.40.0, which cannot use it.
- `install` refuses `--ei` and `--no-ei` for an EHOS before 0.52.0, which has no role `ei`.
- If EHOS was installed with `mix ehos.install`, `install` cannot read its version and refuses. Run
  `ehosctl upgrade` to move it to a release.
- If a later revision is still pending, an install or upgrade runs or stopped before it ended.
  `install` refuses, and says how to end it.
- If a later revision failed, `install` says so, and installs. If that revision changed the key of
  OpenBao, or `ehosctl` cannot read it, `install` refuses. If it turned the role `ei` on or off,
  `install` needs `--ei` or `--no-ei`.
- If Helm no longer has a later revision, and the role `ei` runs, `install` needs one of these flags
  too.
- If `ehosctl` cannot read the name of a Secret of your own exactly, `install` refuses.
- If somebody gave EHOS a database of your own with Helm, or a Secret of your own for its database,
  `install` refuses
  ([A database of your own for EHOS](#a-database-of-your-own-for-ehos)).

## A database of your own for EHOS

EHOS keeps its people, role bindings and audit record in the governance database, which its chart
makes in the cluster. With Helm, you can set the chart to use another database. `ehosctl` cannot
keep that setting yet. Without it, EHOS would start on the database that the chart makes, which can
be new and empty.

So `install`, `upgrade` and the commands that change the list of external databases refuse, and
change nothing, if the last revision that Helm deployed has one of these values:

| Value of the chart | What it sets |
| --- | --- |
| `governance.database.cloudnativepg.enabled`, turned off | EHOS uses a database that the chart did not make |
| `governance.database.secretName` | the Secret with the address for the migrations |
| `governance.database.runtimeSecretName` | the Secret with the address for the server of EHOS |
| `governance.database.caSecretName` | the Secret with the certificate that signed the certificate of the database |
| `governance.database.cloudnativepg.runtimeRoleSecret` | the Secret with your password for the server of EHOS, in the database that the chart makes |

If EHOS uses a database or a password of your own, make the change with Helm. Give the chart every
value that the release has now, not only the values in this table. Helm can put a value that you
leave out back to its default, such as the name of the Secret of a key.

Two values change with the version of EHOS. For another version, give `image.digest` of that
version: with the old digest, the old EHOS runs. Leave out `installed`, the record that `ehosctl`
keeps of the version. Without it, `ehosctl` finds the version from the digest.

If EHOS already uses the database and the password that the chart makes, remove these values alone
with Helm, and keep every other value. Then run the command again. Helm moves no data from one
database to another.

The commands look for these values only in the last revision that Helm deployed. Two cases of a
database of your own are left, and in both, first use Helm, not `ehosctl`:

- If the revision that moved EHOS to your database failed, finish that change with Helm.
- If you uninstalled a release that used your database, install it again with Helm and the same
  values.

## Next steps

- [Upgrade EHOS](upgrade.md)
- [Invite the first person](server-invite.md)
- [Add a recipient of the role `ei`](ei-recipients.md)
- [Read what the installation uses](status.md)
