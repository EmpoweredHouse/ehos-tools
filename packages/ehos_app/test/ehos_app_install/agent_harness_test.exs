defmodule Mix.Tasks.EhosApp.InstallTest.AgentHarness do
  use Mix.Tasks.EhosApp.InstallCase, async: true

  # A first install also removes Phoenix's favicon.ico (eh-os D-157), which these tests leave to
  # the design system's.
  @phoenix_icon "priv/static/favicon.ico"

  # The opening of docs/platform-issues.md as ehos-tools#706 wrote it, and a row of the developer's.
  @earlier_platform_issues """
  # Platform issues

  What this application asked of the platform it runs on (`AGENTS.md`, "The platform is ours"), and
  what changes here once each is fixed. `/ehos-app:retro` keeps it. It holds what an issue means
  here, not its state: `gh issue view <link>` says that.

  | Issue | What changes here |
  | --- | --- |
  | Our own issue | Nothing yet |
  """

  @platform_issues_retro_notice """
  docs/platform-issues.md names `/ehos-app:retro`, a skill the ehos-app plugin no longer has. Name
  `/ehos-core:retro` in its place: it keeps that file now.
  """

  # Phoenix 1.8's AGENTS.md, as `phx.new` assembles it: its own lines, then the usage rules of
  # the packages it uses between markers.
  @phoenix_agents """
  This is a web application written using the Phoenix web framework.

  ## Project guidelines

  - Use `mix precommit` alias when you are done with all changes and fix any pending issues

  <!-- usage-rules-start -->
  <!-- phoenix:elixir-start -->
  ## Elixir guidelines
  <!-- phoenix:elixir-end -->
  <!-- usage-rules-end -->
  """

  # The operations on a stream, as Phoenix's rules list them, and with the prepend corrected.
  @phoenix_streams """
    - basic append of N items - `stream(socket, :messages, [new_msg])`
    - prepend to stream - `stream(socket, :messages, [new_msg], at: -1)`
    - deleting items - `stream_delete(socket, :messages, msg)`
  """
  @streams """
    - basic append of N items - `stream(socket, :messages, [new_msg])`
    - prepend to stream - `stream(socket, :messages, [new_msg], at: 0)`
    - deleting items - `stream_delete(socket, :messages, msg)`
  """

  # What the installer writes and leaves alone once the developer changed it, and what it keeps a
  # section of.
  @seeds [
    "CLAUDE.md",
    "lib/test/contracts/CLAUDE.md",
    "lib/test_web/CLAUDE.md",
    ".coderabbit.yaml",
    ".github/pull_request_template.md",
    ".github/workflows/review.yml",
    "docs/platform-issues.md",
    "test/harness_test.exs"
  ]
  @managed [
    {"AGENTS.md", "agents"},
    {"README.md", "readme"},
    {"VISION.md", "vision"},
    {"lib/test/contracts/AGENTS.md", "contracts"},
    {"lib/test_web/AGENTS.md", "web"},
    {"ARCHITECTURE.md", "architecture"},
    {"TESTING.md", "testing"},
    {"DEVELOPMENT.md", "development"},
    {"docs/elixir.md", "elixir"},
    {"docs/planning.md", "planning"}
  ]

  # The line budgets `test/harness_test.exs` holds the managed files to.
  @budgets %{
    "ARCHITECTURE.md" => 400,
    "DEVELOPMENT.md" => 400,
    "TESTING.md" => 300,
    "docs/elixir.md" => 400,
    "docs/planning.md" => 400
  }

  # The row of AGENTS.md's "Where to read" for the web layer, without Phoenix's rules and with.
  @web_row "| The web layer | [lib/test_web/AGENTS.md](lib/test_web/AGENTS.md) |"
  @web_row_with_phoenix "| The web layer | [lib/test_web/AGENTS.md](lib/test_web/AGENTS.md), " <>
                          "and Phoenix's rules in [docs/phoenix.md](docs/phoenix.md) |"

  @pull_request_template ".github/pull_request_template.md"

  @phoenix_rules_notice """
  AGENTS.md still holds the rules Phoenix wrote into it, below the EHOS section, and
  test/harness_test.exs holds AGENTS.md to 200 lines. Move them, from "This is a web
  application written using the Phoenix web framework." to <!-- usage-rules-end -->, into
  docs/phoenix.md, then run the installer again: lib/test_web/AGENTS.md will point there,
  and an AGENTS.md left with the EHOS section alone gets the application's part below it.
  """

  @elixir_doc_notice """
  docs/elixir.md says how this application's Elixir and tests are written, and AGENTS.md's
  section asks for it before writing any. Add it to AGENTS.md's "Where to read", below
  the section:

      | Writing Elixir and its tests | [docs/elixir.md](docs/elixir.md) |
  """

  @planning_doc_notice """
  docs/planning.md is this application's part of a plan, which /ehos-core:plan reads, and
  AGENTS.md's section names it. Add it to AGENTS.md's "Where to read", below the section:

      | Planning a change beyond a small fix | [docs/planning.md](docs/planning.md) |
  """

  @platform_issues_notice """
  docs/platform-issues.md lists what this application asked of the platform, and AGENTS.md's
  section has /ehos-core:retro keep it. Add it to AGENTS.md's "Where to read", below the
  section:

      | What this application asked of the platform, and what changes here once it is fixed | [docs/platform-issues.md](docs/platform-issues.md) |
  """

  @architecture_notice """
  ARCHITECTURE.md has a section of the template's on top now, between the markers
  <!-- ehos_app:architecture --> and <!-- /ehos_app:architecture -->, which an upgrade rewrites.
  The parts below it that an earlier version wrote say the same, or what is no longer so
  (a copy of the schema in .ehos/, unnamespaced skills in .agents/skills/), and can be deleted: keep
  only what is this application's own. AGENTS.md's part below its section may name those
  two as well.
  """

  @review_notice """
  .github/pull_request_template.md is the project's own, and has no `## Review` section. The review workflow,
  .github/workflows/review.yml, fails a pull request whose description has none, so add
  one at its end, after every other section:

  ## Review

  <!-- What each of the two reviews of the pre-pr-review skill found, with the skills each invoked,
  and what became of each finding: fixed, no change needed (why), or a follow-up issue. Or that the
  change is documentation alone. CI's `review section` check fails while this section is empty.
  In a public repository, a defect that may be a security one is not written here, or in an issue,
  until its fix is released: report it privately to the repository that owns it. An assistant sends
  that report only on the user's go. A defect that only this change had, and that it no longer has,
  is written here as usual. -->
  """

  @license_notice """
  LICENSE is the Apache License 2.0, with no copyright holder yet. Before the first push, replace
  [name of copyright owner] in it with the person or company that owns the application. If the
  application takes other terms, replace LICENSE.
  """

  # A new project, with the installer's notices before they are applied and its files after,
  # and one with the example.
  setup_all do
    install = install()
    %{install: install, new_project: apply_igniter!(install), example: installed(["--example"])}
  end

  describe "the agent harness" do
    test "moves Phoenix's AGENTS.md to docs/phoenix.md, as Phoenix wrote it, and writes a lean one",
         %{new_project: new_project} do
      igniter = project_with("AGENTS.md", @phoenix_agents) |> run_installer()

      assert content(igniter, "docs/phoenix.md") == @phoenix_agents

      assert content(igniter, "AGENTS.md") ==
               new_project
               |> content("AGENTS.md")
               |> String.replace(@web_row, @web_row_with_phoenix)

      assert item(content(igniter, "lib/test_web/AGENTS.md"), "**Phoenix's rules**") == """
             - **Phoenix's rules** for the version this project was generated with are in
               [docs/phoenix.md](../../docs/phoenix.md). Read them before changing a template, a component, a
               LiveView or a route. On the look, the next rule wins: do not follow Phoenix's where they ask
               for components of your own instead of daisyUI's, or for a unique design.\
             """
    end

    # `at: -1` is the default of `stream/4`, an append (ehos-tools#1930).
    test "corrects the line of Phoenix's rules that calls an append a prepend" do
      igniter =
        project_with("AGENTS.md", @phoenix_agents <> @phoenix_streams) |> run_installer()

      assert content(igniter, "docs/phoenix.md") == @phoenix_agents <> @streams
    end

    test "corrects that line on an upgrade, and leaves what the developer wrote beside it" do
      own = "  - ours - `stream(socket, :rows, rows, at: -1)`\n"
      igniter = project_with("docs/phoenix.md", @phoenix_streams <> own) |> run_installer()

      assert content(igniter, "docs/phoenix.md") == @streams <> own
      igniter |> apply_igniter!() |> run_installer() |> assert_unchanged("docs/phoenix.md")
    end

    test "puts the EHOS section on top of an AGENTS.md of the project's own",
         %{new_project: new_project} do
      igniter = project_with("AGENTS.md", "# Our rules\n") |> run_installer()

      assert content(igniter, "AGENTS.md") ==
               section_of(content(new_project, "AGENTS.md"), "agents") <> "\n# Our rules\n"

      refute Igniter.exists?(igniter, "docs/phoenix.md")

      assert content(igniter, "lib/test_web/AGENTS.md") ==
               content(new_project, "lib/test_web/AGENTS.md")
    end

    test "replaces the EHOS section an earlier version wrote, and keeps the rest",
         %{new_project: new_project} do
      igniter =
        project_with(
          "AGENTS.md",
          "<!-- ehos_app:agents -->\nOld rules\n<!-- /ehos_app:agents -->\n\n# Phoenix rules\n"
        )
        |> run_installer()

      assert content(igniter, "AGENTS.md") ==
               section_of(content(new_project, "AGENTS.md"), "agents") <> "\n# Phoenix rules\n"
    end

    test "gives an AGENTS.md that holds the EHOS section alone, as 0.2 wrote it, the application's part",
         %{new_project: new_project} do
      agents = "<!-- ehos_app:agents -->\nOld rules\n<!-- /ehos_app:agents -->\n"
      igniter = project_with("AGENTS.md", agents) |> run_installer()

      assert content(igniter, "AGENTS.md") == content(new_project, "AGENTS.md")
    end

    # Where a behaviour has several cases, as here, each case is a test of its own, so each
    # runs the installer within ExUnit's timeout for a test.
    for {how, line_end} <- [
          {"", "\n"},
          {", with a space and CRLF ending each line", " \r\n"},
          {", with a tab ending each line", "\t\n"}
        ] do
      test "replaces the README Phoenix generates#{how}", %{new_project: new_project} do
        phoenix = String.replace(phoenix_readme(), "\n", unquote(line_end))
        readme = project_with("README.md", phoenix) |> run_installer()

        assert content(readme, "README.md") == content(new_project, "README.md")
      end
    end

    test "keeps a README of the project's own below the template's section",
         %{new_project: new_project} do
      own = project_with("README.md", "# Ours\n") |> run_installer()

      assert content(own, "README.md") ==
               section_of(content(new_project, "README.md"), "readme") <> "\n# Ours\n"
    end

    test "writes every seed, and never overwrites one", %{new_project: new_project} do
      assert Enum.filter(@seeds, &Igniter.exists?(new_project, &1)) == @seeds

      mine =
        @seeds
        |> Enum.reduce(phx_test_project(), &developers_file(&2, &1, "# mine\n"))
        |> apply_igniter!()
        |> run_installer()

      assert Map.new(@seeds, &{&1, content(mine, &1)}) == Map.new(@seeds, &{&1, "# mine\n"})
    end

    test "keeps a section in each managed file, on top of what the developer wrote",
         %{new_project: new_project} do
      igniter =
        @managed
        |> Enum.reduce(phx_test_project(), fn {path, _}, igniter ->
          developers_file(igniter, path, "# mine\n")
        end)
        |> apply_igniter!()
        |> run_installer()

      assert Map.new(@managed, fn {path, _} -> {path, content(igniter, path)} end) ==
               Map.new(@managed, fn {path, name} ->
                 {path, section_of(content(new_project, path), name) <> "\n# mine\n"}
               end)
    end

    # ehos-tools#504: the rules for code that is not a contract's part, in a doc of the template's
    # and as rules in the section every agent reads first.
    test "says how Elixir is written, in docs/elixir.md and as rules in AGENTS.md",
         %{example: example, new_project: new_project} do
      elixir = content(example, "docs/elixir.md")
      agents = content(example, "AGENTS.md")
      section = section_of(agents, "agents")

      assert headings(elixir) == [
               "# How Elixir is written",
               "## Behaviours",
               "## Data",
               "## Pages and controllers",
               "## Control flow and style",
               "## Tests",
               "## This application's rules"
             ]

      # The example's decider shows a contract's part needs no behaviour of its own.
      assert lines_with(elixir, "entries/entry.ex") == [
               "  `lib/test/entries/entry.ex` implements the example's, and its test is the contract's"
             ]

      assert lines_with(content(new_project, "docs/elixir.md"), "entries/entry.ex") == []

      assert lines_with(content(new_project, "docs/elixir.md"), "gen.migration") == [
               "- **A migration is made by its generator**: `mix ecto.gen.migration <name>`, or",
               "  `mix ehos_contract.gen.migration` for a read model's table. The version in the file's name is the"
             ]

      # Where the platform documents itself moved to ARCHITECTURE.md, to keep AGENTS.md short.
      assert headings(section) == [
               "# EHOS application",
               "## Essentials",
               "## Before you change anything",
               "## How a change is made: contract first",
               "## EHOS's rules come first",
               "## Safety",
               "## How Elixir is written",
               "## Execution discipline",
               "## Docs rules",
               "## The gate and pull requests",
               "## The platform is ours"
             ]

      assert subsection(section, "## How Elixir is written") == """
             ## How Elixir is written

             Load `/ehos-app:elixir` and read [docs/elixir.md](docs/elixir.md) before writing Elixir or a test.
             In short: a collaborator a test replaces is a behaviour, mocked with Hammox, and a contract's part
             gets none; a page or controller makes one context call and renders
             (`lib/test_web/AGENTS.md`); no block inside another, and a `with` of one step is a `case`.
             """

      assert subsection(section, "## Safety") == """
             ## Safety

             What a mistake here costs someone outside this repository.

             - **A deployed contract is production.** Other applications read its publications, and its log
               holds every event it recorded: never rename or remove an event or a field without saying what
               it does to stored events, and change a publication only as a new version.
             - **Every command arrives with a credential EHOS issued**, but an account's request through the
               context the web layer's `AGENTS.md` names (eh-os D-242). `EhosContract.Auth.Plug` verifies it; a
               page uses `EhosContract.call/3` as `EhosContract.Auth.Session.actor/2` gives; add no other way.
             - **No secret in the code, `ehos.yaml`, a log or a chat.** EHOS gives the application its secrets
               as variables, which `config/runtime.exs` reads. Log ids and kinds, never content: an event's or
               a request's id, never its payload, a person's details or a parameter's value
               (`LogRedaction` keeps a crashed process's state out of its report).
             - **Never read another application's data.** A fact another application needs leaves this one as
               an event a contract publishes.
             - **No DDL while the application runs, and no hand on an environment's data.** Only the
               migrations, run before the new release starts, change a table, so a column is dropped in two
               deploys; data changes through a command or a migration, never a console.
             """

      assert subsection(section, "## Essentials") =~ "`mix precommit`"

      # The rules T-20 added to the ways out: what gets no behaviour, and the environment.
      assert item(elixir, "**None for a contract's part**") =~
               "**None for an Oban worker**: it calls each collaborator through the collaborator's\n  `current()`"

      assert item(elixir, "**The clock, randomness, generated ids and the process environment") =~
               "through `Test.Env`, a behaviour of the application's own"

      assert item(content(example, "lib/test_web/AGENTS.md"), "**What goes over the wire") ==
               """
               - **What goes over the wire is shaped by the `*JSON` or `*HTML` module**: a JSON answer's field
                 names, a date as ISO 8601, a URL. The controller hands `render/3` what the context answered, as
                 it is.\
               """

      assert subsection(section, "## Execution discipline") == """
             ## Execution discipline

             - **Beyond a small fix, a plan in phases** before any code (`/ehos-core:plan`, [docs/planning.md](docs/planning.md)), each phase stopping for the user's go or no-go.
             - **A commit after every finished step**, each green under `mix precommit`, each small enough to review on its own.
             - **Before changing an established pattern, read the `git log` of the files it lives in.** The design is often deliberate, and the commits say why.
             """

      assert lines_with(agents, "| Writing Elixir") == [
               "| Writing Elixir and its tests | [docs/elixir.md](docs/elixir.md) |"
             ]

      assert lines_with(content(example, "ARCHITECTURE.md"), "## Where the platform") == [
               "## Where the platform documents itself"
             ]

      assert item(content(example, "lib/test_web/AGENTS.md"), "**A LiveView or a controller") ==
               """
               - **A LiveView or a controller orchestrates**: params in, one context call, render. It neither
                 composes domain calls nor reshapes domain data for its template; each of those is a context
                 function, or a function component's job. Its test runs the real context, or mocks the function
                 it calls, and goes through the real sign-in.\
               """

      testing = content(example, "TESTING.md")

      assert headings(testing) == [
               "# Testing",
               "## Running",
               "## Dependency advisories",
               "## The loop",
               "## Testing a contract",
               "## Tests the template wrote",
               "## Doubles",
               "## Rules",
               "## This application's tests"
             ]

      assert item(testing, "**A mock per behaviour**") == """
             - **A mock per behaviour**, declared with `Hammox.defmock/2` in `test/support/mocks.ex` and named in
               `config/test.exs`. Hammox checks each `expect` and `stub` against the behaviour's types; a
               default from `stub_with/2` is not checked.
               `Test.ClockMock` is one, and `test/test/clock_test.exs` holds the real clock to its
               behaviour with `Hammox.Protect`. A test
               never swaps an implementation with `Application.put_env/3` or `System.put_env/2`, and is never
               made non-async for it.\
             """

      refute testing =~ "`async` test never changes `Application` env"
    end

    # ehos-core:plan reads an application's part of a plan from the docs the template writes, and
    # ehos-app has no plan or retro of its own (T-33, #1518).
    test "gives /ehos-core:plan the application's part of a plan, and names ehos-core's skills",
         %{new_project: new_project} do
      planning = content(new_project, "docs/planning.md")

      assert lines_with(content(new_project, "AGENTS.md"), "docs/planning.md") == [
               "- **Beyond a small fix, a plan in phases** before any code (`/ehos-core:plan`, " <>
                 "[docs/planning.md](docs/planning.md)), each phase stopping for the user's go or no-go.",
               "| Planning a change beyond a small fix | [docs/planning.md](docs/planning.md) |"
             ]

      for fact <- [
            "`.plans/YYYY-MM-DD-<slug>.md`",
            "`mix ehos_contract.view --details`",
            "Each phase ends in a commit green under `mix precommit`",
            "## The decisions that recur here",
            "the contract is the first phase",
            "`EhosContract.Auth.Testing.sign_in/3`",
            "`## Contract`",
            "`## Rollout`"
          ] do
        assert planning =~ fact
      end

      named =
        for {path, source} <- new_project.rewrite.sources,
            content = Rewrite.Source.get(source, :content),
            String.contains?(content, ["ehos-app:plan", "ehos-app:retro"]),
            do: path

      assert named == []
    end

    # eh-os D-242: who a person who signs in is, asked before a plan gives an application accounts,
    # and the one request the web layer may dispatch as a `:system` actor for them.
    test "asks who a person who signs in is, and lets only an account's context dispatch for it",
         %{example: example} do
      record = "0242-a-person-the-company-lets-in-is-a-person-in-ehos-and-a-person-who-comes-"
      flat = &String.replace(&1, ~r/\s+/, " ")

      planning = flat.(content(example, "docs/planning.md"))

      for fact <- [
            record,
            "The person never signs in: they are data of the application",
            "Someone in the company lets them in, by an invitation or a grant: they are a person in EHOS",
            "They come to this application by themselves: they hold an account of the application",
            "need no role of the company",
            "nobody in the company lets them in",
            "they reach this application alone, and no other application acts for them",
            "the operator can be the controller of their personal data",
            "the sign-in mail stays well under EHOS's daily mail limit",
            "If none fits, stop and ask EHOS's maintainers for a decision.",
            "Its session cookie and the remember-me cookie that `phx.gen.auth` adds, both `Secure` " <>
              "and named with `__Host-` in production",
            "the same answer whether an account exists or not",
            "never the leftmost entry and never `remote_ip`",
            "No role with `may_grant`, and a test of the domain that holds it."
          ] do
        assert planning =~ fact
      end

      architecture =
        flat.(item(content(example, "ARCHITECTURE.md"), "**People sign in at EHOS**"))

      assert architecture =~ "no login of its own for the people the company lets in (D-64)"
      assert architecture =~ record

      web = flat.(content(example, "lib/test_web/AGENTS.md"))

      assert web =~
               "but for one kind of job below and a request from an account the application keeps"

      assert web =~ "People the company lets in sign in through EHOS at `/auth/ehos`"

      account =
        flat.(
          item(
            content(example, "lib/test_web/AGENTS.md"),
            "**A request from an account the application keeps**"
          )
        )

      for fact <- [
            record,
            "Only a request that carries a valid session of an account takes this path.",
            "A staff member's request goes through `call/3` as always",
            "A page never dispatches.",
            "which only the `by:` of what an account issues names",
            "an idempotency key that starts with the account's identifier",
            "checks that each record the command names belongs to the account or its company",
            "whose CSRF token refuses a forged request",
            "takes its identifier from the session, never from the params"
          ] do
        assert account =~ fact
      end
    end

    # ehos-tools#706: what gets in the way is fixed where the platform is, and listed where the
    # application keeps it, which an upgrade never rewrites.
    test "says the platform is ours, and lists what the application asked of it",
         %{new_project: new_project} do
      agents = content(new_project, "AGENTS.md")

      section = section_of(agents, "agents")

      assert lines_with(section, "/ehos-core:retro") == [
               "way, fix it at its source, and have any workaround here name its issue, which `/ehos-core:retro`"
             ]

      # A workaround the platform's defect needs is allowed, named by its issue, not forbidden.
      assert lines_with(section, "workaround") == [
               "way, fix it at its source, and have any workaround here name its issue, which `/ehos-core:retro`"
             ]

      # The rule on plans, merged into one line to keep the section's length, says they are history.
      assert lines_with(section, "shipped plan") == [
               "- A change in behaviour, or a shipped plan (history), updates the area's topic doc in its PR."
             ]

      assert lines_with(agents, "docs/platform-issues.md") == [
               "drafts after a pull request and lists in [docs/platform-issues.md](docs/platform-issues.md).",
               "| What this application asked of the platform, and what changes here once it is fixed | " <>
                 "[docs/platform-issues.md](docs/platform-issues.md) |"
             ]

      assert lines_with(content(new_project, "DEVELOPMENT.md"), "/ehos-core:retro") == [
               "| 5 | after the pull request, or a workaround | `/ehos-core:retro` |",
               "pull request, `/ehos-core:retro` files what got in the way where the platform can fix it."
             ]

      assert content(new_project, "docs/platform-issues.md") == """
             # Platform issues

             What this application asked of the platform it runs on (`AGENTS.md`, "The platform is ours"), and
             what changes here once each is fixed. `/ehos-core:retro` keeps it. It holds what an issue means
             here, not its state: `gh issue view <link>` says that.

             A row that ends with one of this repository's pull requests, in italics, names a workaround that
             pull request brings: true once it merges.

             ## Open

             | Issue | What is wrong | What changes here when it is fixed |
             | --- | --- | --- |

             ## Done

             | Issue | What changed here |
             | --- | --- |
             """
    end

    test "explains EHOS at the top of VISION.md, and points to it from the README",
         %{new_project: new_project} do
      vision = content(new_project, "VISION.md")

      assert headings(vision) == [
               "# Test",
               "## Where this application sits",
               "## The process it owns",
               "## Who it is for",
               "## Principles",
               "## What it will not do",
               "## Where it is heading"
             ]

      assert lines_with(vision, "The principles it inherits") == [
               "The principles it inherits, from"
             ]

      assert lines_with(content(new_project, "README.md"), "[VISION.md](VISION.md) says") == [
               "taken through it is authorised and recorded. [VISION.md](VISION.md) says what that means for this"
             ]
    end

    test "says how a change is made, contract first, and how it is run, built and deployed",
         %{new_project: new_project} do
      development = content(new_project, "DEVELOPMENT.md")

      assert headings(development) == [
               "# Development",
               "## The cycle: contract first",
               "### 1. Find what the change does to the contract",
               "### 2. Change the contract",
               "### 3. Check the contract before writing code",
               "### 4. Implement",
               "### 5. Gate and pull request",
               "## Running and trying it",
               "## Building",
               "## Registering builds with EHOS",
               "## Previews of pull requests",
               "### Data to try a preview on",
               "## Deploying",
               "## Who deploys, and joining the team",
               "## Keeping it current",
               "## This application's notes"
             ]

      # A developer who deploys is given a role for this application alone, never the operator's
      # keys.
      assert code_blocks(subsection(development, "## Who deploys, and joining the team")) == [
               """
                  ehosctl role-bindings bind ehos.application_administrator --to <email> --app test --installation <installation>
                  ehosctl role-bindings bind test.<actor> --to <email> --app test --env production --installation <installation>
               """,
               """
                  ehosctl role-bindings bind ehos.process_owner --to <email> --app test --installation <installation>
                  ehosctl role-bindings bind ehos.registrar --to <email> --app test --env production --installation <installation>
               """
             ]

      # A candidate in an ephemeral environment, promoted by the process owner: EHOS refuses a
      # deployment straight to production since 0.9.0 (eh-os D-105). By hand, a candidate is the
      # newest build of `main`.
      assert code_blocks(subsection(development, "## Deploying")) == [
               """
               ehosctl login https://<installation>        # once per installation; opens the browser
               rm -rf _build/deploy
               gh run download <run> -n ehos-deployment -D _build/deploy
               ehosctl apps register _build/deploy/ehos.bundle/ehos.manifest.json   # the first time
               ehosctl env create test-try --app test   # once, while it lives
               ehosctl deploy test --env test-try --manifest _build/deploy/ehos.bundle/ehos.manifest.json --preview
               ehosctl deploy test --env test-try --build latest --ref refs/heads/main
               """,
               """
               ehosctl promotions test   # the id of the candidate
               ehosctl promote test --candidate <deployment id> --env production
               ehosctl promotions --waiting   # as the process owner: the id of the promotion
               ehosctl approve <promotion id>
               """
             ]

      # Both commands are out: the page does not wait for the issue that added them (#1923).
      refute development =~ "ehos-tools/issues/246"

      assert lines_with(development, "**Promote to production**") == [
               "**Promote to production**. The process owner, someone the administrator bound `ehos.process_owner`"
             ]

      refute development =~ "ehosctl deploy test --env production"

      # The process owner may approve even if they deployed or asked, unless four eyes is on
      # (eh-os D-128), and is not mailed a promotion they asked for, nor with four eyes one they
      # deployed (eh-os D-151); `env extend` by hand takes no `--app`, which only a GitHub Actions
      # job reads (#451, #728).
      refute development =~ "who is not whoever deployed"

      assert development =~
               "application's process owner approves its promotion, as a self-approval if they deployed it or\nasked, unless four eyes is on (eh-os D-128): an administrator's `ehosctl status` says."

      assert development =~
               "if they have signed in before, did not ask for the promotion and, with four\neyes on, did not deploy it)"

      assert lines_with(development, "ehosctl env extend") == [
               "`ehosctl env extend test-try --ttl 3d` gives it longer, from now, up to the"
             ]

      # A first promotion puts the application's authority in force in production, so its approver
      # also registers it there (eh-os D-119).
      assert lines_with(development, "ehosctl role-bindings bind ehos.registrar") == [
               "`ehosctl role-bindings bind ehos.registrar --to <email> --app test --env production --installation <installation>`.",
               "   ehosctl role-bindings bind ehos.registrar --to <email> --app test --env production --installation <installation>"
             ]

      # `ehosctl deploy --preview` refuses an `--image`.
      refute development =~ ~r/--image[^\n]*--preview/

      # A pipeline's credential cannot register the application, and EHOS refuses to trust a
      # repository for one it does not know: a person registers it once, first. The trust a
      # repository starts with accepts pull requests alone (eh-os D-121); `main` is added only
      # once a ruleset protects it, which the trust cannot require (eh-os#1056).
      registering = subsection(development, "## Registering builds with EHOS")

      assert code_blocks(registering) == [
               """
               ehosctl login https://<installation>        # once per installation; opens the browser
               run=$(gh run list -w ci.yml -e push -b main -s success -L 1 --json databaseId -q '.[0].databaseId')
               rm -rf _build/deploy
               gh run download "$run" -n ehos-deployment -D _build/deploy
               ehosctl apps register _build/deploy/ehos.bundle/ehos.manifest.json
               ehosctl trusts add --app test --repo <owner>/<repository> --ref 'refs/pull/*/merge'
               gh variable set EHOSCTL_URL --body https://<installation>
               gh variable set EHOSCTL_CA_PEM < <the installation's ca.crt>   # only if it has its own CA
               """
             ]

      refute registering =~ "--ref refs/heads/main"

      assert lines_with(registering, "first protect `main`") == [
               "first protect `main` with a ruleset that lets nothing onto it but a merged pull request and that no"
             ]

      # CI previews a pull request only where the repository turns previews on (eh-os D-156),
      # and says what each costs; a build is otherwise deployed by a person.
      previews = subsection(development, "## Previews of pull requests")

      assert code_blocks(previews) == []

      assert lines_with(previews, "EHOS_PREVIEWS") == [
               "of its own, `test-pr-<number>`. `gh variable set EHOS_PREVIEWS --body true` turns them on, and",
               "`gh variable delete EHOS_PREVIEWS` off, `preview-remove` with them: open pull requests' previews"
             ]

      assert lines_with(development, "--build latest --ref refs/pull/<number>/merge") == [
               "with `--build latest --ref refs/pull/<number>/merge` below. A preview (above) is such a candidate"
             ]

      # Every download goes where git ignores it, so `git add .` commits no manifest
      # (ehos-tools#295).
      assert lines_with(development, "-n ehos-deployment") == [
               ~s(gh run download "$run" -n ehos-deployment -D _build/deploy),
               "gh run download <run> -n ehos-deployment -D _build/deploy"
             ]

      refute development =~ ~r/[ (]deploy\/(ehos\.manifest\.json|image)/
      assert lines_with(content(new_project, ".gitignore"), "_build") == ["/_build/"]

      assert lines_with(development, "mix ehos_contract.check") == [
               "mix ehos_contract.check           # the whole-program rules, each finding named in rules.md",
               "test. `mix ehos_contract.check` names what the contract declares and nothing implements yet: that"
             ]

      assert lines_with(content(new_project, "README.md"), "ehosctl verify") == [
               "- `ehosctl verify` checks what CI checks, and has EHOS check `ehos.yaml` and the manifest."
             ]
    end

    test "names the application in commands as EHOS does, with dashes" do
      igniter = phx_test_project(app_name: :my_shop) |> run_installer()

      assert lines_with(content(igniter, "DEVELOPMENT.md"), "ehosctl deploy my-shop") == [
               "ehosctl deploy my-shop --env my-shop-try --manifest _build/deploy/ehos.bundle/ehos.manifest.json --preview",
               "ehosctl deploy my-shop --env my-shop-try --build latest --ref refs/heads/main"
             ]

      assert content(igniter, "README.md") =~
               "ehosctl deploy my-shop --env my-shop-try --create-env \\\n  --build latest --ref refs/heads/main\n"
    end

    # Before 0.9.0, ARCHITECTURE.md and TESTING.md were written once and never again.
    test "puts its section on top of an ARCHITECTURE.md an earlier version wrote, and says so",
         %{install: install, new_project: new_project} do
      igniter = project_with("ARCHITECTURE.md", "# Architecture\n\nOurs.\n") |> run_installer()

      assert content(igniter, "ARCHITECTURE.md") ==
               section_of(content(new_project, "ARCHITECTURE.md"), "architecture") <>
                 "\n# Architecture\n\nOurs.\n"

      assert notices_with(igniter, "has a section of the template's") == [@architecture_notice]
      assert notices_with(install, "has a section of the template's") == []
    end

    for {path, name, version, example, newline} <- [
          {"ARCHITECTURE.md", "architecture", "0.3.0", false, "\n"},
          {"ARCHITECTURE.md", "architecture", "0.7.0", true, "\r\n"},
          {"TESTING.md", "testing", "0.3.0", true, "\n"},
          {"TESTING.md", "testing", "0.8.0", false, "\r\n"}
        ] do
      test "replaces #{path} still as #{version} wrote it " <>
             "#{if example, do: "with", else: "without"} --example, " <>
             "in #{if newline == "\r\n", do: "CRLF", else: "LF"}, with the seed",
           %{new_project: new_project} do
        earlier =
          unquote(name)
          |> earlier_seed(unquote(version), unquote(example))
          |> String.replace("\n", unquote(newline))

        igniter = project_with(unquote(path), earlier) |> run_installer()

        assert content(igniter, unquote(path)) == content(new_project, unquote(path))
        assert notices_with(igniter, "has a section of the template's") == []
      end
    end

    # 0.9 put its section on top of the file, untouched below it.
    test "replaces an ARCHITECTURE.md 0.9 put its section on top of, still as before below it",
         %{new_project: new_project} do
      upgraded_by_09 =
        section_of(content(new_project, "ARCHITECTURE.md"), "architecture") <>
          "\n" <> earlier_seed("architecture", "0.5.0", false)

      igniter = project_with("ARCHITECTURE.md", upgraded_by_09) |> run_installer()

      assert content(igniter, "ARCHITECTURE.md") == content(new_project, "ARCHITECTURE.md")
    end

    # 0.2 wrote the root AGENTS.md as its section alone, which a later run makes the seed again.
    test "keeps the seed's sentence on the example when it writes the seed again without --example",
         %{example: example, new_project: new_project} do
      agents = content(example, "AGENTS.md")

      again =
        example
        |> replace_file("AGENTS.md", section_of(agents, "agents"))
        |> apply_igniter!()
        |> run_installer()

      assert content(again, "AGENTS.md") == agents

      assert item(agents, "**A command**") == """
             - **A command** is declared in a contract, decided by its implementation, and dispatched by the
               engine, which appends what was decided to the event log. The example is
               `lib/test/contracts/entries.ex`, implemented by `lib/test/entries/entry.ex` and
               served under `/api`.\
             """

      assert item(content(new_project, "AGENTS.md"), "**A command**") == """
             - **A command** is declared in a contract, decided by its implementation, and dispatched by the
               engine, which appends what was decided to the event log.\
             """
    end

    # ehos-tools#1346: the section is rewritten in every project, an upgraded one included, whose
    # domain keeps its capabilities hidden: the rule holds there too, and asks nothing of it.
    test "says where an AI assistant's default lives, true of a domain that keeps it hidden",
         %{new_project: new_project} do
      contracts = content(new_project, "lib/test/contracts/AGENTS.md")

      assert item(contracts, "**What an AI assistant sees") == """
             - **What an AI assistant sees is the domain's default** (`EhosContract.Assistant`), unless a
               contract answers for itself in its own module, to open, hide, feature or give guidance; only a
               contract features a capability. A domain that does not implement it keeps every capability
               hidden, and opening them is the team's decision. The domain `ehos_app` writes with `--example`
               lists each command, query and recorded event, and the person confirms each command and
               recording. A query is never confirmed: hide, in its contract, a query whose answer the person
               should not give to an assistant. `mix ehos_contract.assistant` writes what is open. Opening a
               capability does not authorize it: the credential still decides each call.\
             """

      assert item(contracts, "**`mix ehos_contract.check`") == """
             - **`mix ehos_contract.check` passes with no finding**, except the notice
               `capabilities-without-assistant` while the team keeps its capabilities hidden. It runs in
               `mix precommit`, beside the schema check.\
             """
    end

    test "writes the contract rules without --example too", %{new_project: new_project} do
      contracts = content(new_project, "lib/test/contracts/AGENTS.md")
      dir = Path.dirname(Install.contract_docs())

      assert lines_with(contracts, dir) == [
               "- `#{dir}/getting-started.md`: the whole loop, from a contract to a command",
               "- `#{dir}/contract.md`: how to write a domain and a contract;",
               "- `#{dir}/refusals.md`: what will not compile, each refusal by its code;",
               "- `#{dir}/rules.md`: what `mix ehos_contract.check` reports, each finding by name;",
               "- `#{dir}/authorization.md`: how `by:` becomes the capabilities EHOS grants;",
               "- `#{dir}/dsl/contract-dsl.md` and `dsl/domain-dsl.md` beside it: every key of both"
             ]
    end

    test "points agents at the contract reference where the sparse dependency puts it",
         %{example: example} do
      docs = Install.contract_docs()
      assert docs == "deps/ehos_contract/packages/ehos_contract/docs/contract.md"

      paths = ["AGENTS.md", "README.md", "lib/test/domain.ex", "lib/test/contracts/entries.ex"]

      assert Map.new(paths, &{&1, lines_with(content(example, &1), docs)}) == %{
               "AGENTS.md" => [
                 "  one; the engine's reference is `#{docs}`. `emit` refuses anything a contract"
               ],
               "README.md" => [
                 "- [`ehos_contract`](https://github.com/EmpoweredHouse/ehos_contract) is the contract " <>
                   "engine: the domain and contract DSLs, dispatch, the event log. " <>
                   "Read `#{docs}`, and the rest of `docs/` beside it."
               ],
               "lib/test/domain.ex" => [
                 "  and its roles `test.<actor>`. The vocabulary is in `#{docs}`.",
                 "  # `#{docs}`."
               ],
               "lib/test/contracts/entries.ex" => [
                 "  `#{docs}`. A run of the business across contracts is a module of its own, `use"
               ]
             }
    end

    test "writes an Apache-2.0 LICENSE with a holder to fill in, and keeps one of the project's own",
         %{install: install} do
      license = content(install, "LICENSE")

      assert license |> String.split("\n") |> Enum.take(2) == [
               "                                 Apache License",
               "                           Version 2.0, January 2004"
             ]

      assert lines_with(license, "Copyright #{Date.utc_today().year}") == [
               "   Copyright #{Date.utc_today().year} [name of copyright owner]"
             ]

      assert notices_with(install, "LICENSE is the Apache License 2.0") == [@license_notice]

      assert lines_with(content(install, "README.md"), "LICENSE") == [
               "The terms are in [LICENSE](LICENSE). If they are not the terms that the application takes, change",
               "LICENSE."
             ]

      own = project_with("LICENSE", "MIT\n") |> run_installer()
      assert content(own, "LICENSE") == "MIT\n"
      refute content(own, "README.md") =~ "Apache"
      assert notices_with(own, "LICENSE is the Apache License 2.0") == []
    end

    test "writes the LICENSE in the name --license-holder gives, and keeps it on a second run" do
      igniter = install(["--license-holder", " Acme Sp. z o.o. "])

      assert lines_with(content(igniter, "LICENSE"), "Copyright #{Date.utc_today().year}") == [
               "   Copyright #{Date.utc_today().year} Acme Sp. z o.o."
             ]

      assert notices_with(igniter, "LICENSE is the Apache License 2.0") == [
               """
               LICENSE is the Apache License 2.0, with Acme Sp. z o.o. as the copyright holder.
               If the application takes other terms, change LICENSE before the first push.
               """
             ]

      again =
        igniter
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", ["--license-holder", "Other"])

      assert content(again, "LICENSE") == content(igniter, "LICENSE")
      assert notices_with(again, "LICENSE is the Apache License 2.0") == []
    end

    test "takes a blank --license-holder as none" do
      igniter = install(["--license-holder", " "])

      assert lines_with(content(igniter, "LICENSE"), "Copyright #{Date.utc_today().year}") == [
               "   Copyright #{Date.utc_today().year} [name of copyright owner]"
             ]

      assert notices_with(igniter, "LICENSE is the Apache License 2.0") == [@license_notice]
    end

    test "refuses a --license-holder of more than one line, and writes nothing" do
      for holder <- ["Acme\nOther", "Acme\rOther"] do
        assert install(["--license-holder", holder]).issues == [
                 "--license-holder is the name of the copyright holder, on one line. Give it without a line break."
               ]
      end
    end

    test "ignores .plans/, once" do
      igniter =
        project_with(".gitignore", "/_build/\n")
        |> run_installer()
        |> apply_igniter!()
        |> run_installer()

      assert content(igniter, ".gitignore") ==
               "/_build/\n\n# Working plans, which are history, not current truth.\n/.plans/\n"
    end

    test "names the design system in managed sections alone", %{example: example} do
      paths =
        Enum.map(@managed, &elem(&1, 0)) ++
          ["ARCHITECTURE.md", "TESTING.md", @pull_request_template]

      naming = Enum.filter(paths, &(content(example, &1) =~ Install.design_system()))

      outside_sections =
        Enum.filter(naming, &(unmanaged(content(example, &1)) =~ Install.design_system()))

      assert naming == ["AGENTS.md", "README.md", "lib/test_web/AGENTS.md"]
      assert outside_sections == []
    end

    test "writes docs whose relative links resolve in the project", %{example: example} do
      files = Map.keys(example.assigns.test_files)

      dangling =
        for doc <- files,
            String.ends_with?(doc, ".md"),
            [_, target] <- Regex.scan(~r/\]\(([^)\s]+)\)/, content(example, doc)),
            not String.match?(target, ~r/\A(https?|mailto):|\A#/),
            path = target |> String.split("#") |> hd() |> Path.expand("/" <> Path.dirname(doc)),
            path = String.trim_leading(path, "/"),
            not Enum.any?(files, &(&1 == path or String.starts_with?(&1, path <> "/"))),
            do: "#{doc} -> #{target}"

      assert dangling == []
    end

    test "keeps each guide within the budget the harness test holds it to", %{example: example} do
      over =
        for {path, _} <- @managed,
            lines = example |> content(path) |> String.split("\n") |> length(),
            budget = Map.get(@budgets, path, 200),
            lines > budget,
            do: "#{path}: #{lines} lines (budget #{budget})"

      assert over == []
    end

    # 0.3.0 to 0.8.1 copied the skills into .agents/skills and linked them from .claude/skills.
    test "removes the skills an earlier version copied, unless changed, and unlinks them" do
      fixtures = "test/fixtures/skills_0.8.1"

      project =
        fixtures
        |> Path.join("**")
        |> Path.wildcard()
        |> Enum.filter(&File.regular?/1)
        |> Enum.reject(&String.ends_with?(&1, "/plan/SKILL.md"))
        |> Enum.reduce(phx_test_project(), fn file, igniter ->
          path = Path.join(".agents/skills", Path.relative_to(file, fixtures))
          with_file(igniter, path, File.read!(file))
        end)
        |> with_file(".agents/skills/plan/SKILL.md", "# Our plan\n")
        |> with_file(".agents/skills/ship/notes.md", "# Ours\n")

      igniter = run_installer(project)

      assert Enum.sort(igniter.rms -- [@phoenix_icon]) == [
               ".agents/skills/elixir-anti-patterns-review/LICENSE",
               ".agents/skills/elixir-anti-patterns-review/SKILL.md",
               ".agents/skills/elixir-anti-patterns-review/references/code.md",
               ".agents/skills/elixir-anti-patterns-review/references/design.md",
               ".agents/skills/elixir-anti-patterns-review/references/macros.md",
               ".agents/skills/elixir-anti-patterns-review/references/process.md",
               ".agents/skills/review/SKILL.md",
               ".agents/skills/review/references/checklist.md",
               ".agents/skills/ship/SKILL.md"
             ]

      assert unlink_tasks(igniter) == [{"ehos_app.unlink_skills", []}]

      assert notices_with(igniter, "* .agents/skills/") == [
               """
               The skills are the plugins' now, which .claude/settings.json enables:
               /ehos-core:plan, /ehos-app:ship, /ehos-app:review and
               /ehos-app:elixir-anti-patterns-review. The installer removed the copies an earlier
               version wrote, and kept these, which were changed since or are reached through a link
               to a directory other projects may share:

                 * .agents/skills/plan/SKILL.md

               Delete them to use the plugin's, or keep them as skills of the project's own.
               """
             ]

      again = igniter |> apply_igniter!() |> run_installer()
      assert unlink_tasks(again) == []
    end

    # The LICENSE was released with no newline at its end; a project has it with one.
    test "removes the skill's LICENSE as a project has it, with a newline at its end" do
      license = File.read!("test/fixtures/skills_0.8.1/elixir-anti-patterns-review/LICENSE")
      refute String.ends_with?(license, "\n")

      igniter =
        phx_test_project()
        |> with_file(".agents/skills/elixir-anti-patterns-review/LICENSE", license <> "\n")
        |> run_installer()

      assert igniter.rms -- [@phoenix_icon] == [
               ".agents/skills/elixir-anti-patterns-review/LICENSE"
             ]
    end

    test "enables the ehos-app, ehos-core and ehos-contract plugins in .claude/settings.json, at their tags, and the review gate",
         %{new_project: new_project} do
      %{ref: app} = plugin("ehos-app")
      %{ref: contract} = plugin("ehos-contract")
      written = content(new_project, ".claude/settings.json")

      # The hook's command is long; its parts are the next test's.
      [plugins, gate] = String.split(written, "\n  \"hooks\": ", parts: 2)

      assert JSON.decode!(~s({"hooks": ) <> gate)["hooks"] == review_hooks()

      assert plugins <> "\n" == """
             {
               "extraKnownMarketplaces": {
                 "ehos-app": {
                   "source": {
                     "source": "github",
                     "repo": "EmpoweredHouse/ehos-tools",
                     "ref": "#{app}",
                     "path": ".claude-plugin/ehos-app.json"
                   }
                 },
                 "ehos-contract": {
                   "source": {
                     "source": "github",
                     "repo": "EmpoweredHouse/ehos_contract",
                     "ref": "#{contract}"
                   }
                 }
               },
               "enabledPlugins": {
                 "ehos-app@ehos-app": true,
                 "ehos-core@ehos-app": true,
                 "ehos-contract@ehos-contract": true,
                 "ehos-app@ehos-tools": false
               },
             """

      assert content(new_project, ".codex/config.toml") == EhosApp.CodexPlugins.config()
      assert content(new_project, "AGENTS.md") =~ "read the exact `SKILL.md` and references"
      assert content(new_project, "DEVELOPMENT.md") =~ "mix ehos_app.review check"
      assert content(new_project, "DEVELOPMENT.md") =~ "the three plugins and nested instructions"
      refute Map.has_key?(new_project.rewrite.sources, ".agents/ehos-skills.json")
    end

    test "migrates the previous generated Codex config on upgrade", %{new_project: project} do
      old = File.read!("test/fixtures/codex-t31.toml")
      upgraded = project |> with_file(".codex/config.toml", old) |> run_installer()
      assert content(upgraded, ".codex/config.toml") == EhosApp.CodexPlugins.config()
      assert content(upgraded, ".codex/config.toml") =~ "ehos-app@ehos-app"
    end

    test "preserves disabled plugins and unrelated settings when migrating", %{
      new_project: project
    } do
      old = File.read!("test/fixtures/codex-t31.toml")

      customize = fn config ->
        "model = \"team-model\"\n" <> String.replace(config, "enabled = true", "enabled = false")
      end

      upgraded = project |> with_file(".codex/config.toml", customize.(old)) |> run_installer()

      # ehos-core is new to the config, and off with ehos-app, which the developer turned off
      # (T-33).
      assert content(upgraded, ".codex/config.toml") ==
               EhosApp.CodexPlugins.config() |> customize.()
    end

    test "adds ehos-core enabled where the moved ehos-app is on and another plugin is off", %{
      new_project: project
    } do
      old =
        "test/fixtures/codex-t31.toml"
        |> File.read!()
        |> String.replace(
          ~s([plugins."eh-os-contract@eh-os-contract"]\nenabled = true),
          ~s([plugins."eh-os-contract@eh-os-contract"]\nenabled = false)
        )

      upgraded = project |> with_file(".codex/config.toml", old) |> run_installer()

      assert content(upgraded, ".codex/config.toml") ==
               String.replace(
                 EhosApp.CodexPlugins.config(),
                 ~s([plugins."ehos-contract@ehos-contract"]\nenabled = true),
                 ~s([plugins."ehos-contract@ehos-contract"]\nenabled = false)
               )
    end

    # An existing config is the developer's (T-31): the notice says what to merge, ehos-core
    # with it (T-33).
    test "names ehos-core in the settings to merge into a config an earlier version wrote",
         %{new_project: project} do
      earlier =
        EhosApp.CodexPlugins.config()
        |> String.replace(~s([plugins."ehos-core@ehos-app"]\nenabled = true\n\n), "")
        |> String.replace(Install.plugin().commit, String.duplicate("0", 40))

      refute earlier =~ "ehos-core"

      igniter = project |> with_file(".codex/config.toml", earlier) |> run_installer()

      assert content(igniter, ".codex/config.toml") == earlier

      assert [notice] =
               Enum.filter(igniter.notices, &String.contains?(&1, "Kept .codex/config.toml"))

      assert notice =~ EhosApp.CodexPlugins.config()
      assert notice =~ ~s([plugins."ehos-core@ehos-app"]\nenabled = true)
    end

    test "preserves project-owned Codex configuration and skills", %{new_project: project} do
      custom = "model = \"team-model\"\n"

      igniter =
        project
        |> with_file(".codex/config.toml", custom)
        |> with_file(".agents/skills/team/SKILL.md", "# Team\n")
        |> run_installer()

      assert content(igniter, ".codex/config.toml") == custom
      assert content(igniter, ".agents/skills/team/SKILL.md") == "# Team\n"
      assert Enum.any?(igniter.notices, &String.contains?(&1, "Kept .codex/config.toml"))
    end

    # The gate's own behaviour is EhosApp.Review's, tested there; this is the hook that runs it.
    # Exit status 2 is the gate's refusal; any other failure refuses as well. Past its timeout
    # Claude Code runs the command, and a first gate compiles every dependency.
    test "runs the review gate before gh opens a pull request, refusing whenever it cannot run" do
      assert gate_hook() == %{
               "type" => "command",
               "command" =>
                 "input=$(cat) || { echo 'The review gate could not read the hook input, " <>
                   "so the command is refused.' >&2; exit 2; }; " <>
                   ~s(case "$input" in *gh*pr*create*|*gh*pr*new*\) ;; *\) exit 0 ;; esac; ) <>
                   ~s(cd "$CLAUDE_PROJECT_DIR" && printf '%s' "$input" | ) <>
                   "MIX_ENV=dev mix ehos_app.review gate; rc=$?; " <>
                   ~s(if [ "$rc" -eq 0 ] || [ "$rc" -eq 2 ]; then exit "$rc"; fi; ) <>
                   "echo 'The review gate (MIX_ENV=dev mix ehos_app.review gate) failed to run, " <>
                   "so the pull request is refused. Fix the error above and try again.' >&2; exit 2",
               "timeout" => 600,
               "statusMessage" => "Checking that this change was reviewed"
             }
    end

    test "adds the review gate beside the developer's own hooks, once" do
      settings = """
      {
        "hooks": {
          "PreToolUse": [
            {"matcher": "Edit", "hooks": [{"type": "command", "command": "mix format"}]}
          ],
          "Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]
        }
      }
      """

      igniter = settings |> with_settings() |> apply_igniter!()

      assert settings(igniter)["hooks"] == %{
               "PreToolUse" => [
                 %{
                   "matcher" => "Edit",
                   "hooks" => [%{"type" => "command", "command" => "mix format"}]
                 },
                 %{"matcher" => "Bash", "hooks" => [gate_hook()]}
               ],
               "Stop" => [%{"hooks" => [%{"type" => "command", "command" => "say done"}]}]
             }

      igniter |> run_installer() |> assert_unchanged()
    end

    # The installer pins the plugin by a released tag (T-15). plugin.json may be ahead of it from
    # the merge that raises it until the pull request that moves the pin to its tag; a network test
    # holds the tag to the pinned commit.
    test "pins the plugin by the tag of a version no later than its plugin.json says" do
      %{name: name, ref: ref, version: pinned} = Install.plugin()

      version =
        "../../plugins/#{name}/.claude-plugin/plugin.json"
        |> File.read!()
        |> JSON.decode!()
        |> Map.fetch!("version")

      assert ref == "#{name}-v#{pinned}"

      assert Version.compare(pinned, version) in [:lt, :eq],
             "the pin #{pinned} is ahead of plugin.json's #{version}"
    end

    # Claude Code registers a marketplace under the name in its file, which has to be the key the
    # settings give it (T-16). It publishes ehos-core beside the plugin, the way of working every
    # application uses with it (T-33).
    test "names a marketplace file in ehos-tools that publishes the plugin under its marketplace's name" do
      %{name: name, marketplace: marketplace, path: path} = Install.plugin()
      manifest = "../../#{path}" |> File.read!() |> JSON.decode!()

      assert manifest["name"] == marketplace

      assert Enum.map(manifest["plugins"], &Map.take(&1, ["name", "source"])) == [
               %{"name" => name, "source" => "./plugins/#{name}"},
               %{"name" => "ehos-core", "source" => "./plugins/ehos-core"}
             ]
    end

    test "keeps the developer's settings in their order, and moves an earlier tag of the plugin" do
      settings = """
      {
        "permissions": {"allow": ["Bash(mix test:*)"]},
        "extraKnownMarketplaces": {
          "ehos-app": {
            "source": {"source": "github", "repo": "EmpoweredHouse/ehos-tools", "ref": "ehos-app-v0.0.1"}
          }
        }
      }
      """

      igniter = settings |> with_settings() |> apply_igniter!()
      written = content(igniter, ".claude/settings.json")

      assert written
             |> Jason.decode!(objects: :ordered_objects)
             |> Map.fetch!(:values)
             |> Enum.map(&elem(&1, 0)) ==
               ["permissions", "extraKnownMarketplaces", "enabledPlugins", "hooks"]

      assert JSON.decode!(written) == %{
               "permissions" => %{"allow" => ["Bash(mix test:*)"]},
               "extraKnownMarketplaces" => %{
                 "ehos-app" => app_marketplace(),
                 "ehos-contract" => contract_marketplace()
               },
               "enabledPlugins" => %{
                 "ehos-app@ehos-app" => true,
                 "ehos-core@ehos-app" => true,
                 "ehos-contract@ehos-contract" => true,
                 "ehos-app@ehos-tools" => false
               },
               "hooks" => review_hooks()
             }

      igniter |> run_installer() |> assert_unchanged()
    end

    # An application an earlier version generated enables ehos-app and ehos-contract alone; the
    # way of working comes with the next installer (T-33).
    test "enables ehos-core in an application an earlier version generated, after ehos-app",
         %{new_project: new_project} do
      new_settings = content(new_project, ".claude/settings.json")
      earlier = String.replace(new_settings, ~s|\n    "ehos-core@ehos-app": true,|, "")
      refute earlier =~ "ehos-core"

      igniter = with_settings(earlier)
      assert content(igniter, ".claude/settings.json") == new_settings

      igniter |> apply_igniter!() |> run_installer() |> assert_unchanged()
    end

    test "keeps ehos-core off where the developer turned it off", %{new_project: new_project} do
      off =
        new_project
        |> content(".claude/settings.json")
        |> String.replace(~s|"ehos-core@ehos-app": true|, ~s|"ehos-core@ehos-app": false|)

      igniter = with_settings(off)
      assert content(igniter, ".claude/settings.json") == off

      igniter |> apply_igniter!() |> run_installer() |> assert_unchanged()
    end

    # 0.9 named the plugin's marketplace ehos-tools, which EHOS's own repositories pin at another
    # tag (T-16).
    test "renames the marketplace 0.9 named ehos-tools to ehos-app, in its place",
         %{new_project: new_project} do
      new_settings = content(new_project, ".claude/settings.json")

      written_by_09 =
        new_settings
        |> String.replace(~s|,\n    "ehos-app@ehos-tools": false|, "")
        |> String.replace(~s|"ehos-app": {|, ~s|"ehos-tools": {|)
        |> String.replace(Install.plugin().ref, "ehos-app-v0.1.0")
        |> String.replace(~s|,\n        "path": ".claude-plugin/ehos-app.json"|, "")
        |> String.replace(~s|\n    "ehos-core@ehos-app": true,|, "")
        |> String.replace("ehos-app@ehos-app", "ehos-app@ehos-tools")

      assert Map.take(JSON.decode!(written_by_09), ["extraKnownMarketplaces", "enabledPlugins"]) ==
               %{
                 "extraKnownMarketplaces" => %{
                   "ehos-tools" => %{
                     "source" => %{
                       "source" => "github",
                       "repo" => "EmpoweredHouse/ehos-tools",
                       "ref" => "ehos-app-v0.1.0"
                     }
                   },
                   "ehos-contract" => contract_marketplace()
                 },
                 "enabledPlugins" => %{
                   "ehos-app@ehos-tools" => true,
                   "ehos-contract@ehos-contract" => true
                 }
               }

      igniter = with_settings(written_by_09)

      assert content(igniter, ".claude/settings.json") == new_settings

      igniter
      |> apply_igniter!()
      |> run_installer()
      |> assert_unchanged()
    end

    test "drops the plugin's entry under ehos-tools where one under ehos-app is already there" do
      settings = """
      {
        "extraKnownMarketplaces": {
          "ehos-tools": {"source": {"source": "github", "repo": "EmpoweredHouse/ehos-tools", "ref": "ehos-app-v0.1.0"}}
        },
        "enabledPlugins": {"ehos-app@ehos-tools": false, "ehos-app@ehos-app": false}
      }
      """

      assert settings |> with_settings() |> settings() == %{
               "extraKnownMarketplaces" => %{
                 "ehos-app" => app_marketplace(),
                 "ehos-contract" => contract_marketplace()
               },
               "enabledPlugins" => %{
                 "ehos-app@ehos-app" => false,
                 "ehos-core@ehos-app" => false,
                 "ehos-contract@ehos-contract" => true,
                 "ehos-app@ehos-tools" => false
               },
               "hooks" => review_hooks()
             }
    end

    test "renames the marketplace 0.9 named ehos-tools where a plugin turned off is the other one there" do
      settings = """
      {
        "extraKnownMarketplaces": {
          "ehos-tools": {"source": {"source": "github", "repo": "EmpoweredHouse/ehos-tools", "ref": "ehos-app-v0.1.0"}}
        },
        "enabledPlugins": {"ehos-app@ehos-tools": true, "ehos-dev@ehos-tools": false}
      }
      """

      assert settings |> with_settings() |> settings() == %{
               "extraKnownMarketplaces" => %{
                 "ehos-app" => app_marketplace(),
                 "ehos-contract" => contract_marketplace()
               },
               "enabledPlugins" => %{
                 "ehos-app@ehos-app" => true,
                 "ehos-core@ehos-app" => true,
                 "ehos-dev@ehos-tools" => false,
                 "ehos-contract@ehos-contract" => true,
                 "ehos-app@ehos-tools" => false
               },
               "hooks" => review_hooks()
             }
    end

    test "removes the marketplace 0.9 named ehos-tools where the template's ehos-app is there too" do
      settings = """
      {
        "extraKnownMarketplaces": {
          "ehos-tools": {"source": {"source": "github", "repo": "EmpoweredHouse/ehos-tools", "ref": "ehos-app-v0.1.0"}},
          "ehos-app": {"source": {"source": "github", "repo": "EmpoweredHouse/ehos-tools", "ref": "#{Install.plugin().ref}", "path": ".claude-plugin/ehos-app.json"}}
        }
      }
      """

      assert settings |> with_settings() |> settings() == %{
               "extraKnownMarketplaces" => %{
                 "ehos-app" => app_marketplace(),
                 "ehos-contract" => contract_marketplace()
               },
               "enabledPlugins" => %{
                 "ehos-app@ehos-app" => true,
                 "ehos-core@ehos-app" => true,
                 "ehos-contract@ehos-contract" => true,
                 "ehos-app@ehos-tools" => false
               },
               "hooks" => review_hooks()
             }
    end

    test "keeps the plugin on where it was on under ehos-tools and off under ehos-app" do
      settings = """
      {
        "extraKnownMarketplaces": {
          "ehos-tools": {"source": {"source": "github", "repo": "EmpoweredHouse/ehos-tools", "ref": "ehos-app-v0.1.0"}}
        },
        "enabledPlugins": {"ehos-app@ehos-tools": true, "ehos-app@ehos-app": false}
      }
      """

      assert settings |> with_settings() |> settings() == %{
               "extraKnownMarketplaces" => %{
                 "ehos-app" => app_marketplace(),
                 "ehos-contract" => contract_marketplace()
               },
               "enabledPlugins" => %{
                 "ehos-app@ehos-app" => true,
                 "ehos-core@ehos-app" => true,
                 "ehos-contract@ehos-contract" => true,
                 "ehos-app@ehos-tools" => false
               },
               "hooks" => review_hooks()
             }
    end

    test "writes the developer's settings with their own indent and line ends",
         %{new_project: new_project} do
      settings = "{\r\n\t\"permissions\": {\r\n\t\t\"allow\": []\r\n\t}\r\n}\r\n"

      written =
        settings |> with_settings() |> apply_igniter!() |> content(".claude/settings.json")

      # The template's settings, after the developer's, indented by tabs, with CRLF line ends.
      assert written ==
               new_project
               |> content(".claude/settings.json")
               |> String.replace("{\n", ~s({\n  "permissions": {\n    "allow": []\n  },\n),
                 global: false
               )
               |> String.replace(~r/^(?:  )+/m, &String.duplicate("\t", div(byte_size(&1), 2)))
               |> String.replace("\n", "\r\n")
    end

    # 0.9.0's settings name ehos_contract's plugin at a tag a later version moves.
    test "moves an earlier tag of ehos_contract's plugin" do
      igniter = with_settings(contract_settings("ehos-contract-plugin-v0.0.1"))

      assert settings(igniter)["extraKnownMarketplaces"]["ehos-contract"] ==
               contract_marketplace()

      assert notices_with(igniter, "the marketplace ehos-contract as") == []
    end

    test "keeps a later tag of ehos_contract's plugin, and says so" do
      later = "ehos-contract-plugin-v99.0.0"
      igniter = with_settings(contract_settings(later))

      assert settings(igniter)["extraKnownMarketplaces"]["ehos-contract"] == %{
               "source" => %{
                 "source" => "github",
                 "repo" => "EmpoweredHouse/ehos_contract",
                 "ref" => later
               }
             }

      assert notices_with(igniter, "the marketplace ehos-contract as") == [
               kept_notice(plugin("ehos-contract"), "EmpoweredHouse/ehos_contract", later)
             ]
    end

    test "says how to move Phoenix's rules out of an AGENTS.md from ehos_app 0.2",
         %{install: install, new_project: new_project} do
      agents =
        "<!-- ehos_app:agents -->\nOld rules\n<!-- /ehos_app:agents -->\n\n" <> @phoenix_agents

      igniter = project_with("AGENTS.md", agents) |> run_installer()

      assert content(igniter, "AGENTS.md") ==
               section_of(content(new_project, "AGENTS.md"), "agents") <> "\n" <> @phoenix_agents

      refute Igniter.exists?(igniter, "docs/phoenix.md")
      assert notices_with(igniter, "into\ndocs/phoenix.md") == [@phoenix_rules_notice]
      assert notices_with(install, "docs/phoenix.md") == []
    end

    test "leaves a nested AGENTS.md the developer cut down to the EHOS section as it is",
         %{new_project: new_project} do
      section = section_of(content(new_project, "lib/test_web/AGENTS.md"), "web")

      again =
        new_project
        |> replace_file("lib/test_web/AGENTS.md", section)
        |> apply_igniter!()
        |> run_installer()

      assert content(again, "lib/test_web/AGENTS.md") == section
    end

    test "leaves an EHOS section alone when its end marker is gone" do
      agents = "<!-- ehos_app:agents -->\nRules the developer rewrote\n\n# Phoenix rules\n"
      igniter = project_with("AGENTS.md", agents) |> run_installer()

      assert content(igniter, "AGENTS.md") == agents
    end

    for {how, readme} <- [
          {"in a section of its own",
           "# Shop\n\nWhat it does.\n\n## Running it\n\nTo start your Phoenix server:\n\n* `mix setup`\n"},
          {"above notes of its own",
           "# Shop\n\nTo start your Phoenix server:\n\n" <> String.duplicate("Our notes.\n", 40)}
        ] do
      test "keeps a README of the project's own that still quotes Phoenix's sentence #{how}",
           %{new_project: new_project} do
        section = section_of(content(new_project, "README.md"), "readme")
        igniter = project_with("README.md", unquote(readme)) |> run_installer()

        assert content(igniter, "README.md") == section <> "\n" <> unquote(readme)
      end
    end

    test "keeps Phoenix's README with a few lines of the developer's at the end",
         %{new_project: new_project} do
      section = section_of(content(new_project, "README.md"), "readme")

      readme =
        String.replace(phoenix_readme(), "# Test", "# Shop") <> "\n## Deploying\n\nfly deploy\n"

      igniter = project_with("README.md", readme) |> run_installer()

      assert content(igniter, "README.md") == section <> "\n" <> readme
    end

    test "tells a project whose own AGENTS.md has no row for docs/elixir.md to add one",
         %{install: install} do
      igniter = project_with("AGENTS.md", "# Our rules\n") |> run_installer()

      assert notices_with(igniter, "docs/elixir.md says") == [@elixir_doc_notice]
      assert notices_with(install, "Add it to AGENTS.md's \"Where to read\"") == []
    end

    # #1518: ehos-core:plan reads the application's part of a plan there.
    test "tells a project whose own AGENTS.md has no row for docs/planning.md to add one",
         %{install: install} do
      igniter = project_with("AGENTS.md", "# Our rules\n") |> run_installer()

      assert notices_with(igniter, "docs/planning.md is") == [@planning_doc_notice]
      assert Igniter.exists?(igniter, "docs/planning.md")
      assert notices_with(install, "docs/planning.md is") == []
    end

    # ehos-tools#1518: ehos-app 0.16.0 has no retro, so the sentence an earlier version wrote names
    # ehos-core's; the rest of the developer's file stays as it is.
    # A real upgrade has read none of the project's files: the file is dropped from the test
    # project's sources before the run.
    test "names ehos-core's retro in the docs/platform-issues.md an earlier version wrote" do
      igniter =
        "docs/platform-issues.md"
        |> project_with(@earlier_platform_issues)
        |> unread("docs/platform-issues.md")
        |> run_installer()

      assert content(igniter, "docs/platform-issues.md") ==
               String.replace(@earlier_platform_issues, "ehos-app:retro", "ehos-core:retro")

      assert notices_with(igniter, "docs/platform-issues.md names") == []

      again =
        igniter |> apply_igniter!() |> unread("docs/platform-issues.md") |> run_installer()

      assert content(again, "docs/platform-issues.md") ==
               content(igniter, "docs/platform-issues.md")
    end

    test "names ehos-core's retro in the sentence an earlier version wrote, and tells of another mention" do
      earlier = @earlier_platform_issues <> "\nRun `/ehos-app:retro` after each pull request.\n"

      igniter =
        "docs/platform-issues.md"
        |> project_with(earlier)
        |> unread("docs/platform-issues.md")
        |> run_installer()

      assert content(igniter, "docs/platform-issues.md") ==
               String.replace(
                 earlier,
                 "`/ehos-app:retro` keeps it.",
                 "`/ehos-core:retro` keeps it."
               )

      assert notices_with(igniter, "docs/platform-issues.md names") == [
               @platform_issues_retro_notice
             ]
    end

    test "leaves a docs/platform-issues.md that does not name ehos-app's retro as it is" do
      igniter =
        "docs/platform-issues.md"
        |> project_with("# Ours\n")
        |> unread("docs/platform-issues.md")
        |> run_installer()

      assert content(igniter, "docs/platform-issues.md") == "# Ours\n"
      assert notices_with(igniter, "docs/platform-issues.md names") == []
    end

    test "tells a project whose docs/platform-issues.md names ehos-app's retro in its own words" do
      own = "# Ours\n\nRun `/ehos-app:retro`\nafter each pull request.\n"

      igniter =
        "docs/platform-issues.md"
        |> project_with(own)
        |> unread("docs/platform-issues.md")
        |> run_installer()

      assert content(igniter, "docs/platform-issues.md") == own

      assert notices_with(igniter, "docs/platform-issues.md names") == [
               @platform_issues_retro_notice
             ]
    end

    # ehos-tools#706: the file and the section's link reach an earlier project, the row does not.
    test "tells a project whose own AGENTS.md has no row for docs/platform-issues.md to add one",
         %{install: install} do
      igniter = project_with("AGENTS.md", "# Our rules\n") |> run_installer()

      assert notices_with(igniter, "docs/platform-issues.md lists") == [@platform_issues_notice]
      assert Igniter.exists?(igniter, "docs/platform-issues.md")
      assert notices_with(install, "docs/platform-issues.md lists") == []

      # Named in the application's own text, but not listed: it is still told to add the row.
      named =
        project_with(
          "AGENTS.md",
          "# Our rules\n\n[docs/platform-issues.md](docs/platform-issues.md)\n"
        )
        |> run_installer()

      assert notices_with(named, "docs/platform-issues.md lists") == [@platform_issues_notice]

      listed =
        project_with("AGENTS.md", """
        # Our rules

        ## Where to read

        | Area | Doc |
        | --- | --- |
        | What we asked of the platform | [docs/platform-issues.md](docs/platform-issues.md) |

        ## Gotchas
        """)
        |> run_installer()

      assert notices_with(listed, "docs/platform-issues.md lists") == []

      # A table last in the file, written with CRLF and a space after its heading, still counts.
      crlf =
        project_with(
          "AGENTS.md",
          "# Our rules\r\n\r\n## Where to read \r\n\r\n" <>
            "| Ours | [docs/platform-issues.md](docs/platform-issues.md) |\r\n"
        )
        |> run_installer()

      assert notices_with(crlf, "docs/platform-issues.md lists") == []
    end

    test "keeps an ARCHITECTURE.md an earlier version wrote once the developer changed a line",
         %{new_project: new_project} do
      changed = earlier_seed("architecture", "0.7.0", false) <> "\nOurs.\n"
      igniter = project_with("ARCHITECTURE.md", changed) |> run_installer()

      assert content(igniter, "ARCHITECTURE.md") ==
               section_of(content(new_project, "ARCHITECTURE.md"), "architecture") <>
                 "\n" <> changed

      assert notices_with(igniter, "has a section of the template's") == [@architecture_notice]
    end

    # The section comes last and says nothing, so the review workflow fails a pull request
    # opened from the template until its author fills it in.
    test "ends the pull request template with a Review section the author has to fill in",
         %{new_project: new_project} do
      template = content(new_project, @pull_request_template)

      assert [_, review] = String.split(template, "\n## Review\n")

      assert review == """

             <!-- What each of the two reviews of the pre-pr-review skill found, with the skills each invoked,
             and what became of each finding: fixed, no change needed (why), or a follow-up issue. Or that the
             change is documentation alone. CI's `review section` check fails while this section is empty.
             In a public repository, a defect that may be a security one is not written here, or in an issue,
             until its fix is released: report it privately to the repository that owns it. An assistant sends
             that report only on the user's go. A defect that only this change had, and that it no longer has,
             is written here as usual. -->
             """

      assert EhosApp.Review.pull_request_body(template) ==
               {:error,
                "the pull request's `## Review` section is empty: say what each review found " <>
                  "and what became of each finding, or that the change is documentation alone. " <>
                  "Then edit the description: re-running the job reads the description it had."}

      assert EhosApp.Review.pull_request_body(template <> "\nNothing found.\n") == :ok
    end

    for version <- ["0.14.0", "0.21.0", "0.27.0", "0.46.0", "0.52.0"] do
      test "replaces the pull request template #{version} wrote", %{new_project: new_project} do
        upgraded =
          phx_test_project()
          |> with_file(
            @pull_request_template,
            File.read!("test/fixtures/pull_request_template_#{unquote(version)}.md")
          )
          |> run_installer()

        assert content(upgraded, @pull_request_template) ==
                 content(new_project, @pull_request_template)
      end
    end

    for version <- ["0.21.0", "0.27.0", "0.46.0", "0.52.0"] do
      test "leaves a pull request template #{version} wrote once the developer changed it" do
        edited =
          File.read!("test/fixtures/pull_request_template_#{unquote(version)}.md") <>
            "- [ ] Screenshots attached\n"

        kept = phx_test_project() |> with_file(@pull_request_template, edited) |> run_installer()

        assert content(kept, @pull_request_template) == edited
        assert notices_with(kept, "has no `## Review` section") == []
      end
    end

    test "leaves a pull request template 0.14.0 wrote once the developer changed it, and says to add a Review section" do
      changed =
        File.read!("test/fixtures/pull_request_template_0.14.0.md") <>
          "- [ ] Screenshots attached\n"

      kept = phx_test_project() |> with_file(@pull_request_template, changed) |> run_installer()

      assert content(kept, @pull_request_template) == changed
      assert notices_with(kept, "has no `## Review` section") == [@review_notice]
    end

    # The workflow reads a heading in a comment or in code as no section at all.
    for {how, template, notices} <- [
          {"in a comment as no section", "## What\n\n<!--\n## Review\n-->\n", [@review_notice]},
          {"in a code block as no section", "## What\n\n```md\n## Review\n```\n",
           [@review_notice]},
          {"of its own as the section", "## What\n\n## Review\n\n<!-- Fill this in. -->\n", []}
        ] do
      test "reads a Review heading #{how}, as the review workflow reads a description" do
        igniter =
          phx_test_project()
          |> with_file(@pull_request_template, unquote(template))
          |> run_installer()

        assert notices_with(igniter, "has no `## Review` section") == unquote(notices)
      end
    end

    test "keeps a hook of the developer's that runs the review gate, without adding the template's" do
      settings = """
      {
        "hooks": {
          "PreToolUse": [
            {"matcher": "Bash", "hooks": [{"type": "command", "command": "cd app && MIX_ENV=dev mix ehos_app.review gate"}]}
          ]
        }
      }
      """

      assert settings(with_settings(settings))["hooks"] == %{
               "PreToolUse" => [
                 %{
                   "matcher" => "Bash",
                   "hooks" => [
                     %{
                       "type" => "command",
                       "command" => "cd app && MIX_ENV=dev mix ehos_app.review gate"
                     }
                   ]
                 }
               ]
             }
    end

    test "keeps an ehos-tools marketplace of the developer's, and a plugin turned off there" do
      developers = %{
        "source" => %{
          "source" => "github",
          "repo" => "EmpoweredHouse/ehos-tools",
          "ref" => "ehos-dev-v0.4.0"
        }
      }

      settings = """
      {
        "extraKnownMarketplaces": {
          "ehos-tools": {"source": {"source": "github", "repo": "EmpoweredHouse/ehos-tools", "ref": "ehos-dev-v0.4.0"}}
        },
        "enabledPlugins": {"ehos-dev@ehos-tools": true, "ehos-app@ehos-tools": false}
      }
      """

      assert settings |> with_settings() |> settings() == %{
               "extraKnownMarketplaces" => %{
                 "ehos-tools" => developers,
                 "ehos-app" => app_marketplace(),
                 "ehos-contract" => contract_marketplace()
               },
               "enabledPlugins" => %{
                 "ehos-dev@ehos-tools" => true,
                 "ehos-app@ehos-tools" => false,
                 "ehos-app@ehos-app" => false,
                 "ehos-core@ehos-app" => false,
                 "ehos-contract@ehos-contract" => true
               },
               "hooks" => review_hooks()
             }
    end

    # What an earlier run wrote for a fork of the developer's is not a decline of ehos-app, so
    # ehos-core comes on, as it does where this run turns ehos-app off for the fork (T-33).
    test "enables ehos-core where an earlier run turned ehos-app off for an ehos-tools of the developer's" do
      settings = """
      {
        "extraKnownMarketplaces": {
          "ehos-tools": {"source": {"source": "github", "repo": "MyOrg/ehos-tools", "ref": "ehos-app-v0.1.0"}},
          "ehos-app": {"source": {"source": "github", "repo": "EmpoweredHouse/ehos-tools", "ref": "ehos-app-v0.15.0", "path": ".claude-plugin/ehos-app.json"}}
        },
        "enabledPlugins": {"ehos-app@ehos-tools": true, "ehos-app@ehos-app": false}
      }
      """

      assert settings |> with_settings() |> settings() == %{
               "extraKnownMarketplaces" => %{
                 "ehos-tools" => %{
                   "source" => %{
                     "source" => "github",
                     "repo" => "MyOrg/ehos-tools",
                     "ref" => "ehos-app-v0.1.0"
                   }
                 },
                 "ehos-app" => app_marketplace(),
                 "ehos-contract" => contract_marketplace()
               },
               "enabledPlugins" => %{
                 "ehos-app@ehos-tools" => true,
                 "ehos-app@ehos-app" => false,
                 "ehos-core@ehos-app" => true,
                 "ehos-contract@ehos-contract" => true
               },
               "hooks" => review_hooks()
             }
    end

    # An entry left under the former name with no marketplace of that name is no fork: the
    # developer's ehos-app@ehos-app false is a decline (T-33).
    test "keeps ehos-core off where ehos-app is off and an entry under ehos-tools has no marketplace" do
      settings = """
      {
        "extraKnownMarketplaces": {
          "ehos-app": {"source": {"source": "github", "repo": "EmpoweredHouse/ehos-tools", "ref": "ehos-app-v0.15.0", "path": ".claude-plugin/ehos-app.json"}}
        },
        "enabledPlugins": {"ehos-app@ehos-tools": true, "ehos-app@ehos-app": false}
      }
      """

      plugins = settings |> with_settings() |> settings() |> Map.fetch!("enabledPlugins")

      assert Map.take(plugins, ["ehos-app@ehos-app", "ehos-core@ehos-app"]) == %{
               "ehos-app@ehos-app" => false,
               "ehos-core@ehos-app" => false
             }
    end

    test "keeps ehos-core off where ehos-app is off and the ehos-tools marketplace has no source" do
      settings = """
      {
        "extraKnownMarketplaces": {
          "ehos-tools": {},
          "ehos-app": {"source": {"source": "github", "repo": "EmpoweredHouse/ehos-tools", "ref": "ehos-app-v0.15.0", "path": ".claude-plugin/ehos-app.json"}}
        },
        "enabledPlugins": {"ehos-app@ehos-tools": true, "ehos-app@ehos-app": false}
      }
      """

      plugins = settings |> with_settings() |> settings() |> Map.fetch!("enabledPlugins")

      assert Map.take(plugins, ["ehos-app@ehos-app", "ehos-core@ehos-app"]) == %{
               "ehos-app@ehos-app" => false,
               "ehos-core@ehos-app" => false
             }
    end

    test "turns the plugin off from ehos-app where the developer enables it from an ehos-tools of their own" do
      settings = """
      {
        "extraKnownMarketplaces": {
          "ehos-tools": {"source": {"source": "github", "repo": "MyOrg/ehos-tools", "ref": "ehos-app-v0.1.0"}}
        },
        "enabledPlugins": {"ehos-app@ehos-tools": true}
      }
      """

      igniter = with_settings(settings)

      assert settings(igniter) == %{
               "extraKnownMarketplaces" => %{
                 "ehos-tools" => %{
                   "source" => %{
                     "source" => "github",
                     "repo" => "MyOrg/ehos-tools",
                     "ref" => "ehos-app-v0.1.0"
                   }
                 },
                 "ehos-app" => app_marketplace(),
                 "ehos-contract" => contract_marketplace()
               },
               "enabledPlugins" => %{
                 "ehos-app@ehos-tools" => true,
                 "ehos-app@ehos-app" => false,
                 "ehos-core@ehos-app" => true,
                 "ehos-contract@ehos-contract" => true
               },
               "hooks" => review_hooks()
             }

      assert notices_with(igniter, "turn ehos-app@ehos-app on") == [
               """
               .claude/settings.json enables ehos-app@ehos-tools, from
               MyOrg/ehos-tools at ehos-app-v0.1.0,
               which is not the template's, so the installer kept it and turned ehos-app@ehos-app off. To take the
               template's plugin, turn ehos-app@ehos-app on and remove ehos-app@ehos-tools.
               """
             ]
    end

    test "keeps the marketplace 0.9 named ehos-tools for another plugin enabled from it" do
      settings = """
      {
        "extraKnownMarketplaces": {
          "ehos-tools": {"source": {"source": "github", "repo": "EmpoweredHouse/ehos-tools", "ref": "ehos-app-v0.1.0"}}
        },
        "enabledPlugins": {"ehos-app@ehos-tools": true, "ehos-dev@ehos-tools": true}
      }
      """

      assert settings |> with_settings() |> settings() == %{
               "extraKnownMarketplaces" => %{
                 "ehos-tools" => %{
                   "source" => %{
                     "source" => "github",
                     "repo" => "EmpoweredHouse/ehos-tools",
                     "ref" => "ehos-app-v0.1.0"
                   }
                 },
                 "ehos-app" => app_marketplace(),
                 "ehos-contract" => contract_marketplace()
               },
               "enabledPlugins" => %{
                 "ehos-app@ehos-app" => true,
                 "ehos-core@ehos-app" => true,
                 "ehos-dev@ehos-tools" => true,
                 "ehos-contract@ehos-contract" => true,
                 "ehos-app@ehos-tools" => false
               },
               "hooks" => review_hooks()
             }
    end

    # T-59: the new project's settings turn the README's install for the user off, and the
    # developer may turn it on again. Their `false` alone is what 0.9 wrote when they turned the
    # plugin off, which the tests of the marketplace 0.9 named ehos-tools hold.
    test "keeps the developer's ehos-app@ehos-tools turned on" do
      settings = ~s|{"enabledPlugins": {"ehos-app@ehos-tools": true}}\n|
      igniter = with_settings(settings)

      assert settings(igniter)["enabledPlugins"] == %{
               "ehos-app@ehos-tools" => true,
               "ehos-app@ehos-app" => true,
               "ehos-core@ehos-app" => true,
               "ehos-contract@ehos-contract" => true
             }

      igniter |> apply_igniter!() |> run_installer() |> assert_unchanged()
    end

    # T-59's entry has the name 0.9 gave the plugin, but with no marketplace of that name it is no
    # decline from 0.9: an entry the developer removed comes back on.
    test "reads the template's ehos-app@ehos-tools, off, as no decline",
         %{new_project: new_project} do
      without_entries =
        new_project
        |> content(".claude/settings.json")
        |> String.replace(~s|\n    "ehos-app@ehos-app": true,|, "")
        |> String.replace(~s|\n    "ehos-core@ehos-app": true,|, "")

      assert settings(with_settings(without_entries))["enabledPlugins"] == %{
               "ehos-app@ehos-app" => true,
               "ehos-core@ehos-app" => true,
               "ehos-contract@ehos-contract" => true,
               "ehos-app@ehos-tools" => false
             }
    end

    # Only T-59's id needs its former marketplace to count as a decline: another plugin turned off
    # under its former name stays off, also where the developer removed that marketplace.
    test "keeps ehos-contract off where it was off under its former name, with no marketplace" do
      settings = ~s|{"enabledPlugins": {"eh-os-contract@eh-os-contract": false}}\n|

      assert settings(with_settings(settings))["enabledPlugins"]["ehos-contract@ehos-contract"] ==
               false
    end

    test "keeps a path the developer gave the ehos-app marketplace" do
      settings =
        ~s|{"extraKnownMarketplaces": {"ehos-app": {"source": {"source": "github", | <>
          ~s|"repo": "EmpoweredHouse/ehos-tools", "ref": "#{Install.plugin().ref}", | <>
          ~s|"path": ".claude-plugin/marketplace.json"}}}}\n|

      assert settings(with_settings(settings))["extraKnownMarketplaces"]["ehos-app"] == %{
               "source" => %{
                 "source" => "github",
                 "repo" => "EmpoweredHouse/ehos-tools",
                 "ref" => Install.plugin().ref,
                 "path" => ".claude-plugin/marketplace.json"
               }
             }
    end

    test "leaves settings that already enable every plugin as they are, however they are laid out",
         %{new_project: new_project} do
      compact =
        new_project
        |> content(".claude/settings.json")
        |> Jason.decode!(objects: :ordered_objects)
        |> Jason.encode!()

      again =
        new_project
        |> replace_file(".claude/settings.json", compact)
        |> apply_igniter!()
        |> run_installer()

      assert content(again, ".claude/settings.json") == compact
    end

    test "keeps a marketplace pinned to another ref, and a plugin the developer turned off" do
      settings = """
      {
        "extraKnownMarketplaces": {
          "ehos-app": {"source": {"source": "github", "repo": "EmpoweredHouse/ehos-tools", "ref": "main"}}
        },
        "enabledPlugins": {"ehos-app@ehos-app": false}
      }
      """

      igniter = with_settings(settings)

      assert settings(igniter) == %{
               "extraKnownMarketplaces" => %{
                 "ehos-app" => %{
                   "source" => %{
                     "source" => "github",
                     "repo" => "EmpoweredHouse/ehos-tools",
                     "ref" => "main"
                   }
                 },
                 "ehos-contract" => contract_marketplace()
               },
               "enabledPlugins" => %{
                 "ehos-app@ehos-app" => false,
                 "ehos-core@ehos-app" => false,
                 "ehos-contract@ehos-contract" => true,
                 "ehos-app@ehos-tools" => false
               },
               "hooks" => review_hooks()
             }

      assert notices_with(igniter, "the marketplace ehos-app as") == [
               kept_notice(Install.plugin(), "EmpoweredHouse/ehos-tools", "main")
             ]
    end

    for {what, repo, ref} <- [
          {"a later release of the plugin", "EmpoweredHouse/ehos-tools", "ehos-app-v99.0.0"},
          {"a marketplace on another repository", "someone/ehos-tools", "ehos-app-v0.0.1"}
        ] do
      test "keeps #{what}" do
        settings =
          ~s|{"extraKnownMarketplaces": {"ehos-app": {"source": | <>
            ~s|{"source": "github", "repo": "#{unquote(repo)}", "ref": "#{unquote(ref)}"}}}}\n|

        igniter = with_settings(settings)

        assert settings(igniter)["extraKnownMarketplaces"]["ehos-app"] == %{
                 "source" => %{
                   "source" => "github",
                   "repo" => unquote(repo),
                   "ref" => unquote(ref)
                 }
               }

        assert notices_with(igniter, "so the\ninstaller kept it") == [
                 kept_notice(Install.plugin(), unquote(repo), unquote(ref))
               ]
      end
    end

    # One test per shape, so each runs the installer once within ExUnit's timeout for a test.
    for settings <- [
          ~s|{"extraKnownMarketplaces": false}\n|,
          ~s|{"extraKnownMarketplaces": {"ehos-app": {"source": {"ref": {"tag": "x"}}}}}\n|,
          ~s|{"extraKnownMarketplaces": []}\n|,
          ~s|{"extraKnownMarketplaces": {"ehos-app": "x"}}\n|,
          ~s|{"enabledPlugins": true}\n|,
          ~s|{"extraKnownMarketplaces": {"ehos-contract": {"source": {"ref": 1}}}}\n|,
          ~s|{"hooks": []}\n|,
          ~s|{"hooks": {"PreToolUse": {}}}\n|,
          ~s|{"hooks": {"PreToolUse": ["x"]}}\n|
        ] do
      test "leaves settings of another shape alone, and says what to add: #{String.trim(settings)}",
           %{new_project: new_project} do
        igniter = with_settings(unquote(settings))

        assert content(igniter, ".claude/settings.json") == unquote(settings)
        assert warnings_with(igniter, ".claude/settings.json") == [settings_warning(new_project)]
      end
    end

    test "leaves settings that are not a JSON object alone, and says what to add",
         %{new_project: new_project} do
      igniter = with_settings("[]\n")

      assert content(igniter, ".claude/settings.json") == "[]\n"
      assert warnings_with(igniter, ".claude/settings.json") == [settings_warning(new_project)]
    end

    test "licenses no project an earlier version generated without a LICENSE" do
      igniter = project_with("ehos.yaml", "schema: ehos.yaml/v2\n") |> run_installer()

      refute Igniter.exists?(igniter, "LICENSE")
      assert lines_with(content(igniter, "README.md"), "LICENSE") == []
    end
  end

  # The test project with a file the developer has, written through Igniter and applied.
  defp project_with(path, content) do
    phx_test_project() |> developers_file(path, content) |> apply_igniter!()
  end

  defp developers_file(igniter, path, content) do
    Igniter.create_or_update_file(igniter, path, content, fn source ->
      Rewrite.Source.update(source, :content, fn _ -> content end)
    end)
  end

  defp run_installer(igniter), do: Igniter.compose_task(igniter, "ehos_app.install", [])

  defp unread(igniter, path), do: %{igniter | rewrite: Rewrite.drop(igniter.rewrite, [path])}

  # The installer run on the test project with `.claude/settings.json` as the developer has it.
  defp with_settings(settings) do
    phx_test_project() |> with_file(".claude/settings.json", settings) |> run_installer()
  end

  defp settings(igniter), do: igniter |> content(".claude/settings.json") |> JSON.decode!()

  defp gate_hook, do: Install.review_gate_hook() |> Jason.encode!() |> JSON.decode!()

  defp review_hooks, do: %{"PreToolUse" => [%{"matcher" => "Bash", "hooks" => [gate_hook()]}]}

  defp app_marketplace do
    %{
      "source" => %{
        "source" => "github",
        "repo" => "EmpoweredHouse/ehos-tools",
        "ref" => Install.plugin().ref,
        "path" => ".claude-plugin/ehos-app.json"
      }
    }
  end

  defp contract_settings(ref) do
    ~s|{"extraKnownMarketplaces": {"ehos-contract": {"source": | <>
      ~s|{"source": "github", "repo": "EmpoweredHouse/ehos_contract", "ref": "#{ref}"}}}}\n|
  end

  defp contract_marketplace do
    %{
      "source" => %{
        "source" => "github",
        "repo" => "EmpoweredHouse/ehos_contract",
        "ref" => plugin("ehos-contract").ref
      }
    }
  end

  # What the installer says when it keeps a marketplace that is not its plugin's earlier release.
  # ehos-core comes from ehos-app's marketplace (T-33).
  defp kept_plugins(%{name: "ehos-app"}),
    do:
      "ehos-app@ehos-app and ehos-core@ehos-app, where they are enabled, come from there.\n" <>
        "That source has to publish each of them that is enabled."

  defp kept_plugins(plugin),
    do: "#{plugin.name}@#{plugin.marketplace}, where it is enabled, comes from there."

  defp kept_notice(plugin, repo, ref) do
    """
    .claude/settings.json names the marketplace #{plugin.marketplace} as
    #{repo} at #{ref}, which is
    not an earlier release of the #{plugin.name} plugin from #{plugin.repo}, so the
    installer kept it: #{kept_plugins(plugin)}
    This version of ehos_app pins #{plugin.ref}.
    """
  end

  # What the installer says when it cannot read the settings: what to add, as a new project has it.
  defp settings_warning(new_project) do
    """
    .claude/settings.json is not JSON the installer can read: an object, whose
    extraKnownMarketplaces, each marketplace there, its source, and enabledPlugins are
    objects too, and whose hooks are an object whose PreToolUse is a list of objects. The
    installer left it alone, so the plugins ehos-app, ehos-core and ehos-contract
    are not enabled and the review gate is not set up. Add to it:

    """ <> content(new_project, ".claude/settings.json") <> "\n"
  end

  defp notices_with(igniter, fragment), do: Enum.filter(igniter.notices, &(&1 =~ fragment))

  defp warnings_with(igniter, fragment), do: Enum.filter(igniter.warnings, &(&1 =~ fragment))

  defp unlink_tasks(igniter),
    do: Enum.filter(igniter.tasks, &(elem(&1, 0) == "ehos_app.unlink_skills"))

  defp section(name), do: ~r/<!-- ehos_app:#{name} -->.*?<!-- \/ehos_app:#{name} -->\n?/s

  # The section of the template's named `name`, between its markers, as written in `content`.
  defp section_of(content, name) do
    [section] = Regex.run(section(name), content)
    section
  end

  # What is left of a file without the template's sections.
  defp unmanaged(content) do
    Enum.reduce(@managed, content, fn {_, name}, rest ->
      String.replace(rest, section(name), "")
    end)
  end

  # The list item of `doc` whose first line holds `fragment`, with the lines it continues on.
  defp item(doc, fragment) do
    {_, [first | rest]} =
      doc |> String.split("\n") |> Enum.split_while(&(not String.contains?(&1, fragment)))

    Enum.join([first | Enum.take_while(rest, &String.starts_with?(&1, "  "))], "\n")
  end

  # The headings of a Markdown document, in order, leaving out lines in fenced code.
  defp headings(doc) do
    {headings, _fenced?} =
      doc
      |> String.split("\n")
      |> Enum.reduce({[], false}, fn line, {headings, fenced?} ->
        cond do
          String.starts_with?(String.trim_leading(line), "```") -> {headings, not fenced?}
          not fenced? and line =~ ~r/\A#+ / -> {[line | headings], fenced?}
          true -> {headings, fenced?}
        end
      end)

    Enum.reverse(headings)
  end

  # From `heading` to the next heading of its level or above.
  defp subsection(doc, heading) do
    [level] = Regex.run(~r/\A#+/, heading)
    {_, [^heading | rest]} = doc |> String.split("\n") |> Enum.split_while(&(&1 != heading))
    next = ~r/\A\#{1,#{byte_size(level)}} /

    Enum.join([heading | Enum.take_while(rest, &(not (&1 =~ next)))], "\n")
  end

  # The contents of each fenced code block of `doc`, as written, indentation included.
  defp code_blocks(doc) do
    ~r/^ *```[a-z]*\n(.*?)^ *```$/ms
    |> Regex.scan(doc, capture: :all_but_first)
    |> List.flatten()
  end

  # The README phx.new writes, rendered from the template of the phx_new this package tests
  # against, so that a change to it in a later Phoenix fails here rather than in a project.
  defp phoenix_readme do
    Mix.Project.deps_paths()
    |> Map.fetch!(:phx_new)
    |> Path.join("templates/phx_single/README.md.eex")
    |> File.read!()
    |> EEx.eval_string(assigns: [app_module: "Test"])
  end

  # The file as 0.3.0 to 0.8.1 wrote it for this project, from that version's template.
  defp earlier_seed(name, version, example) do
    EEx.eval_file("priv/templates/ehos_app.install/earlier/#{name}-#{version}.md.eex",
      assigns: [
        app: :test,
        module: "Test",
        web: "TestWeb",
        web_port: 4000,
        health_port: 4001,
        example: example
      ]
    )
  end
end
