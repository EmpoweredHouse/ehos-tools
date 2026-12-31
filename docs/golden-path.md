# The golden path

From an empty machine to an application deployed on [EHOS](https://github.com/EmpoweredHouse/eh-os),
signed in to and used: one command per step, what it prints when it works, and what to do when it
does not. The examples make an application `shop` in a repository `EmpoweredHouse/shop`, deployed
to the environment `production` of an installation at `https://ehos.example.com`. The output
shown is that of `ehosctl` 0.77.0, which creates applications from `ehos_app` 0.51.0.

A step marked **administrator** needs a role on the installation that a developer may not hold,
and one marked **organisation owner** needs EmpoweredHouse's GitHub organisation. If that is not
you, send them the command; if it is, run it yourself.

To deploy without a terminal once CI passes (after step 4), read
[Deploy your first application from the console](deploy-from-the-console.md).

After the first deployment, the generated `DEVELOPMENT.md` is the guide: the development cycle,
contract first, running it locally, and deploying again.

## 0 · Before you start: an installation, and an account on it

You need the installation's address, an account there, and, when the installation has a
certificate authority of its own (a trial server's does), its CA file:
`~/.ehos/<installation>/ca.crt` on the machine that installed it. A CA certificate is not a secret,
but it must be the right one, since `ehosctl` trusts it from then on: compare its fingerprint,
`openssl x509 -noout -fingerprint -sha256 -in ca.crt`, with the one the operator who installed it
reads from their copy, sent over another channel than the one that brought you the file.

- **An account:** the **administrator** invites you, with `ehosctl server invite <your email>
  --installation <installation>` on the operator's machine, or in the console's *People*. The
  installation sends no mail yet, so either shows a one-time sign-in link, valid for 15 minutes.
  The link is a password: it signs in whoever opens it first, as you. They send it to you alone,
  in a direct message, never in a channel, a ticket or a thread others read, and you open it at
  once and set a password in the console's settings. If anyone else may have seen it before you
  used it, they invite you again: from EHOS 0.8.0 a new link ends every earlier one (eh-os#446);
  before it, they disable you and enable you first. A link someone else already used is the
  administrator's to deal with, as eh-os's INSTALLING.md says.
  `ehosctl people invite` makes the account too, but never shows the link.
- **No installation yet:** the same `ehosctl` makes the server and installs EHOS on it.
  eh-os's [INSTALLING.md](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md)
  walks it, with what each step needs (a cloud account, an SSH key, a state passphrase, a token
  that reads EHOS's images, and how to keep them out of your shell's history), in about
  25 minutes:

  ```sh
  export EHOSCTL_INSTALLATION=shop
  ehosctl doctor
  ehosctl server up --provider oci
  ehosctl server tunnel
  ehosctl install
  ```

  An installation is one company's EHOS, with its own server, console, people and record: name it
  after the company or the application it is for (2 to 16 lowercase letters, digits and hyphens,
  starting with a letter and ending with a letter or digit), and give that name to every command,
  here through `EHOSCTL_INSTALLATION`, so that none falls back to another installation's
  ([#194](https://github.com/EmpoweredHouse/ehos-tools/issues/194)). `doctor` checks the tools and
  the cloud credentials, `server up` makes the server in the cloud `--provider` names (`oci`,
  `aws`, `gcp` or `ovh`; there is no default), `server tunnel` brings its Kubernetes API to your
  machine, and `install` installs EHOS, with `GHCR_TOKEN` set only if a package is private. `server up`
  admits SSH only from this machine's public addresses, every one it sees when it asks several
  services, more than once. A network can still
  leave through one it did not see: `up` then waits at "Waiting for the server to answer SSH", and
  it, `tunnel` and `status` name the addresses admitted when SSH does not answer. Run
  `server allow` with `--address` for each address your network leaves through, or its provider's
  range, `/16` or narrower. `allow` keeps them as your entry, and changes nothing else on the server
  ([#157](https://github.com/EmpoweredHouse/ehos-tools/issues/157)). Oracle's free tier is 2 OCPUs and 12 GB for the whole
  account, which is one installation: EHOS's own pods request about one CPU, so on a server with
  1 OCPU an application's deployment can wait for good, and `install` warns of it
  ([eh-os#892](https://github.com/EmpoweredHouse/eh-os/issues/892)).

  `install` ends by naming the command that invites the first person, who becomes the platform's
  administrator: `ehosctl server invite <your email> --installation shop`. It prints the one-time
  link to open.

## 1 · Install `ehosctl`

```sh
mise use -g github:EmpoweredHouse/ehos-tools
ehosctl --version
```

It works when `ehosctl --version` prints the version, `ehosctl 0.77.0` or later. The
same output names the template `init` creates applications from.

- **GitHub refuses mise because the limit of requests is reached:** give mise a token
  ([A GitHub token for mise](../packages/ehosctl/README.md#a-github-token-for-mise)).
- **`command not found`:** mise is not active in your shell, or asdf's shims hide it
  ([With asdf](../packages/ehosctl/README.md#with-asdf)).
- **An older version than the newest release:** mise hides a release for a while after it is
  published. Name the version: `mise use -g github:EmpoweredHouse/ehos-tools@0.77.0`
  ([Upgrading](../packages/ehosctl/README.md#upgrading)).

## 2 · Generate the application

```sh
ehosctl init shop
cd shop
```

The name is the application's OTP name and its domain's: lowercase letters, digits and
underscores. EHOS names the application with dashes instead, since it becomes a DNS label:
`my_shop` is `my-shop` in every `ehosctl` command after this one, and in its address. The
repository may be named otherwise; the image takes the repository's name.

It works when, after about two minutes, it ends with the outcome below, and `git log`
shows one commit. Each step and what it prints go to stderr before it. ERLANG and ELIXIR are the
versions that this `ehosctl` pins:

```text
✓ ehosctl created the application shop in shop/.
  Directory      shop/
  Erlang         ERLANG
  Elixir         ELIXIR
  Name in EHOS   shop

Start Docker before mix setup: it starts the PostgreSQL of the project in Docker.
When the repository has its origin remote, run `ehosctl link` in it. Each command there then uses the installation you link.
To work with Claude Code, start `claude` in the project and trust the folder. Then run `MIX_ENV=dev mix ehos_app.review plugins`: it prints the commands that install the plugins of the project.

Next:
  cd shop
  mix setup
```

- **`shop already exists`:** `init` generates into a directory of its own and runs `git init`
  there; it does not generate into a repository you cloned
  ([#63](https://github.com/EmpoweredHouse/ehos-tools/issues/63)). Generate beside it, then push
  to the empty repository (step 4).
- **`mise does not trust it yet`:** `init` stopped before its first commit. Run the commands
  under `What to do:`, in their order: they trust the toolchain, format the project and make the
  first commit on `main`.
- **It used an older template than you expected:** each `ehosctl` generates the template it pins.
  `ehosctl versions` says whether a newer `ehosctl` is out.

<a id="3--the-database-and-the-gates"></a>

## 3 · Set it up, open it, and run the gates

### Set it up

Start Docker, then set the project up. `mix setup` starts the project's PostgreSQL from
`compose.yaml`, on port 5435 of this machine alone, and creates the database:

```sh
mix setup
```

`docker compose down` stops the database when you are done with it, and `docker compose down -v`
also deletes its data.

### Start the application, and sign in

```sh
mix phx.server
```

The application answers at `http://localhost:4000`. No EHOS runs on your computer, so the
application has a sign-in of its own for development. `mix setup` prints an address for it that
does not work any more. Use the one that `mix phx.server` prints, among the lines of the log:

```text
[ehos_contract_auth] Development sign-in, with a key made at this start:
    http://localhost:4000/dev/sign-in?token=…
  This address is printed once. To see it again while the application runs:
    cat _build/dev/ehos_contract_auth/dev_sign_in
  A credential for curl, with the token from that file or from EHOS_CONTRACT_DEV_TOKEN:
    mix ehos_contract.dev.credential --actor <role>
```

1. Open the whole address, with its token.
2. Select `shop.clerk`, an actor of the example, and then **Sign in**. If you leave **Subject**
   empty, the name of the person is `dev`.
3. On the home page, select **Your access**.
4. Open `http://localhost:4000/entries/new`, and record an entry.

It works when **Your access** says that you are signed in as `dev`. The table has `Yes` for
`shop.record_entry` and `No` for `shop.flag_entry`. The form says "The entry is recorded."

To try the application as an auditor, sign out, open the address again and select `shop.auditor`.
A restart of the application signs you out, and prints a new address. The generated
`DEVELOPMENT.md`, "Running and trying it", says more. To stop the application, press Ctrl+C twice.

- **A warning says that `ehos_contract_auth` could not fetch the key set:** no EHOS answers on your
  computer. The development sign-in works without it.
- **`mix phx.server` stops with `port 4000 already in use`, or 4001:** another program uses the
  port. Stop it, or give this application other ports, as `DEVELOPMENT.md` says.

### Run the gates

```sh
mix precommit
```

It works when every test passes, and the command prints
`ehos_contract.check: 0 errors, 0 warnings, 0 notices`. Credo runs last, and prints
`found no issues`.

- **`mix setup` stops at `docker compose`:** Docker is not running, or another program uses port
  5435. Start Docker, or export `PGPORT` with a free port and run `mix setup` again
  ([Ports and the database](../packages/ehos_app/README.md#ports-and-the-database)).
- **mix asks "Shall I install Hex?", or names another Elixir:** asdf's `mix` ran, not mise's. Run
  `MISE_ACTIVATE_AGGRESSIVE=1 mise exec -- mix precommit`
  ([With asdf](../packages/ehosctl/README.md#with-asdf)).

## 4 · The repository, and CI

```sh
gh repo create EmpoweredHouse/shop --private --source .
```

For a repository that already exists and is empty, `git remote add origin
https://github.com/EmpoweredHouse/shop.git` instead of `gh repo create`. `init` made the first
commit on `main`, which CI publishes from; a project an `ehosctl` older than 0.8.0 generated on
Linux may be on `master`, and `git branch -M main` renames it.

CI reads EmpoweredHouse's libraries from public repositories and needs no secret
([The generated project's CI](../README.md#the-generated-projects-ci)).

Push, and watch the run:

```sh
git push -u origin main
gh run watch      # choose the run of the workflow CI
```

It works when the run on `main` passes every job (`check`, `image` for each architecture, and
`publish`) and has the artifact `ehos-deployment`: `image`, the image's name with its digest, and
`ehos.bundle/`, the manifest with the graph documents. About five minutes: `check` and the image
run side by side.

- **The run published no image and no `ehos-deployment`:** it ran on a pull request from a fork,
  which builds the image to check it. A pull request of the repository publishes too. EHOS knows
  its builds only after you connect the repository (step 8). A push to another branch starts no run
  at all.

## 5 · Sign in

```sh
EHOSCTL_CA_FILE=<the installation's ca.crt> ehosctl login https://ehos.example.com
ehosctl whoami
```

Your browser opens EHOS's log-in page, where you type your password; `ehosctl` never sees it.
`EHOSCTL_CA_FILE` is needed once, at `login`, and only for an installation with a CA of its own:
`login` keeps the CA, and `ehosctl installations list` shows `own` in its CA column.

If you installed it yourself (step 0), `ehosctl login --installation shop` is enough: `install`
kept the installation's address and CA under its name, so both planes call it the same.

Your browser does not trust that CA either, and warns on the log-in page. Trust it in one browser
that keeps certificates of its own rather than in the whole system (Firefox: *Settings*, *Privacy &
Security*, *View Certificates*, *Authorities*, *Import*, for websites): whoever holds the CA's key
could pass for any site to whatever trusts it. `login` opens your default browser and prints the
address it opened, under `If the browser does not open, go to this address:`; when the default is another browser, open
that address in the one that trusts the CA. Do not click through the warning on a network you do
not trust, since the page asks for your password.

It works when `whoami` prints `✓ You are you@example.com, signed in to <the installation>.`, with
the address of the installation and the end of the sign-in on the lines under it. A sign-in lasts three days without a command and a
week at most; `ehosctl login` again then.

- **The handshake fails, or `ehosctl` asks for `EHOSCTL_CA_FILE`:** `ehosctl` does not trust the
  installation's CA. Sign in again with the variable. An installation added by an `ehosctl` older
  than 0.5.0 kept no CA: its column says `system`, and the same `login` fixes it.
- **A forgotten password:** the installation sends no mail, and someone who has joined cannot be
  invited again. The operator, once they know the request is yours, runs the release command of
  INSTALLING.md's
  [step 4](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#4--invite-the-first-person)
  with your email, which prints a new one-time link
  ([eh-os#441](https://github.com/EmpoweredHouse/eh-os/issues/441)), and sends it to you alone, as
  an invitation's. Open it in a private window,
  so it is not mixed up with a `login` you left unfinished, set a new password in the console's
  settings, then `ehosctl login` again.

## 6 · Have EHOS check the application

```sh
ehosctl verify
```

It runs CI's gates and writes the bundle, as CI does, then, signed in, asks the installation
whether it accepts the application. Each gate and what Mix prints for it go to stderr. The result
on stdout looks like this:

```text
✓ Every gate passed, and EHOS accepts ehos.yaml and the manifest.

  GATE                                                      RESULT    TIME
  mix deps.get --only test --check-locked                   ✓ passed  4 s
  mix hex.audit                                             ✓ passed  1 s
  mix format --check-formatted                              ✓ passed  1 s
  mix compile --warnings-as-errors                          ✓ passed  38 s
  mix credo                                                 ✓ passed  3 s
  mix test                                                  ✓ passed  12 s
  mix ehos_contract.check                                   ✓ passed  2 s
  mix ehos_contract.schema --check                          ✓ passed  2 s
  mix ehos_contract.bundle --output-dir _build/ehos.bundle  ✓ passed  2 s

  EHOS        https://ehos.example.com
  ehos.yaml   accepted as ehos.yaml/v7
  Manifest    accepted for shop, as ehos.manifest/v10
  Bundle      _build/ehos.bundle

Next:
  ehosctl builds register _build/ehos.bundle --image IMAGE
```

- **A gate fails:** `verify` prints the table of the gates and names the gate that failed. Its
  output is above the table. Correct what it says, and run `verify` again.
- **EHOS does not accept `ehos.yaml` or the manifest:** the installation runs an EHOS older than the
  template. An application from `ehos_app` 0.42.0 or later whose contracts publish an event, or
  subscribe to one through a policy, writes `ehos.manifest/v10` and needs EHOS 0.33.0 or later. The
  example's contract publishes. Another application from `ehos_app` 0.22.0 or later needs EHOS
  0.21.0 or later.
  `ehosctl versions` shows both versions; an EHOS older than 0.5.0 has no API for
  `ehosctl`, and every command meets a 404. Upgrading EHOS is the operator's: `ehosctl upgrade`
  ([INSTALLING.md](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#looking-after-it)).

## 7 · The environment and its database

```sh
ehosctl env show production
```

It works when the environment has a PostgreSQL bound as its default:

```text
Environment   production
Type          production
Quota         the installation's
Limits        the installation's

KIND      RESOURCE  FOR      SCHEMA  USED  ID
postgres  shared    default  <none>  no    66d53e11-…
```

- **No environment `production`, or no row `postgres … default`:** the **administrator** creates
  the environment, says that the installation's PostgreSQL serves production (`ehosctl resources
  list` names it), and binds it:

  ```sh
  ehosctl env create production --type production
  ehosctl resources classify shared production
  ehosctl env bind production shared
  ```

  These need `ehos.environment.manage` and `ehos.resource.manage`, which `ehos.administrator` and
  `ehos.platform_operator` hold. A resource serves production environments or the others, never
  both, and is classified once.

A version reaches production only by promotion, after it is tried as a candidate in an ephemeral
environment of its own ([eh-os D-105](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0105-production-is-reached-only-by-promoting-a-candidate-and-a-promotion-is-a-record-of-its-own-approved-by-the-application-s-process-owner.md)).
That environment gets its database from the installation's second PostgreSQL, `trial`, through
the installation's default template:

- **`ehosctl env create` refuses `no_template`, or the candidate `needs.database`:** the
  **administrator** says `trial` serves the other environments (`ehosctl resources classify trial
  non_production`), and makes `sandbox` the default with `trial` as its postgres, in the
  console's **Templates** or with `ehosctl env template create sandbox --default` and
  `ehosctl env template bind sandbox trial`. A template is copied into an environment when it is
  made, so this changes only the environments made after it. A candidate's environment made
  before it gets `trial` from the administrator (`ehosctl env bind <environment> trial`), or is
  removed, its data with it, and made again by whoever deploys the application (`ehosctl env
  remove <environment> --confirm <environment>`, then `ehosctl env create <environment> --app
  <application>`).

## 8 · Deploy a candidate, and promote it

This step takes the application to production in five parts. Do them in this order. Each part
needs the result of the one before it. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this step.

| Part | How often |
| --- | --- |
| Register the application | One time |
| Connect the repository | One time for the repository, and one time for each developer |
| Set the secrets | When `ehos.yaml` names a new secret, or a value changes |
| Deploy a candidate | For each version |
| Promote it | For each version that goes to production |

### Register the application

EHOS must know the application before it makes an environment for it, trusts its repository or
keeps its secrets. Take the application manifest from the run of CI on `main`, and register it:

```sh
rm -rf _build/deploy
gh run download "$(gh run list -w ci.yml -e push -b main -s success -L 1 --json databaseId -q '.[0].databaseId')" \
  -n ehos-deployment -D _build/deploy
ehosctl apps register _build/deploy/ehos.bundle/ehos.manifest.json
```

It works when `ehosctl apps show shop` lists one version. The version runs nowhere yet.

`gh run download` does not write over an earlier download, so `rm` removes it first. A project made
before `ehos_app` 0.22.0 has `ehos.manifest.json` and `ehos.graph/` there instead of
`ehos.bundle/`. Move its `ehos_app` first (the generated `DEVELOPMENT.md`, "Keeping it current").

- **A refusal for `ehos.application.register`:** a new application needs this capability on the
  whole platform. Ask the **administrator** to run the command. The administrator can then bind you
  a role that does the rest of this step, in this application alone:

  ```sh
  ehosctl role-bindings bind ehos.application_administrator --to you@example.com --app shop
  ```

### Connect the repository

After this part, CI registers each build with EHOS, and you deploy a build by its commit. The
repository keeps no key to EHOS: CI uses the token that GitHub gives each job. CI registers builds
and deploys none, unless you also turn on
[previews of pull requests](../packages/ehosctl/docs/commands/github-actions.md#deploy-from-a-job).

1. Protect `main` on GitHub, under **Settings**, **Rules**, **Rulesets**. Require a pull request
   before a merge, block force pushes, and leave the bypass list empty. A run on `main` reaches each
   ephemeral environment of the application, so only a merged pull request may change `main`.
2. Trust the repository, for its pull requests and for `main`:

   ```sh
   ehosctl trusts add --app shop --repo EmpoweredHouse/shop \
     --ref 'refs/pull/*/merge' --ref refs/heads/main
   ```

   EHOS warns about pull requests, and about a branch beside them. The ruleset answers the warning
   about the branch. For the other, keep the setting "Send write tokens to workflows from fork pull
   requests" off in the repository.
3. Link your GitHub account. EHOS accepts a run only from an account that is linked to a person who
   can deploy the application:

   ```sh
   ehosctl github link
   ```

4. Name the installation in the repository. Set the second variable only if the installation has a
   CA of its own:

   ```sh
   gh variable set EHOSCTL_URL --body https://ehos.example.com
   gh variable set EHOSCTL_CA_PEM < ca.crt
   ```

5. Merge a pull request to `main`, and wait for its run. Then list the builds:

   ```sh
   ehosctl builds list shop --ref refs/heads/main
   ```

It works when the list shows the commit that you merged.

- **A run on a pull request fails at "Register the build":** the most frequent cause is a GitHub
  account that is not linked. The person who started the run does so with `ehosctl github link`,
  then runs the failed job again.
- **A run on `main` passes and registers no build:** the summary of the run gives the cause. The
  GitHub account is not linked, or the trust does not accept `refs/heads/main`.
- **The trust accepts pull requests only:** remove it with `ehosctl trusts remove`, and add it with
  both refs. `ehosctl trusts list --app shop` gives its id.

More about trusts:
[Deploying from GitHub Actions](../packages/ehosctl/docs/commands/github-actions.md).

### Set the secrets

Do this part only if `needs.secrets` in `ehos.yaml` names a secret. The new application names
none. If a secret has no value, EHOS refuses the deployment with `secret_unresolved` and names
the secret.

Never put a value in the command itself, because another process can read it. Send it through a
pipe, here from the clipboard on macOS:

```sh
pbpaste | ehosctl secrets set smtp_password --app shop --template sandbox
pbpaste | ehosctl secrets set smtp_password --app shop --env production
```

- **`--template`** sets the value for each ephemeral environment made from that environment
  template. `ehosctl env template list` names the environment templates.
- **`--env`** sets the value for one environment. Production gets only its own value.

It works when `ehosctl secrets list --app shop --env production` names each secret. EHOS never
shows a value again. A new value restarts the deployments that use the secret, unless `ehos.yaml`
pins a version of it. Other ways to give a value:
[Secrets](../packages/ehosctl/docs/commands/secrets.md).

### Deploy a candidate

A version reaches production only after it runs in an ephemeral environment. The deployment there
is a candidate.

```sh
ehosctl env create shop-try --app shop --ttl 3d
ehosctl deploy shop --env shop-try --build latest --ref refs/heads/main
```

`env create` makes the environment from the default environment template of the installation. Do it
one time. A later deployment to `shop-try` replaces the candidate there, and withdraws a promotion
that waits for it.

- **Keep the name of the environment short.** The name of the database schema holds the names of the
  application and of the environment. EHOS refuses a schema name that is too long.
- **The environment expires.** `--ttl` says when. To give it more time, run
  `ehosctl env extend shop-try --ttl 3d`. EHOS removes an expired environment with its data.
- **An application has a maximum number of ephemeral environments**, 3 by default. A preview of an
  open pull request uses one of them.

`deploy` waits for at most 10 minutes. EHOS makes the database schema, runs the migrations, starts
the application and seeds it with `priv/repo/seeds.exs`. The deployment works when it ends like
this and exits 0:

```text
==> Waiting until the deployment is active, for at most 10 minutes
==> State of the deployment: activating
==> State of the deployment: active

✓ Deployment 5f0c… is active in shop-try.
  Address   https://shop.shop-try.ehos.example.com
```

The first deployment in each new environment also makes the roles of the application current there,
so it needs `ehos.application.register` and `ehos.application.deploy`. To use the application at
its address, bind yourself one of its roles in `shop-try` (step 9).

#### Deploy an image by hand

If the repository is not connected yet, deploy the image that you downloaded with the manifest:

```sh
ehosctl deploy shop --env shop-try --bundle _build/deploy/ehos.bundle --preview
ehosctl deploy shop --env shop-try --image "$(cat _build/deploy/image)" --bundle _build/deploy/ehos.bundle
```

`--preview` deploys nothing. It shows what the deployment would do and every reason EHOS would
refuse it, and exits 1 when it would be refused:

```text
· What a deployment of shop to shop-try would do. ehosctl deployed nothing.
  Manifest digest    sha256:…
  …

NEEDS     ASKS FOR        BOUND TO
database  postgres >= 16  trial, PostgreSQL 18, schema ehos_shop_shop_try

Next:
  ehosctl deploy shop --env shop-try --bundle _build/deploy/ehos.bundle --image IMAGE --installation shop
```

EHOS cannot check which commit such an image came from. To show it with the deployment, state it
with `--commit` and `--ref`.

### Promote it

Try the candidate at its address. Then ask for its promotion, and have a process owner approve it:

```sh
ehosctl promotions shop                                            # the id of the candidate
ehosctl promote shop --candidate <deployment id> --env production
ehosctl promotions --waiting                                       # as the process owner
ehosctl approve <promotion id>
```

`promote` changes nothing in production. `approve` prints the review of the promotion, asks you to
confirm, and waits until the deployment in production is active. With the role
`ehos.process_owner` alone, you cannot read that deployment: `approve` says so and does not wait.
Production gets the image and the manifest of
the candidate, with the data and the secrets of production. `ehosctl apps show shop` says what runs
there.

- **Who approves:** a person with the role `ehos.process_owner` on shop. The **administrator** binds
  it. The administrator of the application cannot.
- **The first promotion needs one more role.** It makes the roles of shop current in production, so
  its approver also needs `ehos.application.register` there. Each later promotion that changes the
  roles needs it too. The role `ehos.registrar` holds that capability alone:

  ```sh
  ehosctl role-bindings bind ehos.process_owner --to owner@example.com --app shop
  ehosctl role-bindings bind ehos.registrar --to owner@example.com --app shop --env production
  ```

- **Four eyes:** if the installation has it on, the approver is not the person who deployed the
  candidate or asked for the promotion. `ehosctl status` says if it is on.
- **Keep the candidate until the approval.** If `shop-try` expires first, EHOS withdraws the
  promotion.

To refuse or withdraw a promotion: [Promotions](../packages/ehosctl/docs/commands/promotions.md).

### If EHOS refuses, or the deployment fails

- **`promotion_required`:** you deployed straight to production. Promote a candidate instead.
- **`needs.database: … has no resource bound for a postgres database`:** step 7.
- **`secret_unresolved`:** set the secret that the message names ("Set the secrets").
- **A refusal for a capability you do not hold:** the **administrator** binds you
  `ehos.application_administrator` on shop ("Register the application").
- **`Deployment … failed in shop-try: ProgressDeadlineExceeded: …`, exit 1, after about three
  minutes:** the application did not start. The version deployed before keeps serving, and a first
  deployment is stopped. Most often the cluster cannot pull the image, or the release stops at start.
  The installation reads packages with one token, whose account must see the packages of the
  repository ([eh-os#219](https://github.com/EmpoweredHouse/eh-os/issues/219)).
  Read what the application wrote with `ehosctl logs shop --env shop-try`. Deploy again once it is
  fixed.
- **Exit 5 after ten minutes, with the state it is still in:** EHOS is still working on it.
  `ehosctl apps history shop --env shop-try` says the state later; a deployment that stays
  `activating` is the operator's to look into
  ([INSTALLING.md, Troubleshooting](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#troubleshooting)).

## 9 · Let people in

### Give people a role of the application

```sh
ehosctl role-bindings bind shop.clerk --to you@example.com --app shop --env production
ehosctl roles
```

Nobody can use the application until a role of it is bound to them, the platform's administrator
included. A role is the application's name and an actor of its domain (`lib/shop/domain.ex`); the
template's example has `clerk` and `auditor`. Binding a role to someone needs the right to manage
role bindings there, which the **administrator** has, and the application's administrator.

It works when `ehosctl roles` lists `shop.clerk` held by you in `shop`, `production`.

- **Refused for its scope:** an application's role is bound in one of its environments, so it
  takes both `--app` and `--env`.
- **`not_in_force`:** the environment has no current version, or its current version does not have
  that role. Deploy or promote the application there first.

### Hand the application over to another developer

The other developer can start when shop is registered, also before its first deployment.

1. The **administrator** makes an account for them (step 0), and binds the role that runs the
   application:

   ```sh
   ehosctl role-bindings bind ehos.application_administrator --to dev@example.com --app shop
   ```

   They can now deploy shop in each environment, set its secrets, read its logs and bind its roles.
   They cannot approve a promotion.
2. If they also approve promotions, the **administrator** binds `ehos.process_owner` too:

   ```sh
   ehosctl role-bindings bind ehos.process_owner --to dev@example.com --app shop
   ```

   If four eyes is on, a second person must approve what they deploy.
3. Give them write access to the repository on GitHub.
4. They install `ehosctl` (step 1), sign in (step 5), and link their own GitHub account. Nobody can
   do this for them:

   ```sh
   ehosctl github link
   ```

It works when `ehosctl roles`, which they run, lists `ehos.application_administrator` in `shop`, and
the run of their next pull request passes "Register the build".

## 10 · Use it

Open `https://shop.production.ehos.example.com`: the application's home page, with a link to
**Your access**. That page, `/access`, needs a person: it sends you to EHOS to sign in (at once,
when your browser is signed in to the console already) and back, then shows who EHOS says you are,
each capability the contracts declare, and whether one of your roles grants it. A project made
before `ehos_app` 0.11.0 opens on Phoenix's welcome page instead, with the **Sign in** button at
the top; the next `mix ehos_app.install` replaces that page while nobody changed it.

The page `/entries/new` records an entry, as in step 3. You can also run each command from the
terminal:

```sh
ehosctl apps
ehosctl call shop shop.record_entry entry_id="$(uuidgen)" amount:=100
```

`apps` lists what each application offers and what your roles let you do. `call` does one thing
as you; it works when it prints the receipt:

```text
✓ Done: shop.record_entry, as 0192d3a4-….
  Identity   {"entry_id":"…"}
  Event      shop.entries.recorded at position 1
```

- **The browser warns that the connection is not private:** it does not trust the installation's
  CA (step 5).
- **EHOS says no role bound to you there grants anything, at sign-in, or `call` exits 3 saying
  none of your roles is bound in the application:** step 9.
- **`call` exits 3, naming the capability:** your role does not grant it; step 9, with a role whose
  actor may do that. In the example, `flag_entry` is the `auditor`'s, and a `clerk` is refused it.
  The application decides and records that refusal.
- **`call` names a field that is missing or does not fit:** the application says what its command
  takes. `entry_id` is the caller's to give.

`ehosctl audit` lists what EHOS decided, newest first: the invitation, the environment, the
deployment with every capability and role it added, the role binding, and each credential it
issued, with whose it was and what it allowed. It needs `ehos.audit.read` and lists only the
scopes where you hold it: the platform's administrator and the administrator of an application
(step 8) hold it, at the whole platform and in that application. Without it the read is refused,
and the refusal is recorded; `ehosctl activity` lists what was done in your name, and needs no
capability.

## 11 · Later

```sh
ehosctl versions
```

It says, for `ehosctl`, EHOS, `ehos_app`, `ehos_contract` and `ehos_design`, the version in use,
the newest, whether the installation accepts it, and the command that moves to it. `ehosctl` also
says so after a command, at most once a day.

- **A new `ehosctl`:** the `mise use -g …@<version>` it prints
  ([Upgrading](../packages/ehosctl/README.md#upgrading)).
- **A new template:** move `ehos_app` in `mix.exs` as `versions` prints it, then `mix deps.get`,
  `mix ehos_app.install` and `mix precommit`
  ([packages/ehos_app](../packages/ehos_app/README.md)). Its changelog says what a project made
  before a release must change by hand.
- **A change to the application:** merged to `main`, it is built by CI, and deployed as in step 8,
  over the version before; its data is kept. The generated `DEVELOPMENT.md` has the rest: the
  contract first, migrations that take two deploys, building the image yourself.
