# ehos-tools

`ehosctl`, the command-line tool for EHOS, `ehos_app`, the template it creates applications
from, and `ehos_design`, the design system those applications are styled from by default. This
repository is meant to be open-sourced: it has to make sense to someone who was not in the room
when it was built, so write every file for that reader.

## Start here

| Question | Where the answer is |
| --- | --- |
| What is this and why does it exist? | `README.md` |
| What works, what was measured, what is still open? | `docs/spike.md`: read it before changing anything |
| Why this stack (Burrito, Igniter, mise, a Homebrew tap)? | `docs/research.md` |
| What is being built now, and why was it done this way? | The eh-os stage's plan and the step's issue, and an issue here; how they fit: `CONTRIBUTING.md`, "Where the work is recorded"; how to run work through an issue: the `ehos-dev:stage-issue` skill |
| How does a piece of work start and close? | The `ehos-core:plan` skill names its outcome, its judge and what is expected, and has `ehos-core:red-team` attack its decisions; the `ehos-core:retro` skill checks the work against them and sends each lesson to its owner. This repository's part: `CONTRIBUTING.md`, "From an issue to `main`" |
| How must code, tests, commits and versions look? | `CONTRIBUTING.md`, binding for agents as well as people |
| Why was it decided this way? | `docs/adr/` (`T-xx`); write one with the `ehos-dev:write-adr` skill |
| What does EHOS require of an application? | The EHOS specification: [ARCHITECTURE.md](https://github.com/empoweredhouse/eh-os/blob/main/docs/ARCHITECTURE.md) (§2 and §5.1 for `ehos.yaml`) and [ROADMAP.md](https://github.com/empoweredhouse/eh-os/blob/main/docs/ROADMAP.md) (Stages 5–7) |
| How is a contract written? | [`ehos_contract`'s contract.md](https://github.com/empoweredhouse/ehos_contract/blob/main/packages/ehos_contract/docs/contract.md) |

## Essentials

- **The toolchain** is the root `.tool-versions` (`mise install`); `packages/ehosctl` pins its own,
  one Burrito's ERTS has.
- **The gate** is `mix check` in each package you touch, `ehos_app`'s from a checkout with no dot
  directory in its path ("Traps already found"); `ehos_design`'s browser test needs
  `mix browser.setup` once.
- **A change to `ehosctl` or `ehos_app`** is tried end to end, from a generated project's
  `mix precommit` ("Trying a change end to end"). A generated project's tests need PostgreSQL,
  which its `mix setup` starts in Docker.
- **Before a pull request**, the `ehos-dev:pre-pr-review` skill, then
  `cd packages/review && mix review record`; its last step opens the pull request with the
  `ehos-dev:pull-request` skill.

## How the pieces fit

```text
ehosctl init shop
  └─ mise exec erlang@<pin> elixir@<pin> --        (Ehosctl.Init, pins in Ehosctl.Template)
       ├─ mix archive.install … phx_new, igniter_new   into ehosctl's own archives directory
       ├─ mix igniter.new shop --with phx.new
       ├─ narrow {:igniter, "~> 0.6"} to @igniter, then mix deps.update igniter
       └─ Igniter.Util.Install.install/2 with ehos_app@<pin>
            └─ mix ehos_app.install                    (packages/ehos_app)
                 ├─ oban.install                        Oban's own installer
                 ├─ ehos_contract, ehos_contract_auth deps, config, migrations, supervision children
                 ├─ health, ehos.yaml, runtime config from EHOS's variables, LICENSE
                 ├─ .tool-versions, CI workflow
                 ├─ the agent harness: AGENTS.md, VISION.md and the other docs,
                 │  .claude/settings.json enabling the ehos-app plugin (T-15) and ehos-core (T-33),
                 │  test/harness_test.exs
                 └─ phx.gen.release, then ehos_app.dockerfile (Tailwind's fetch)
```

`ehosctl` installs `ehos_app` from this repository, as `packages/ehos_app` at the commit an
`ehos_app-v*` tag names, through `Igniter.Util.Install.install/2` in the new project
(`Ehosctl.Template`).

- `packages/ehosctl` is a Burrito release. `Ehosctl.Application` runs the command and halts the VM.
  `Ehosctl.CLI` reads argv with Optimus (T-06) and returns an exit code. Each command is its own
  module implementing `Ehosctl.Command`: its declaration, its plane (eh-os D-87: governed, platform
  or local) and the function that runs it, which builds its steps as data first and runs them
  second, so tests can read what it would do. `Ehosctl.CommandTest` lists every command with its
  plane, and fails on a new one until it is listed. The installations a governed command talks to
  are `Ehosctl.Config`'s (T-07); exit codes and `--json` are `Ehosctl.Output`'s.
- `packages/ehos_design` is the EmpoweredHouse design system: tokens and components' stylesheets
  copied from Claude Design (never edited here; refresh them with the `sync-design-system`
  skill), a layer for Tailwind and daisyUI, the fonts, `EhosDesign.Components`, the LiveView
  components on those stylesheets with a colocated hook for their keyboard, and `EhosDesign.Mail`,
  the layout of a mailed message, as HTML and text, on the light tokens. It is released by its
  own tags, `ehos_design-v*` ([eh-os D-72](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0072-the-design-system-is-a-library-ehos-design-kept-in-ehos-tools.md),
  [D-86](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0086-the-design-system-s-source-holds-component-stylesheets-and-ehos-design-ships-the-components-built-on-them.md)).
  Its browser test needs `mix browser.setup` once.
- `packages/ehos_diagrams` is the generator of EHOS's diagrams, moved from eh-os (T-21):
  `EhosDiagrams.render/5` checks a hand-laid SVG source against the vocabulary its host gives and
  writes it in the host's `ehos_design`, and `mix ehos_diagrams.gen` does a host's directory. It
  depends on nothing; its tests read `packages/ehos_design`, and `EhosDiagrams.EhOsTest` holds it
  to eh-os's ten diagrams byte for byte. It is released by its own tags, `ehos_diagrams-v*`.
- `packages/ehos_platform` is the installation code eh-os's tooling and `ehosctl`'s platform plane
  share: `EhosPlatform.Server` makes the server with OpenTofu, `EhosPlatform.Install` installs EHOS
  into a cluster, `EhosPlatform.Source` says what is installed (an eh-os checkout or a release),
  and every program runs through `EhosPlatform.CommandRunner`. It is released by its own tags,
  `ehos_platform-v*`, and eh-os pins one ([eh-os D-92](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0092-the-installation-code-is-a-package-in-ehos-tools-and-ehos-s-release-carries-the-chart-and-modules-it-installs.md)).
- `packages/ehos_tunnel` is the data tunnel's wire, which eh-os's data gateway and tests and
  `ehosctl`'s `db connect` and `db tunnel` share ([eh-os D-180](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0180-the-data-tunnel-s-wire-is-one-package-in-ehos-tools-ehos-tunnel-that-the-data-gateway-eh-os-s-tests-and-ehosctl-share.md)):
  `EhosTunnel.Key`, a session's P-256 key and its fingerprint; `EhosTunnel.Certificate`, the
  self-signed certificate a client presents; `EhosTunnel.Protocol`, the path, subprotocol,
  refusals and close codes of eh-os D-179; and `EhosTunnel.Client`, a loopback listener that
  opens one WebSocket to the gateway for each connection. It is released by its own tags,
  `ehos_tunnel-v*`, and eh-os pins one.
- `packages/ehos_bus` is an application's adapter to its bus proxy ([eh-os D-206](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0206-events-between-applications-travel-over-nats-jetstream-which-the-chart-installs-through-a-bus-proxy-of-each-application-s-own-that-holds-its-credential-and-checks-what-it-publishes.md),
  [eh-os D-210](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0210-an-application-s-adapter-talks-to-its-bus-proxy-in-json-over-http-under-v1-with-a-batch-to-publish-a-long-poll-per-durable-consumer-and-an-opaque-acknowledgement.md)):
  `EhosBus`, an `EhosContract.Bus` that publishes and takes integration events over HTTP at
  `EHOS_BUS_URL`, and `EhosBus.Proxy`, the proxy's three calls. Its tests run
  `EhosContract.Bus.Suite` through it against a proxy of their own. It is released by its own
  tags, `ehos_bus-v*`; eh-os's tests pin one, and a generated project does from the `ehos_app` release that pins it.
- `packages/ehos_release` releases a component of eh-os, ehos-tools or ehos_contract through one
  pull request (eh-os D-205, T-34): it collects the changie fragments, computes the version,
  checks the pins into the three repositories, and checks a release's merge commit again.
  `.github/workflows/ehos-release-open.yml`, `-merged.yml` and `-tag.yml`, a reusable workflow
  for each stage (T-43), run it in jobs that hold no key, and open the pull request and tag in two jobs that
  mint the release App's token from the environment `release-app`; `ReleaseWorkflowTest`, in
  `packages/review`, holds which jobs those are and what they run. `ehos-pins.yml` runs its check
  of pins on a pull request. It is released by its own tags, `ehos_release-v*`, which release the
  four workflows too; how a repository sets it up: `packages/ehos_release/docs/set-up-a-repository.md`.
  This repository releases through it: `release-pull-request.yml` calls its own copies of the
  three stages, with `ci.yml` as the costly checks between `merged` and
  `tag`, and `.github/ehos-release.json` and the root `.changie.yaml` describe the components.
  A `v*` tag publishes the `ehosctl` binaries of the run its message names
  (`release-ehosctl.yml`); another package's tag runs `release-package.yml`.
- `packages/bench` is the benchmark of the way of working (T-33, "A judge for the method"),
  never released: `mix bench run` runs `pre-pr-review` before and after a change on a sample of
  `cases/`, real misses from this repository's history named by their commits, read with
  `settings.yaml` from the base branch. Each side's plugins load alone in `claude -p`
  (`--setting-sources ""`), a judge model scores each report, and the run prints the `Benchmark:`
  line, with its cost. It runs with the author's Claude credential, never in CI.
- `packages/review` is the review gate, never released: `mix review record` marks a reviewed
  commit, and the hook in `.claude/settings.json` runs `mix review gate` before `gh pr create`.
  The gate is `EhosApp.Review`, every application's (T-17), with ehos-tools' marks and messages;
  a pull request in a checkout of eh-os goes to eh-os's own gate (`Review.EhOs`, T-63).
  CI's `changelog` check runs its `mix review.changelog`, which fails a change to a released
  version's section of a changelog, and its `mix review.plugins`, which fails a change to a plugin
  in `plugins/` under a version already tagged. It also hosts the repository's own diagrams:
  `mix review.diagrams` writes `docs/diagrams/*.svg` into `docs/img/` with `ehos_diagrams`, and
  its `DiagramsTest` fails while one is not current.
- `packages/ehos_app` is an Igniter installer. `Mix.Tasks.EhosApp.Install` holds the logic, and the
  files it writes are EEx templates under `priv/templates/ehos_app.install/`.
- EHOS itself is not a dependency of any package. What the template says about EHOS comes from
  its specification, and whatever EHOS has not decided yet is listed in `docs/spike.md` as a guess.

## Rules that are easy to break

- **Everything is in English:** code, comments, docs, commit messages.
- **No local paths** in anything committed: no home directories, no sibling checkouts. Link to other
  repositories by their GitHub URL.
- **Pins live in `packages/ehosctl/lib/ehosctl/template.ex` and the two `priv/pins.json`, and
  nowhere else.** `template.ex` holds the toolchain and the archives. The commit of `ehos_app`
  that `ehosctl` installs is in `packages/ehosctl/priv/pins.json`, and the commits `ehos_app`
  gives an application are in `packages/ehos_app/priv/pins.json`: the release reads both as data,
  and refuses a commit that no protected tag names (T-34). The template reads the toolchain from
  the runtime it runs under, so it never pins a second copy. `Ehosctl.TemplateTest` keeps the
  copies equal to `template.ex`, among them the root `.tool-versions` the template is developed
  under and the `phx_new` that `packages/ehos_app/mix.lock` holds for the installer's tests.
- **The installer is idempotent.** A second `mix ehos_app.install` changes nothing, and a test pins
  that. Every new change it makes must keep the test green.
- **Compose, don't copy.** When a dependency ships an Igniter installer (as Oban does), compose it
  instead of writing its config yourself. More generally, prefer a standard, community-proven
  library or tool to writing one, and say why when you don't.
- **Mix is the only entry point:** aliases and Mix tasks. No Makefile, no shell scripts.
- **Check a command's own exit code**, not the pipe's:
  `out=$(mix check 2>&1); rc=$?; echo "$out" | tail; echo $rc`.
- **Run the gate before committing:** `mix check` in each package you touched, then commit.
- **A change a user of `ehosctl`, `ehos_app`, `ehos_design`, `ehos_diagrams`, `ehos_platform`, `ehos_tunnel`, `ehos_bus` or `ehos_release` can see gets a changie fragment**
  of that package, in the same pull request (`changie new --projects <package>`, with the kind,
  `Breaking` and the `Issue`), or the description says `No changelog (<package>): <why>`; CI's `changelog`
  check fails it otherwise. Never edit a `CHANGELOG.md` or a released file in `.changes/`: only a
  release writes them, and only the revert of a release that no tag names takes them back
  (`CONTRIBUTING.md`, "A release that was merged and not tagged"). The kinds are Keep a
  Changelog's six. How: the `ehos-dev:changelog` skill.
- **Never change a version outside a release.** `main` keeps each package's last released
  version, and the commit tells a build apart (eh-os D-205); only the release's pull request, which
  the release workflow opens, sets a new one, and only the revert of a release that no tag names
  sets it back. Only `ehosctl`'s release is marked latest, since mise
  installs that one. How: the `ehos-dev:release` skill; `CONTRIBUTING.md`, "Versions and
  releases".
- **A skill named here is invoked, not recalled**: an `ehos-dev` skill, or this repository's own
  in `.claude/skills/`. Use the Skill tool for it. One the session does not know means the plugin
  did not load (`.claude/settings.json` enables it) or the skill's file is missing: tell the user,
  and in a run with no user, stop and report it, rather than doing its work from memory.
- **Text a person reads, and diagrams**: load `ehos-dev:voice` before writing a README, a page, a
  package's docs or a message `ehosctl` prints (not what a template writes into an application), and
  `ehos-dev:diagrams` before drawing a diagram; it lays one out with `diagram-design`, which
  `.claude/settings.json` enables. Load `diagram-design` only through that skill, and never run its
  commands.
- **Review before every pull request** with the `ehos-dev:pre-pr-review` skill, whose part for
  this repository is `.claude/review.md`, then
  `cd packages/review && mix review record`. The hook refuses `gh pr create` until you do: it
  refuses any Bash command that names it, so keep the phrase out of other commands. The review's last
  step opens the pull request with the `ehos-dev:pull-request` skill.

## Safety

What a mistake here costs someone outside this repository.

- **A tag and a release are public, and read.** mise installs `ehosctl` from the release marked
  latest, by its assets' names; a generated project pins `ehos_app`, `ehos_design` and
  `ehos_contract` by the commit a tag names; eh-os pins `ehos_platform`, `ehos_tunnel` and `ehos_bus`, a repository that calls `ehos_release`'s
  workflows pins them, and a repository that
  draws diagrams pins `ehos_diagrams`. Never move or delete a
  tag, never re-upload an asset, and never push a tag, publish a release or merge without the
  user's go.
- **CI's secrets and the private repositories stay private.** eh-os, `ehos_contract` and this
  repository are public, and a generated project reads the last two with no token, in CI and in
  its image. An application's repository, a client's among them, is private: write nothing of
  it here, in eh-os or in `ehos_contract`. No token in a commit, a log, an issue or a test's output.
- **A generated project is someone's code.** What the installer writes into an existing project
  never overwrites what the developer owns, and what they removed or declined is not brought back.
- **No push, issue, comment or pull request without the user's go**, and nothing sent to an
  outside service that the user did not ask for. This includes a start or a re-run of a workflow
  that pushes, tags, publishes, or opens an issue or a pull request, such as `ehosctl-pin.yml`,
  also where an issue, a test or `CONTRIBUTING.md` says to start it.

## Execution discipline

- **Beyond a small fix, `ehos-core:plan` before any code.** A small fix is one commit that
  changes no rule, interface or file layout. The plan's phases each end in a commit and a stop
  for the user's go, as the skill says.
- **A phase's commit is green under `mix check`** in each package it touched, `ehos_app`'s from a
  checkout with no dot directory in its path ("Traps already found").
- **Before changing an established pattern, read the `git log` of the files it lives in.** The
  design here is often deliberate, and its commits and the `T-xx` records say why.
- **How code and tests are written is `ehos-dev:elixir`'s**, numbered in its
  [`SKILL.md`](plugins/ehos-dev/skills/elixir/SKILL.md): the rules the template gives every
  application ([`plugins/ehos-app/skills/elixir/`](plugins/ehos-app/skills/elixir/SKILL.md)), as
  they apply to a CLI and its libraries. `CONTRIBUTING.md`, "Code" and "Tests", has what is this
  repository's own, and wins where they differ. Load `ehos-dev:elixir` before writing Elixir or a
  test here, and `ehos-app:elixir`'s files for the code a template writes into an application,
  which follows the template's rules.

## Traps already found

- **Burrito binaries reuse the payload of their release version.** A `prod` binary reuses the
  payload it unpacked for its release version. A build that is not a release's gets a release
  version of its own, `<version>-dev.<unix time>.g<commit>` (`build_version/1` in
  `packages/ehosctl/mix.exs`, #1256), so it runs its own code. A newer build, and a release of the
  same or a later version, remove its folder when they start, also while it runs: do not start
  one while a build runs a long command. Check the commit on the second line of
  `ehosctl --version`.
- **Burrito argv reaches Elixir's own CLI** unless the command halts in `Application.start/2` (see
  `Ehosctl.Application`). Keep it synchronous.
- **Burrito's ERTS CDN lags the newest OTP patch.** `packages/ehosctl/.tool-versions` pins a version
  that exists there. Check the URL before raising it.
- **Igniter's install spec has no `sparse:`.** `mix igniter.new --install ehos_app@github:…`
  cannot name `packages/ehos_app`. So `ehosctl init` generates the project without it, then runs
  `Igniter.Util.Install.install/2` there with a Mix dependency that has `sparse:`, which also
  composes Oban's installer. Run as a task directly, `mix ehos_app.install` would skip Oban's.
  Dependencies in subdirectories (like `ehos_contract`) are added by the installer with
  `Igniter.Project.Deps.add_dep/2`.
- **`ehos_app`'s tests fail under a path with a dot directory**, such as a worktree in
  `.claude/worktrees/`: 15 of 18 fail, with no repo found and no patches made. Igniter expands a
  glob to an absolute path (`GlobEx.compile!(Path.expand(glob))`), and GlobEx's `*` skips a
  component starting with a dot unless `match_dot: true`. Run the gate from a checkout whose path
  has none.
- **`Igniter.create_new_file/4` with `on_exists: :skip` overwrites** a file Igniter has not read
  yet: it reads it, puts the new content over it, and writes that. The test project reads back
  `**/*.*`, so it hides this for every file but a dotfile. `write_rendered/3` checks
  `Igniter.exists?/2` first; use it, not `create_new_file/4`, for a file the developer owns.
- **A generated migration has to come after Oban's.** Both installers run in the same second; see
  `migration_timestamp/1`.
- **`mise.toml` is invisible to asdf**, which is why the template writes `.tool-versions`.
- **Release asset names are read by mise.** Its `github:` backend picks a binary by the OS and
  architecture words in `ehosctl_<target>`. A bare `x86` reads as 32-bit and a bare `arm` as armv7,
  which is why the targets are `*_x64` and `*_arm64`.
- **On Windows, a port's program always gets pipes.** `Ehosctl.Runner.streamed/5`, which runs
  the steps of `init` and the gates of `verify`, relies on its program keeping ehosctl's stdin, so
  that a question can be answered. That is one reason there is no Windows binary. The Linux
  binary may run in WSL 2, which nobody has tested (`docs/windows.md`).

## Trying a change end to end

```sh
cd packages/ehosctl
MIX_ENV=prod BURRITO_TARGET=macos_arm64 mix release --overwrite
cd "$(mktemp -d)"
EHOSCTL_TEMPLATE_SOURCE=path:<absolute path to packages/ehos_app> <path to the binary> init shop
cd shop && mix setup && mix precommit
```

CI runs the same path on macOS arm64 and x64 and on Linux x64 and arm64 (the `e2e` job in
`.github/workflows/ci.yml`), but only in the release run of `ehosctl`, on its merge commit, or when
started by hand (`gh workflow run CI --ref <branch>`), never on its own for a pull request (T-04,
T-34). A Linux binary can also be tried locally in Docker, since one Mac
builds all four targets.

A change to the installer alone needs no binary: follow `packages/ehos_app/README.md`, "Trying a
change". Do not use one `mix igniter.new … --install ehos_app@path:…`: it fails at
`mix deps.get`. The pinned `igniter_new` writes `{:igniter, "~> 0.6"}`, so the lock takes the
newest Igniter, and `ehos_app` requires one below 0.9. Like `init`, the README's steps narrow the
requirement to `template.ex`'s `@igniter` before they install `ehos_app`.
