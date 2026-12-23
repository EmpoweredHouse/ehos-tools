# Deploy your first application from the console

This page takes an application from its repository on GitHub to production, in the console of EHOS.
It is for a developer or an administrator who does not want to use a terminal. The
[golden path](golden-path.md#8--deploy-a-candidate-and-promote-it) has the same parts, in the same
order, with `ehosctl`. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

The example is an application `shop`, in the repository `EmpoweredHouse/shop`, on an installation
at `https://ehos.example.com`.

## Before you start

You need:

- **A repository with an application of EHOS.** Its run of CI on `main` passes, and has the artifact
  `ehos-deployment`. The console cannot generate an application. Steps 1 to 4 of the
  [golden path](golden-path.md) make the repository.
- **An account on the installation.** Open `https://ehos.example.com` and sign in. If you have no
  account, a people manager invites you on the page **People**.
- **An environment `production` with a database, and an environment template.** The
  administrator of the platform makes them one time
  ([step 7 of the golden path](golden-path.md#7--the-environment-and-its-database)).
- **Administrator access to the repository on GitHub**, to protect `main` and to set a variable.

Each part names the role that it needs. If a button is not there, you do not hold the role.

| Role | What it does on this page |
| --- | --- |
| `ehos.administrator` | Registers a new application. Gives each of the other roles. |
| `ehos.application_administrator` | Connects the repository, sets the secrets, deploys, and asks for a promotion. |
| `ehos.process_owner` | Approves a promotion. |

## Register the application

EHOS must know the application before you can connect its repository or deploy it.

1. On GitHub, open the newest run of CI on `main`. Under **Artifacts**, download `ehos-deployment`,
   and unpack it.
2. In the console, open **Applications**, and select **Register an application**.
3. Choose the file `ehos.bundle/ehos.manifest.json` from the artifact.
4. Select **Upload manifest**.

It works when `shop` is in the list. No version of it runs yet.

A new application needs `ehos.application.register` on the whole platform. If you do not hold it,
send the file to the administrator. Then ask them to give you
`ehos.application_administrator` on `shop` ("Give a person a role", below).

## Connect the repository

After this part, CI registers each build with EHOS, and the console lists it. CI deploys nothing,
unless you also turn on
[previews of pull requests](../packages/ehosctl/docs/commands/github-actions.md#deploy-from-a-job).

### Protect `main` on GitHub

In the settings of the repository, open **Rules**, **Rulesets**, and add a ruleset for `main`:

- Require a pull request before a merge.
- Block force pushes.
- Leave the bypass list empty.

A run on `main` reaches each ephemeral environment of the application. The ruleset lets only a
merged pull request change `main`.

### Trust the repository in EHOS

1. In the console, open `shop`, then the tab **Settings**.
2. In the card **Trusted repositories**, select **Trust a repository**.
3. In **Repository, as owner/name**, write `EmpoweredHouse/shop`.
4. Fill in **Owner ID** and **Repository ID**. The form shows the command of GitHub's `gh` that
   gives them. If you do not use a terminal, ask a developer of the repository to run it.
5. In **Accepted refs, one per line**, write these 2 lines:

   ```text
   refs/pull/*/merge
   refs/heads/main
   ```

6. Leave **Accept protected refs only** clear. GitHub protects no ref of a pull request, so EHOS
   would refuse each run of a pull request.
7. Read the warnings. The ruleset on `main` answers the one about branches. For the other, keep the
   setting that it names off on GitHub.
8. Select **Trust repository**.

It works when the repository is in the card, with both refs.

### Link your GitHub account

EHOS accepts a run only from a GitHub account that is linked to a person who can deploy the
application. Each developer links their own account, one time.

1. Select your name at the bottom of the menu, and open **Profile**.
2. Beside **GitHub**, select **Your GitHub accounts**. Then select **Link a GitHub account**.
3. On GitHub, sign in as the account to link, and authorize the app.

It works when the account is in the list **Yours**.

### Name the installation in the repository

1. On GitHub, open the settings of the repository, then **Secrets and variables**, **Actions**,
   **Variables**.
2. Add the repository variable `EHOSCTL_URL`, with the value `https://ehos.example.com`.
3. If the installation has a CA of its own, add `EHOSCTL_CA_PEM`, with the text of its CA
   certificate.

Merge a pull request to `main`, and wait for its run. It works when the build is in the card
**Versions**, on the tab **Promotions** of `shop`.

## Set the secrets

Do this part only if `needs.secrets` in the `ehos.yaml` of the application names a secret. EHOS
refuses to deploy the application while one of them has no value.

An ephemeral environment gets its values from its environment template:

1. Open `shop`, then the tab **Previews**.
2. In the card **Secrets**, select **Set a secret**.
3. Choose the **Environment template**. Fill in **Secret name** and **Value**.
4. Select **Set secret**.

Production gets only its own values. Set them before the first promotion:

1. Open the tab **Secrets**, and select `production`.
2. Select **Set a secret**, and fill in **Name** and **Value**.
3. Select **Set secret**.

It works when each secret is in its list. Nobody can read a value back, so keep the original in your
password manager.

## Deploy a candidate

A version reaches production only after it runs in an ephemeral environment. The deployment there
is a candidate.

1. Open `shop`, then the tab **Promotions**.
2. If the card at the top shows the build that you want, select **Deploy it**. For another build, find
   it under **Versions**, open **Actions**, and select **Deploy build**.
3. In **Environment**, choose **A new ephemeral environment**. Give it a short name, such as
   `shop-try`, and choose the **Environment template**.
4. Select **Create environment and preview**. EHOS makes the environment, and deploys nothing yet.
5. Read what the deployment changes. If EHOS would refuse it, the page gives each reason, and shows
   no button to deploy.
6. Select **Deploy shop**.

It works when **Versions** shows "Candidate in `shop-try`" beside the build, with the address of the
application. The first start can take some minutes.

To use the application at its address, you need one of its roles in `shop-try` ("Give a person a
role", below).

The environment expires, and EHOS then removes it with its data. **Home** shows an environment that
ends soon under **For you**, where you can extend it.

If the repository is not connected yet, select **Deploy an image by hand** under **Versions**. Choose
an environment, and give the image by its digest and the manifest. Both are in the artifact
`ehos-deployment`.

## Promote it to production

### Ask for the promotion

1. Try the application at the address of the candidate.
2. On the tab **Promotions**, select **Ask to promote it to production** in the card at the top. For
   another version, open **Actions**, and select **Promote shop-try to production**.

Nothing changes in production yet. Keep the candidate until the approval: if its environment expires,
EHOS withdraws the promotion.

### Approve the promotion

The process owner does this part. If four eyes is on, the process owner is not the person who
deployed the candidate or asked for the promotion.

1. On **Home**, under **For you**, open the promotion. It is also on the tab **Promotions** of `shop`.
2. Try the candidate at the address beside **Try it**, and read what the promotion changes.
3. Select **Approve promotion**. To refuse it, select **Refuse promotion…** and give the reason.

It works when the tab **Promotions** shows the version beside `production`. Production has the image
and the manifest of the candidate, with its own data and its own secrets.

The first promotion puts the roles of `shop` in force in production. Its approver also needs
`ehos.registrar` there, or another role that can register the application. If the approver cannot
approve, the page of the promotion says why.

## Give a person a role

1. Open `shop`, then the tab **Access**, and select **Role bindings**.
2. Select **Give a role**.
3. Choose the person in **Principal**, and the place in **Where**.
4. Choose the roles, and select the button **Bind 1 role**. With more roles, the button gives their
   number.

The place decides which roles the form offers:

- **A role of EHOS**, such as `ehos.application_administrator`: choose the application `shop`.
- **A role of the application**, such as `shop.clerk`: choose one environment of `shop`. The form
  offers such a role only after a version with it runs there.

Nobody can use the application before they have one of its roles, the administrator included.

## Hand the application over to another developer

The other developer can start when `shop` is registered, also before its first deployment.

1. A people manager opens **People**, and selects **Invite a person**. If the installation sends no
   email, the page shows a link that expires after 15 minutes. Send the link to that person only: it
   signs in the person who opens it.
2. The administrator gives them `ehos.application_administrator` on `shop`. They can then deploy it,
   set its secrets, read its logs and give its roles. They cannot approve a promotion.
3. If they also approve promotions, the administrator gives them `ehos.process_owner` on `shop`.
4. An owner of the repository gives them write access on GitHub.
5. They link their own GitHub account ("Link your GitHub account", above). Nobody can do this for
   them.

It works when the run of their next pull request passes the step "Register the build", and its build
is under **Versions**.

## What can go wrong

### No versions show on the tab Promotions

- **The run on `main` passed:** open its summary on GitHub. It says why EHOS registered no build. Most
  often, the GitHub account that started the run is not linked, or the trust does not accept
  `refs/heads/main`.
- **The run of a pull request failed at "Register the build":** most often, the GitHub account
  that started it is not linked. Its owner links it, then runs the failed job again.

### A role is not in the form

A role of the application shows only for an environment where a version with that role is in force.
Deploy or promote the application there first.

### The application does not start

Open the tab **Logs** of `shop`, and read what the application wrote. After you correct it, deploy
the new build to the same environment.

## Next steps

- [The golden path](golden-path.md): the same work with `ehosctl`, from an empty machine.
- [Deploying from GitHub Actions](../packages/ehosctl/docs/commands/github-actions.md): what a trust
  accepts, and previews of pull requests.
- The `DEVELOPMENT.md` of the application: how to change it, and deploy the change.
