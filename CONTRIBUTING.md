# Contributing to ehos-tools

People will judge this repository without having been in the room when it was built. Every rule
below exists so they can trust what they read: the code, the tests, and the reasons behind both. The
rules apply equally to people and to agents.

## Language

Everything is in English: code, identifiers, comments, commit messages, pull requests and
documentation.

## Send your first pull request

You do not need Claude Code to contribute. The maintainers use it, and the review gate in
`.claude/settings.json` applies only inside Claude Code. For a pull request from outside the team:

1. Run `mix check` in each package that you changed.
2. CI's `changelog` check names each package whose shipped code you changed. A change to the code
   of `ehos_platform` or `ehos_tunnel` is a change to `ehosctl` too. For each package that the
   check names, do one of these:
   - If its users see the change, add a changelog fragment with
     [changie](https://changie.dev): `changie new --projects <package>`.
   - Otherwise, write `No changelog (<package>, …): <why>` on a line of its own in the
     description.
3. Fill in each section of the pull request template.
4. In the section `## Review`, write what you checked. CI fails the pull request while this
   section is empty. The comment in that section names two reviews that only the maintainers run:
   replace it with your own text.

The rest of this page is the full set of rules, for the maintainers and for each larger change.

## Where things are

| Path | What |
| --- | --- |
| `packages/ehosctl/` | the CLI, a Mix project released as Burrito binaries |
| `packages/ehos_app/` | the template, a Mix project with an Igniter installer |
| `packages/ehos_design/` | the EmpoweredHouse design system, a Mix project of CSS, fonts, LiveView components and the layout of a mailed message: the template's default look, and the look of the EHOS console and `ehos_contract`'s dashboard |
| `packages/ehos_diagrams/` | the generator of EHOS's diagrams, a Mix project a repository takes in `:dev` and `:test`: it checks a hand-laid SVG source against the repository's vocabulary and writes it in `ehos_design`'s look ([T-21](docs/adr/0021-eh-os-s-diagram-generator-is-shared-as-ehos-diagrams-a-package-here-that-takes-its-vocabulary-and-ehos-design-from-its-host.md)) |
| `packages/ehos_tunnel/` | the data tunnel's wire, a Mix project eh-os's data gateway and tests and `ehosctl` take as a dependency: a session's P-256 key, the self-signed certificate a client presents, the protocol's words and numbers, and a client that carries a local port's connections to the gateway ([eh-os D-180](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0180-the-data-tunnel-s-wire-is-one-package-in-ehos-tools-ehos-tunnel-that-the-data-gateway-eh-os-s-tests-and-ehosctl-share.md)) |
| `packages/ehos_bus/` | an application's adapter to its bus proxy, a Mix project a generated project and eh-os's tests take as a dependency: `EhosBus`, an `EhosContract.Bus` over HTTP at `EHOS_BUS_URL`, tested by `EhosContract.Bus.Suite` against a proxy of its tests' own ([eh-os D-206](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0206-events-between-applications-travel-over-nats-jetstream-which-the-chart-installs-through-a-bus-proxy-of-each-application-s-own-that-holds-its-credential-and-checks-what-it-publishes.md), [eh-os D-210](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0210-an-application-s-adapter-talks-to-its-bus-proxy-in-json-over-http-under-v1-with-a-batch-to-publish-a-long-poll-per-durable-consumer-and-an-opaque-acknowledgement.md)) |
| `packages/ehos_release/` | the release of a component of eh-os, ehos-tools or ehos_contract through one pull request, a Mix project that the release's reusable workflows, `.github/workflows/ehos-release-open.yml`, `-merged.yml` and `-tag.yml`, run: it collects the changie fragments, computes the version, checks the pins into the three repositories, and checks a release's merge commit again before the workflow tags it. `.github/workflows/ehos-pins.yml` runs its check of the pins on a pull request ([T-34](docs/adr/0034-d-205-s-release-workflow-is-ehos-release-a-package-and-a-reusable-workflow-tagged-ehos-release-v-that-a-repository-calls-around-its-own-costly-checks.md)) |
| `packages/review/` | the review gate, a Mix project never released: `mix review record` marks a reviewed commit, a Claude Code hook refuses `gh pr create` without the mark, `mix review pull_request` checks in CI that a pull request's description records its review, `mix review.changelog` that a change leaves released changelog sections as they were, and `mix review.plugins` that a change to a plugin raises a version already tagged. It also hosts the repository's own diagrams: `mix review.diagrams` writes `docs/diagrams/*.svg` into `docs/img/` with `ehos_diagrams`. Its tests also keep the two plugins' copies of `pre-pr-review`'s procedure one, and those of `pull-request`'s description and template, which `.github/pull_request_template.md` and `ehos_app`'s template are copies of. The gate is `ehos_app`'s `EhosApp.Review`, the one every application has, which it depends on by path |
| `.claude/skills/`, `.claude/review.md` | skills for Claude Code: `sync-design-system` refreshes `ehos_design`'s tokens and components' stylesheets from Claude Design. `.claude/review.md` is this repository's part of `ehos-dev:pre-pr-review` |
| `packages/bench/` | the benchmark of the way of working, a Mix project never released: `mix bench run` runs a review procedure before and after a change, on a sample of cases from this repository's history (each a change whose review missed a defect that a later commit fixed), has a judge model score each report, and prints the `Benchmark:` line a pull request that changes the procedure carries, with what each side caught and the run's time, tokens and cost ([T-33](docs/adr/0033-one-way-of-working-for-ehos-s-repositories-and-its-applications-a-method-plugin-they-pull-plugins-by-domain-and-lessons-sent-to-their-owner.md)). It reads its cases and settings from the base branch, and runs with the author's own Claude credential, never in CI. How to run it and add a case: its `README.md` |
| `plugins/ehos-core/` | `ehos-core`, the way of working every EHOS repository and every application shares, beside the plugin of its domain ([T-33](docs/adr/0033-one-way-of-working-for-ehos-s-repositories-and-its-applications-a-method-plugin-they-pull-plugins-by-domain-and-lessons-sent-to-their-owner.md)): `plan` plans a piece of work by its outcome, the judge that shows it and what is expected, `red-team` attacks a plan or a decision record before it is approved, `retro` looks back on finished work and sends each lesson to whoever can fix it, keeping a private repository's code private, `changemap` maps someone else's pull request before it is reviewed, and `socratic-tutor`, from Jane Street's `agent_skills` under the MIT License kept beside it, teaches a topic when the user asks. Its agent `reader` only reads the files it is given: `red-team` and `changemap` start their subagents as it. Each skill reads the repository's own part (here, this file and `.claude/review.md`). Listed in all three marketplaces, so a repository takes it through the `ref` it already pins and enables it beside its domain plugin; released by a tag `ehos-core-vX.Y.Z` ("Versions and releases"). `pre-pr-review` and `pull-request` stay in both domain plugins until they move one at a time, each judged by the benchmark in `packages/bench` (#1507). `ehos_app`'s installer enables it in applications, from the `ehos-app` marketplace, and an application's part of `plan` is the `docs/planning.md` it writes |
| `plugins/ehos-app/`, `.claude-plugin/ehos-app.json` | `ehos-app`, the plugin every application `ehos_app` generates enables in its `.claude/settings.json`, at the tag `Mix.Tasks.EhosApp.Install` pins ([T-15](docs/adr/0015-an-application-s-skills-are-the-ehos-app-plugin-its-claude-code-settings-enable-not-copies-in-the-project.md)), from the marketplace `ehos-app` that `.claude-plugin/ehos-app.json` declares, a name of its own beside `ehos-tools` ([T-16](docs/adr/0016-applications-take-the-ehos-app-plugin-from-a-marketplace-of-its-own-name.md)): `ship`, `pre-pr-review`, `pull-request`, `review`, `elixir`, `elixir-anti-patterns-review`, `sample-data` and `golden-path`, the map of the steps from GitHub to a deployed application and of the pages of `ehosctl`'s commands, for working on an application, beside `ehos-core`, which plans a change and looks back on it. Released by a tag `ehos-app-vX.Y.Z` ("Versions and releases") |
| `plugins/ehos-dev/`, `.claude-plugin/` | `ehos-dev`, a Claude Code plugin in this repository's marketplace, with the skills eh-os, ehos-tools and ehos_contract share: `release` says how a changelog line is written and a component released, `stage-issue` how a planned piece of work is run through a GitHub issue, `pre-pr-review` how a change is reviewed before its pull request, `pull-request` how its description is written and it is opened, from the template every EHOS repository and application shares, `write-adr` how a decision record is written in eh-os and here, not in ehos_contract, which keeps dated amendments instead, `architecture` how eh-os's architecture pages are kept current with a change in any of the three, `elixir` how Elixir and its tests are written in the three, `elixir-anti-patterns-review` how their Elixir is reviewed for anti-patterns, `voice` how any text a person reads about EHOS is written, in the docs and the console: as technical documentation, with the sentence rules of ASD-STE100 and the words of the glossary of the component that owns each word, `diagrams` how a diagram in that documentation is drawn and generated with `ehos_diagrams`. All three enable it in `.claude/settings.json`, and Claude Code offers to install it from GitHub, at the tag their `ref` names, once the folder is trusted; a change to it is released by a tag `ehos-dev-vX.Y.Z` ("Versions and releases"). A machine without a GitHub SSH key sets `CLAUDE_CODE_PLUGIN_PREFER_HTTPS=1` |
| `packaging/homebrew/` | the draft Homebrew formula, which no tap holds yet. What is left before it is published: [`docs/spike.md`](docs/spike.md#not-done-yet), "Not done yet" |
| `packaging/acme-dns/` | acme-dns's image for amd64 and arm64, which its project publishes for amd64 alone; `.github/workflows/acme-dns.yml` builds it, scans both architectures and publishes it from `main`, for `ehos_platform`'s installer to pin by digest, `acme-dns-scan.yml` scans the pinned digest every week, Renovate (`.github/renovate.json5`, `renovate.yml`) opens the pull requests that move its pins (eh-os D-158, T-24), and `acme-dns-node.yml` runs acme-dns through the installer on k3s on an Ubuntu runner, whose resolver is a stub on `127.0.0.53`, on a pull request that changes acme-dns's manifest or how it is applied (T-25) |
| `docs/` | how `init` builds a project (`how-it-works.md`), the guides for a user (`golden-path.md`, `deploy-from-the-console.md`, `local-ehos.md`, `windows.md`), why the stack is what it is (`research.md`), the first spike (`spike.md`), and the decisions since (`adr/`, numbered `T-xx`) |

Each package builds, tests and versions on its own. Nothing at the root is a Mix project.

## Where the work is recorded

ehos-tools has no roadmap or plan of its own: its work is planned in EHOS's stages, in eh-os's
[ROADMAP.md](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/ROADMAP.md) and the stage's plan
in [docs/plans/](https://github.com/EmpoweredHouse/eh-os/tree/main/docs/plans). A step's status
lives in that plan's "Status / handoff" table, and nowhere here.

| Place | The question it answers | When it changes |
| --- | --- | --- |
| An eh-os stage's plan | Where is the stage, and which step is next? | When a step starts or ends, in eh-os |
| The eh-os step's issue | Why was the step done this way? Its decisions, for every repository it touches | While the step goes on |
| A GitHub issue here | What does this repository do for the step, or what did a review leave? In short for anyone, then the technical detail, scope, done when | While the work goes on; closed by the pull request that says `Closes #N` |
| `docs/adr/` (`T-xx`) | Why is ehos-tools built this way? A decision past the threshold in "Commits and pull requests" | When such a decision is made |
| A pull request | What changed in the code, how it was tested, what the review found | Once, when it is opened and as review comments are settled |
| A package's `CHANGELOG.md` | What changed for its user, version by version | In the pull request that changes what they see |

An issue here is one of three kinds. **The part of an eh-os step** that this repository does: its
first line names the step, "Part of EmpoweredHouse/eh-os#385 (Stage 7, step 15), which holds the
decisions". **A follow-up**, labelled `follow-up`: what a review here left, or a problem found while
doing other work. The `ehos-dev:triage-follow-ups` skill checks the open follow-ups against the
code, closes the ones already settled on a maintainer's go, and groups the rest into fixes. **An
issue of its own**, outside any step, such as a change to how the three repositories work together. A person outside
the team opens an issue, usually with one of the forms in `.github/ISSUE_TEMPLATE/` (a bug or a
feature), which labels it, and a maintainer turns it into one of the three kinds or closes
it. There are no milestones here; a step's issues here are linked from the eh-os step's issue.

## From an issue to `main`

1. **The step in eh-os's plan** says what it changes, this repository's part included. A part that
   needs more than the step's few lines gets an issue here, opened when the work starts. The
   `ehos-core:plan` skill writes the work's outcome, its judge and what is expected into each
   planned issue here, a step's part or an issue of its own. The issue's "Done when" is the
   judge. Work with no issue keeps the three in its pull request's description.
2. **A branch** `stage-<n>/<issue>-<short-name>` for a step's part (`stage-7/110-agreements`),
   `issue-<issue>/<short-name>` for an issue of its own, and `release/<component>-X.Y.Z` for a
   release, which the release workflow opens. Branches before 12 October 2026 also used
   the eh-os step's number (`stage-7/15-template-verify`).
3. **Commit subjects end with the issue**: `… (#110)` for an issue here, `… (eh-os#385)` when the
   only issue is eh-os's.
4. **Decisions go on the issue that holds them when they are made**: the eh-os step's, for a step's
   part; this repository's, for an issue of its own. One past the threshold gets its `T-xx` record
   first (`ehos-dev:write-adr`), or, when it is about EHOS itself, eh-os's `D-xx`.
5. **A pull request** whose first line is `Closes #N` on the one that finishes an issue here,
   `Part of #N` on earlier ones, and the eh-os step it belongs to:
   "Closes #110. Part of EmpoweredHouse/eh-os#371 (Stage 7, step 14)." A change that needs no issue
   says `No issue: <why>`.
6. **Before it is opened**, the author reviews it ("Commits and pull requests").
7. **When it is merged**, the issue gets a closing comment: what changed for a developer or an
   application, what showed it, what was left and where. The eh-os step's plan gets its ☑ in eh-os.
8. **When the eh-os stage closes**, nothing is written here: its evidence record, in eh-os, cites
   this repository's pull requests and runs from the issues' closing comments.

The `ehos-dev:stage-issue` skill is the same procedure for an assistant, with how an issue is
written; it reads this section and the one before it for what is this repository's.

`ehos-core:plan`, `ehos-core:red-team`, `ehos-core:retro` and `ehos-core:changemap` come from the
`ehos-core` plugin and read the same two sections. A red team's report on a plan or a decision
record is a comment on the issue it was made under, and the plan's "Red team" section or the
record's "More information" links it. The comment leaves out a finding that the skill keeps
private because it may be a security defect. This repository's part of a retro is as follows:

- **It runs** if a review of an issue of its own left a follow-up, or its plan changed course,
  when that issue closes. A step's part gets no retro here. eh-os runs one when the stage closes,
  and it reads the step's issue, which links the issues here. A maintainer can also run a retro
  over many closed issues at once.
- **It reads** the issue's outcome, judge and expected result, and its pull requests with the
  findings of their reviews. It also reads the follow-ups those reviews filed: the issues labelled
  `follow-up` that name the pull requests.
- **It keeps no record of lessons here.** A draft that waits stays in the report to the
  maintainer, never in a file here.
- **A lesson goes to its owner.** A lesson about a plugin of this repository is an issue here,
  labelled `lesson`. Until that label exists, its title starts with `Lesson:` instead. A lesson
  about a package of this repository is an ordinary issue here. A lesson about this repository's
  own rules (`AGENTS.md`, this file, `.claude/review.md`, `.claude/skills/`) is a pull request
  here. A lesson about ehos_contract is an issue there, and one about EHOS itself is an issue in
  eh-os.
- **This repository is public.** A defect that may be a security one is never an issue in a
  public repository:
  - A defect of ehos-tools goes through its private report, as `SECURITY.md` says.
  - A defect of ehos_contract goes through the private report of ehos_contract.
  - A defect of eh-os goes through the private report of eh-os.

  An assistant does not decide alone that a defect is not a security one: in doubt, it asks the
  user. Until the fix is released, no file, commit, issue or pull request description here names
  the defect. The fix is made in the private fork of its advisory.

  A defect that only an unmerged change has is fixed in that change. Before the author pushes the
  fix, they search the default branch, and the repository the code was copied from, for the same
  cause. If the defect is there too, it is kept private, as above, and the fix is not pushed here.
  The change then drops the part that has the defect, or waits until the private fix is released and
  is in this change. It does not say in public why. If the defect is not there, the pull request can
  name it once the fix is pushed. A credential that was pushed is fixed only once it is revoked.

## Code

How Elixir and its tests are written here is the `ehos-dev:elixir` skill's
([`plugins/ehos-dev/skills/elixir/`](plugins/ehos-dev/skills/elixir/SKILL.md)), for a person and an
assistant alike: its rules, numbered in its `SKILL.md`, and its references, which explain each with
an example. It holds them for eh-os and ehos_contract too, so they are not restated here. This
section and the next say what is this repository's own; where they differ from the skill, they win.

- **Formatting.** `mix format` is the style. Formatting is not discussed in review.
- **Docs.** The skill's rule 6, held by a package's own docs test (`Ehosctl.DocsTest` in
  `ehosctl`, `DocsTest` in `ehos_platform`, `ehos_tunnel`, `ehos_bus`, `ehos_release`, `review`,
  `ehos_design`, `ehos_diagrams` and `ehos_app`), which fails on a module, function or callback
  without its doc, and by the gates of the eight released packages, `ehosctl`, `ehos_platform`,
  `ehos_tunnel`, `ehos_bus`, `ehos_release`, `ehos_design`, `ehos_diagrams` and `ehos_app`, which build their ExDoc reference with
  warnings as errors (doctests run); `review`, never released, has none to build. Each package
  carries a copy of that test, since sharing one would make a package depend on another for its
  tests alone (ehos-tools#506).
- **Libraries.** Use the standard, community-proven library or tool for a job instead of writing
  one. Look for it first (hex.pm, the tool's documentation, the Elixir forum) and check its current
  version rather than relying on memory. Anything hand-rolled says in the pull request why no
  existing library fits.
- **Behaviour-driven**
  ([T-20](docs/adr/0020-code-in-ehos-tools-and-the-applications-it-generates-is-behaviour-driven-with-hammox-mocks.md)).
  A way out, and any module whose callers' tests should not run it, is a behaviour with its
  implementation beside it, mocked with Hammox: the skill's rules 1 to 4, in a CLI's and a
  library's form of the rule the template gives applications
  ([behaviours](plugins/ehos-app/skills/elixir/references/behaviours.md)). Here:
  - **`ehosctl` is the CLI**, choosing at compile time: `config/dev.exs` and `config/prod.exs`
    name `XImpl`, `config/test.exs` the mock. Its real implementations that choose among real
    backends at run time are `Ehosctl.SystemKeychainImpl` (macOS's keychain, or Linux's Secret
    Service where `secret-tool` is installed), `Ehosctl.TokenStore` (the keychain or a file, from
    `EHOSCTL_TOKEN_STORE`, T-08) and `Ehosctl.Credentials` (the GitHub Actions exchange when
    `EHOSCTL_URL` names the installation, T-18).
  - **`ehos_platform`, `ehos_tunnel`, `ehos_bus`, `ehos_app` and `ehos_design` are libraries**,
    choosing in `opts`. `ehos_tunnel`'s `EhosTunnel.Client` is the behaviour a caller's tests mock; its
    `EhosTunnel.ClientImpl` is tested against a gateway on a local port. `ehos_bus`'s
    `EhosBus.ProxyImpl` is tested against a proxy on a local port, which `EhosBus` reaches through
    its `:proxy` option.
    `ehos_platform`'s `:progress` is a function the caller gives, not a way out.
  - **The implementations at the bottom** are tested against something local, not through
    `Hammox.Protect`: `Ehosctl.HTTPImpl` against sockets of its own test's, and
    `Ehosctl.SignInImpl`, whose requests oidcc sends with its own HTTP client, against a fake
    provider on a local port (`Ehosctl.FakeIssuer`); every other test signs in and calls EHOS
    through their mocks.
  - **Code written before this rule** moves to it package by package, each package in a pull
    request of its own; until its package moves, it is not a finding, even in a change that touches
    it. `ehosctl` reads the process environment through `Ehosctl.SystemEnv`, runs programs through
    `Ehosctl.Runner`, asks the system through `Ehosctl.OS`, reads the time and waits through
    `Ehosctl.Clock`, reads what is typed through `Ehosctl.Terminal`, opens a page through
    `Ehosctl.Browser` and finds the system's keychain through `Ehosctl.SystemKeychain`; what it
    prints is written with `IO`, and a test captures it. `ehos_platform` has moved: it reads the
    environment and the home directory through `EhosPlatform.Env`, and expands a path from `~/`
    with `EhosPlatform.Env.expand/2`, not `Path.expand/1`. `review` runs git through `Review.Git`.
    `ehos_design` and `ehos_diagrams` reach no way out. `ehos_app` has not moved.
  - **One conventions test holds every package but `ehos_app` to it**: `EhosTools.ConventionsCase`,
    in the repository's `test/support/`. Each package compiles it in `test` only, through its
    `elixirc_paths(:test)`, and uses it in its own `conventions_test.exs` with its application. The
    test reads each compiled module of the package's `lib/`. It fails on a module that runs a
    program, calls the network, or reads the environment, the home directory, the terminal or the
    clock, or waits, in a function or in a module attribute (which does so while the package
    compiles, ehos-tools#697), unless the module is an `XImpl` of its `X`. A module that has to do
    so anyway goes in the test's `allowed:` list, with its reason beside it. The test also fails on
    a module in that list that does none of these things any more, or that is an `XImpl` of its
    `X`, which needs no place there (ehos-tools#690, ehos-tools#698).
- **Flat control flow**, the skill's rule 5. Code that predates the rule is flattened package by
  package; until its package is, flatten the function you change.
- **Moduledocs and comments cite what outlives the work**, as the skill's style says: a moduledoc
  one or two decision records and no issue, a comment the issue that explains the code beside it.
  Name an issue with its repository (`ehos-tools#505`, `eh-os#355`), since ehos_platform's code is
  read from eh-os too, where a bare `#505` means another issue. A template's rule for applications
  allows a platform decision but no task id, since their task ids live outside their repositories;
  here, the issues are the record ("Where the work is recorded").
- **Entry points.** Mix is the only entry point: aliases and Mix tasks, written in Elixir and tested
  like the rest. No Makefile, no shell scripts.
- **Paths.** Nothing committed refers to a local path. Other repositories are linked by their
  GitHub URL.

## The template

- **Idempotent.** Running the installer twice changes nothing, and a test pins it.
- **Compose.** A dependency that ships its own installer is installed through it (Oban is). Its
  config is not copied here.
- **Intent, never infrastructure.** What the template writes about EHOS follows the EHOS
  specification. `ehos.yaml` states what an application needs, never how it is provided. Anything
  EHOS has not decided yet is marked as a guess in the generated file and listed in `docs/spike.md`.
- **Upgrades.** A project from an earlier version is brought along by running the installer again
  ([T-02](docs/adr/0002-a-project-takes-a-later-ehos-app-by-running-the-installer-again.md)). A
  change to what an existing project should have works on one an earlier version made, and has a
  test that starts from such a project. `mix igniter.upgrade ehos_app` runs no step of its own.
- **What asks something of code** is given to a new project, and a project made before is told
  how to adopt it: Credo, `test/conventions_test.exs` and Boundary, which its code may already
  break. A check that a line of a doc satisfies, such as `test/callback_docs_test.exs`, goes to
  both, with a notice there.

## Tests

The skill's rule 7 and its [tests](plugins/ehos-dev/skills/elixir/references/testing.md) say how a
test is written: Hammox's mocks, its name, its layout, `==` on the whole answer, `async`. Here:

- **A generated file** is asserted on the lines the test is about.
- **Tests written before these rules** move with their area, as code does.
- **A rewritten test** keeps each check that a thing is not there. A test that compares only the
  line the installer changes misses what the installer adds beside it.
- **Installer tests** run on `Igniter.Test.phx_test_project/1` and assert the files and patches it
  produces.
- **CLI tests** replace the command runner and read the steps a command would run. No test starts
  mise, Mix or the network.
- **What `ehosctl` prints for a person** keeps the shapes of
  [T-60](docs/adr/0060-every-ehosctl-command-answers-in-t-28-s-shapes-a-record-in-fields-a-command-to-run-under-next-and-text-is-for-people.md).
  A test runs a command through `ehosctl/2` (`packages/ehosctl/test/support/case.ex`), which fails
  when the text breaks a rule of `Ehosctl.Shapes`. `Ehosctl.CommandTest` fails a command that no
  test runs that way. `Ehosctl.ConventionsTest` fails a module that builds the text by hand, with
  `String.pad_trailing/2` or `IO.puts`. A command to run goes under `Next:`, an error's
  `What to do:` or, with `Output.commands/2`, a sentence of its own, such as a warning's, and
  `Output.mentioned/2` writes a command that a sentence only refers to. Each
  check lists its exemptions for good, each with its reason: a new command has none.
- **Beyond the suite.** An end-to-end run, from the binary to a generated project passing
  `mix precommit`, is how a change to `ehosctl` or `ehos_app` is verified. `AGENTS.md` has the commands.
  Its result goes into the pull request.
- **Flakiness.** A flaky test is a failing test.

## The gate

`mix check`, in each package:

- `mix hex.audit`, first and as a process of its own, which fails on a dependency in `mix.lock`
  that is retired or has a security advisory (it needs the network);
- the formatting check;
- compilation with warnings as errors;
- Credo, strict, with the repository's `.credo.exs`, named with `--config-file`;
- the tests, with warnings as errors, so a warning in a test file fails too;
- Dialyzer, in the test environment like the rest, whose PLTs live in the package's
  `_build/plts`; with `--force-check` in a package with a path dependency (`ehosctl`, `review`),
  since dialyxir judges a PLT current by `mix.lock`, which does not name one;
- in `ehosctl`, `ehos_platform`, `ehos_tunnel`, `ehos_bus`, `ehos_release`, `ehos_design`,
  `ehos_diagrams` and `ehos_app`, the documentation, built with
  ExDoc with warnings as errors.

Every package runs the audit, Credo, the tests' warnings and Dialyzer. An advisory on a
dependency that has no fixed release and does not reach what the package ships is acknowledged in
its `mix.exs` (`hex: [ignore_advisories: [...]]`), with why beside it, and goes when a fix does.

It passes before every commit and every pull request. Check its own exit code, not the exit code of
a pipe after it.

## CI

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) runs on every pull request, on a push to
`main` only when a `mix.lock` or a `.tool-versions` changes, to save the caches pull requests
restore, and in the release run of every component, on the release's merge commit
(`release-pull-request.yml`, below). A pull request checks only the packages it touches, and
trying the binaries end to end waits for a release of `ehosctl`
([T-04](docs/adr/0004-ci-runs-only-what-a-change-or-a-release-needs.md),
[T-34](docs/adr/0034-d-205-s-release-workflow-is-ehos-release-a-package-and-a-reusable-workflow-tagged-ehos-release-v-that-a-repository-calls-around-its-own-costly-checks.md)).
T-04 made `e2e` wait for a release because a macOS runner cost ten times as much as a Linux one
on a private repository. This repository is public, and GitHub does not bill the standard hosted
runners `ci.yml` uses, but `e2e` still waits, for the time it takes
([T-46](docs/adr/0046-on-a-public-repository-e2e-still-waits-for-a-release-because-of-the-time-it-takes-not-its-cost.md)):
on macOS x64, the slowest, it took 15 to 37 minutes. That job takes PostgreSQL from
Postgres.app, because Homebrew compiles it there, which took 42 to 62 minutes
([#1899](https://github.com/EmpoweredHouse/ehos-tools/issues/1899)).
A pull request that changes what goes into a binary (`packages/ehosctl`'s `lib/`, `config/`,
`rel/`, `priv/`, `mix.exs`, `mix.lock` or `.tool-versions`, `packages/ehos_platform`'s `lib/`,
`priv/` or `mix.exs` and `packages/ehos_tunnel`'s `lib/` or `mix.exs`, which it compiles in, the
stylesheets and fonts of `ehos_design` its sign-in page inlines, or `ci.yml`) builds them, on
Linux alone; `Ehosctl.BuildPathsTest` holds that list, in `ci.yml`, to the one the `changelog`
check reads. To try them end to end on a branch before a release, start CI by hand, which takes
write access to the repository:
`gh workflow run CI --ref <branch>`, or "Run workflow" in the Actions tab. Do it for a change to
how `init` runs or to what the template generates. In a release run, every job checks out the
release's commit, and nothing is restored from a cache into what it builds and tests. Each job
proves one thing:

| Job | Proves |
| --- | --- |
| `changes` | nothing: it lists the packages a pull request touches, counting the files outside a package that its tests read (the list is in `ci.yml`). Anything but a pull request lists them all |
| `check` | `mix check` passes in every package `changes` lists, under each package's own `.tool-versions`, on the versions its `mix.lock` holds: a lock that is out of date fails. For `ehos_design`, with Node and the Chromium Playwright installs (`mix browser.setup`), for its browser test. For `ehos_app`, `mix check.static` passes: the gate without the tests, which `test-ehos-app` runs |
| `test-ehos-app` | when `changes` lists `ehos_app`: the tests of its `mix check` pass. 6 jobs, `test (ehos_app, 1/6)` to `test (ehos_app, 6/6)`, each run one part of `mix test --partitions 6`. With the tests in 1 job, `check (ehos_app)` took up to 24 minutes |
| `build` | in a release run, a run started by hand, or a pull request that changes what goes into a binary: Linux builds all four binaries in one job (Burrito cross-compiles with Zig, macOS included), on the versions `mix.lock` holds, and `mix ehosctl.release_file` writes their `release.json`. In the release run of `ehosctl`, the binaries are built as a release's (`EHOSCTL_RELEASE`), of the release's commit (`EHOSCTL_COMMIT`) |
| `e2e` | after `build`, in the release run of `ehosctl` or a run started by hand only: on macOS arm64, macOS x64, Linux x64 and Linux arm64, the binary built for it runs `ehosctl init shop` with only mise installed, and the generated project passes `mix ecto.setup` and `mix precommit` against PostgreSQL |
| `e2e-local` | after `build`, when `e2e` runs, on Linux x64: the binary runs `ehosctl local` from `up` to `down` with the newest release of EHOS. Its ports are bound to the computer alone, a `GHCR_TOKEN` in the environment reaches nothing in the cluster, the cluster waits for `start` after a restart of Docker, `start` refuses another container that holds the node's address and stops the cluster's own one that holds it, and `~/.kube/config` stays as it was |
| `pins` | on a pull request: `ehos-pins.yml`, below |
| `ci-passed` | every job above that ran passed: none failed or was cancelled, and a job its `if` skipped counts as passed. The protection of `main` requires its check `CI passed`, `changelog`, `review section`, and `Markdown` and `Links` of `docs.yml`, below. It cannot require `check` and `test-ehos-app`: they run, each under its package's name, only for the packages a pull request touches. In a release run, a job the release needs also fails it when it was skipped, since the caller sees only this workflow's result |

[`.github/workflows/review.yml`](.github/workflows/review.yml) runs one more job on every pull
request, and again whenever its description is edited, so that an edit does not run the whole of
CI:

| Job | Proves |
| --- | --- |
| `review section` | the description has a `## Review` section with something in it ([T-03](docs/adr/0003-ci-checks-that-a-pull-request-records-its-authors-review.md)); re-running a failed run reads the description it had, so edit the description instead |

[`.github/workflows/changelog.yml`](.github/workflows/changelog.yml) does the same for the
changelog, on every pull request and every edit of its description, and on every push to `main`:

| Job | Proves |
| --- | --- |
| `changelog` | for each of `ehosctl`, `ehos_app`, `ehos_design`, `ehos_diagrams`, `ehos_platform`, `ehos_tunnel`, `ehos_bus` and `ehos_release` whose shipped code the pull request changes (for `ehosctl`, what goes into the binary, as `build` reads it: its `lib/`, `config/`, `rel/`, `priv/`, `mix.exs`, `mix.lock` and `.tool-versions`, `ehos_platform`'s `lib/`, `priv/` and `mix.exs`, `ehos_tunnel`'s `lib/` and `mix.exs`, the files of `ehos_design` its sign-in page inlines, and `.github/workflows/ehos-service.yml`, which its tag releases; for `ehos_release`, also its `mix.lock` and `.tool-versions`, the root `.tool-versions`, which gives its Erlang and Elixir, and the release's three stages, `.github/workflows/ehos-release-*.yml`, and `ehos-pins.yml`, which its tag releases and which run it; for the others, their `lib/`, `priv/` and `mix.exs`), the pull request adds or changes a changie fragment in `.changes/unreleased/` whose `project` is that package, or the description has a line `No changelog (<package>, …): <why>` that names it; every package without one is named. A line `No changelog: <why>`, which names no package, passes only when one package is missing, so a reason for one package does not pass another. A change to `ehos_platform` or `ehos_tunnel` is `ehosctl`'s too: a fragment of each, or a line that names both, such as `No changelog (ehosctl, ehos_platform):`. A release of either one covers `ehosctl` when the version line of its `mix.exs` is all it changes there. And no released version's notes change, in a `packages/*/CHANGELOG.md` or a `.changes/<package>/X.Y.Z.md`, and no section is added above a changelog's released ones, unless the change is that package's release, which sets in `mix.exs` a version above every one released before it, and adds its section above the others (`mix review.changelog`, [#585](https://github.com/EmpoweredHouse/ehos-tools/issues/585)). Both read the pull request's merge commit against its base, what merging would make. On a push to `main`, only the released notes are checked, each commit the push adds against its first parent, which catches a release merged after a pull request's last run. A pull request that means to change released notes, such as one repairing them, fails too, and is merged over the failure with the reason in its description. And a commit that changes a plugin in `plugins/` fails when the version in its `plugin.json` already has the tag `<plugin>-v<version>`, unless the plugin is as the tag has it (`mix review.plugins`), on a pull request and on each commit a push to `main` adds; the checkout fetches the tags for it |

[`.github/workflows/docs.yml`](.github/workflows/docs.yml) checks the pages that people read, on
every pull request. It reads the READMEs, the files of the community, the guides in `docs/` and the
pages in the `docs/` of each package. It leaves out the decision records, which are not edited
after they are accepted, the plugins, which change only under a new version, and the changelogs,
which only a release writes. The protection of `main` requires both of its checks, `Markdown` and
`Links`. So they have no path filter: a required check that a filter skips never reports, and the
pull request cannot merge. Both take about 20 seconds:

| Job | Proves |
| --- | --- |
| `Markdown` | the pages pass markdownlint-cli2 with [`.markdownlint-cli2.jsonc`](.markdownlint-cli2.jsonc). Run it locally with `npx markdownlint-cli2` |
| `Links` | each link and each `#fragment` in the pages resolves, as [`lychee.toml`](lychee.toml) says. A link passes when its site answers 429, too many requests, or 502, 503 or 504, which a site answers while it is down. A request that times out or loses its connection gets up to 4 more tries, after 2, 4, 8 and 16 seconds. Any other failure fails `Links` at once, also a site that refuses the connection or a name that DNS does not find. If that site is down for a short time, run the job again. If the page is gone, change or remove the link. Run it locally with `lychee --include-fragments '*.md' 'docs/*.md' 'packages/*/*.md' 'packages/*/docs/**/*.md'` |

[`.github/workflows/release-ehosctl.yml`](.github/workflows/release-ehosctl.yml) publishes
`ehosctl` on its tag `vX.Y.Z`, which the release workflow makes. It builds and tests nothing:

| Job | Proves |
| --- | --- |
| `release` | the tag is of the form `vX.Y.Z`, annotated, names a commit on `main`, and its message names a run, `ehos-release: run <id>`, of this repository's `release-pull-request.yml`, from a push or a dispatch, whose `build` and four `e2e` jobs passed. It takes that run's binaries, and checks that `release.json` names the tag's commit and that the binaries say the tag's version. It takes the version's section of `packages/ehosctl/CHANGELOG.md`, and writes the notes and `release.json` into its summary, with a read-only token |
| `publish` | in the environment `release`: the binaries of the same run, `SHA256SUMS` and `release.json` are published as a GitHub release whose notes are the section `release` took, marked latest when it is the highest `v*` version. The one job whose token may write to the repository, and it compiles and runs nothing |
| `install` | after `publish`: on each of the four platforms, `mise use -g github:EmpoweredHouse/ehos-tools@<version>` installs that release and `ehosctl --version` prints it |

A tag made by hand, whose message names no such run, publishes nothing. The run's artifact lasts 7
days.

[`.github/workflows/release-package.yml`](.github/workflows/release-package.yml) releases
`ehos_app`, `ehos_design`, `ehos_diagrams`, `ehos_platform`, `ehos_tunnel`, `ehos_bus` and `ehos_release`, on a tag `<package>-v*`, or started
by hand with a package and a commit or branch of `main` (`-f package=ehos_app -f ref=main`):

| Job | Proves |
| --- | --- |
| `Prepare` | the commit is on `main`, and `mix <package>.release_file` writes its `release.json`; the package's `CHANGELOG.md` has a section that is not empty, for the version in its `mix.exs`. On a tag, also that the tag names the run's commit and is the version in the package's `mix.exs`. It writes the notes and `release.json` into its summary, with a read-only token |
| `Publish` | on a tag only, in the environment `release`: the GitHub release, never marked latest, with the section as its notes and `release.json`. The one job whose token may write, and it runs nothing but `gh` |

The environment `release` lets a job deploy only from the tags it lists, one pattern per released
package (`ehos_app-v*`, `ehos_design-v*`, `ehos_diagrams-v*`, `ehos_platform-v*`, `ehos_tunnel-v*`,
`ehos_release-v*`, and `v*` for `ehosctl`; `ehos_bus-v*` goes in before its first tag). A new package released here needs its pattern there
before its first tag, in the repository's settings, "Environments", `release`, and in the two tag
rulesets, "Only admins create release tags" and "Release tags stay what they were". Without it `Publish` fails before its first step
and publishes nothing; once the pattern is added, re-run the failed job on the same tag
(`gh run rerun <run> --failed`), and leave the tag where it is.

The release's three stages,
[`.github/workflows/ehos-release-open.yml`](.github/workflows/ehos-release-open.yml),
[`ehos-release-merged.yml`](.github/workflows/ehos-release-merged.yml) and
[`ehos-release-tag.yml`](.github/workflows/ehos-release-tag.yml), and
[`.github/workflows/ehos-pins.yml`](.github/workflows/ehos-pins.yml) are reusable workflows for
eh-os, ehos_contract and this repository to call, which `ehos_release`'s tag releases
([`packages/ehos_release`](packages/ehos_release/README.md)). This repository calls its own
copies: [`release-pull-request.yml`](.github/workflows/release-pull-request.yml) calls the three
stages, and `ci.yml` calls `ehos-pins.yml` on a pull request. Each stage is a workflow of its own,
so that a run draws the jobs of the stages it ran alone (T-43). A run shows each job as
`<stage> / <job>`:

| Job | Proves |
| --- | --- |
| `open / collect` | from `main`: `mix ehos_release.open` collects the component's fragments, checks its pins and workflows, computes the version and writes the release's patch and description, with no key |
| `open / pull request` | in the environment `release-app`: the patch changes the component's changelogs, version files and `.changes/` alone, and the release branch does not exist; then it pushes `release/<component>-X.Y.Z` and opens its pull request with the release App's token. It runs only a checkout, the artifact's download, `git`, `gh`, `jq` and the token action |
| `merged / find the release` | whether the commit is a release pull request's merge, and which component and version |
| `merged / check the merge commit` | for a release's merge: `mix ehos_release.merged` checks who merged it, what it changed, the fragments left, the pins and the workflows |
| `merged / verdict` | what the caller's checks wait for: `refused` is empty only when the check passed |
| `tag / tag` | when nothing was refused and the caller's checks passed, in the environment `release-app`: through the API, an administrator merged the release's one commit into `main`, it changed its files alone, and the commit is on `main`; then it creates the annotated tag with the App's token. It runs only `gh`, `jq` and the token action |
| `tag / refused` | when the stage `tag` does not tag: an issue that says why, with the job's own token |

`release-pull-request.yml` runs on a dispatch on `main` and on every push to `main`, and is the one
workflow that passes the release App's secrets:

| Job | Proves |
| --- | --- |
| `open` | started by hand with the action `open` and a component (and a `version` above the one the fragments give): the stage `open` |
| `merged` | on a push to `main`, or started by hand with the action `tag` and a merge commit: the stage `merged`. On a push that is no release's merge, every job after it is skipped |
| `merged-fails` | when `merged` fails or reaches its time limit before it decides on the commit: an issue that names the commit and the run, or a comment on the open one that a workflow opened, with the job's own token |
| `checks` | for a release's merge that `merged` did not refuse: `ci.yml` on the merge commit, with `e2e` for `ehosctl` |
| `tag` | after `checks`, whatever it ended as, when `merged` found a release and decided on it: the stage `tag`, which tags the merge commit when nothing was refused and `checks` passed, and otherwise opens an issue |

`ehos-pins.yml` has one job, `pins`: on a pull request, `mix ehos_release.pins` finds that every pin
the pull request adds or moves names a commit its producer's `main` contains. It holds no key.

`e2e` fetches `ehos_contract` and `ehos_design` from GitHub, from `ehos_contract` and from this
repository. Both are public, so CI reads them with no token, and no job on a pull request reads a
secret. Keep the key of a GitHub App in an environment that only `main` may use, and never in a
repository secret: a branch can add a workflow that prints any repository secret.
`WorkflowSecretsTest`, in `packages/review`, fails if a workflow names the key of *ehos-tools CI*,
`EHOS_CI_APP_ID` or `EHOS_CI_APP_PRIVATE_KEY` (#1169). `ReleaseWorkflowTest`, beside it, fails if
a workflow but `release-pull-request.yml`, `ehos-release-open.yml`, `ehos-release-tag.yml` and
`ehosctl-pin.yml` (T-51) names the release App's secrets `RELEASE_APP_CLIENT_ID` and `RELEASE_APP_PRIVATE_KEY` or the environment
`release-app`, if a stage's workflow holds a job of another stage, or if a job that names that
environment runs more than a checkout, the artifact's download, `git`, `gh`, `jq` and
the token action. How a
repository sets up the App, `release-app` and its rulesets:
[`packages/ehos_release/docs/set-up-a-repository.md`](packages/ehos_release/docs/set-up-a-repository.md). `e2e` caches only Hex's downloads: Erlang,
Elixir and the generator's archives are installed from nothing on every run, because that is what a
developer's first `init` does. Every job has a `timeout-minutes`; raise it in `ci.yml` if a job
legitimately grows past it.

Renovate runs from `.github/workflows/renovate.yml` every Monday, and by hand
(`gh workflow run Renovate`), under a second GitHub App, *ehos-tools Renovate*, installed on this
repository alone with write access to its contents, pull requests, issues, workflows and commit
statuses, and read access to its Dependabot alerts
([T-24](docs/adr/0024-acme-dns-s-image-is-kept-current-by-renovate-run-in-a-workflow-of-ehos-tools-under-a-github-app-of-its-own.md)).
Its Client ID and private key are the secrets `RENOVATE_APP_CLIENT_ID` and
`RENOVATE_APP_PRIVATE_KEY` of the `renovate` environment, whose deployment branches are `main`
alone. Set it up in this order: create the environment, limit its deployment branches to `main`,
then add the two secrets. GitHub creates an environment a workflow names with no limit, and a
secret added before the limit can be read from any branch. It is not *ehos-tools CI*, whose key stays read-only. `.github/renovate.json5`
reads every third-party pin but Mix's: acme-dns's image and the installer's pin of it, every
workflow's actions, the toolchains in `.tool-versions`, changie, the browser test's Playwright,
`Ehosctl.Template`'s pins, ehos_contract's in `ehos_app`'s `priv/pins.json`, and the mise that
the generated CI and review workflows name. It does not read the actions in those two
([#1334](https://github.com/EmpoweredHouse/ehos-tools/issues/1334)). mise releases almost every
day, so Renovate only lists a newer one on its Dependency Dashboard. Ask for its pull request there
before a release of `ehos_app`, and when mise fixes a security defect
([T-41](docs/adr/0041-renovate-moves-every-third-party-pin-of-ehos-tools-but-mix-whose-manager-waits-until-main-requires-an-approving-review.md)).
Its Mix manager stays off while `main` requires no approving review: it would run a new release's
code next to the App's token. Renovate keeps a Dependency Dashboard issue listing what it found.
Try a change to a manager with a local lookup (`renovate --platform=local --dry-run=lookup`)
against the files it reads. Then read every file that holds the same pin. Without these steps, a
change to the managers made these errors:

- A pattern for `.tool-versions` matched `changie = ` in `mise.toml`.
- Hex's versioning wrote `== 1.8.17` for a bare version.
- Elixir lost its `-otp-28`.
- The template's pins left the table of `docs/commands/init.md` behind, which
  `Ehosctl.TemplateTest` holds equal.

One copy of a pin is a lock that Renovate cannot move. `ehos_app`'s tests build their projects
with the `phx_new` that `packages/ehos_app/mix.lock` holds, and `Ehosctl.TemplateTest` holds that
version equal to `@phx_new` in `Ehosctl.Template`. A lock's checksums need `mix`, so the pull
request that moves `phx_new` says how to move the lock:

1. In `packages/ehos_app/mix.exs`, require `== <version>` for `phx_new`.
2. Run `mix deps.update phx_new` in `packages/ehos_app`.
3. Require `~> <version>` again.
4. Compare the `home.html.heex` of the old and the new `phx_new` from Hex. If the page is the
   same, set the last version of the range to the new version in the comment above
   `@phoenix_home_pages` in `ehos_app.install.ex`. Do the same in the welcome page's row of
   `packages/ehos_app/README.md`. If the page changed, add its hash to `@phoenix_home_pages`.
   Then say in that comment and that row which versions write each page.
5. Do the same for the header of `Layouts.app/1` in `layouts.ex` and for `logo.svg`. Their hashes
   are `@phoenix_headers` and `@phoenix_logos` in `ehos_app.install.ex`. The range is in the
   comment above `@phoenix_headers`, and in "The header" of `packages/ehos_app/docs/installer.md`.

The pull request needs a fragment of `ehosctl`. It needs one of `ehos_app` only when a hash was
added. Otherwise its description has the line `No changelog (ehos_app): <why>`.

## Commits and pull requests

- A commit message is a short imperative sentence that says what changes for a reader, with a body
  explaining why when that is not obvious.
- One logical change per pull request. Its description follows the template that every EHOS
  repository and application shares (`.github/pull_request_template.md`), from the top down: in
  short, in plain words, the problem, the fix, how and the benefit; one example before and after;
  the risks and what a user must do; then what changed in the code, why, how it was tested and
  what the review found. The `ehos-dev:pull-request` skill writes it and opens the pull request,
  with this repository's part in `.claude/review.md`, "The pull request".
- **Reviewed by its author first.** Before a pull request is opened, its change goes through two
  reviews, one for correctness and one for security and performance, and what they find is fixed,
  answered or filed as a `follow-up` issue (the `ehos-dev:pre-pr-review` skill, with this
  repository's part in `.claude/review.md`). The pull request
  lists the findings and what became of each, except one that may be a security defect and that
  the skill's procedure keeps private. `mix review record`, in `packages/review`, marks the
  reviewed commit; a Claude Code hook (`.claude/settings.json`) refuses `gh pr create` from a
  commit without the mark, and any new commit needs a new review. The description's `## Review`
  section (the pull request template has it) says what the reviews found, or that the change is
  documentation alone. Where the pull request lands, CI's `review section` check fails while
  that section is missing or holds nothing but comments, code and Markdown's structure; what it
  says is for whoever reads the pull request to judge.
  A contributor outside the team, without Claude Code, does not run the two reviews or
  `mix review record`: the `## Review` section says what they checked. A maintainer runs the two
  reviews on the pull request's commits before it merges.
- **A fork's pull request runs the same CI as a branch here.** CI reads no secret on a pull
  request, so a fork's pull request gets every check a branch gets, and `CI passed` means the same
  for both. GitHub gives a fork's run a read-only `github.token`. A pull request runs the
  workflows that it changes, so a change to `.github/workflows/` can make its own checks pass. A
  fork's change to `.github/workflows/` merges only after a maintainer has read it.
  A run in this repository is not a fork's run: its workflows can ask for a `github.token` that
  writes releases. So a maintainer pushes a fork's commit to a branch here, or starts a run on it
  (`gh workflow run CI --ref <branch>`, for `build` and `e2e`), only after reading the whole change
  at that commit, `.github/`, every `mix.exs` and the tests first. A fork's commit that changes
  `.github/workflows/` is never pushed here.
- **Decisions are recorded.** A choice that would cost more than a day to reverse, or where a
  reasonable engineer could have chosen differently, gets a record in `docs/adr/` before the code
  that depends on it merges (the `ehos-dev:write-adr` skill, with this repository's part in
  `docs/adr/README.md`). A decision about EHOS itself is EHOS's,
  in [eh-os](https://github.com/EmpoweredHouse/eh-os/tree/main/docs/adr).
- `main` is always releasable. Work happens on branches.

## Versions and releases

eh-os, ehos-tools and ehos_contract release the same way, as eh-os's
[D-91](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0091-every-component-releases-the-same-way-and-says-which-interfaces-it-produces-and-accepts.md)
decided and [releases](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/releases.md)
describes. The `ehos-dev:release` skill says how to apply it.

- **Versions.** `ehosctl`, `ehos_app`, `ehos_design`, `ehos_diagrams`, `ehos_platform`, `ehos_tunnel`, `ehos_bus` and `ehos_release` each follow
  [Semantic Versioning](https://semver.org/spec/v2.0.0.html). Before 1.0.0, any minor version may
  break what the one before it offered. `main` keeps each package's last released version, and
  the commit tells a build apart ([eh-os D-205](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0205-a-release-is-one-pull-request-a-workflow-opens-from-changelog-fragments-and-tags-on-its-merge-main-keeps-the-last-released-version-and-a-component-pins-another-by-a-commit.md)).
  Only a release's pull request, which the release workflow opens, sets a new version: a feature's
  pull request never changes one. `packages/review` is never released.
- **A fragment for every change a user can see.** The pull request that makes the change adds a
  changie fragment of the package: `changie new --projects <package>` asks for the kind, the line,
  whether it breaks something (`Breaking`), and the issue it belongs to (`Issue`,
  `EmpoweredHouse/<repository>#<number>`). changie is pinned in the root `mise.toml`. A change to
  `ehos_platform` or `ehos_tunnel` that `ehosctl` ships names both projects. A pull request
  without one says why on a line of its description, `No changelog (<package>): <why>`, and the
  `changelog` check fails it otherwise. The line names each package it answers for; a line with no
  name answers only when one package needs a fragment.
  A user of `ehosctl` sees what goes into its binary, the files CI's `build` filter lists, and one
  of the other packages its `lib/`, `priv/` and `mix.exs`; tests, docs and CI are not seen. The
  `ehos-dev:changelog` skill says how to write the line, for one package and for more.
- **The changelog** is written by a release alone, from the fragments: `changie batch` writes
  `.changes/<package>/X.Y.Z.md`, and `changie merge` writes `CHANGELOG.md` from those files and
  `.changes/header.tpl.md`. Never edit either by hand: the `changelog` check fails a change to a
  released section, in either file, or a section added above the released ones. One exception is
  the revert of a release that no tag names ("A release that was merged and not tagged"). The format is
  [Keep a Changelog 1.1.0](https://keepachangelog.com/en/1.1.0/), with its six kinds. A breaking
  line starts with `**Breaking:**`, and each line ends with its issue. A release's section becomes
  its GitHub release's notes, so a line links another file by its GitHub URL, not by a relative
  path.
- **Releases.** Each tag publishes a GitHub release whose notes are the version's section, and
  which carries `release.json` (schema `ehos.release/v1`), written from the package's code:
  `vX.Y.Z` for `ehosctl`, with its binaries and `SHA256SUMS` (`release-ehosctl.yml`), and
  `<package>-vX.Y.Z` for the others (`release-package.yml`). Only `ehosctl`'s highest release is
  marked latest: mise installs `github:EmpoweredHouse/ehos-tools` from the release GitHub marks
  latest. A release job stops, publishing nothing, when the tag is not of its form, does not name
  a commit on `main`, is not the version in the package's `mix.exs`, or the changelog has no
  section for it or an empty one.
- **`ehos_app`.** A change to what the installer writes reaches a project only through a release:
  a project takes it by moving its dependency to the commit the release's tag names.
- **`ehosctl`.** A release pins one template. Changing any pin in `lib/ehosctl/template.ex` or
  `priv/pins.json` is a new release of `ehosctl`.
- **Releasing a package.** A maintainer starts the release on `main`:
  `gh workflow run release-pull-request.yml --ref main -f action=open -f component=<package>`,
  with `-f version=X.Y.Z` for a higher version than the fragments give. The workflow opens
  `release/<package>-X.Y.Z` with the release App's token, and only the App pushes to it: a wrong
  version is closed and started again. An administrator reads its description, each fragment's
  issue and its state, and merges it. On the merge, the workflow checks the merge commit again,
  runs `ci.yml` on it, and tags it; the tag's release job publishes. When it does not tag, it
  opens an issue that says why and what to do. Nothing moves to a `-dev` after it. The App, its
  environment `release-app` and the rulesets are set up as
  [`packages/ehos_release/docs/set-up-a-repository.md`](packages/ehos_release/docs/set-up-a-repository.md)
  says.
- **A release that was merged and not tagged.** If the reason is in the merge commit, such as a
  fragment that merged after the release opened, a new tagging run refuses it again. The version
  on `main` then has no tag and no GitHub release. Release it again, in this order:
  1. Wait for the issue that says the release was not tagged, or for the run of the stage `tag`
     to end with no tag. While that stage runs, it can still tag and publish the release, so an
     earlier revert can leave a published release that `main` no longer holds. After the revert,
     never start `action=tag` for the old merge commit.
  2. A maintainer opens a pull request that reverts the merge: `git revert -m 1 <merge commit>`.
     It removes the version's section and its `.changes/<package>/X.Y.Z.md`, sets the version in
     `mix.exs` back to the one of the section below, and adds the fragments back.
  3. The `changelog` check passes the revert while no tag of that version exists, and the revert
     adds back at least one fragment of the package. If the check fails, do not merge over it:
     the revert changes more than the release, or the tag exists.
  4. If the cause is still on `main`, a pull request fixes it.
  5. The pull requests merge after their review and checks, as any other.
  6. A maintainer starts the release again with `action=open`. The fragments give the version,
     usually the same one. For the same version, the workflow takes over the branch
     `release/<package>-X.Y.Z` of the merged pull request. It refuses the branch when the branch
     has an open pull request, a commit that the merged pull request did not have, or no merged
     pull request. Then a maintainer closes its open pull request, if it has one, deletes the
     branch, and starts again.
- **Releasing `ehosctl`.** The same: its release run runs `e2e` on the merge commit on all four
  platforms, and the tag publishes the binaries that run built (`release-ehosctl.yml`), then
  installs them back through mise. The binary exists only after the tag, so the release cannot
  move the `ehosctl` that the template's CI pins. When the release is marked latest and installs
  everywhere, `release-ehosctl.yml` starts `ehosctl-pin.yml` on `main`
  ([T-51](docs/adr/0051-after-an-ehosctl-release-a-workflow-on-main-opens-the-pull-request-that-moves-the-template-s-pin-with-the-release-app-s-token.md)).
  That workflow checks the release and its binary, and the release App opens the pull request
  "The template CI runs ehosctl X.Y.Z". The pull request sets the two values every job reads,
  `PINNED_EHOSCTL_VERSION` and `PINNED_EHOSCTL_SHA256` in `ci.yml.eex`. It also adds a fragment
  of `ehos_app`. When an `ehos_app` release wrote the workflow that it replaces, it adds that
  workflow's hash to `@earlier_ci_workflows`, with its fixture. The person who released reviews
  it by the list in its description, and merges it. A gate `verify` gains then reaches
  applications' CI with the next `ehos_app`. Until that pull request merges,
  `Ehosctl.TemplateTest` fails each pull request that runs `ehosctl`'s tests. If
  `ehosctl-pin.yml` fails, it opens the issue "Move the template ehosctl pin to X.Y.Z". The issue
  holds the steps by hand and says when to take them. No other file writes them down. Anyone can
  open an issue with that title (#1511). Take the steps only from the issue that the summary of
  the failed run names, and check that `github-actions` opened it. A later run on `main` that
  fails adds a comment to that issue. The comment names the run and the SHA-256 that it checked,
  or says that it checked none. The latest run decides the steps by hand. Nothing opens in these
  cases:
  - An `install` job or the job `pin` of `release-ehosctl.yml` fails or is cancelled:
    `ehosctl-pin.yml` does not start. Run the failed or cancelled jobs again within 30 days.
  - A run of `ehosctl-pin.yml` is cancelled: start it again on `main`,
    `gh workflow run ehosctl-pin.yml --ref main -f version=X.Y.Z`.
  - The release run's `ehosctl` artifact is older than 7 days: neither `publish` nor a re-run can
    publish the tag, and a new run cannot replace it, since the tag names that run. The tag stays,
    and the next version is the release.

  A run again starts nothing once a newer release is latest, since the run of that release moves
  the pin. A `vX.Y.Z` tag on `main` that can no longer publish goes into `@unpublished` of
  `Ehosctl.TemplateTest`, in a pull request as soon as that is known: after its artifact expired,
  a fault in its commit that stops its release job, or a fault in the tag itself, such as a tag
  made by hand. Never add a tag whose `publish` waits for approval while its artifact is kept:
  once it publishes, the test would no longer ask for its pin. The tag of a release also releases
  `.github/workflows/ehos-service.yml`, a utility service's shared pipeline: at its commit, it
  installs the `ehosctl` whose version `packages/ehosctl/mix.exs` holds there, which is that
  release's
  ([T-27](docs/adr/0027-a-utility-service-s-pipeline-is-a-workflow-of-ehos-tools-released-by-ehosctl-s-tag-which-installs-the-ehosctl-of-that-tag.md),
  [T-35](docs/adr/0035-ehos-service-yml-installs-the-ehosctl-that-mix-exs-names-at-its-own-commit-and-only-a-release-s-build-pins-it-by-its-commit.md)).
  Make no release between a change to that workflow and the change `ehosctl init --service` makes
  for it. No job of CI runs that workflow: its first run is a service's, after the tag, so a
  change to it is tried by hand first, from a repository that calls it at the branch's commit.
- **Releasing `ehos_app`.** Before you start its release, point the `ref` and `version` of
  `ehos-app plugin` in `packages/ehos_app/priv/pins.json` at the commit the pinned
  `ehos-app-vX.Y.Z` tag names (`git rev-parse ehos-app-vX.Y.Z^{commit}`), and `ehos-core plugin` at
  the same commit and the version its `plugin.json` has there: Codex installs the plugin
  by that commit, and refuses a review while its version is not the one pinned. The release refuses
  a commit in that file that no protected tag names. `ehosctl` installs `packages/ehos_app` at the
  commit its tag names (`git rev-parse ehos_app-vX.Y.Z^{commit}`), so after the tag set the `ref`
  and `version` of `ehos_app` in `packages/ehosctl/priv/pins.json` to that commit and version,
  which is a release of `ehosctl`. A test fails while the two disagree, and another while the
  table of pins in `packages/ehosctl/docs/commands/init.md` does not say the same.
- **Releasing `ehos_design`.** The same, with the tag `ehos_design-vX.Y.Z`. Applications take it
  by raising their dependency, and `ehos_app` pins new projects to the commit that tag names, since
  a tag can be moved: raising that pin is a release of `ehos_app`. A removed or renamed token,
  component class or component attribute is a major version, since an application may use any of
  them by name.
- **Releasing `ehos_diagrams`.** The same, with the tag `ehos_diagrams-vX.Y.Z`. A repository that
  draws diagrams takes it by moving its pin to the commit that tag names ([T-21](docs/adr/0021-eh-os-s-diagram-generator-is-shared-as-ehos-diagrams-a-package-here-that-takes-its-vocabulary-and-ehos-design-from-its-host.md)).
  A change to what an output looks like changes every host's outputs when it moves its pin.
- **Releasing `ehos_tunnel`.** The same, with the tag `ehos_tunnel-vX.Y.Z`. eh-os moves its pin to
  the commit that tag names; a change of the wire is a new subprotocol, served beside the old one
  while a released `ehosctl` speaks it (eh-os D-179).
- **Releasing `ehos_bus`.** The same, with the tag `ehos_bus-vX.Y.Z`. A generated project takes
  it when `ehos_app`'s next release pins the commit that tag names, and eh-os moves its pin of its
  tests to it; a change of the wire is a new path, `/v2`, served beside `/v1` (eh-os D-210).
- **Releasing `ehos_release`.** The same, with the tag `ehos_release-vX.Y.Z`. Its tag also
  releases the release's three stages, `.github/workflows/ehos-release-open.yml`, `-merged.yml`
  and `-tag.yml`, and `ehos-pins.yml`: a repository that calls them moves its pins of all four to
  the commit that tag names. This repository calls them by their local
  path, so its own releases run the copy at the commit being released.
- **Releasing the `ehos-dev` plugin.** Raise `version` in
  `plugins/ehos-dev/.claude-plugin/plugin.json` in the pull request that changes the plugin, then
  tag its merge commit `ehos-dev-vX.Y.Z` and push the tag; it publishes no GitHub release. CI's
  `changelog` check fails a pull request that changes the plugin under a version that already has
  its tag (`mix review.plugins`, `packages/review`). This repository, eh-os and ehos_contract then move the
  `ref` of the `ehos-tools` marketplace in their `.claude/settings.json` to that tag, each in a pull
  request of its own. A `ref` moved without a new `version` updates nobody, since Claude Code keeps the
  cached copy of a version it has. The `ref` applies only when Claude Code adds the marketplace: a
  machine that already has `ehos-tools` keeps the tag it was added at, and
  `claude plugin marketplace update ehos-tools` fetches that tag again. To take the new tag, run
  `claude plugin marketplace remove ehos-tools` from a directory outside every checkout: inside one,
  it also deletes the `ehos-tools` entry from that checkout's `.claude/settings.json`. Then run
  `claude plugin marketplace add EmpoweredHouse/ehos-tools#ehos-dev-vX.Y.Z`, which declares the
  marketplace in your user settings at that tag, for every repository on the machine. Take these
  steps only to move to a later tag than the machine has: a later tag serves a repository that pins
  an earlier one too, and moving back would refuse the other. The removal uninstalls the
  marketplace's plugins in every project on the machine, not only in the checkout you are in. So
  install each of them again for your user, and disable it there:
  `claude plugin install ehos-dev@ehos-tools --scope user`, then
  `claude plugin disable ehos-dev@ehos-tools --scope user`, and the same two for
  `ehos-core@ehos-tools` and `diagram-design@ehos-tools`. An install for the user reaches every
  worktree, and each Claude Code desktop session runs in a new one; an install for a project or
  a checkout does not reach the next worktree. Disabled for the user, a plugin loads only in a
  repository whose settings enable it, so `ehos-dev` stays out of applications. ehos_contract
  enables its plugins in a `.claude/settings.local.json` that each worktree needs its own copy of,
  as its `CONTRIBUTING.md` says: after these commands, a worktree there without that copy loads
  none of them
  ([T-53](docs/adr/0053-plugins-are-installed-for-the-user-and-disabled-there-and-the-gate-counts-only-an-install-for-the-user-or-for-the-checkout-it-checks.md)).
  Then restart Claude Code: `/reload-plugins` does not load a plugin that was not loaded before
  (#1227). Check the versions with `claude plugin list`. If `git diff .claude/settings.json` shows
  a change that these commands made, undo that change alone, and keep any change of your own. The
  review gate checks this (T-22, T-53): it refuses to record a review, or to open a pull request,
  while the machine holds an older tag than the repository pins, only older versions of the plugin
  the tag names in every install that a session in the checkout loads, or no install that a session
  in the checkout loads of a plugin the repository enables, and prints the commands that fix it.
  Here, a `SessionStart` hook runs the same check, `mix review plugins`, at the start of each
  session. It does not compare the version of `ehos-core` or `diagram-design`, since the tag names
  only `ehos-dev`'s.
- **Releasing the `ehos-app` plugin.** As `ehos-dev`: raise `version` in
  `plugins/ehos-app/.claude-plugin/plugin.json` in the pull request that changes the plugin; then
  tag its merge commit `ehos-app-vX.Y.Z` and push the tag. A second pull request moves the `ehos-app
  plugin` pin in `packages/ehos_app/priv/pins.json` to that version and commit. It moves the
  `ehos-core plugin` pin to the same commit, at the version its `plugin.json` has there. It adds a
  changie fragment of `ehos_app`. A test with the network holds the `ehos-app` pin to its tag, and
  both pins to the versions their `plugin.json` has at that commit. Merge the pull request before
  `ehos_app` is released. Until then a
  test lets `plugin.json` be ahead of the pin. An application takes it with the next `ehos_app` it
  moves to, whose installer moves the `ref` of the `ehos-app` marketplace in its
  `.claude/settings.json`. That `ref` reaches a machine only when Claude Code adds the marketplace.
  A machine that has `ehos-app` moves to the new tag in three steps: run `claude plugin marketplace
  remove ehos-app` outside every checkout; start Claude Code in the application's checkout and
  accept its offer to add the marketplace that `.claude/settings.json` declares, since the command
  line cannot add a marketplace read from a file of its repository; then run `claude plugin install
  ehos-app@ehos-app --scope user` and `claude plugin disable ehos-app@ehos-app --scope user`, and
  the same two for `ehos-core@ehos-app`, which the removal uninstalls too, and restart (T-53). The
  review gate of the application prints these steps. A plugin added to or removed from
  `.claude-plugin/marketplace.json` is added to or removed from `.claude-plugin/ehos-app.json` and
  `.agents/plugins/marketplace.json` only if applications should have it.
- **Releasing the `ehos-core` plugin.** `ehos-core` reaches a repository through the `ref` of a
  domain plugin's tag, since all three marketplaces list it. eh-os, ehos-tools and ehos_contract
  take it with the next `ehos-dev` tag they move to, and enable `ehos-core@ehos-tools` in the pull
  request that first moves there. An application takes it with the next `ehos-app` tag its
  installer pins. So the pull request that changes `ehos-core` raises three versions: its own in
  `plugins/ehos-core/.claude-plugin/plugin.json`, `ehos-dev`'s, and `ehos-app`'s. After the merge,
  put the three tags on its merge commit, `ehos-core-vX.Y.Z`, `ehos-dev-vX.Y.Z` and
  `ehos-app-vX.Y.Z`, and push them, on the user's go; then take each domain plugin's further steps
  above. The pull request that moves the `ehos-app plugin` pin moves the `ehos-core plugin` pin
  beside it, to the same commit and `ehos-core`'s new version, with a changie fragment of
  `ehos_app`. eh-os and ehos_contract keep their own `.github/pull_request_template.md`, which no
  test here holds: when a tag changes the template of the `pull-request` skill, the pull request
  that moves each one's `ref` copies it there too. `mix review.plugins` holds `ehos-core` as it
  holds the others. A pull request that changes it says how it was judged: the `Benchmark:` line
  of `mix bench run` in `packages/bench`, when the author ran it, or the two reviews and the user
  (`.claude/review.md`, "The pull request").
- **Moving `diagram-design`.** The marketplace lists Cathryn Lavery's `diagram-design` from its own
  repository, pinned to one commit (`sha` in `.claude-plugin/marketplace.json`), since it has no
  tags and changes often. To take a later version, read what changed between the two commits: its
  skill, and anything that runs (`hooks/`, `.mcp.json`, the `hooks` and `mcpServers` of its
  `plugin.json`, `commands/`, `skills/*/scripts/`). Its fixes go only to its latest `main`. Pick a
  commit whose `plugin.json` has a later `version` than the pinned one: Claude Code keeps the cached
  copy of a version it has, so a new `sha` with the same version updates nobody. Raise the `sha` in
  a pull request, and release `ehos-dev` with it. Each of the three repositories enables
  `diagram-design@ehos-tools` in its `.claude/settings.json` in the pull request that moves its
  `ref` to `ehos-dev-v0.8.0`, the first tag whose marketplace lists it, and takes a new commit when
  it moves its `ref` to a later tag. A person who also has `diagram-design` from its own marketplace
  disables that copy, or the pin means nothing. A machine takes the new commit when it moves to
  the new tag, with the steps in "Releasing the `ehos-dev` plugin". Then check that the installed
  `diagram-design` is the new version (`claude plugin list`). Applications do not get it.
- **The design system's tokens and components' stylesheets** in `packages/ehos_design/priv/css/`
  are copies, refreshed from Claude Design and never edited by hand (the package's README,
  "Refreshing the design system"). A token or a component's look the template needs changed is
  asked for in an issue, never patched here. The components' behaviour, in
  `packages/ehos_design/lib/`, is ordinary code.
- **Trying the Homebrew formula.** Before a release exists, install it from a local tap against a
  binary you built:

  ```sh
  brew tap-new --no-git empoweredhouse/local
  # copy packaging/homebrew/ehosctl.rb to "$(brew --repository empoweredhouse/local)/Formula/",
  # set `base` to "file://<absolute path to packages/ehosctl/burrito_out>", and the sha256 of
  # your target to `shasum -a 256 burrito_out/ehosctl_<target>`
  brew install empoweredhouse/local/ehosctl
  brew test empoweredhouse/local/ehosctl
  brew audit --strict empoweredhouse/local/ehosctl
  brew uninstall ehosctl && brew untap empoweredhouse/local
  ```

  Homebrew no longer installs a formula from a loose file, which is why it goes in a tap.
- **Asset names.** A binary is named `ehosctl_<target>`. mise picks the one for a machine by the OS
  and architecture words in that name, so a target name keeps `macos` or `linux` and `x64` or
  `arm64`.
- **Toolchains.** Erlang and Elixir are pinned in `.tool-versions`: the root one for the template,
  `ehos_design` and the review gate, and `packages/ehosctl/.tool-versions` for building the
  binary. The root one is a copy of the pins in `lib/ehosctl/template.ex`, and a test in `ehosctl`
  fails when the two differ, as another does when the table in `docs/commands/init.md` differs
  from them. The `phx_new` in `packages/ehos_app/mix.lock` is a copy of the `phx_new` pin, held
  equal the same way ("CI", above).
  Dependencies are locked in each package's `mix.lock`.
