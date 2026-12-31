# What the installer changes

This page lists each change that `mix ehos_app.install` makes to a project, the files that it
changes, and why. It is for a developer who wants to know what an EHOS application holds, or who
upgrades one. The [glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
and the [glossary of `ehos_contract`](https://github.com/EmpoweredHouse/ehos_contract/blob/main/packages/ehos_contract/docs/glossary.md)
define the words of this page. [The README of `ehos_app`](../README.md#what-the-installer-does)
says how the installer treats a file that the developer changed.

In this page, a *new project* is one with no `ehos.yaml` whose home page is still the welcome
page of Phoenix, byte for byte. Each other project is *a project made before*. `<app>` is the
name of the OTP application, and `<App>` its module.

## Dependencies

- **The contract engine and the verifier.** The installer adds `ehos_contract` and
  `ehos_contract_auth` to `mix.exs`, from git, at the commit that the tag of their release names.
  The engine checks the contracts and runs them. The verifier checks the credentials that EHOS
  issues. See [Where the dependencies come from](#where-the-dependencies-come-from).
- **The design system.** The installer adds `ehos_design` to `mix.exs`, from ehos-tools, at the
  commit of its release. It is the default look of the application. If the developer declined the
  design system, or `ehos_design` comes from another source, the installer does not change it. See
  [Where the dependencies come from](#where-the-dependencies-come-from).
- **The bus adapter.** The installer adds `ehos_bus` to `mix.exs`, from ehos-tools, at the commit
  of its release. The application publishes and takes integration events through it. If the
  project has `ehos_bus` already, the installer does not change it.
- **Oban.** The installer runs the installer of Oban. The engine runs asynchronous handlers as
  Oban jobs. The setup of Oban stays the setup of Oban, except for the changes in
  [The database](#the-database).
- **Postgrex.** The installer requires Postgrex 0.23.1 or later in `mix.exs`, and keeps the
  options of the project. An earlier Postgrex ignores channel binding.
- **JSON logs.** If the project has no log formatter of its own, the installer adds
  `logger_json`. EHOS collects the logs of each workload.
- **Traces.** If the project has no tracing of its own, the installer adds OpenTelemetry and its
  libraries for Bandit, Phoenix and Ecto. EHOS collects the traces of each workload.
- **`ehos_app` itself.** The installer keeps `ehos_app` to `:dev`, with `runtime: false`. The
  tests in CI and the image do not fetch it. The review workflow fetches it.

## Compile and check

- **The contract compiler.** The installer adds `ehos_contract` to the compilers in `mix.exs`,
  after the compiler of Elixir. The rules between a contract, its domain and its siblings record no
  compile dependency, so the engine checks them as a compiler.
- **The formatter.** The installer adds `ehos_contract` to `import_deps` in `.formatter.exs`, and
  keeps the other entries. `mix format` then leaves the words of a contract without parentheses,
  as the documentation of `ehos_contract` shows them. `mix format` keeps the parentheses that a
  contract already has, so after an upgrade the developer removes them by hand.
  If `import_deps` is not a literal list, a warning tells the developer to add the entry.
- **Boundary.** In a new project, the installer adds Boundary and its compiler first. See
  [Boundary](#boundary).
- **`mix precommit`.** The installer adds these steps to the alias in `mix.exs`:
  - `hex_audit`, first: a function in `mix.exs` that requires Hex 2.6.0 or later and runs
    `mix hex.audit`. An earlier Hex passes an audit when it cannot fetch the registry.
  - `test --warnings-as-errors`, in place of a plain `test`.
  - `ehos_contract.check`: the checks on the whole program that the compiler cannot make.
  - `ehos_contract.schema --check`, when the project has a contract or a lock. See
    [The schema lock](#the-schema-lock).
  - `credo`, last, in a new project with no `test/support/mocks.ex`.

## Configuration

- **The engine.** In `config/config.exs`, the installer names the application, its repo and
  `EhosContract.Auth` as the authorizer. The installer finds the repo in the project. If the
  project has several, the installer asks which one. If it has none, the installer stops and
  changes nothing.
- **The ports.** The web endpoint listens on port 4000, and the health checks on port 4001
  (`config/config.exs`). EHOS gives no port: it reads the ports that `ehos.yaml` declares. A test
  holds the two equal.
- **No `PORT`.** The installer removes the read of `PORT` from a `config` call in
  `config/runtime.exs`. For another read of `PORT`, it gives a warning.
- **HTTP/1.1 only.** The installer turns off HTTP/2 on the endpoint (`config/config.exs`). EHOS
  ends TLS at its ingress and talks HTTP/1.1 to the application. Bandit's HTTP/2 has a known
  advisory with no fix.
- **Development and tests.** In `config/dev.exs` and `config/test.exs`, the installer gives the
  verifier an issuer and an audience of the right form. In tests, the verifier pins its keys, the
  tests run the subscriptions themselves, and the health endpoint does not start.
- **What EHOS gives at start.** `config/runtime.exs` reads the variables in
  [What EHOS gives the application](../README.md#what-ehos-gives-the-application). See
  [`config/runtime.exs`](#configruntimeexs).
- **Logs.** If the project has no formatter of its own, `config/prod.exs` writes logs as JSON.
  Each line holds the request ID and the correlation ID, and no other metadata. In a structured
  message, such as a map or a keyword list, the values of the keys `password`, `secret`, `token`,
  `authorization` and `cookie` are redacted. A secret in a text message is not redacted, so do not
  log one.
- **Redaction of values in logs.** The installer writes `<App>.LogRedaction` and its test, and calls
  it first in `start/2`. It removes the arguments from the stack frames of a crash report, and of
  the error that a request ends in. A stack trace that code formats into its own message keeps them.
  The translator of the logger prints the state and the last message of a crashed process as their
  shape only (`config/config.exs`). The message of an exception, such as a `MatchError`, still shows
  its value.
- **A secure session cookie.** The installer encrypts the session cookie. In production, it makes
  the cookie `Secure` (`config/prod.exs` and the endpoint). The name of the cookie then starts with
  `__Host-`, so another application of the installation cannot set it. The installer needs a
  `@session_options` list in the endpoint and the pipeline `:browser` in the router. See
  [Sign-in through EHOS](#sign-in-through-ehos).

## The database

- **PostgreSQL for development.** In a new project with no Compose file, the installer writes
  `compose.yaml`. See [PostgreSQL for development](#postgresql-for-development).
- **The migrations of the engine and the verifier.** The installer generates them in
  `priv/repo/migrations/`, after the migration of Oban. The two installers run in the same second,
  so the installer chooses the timestamps.
- **Upgrade migrations.** If the migrations of the project take the tables of the engine to a
  version before 8, the installer adds a migration to version 8. It does the same for the
  verifier and its version 5.
- **The schema of Oban.** The installer gives the migration of Oban the schema of the application
  as its prefix. Oban names `public` unless it gets a prefix. EHOS gives the application a schema
  of its own, which it can use but not create.
- **The queue `:events`.** The installer adds `events: 10` to the queues of Oban in
  `config/config.exs`. See [The queue `:events`](#the-queue-events).

## Start

The installer adds these children to `lib/<app>/application.ex`, after the repo and Oban:

1. `<App>.InMemoryBus`, before the engine, because the inboxes of the engine subscribe at start.
2. `EhosContract`. At start, the engine records the deployed version of the contracts.
3. `EhosContract.Auth`. The key store loads the keys of EHOS from its table, then from EHOS.
4. `<App>Web.Health`, a plug of its own on port 4001, in `lib/<app>_web/health.ex`, with its test.
5. `<App>.SignIn`, then `EhosContract.Auth.Development`, which starts only where `config/dev.exs`
   turns it on.

The installer moves the endpoint to the end of the children. The key store, the health checks and
the sign-in start before the application serves a request. If the project has no tracing of its
own, `start/2` also sets up OpenTelemetry, before the children start.

- **The health checks.** `/health/live` and `/health/ready` are on port 4001, which EHOS probes
  and never exposes. The application is ready when it holds the keys of EHOS. Without them, it
  refuses every credential.

## Sign-in

- **Sign-in through EHOS.** People sign in to the pages of the application at EHOS. The
  application has no login of its own. See [Sign-in through EHOS](#sign-in-through-ehos).
- **Sign-in on the computer of a developer.** A developer signs in as an actor of the domain
  where no EHOS runs. See [Sign-in in development](#sign-in-in-development).

## Pages

- **The home page.** The installer replaces the welcome page of Phoenix with the home page of
  the application (`lib/<app>_web/controllers/page_html/home.html.heex`). It does this only while
  the page is still the page that `phx_new` 1.8.14 to 1.8.18 writes, byte for byte. A home page
  that the developer changed stays.
- **The test of the home page.** The installer replaces the test of Phoenix
  (`test/<app>_web/controllers/page_controller_test.exs`) while it is still the test of Phoenix.
- **The access page.** With the new home page, the installer writes `/access`. It writes both
  pages or neither. See [The access page](#the-access-page).
- **The title.** The installer removes ` · Phoenix Framework` from the title in `root.html.heex`.
- **The header.** The installer replaces the header of `Layouts.app/1`
  (`lib/<app>_web/components/layouts.ex`) with one that has the name of the application and the
  theme toggle. The header of Phoenix shows the logo and the version of Phoenix, and links to its
  site. The installer does this only while the header is still the header that `phx_new` 1.8.14 to
  1.8.18 writes, byte for byte, and the logo is still the logo of Phoenix. If a header that the
  developer changed still links to the site of Phoenix, the installer says so. The file
  `priv/static/images/logo.svg` stays.
- **The design system in the stylesheet.** The installer changes `assets/css/app.css`. See
  [The design system](#the-design-system).
- **The fonts and the icon.** The endpoint serves the fonts and the icons of the design system at
  `/ehos_design/fonts/` and `/ehos_design/icons/`, after the static files of Phoenix. A page loads
  nothing from another origin.
- **The browser icon.** The icon of EmpoweredHouse replaces the favicon of Phoenix. See
  [The design system](#the-design-system).

## `ehos.yaml` and the seed

- **`ehos.yaml`.** The installer writes `ehos.yaml` at the root of the project, as
  `ehos.yaml/v7`. It says what the application needs from EHOS, never how. See
  [`ehos.yaml`](#ehosyaml).
- **The seed.** In a project with no `ehos.yaml`, the installer writes `<App>.Seed` and its test,
  one time. An ephemeral environment starts with data to try. A production environment never
  gets it. See [The seed](#the-seed), also for a project with an `ehos.yaml`.

## Release, image and CI

- **`rel/env.sh.eex`.** The release writes only under `/tmp` and starts no distribution. It runs
  on a read-only filesystem under the Pod Security level `restricted`.
- **The release and the Dockerfile.** If the project has no Dockerfile, the installer runs
  `mix phx.gen.release --docker`. Then it runs `mix ehos_app.dockerfile`. See
  [The Dockerfile](#the-dockerfile).
- **The CI workflow.** The installer writes `.github/workflows/ci.yml`. See
  [The CI workflow](#the-ci-workflow).
- **The review workflow.** The installer writes `.github/workflows/review.yml`. It fails a pull
  request whose description has no `## Review` section. Dependabot is excepted. A push to `main`
  saves the compiled development dependencies, which the check of each pull request reads. An
  upgrade replaces the workflow or leaves it by the same rule as the CI workflow.
- **`.tool-versions`.** If the file is missing, the installer writes the Erlang and the Elixir
  that generated the project. mise and asdf both read it. If the installer cannot read the full
  version of Erlang, it writes no file and says so.

## Documents and coding agents

- **`AGENTS.md` and `CLAUDE.md`.** The installer moves the `AGENTS.md` of Phoenix to
  `docs/phoenix.md`. It writes a short `AGENTS.md` that starts with the section of EHOS, and a
  `CLAUDE.md` that loads it. Coding agents read the rules of EHOS first. If an earlier version put
  the section of EHOS above the rules of Phoenix, the rules stay. The installer says how to move
  them.
- **`docs/phoenix.md`.** The installer corrects one line of the rules of Phoenix, also in a file that
  an earlier version moved: `stream(…, at: -1)` appends, and `at: 0` prepends. The rest stays as
  Phoenix wrote it.
- **`VISION.md`.** It starts with a section on what EHOS is and where the application sits in it.
  Each change starts from the vision.
- **`DEVELOPMENT.md`.** It holds the cycle of development, contract first, and how to run, build,
  deploy with `ehosctl` and keep the application current.
- **`ARCHITECTURE.md` and `TESTING.md`.** Each starts with what every EHOS application shares.
  A file that is still as an earlier version wrote it, before the sections, is replaced. A file
  with no section gets it on top, with a notice. The notice says which repeated parts the
  developer can delete. A file with the section gets the current section in its place.
- **`README.md`.** The installer replaces the README of Phoenix with one that says what the
  application is built on, how to start it, and the everyday commands. Each other README gets the
  section of the installer on top.
- **`AGENTS.md` and `CLAUDE.md` in `lib/`.** The installer writes them in `lib/<app>/contracts/`
  and in `lib/<app>_web/`. The rules for a contract, and for the web layer, load when an agent
  works there. For the look, the rules for the web layer win over `docs/phoenix.md`, which asks for
  components and a design of its own.
- **`docs/elixir.md`.** How the Elixir of the application is written, where it is not part of a
  contract. The reviews hold it.
- **`docs/planning.md`.** The part of a plan that is the application's own, which
  `/ehos-core:plan` reads.
- **`docs/platform-issues.md`.** The installer writes it one time, empty, and adds a section
  "The platform is ours" to `AGENTS.md`. `/ehos-core:retro` lists in it the defects of the
  platform that it reports.
- **The plugins of Claude Code.** The installer enables three plugins in
  `.claude/settings.json`. See [The plugins](#the-plugins).
- **The review gate.** The installer adds a hook to `.claude/settings.json`. Before `gh pr create`,
  it runs `mix ehos_app.review gate`, which refuses a pull request from a commit that nobody
  reviewed.
- **Codex.** If `.codex/config.toml` is missing, the installer writes it, with the same three
  plugins at their commits. If the file is still as the first version with Codex wrote it, its
  plugins move to the current marketplaces, and it gets `ehos-core`. Each other file stays, and
  the installer gives the lines to merge.
- **`LICENSE`.** In a project with no `ehos.yaml` and no `LICENSE`, the installer writes the
  Apache License 2.0. The copyright holder is the person or company that `--license-holder`
  names. Without the option, `LICENSE` has the placeholder `[name of copyright owner]`, and a
  notice says to replace it. So no application gets a license in the name of another company.
- **CodeRabbit and the template of a pull request.** The installer writes `.coderabbit.yaml` and
  `.github/pull_request_template.md` if they are missing. The AI review reads the same rules, and a
  pull request says how it was tested. A template that is still as an earlier version wrote it is
  replaced. A template of the developer's with no `## Review` section gets a notice, because the
  review workflow fails a pull request without it.
- **`.plans/`.** The installer adds `.plans/` to `.gitignore`. The `plan` skill writes working
  plans there, which are history, not the current truth.

## Tests and test tools

- **`test/harness_test.exs`.** It keeps the documents correct: links resolve, each guide stays in
  its line budget, and no document cites a decision record.
- **`test/events_queue_test.exs`.** It fails if Oban runs no queue `:events`. See
  [The queue `:events`](#the-queue-events).
- **`test/callback_docs_test.exs`.** It fails if a `@callback` of a behaviour of the application
  has no `@doc`. A mock never holds a callback to its doc. The installer writes it again when it
  is missing.
- **Mocks and factories.** If the project has no `test/support/mocks.ex`, the installer adds
  Hammox and ExMachina, `test/support/mocks.ex` and `test/support/factories.ex`. See
  [Mocks and factories](#mocks-and-factories).
- **Credo, the conventions test and the clock.** In a new project with no `test/support/mocks.ex`,
  the installer adds Credo with `.credo.exs`, `test/conventions_test.exs` and `<App>.Clock`. See
  [Mocks and factories](#mocks-and-factories).
- **The clock of a drain.** If `test/support/mocks.ex` declares `<App>.ClockMock`, the installer
  names it in `config/test.exs` as the clock of `EhosContract.Testing.drain/1`. A test that fixes
  the time does not fire timers as the real days pass.

## With `--example`

- **The page of the design system.** A page at `/design-system` shows type, colours, buttons, a
  form validated by a changeset and a table, in both themes. The installer writes
  `lib/<app>_web/live/design_system_live.ex`, its route and
  `test/<app>_web/live/design_system_live_test.exs`. It writes no page where the developer
  declined the design system.
- **A domain, a contract and an API.** The tests, the check and the manifest have something to
  read on the first day. See [The example](#the-example).
- **A page that issues a command.** The page at `/entries/new` records an entry as the person who
  signed in. See [The example](#the-example).
- **Steps of the seed.** `<App>.Seed` gets steps that record and flag entries.

## Where the dependencies come from

`ehos_contract`, `ehos_contract_auth`, `ehos_design` and `ehos_bus` are not on Hex, and each one
is in a subdirectory of its repository. So each dependency names its subdirectory with `sparse:`.

- The installer pins `ehos_contract` and `ehos_contract_auth` to the release `v0.23.0` of
  ehos_contract, by the commit that its tag names. A test holds the commit equal to the tag.
- The verifier names the engine with no commit, so the installer overrides the engine to the
  same commit.
- If the project is on the `main` of ehos_contract, or on a commit that an earlier version
  pinned, the installer moves it to the release. It asks first, unless `--yes`. If the developer
  declines, the installer changes nothing in the project.
- If the project is on any other commit or source, it keeps it, with a warning. Then the project
  gets no bus, no development sign-in, no seed setting and no clock for the drain.
- If the project has `ehos_design` on a commit that an earlier version pinned, unchanged, the
  installer moves it to the commit of this release. It asks first, unless `--yes`. Any other
  `ehos_design` stays.

## Boundary

In a new project, the installer declares these areas, which the compiler checks:

- The root module exports what the web and the application call.
- The web depends only on the root module.
- The application sits above both.
- The repo, `<App>.Clock` and `<App>.Access` are boundaries of their own.
- `ConnCase` is outside every boundary.

So the web cannot reach the repo, and a context names the siblings that it uses. The installer
changes `mix.exs`, `lib/<app>.ex`, `lib/<app>_web.ex`, `lib/<app>/application.ex`,
`lib/<app>/repo.ex` and `test/support/conn_case.ex`. The code of a project made before can already
cross these areas. So the installer tells it how to add Boundary, and does not fail its compile.

## `config/runtime.exs`

In the block `if config_env() == :prod`, the installer adds each of these parts that is missing:

- The variables of EHOS and the database: issuer, audience, authority, schema and certificates.
- `DATABASE_CHANNEL_BINDING`: channel binding ties the login to the TLS connection. EHOS gives
  `require`. For a database outside the installation, EHOS gives the value that its administrator
  chose. `prefer` binds only when the server offers it. Otherwise it sends the password to a
  server that asks for it in clear. `disable` never binds. Any other value stops the start.
- `EHOS_BUS_URL`: the bus adapter, when the variable is set.
- The client of the sign-in.
- `OTEL_EXPORTER_OTLP_ENDPOINT`: the export of traces, when the variable is set.

The names of the variables are fixed by EHOS. If the file has no such block, the installer gives a
warning and adds nothing.

## PostgreSQL for development

A developer goes from `mix setup` to `mix test` with Docker only, on a port that no other
PostgreSQL uses.

- `compose.yaml` starts PostgreSQL 18 on `127.0.0.1`.
- `config/dev.exs` and `config/test.exs` give the repo the port that `PGPORT` names, or 5435.
- `mix setup` starts Compose before `ecto.setup` (`mix.exs`).

A project made before, or a project with a Compose file of its own, keeps its configuration.

In a new project, `config/runtime.exs` names the test database, by `MIX_TEST_PARTITION`. Phoenix
names it in `config/test.exs`. There, each part of a suite that CI splits compiles the whole
application again. The `TESTING.md` of the application says how to split a slow suite in CI. A
project made before keeps the name where it is. A new project does too, if the developer changed
what Phoenix wrote there.

## The queue `:events`

The engine runs two kinds of job in the queue `:events`: effects delivered `:at_least_once`, and
the timers of process managers. Without the queue, these jobs wait and never run.

- The installer adds `events: 10` to the list of queues that the installer of Oban writes. If the
  project gave the queue a limit, the limit stays.
- If `queues:` has another form, or is missing, or Oban is configured in more than one call, the
  installer changes nothing. It says why, and what to add.
- These jobs also use the connections of the repo. Under EHOS, the repo reads its pool from
  `POOL_SIZE`, which EHOS gives the container that serves the application.
- EHOS sizes that pool so that 2 copies of the application fit the runtime connection limit of
  its database role during a rollout. With the default limit of 20, the pool is 8.
- For a larger pool, ask the installation administrator to raise
  `environments.databaseRoles.runtimeConnectionLimit`. EHOS then restarts every application that
  has a database, with a larger pool. All applications on a PostgreSQL instance share its
  connections, 100 by default.
- An application can also declare a secret `pool_size` in `ehos.yaml`, and give it a whole number
  in each environment. The secret sets the pool of the serving container only. Keep 2 copies of
  that pool, and 2 more connections for each, within the runtime connection limit.
- `test/events_queue_test.exs` holds the queue. The installer writes it where the one call that
  configures Oban gives the queue, also in a project made before. The other tests do not see the
  queue, because `EhosContract.Testing.drain/1` runs the queue itself.

## Sign-in through EHOS

In each project, `<App>.SignIn` (`lib/<app>/sign_in.ex`) starts `EhosContract.Auth.SignIn` where
`config/runtime.exs` configures it. That is in a release only.

The installer does the rest where the project has an endpoint and a router with the pipeline
`:browser`. Elsewhere, it says to remove `sign_in` from `ehos.yaml`.

- If the endpoint has a `@session_options` list, the installer encrypts the session cookie and
  makes it `Secure` in production. A `secure:` of the developer's stays, unless it is `false`. If
  the endpoint has no such list, the installer gives a warning.
- In production, the name of the session cookie is `__Host-_<app>_key`. A browser takes a cookie
  with this prefix only from the host of the application itself. In development and tests, which
  use plain HTTP, the name stays `_<app>_key`. The LiveView socket must read the same
  options, `session: @session_options`, as Phoenix writes it.
- In a project made before, the installer adds the prefix to the name that the cookie has. After
  the next deployment, each person signs in again one time.
- A browser drops a `__Host-` cookie that has a `domain:`, has a `path:` other than `"/"`, or is
  not `Secure`. The installer does not change the name, and a warning says what to do, if the
  project has one of these:
  - a `domain:`, or a `path:` other than `"/"`;
  - an `extra:` that names a domain or a path, or that is not a string;
  - a `secure:` that is not `true` or the setting in `config/prod.exs`;
  - a `secure_session:` in `config/prod.exs` that is not `true`;
  - a `key:` that is not a string, unless its code writes the prefix;
  - a `plug Plug.Session` that does not take `@session_options` as it is;
  - a `socket` that reads the session with other options than `@session_options`;
  - a `@session_options` that is not a list, or that the endpoint defines more than once.
- If the name has the prefix already, the same warnings say what goes wrong. The installer accepts
  two names without a check of `secure:`: one that the project computes with the prefix, and one
  on a cookie with `secure: true`.
- The session holds the state, the nonce and the PKCE verifier of the sign-in between the
  redirect and the callback.
- The router forwards `/auth/ehos` to `EhosContract.Auth.SignIn.Router`, and gets a pipeline
  `:signed_in`.
- `lib/<app>_web/sign_in_components.ex` holds a link to sign in and a button to sign out. The
  root layout, which every page renders, shows them at the top.
- A sign-in link that an earlier version put on the home page moves to the root layout. A link
  that the developer moved stays. If the root layout is not the layout of Phoenix, the installer
  says where to move the link.
- `test/<app>_web/sign_in_test.exs` tests the sign-in.

Development and tests have no EHOS. There, `/auth/ehos/sign-in` answers 503. Where the
development sign-in is on, it sends the browser to `/dev/sign-in`.

## Sign-in in development

Without EHOS, no page behind `:signed_in` opens on the computer of a developer.

- `config/dev.exs` alone sets `development: true`, with stand-ins for people, grants and mail.
- The child `EhosContract.Auth.Development` starts after `<App>.SignIn`. Without the setting, it
  starts nothing.
- The router forwards `/dev` to its router, last in the block `dev_routes`.

The mode signs a credential with a key that it makes at start. It refuses to start in a release,
or where EHOS runs the application. `development: false` turns it off, and a later run keeps it
off.

## The access page

`/access` shows the person who signed in their subject, and the capabilities of the contracts that
their roles grant. The browser shows the sign-in through EHOS from end to end.

- `<App>.Access` says what the roles grant. It is a behaviour, mocked in tests.
- The installer writes `<App>Web.AccessController`, `<App>Web.AccessHTML`, `<App>.Access`, their
  tests, the mock in `test/support/mocks.ex`, the setting in `config/` and the route.
- The route has a scope of its own, `/access`. Routes added later for `/` and `:browser` do not
  land behind `:signed_in`.

The installer writes no access page where the developer changed the home page. It also writes
none where the router has no pipeline `:signed_in`. The same is true where the project has an
`AccessController`, an `AccessHTML`, an `<App>.Access` or a route at `/access`. In the last two
cases, the welcome page of Phoenix also stays, and the installer says why.

## The design system

The installer changes `assets/css/app.css`:

- It imports the layer of the design system right after Tailwind. Tailwind's utilities and
  daisyUI's components take the tokens of the design system, so `core_components.ex` follows it
  with no change.
- It names the templates of the components as a source, after the source of Phoenix.
- It removes the two daisyUI themes that Phoenix writes, while they hold the values of Phoenix. A
  theme that the developer tuned stays, with a notice.
- It leaves a section of the application at the end, where the application overrides a token.

To decline the design system, remove the import and keep the comment above it. A later run does
not add it again. If the stylesheet does not import Tailwind, the installer changes nothing and
says what to add.

When the installer first adds the design system:

- If the project did not have `ehos_design` before, `assets/js/app.js` gives the LiveSocket the
  hooks of the components, from `phoenix-colocated/ehos_design`. The hooks give the components
  their keyboard.
- `root.html.heex` preloads Albert Sans at 400 and 500, before the stylesheet. A first visit does
  not show the text in a fallback font and then move it.

A later run does not change these files, so what the developer removed stays removed. If a file is
not the file of Phoenix, the installer gives a notice with the lines to add.

The icon of EmpoweredHouse replaces the favicon of Phoenix one time. This occurs only where all of
these are true:

- `ehos_design` is on the commit of this release, and the stylesheet imports its layer.
- `priv/static/favicon.ico` is the file of Phoenix.
- The layout names no icon of its own.

Then `root.html.heex` links the icon before the stylesheet. Where `static_paths/0` in
`lib/<app>_web.ex` is as Phoenix writes it, the installer removes `favicon.ico` from it and deletes
`priv/static/favicon.ico`. Elsewhere, it leaves the file and gives a notice.

The endpoint serves the static files of the design system with a cache of 1 day. Their headers
stop a browser from running a script in an icon.

## `ehos.yaml`

The installer writes `ehos.yaml` with these keys:

- `needs.database`: PostgreSQL 16 or later, the migration, and the seed `<App>.Seed.run/0`.
- `serves`: `web` on port 4000, public.
- `sign_in: {}`, which makes EHOS give the application a client to sign people in.
- `health`: port 4001, with the paths of the two checks.

Comments say how to ask for CPU and memory, and where the schema is: in
`deps/ehos_contract_auth/`. EHOS defines the schema. `ehos_contract_auth` carries it and checks the
file against it when it writes the manifest.

If the project has an `ehos.yaml`, the file keeps its keys:

- A file in `ehos.yaml/v3` to `v6` moves to `v7`. A `v3` also gets the seed beside `migrate:`.
  If `migrate:` has another form, the installer says how to add the seed.
- If `ehos_contract_auth` is on a source of the project's own, a `v3` moves to `v4`, and `v4` to
  `v6` stay. The installer says so.
- A file with no `sign_in` gets a warning that says what sign-in needs.
- A copy of the schema in `.ehos/` that an earlier version wrote is removed while it is unchanged.
  The comment then points at the same version in `deps/`.

## The seed

The installer writes the seed one time, in a project with no `ehos.yaml`. Where a `v3`
`ehos.yaml` gets the seed beside `migrate:`, the installer writes the seed without its test. A
seed that the project has is its own, and gets nothing.

- `<App>.Seed.run/0` runs `priv/repo/seeds.exs` with the repo and an Oban that runs no queue.
- `<App>.Seed.add/2` records the steps of the profile that `EHOS_SEED_PROFILE` names. It records
  them through the commands of the contracts, as the seed actor `:sample_data` of the domain.
- `config/config.exs` names the production environments. The seed never runs in them.
- `config/dev.exs` and `config/test.exs` get `allow_seed: true`. The installer adds it again on
  each run where it is missing.
- `config/runtime.exs` reads the profile and `EHOS_ENVIRONMENT`.
- `priv/repo/seeds.exs` calls the seed. The installer adds the call when the file holds only
  comments, and writes the file when it is missing.

The test of the seed holds the profiles and the guard. It also holds that the seed issues every
command that a person can issue, or the `not_seeded:` of the domain says why not. A project that
has a contract already, or whose `ehos.yaml` moves from `v3`, gets the seed without this test. The
developer writes it with the first step.

## The Dockerfile

The image is a release, as the Phoenix version of the project generates it.

- The step `deps.get` is the step of Phoenix, with no build secret, since `ehos_contract`,
  `ehos_design` and `ehos_bus` are public.
- The image fetches the executable of Tailwind with curl before `mix assets.setup`. Without it,
  `mix assets.setup` fetches it with the `:httpc` of Erlang, which the redirect of a GitHub
  release makes fail.
- The image checks the executable against the `sha256sums.txt` of the release. This finds a
  damaged download, but not a release that was replaced on GitHub.

A Dockerfile that the project has is the developer's. The installer changes only these steps, and
only while they are the steps of Phoenix.

## The CI workflow

- On each pull request, the workflow runs the gates with `ehosctl verify`, the command that a
  developer runs. mise installs `ehosctl` from its release.
- The workflow names the version of mise. mise gets the job's GitHub token to install the
  toolchain and `ehosctl`. The steps that run the code of dependencies do not get it.
- It fetches with `--check-locked`, so it tests the commits that `mix.lock` names.
- A push to `main` saves the compiled dependencies and the compiled application in the cache of
  GitHub. A pull request only reads them. If a pull request changes `mix.exs`, each of its runs
  compiles everything, because a build made with another `mix.exs` can fail a correct project.
- The gates and the build of the image run side by side, so a run takes the longer of the two. If a
  gate fails, the workflow publishes and registers nothing. An image that it already pushed stays in
  `ghcr.io` with no tag.
- On `main`, it builds the image for amd64 and arm64 and pushes it to `ghcr.io` as one index, by
  its digest. It does the same for a pull request of the repository, if a bot did not push the
  change. The repository must name its installation of EHOS.
- On `main` and on such a pull request, it also publishes the bundle of the same commit as the
  artifact `ehos-deployment`. The bundle is the manifest and each graph document, with
  `bundle.json`, as `ehosctl verify` writes it.
- When the repository names its installation of EHOS, the workflow registers each build of `main`
  there, with its commit.
- It also registers such a pull request. EHOS deploys it as a preview
  only where the repository variable `EHOS_PREVIEWS` is `true`.

A workflow that is still the workflow of an earlier version, byte for byte, is replaced. A
workflow that the developer changed stays, with the diff to this version.

## The schema lock

`ehos_contract.lock` holds the fields of each event. A change that old rows cannot read fails
before the merge, not on the first old row in production.

- In a project that had no engine before the run and has a contract, the engine records the lock.
  With `--example`, the contract of the example counts. The lock has value only when it is
  recorded before an event changes.
- In a project with no contract, the installer says how to record the lock later.
- The installer never records over a lock that the project has.
- In a project that had the engine before the run, the installer tells the developer to record
  the lock when the project compiles.

## The plugins

The installer enables three plugins of Claude Code in `.claude/settings.json`:

- [`ehos-app`](https://github.com/EmpoweredHouse/ehos-tools/tree/main/plugins/ehos-app), from the
  marketplace `ehos-app` that ehos-tools publishes, at the tag of the plugin. It holds the skills
  of an application, such as `/ehos-app:ship`, `/ehos-app:review` and `/ehos-app:elixir`.
- [`ehos-core`](https://github.com/EmpoweredHouse/ehos-tools/tree/main/plugins/ehos-core), the way
  of work that every EHOS repository uses, from the same marketplace and tag. It holds
  `/ehos-core:plan`, `/ehos-core:retro` and their companions. If the developer turned `ehos-app`
  off, `ehos-core` is off too.
- [`ehos-contract`](https://github.com/EmpoweredHouse/ehos_contract/tree/main/plugins/ehos-contract),
  the skills to write contracts, from the marketplace of ehos_contract, at its tag.

Each plugin is one versioned copy of its skills. An upgrade of the template moves it to its next
version.

- The settings of the project keep their keys and their order.
- A marketplace on an earlier tag of its plugin moves to this tag. Any other `ref` stays.
- A marketplace under an earlier name gets the current name.
- The installer turns off `ehos-app@ehos-tools`, the copy that the README of ehos-tools installs
  for the user, so that it does not load beside the pinned `ehos-app`. An entry of the project
  for that plugin stays.
- Copies of the skills that an earlier version wrote into `.agents/skills/` are removed while
  they are unchanged. A changed copy stays, with a notice.
- `mix ehos_app.unlink_skills` removes the links in `.claude/skills/`, which Igniter cannot remove.

## Mocks and factories

A test replaces a way out with a mock that checks the types of the behaviour, never with
`Application.put_env/3`. A test builds its data from factories.

- If the project has no `test/support/mocks.ex`, the installer adds Hammox and ExMachina,
  `test/support/mocks.ex` with `setup_mocks/1`, and `test/support/factories.ex`.
- `DataCase` and `ConnCase` call `setup_mocks/1` and import the factories. If the installer cannot
  place these lines in a case, it says what to add.
- In a new project with no `test/support/mocks.ex`, the installer also adds Credo with `.credo.exs`,
  `test/conventions_test.exs`, and `<App>.Clock` (`lib/<app>/clock.ex`), the first way out, mocked
  in tests. It adds the clock only where the project has no `lib/<app>/clock.ex`.

An earlier version wrote `test/conventions_test.exs` with the function
`__eh_os_implementation__/0`, which `ehos_contract` now names `__ehos_implementation__/0`. An upgrade
corrects the name where it is code, and leaves the rest of the file as it is. If a symbolic link leads
to the file, the installer does not change it, and a notice says what to change.

Credo, the conventions test and the clock ask something of the code. So a project made before gets
a notice that says how to add them, and its first `mix precommit` does not fail. `ehosctl verify`
lints where `mix.lock` has Credo.

## The example

With `--example`, the installer writes a domain, a contract, its implementation, a route and a
test: `lib/<app>/domain.ex`, `lib/<app>/contracts/entries.ex`, `lib/<app>/entries/entry.ex` and
`test/<app>_web/entries_api_test.exs`.

- A clerk records an entry, and an auditor flags one. Each actor is the only actor allowed their
  command.
- The commands are served at `POST /api/commands/<app>.<command>`, behind `EhosContract.Auth.Plug`.
- The domain opens each capability to an AI assistant, and the person confirms each command. The
  contract gives one command guidance for the assistant.

The installer also writes the page at `/entries/new`: `lib/<app>/entries.ex`,
`lib/<app>_web/live/entry_live.ex`, its route and `test/<app>_web/live/entry_live_test.exs`.

- The context calls `EhosContract.call/3` with the actor that
  `EhosContract.Auth.Session.actor/2` gives. The engine asks if the person can issue the command,
  as it does for `/api`.
- The test signs in with `EhosContract.Auth.Testing.sign_in/3`.
- The installer writes the page only where the router has the pipelines `:browser` and
  `:signed_in` and no route at `/entries` or `/entries/new`. The project must have no
  `<App>Web.EntryLive` and no `<App>.Entries` of its own.

## Background

These decision records give the reasons for the changes on this page:

- [T-02](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0002-a-project-takes-a-later-ehos-app-by-running-the-installer-again.md):
  a project takes a later `ehos_app` when it runs the installer again.
- [T-11](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0011-a-generated-project-pins-eh-os-contract-s-release-by-the-commit-its-tag-names.md):
  the pin of ehos_contract by the commit that its tag names.
- [T-15](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0015-an-application-s-skills-are-the-ehos-app-plugin-its-claude-code-settings-enable-not-copies-in-the-project.md)
  and [T-16](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0016-applications-take-the-ehos-app-plugin-from-a-marketplace-of-its-own-name.md):
  the skills are a plugin, from a marketplace of its own name.
- [T-17](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0017-an-application-s-review-gate-is-ehos-app-s-tasks-a-hook-its-installer-writes-and-a-skill-an-assistant-runs.md):
  the review gate.
- [T-20](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0020-code-in-ehos-tools-and-the-applications-it-generates-is-behaviour-driven-with-hammox-mocks.md):
  behaviours with Hammox mocks.
- [T-26](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0026-a-new-application-starts-its-development-postgresql-with-docker-compose-on-port-5435-which-pgport-overrides.md):
  PostgreSQL for development in Docker Compose, on port 5435.
- [T-31](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0031-applications-use-native-marketplace-plugins-in-codex.md):
  the plugins in Codex.
- [eh-os D-56](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0056-what-a-workload-is-given-at-start.md):
  what a workload gets at start.
- [eh-os D-64](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0064-people-sign-in-to-applications-through-ehos-with-oidc.md)
  and [eh-os D-69](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0069-an-application-signs-people-in-only-when-its-ehos-yaml-declares-sign-in.md):
  sign-in through EHOS.
- [eh-os D-72](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0072-the-design-system-is-a-library-ehos-design-kept-in-ehos-tools.md),
  [eh-os D-86](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0086-the-design-system-s-source-holds-component-stylesheets-and-ehos-design-ships-the-components-built-on-them.md)
  and [eh-os D-157](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0157-the-empoweredhouse-icon-is-in-ehos-design-and-the-console-and-generated-applications-show-it-as-their-browser-icon.md):
  the design system, its components and its icon.
- [eh-os D-93](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0093-every-workload-s-logs-and-traces-go-to-a-collector-ehos-runs-are-kept-per-application-and-environment-and-are-read-through-ehos.md):
  logs and traces.
- [eh-os D-98](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0098-an-ephemeral-environment-belongs-to-one-application-is-made-from-a-template-by-whoever-may-deploy-it-seeds-itself-and-is-removed-when-it-expires.md):
  an ephemeral environment seeds itself.
- [eh-os D-146](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0146-a-build-is-a-record-of-its-own-registered-by-ci-with-the-commit-it-came-from-a-deployment-names-a-build-and-a-promotion-s-review-links-to-what-changed.md):
  CI registers each build.
- [eh-os D-166](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0166-on-a-developer-s-computer-an-application-signs-a-person-in-as-an-actor-of-its-domain-with-a-key-it-makes-at-start-and-a-release-refuses-that-key.md):
  sign-in in development.
- [eh-os D-206](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0206-events-between-applications-travel-over-nats-jetstream-which-the-chart-installs-through-a-bus-proxy-of-each-application-s-own-that-holds-its-credential-and-checks-what-it-publishes.md):
  events between applications.

## Next steps

- [What a generated application gets](../README.md#what-a-generated-application-gets): the
  application as a whole.
- [On an existing project, and running it again](../README.md#on-an-existing-project-and-running-it-again):
  how an upgrade works.
