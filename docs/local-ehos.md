# Try an application on a local EHOS

This page is for a developer of an application that `ehos_app` generated. It shows how to run the
application in a complete EHOS on your computer. There you can sign in to it and use its roles.
The [glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

`mix phx.server` runs the application without EHOS. Where the development sign-in is on, as in a new
project, a person signs in at `/dev/sign-in` as actors they choose, with a key that the application
makes at start. The credential is checked as one from EHOS, but the people, their grants and the
mail are stand-ins. eh-os runs a complete EHOS in a k3d cluster on your computer, at
`https://ehos.localhost`. It has a database of its own, sends no mail, and only you use it.

There are two ways to deploy the application there:

- [Deploy an image that you built](#deploy-an-image-that-you-built) on your computer. Start with
  this one: it needs no GitHub repository of the application, no run of CI and no token for
  `ghcr.io`.
- [Deploy the image that CI built](#deploy-the-image-that-ci-built) from `main`. Use it to try the
  exact image that an installation of EHOS gets.

To try a pull request, use its preview on an installation of EHOS: the `DEVELOPMENT.md` of the
application, "Previews of pull requests", says how.

In the commands below, `<app>` is the name of the application in EHOS: the `name:` of its domain.
It has a dash for each underscore in the name of the project: the project `field_service` is
`field-service` in EHOS. `<actor>` is an actor of the domain.

## Prerequisites

- A checkout of [eh-os](https://github.com/EmpoweredHouse/eh-os), which is a private repository:
  your GitHub account must be able to read it.
- The tools that the
  [DEVELOPMENT.md of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/DEVELOPMENT.md),
  "Once per machine", names: Docker, and the tools that asdf installs, k3d among them. Run
  `asdf install` and `mix setup` in the checkout one time.
- `ehosctl` and mise, installed as the [golden path](golden-path.md#1--install-ehosctl) says.
- The application, after its `mix setup`.

The builds download public dependencies from the internet, also from GitHub, without a token.

## Start the local EHOS

Do these steps in the checkout of eh-os. Each `kubectl` command names the context `k3d-ehos`, so
it acts only on the local cluster.

1. Start the cluster. The first time, this takes a few minutes.

   ```sh
   mix ehos.cluster up
   ```

   EHOS answers at `https://ehos.localhost`. The CA certificate of the cluster is in
   `_build/k3d/ca.crt`.

2. Make yourself the administrator of the local EHOS.

   ```sh
   kubectl --context k3d-ehos -n ehos-system exec deployment/ehos-governance -c governance -- bin/ehos eval 'Ehos.Release.invite("<your email>")'
   ```

   The command prints a link, and a line that says that you are `ehos.administrator` now. If that
   line is not there, the cluster has an administrator already. You can open the console, but you
   cannot register or deploy the application. Make a new cluster: `mix ehos.cluster down`, then do these steps again.

3. Open the link within 15 minutes. It signs you in one time. The browser warns about the
   certificate: add an exception for this site only.

4. Right after you open the link, set a password on **Account settings**,
   `https://ehos.localhost/people/settings`. `ehosctl login` asks for it, and the cluster sends no
   mail to reset it.

The administrator holds each capability of EHOS. The local EHOS thus refuses you nothing that a
role allows. On an installation of other people you get less: the `DEVELOPMENT.md` of the
application, "Who deploys, and joining the team", says what.

## Sign in, and give EHOS a database

Do these steps one time for each cluster.

1. Sign in to the local EHOS with its CA. `ehosctl` keeps it under the name `local`.

   ```sh
   EHOSCTL_CA_FILE=<eh-os>/_build/k3d/ca.crt ehosctl login https://ehos.localhost --installation local
   ```

   This sign-in makes `local` the current installation of `ehosctl`, also for your other projects.
   To go back to another installation, run `ehosctl installations use <name>`.

   Each command below has `--installation local`, so it goes to the local EHOS whatever the current
   installation is. The option also wins over the variable `EHOSCTL_INSTALLATION`.

2. Give EHOS a database for the ephemeral environments.

   ```sh
   ehosctl resources classify trial non_production --installation local
   ehosctl env template create sandbox --default --installation local
   ehosctl env template bind sandbox trial --installation local
   ```

   Each new ephemeral environment gets the database `trial`. Without this step, `env create` is
   refused with `no_template`.

## Deploy an image that you built

Do these steps in the folder of the application. The image and the bundle must come from the
same commit, and EHOS cannot check that they do. Do not change the code between steps 1 and 2.

1. Build the image, and push it to the registry of the cluster.

   ```sh
   docker build --tag localhost:5111/<app>:local .
   docker push localhost:5111/<app>:local
   ```

   `docker push` prints the digest of the image: `sha256:` and 64 characters. Copy it for step 6.

2. Write the bundle. `mix ehos_contract.bundle` refuses a folder that is not empty, so `rm` removes
   the earlier bundle first.

   ```sh
   rm -rf _build/ehos.bundle
   mise exec -- mix ehos_contract.bundle --output-dir _build/ehos.bundle
   ```

3. Register the application. Do this one time for each cluster.

   ```sh
   ehosctl apps register _build/ehos.bundle/ehos.manifest.json --installation local
   ```

4. Make an ephemeral environment for the application.

   ```sh
   ehosctl env create <app>-try --app <app> --installation local
   ```

   The environment expires after 1 day, and EHOS removes it with its data.

5. If `needs.secrets` in `ehos.yaml` names secrets, set each one. A new application names none.
   Paste the command. If `Value:` does not show, press Enter. When it shows, paste the value, then
   press Enter. The terminal does not show the value, and the shell does not keep it in its history.

   ```sh
   (unset v; set +ax; printf 'Value: ' && IFS= read -rs v && echo && printf %s "$v" | ehosctl secrets set <secret> --app <app> --env <app>-try --installation local)
   ```

   If a secret has no value, EHOS refuses the deployment with `secret_unresolved`.

6. Deploy the image with the bundle. Put the digest from step 1 after the `@`.

   ```sh
   ehosctl deploy <app> --env <app>-try --image k3d-ehos-registry.localhost:5111/<app>@sha256:<digest> --bundle _build/ehos.bundle --installation local
   ```

   `k3d-ehos-registry.localhost:5111` is the name that the cluster has for the registry
   `localhost:5111`. `ehosctl deploy` waits until the deployment is active, or until it fails, for
   10 minutes at most.

7. If `ehos.yaml` has `needs.people`, agree that the application can read the people. EHOS refuses
   this before the first deployment in the environment.

   ```sh
   ehosctl people agree <app> --env <app>-try --installation local
   ```

8. Bind yourself a role of the application in the environment. Nobody can use the application
   until a role is bound to them, the administrator included.

   ```sh
   ehosctl role-bindings bind <app>.<actor> --to <your email> --app <app> --env <app>-try --installation local
   ```

9. Open `https://<app>.<app>-try.ehos.localhost`, and sign in. The browser warns about the
   certificate of this address too: add an exception for this site only.

## Deploy a newer version

Do steps 1, 2 and 6 of "Deploy an image that you built" again, with the new digest. The new version
replaces the earlier one in the same environment.

To keep the environment longer than 1 day, extend it:

```sh
ehosctl env extend <app>-try --ttl 3d --installation local
```

If the environment expired, do steps 4 to 9 again. The new environment has no secrets, no people
agreement and no role bindings.

## Deploy the image that CI built

This way needs more than the first one:

- The repository of the application on GitHub, and a run of CI on `main` that succeeded.
- The GitHub CLI, signed in with `gh auth login` to an account that can read the repository.
- A classic GitHub token with the scope `read:packages` alone, and a short expiry. The image of the
  application is a private package on `ghcr.io`, and the cluster uses the token to pull it. The
  token can read each package that you can see, and EHOS copies it into each environment of the
  cluster.

1. In the checkout of eh-os, give the cluster the token. Do this one time for each cluster.

   - Replace `<your GitHub user>` in the command below.
   - Paste the command. If `GitHub token:` does not show, press Enter.
   - When `GitHub token:` shows, paste the token, then press Enter. The terminal does not show the
     token.

   ```sh
   (unset v; set +ax; printf 'GitHub token: ' && IFS= read -rs v && echo && [ -n "$v" ] &&
     printf '%s:%s' '<your GitHub user>' "$v" | base64 | tr -d '\n' |
     sed 's/.*/{"auths":{"ghcr.io":{"auth":"&"}}}/' |
     kubectl --context k3d-ehos -n ehos-system create secret docker-registry ehos-pull-credential --from-file=.dockerconfigjson=/dev/stdin)
   ```

   `kubectl` then prints `secret/ehos-pull-credential created`. If `kubectl` prints nothing, the
   token was empty and the cluster got no credential: run the command again.

   If `kubectl` prints `AlreadyExists`, the cluster has a credential already. To replace it, delete
   it, then run the command above again:

   ```sh
   kubectl --context k3d-ehos -n ehos-system delete secret ehos-pull-credential
   ```

   The shell does not keep the token in its history. `kubectl` reads the token from its standard
   input. So other users of the computer do not see it in the list of processes, and no program
   gets it in its environment.

   Then deploy EHOS again:

   ```sh
   mix ehos.cluster deploy
   ```

2. In the folder of the application, download the image name and the bundle of the newest run of CI
   on `main`.

   ```sh
   run=$(gh run list -w ci.yml -e push -b main -s success -L 1 --json databaseId -q '.[0].databaseId')
   rm -rf _build/deploy
   gh run download "$run" -n ehos-deployment -D _build/deploy
   ```

   `gh run download` does not write over an earlier download. The `rm` removes it.

3. If the application is not registered in this cluster, register it.

   ```sh
   ehosctl apps register _build/deploy/ehos.bundle/ehos.manifest.json --installation local
   ```

4. If the application has no environment, do steps 4 and 5 of "Deploy an image that you built".

5. Deploy the image with the bundle.

   ```sh
   ehosctl deploy <app> --env <app>-try --image "$(cat _build/deploy/image)" --bundle _build/deploy/ehos.bundle --installation local
   ```

6. If the environment is new, do steps 7 to 9 of "Deploy an image that you built".

For a newer version from CI, do steps 2 and 5 again.

## What can go wrong

- **`ehosctl login` refuses the certificate.** The cluster makes a new CA each time `mix
  ehos.cluster up` creates it. Sign in again with the new `_build/k3d/ca.crt`.
- **The log-in page asks for a password that you did not set.** Do step 2 of "Start the local
  EHOS" again. It prints a new link that signs you in one time.
- **`env create` is refused with `no_template`, or the deployment with `needs.database`.** Do
  step 2 of "Sign in, and give EHOS a database". An environment made before that step has no
  database: remove it with
  `ehosctl env remove <app>-try --confirm <app>-try --installation local`, then make it again.
- **The deployment is refused with `image_not_allowed`.** For an image that you built, the name in
  `--image` starts with `k3d-ehos-registry.localhost:5111/`, not with `localhost:5111/`.
- **The deployment of an image that you built does not become active, and its pod cannot pull the
  image.** The registry does not have this digest. A new cluster has an empty registry: push the
  image again, and deploy the digest that this push prints.
- **The deployment of an image from CI does not become active, and its pod cannot pull the
  image.** The cluster has no token, or the token cannot read the package. Delete the secret, do
  step 1 of "Deploy the image that CI built" again, then deploy again.

  ```sh
  kubectl --context k3d-ehos -n ehos-system delete secret ehos-pull-credential
  ```

- **Another message of the cluster.** The
  [DEVELOPMENT.md of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/DEVELOPMENT.md),
  "Troubleshooting", gives the messages of the local cluster and their fixes.

## Next steps

- The `DEVELOPMENT.md` of the application, "Previews of pull requests": try a pull request on an
  installation of EHOS.
- The `DEVELOPMENT.md` of the application, "Deploying": move a version to production.
