# Control flow

How a function body branches. These rules hold in a contract's part too, with the exceptions at
the end. Where a check holds a rule, it is named here; whether it runs is the application's to say
(`.credo.exs`, `test/conventions_test.exs`). The rest a reviewer reads for.

## One job for each construct

Pick the construct by what is being decided:

| Construct | Use it for | Not for |
| --- | --- | --- |
| Function clauses | the shape or value of an argument: a status, `nil`, `[]`, a struct | — |
| `if` | one boolean condition with two short branches | a value that may be `nil`, a shape, anything nested |
| `case` | the shape of one value: `{:ok, _}` or `{:error, _}`, a struct or `nil`, an enum | a chain of steps that can each fail |
| `cond` | three or more conditions about different things | one condition and `true ->` |
| `with` | two or more steps that can fail, each needing the one before | a single step |

## Clauses before branches

When the answer depends on an argument's shape, write a clause for each shape. An argument no
clause accepts then fails at the call, not three branches later.

```elixir
# Not this
def cancel(order) do
  if order.status == :pending, do: Orders.cancel(order), else: {:error, :not_cancellable}
end

# This
@spec cancel(Order.t()) :: {:ok, Order.t()} | {:error, :not_cancellable}
def cancel(%Order{status: :pending} = order), do: Orders.cancel(order)
def cancel(%Order{}), do: {:error, :not_cancellable}
```

- **A public function matches the struct it takes in its head** (`%Order{} = order`), with one
  clause too.
- **The last clause matches the type** (`%Order{}`), not `_`, unless the function takes anything.
- **A guard is positive**: `when is_binary(code)`, not `when not is_nil(code)` (Credo's
  `Refactor.NegatedIsNil`).

## `if` is for a boolean

`if order do` asks whether a record exists and treats `nil` and `false` alike. Name both cases:

```elixir
# Not this
order = Orders.get(id)
if order, do: {:ok, order}, else: {:error, :not_found}

# This
case Orders.get(id) do
  %Order{} = order -> {:ok, order}
  nil -> {:error, :not_found}
end
```

The same goes for `order && order.paid_at` and `period = if index, do: ...`: a clause for `nil`
and one for the value. Write `if` with the condition turned round, never `unless`.

**Bind the result of an `if` or `case`**; never rebind a variable inside its block expecting the
change to leak out (it does not).

```elixir
attrs = if confirmed?, do: Map.put(attrs, :status, :confirmed), else: attrs
```

## `with` has two steps or more

**One step is a `case`**, with an `else` or without one (`test/conventions_test.exs`). A `case`
shows both answers; a `with` of one step hides that the other one passes through.

```elixir
# Not this
with {:ok, order} <- Shop.Orders.current().paid_order(id) do
  Shop.Mailer.current().receipt(order)
end

# This
case Shop.Orders.current().paid_order(id) do
  {:ok, order} -> Shop.Mailer.current().receipt(order)
  {:error, reason} -> {:error, reason}
end
```

The same in a controller with a fallback controller: `mix phx.gen.json` writes a `with` of one step
in `create`, `update` and `delete`. Write the `case`, and hand the failure on as it is:

```elixir
case Shop.Orders.current().place(conn.assigns.ehos_contract_actor, params) do
  {:ok, %Order{} = order} -> conn |> put_status(:created) |> render(:show, order: order)
  {:error, reason} -> {:error, reason}
end
```

What else a `phx.gen` task writes is changed before the commit too: its context has no `@spec`, and
`phx.gen.auth` has an `if` inside another.

With two steps or more:

- **No `else` when each step answers its own `{:error, reason}`** and the caller wants it as it is.
- **An `else` lists every shape the steps can return**, and only to translate one. No `_ ->` or
  `_error ->`: it hides the step that starts to answer something new. The one exception is where
  every failure gets the same handling the person sees, such as one message.
- **No tagged tuple** (`{:order, %Order{} = o} <- {:order, get(id)}`) **and no `||` in a step**
  (`true <- paid?(o) || {:error, :unpaid}`). Give the step a function that answers `:ok` or its own
  `{:error, reason}` (Credo's `Readability.WithCustomTaggedTuple` for the tuple).
- **The last call goes in the body.** `{:ok, o} <- update(o), do: {:ok, o}` repeats the result.

```elixir
@spec change_address(Actor.t(), String.t(), map()) ::
        {:ok, Order.t()} | {:error, :not_found | :not_editable | Ecto.Changeset.t()}
def change_address(%Actor{} = actor, order_id, attrs) do
  with {:ok, order} <- order(actor, order_id),
       :ok <- editable(order) do
    update_address(order, attrs)
  end
end

defp editable(%Order{status: :pending}), do: :ok
defp editable(%Order{}), do: {:error, :not_editable}
```

Another request can ship the order between the read and the write. Where that does harm, the write
asks again (`where: o.status == :pending` in an `update_all`), or the row is read with a lock in the
same transaction.

## Nothing nested

**No `case`, `with`, `cond` or `if` block inside another** (`test/conventions_test.exs`). Move the
inner one into a function named for what it decides, or into clauses. A one-line
`if x, do: a, else: b` as a value is not a block. Credo's `Refactor.Nesting` catches only deeper
nesting (more than two levels).

```elixir
# Not this
case Orders.get(id) do
  %Order{} = order ->
    case Shop.Payments.current().charge(order) do
      {:ok, receipt} -> {:ok, receipt}
      {:error, reason} -> {:error, {:not_charged, reason}}
    end

  nil ->
    {:error, :not_found}
end

# This: the inner decision has a name
case Orders.get(id) do
  %Order{} = order -> charge(order)
  nil -> {:error, :not_found}
end

defp charge(%Order{} = order) do
  case Shop.Payments.current().charge(order) do
    {:ok, receipt} -> {:ok, receipt}
    {:error, reason} -> {:error, {:not_charged, reason}}
  end
end
```

## Pipelines

- **No pipe into `case`, `if`, `cond` or `with`** (Credo's `Readability.BlockPipe`), nor into an
  anonymous function: call the function in the `case` head, or bind its value first.
- **One call is not a pipeline**: `String.trim(name)`, not `name |> String.trim()`.
- **A key added only when its value is not `nil`** goes through `maybe_put/3`, private to the
  module that needs it and skipping `nil` alone, so a pipeline stays flat. Any other condition is
  an `if` at the call site, as above, where the reader sees it.

  ```elixir
  attrs |> maybe_put(:note, note) |> maybe_put(:due_on, due_on)

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
  ```

## No catch-all on a value of your own

A `case` on a status, a kind or an answer of your own code lists the shapes it handles, and lets an
unexpected one crash. `_ ->` gives a status added next month the last branch's handling, and
nobody is told.

```elixir
# Not this
case Limits.hit(bucket, @limit, @window_seconds) do
  :ok -> :ok
  _limited -> {:error, :rate_limited}
end

# This
case Limits.hit(bucket, @limit, @window_seconds) do
  :ok -> :ok
  {:error, :limited} -> {:error, :rate_limited}
end
```

A catch-all is right for **input from outside**, where any value can come: an event a client sent
to a LiveView, an outside system's status, a string to parse.

## In a contract's part

The same rules, and where the engine or the contract asks for another shape, it wins:

- **`evolve/2` may end in a catch-all**, exactly `def evolve(state, _), do: state`, for the events
  that change nothing: written so, dispatch reads only the events the other clauses name.
- **The order of refusals is the contract's.** A `cond` or an order of clauses that decides which
  refusal comes first stays in that order, whatever reads better.
- **A callback returns what its behaviour says**: `emit/1`, `reject/1`, the engine's own shapes.
