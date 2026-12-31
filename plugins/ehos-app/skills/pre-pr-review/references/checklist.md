# Review checklist

One section per lens in [lenses.md](lenses.md), which says which lenses a change triggers. Mark each
item PASS / FAIL / N/A; a FAIL is a finding. Each item names the file or check that is the source of
truth; the reasoning lives in the doc named in the heading, not here.

## Contracts — `lib/<app>/contracts/AGENTS.md`

- [ ] Every business fact the change records is an event its contract declares; the
      implementation emits nothing outside the command's `emits:`.
- [ ] Every new command has a test that dispatches it, and every new invariant a `rejected`
      scenario; `mix ehos_contract.check` passes with no new finding.
- [ ] A published event (`publish ... as: "<domain>.<...>.v<n>"`) is not changed in place: a new
      shape is a new version, since another application consumes it.
- [ ] A changed `promise`, `deadline` or `cadence` is called out in the PR for the process owner,
      who approves the contract.
- [ ] A policy or an effect delivered `:at_least_once` names what makes a second delivery
      harmless, and nothing slow or outside the database runs `:in_transaction`.

## Credentials — `ARCHITECTURE.md`

- [ ] Every route to `EhosContract.Plug` goes through a pipeline with `EhosContract.Auth.Plug`;
      no command is reachable without the credential EHOS issued, except a request with a valid
      account session through the context function the web layer's `AGENTS.md` names for accounts
      (eh-os D-242).
- [ ] A page issues a command through a context function that calls `EhosContract.call/3` with the
      actor `EhosContract.Auth.Session.actor/2` gave for that event. Nothing a person sends through
      a page, a controller or `/api` (a form, an upload, an import they start there) reaches
      `EhosContract.dispatch/3`, from a page, a controller or a context, nor goes as a `:system`
      actor, but for the job the next item allows and an account's request through the context
      function the web layer's `AGENTS.md` names for accounts (eh-os D-242); a scheduled job, the
      sample-data seed and a task run from a shell may. No module in `lib/` but the seed acts as
      `:sample_data`. A form's params go to `call/3` as the form sent them, with `form: true` and
      the page's `data:`, never converted by hand; an account's form goes to its context as the
      form sent it, which builds the struct through `EhosContract.Form` and dispatches. A page may build its changeset with
      `EhosContract.Form.changeset` for the person's feedback, and hands the context the params,
      never a struct, which only an account's context builds (`Form.to_struct/1`, `struct/2`).
- [ ] A background job a person starts through a page, a controller or `/api` is enqueued only once
      a command the request sent as the person with `call/3` is accepted, and is unique in Oban by
      the person's subject and that command's idempotency key with `period: :infinity`, so a
      duplicate enqueues nothing more while a job with those keys is waiting, running, retrying or
      completed. A job that runs again skips the work already done and does the rest: each `:system`
      command carries its own key, made from the person's subject, the request's key, the command's
      name and, for a command sent once per item, the item's id; other work writes its mark in its
      own transaction; and an outside call passes a key the outside system honours, or is first
      claimed with a unique mark. The job then does only the work around the commands the request
      sent, or runs as a `:system` actor that the domain declares and the command's `by:` names for
      that job, agreed with the process owner, acting only on what the accepted command holds and
      recording the person by the subject of the actor `call/3` was given.
- [ ] `EhosContract.Actor.credential/3` appears only in tests: in the application, an actor built
      with it comes from a credential nobody verified, and `ehos_contract_auth` builds the actor of
      one it verified.
- [ ] A command's `by:` names the actors the process allows, no wider: it becomes the capability
      EHOS grants.
- [ ] `pin_keys: true` and test issuers stay in `config/test.exs`.
- [ ] No secrets in code; input validated at the edge (the contract's fields, Ecto changesets).

## `ehos.yaml` and runtime — `ARCHITECTURE.md`

- [ ] `ehos.yaml` states what the application needs and never how: no host, connection string,
      image or secret; it still validates against the schema its `schema:` names (`ehosctl verify`).
- [ ] The ports the endpoints listen on are the ones `ehos.yaml` declares.
- [ ] `config/runtime.exs` reads only the variables EHOS gives an application, and reads them
      with `System.fetch_env!/1` where a missing one must stop the boot.

## Migrations & rollout — `ARCHITECTURE.md`

- [ ] Reversible: `change` that Ecto can invert, or both `up` and `down`.
- [ ] Rule 16 of `ehos-app:elixir`: a generator made the file, and no one wrote its version by
      hand. The version is a time in UTC. One later than the commit that adds the file was written
      by hand (`TZ=UTC git log --diff-filter=A --date=iso-local --format=%cd -- <file>`). One that
      ends in `00` is a sign and no proof, since the clock gives it once in 60: ask.
- [ ] Rule 16, indexes: a new foreign key, and a column that a query of the change filters or sorts
      by, has its index. On a table that already has many rows in an environment, the index is in a
      migration of its own, with `concurrently: true`: `create index` holds back every write. That
      migration sets `@disable_ddl_transaction true` and `@disable_migration_lock true`, and drops
      the index before it creates it, as `data.md` of `ehos-app:elixir` shows. Without the second
      attribute the migration never ends. A repo with `migration_lock: :pg_advisory_lock` needs the
      first alone. No earlier migration made an index of the same name: Ecto names a unique one on
      the same columns alike, and the drop would take it.
- [ ] New columns are nullable or defaulted; constraints land after the data is clean.
- [ ] Migrations run **before** the new release starts, so the old release must survive the new
      schema: a drop of what the old release uses (`remove`, `drop`, `drop_if_exists`) ships in two
      deploys — code that stops using it first, the drop in a later commit. That is a column, a
      table, an index that its queries need on a large table, and a unique index or constraint that
      its `on_conflict:` relies on, also where `on_conflict: :nothing` names none. A PR carrying
      both is the bug.
- [ ] No DDL outside a migration: the application's runtime role may read and write, never change
      a table.
- [ ] Tables go in the schema EHOS gives the application (`DATABASE_SCHEMA`, the connection's
      search path): a migration names no other schema, and creates none.
- [ ] After a rename or removal, `git grep <old_name>` hits only migration and schema files; any other
      hit (serializer, fixture, template, doc) is stale.

## Other applications — `VISION.md`

- [ ] Nothing reads another application's database, schema or tables.
- [ ] A fact another application needs leaves this one as an event a contract publishes, never
      through a table or an endpoint the other reads.
- [ ] A call that acts on an outside system as a step of a process is a contract's effect, as rule 1
      of `ehos-app:elixir` says.

## App conventions — the nested `AGENTS.md`

- [ ] The rules of the `AGENTS.md` that governs each changed file hold (the root one lists them).
- [ ] Test refactors preserve meaning and follow the project's `TESTING.md`. Style
      no rule names is P2.
- [ ] Moduledocs and comments follow rule 10 of `ehos-app:elixir`, with or without
      `docs/elixir.md`: no separator comments, no dead code.

## How Elixir is written — `ehos-app:elixir`

The rules are `ehos-app:elixir`'s, numbered in its [`SKILL.md`](../../elixir/SKILL.md), "The rules,
in one place", and its references say what each holds; the application's part of `docs/elixir.md`
wins where it differs. Mark each rule by its number, and grade a break in a line the change adds
or rewrites as `lenses.md` says, "Severity". Code the change does not touch is not a finding.
Rule 10 is marked under "App conventions", and rule 16 under "Migrations & rollout".

The items marked *(tools)* need what the template brings (Hammox and `test/support/mocks.ex`,
ExMachina, `test/conventions_test.exs`, Boundary). Where the application has not the one an item
needs, that item is N/A, and the report names the release of `ehos_app` that brings it once its
`CHANGELOG.md` names one. The other items hold in every application, and rules 8, 11, 13 and 14 in
a contract's part too.

- [ ] Rule 1: every way out of the application is a behaviour, also where no test replaces it, and
      so is every other collaborator a caller's test replaces. Each `@callback` has a `@doc`; an
      Oban worker calls its collaborators through their `current()`.
- [ ] Rule 2, mocks *(tools)*: a test replaces a behaviour with a Hammox mock.
- [ ] Rule 2, configuration: no test swaps an implementation with `Application.put_env/3` or
      `System.put_env/2`. In an application without Hammox, a test file that does so already keeps
      its way.
- [ ] Rule 3: no test hook in production code.
- [ ] Rule 4: the clock, randomness, generated ids and the environment are ways out where a test
      says what they return; no `System.get_env` in `lib/`.
- [ ] Rule 5: a table is read only by the module that owns it (`test/conventions_test.exs`).
- [ ] Rule 6: a changeset is for a form or an outside system's answer; no HTML `required` on an
      input that can be hidden, and after an event that adds or removes a form's row, the changeset
      is built again from the params.
- [ ] Rule 7: a page or controller orchestrates, and its `*HTML` or `*JSON` module shapes the wire.
- [ ] Rule 8, nesting: no `case`, `with`, `cond` or `if` block inside another, and no pipe into one.
- [ ] Rule 8, `with`: two steps or more that can fail (one is a `case`), no tagged tuple and no
      `||` in a step. There is no `else` where each step answers its own failure and the caller
      wants it as it is; one that is there lists the shapes it translates, with no catch-all but
      where every failure gets one handling.
- [ ] Rule 8, the construct: clauses for an argument's shape, `if` for a boolean and never for
      whether a record exists, `cond` for three or more unrelated conditions.
- [ ] Rule 9, factories *(tools)*: tests build data with factories.
- [ ] Rule 9, scenarios: tests read as scenarios, and compare the whole answer with `==`.
- [ ] Rule 11: public functions have a `@spec`, but for an `@impl` and a function component that
      declares its `attr` and `slot`; one that can fail answers `{:ok, _}` / `{:error, reason}`,
      never `:error`, `false` or a sentence; `rescue` only in a way out.
- [ ] Rule 12 *(tools)*: a new context declares its boundary, and the root exports only what is
      called.
- [ ] Rule 13: a key that must be there is read so that a missing one raises (in settings that hold
      a secret, with an error that names the key alone), `||` is no default for a value that can be
      `false`, and a `case` on a value of the application's own has no
      catch-all; an id from a URL or an event is cast, and one that is no id is not found.
- [ ] Rule 14: `\\` only for a public function's `opts`, read with `Keyword.validate!/2`; a number
      with a meaning is a named attribute with its unit.
- [ ] Rule 15, reading: the query sorts, limits, filters and counts, not `Enum` after `Repo.all/1`;
      a filter on the rows that belong to a row is an `exists`, and an export of a table a stream.
- [ ] Rule 15, writing: rows that arrive together are one `insert_all`, not an `insert` in a loop;
      past 65,535 parameters they are one for each chunk, all in one transaction;
      rows from outside pass a changeset that checks what the table checks, since the error quotes
      the row, and a projection's have none (rule 6);
      in a transaction that goes on after a refusal, the statement that may be refused has
      `on_conflict:` or `mode: :savepoint`.
- [ ] Rule 17: a job answers `:ok` for a row that is gone, `{:error, _}` only where a later try
      can mend it and `{:cancel, _}` where none can, with an atom as the reason; its `unique:` fits
      which second job is the same one.

## Docs — root `AGENTS.md`

- [ ] Behaviour, a contract or a decision changed → the owning doc (`docs/*.md`, a nested
      `AGENTS.md`, `ARCHITECTURE.md` or `TESTING.md`) is updated in this PR; a shipped plan's
      lasting content moved there.
- [ ] No `ADR NNN` citations; comments link a doc file, not a section number (the harness test).
- [ ] Tests came with the change, and `mix precommit` is green.
