---
name: elixir
description: Use before writing or changing Elixir or a test in an application built on EHOS, and when a review asks why code should take one shape — the template's rules on behaviours and Hammox mocks, queries, changesets and migrations, pages, control flow, return values and options, factories and test names. The rules on how a function is written hold in a contract's parts too.
---

# Writing Elixir in an EHOS application

These are the template's rules for the code of the application: a way out to another system, a
context, a form, a query, a page, a job, a test. A contract's part (a decider, a read model, a
query, a policy, an effect) follows `lib/<app>/contracts/AGENTS.md` and the engine's behaviours for
what it does, and rules 8, 10, 11, 13 and 14 for how its functions are written.
[Control flow](references/control-flow.md), "In a contract's part", has the exceptions.

## First, read the application's own

Read `docs/elixir.md` before writing, where the application has one. Its first section is the
template's, the same rules as this skill; what is below it is the application's, and wins where
the two differ. Read also the nested `AGENTS.md` of the directory you are changing, and
`TESTING.md` before you write a test.

Then read the reference for what you are writing:

| You are writing | Reference |
| --- | --- |
| A context, a call to an outside system, EHOS's APIs, mail, the clock, randomness, the environment, an Oban worker | [Behaviours](references/behaviours.md) |
| A test, a mock, a factory | [Tests](references/testing.md) |
| A context, its boundary, a query, a changeset, a table, a migration, what a job answers, a page or controller | [Data and pages](references/data.md) |
| Any function: what it branches on, `with`, a pipeline | [Control flow](references/control-flow.md) |
| Any function: what it answers and takes, how it reads a value, lists, names, processes, docs | [Style](references/style.md) |

## The rules, in one place

Each is explained, with an example, in its reference.

1. **A collaborator a caller's test replaces is a behaviour**, `<App>.<Name>`, with its
   implementation `<App>.<Name>Impl` in the same file and `current/0` choosing between them, and
   each `@callback` has a `@doc` saying what it does, what it returns and how it fails. That is
   every way out of the application (an outside system, EHOS's APIs, mail), and every module of
   its own whose callers' tests should not run it, such as a context a page calls. A contract's
   part gets none (it implements the behaviour its contract generates), nor does a pure module (a
   calculation, a parser, a formatter) or an Oban worker, which calls its collaborators through
   their `current()`. A call that acts on an outside system as a step of a process is a
   contract's effect, which `calls:` an `external`; the client the effect uses is the way out.
2. **A test replaces a behaviour with a Hammox mock**, which `config/test.exs` names once. A test
   never swaps an implementation with `Application.put_env/3` or `System.put_env/2`.
3. **No test hook in production code**: no canned answer, process to notify or delay read from
   configuration for a test's sake. A test that needs one mocks the behaviour instead.
   Configuration that differs by environment for every reader (`server: false` in tests) is not a
   hook.
4. **The clock, randomness, generated ids and the process environment are ways out** when a test
   must say what they return. `config/runtime.exs` reads environment variables; code that must
   read one at run time does so through the application's `Env` behaviour, never
   `System.get_env/1` in `lib/`.
5. **A table is read only by the module that owns it.** It answers rows, not queries, and is the
   only module that uses `Ecto.Query`; `test/conventions_test.exs` holds this.
6. **A changeset is for a form or an outside system's answer**, never for a projection, which
   writes with `insert_all`/`update_all`. The contract keeps the invariants; a changeset checks
   input. A page's form shows the changeset's errors, with no HTML `required` on an input that can
   be hidden.
7. **A page or controller orchestrates**: params in, one domain call, render. It neither composes
   domain calls nor reshapes domain data, and what goes over the wire (names, dates, URLs) is
   shaped by its `*HTML` or `*JSON` module. The sign-in pipeline and the actor's checks are not
   domain calls, and are never mocked.
8. **Control flow stays flat, and each construct has one job**: clauses for an argument's shape,
   `if` for one boolean, `case` for the shape of one value, `cond` for three or more unrelated
   conditions, `with` for two or more steps that can fail. So a `with` of one step is a `case`,
   and `if record do` is a `case` with a `nil` branch. No block of one inside another, no pipe
   into one. A `with` has no `else` when each step answers its own failure and the caller wants it
   as it is; an `else` lists the shapes it translates, with no catch-all but where every failure
   gets one handling.
9. **Tests build data with factories**, read as scenarios, and compare the whole answer with `==`:
   the happy path first in a `describe`, private helpers at the bottom of the file, no `impl` in a
   test's name, and no literal for what the factory gave.
10. **A moduledoc says what the module is.** It may cite a platform decision (`eh-os D-112`) or a
    contract's `source:`, which a reader can follow; never a task id, a ticket or a plan. A
    comment says why; no comment separates sections, and no code is left commented out or unused.
11. **Every public function has a `@spec`**, and its answer says how it can fail: `{:ok, value}`
    or `{:error, reason}` where it can, its value where it cannot, a struct or `nil` for one row
    looked up. A failure is never `:error`, `false` or a sentence. `rescue` stands only in a way
    out, around a library that raises. An `@impl` needs no `@spec`, nor does a function component,
    which declares `attr` and `slot` and lives in `components/` or a `*_html.ex`.
12. **Each area is a boundary**, where the application has Boundary: the root module, the web,
    and each context, whose root module declares `use Boundary` with the siblings it uses
    (`<App>.Repo`, another context) in `deps:`. The root exports a context the web calls; the web
    never reaches the repo.
13. **Code says what it expects**: `struct.field` or `Map.fetch!/2` for a key that must be there
    (not in settings that hold a secret, which the error prints), `Map.get/3` for one with a
    default, never `||` as the default of a value that can be `false`. A `case` on a value of the
    application's own has no `_ ->`: an unexpected one crashes. A catch-all is for input from
    outside. An id from a URL or an event is cast first: one that is no id is a row that is not
    there, not a crash.
14. **Options and constants are named**: `\\` only on a public function and only for `opts`, read
    with `Keyword.validate!/2`; a number or a text with a meaning is a module attribute with its
    unit (`@link_ttl_seconds`).
15. **The database sorts, limits, filters and counts**, in the owner's query, not `Enum` after
    `Repo.all/1`. **Rows that arrive together are written together**, a page or a file in one
    `Repo.insert_all/3`, not one `Repo.insert/2` for each row. One statement takes 65,535
    parameters, one for each field of each row: more rows go through `Enum.chunk_every/2`, in one
    transaction, so that a refused row leaves none of them written. An `insert_all` that fails
    quotes the row, so rows from outside pass a changeset that checks what the table checks. A
    filter on the rows that belong to a row asks `exists/1`, not a `join` with `distinct`; an
    export of a table is a stream. In a transaction that goes on after a refusal, the statement
    that may be refused has `on_conflict:` or `mode: :savepoint`.
16. **A migration is made by its generator**: `mix ecto.gen.migration <name>`, or
    `mix ehos_contract.gen.migration` for a read model's table. Its version is the time the
    command ran, never a number written or rounded by hand: two branches can write the same one,
    and Ecto then refuses to run, or passes over the second where the first has run. It adds the
    indexes its queries use, the foreign keys' among them; on a table that already has many rows, in
    a migration of their own, with `concurrently: true`, and with the drop and the two attributes
    that `data.md` shows, after a look that no earlier index has its name. With
    `migration_lock: :pg_advisory_lock` it has the drop and the first attribute alone.
17. **A job's answer says what Oban does next**: `:ok` when it is done or its row is gone,
    `{:error, reason}` when a later try can mend it, `{:cancel, reason}` when none can. Its
    `unique:` says which second job is the same one.

## When the application lacks the tools

The rules assume what `ehos_app`'s template brings for them: `docs/elixir.md`, Hammox, ExMachina,
Credo and Boundary, `test/support/mocks.ex` with `setup_mocks/1`, `test/support/factories.ex` and
`test/conventions_test.exs`. Look for them before you rely on them. Where they are missing:

- Tell the user, and propose taking the release of `ehos_app` that brings them, as
  `DEVELOPMENT.md`, "Keeping it current", says (its dependency moved to the release, then
  `mix deps.get` and `mix ehos_app.install`), once `ehos_app`'s `CHANGELOG.md` names one. Do not add
  the libraries or the files by hand: that leaves a fork of what the template keeps. Credo, the
  conventions test and Boundary ask something of existing code, so the installer gives them to
  a new project alone, and tells any other how to adopt them: follow its notice, with the user.
- Until then, write new code in the shape the rules give, with what the application has, and
  leave its existing tests' way of replacing an outside system as it is unless the user asks.
  Code that predates the rules is not a finding to fix in passing.

## When a rule does not fit

Say which rule, why, and what you did instead, in the pull request; do not bend the code around it
silently. A rule the application changes for good goes in its part of `docs/elixir.md`.
