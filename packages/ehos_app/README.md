# ehos_app

The template for applications that run on [EHOS](https://github.com/EmpoweredHouse/eh-os),
EmpoweredHouse's platform for a company's own applications. It is an
[Igniter](https://hexdocs.pm/igniter/readme.html) installer, `mix ehos_app.install`, that turns a
Phoenix project into an application EHOS can deploy and govern: the contract engine wired in,
people signed in through EHOS, `ehos.yaml` saying what the application needs, the health
endpoints EHOS probes, a release image, CI, and the docs and skills a coding agent works by.

The application keeps `ehos_app` as a dependency, in `:dev` only, for two things: running the
installer again to take a later version, and `mix ehos_app.review`, the gate that checks each
change was reviewed before its pull request is opened (`EhosApp.Review`).

What the template writes about EHOS follows EHOS's
[specification](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/ARCHITECTURE.md); what EHOS
has not decided yet is listed below, under "What is decided, and what is not yet".

`ehos_app` is part of EHOS. `ehosctl` creates an application with it. The application describes
its business with `ehos_contract`, and runs on EHOS.
The [README of ehos-tools](https://github.com/EmpoweredHouse/ehos-tools), in "Where ehos-tools
fits in EHOS", tells what each repository does.

## What a generated application gets

`ehosctl init shop` creates `shop/`, a Phoenix 1.8 application with PostgreSQL, plus:

```text
shop/
├── ehos.yaml                         what the application needs from EHOS, as ehos.yaml/v7
├── lib/shop/domain.ex                the domain: its words, contexts and actors, named as EHOS names the application
├── lib/shop/contracts/               a contract per business process, beside the rules for writing one
├── ehos_contract.lock               the fields of every event and publication, so a change that breaks old rows or subscribers fails the gate
├── lib/shop/application.ex           Repo → Oban → EhosContract → EhosContract.Auth → Health → SignIn → Endpoint
├── lib/shop_web/health.ex            /health/live and /health/ready, on port 4001, which EHOS probes
├── lib/shop_web/…                    sign-in through EHOS, and the routes to the contracts behind a credential check
├── config/runtime.exs                the variables EHOS gives the application at start, and nothing else
├── compose.yaml                      PostgreSQL 18 for development and the tests, which mix setup starts
├── assets/                           Phoenix's assets, styled by the ehos_design dependency
├── README.md, DEVELOPMENT.md         the quick start and everyday commands; the cycle, contract first, and deploying
├── VISION.md, ARCHITECTURE.md, TESTING.md   what it is for, how it is built, how it is tested
├── AGENTS.md, CLAUDE.md              the rules for coding agents, with nested ones for the contracts and the web layer
├── .claude/settings.json             enables the ehos-core and ehos-app plugins: /ehos-core:plan, /ehos-app:ship, …
├── .github/workflows/ci.yml          ehosctl verify, then the image by digest beside the manifest
├── Dockerfile, rel/                  a release image, built with no build secret
├── test/harness_test.exs             keeps the docs honest: links, line budgets, no ADRs
├── .tool-versions                    the Erlang and Elixir everything was built with
└── LICENSE                           Apache-2.0, the application's to change
```

### Ports and the database

A generated application listens on ports 4000 (the endpoint) and 4001 (health), set in
`config/config.exs` to match `ehos.yaml`. A new project uses in development the database
`<name>_dev` at `postgres:postgres@localhost:5435`, a PostgreSQL that `compose.yaml` runs in
Docker and `mix setup` starts. If `PGPORT` is set, Compose and `config/dev.exs` and
`config/test.exs` use its port instead. A project from an earlier version keeps the database its
configuration names. Nothing checks that the endpoint's ports are free: a port in use stops
`mix phx.server`. To run two applications side by side, give the second other ports in its
`config/dev.exs` alone, and another `PGPORT`; the ports in `ehos.yaml` and `config/config.exs`
are what EHOS runs it on.

## On a new project

`ehosctl init shop` is how an application is normally made
([`ehosctl`](https://github.com/EmpoweredHouse/ehos-tools/blob/main/packages/ehosctl/README.md)).
It runs, under the Erlang and Elixir its release pins (`Ehosctl.Template`):

```text
mix archive.install hex phx_new <pin>; mix archive.install hex igniter_new <pin>
mix igniter.new shop --with phx.new --with-args="--database postgres"
  then, in shop/: Igniter.Util.Install.install([{:ehos_app, "== X.Y.Z", github: …,
                  sparse: "packages/ehos_app", ref: <commit>}], …)
    └─ mix ehos_app.install, with Oban's installer composed
```

The installer comes from this repository's `packages/ehos_app`, at the commit the tag
`ehos_app-vX.Y.Z` of the `ehosctl` release names. Igniter's `ehos_app@github:…` spec cannot name a
subdirectory, so `init` installs it through `Igniter.Util.Install.install/2`, which takes a
dependency as Mix writes it, `sparse:` included, and runs the installers it declares, as
`mix igniter.install` would. On the fresh project the installer makes every change that
[What the installer changes](docs/installer.md) lists; a second run changes nothing.

## On an existing project, and running it again

A project takes a later `ehos_app` by moving its dependency to that release and running the
installer again
([T-02](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0002-a-project-takes-a-later-ehos-app-by-running-the-installer-again.md));
`mix igniter.upgrade ehos_app` runs no step of the template's. The same run works on a Phoenix
project the template did not make. Either way, the installer:

- adds what the project does not have yet, brings up to date what it still has as an earlier
  version wrote it, byte for byte, such as its CI workflow, and removes what this version no
  longer writes while it is still as written, such as the skills 0.3.0 to 0.8.1 copied;
- rewrites only its own sections in the docs it shares with the developer, between markers
  (below), and leaves the rest of each file alone;
- leaves what the developer wrote or changed as it is, and says in a notice or a warning what this
  version would add or what to do by hand;
- writes nothing, and says why, when the project has no Ecto repo, which the contract engine keeps
  its event log in, and when the developer declines to move `ehos_contract` and
  `ehos_contract_auth` from `main`, or from a commit an earlier version pinned, to the release
  this version is written for.

To take a later version, point the `ehos_app` dependency in `mix.exs` at the commit that version's
tag names, in place of the `tag:` or `ref:` it has, with that version as its requirement
(`"== X.Y.Z"`; Mix checks it when the project compiles, so a commit of another release fails
there, not at `deps.get`), then run the installer. The commit is the full 40 characters, never the
tag's name, since a tag can be moved:

```sh
git ls-remote https://github.com/EmpoweredHouse/ehos-tools \
  'refs/tags/ehos_app-vX.Y.Z' 'refs/tags/ehos_app-vX.Y.Z^{}'
# an annotated tag prints two lines: the commit is the one ending in ^{}; a lightweight tag
# prints one, which is the commit. In mix.exs, set :ehos_app's `ref:` to it and its
# requirement to "== X.Y.Z", then:
mix deps.get
git diff mix.lock          # ehos_app's line names that commit, and nothing else moved
mix ehos_app.install
mix deps.get
git diff mix.lock          # ehos_contract's two lines, if the installer moved them to its release
```

The [changelog](https://github.com/EmpoweredHouse/ehos-tools/blob/main/packages/ehos_app/CHANGELOG.md)
says, release by release, what reaches a project this way.

The installer pins `ehos_contract` and `ehos_contract_auth` to ehos_contract's release, by the
commit its tag names ([T-11](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0011-a-generated-project-pins-eh-os-contract-s-release-by-the-commit-its-tag-names.md)),
and moves a project from ehos_contract's `main`, which 0.5.0 to 0.6.1 followed, or from a commit
an earlier version pinned, asking first unless `--yes`. A project on any other commit or source
chose it, and keeps it, with a warning. Mix keeps a locked commit only while the lock's options
match `mix.exs`, so the next `mix deps.get` takes the release's commit: read the diff of
`mix.lock` before committing it. A later ehos_contract reaches a project with a release of
`ehos_app` that pins it; the two packages move together, since the verifier names the engine by
git without a ref.

## What the installer does

The installer makes about 50 changes to the project. [What the installer
changes](docs/installer.md) lists each change, the file that it changes, and why. In short:

- It adds `ehos_contract`, `ehos_contract_auth`, `ehos_design`, `ehos_bus` and Oban, and
  configures them.
- It signs people in through EHOS, and serves the health checks that EHOS probes.
- It writes `ehos.yaml`, the release, the Dockerfile and the CI workflow.
- It writes the docs, the rules for coding agents, and the tests that keep them correct.
- With `--example`, it also writes an example domain, a contract and pages.

A second run changes nothing, and a test pins that, including that it schedules no generator. Files the
installer creates are never overwritten. Nine files hold a section of the installer's between two
markers, `<!-- ehos_app:<name> -->` and `<!-- /ehos_app:<name> -->`: `AGENTS.md`, `README.md`,
`VISION.md`, `DEVELOPMENT.md`, `ARCHITECTURE.md`, `TESTING.md`, `docs/elixir.md`, and the
`AGENTS.md` in `lib/<app>/contracts/` and in `lib/<app>_web/`. A later version of
the installer replaces what is between the markers and leaves the rest of the file alone, so what EHOS
requires reaches an application through an upgrade. A file of the project's own gets the section on
top. If the end marker has been removed, the section is left as it is. A root `AGENTS.md` that holds
the section and nothing else gets the rest of the seed below it, as a new project does.

A project generated by 0.2 has the EHOS section on top of Phoenix's rules in `AGENTS.md`. Its section
is replaced, and its Phoenix rules are left where they are, since that part of the file may be the
developer's by now: the installer says how to move them to `docs/phoenix.md`, which
`test/harness_test.exs` asks for by holding `AGENTS.md` to 200 lines.

When the full Erlang version of the running installation cannot be read, `.tool-versions` is not
written and the installer says so, rather than pinning the major version alone, which asdf refuses.

## What EHOS gives the application

The generated `config/runtime.exs` reads these in production, and nothing else about EHOS
([eh-os D-56](https://github.com/empoweredhouse/eh-os/blob/main/docs/adr/0056-what-a-workload-is-given-at-start.md)):

- `EHOS_ISSUER`, `EHOS_AUDIENCE`, read as `config :ehos_contract_auth, issuer:, audience:`: who issues the
  credentials the application accepts, and for which `<application>/<environment>`.
- `EHOS_CA_FILE`: The authority that certifies EHOS's address, when it is the installation's own.
- `DATABASE_URL`: The runtime role's connection, as Phoenix reads it. In the migrations, run before
  the application starts, the schema owner's.
- `DATABASE_SCHEMA`: The connection's `search_path`, and Oban's prefix.
- `DATABASE_CA_CERT_FILE`: The authority the connection verifies the database's certificate and name
  against.
- `DATABASE_CHANNEL_BINDING`: The Repo's `channel_binding:`: whether the password login is bound to
  the TLS connection (SCRAM-SHA-256-PLUS). `require`, `prefer` or `disable`; `require` when it is
  not set or is empty, and any other value stops the start. EHOS gives `require`, or the value its
  administrator chose for a database outside the installation. Binding needs TLS, so a connection
  without TLS (in the generated configuration, one without `DATABASE_CA_CERT_FILE`) needs `prefer`
  or `disable`. Only the Repo the installer configures reads it: another repo, or a Postgrex
  connection of the application's own, passes `channel_binding: database_channel_binding` itself. A
  project an earlier version made gets it on the installer's next run, with Postgrex `>= 0.23.1`.
- `PHX_HOST`, `PHX_SERVER`, `SECRET_KEY_BASE`: As Phoenix reads them.
- `EHOS_SIGN_IN_APPLICATIONS`: Whether the application signs people in, and `sign_in:
  [applications:]`: the other applications the pages call as the person, by name, as JSON. EHOS
  gives it only when `ehos.yaml` declares `sign_in`; without it the application signs nobody in, and
  the three below are not read for it.
- `EHOS_CLIENT_ID`, read as `config :ehos_contract_auth, sign_in: [client_id:]`: the client EHOS made for
  this workload, given when `ehos.yaml` declares `sign_in`, and also when it reads the people
  ([eh-os
  D-81](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0081-an-application-reads-the-people-directory-as-itself-when-a-people-manager-agrees.md))
  or sends mail ([eh-os
  D-140](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0140-an-application-sends-mail-through-ehos-as-itself-to-the-company-s-people-or-to-any-address-as-far-as-an-agreement-for-its-environment-allows.md)),
  which does not make it sign people in. Required with `EHOS_SIGN_IN_APPLICATIONS`: the release does
  not start without it.
- `EHOS_CLIENT_KEY_FILE`, read as `sign_in: [client_key_file:]`: the client's key. Required with
  `EHOS_SIGN_IN_APPLICATIONS`: the release does not start without it.
- `EHOS_SIGN_IN_ABSOLUTE`, read as `sign_in: [absolute_limit:]`: how long a session lasts from the person's
  sign-in at EHOS, in seconds, the installation's ([eh-os
  D-113](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0113-how-long-a-sign-in-lasts-is-set-when-ehos-is-installed-and-every-application-is-told.md));
  twelve hours when absent. A project an earlier version made is told to add it.

`EHOS_EGRESS_PROXY`, with `HTTPS_PROXY` and `NO_PROXY`, is given only to an application whose
`ehos.yaml` names a host outside the installation, and is read at each call, not in
`config/runtime.exs`: the client that calls such a host attaches `EhosContract.Auth.Egress`, a Req
plugin from `ehos_contract_auth` that sends the call through the application's proxy and leaves a
host in `NO_PROXY` direct ([eh-os D-135](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0135-an-application-reaches-a-host-outside-the-installation-only-by-naming-it-in-ehos-yaml-through-a-proxy-of-its-own-that-checks-the-name-in-the-tls-handshake.md)). Req reads none of them by itself, and the proxy is
the only way out.

The application's name in EHOS is its contract domain's, which `--example` names as the OTP
application with any underscore written as a dash: EHOS makes the name a DNS label, which allows
no underscore, and an OTP application's name allows no dash. So `my_shop` is `my-shop` in EHOS,
and the library names the first event its example publishes `my-shop.entry_recorded.v1`.

## The application's CI

The generated `.github/workflows/ci.yml` needs no secret
([The generated project's CI](https://github.com/EmpoweredHouse/ehos-tools#the-generated-projects-ci)).
It checks the project with `ehosctl verify`, which mise installs from ehos-tools' releases with the
job's own token, and runs only once its SHA-256 is the one the workflow pins.

On `main`, the workflow builds the image for amd64 and arm64, pushes it to `ghcr.io` by digest, and
publishes it beside the bundle `ehosctl verify` wrote (the manifest and the graph documents, with
`bundle.json`) as the artifact `ehos-deployment`. Once the repository names its EHOS installation,
it also registers the two there as a build, with the commit it came from (`ehosctl builds
register`, eh-os D-146). Once both repositories are public, the token step and the secrets go.

Where the repository names its installation, a pull request of the repository, not a bot's, is
published and registered the same way. CI deploys no build: a person deploys the one they want to
try, from EHOS's console or with `ehosctl deploy --build`. The `publish` job registers with no
stored secret: `ehosctl` exchanges the job's GitHub Actions token at the installation the repository
variable `EHOSCTL_URL` names (`EHOSCTL_CA_PEM` for one with its own CA), for a credential that
reaches the application alone
([T-18](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0018-in-a-github-actions-job-ehosctl-talks-to-the-installation-ehosctl-url-names-and-exchanges-the-job-s-token-for-each-credential-keeping-nothing.md),
eh-os D-110). EHOS must trust the repository (`ehosctl trusts add`), on `refs/pull/*/merge` for pull
requests, and on `refs/heads/main` too for `main`'s builds once a ruleset protects `main`; each
developer needs `ehos.application.deploy` on the application, and their GitHub account linked to
them (`ehosctl github link`, which signs them in with GitHub). Without the
variables, `publish` passes and says how to set them.

A repository that sets the variable `EHOS_PREVIEWS` to `true` also gets a preview of each of its own
pull requests, not a fork's or a bot's (eh-os D-156): the `preview` job deploys its build to an
ephemeral environment of its own, `<application>-pr-<number>`, with a credential that reaches only
that environment from EHOS 0.11.0 (eh-os D-121). Each push extends it by eight hours, and a comment
on the pull request links to it. `preview-remove` removes it when a person whom EHOS lets remove it
closes the pull request without a merge. A merge leaves it to expire unless a person removes it
([eh-os#672](https://github.com/EmpoweredHouse/eh-os/issues/672)). After a person's close or a
merge, `preview-remove` rewrites the comment to say whether the preview was removed. A bot's close
runs nothing: the preview expires by itself, and the comment stays as it was. When the application
or the installation has as many ephemeral environments as EHOS allows, the job passes with a warning
and the comment says so. Each developer then also needs `ehos.application.register`, since each
preview's first deployment registers the application there. The generated `DEVELOPMENT.md` has the
commands.

## Use the skills in Codex

A generated application uses three plugins in Claude Code and in Codex: `ehos-core`, `ehos-app`
and `ehos-contract`. The installer copies no skills into the application. It keeps
`.claude/settings.json` for Claude Code, and writes `.codex/config.toml` for Codex. That file pins
each marketplace to a Git commit, and enables the plugins.

To set up Codex for an application:

1. Install Codex CLI 0.169.0 or later.
2. Trust the application in Codex.
3. Run `mix ehos_app.codex.setup` from the root of the application.
4. Restart Codex.

The setup refreshes the marketplaces, installs the plugins through Codex, and checks their
versions and source commits. The skills keep their names, such as `ehos-core:plan`,
`ehos-app:elixir` and `ehos-contract:change-contract`. Load a skill with the native loader of
Codex. If it cannot load a skill, read the installed file and its references from the path that
Codex gives. The guidance that the installer writes applies this to nested skills and to reviewers
too. It still asks for each review, and leaves to a person the skills that only a person starts.

The review gate has two commands for Codex. The hook of Claude Code does not run in Codex:

```sh
MIX_ENV=dev mix ehos_app.review record --harness codex   # after the review and the commit
MIX_ENV=dev mix ehos_app.review check --harness codex    # before you open the pull request
```

Both commands check the installed versions, that the plugins are enabled, their source
repositories, and that the marketplace checkouts are clean at the pinned commits. They refuse when
Codex is missing or when they cannot verify its answers. They never read the cache of Claude Code.
`check` also needs a clean tree and a review mark for the current commit. It checks the version
that Codex reports. It does not check a signature of cache files that a person changed.

When the installer runs on an existing application:

- It moves the earlier plugin of the application to the marketplace `ehos-app`. It keeps disabled
  plugins and other settings. If a source or a destination conflicts, it prints the settings to
  merge.
- It removes each skill file that an earlier version copied into the application, if the file
  is unchanged. It keeps a changed file and a file reached through a link, and lists them in a
  notice. Delete them to use the skill of the plugin, or keep them as skills of the project.

After a pin changes, keep your other settings, run the setup again, and restart the session. The
plugin cache of Codex is shared by all projects, so a change to another pin can need the setup
again.

## Using it without `ehosctl`

In a Phoenix project with Igniter, for instance one from
`mix igniter.new shop --with phx.new --with-args="--database postgres"`, install it the way
`ehosctl init` does, with the function behind `mix igniter.install`, which runs Oban's installer
too. The `ref:` is the commit the tag `ehos_app-vX.Y.Z` names, found as in "On an existing project,
and running it again"; `ehosctl --version` prints the version and commit its release installs:

```sh
mix run --no-start -e '{:ok, _} = Application.ensure_all_started(:rewrite); Igniter.Util.Install.install([{:ehos_app, "== X.Y.Z", github: "EmpoweredHouse/ehos-tools", sparse: "packages/ehos_app", ref: "<commit>"}], ["--example", "--yes"])'
```

`mix ehos_app.install` run directly works too, but it does not run Oban's installer.

- `--example`: Also generate the example domain, contract, route and test, the page that records an
  entry, and the page that shows the design system.
- `--yes`: Move `ehos_contract` and `ehos_contract_auth` to the release without asking, and accept
  Igniter's own questions.
- `--license-holder NAME`: The person or company that holds the copyright of a project with no
  `ehos.yaml` and no `LICENSE`. The `LICENSE` that the installer writes names it. Without it, `LICENSE` has the placeholder `[name of copyright owner]`.

## What is decided, and what is not yet

What the template says about EHOS follows EHOS's decisions:
[D-51](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0051-ehos-yaml-is-defined-by-ehos.md)
for `ehos.yaml`,
[D-55](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0055-operator-realises-environments-and-deployments.md)
for how a workload runs, and D-56 for what it is given. The contract engine's wiring follows its
[README](https://github.com/EmpoweredHouse/ehos_contract/blob/main/packages/ehos_contract/README.md),
and the release follows Phoenix. What is still open is in
[docs/spike.md](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/spike.md):

- a new project is written in `ehos.yaml/v7`, which only EHOS 0.21.0 and later deploy, since only
  they accept `ehos.manifest/v8`. A project whose contracts publish an event, or subscribe to one
  that a policy handles, as the example does, writes `ehos.manifest/v10`, which only EHOS 0.33.0
  and later deploy. One in v3 to v6 is moved to v7, a v3 with the seed beside
  `migrate:`, at every run, so one moved back is moved again; while `ehos_contract_auth` is on a
  source of the project's own, which may not read v7, a v3 moves to v4 and a v4 to v6 stays. One
  in v1 or v2 stays in the version it is in, since the file is the developer's.
  v4 adds `needs.database.seed` and `needs.secrets`, v5 `needs.egress`, v6 `needs.mail`, and v7
  `needs.compute`, the CPU and memory the workload asks for (eh-os D-143). A version EHOS adds
  later reaches a project with the ehos_contract release that carries its schema, and the
  `ehos_app` that pins it;
- `ehos_contract` reaches a project only through a release of `ehos_app` that pins it
  ([T-11](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0011-a-generated-project-pins-eh-os-contract-s-release-by-the-commit-its-tag-names.md)):
  a fix in ehos_contract waits for both releases;
- the harness links EHOS's own docs on `main`, since an application pins no version of EHOS.

The skills, now in the [`ehos-app`](https://github.com/EmpoweredHouse/ehos-tools/tree/main/plugins/ehos-app/skills)
plugin, and the CodeRabbit configuration came from an earlier EmpoweredHouse application, then
were adapted to an EHOS application. `elixir-anti-patterns-review` keeps its Apache-2.0 license
and the notices of the Elixir Team.

## Working on it

The package is a Mix project of its own, under the Erlang and Elixir of the repository's root
`.tool-versions`:

- `Mix.Tasks.EhosApp.Install`: The installer. The files it writes are EEx templates in
  [`priv/templates/ehos_app.install/`](https://github.com/EmpoweredHouse/ehos-tools/tree/main/packages/ehos_app/priv/templates/ehos_app.install).
- `Mix.Tasks.EhosApp.Dockerfile`: Removes the build secret that an earlier version gave the
  Dockerfile, and fetches Tailwind with curl. The installer runs it after `phx.gen.release`.
- `Mix.Tasks.EhosApp.UnlinkSkills`: Removes the links to the skills 0.3.0 to 0.8.1 copied, which
  Igniter cannot remove.
- `EhosApp.Review`, `Mix.Tasks.EhosApp.Review`: The review gate every application has, and
  ehos-tools' own runs (ehos-tools T-17); `EhosApp.Env` is the environment it reads a pull request's
  description from, a behaviour a test replaces.
- `EhosApp`, `EhosApp.Toolchain`: What a release produces and requires, for its `release.json`; the
  Erlang and Elixir `.tool-versions` records.

The code the templates write into an application follows the application's rules, the `ehos-app`
plugin's [`elixir` skill](https://github.com/EmpoweredHouse/ehos-tools/blob/main/plugins/ehos-app/skills/elixir/SKILL.md);
the package's own follows [CONTRIBUTING.md](https://github.com/EmpoweredHouse/ehos-tools/blob/main/CONTRIBUTING.md).
Two rules hold the installer: a second run changes nothing, and a change to what an existing
project should have works on one an earlier version made, with a test that starts from such a
project. Igniter is an optional dependency, the convention for installers: the installer
compiles only where Igniter is present, and an application depending on `ehos_app` at runtime
does not inherit it.

### Trying a change

A change to the installer alone needs a new project and nothing else. The steps below are close
to what `ehosctl init` runs. The versions that they name are in
`packages/ehosctl/lib/ehosctl/template.ex` of the checkout that you try. Run all the steps in one
shell, under the Erlang and Elixir of that checkout's `.tool-versions`.

1. Install the generators at the versions in `@phx_new` and `@igniter_new`. The first command
   gives the shell an empty archives directory, as `init` does, so your own archives stay as they
   are:

   ```sh
   export MIX_ARCHIVES="$(mktemp -d)"
   mix local.hex --force
   mix archive.install hex phx_new <@phx_new> --force
   mix archive.install hex igniter_new <@igniter_new> --force
   ```

2. Generate the project without `ehos_app`:

   ```sh
   cd "$(mktemp -d)"
   mix igniter.new demo --with phx.new --yes --no-installer-version-check
   cd demo
   ```

3. In `mix.exs`, replace the requirement `"~> 0.6"` of `:igniter` with the requirement in
   `@igniter`. Then move the lock to it:

   ```sh
   mix deps.update igniter
   ```

   `igniter.new` gives the project the newest Igniter. `ehos_app` requires an Igniter below 0.9.
   If you skip this step, `mix deps.get` cannot resolve `ehos_app`.

4. Install `ehos_app` and try the result:

   ```sh
   mix igniter.install ehos_app@path:<absolute path to packages/ehos_app> --example --yes
   mix setup && mix precommit
   ```

The path is written into the new project's `mix.exs`, so such a project is for trying the
template, not for keeping. To try it as `ehosctl init` runs it, from a binary built from this
repository, set `EHOSCTL_TEMPLATE_SOURCE=path:<absolute path to packages/ehos_app>`
(`ref:<git ref>` takes another commit of ehos-tools instead); the repository's
[AGENTS.md](https://github.com/EmpoweredHouse/ehos-tools/blob/main/AGENTS.md), "Trying a change end
to end", has the commands, and CI runs the same path on four platforms for a tag or when started
by hand.

### Testing it

```sh
mix check
```

The dependency audit (it needs the network), formatting, compilation with warnings as errors,
Credo, the tests with warnings as errors, Dialyzer, and this reference, built with ExDoc with
warnings as errors (CONTRIBUTING.md, "The gate"). `mix docs` builds the reference into `doc/`.

The tests run the installer on `Igniter.Test.phx_test_project/1`, a Phoenix project held in
memory, and assert the files it creates and the patches it makes, on the lines each test is
about. A project an earlier version made starts from the files that version wrote, kept in
[`test/fixtures/`](https://github.com/EmpoweredHouse/ehos-tools/tree/main/packages/ehos_app/test/fixtures).
The generated `ehos.yaml` is checked against EHOS's schema, as ehos_contract's release carries
it, with [JSV](https://hexdocs.pm/jsv), and its ports against the generated configuration. The
tests that hold the pinned commits to ehos_contract's tags need the network and read access to
ehos_contract, so `mix check` leaves them out and CI runs them with a token:
`mix test --only ehos_contract` runs them locally.

Run the tests from a checkout whose path has no directory starting with a dot: Igniter's globs
skip such a component, and most tests then fail (`AGENTS.md`, "Traps already found").

### Releasing it

A change a user of the template can see, what the installer writes included, gets a changelog
fragment of `ehos_app` (`changie new --projects ehos_app`), in the pull request that makes it. The
release writes it into
[CHANGELOG.md](https://github.com/EmpoweredHouse/ehos-tools/blob/main/packages/ehos_app/CHANGELOG.md). It reaches
projects with the next release, tagged `ehos_app-vX.Y.Z`, which `ehosctl` then pins
(CONTRIBUTING.md, "Releasing `ehos_app`").

## License

Apache License 2.0, as the repository's
[LICENSE](https://github.com/EmpoweredHouse/ehos-tools/blob/main/LICENSE) says.
