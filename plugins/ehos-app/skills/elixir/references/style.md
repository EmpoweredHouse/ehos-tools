# Style

How a function is shaped, what it answers and how it is named; how its body branches is
[control-flow.md](control-flow.md). Both are what `mix format` and the
`ehos-app:elixir-anti-patterns-review` skill do not already say. Where a check holds a rule, it is
named here; whether it runs is the application's `.credo.exs`'s to say. The rest a reviewer reads
for.

## What a function answers

The shape of an answer tells the caller how the call can fail:

| Function | Answers |
| --- | --- |
| `get/1`, `find/1`: one row that may not exist | the struct or `nil` |
| `get!/1`: a name that ends in `!` | the value, or raises |
| A write that can be refused, a call to an outside system, anything that can fail | `{:ok, value}` or `{:error, reason}` |
| An effect with nothing to answer | `:ok` or `{:error, reason}` |
| A predicate, `paid?/1` | `true` or `false` |
| A list, a count | the value |

- **A failure says why**: `reason` is an atom (`:not_found`), a changeset, or a tuple that carries
  data (`{:in_use, names}`). Never `:error` or `false` alone, nor `nil` but for a row that is not
  there, and never a sentence the caller has to read: the page or the `*JSON` module words it.
- **`raise` is for a programmer's error**, an unknown option or a state that cannot be. What a
  caller should handle is `{:error, reason}`.
- **`rescue` only where the application meets a library that raises**, in the `XImpl` of a way
  out. It answers `{:error, reason}` and logs the kind of the failure, never the exception's
  message, which can quote a person's data.
- **Every public function has a `@spec`** (Credo's `Readability.Specs`), above its first clause.
  A callback's implementation has `@impl` instead, and a function component its `attr` and `slot`.
  Credo tells a component by its place alone: put a public one in `lib/<app>_web/components/` or in
  a file whose name ends in `components.ex` or `_html.ex`, and nothing else in there without a
  `@spec`.

## What a function takes

- **`\\` only on a public function, and only for `opts`**, read with `Keyword.validate!/2`, so a
  mistyped option raises instead of being ignored:

  ```elixir
  @spec recent(String.t(), keyword()) :: [Order.t()]
  def recent(customer_id, opts \\ []) when is_binary(customer_id) do
    opts = Keyword.validate!(opts, limit: @recent_limit)
    Repo.all(from o in Order, where: o.customer_id == ^customer_id, limit: ^opts[:limit])
  end
  ```

  A private function's callers are in the same file: pass the argument at each.
- **A number or a text with a meaning is a module attribute**, named for the rule and with its
  unit: `@link_ttl_seconds`, `@max_tries_per_code`. No bare `30` where it is used. `0`, `1`, `[]`
  and the value being matched need no name.
- **`do_name` is only the recursive worker of `name`.** Anything else is named for what it does.

## Reading a value

The way a key is read says whether it must be there:

| Read | Means | When it is missing |
| --- | --- | --- |
| `order.status` | a struct's field, a key that is always there | raises |
| `Map.fetch!(line, :sku)` | a required key of a map | raises |
| `params["note"]`, `opts[:limit]` | an optional key | `nil` |
| `Map.get(attrs, :active, true)` | an optional key with a default | the default |

- **What raises quotes what it was given**, in the log: `Map.fetch!/2`, `Keyword.fetch!/2`,
  `Keyword.validate!/2` and `config.key` the whole map or list, and a match, a `case` or a function
  with no clause for it the value. So settings that hold a secret are checked by the library that
  takes them, or by a function that names the missing key alone.
- **`||` is not a default for a value that can be `false`**: `attrs[:active] || true` turns a
  stored `false` into `true`. Give `Map.get/3` or `Keyword.get/3` the default.
- **A bare match** (`{:ok, order} = Orders.place(attrs)`) only where a failure is a bug: a seed, a
  test, a migration.

## Where a condition goes wrong

Each of these reads well line by line and breaks on the next input:

- **Normalise, then measure**: `String.trim/1` before `String.length/1`, a regex or a check for
  empty. `String.length/1` counts characters and `byte_size/1` bytes; one limit uses one.
- **One value is normalised one way.** If `nil` and `""` both mean "no filter", they do on every
  path, for text of spaces alone too.
- **Compare values, not text**: `DateTime.compare/2`, `Date.after?/2`, numbers as numbers. `<` on
  two `DateTime` structs compares their fields, and formatted dates sort by their letters.
- **Parentheses say what `and` and `or` group**: `a and (b or c)`.

## Lists

- **No `acc ++ [item]` in a loop**: each append copies the list. Prepend and `Enum.reverse/1` at
  the end, or build with `Enum.map/2` or `Enum.flat_map/2`. Credo's opt-in
  `Refactor.AppendSingleItem` flags every `list ++ [item]`, in a loop or not.
- **No `length/1` to test a list's shape** (Credo's `Warning.ExpensiveEmptyEnumCheck` for the
  empty case): match on `[]`, `[_]`, `[_, _ | _]`, which is constant time and reads as the case it
  handles.
- **Two filters are one pass**: `Enum.filter/2` with both conditions, not `Enum.filter/2` beside
  `Enum.reject/2` (Credo's `Refactor.FilterReject` and `Refactor.RejectFilter`).
- **Look for the named function before `Enum.reduce/3`**: `Map.new/2`, `Enum.group_by/3`,
  `Enum.split_with/2`, `Enum.frequencies_by/2`, `Enum.sum_by/2`. `for` filters and maps in one
  pass, or by a pattern.
- **The database sorts, limits, filters and counts** its rows, not `Enum` after `Repo.all/1`
  ([data.md](data.md), "A table and its owner").

## Names and order

- **A predicate ends in `?` and never starts with `is_`** (Credo's
  `Readability.PredicateFunctionNames`): `paid?/1`. `is_` is for a guard, defined with
  `defguard`.
- **A module reads from the top down**: `@moduledoc`; `use`, `import`, `alias`, `require`; module
  attributes; public functions; then each private function below the one that first calls it. The
  clauses of one function stay together.
- **`alias` the modules you call.** `import` one only where the template does (the factories, the
  web's own helpers) or with `only:`, so a reader knows where a bare name comes from.

## Processes

- **Concurrent work over a collection** uses `Task.async_stream/3` with an explicit `timeout:`,
  `max_concurrency:` and `on_timeout: :kill_task`, handling `{:exit, :timeout}`, rather than
  `Task.async/1` per item: the default `on_timeout: :exit` takes the caller down with one slow
  item. The collection is bounded too (paged or chunked), and a call to an outside system for each
  item, from a request, belongs in an Oban job instead.
- **A `DynamicSupervisor` or `Registry` is named in its child spec** in the application's
  supervision tree, and reached by that name; never started from a function at runtime.

## Moduledocs and comments

A `@moduledoc` says what the module is and what it promises its callers. It may cite what a reader
can follow and that outlives the work: a platform decision (`eh-os D-112`), a contract's `source:`,
a document in `docs/`. It never cites a task id, a ticket number or a plan, nor tells the story of
how the module came to be: that is the commit's and the pull request's. A comment says why, where
the code cannot.

- **No comment separates sections** (`# --- Queries ---`, `# Helpers`): a module long enough to
  need one is two modules, and the order of its functions is its own.
- **No dead code**: no function nothing calls, no branch that cannot match, no code left commented
  out. Version control keeps what was removed; the compiler's warnings, which `mix precommit`
  turns into errors, catch the unused function.
