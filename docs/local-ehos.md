# Try an application on a local EHOS

This page is for a developer of an application that `ehos_app` generated. It shows how to run the
application in a complete EHOS on your computer. There you can sign in to it and use its roles.
The [glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
and the [glossary of `ehos_contract`](https://github.com/EmpoweredHouse/ehos_contract/blob/main/packages/ehos_contract/docs/glossary.md)
define the words of this page.

`mix phx.server` runs the application without EHOS. In a new project, the development sign-in is
on. In such a project, a person signs in at `/dev/sign-in` as actors they choose. The application
checks that credential as one from EHOS. The people, their grants and the mail are stand-ins.

`ehosctl local` runs a released EHOS in Docker on your computer, at `https://ehos.localhost`. It
has a database of its own. It sends no mail. Only your computer reaches it.

To try a pull request, use its preview on an installation of EHOS: the `DEVELOPMENT.md` of the
application, "Previews of pull requests", says how.

In the commands below, `<app>` is the name of the application in EHOS: the `name:` of its domain.
It has a dash for each underscore in the name of the project: the project `field_service` is
`field-service` in EHOS. `<actor>` is an actor of the domain.

## Prerequisites

- `ehosctl` 0.79.0 or later, and mise, installed as the
  [golden path](golden-path.md#1--install-ehosctl) says.
- Docker on this computer, with 5 GB of memory, 2 CPUs and 20 GB of disk for EHOS. With less,
  `up` warns. EHOS can then be slow or stop.
- On Linux, Docker Engine 28 or later.
- Ports 443 and 5111 of this computer are free.
- No other Docker network uses the addresses `10.249.0.0/24`.
- The application, after its `mix setup`.

To deploy an image that you built, you need no checkout of eh-os, no GitHub repository of the
application and no token.

## Start the local EHOS

1. Start EHOS. Put your email address in the command.

   ```sh
   ehosctl local up --email <your email>
   ```

   `up` lists what it adds to this computer, such as the cluster `ehos-local`, the images in
   Docker and the folder `~/.ehos/local`. Answer `y`. The first time, this takes some minutes. At
   the end, `up` prints a link that signs you in one time. It prints the link only in a terminal.

2. Open the link within 15 minutes. The browser warns about the certificate, because this EHOS made
   it. Add an exception for this site only. You are now the administrator of this EHOS.

3. Within 10 minutes, set a password on the **Profile** page of your account,
   `https://ehos.localhost/account/profile`. The link sets no password, and `ehosctl login` asks
   for one.

If the link expired, or you did not set the password in time, run `ehosctl local invite <your email>`
for a new link.

The administrator holds each platform capability of EHOS, but no role of an application. On an
installation of other people you get fewer platform capabilities: the `DEVELOPMENT.md` of the application,
"Who deploys, and joining the team", says which.

## Sign in, and give EHOS a database

Do these steps one time for each new local EHOS.

1. Sign in to the local EHOS. `ehosctl` keeps it under the name `local`, with the certificate
   authority (CA) that `up` kept. The CA is the certificate that signed the certificate of this
   EHOS. With it, `ehosctl` trusts this EHOS.

   ```sh
   ehosctl login https://ehos.localhost
   ```

   The command opens the log-in page in your browser, where you type the password. This sign-in
   does not change the current installation of `ehosctl`: `local` is never the current one.

2. Give EHOS a database for the ephemeral environments.

   ```sh
   ehosctl local setup
   ```

   `setup` prints a line for each item, and a `✓` for each item that it changed. Each new
   ephemeral environment then gets its database on the PostgreSQL server in the cluster. Without
   this step, EHOS refuses `env create` with `no_template`.

## Link the application to the local EHOS

Without a link, a command in the folder of the application goes to your current installation. That
can be a server of your company. With a link to `local`, each command of this page that you run in
that folder goes to the local EHOS.

1. In the folder of the application, show the link that the application has.

   ```sh
   ehosctl link --show
   ```

   If the application has a link to another installation, do not do step 2, which replaces that
   link. Add `--installation local` to each `ehosctl` command below that is not `ehosctl local`.

2. Link the application to the local EHOS.

   ```sh
   ehosctl link --installation local
   ```

   The link is for each clone and worktree of the repository on this computer.

If you add the remote `origin` to the repository later, do step 2 again. `ehosctl` then knows the
repository by its remote, and does not find the earlier link.

The link stays after `ehosctl local down`. To send the commands to your current installation again,
run `ehosctl unlink` in the folder of the application.

## Deploy an image that you built

Do these steps in the folder of the application. The image and the bundle must come from the
same commit, and EHOS cannot check that they do. Do not change the code between steps 1 and 3.

1. Build the image.

   ```sh
   docker build --tag <app>:local .
   ```

2. Send the image to the registry of the local EHOS.

   ```sh
   ehosctl local push <app>:local
   ```

   `push` prints the reference of the image, with its digest, and the `ehosctl deploy` command that
   takes it. Copy the reference for step 7.

3. Write the bundle. `mix ehos_contract.bundle` refuses a folder that is not empty, so `rm` removes
   the earlier bundle first.

   ```sh
   rm -rf _build/ehos.bundle
   mise exec -- mix ehos_contract.bundle --output-dir _build/ehos.bundle
   ```

4. Register the application. Do this one time for each local EHOS.

   ```sh
   ehosctl apps register _build/ehos.bundle/ehos.manifest.json
   ```

5. Make an ephemeral environment for the application.

   ```sh
   ehosctl env create <app>-try --app <app>
   ```

   The environment expires after 1 day, and EHOS removes it with its data.

6. If `needs.secrets` in `ehos.yaml` names secrets, set each one. A new application names none.
   Paste the command. If `Value:` does not show, press Enter. When it shows, paste the value, then
   press Enter.
   The terminal does not show the value, and the shell does not keep it in its history.

   ```sh
   (unset v; set +ax; printf 'Value: ' && IFS= read -rs v && echo && printf %s "$v" | ehosctl secrets set <secret> --app <app> --env <app>-try)
   ```

   If a secret has no value, EHOS refuses the deployment with `secret_unresolved`.

7. Deploy the image with the bundle. Use the reference that `push` printed.

   ```sh
   ehosctl deploy <app> --env <app>-try --image <reference> --bundle _build/ehos.bundle
   ```

   The reference starts with `k3d-ehos-local-registry.localhost:5111/`, the name that the cluster
   has for its registry. `ehosctl deploy` waits until the deployment is active, or until it fails,
   for 10 minutes at most.

8. If `ehos.yaml` has `needs.people`, agree that the application can read the people. EHOS refuses
   this before the first deployment in the environment.

   ```sh
   ehosctl people agree <app> --env <app>-try
   ```

9. Bind yourself a role of the application in the environment. Nobody can use the application
   until a role is bound to them, the administrator included.

   ```sh
   ehosctl role-bindings bind <app>.<actor> --to <your email> --app <app> --env <app>-try
   ```

10. Open `https://<app>.<app>-try.ehos.localhost`, and sign in. The browser warns about the
    certificate of this address too: add an exception for this site only.

## Deploy a newer version

Do steps 1, 2, 3 and 7 of "Deploy an image that you built" again, with the new reference. The new
version replaces the earlier one in the same environment.

To keep the environment longer than 1 day, extend it:

```sh
ehosctl env extend <app>-try --ttl 3d
```

If the environment expired, do steps 5 to 10 again. The new environment has no secrets, no people
agreement and no role bindings.

## Deploy the image that CI built

The local EHOS has no token for `ghcr.io`, so it cannot pull a private image from there. Pull the
image into Docker yourself, then send it to the local EHOS:

1. In the folder of the application, download the image name and the bundle of the newest run of CI
   on `main`. This needs the GitHub CLI, signed in with `gh auth login`.

   ```sh
   run=$(gh run list -w ci.yml -e push -b main -s success -L 1 --json databaseId -q '.[0].databaseId')
   rm -rf _build/deploy
   gh run download "$run" -n ehos-deployment -D _build/deploy
   ```

   `gh run download` does not write over an earlier download. The `rm` removes it.

2. Pull the image, and send it to the local EHOS. `docker pull` needs a sign-in to `ghcr.io` that
   can read the package of the application.

   ```sh
   docker pull "$(cat _build/deploy/image)"
   ehosctl local push "$(cat _build/deploy/image)" --name <app>
   ```

3. Do the steps of "Deploy an image that you built" that this local EHOS still needs. Use
   `_build/deploy/ehos.bundle` in place of `_build/ehos.bundle`, and the reference that this `push`
   printed.
   - If the application is not registered in this local EHOS, do step 4.
   - If `<app>-try` does not exist, do steps 5 and 6.
   - Do step 7.
   - If `<app>-try` is new, do steps 8 and 9.
   - Do step 10.

   For a newer image from CI, do steps 1 and 2 of this section, then step 7.

## Stop, start and remove the local EHOS

- `ehosctl local stop` stops the cluster and gives its memory back. The data stays.
- `ehosctl local start` starts it again. After a restart of your computer or of Docker, the cluster
  stays stopped until you run it.
- `ehosctl local upgrade` moves EHOS to the newest release, and keeps the data. It asks first. It
  refuses an earlier release, because the migrations of EHOS do not run backwards.
- `ehosctl local down` deletes the cluster with EHOS and all its data. It asks first.

[Running EHOS on your computer](../packages/ehosctl/docs/commands/local.md) gives each command in
full.

## What can go wrong

- **`ehosctl local up` says that it needs ports 443 and 5111.** Another program uses one of them,
  such as the developer's cluster of eh-os. Stop that program, then run `up` again. For the
  developer's cluster, run `mix ehos.cluster stop` in eh-os.
- **The log-in page asks for a password that you did not set.** Run
  `ehosctl local invite <your email>`. It prints a new link that signs you in one time.
- **EHOS refuses `env create` with `no_template`, or refuses the deployment with `unbound` and
  `needs.database:`.** Run
  `ehosctl local setup`. An environment made before that has no database: remove it with
  `ehosctl env remove <app>-try --confirm <app>-try`, then make it again.
- **The deployment is refused with `image_not_allowed`.** The name in `--image` must be the
  reference that `ehosctl local push` printed.
- **The deployment does not become active, and its pod cannot pull the image.** The registry does
  not have this digest. A new local EHOS has an empty registry: push the image again, and deploy
  the reference that this push prints.
- **Another message.** [Running EHOS on your computer](../packages/ehosctl/docs/commands/local.md),
  "What can go wrong", gives the messages of `ehosctl local` and their fixes.

## Next steps

- The `DEVELOPMENT.md` of the application, "Previews of pull requests": try a pull request on an
  installation of EHOS.
- The `DEVELOPMENT.md` of the application, "Deploying": move a version to production.
