defmodule Mix.Tasks.EhosApp.InstallTest.TestTools do
  use Mix.Tasks.EhosApp.InstallCase, async: true

  # Each test case from `use ExUnit.CaseTemplate` to the end of `using`, with the hooks placed.
  @data_case_hooks ~S'''
    use ExUnit.CaseTemplate

    setup {Test.Mocks, :setup_mocks}

    using do
      quote do
        alias Test.Repo

        import Ecto
        import Ecto.Changeset
        import Ecto.Query
        import Test.DataCase
        import Test.Factories
      end
    end
  '''

  @conn_case_hooks ~S'''
    use ExUnit.CaseTemplate

    setup {Test.Mocks, :setup_mocks}

    using do
      quote do
        # The default endpoint for testing
        @endpoint TestWeb.Endpoint

        use TestWeb, :verified_routes

        # Import conveniences for testing with connections
        import Plug.Conn
        import Phoenix.ConnTest
        import TestWeb.ConnCase
        import Test.Factories
      end
    end
  '''

  # What the installer writes into config/test.exs: the application's clock is the drain's.
  @drain_clock "config :ehos_contract, EhosContract.Testing, now: {Test.ClockMock, :now, []}"

  @drain_notice "config/test.exs now names Test.ClockMock"
  @drain_left "config/test.exs does not name Test.ClockMock"

  @precommit ~S'''
        precommit: [
          &hex_audit/1,
          "compile --warnings-as-errors",
          "deps.unlock --unused",
          "format",
          "test --warnings-as-errors",
          "ehos_contract.check",
          "credo"
        ]
  '''

  # docs/elixir.md's first rule of "Behaviours", in a new project.
  @behaviour_rule ~S'''
  - **A collaborator a caller's test replaces is a behaviour**: every way out of the application (an
    outside system, EHOS's APIs, mail), and every module of its own whose callers' tests should not
    run it, such as a context a page calls. `Test.<Name>` declares its `@callback`s and
    `current/0`, which reads the implementation from configuration; `Test.<Name>Impl` is
    the real one, in the same file. Callers call `<Name>.current().fun(...)`.
    `lib/test/clock.ex` is one, the clock.
  '''

  # TESTING.md's first rule of "Doubles", in a new project.
  @mock_rule ~S'''
  - **A mock per behaviour**, declared with `Hammox.defmock/2` in `test/support/mocks.ex` and named in
    `config/test.exs`. Hammox checks each `expect` and `stub` against the behaviour's types; a
    default from `stub_with/2` is not checked.
    `Test.ClockMock` is one, and `test/test/clock_test.exs` holds the real clock to its
    behaviour with `Hammox.Protect`. A test
    never swaps an implementation with `Application.put_env/3` or `System.put_env/2`, and is never
    made non-async for it.
  '''

  # ehos-tools#504: the tools docs/elixir.md's rules assume.
  describe "the test tools and the lint" do
    test "adds Hammox, ExMachina and Credo, and runs Credo in mix precommit" do
      igniter = installed()

      assert Igniter.Project.Deps.get_dep(igniter, :hammox) ==
               {:ok, ~s({:hammox, "~> 1.0", only: :test})}

      assert Igniter.Project.Deps.get_dep(igniter, :ex_machina) ==
               {:ok, ~s({:ex_machina, "~> 2.8", only: :test})}

      assert Igniter.Project.Deps.get_dep(igniter, :credo) ==
               {:ok, ~s({:credo, "~> 1.7", only: [:dev, :test], runtime: false})}

      assert precommit(igniter) == @precommit
    end

    test "has the cases set up the mocks for every test and import the factories" do
      igniter = installed()

      assert hooks(igniter, "test/support/data_case.ex") == @data_case_hooks
      assert hooks(igniter, "test/support/conn_case.ex") == @conn_case_hooks

      assert content(igniter, "test/support/mocks.ex") == ~S'''
             defmodule Test.Mocks do
               @moduledoc """
               The mocks of the application's behaviours, each named in `config/test.exs` where its behaviour's
               `current/0` reads, and what the test cases stub them with (docs/elixir.md, TESTING.md).

               A test expects the calls it is about in `mock_<function>` helpers of its own file.
               """

               Hammox.defmock(Test.ClockMock, for: Test.Clock)

               Hammox.defmock(Test.AccessMock, for: Test.Access)

               @doc """
               Sets Mox's mode from the test, private when it is `async` and global otherwise, so that a page's
               or a task's process sees the mocks; checks at its end that every call it expected was made; and
               stubs each mock with its default.
               """
               @spec setup_mocks(map()) :: :ok
               def setup_mocks(tags) do
                 Hammox.set_mox_from_context(tags)
                 Hammox.verify_on_exit!(tags)
                 Hammox.stub_with(Test.ClockMock, Test.ClockImpl)
                 :ok
               end
             end
             '''

      assert content(igniter, "test/support/factories.ex") == ~S'''
             defmodule Test.Factories do
               @moduledoc """
               The tests' data, with ExMachina: `build(:name)` or `insert(:name)`, with any field given in its
               place. A struct more than one test builds gets a factory here, rather than a helper in a test
               file (TESTING.md, "Doubles"). The test cases import it.
               """

               use ExMachina.Ecto, repo: Test.Repo
             end
             '''
    end

    @tag :tmp_dir
    test "gives a new project the clock as its first way out, mocked in tests", %{
      tmp_dir: tmp_dir
    } do
      igniter = installed()

      assert content(igniter, "lib/test/clock.ex") == ~S'''
             defmodule Test.Clock do
               @moduledoc """
               The time, as a way out of the application (docs/elixir.md, "Behaviours"). In tests it is
               `Test.ClockMock`: a test that must say what time it is stubs it there, a test on
               `DataCase` or `ConnCase` otherwise gets the real clock from `setup_mocks/1`, and any other test
               that reaches it, or a process that test did not start, stubs or allows it first. The mock is
               the clock of ehos_contract's drain too, which `config/test.exs` names (TESTING.md).
               """

               use Boundary

               @doc "Now, in UTC."
               @callback now() :: DateTime.t()

               @doc "Today, in UTC."
               @callback today() :: Date.t()

               @impl_module Application.compile_env!(:test, [__MODULE__, :impl])

               @doc "The implementation `config/*.exs` chose."
               @spec current() :: module()
               def current, do: @impl_module
             end

             defmodule Test.ClockImpl do
               @moduledoc false
               @behaviour Test.Clock

               @impl true
               def now, do: DateTime.utc_now()

               @impl true
               def today, do: Date.utc_today()
             end
             '''

      assert read_config(igniter, :dev, tmp_dir)[:test][Test.Clock] == [impl: Test.ClockImpl]
      assert read_config(igniter, :test, tmp_dir)[:test][Test.Clock] == [impl: Test.ClockMock]

      assert content(igniter, "test/test/clock_test.exs") == ~S'''
             defmodule Test.ClockTest do
               # The real clock, held to its behaviour's types by Hammox.
               use ExUnit.Case, async: true
               use Hammox.Protect, module: Test.ClockImpl, behaviour: Test.Clock

               test "tells the time and the date in UTC" do
                 assert %DateTime{time_zone: "Etc/UTC"} = now()
                 assert %Date{} = today()
               end
             end
             '''

      # The docs show the shape on it, where the project has it.
      assert rule(igniter, "docs/elixir.md", "- **A collaborator") == @behaviour_rule
      assert rule(igniter, "TESTING.md", "- **A mock per behaviour**") == @mock_rule

      assert rule(apply_igniter!(made_before()), "docs/elixir.md", "- **A collaborator") == ~S'''
             - **A collaborator a caller's test replaces is a behaviour**: every way out of the application (an
               outside system, EHOS's APIs, mail), and every module of its own whose callers' tests should not
               run it, such as a context a page calls. `Test.<Name>` declares its `@callback`s and
               `current/0`, which reads the implementation from configuration; `Test.<Name>Impl` is
               the real one, in the same file. Callers call `<Name>.current().fun(...)`.
             '''
    end

    test "holds a new project to its rules with Credo and the conventions test" do
      igniter = installed()

      assert content(igniter, ".credo.exs") == ~S'''
             # Credo, as `mix precommit` runs it, and `ehosctl verify` from 0.28.0: its default checks, strict,
             # and the opt-in ones that hold a rule of docs/elixir.md. Change it here; neither passes flags of
             # its own.
             %{
               configs: [
                 %{
                   name: "default",
                   strict: true,
                   files: %{
                     included: ["lib/", "test/", "config/", "priv/repo/"],
                     excluded: [~r"/_build/", ~r"/deps/"]
                   },
                   checks: %{
                     # The order of aliases tells a reader nothing, and depends on the application's name.
                     disabled: [{Credo.Check.Readability.AliasOrder, []}],
                     extra: [
                       {Credo.Check.Design.AliasUsage, if_nested_deeper_than: 2, if_called_more_often_than: 3},
                       {Credo.Check.Readability.BlockPipe, []},
                       # Not what phx.new writes, nor a function component, which declares `attr` and `slot`.
                       {Credo.Check.Readability.Specs,
                        files: %{
                          included: ["lib/"],
                          excluded: [
                            ~r"/lib/[^/]+/release\.ex$",
                            ~r"/lib/[^/]+_web\.ex$",
                            ~r"/lib/[^/]+_web/telemetry\.ex$",
                            ~r"/lib/[^/]+_web/controllers/(error_json|page_controller)\.ex$",
                            ~r"/lib/[^/]+_web/components/",
                            ~r"/lib/[^/]+_web/.*(components|_html)\.ex$"
                          ]
                        }},
                       {Credo.Check.Readability.WithCustomTaggedTuple, []},
                       {Credo.Check.Refactor.AppendSingleItem, []},
                       {Credo.Check.Refactor.FilterReject, []},
                       {Credo.Check.Refactor.NegatedIsNil, []},
                       {Credo.Check.Refactor.RejectFilter, []}
                     ]
                   }
                 }
               ]
             }
             '''

      assert content(igniter, "test/conventions_test.exs") == ~S'''
             defmodule ConventionsTest do
               @moduledoc """
               The rules of docs/elixir.md a test can hold. A table is queried only by the module that owns it,
               so nothing else imports, requires, aliases or calls `Ecto.Query`. Control flow is flat: no
               `case`, `with`, `cond` or `if` block inside another, and a `with` of one step is a `case`.
               """

               use ExUnit.Case, async: true

               # Modules that own a table outside the engine's log, and so build queries of it. A read
               # model's projection and a contract's query read their table as their contract says, and are
               # found without being listed.
               @own_tables []

               # Modules written before the rule. Remove one once its queries are its table owner's functions;
               # the second test fails when one here no longer uses Ecto.Query, so the list only shrinks.
               @older []

               # Files written before the rules on control flow, or by phx.new. Remove one once it keeps them;
               # the last test fails when one here already does, so this list only shrinks too.
               @older_flow ["lib/test_web/components/core_components.ex"]

               test "only a module that owns a table uses Ecto.Query" do
                 strays =
                   for module <- using_ecto_query(),
                       not contract_part?(module),
                       module not in @own_tables,
                       module not in @older,
                       do: module

                 assert strays == [],
                        "These use Ecto.Query but own no table; ask the owner's functions instead " <>
                          "(docs/elixir.md): #{inspect(strays)}"
               end

               test "every module the lists above name still uses Ecto.Query" do
                 using = using_ecto_query()
                 stale = Enum.reject(@own_tables ++ @older, &(&1 in using))

                 assert stale == [], "No longer uses Ecto.Query; remove it from the list: #{inspect(stale)}"
               end

               test "no case, with, cond or if block stands inside another" do
                 nested = lines(&nested_blocks/1)

                 assert nested == [],
                        "A block inside another; give the inner decision a function of its own " <>
                          "(docs/elixir.md): #{Enum.join(nested, ", ")}"
               end

               test "a with has two steps or more" do
                 short = lines(&short_withs/1)

                 assert short == [],
                        "A with of one step is a case (docs/elixir.md): #{Enum.join(short, ", ")}"
               end

               test "every file the list above names still breaks a rule on control flow" do
                 stale = Enum.reject(@older_flow, &(File.exists?(&1) and broken_in(&1) != []))

                 assert stale == [],
                        "Keeps the rules now, or is gone; remove it from the list: #{inspect(stale)}"
               end

               defp broken_in(path), do: Enum.flat_map([&nested_blocks/1, &short_withs/1], & &1.(quoted(path)))

               # Where a rule on control flow is broken, as `path:line`.
               defp lines(broken) do
                 for path <- Path.wildcard("lib/**/*.ex"),
                     path not in @older_flow,
                     line <- path |> quoted() |> broken.(),
                     do: "#{path}:#{line}"
               end

               # Read inside each function, so an `if Code.ensure_loaded?(...)` around a module is no block.
               defp nested_blocks(ast) do
                 for function <- functions(ast),
                     {_outer, _, args} <- blocks(function),
                     {_inner, meta, _} <- blocks(args),
                     uniq: true,
                     do: meta[:line]
               end

               defp functions(ast), do: ast |> Macro.prewalker() |> Enum.filter(&function?/1)

               defp function?({name, _, [_ | _]}), do: name in [:def, :defp, :defmacro, :defmacrop]
               defp function?(_node), do: false

               defp blocks(ast), do: ast |> Macro.prewalker() |> Enum.filter(&block?/1)

               # A one-line `if x, do: a, else: b` is a value, not a block: its metadata has no `do`.
               defp block?({name, _, [_ | _]}) when name in [:case, :cond, :with], do: true
               defp block?({name, meta, [_ | _]}) when name in [:if, :unless], do: Keyword.has_key?(meta, :do)
               defp block?(_node), do: false

               defp short_withs(ast) do
                 for {:with, meta, [_ | _] = args} <- Macro.prewalker(ast),
                     Enum.count(args, &match?({:<-, _, _}, &1)) < 2,
                     do: meta[:line]
               end

               defp quoted(path), do: path |> File.read!() |> Code.string_to_quoted!(token_metadata: true)

               # Read as code, so a comment or a string that names it does not count: each module, a nested
               # one by its full name and apart from the module around it, that imports, requires or aliases
               # `Ecto.Query` (`alias Ecto.{Changeset, Query}` too), or calls one of its functions by name.
               defp using_ecto_query do
                 for path <- Path.wildcard("lib/**/*.ex"),
                     {module, body} <- path |> quoted() |> modules([]),
                     uses_ecto_query?(body),
                     do: module
               end

               defp modules({:defmodule, _, [{:__aliases__, _, parts}, [do: body]]}, outer) do
                 if Enum.all?(parts, &is_atom/1) do
                   name = outer ++ parts
                   {nested, own} = nested(body)
                   [{Module.concat(name), own} | Enum.flat_map(nested, &modules(&1, name))]
                 else
                   []
                 end
               end

               defp modules({:__block__, _, nodes}, outer), do: Enum.flat_map(nodes, &modules(&1, outer))
               defp modules(_other, _outer), do: []

               defp nested({:__block__, meta, nodes}) do
                 {nested, own} = Enum.split_with(nodes, &match?({:defmodule, _, _}, &1))
                 {nested, {:__block__, meta, own}}
               end

               defp nested({:defmodule, _, _} = node), do: {[node], nil}
               defp nested(node), do: {[], node}

               defp uses_ecto_query?(body) do
                 {_ast, found?} =
                   Macro.prewalk(body, false, fn
                     {directive, _, [{:__aliases__, _, [:Ecto, :Query]} | _]} = node, _found?
                     when directive in [:import, :require, :alias] ->
                       {node, true}

                     {directive, _, [{{:., _, [{:__aliases__, _, [:Ecto]}, :{}]}, _, inner} | _]} = node,
                     found?
                     when directive in [:import, :require, :alias] ->
                       {node, found? or Enum.any?(inner, &match?({:__aliases__, _, [:Query]}, &1))}

                     {{:., _, [{:__aliases__, _, [:Ecto, :Query]}, function]}, _, _} = node, _found?
                     when function != :t ->
                       {node, true}

                     node, found? ->
                       {node, found?}
                   end)

                 found?
               end

               # A read model's projection and a query read their read model's table, as their contract says;
               # a decider, a policy or an effect that queries a table is a stray like any other module.
               defp contract_part?(module) do
                 Code.ensure_loaded?(module) and function_exported?(module, :__ehos_implementation__, 0) and
                   module.__ehos_implementation__().kind in [:read_model, :query]
               end
             end
             '''
    end

    @tag :tmp_dir
    test "takes a read model and a query that use Ecto.Query for the owners of their table",
         %{tmp_dir: dir} do
      assert {output, 0} =
               run_conventions(dir, [{"Shop.CopiesOut", :read_model}, {"Shop.Loans", :query}])

      assert output =~ "5 passed"
    end

    @tag :tmp_dir
    test "takes any other part of a contract that uses Ecto.Query for a stray", %{tmp_dir: dir} do
      assert {output, 2} =
               run_conventions(dir, [{"Shop.CopiesOut", :read_model}, {"Shop.Loan", :decider}])

      assert output =~ "(docs/elixir.md): [Shop.Loan]"
    end

    # ehos-tools#1402: 0.22.0 to 0.51.0 asked for the marker under its name before ehos_contract
    # 0.16.0. A real upgrade has read none of the project's files.
    test "corrects the marker in a conventions test an earlier version wrote, and nothing else" do
      igniter = installed()

      current =
        igniter
        |> content("test/conventions_test.exs")
        |> String.replace("@own_tables []", "@own_tables [Test.Ledger]")

      note =
        ~s|\n# Was __eh_os_implementation__.\n"__eh_os_implementation__"\n:__eh_os_implementation__x\n|

      earlier =
        String.replace(current, "__ehos_implementation__", "__eh_os_implementation__") <> note

      current = current <> note
      refute earlier == current

      upgraded =
        igniter
        |> replace_file("test/conventions_test.exs", earlier)
        |> apply_igniter!()
        |> then(&%{&1 | rewrite: Rewrite.drop(&1.rewrite, ["test/conventions_test.exs"])})
        |> Igniter.compose_task("ehos_app.install", [])
        |> apply_igniter!()

      assert content(upgraded, "test/conventions_test.exs") == current

      upgraded |> Igniter.compose_task("ehos_app.install", []) |> assert_unchanged()
    end

    test "leaves a conventions test that names the former marker outside code, and says nothing" do
      own = "defmodule ConventionsTest do\n  # Was __eh_os_implementation__.\nend\n"

      igniter =
        phx_test_project()
        |> with_file("test/conventions_test.exs", own)
        |> Igniter.compose_task("ehos_app.install", [])

      assert content(igniter, "test/conventions_test.exs") == own
      assert Enum.filter(igniter.notices, &(&1 =~ "conventions_test.exs asks")) == []
    end

    # A real project's second run has read none of its files: the docs still name the clock.
    test "keeps naming the clock on a run that has not read the mocks module" do
      installed = installed()

      second =
        %{installed | rewrite: Rewrite.drop(installed.rewrite, ["test/support/mocks.ex"])}
        |> Igniter.compose_task("ehos_app.install", [])
        |> apply_igniter!()

      assert rule(second, "TESTING.md", "- **A mock per behaviour**") == @mock_rule
      assert rule(second, "docs/elixir.md", "- **A collaborator") == @behaviour_rule
    end

    test "places each hook once, and leaves a case that already calls setup_mocks/1 alone" do
      igniter = installed() |> Igniter.compose_task("ehos_app.install", []) |> apply_igniter!()

      assert hooks(igniter, "test/support/data_case.ex") == @data_case_hooks
      assert hooks(igniter, "test/support/conn_case.ex") == @conn_case_hooks
    end

    test "asks nothing new of the code of a project made before, and says how to have it" do
      igniter = made_before()

      assert notices(igniter, "docs/elixir.md's rules are held") == [
               """
               docs/elixir.md's rules are held by Credo and test/conventions_test.exs in a new project.
               Neither was added here: the installer adds them only where it finds Phoenix's welcome
               page untouched, no ehos.yaml and no test/support/mocks.ex, since other code may already
               break them. To adopt them, add {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
               append "credo" to the precommit alias, and fix what `mix credo` finds. ehosctl verify
               runs Credo, from 0.28.0, once mix.lock has it. The two files are in ehos_app's
               priv/templates/ehos_app.install/ (credo.exs and conventions_test.exs.eex, as
               test/conventions_test.exs): list in the test the modules that already use Ecto.Query
               outside a table's owner and, in place of its <%= %> tag, the files that already break its
               rules on control flow, or [].
               """
             ]

      igniter = apply_igniter!(igniter)

      assert Igniter.Project.Deps.get_dep(igniter, :credo) == {:ok, nil}
      refute Igniter.exists?(igniter, "test/conventions_test.exs")
      refute Igniter.exists?(igniter, "lib/test/clock.ex")

      assert content(igniter, "test/support/mocks.ex") == ~S'''
             defmodule Test.Mocks do
               @moduledoc """
               The mocks of the application's behaviours, each named in `config/test.exs` where its behaviour's
               `current/0` reads, and what the test cases stub them with (docs/elixir.md, TESTING.md).

               A test expects the calls it is about in `mock_<function>` helpers of its own file.
               """

               Hammox.defmock(Test.AccessMock, for: Test.Access)

               @doc """
               Sets Mox's mode from the test, private when it is `async` and global otherwise, so that a page's
               or a task's process sees the mocks; checks at its end that every call it expected was made; and
               stubs each mock with its default.
               """
               @spec setup_mocks(map()) :: :ok
               def setup_mocks(tags) do
                 Hammox.set_mox_from_context(tags)
                 Hammox.verify_on_exit!(tags)
                 :ok
               end
             end
             '''

      assert Igniter.Project.Deps.get_dep(igniter, :hammox) ==
               {:ok, ~s({:hammox, "~> 1.0", only: :test})}

      assert hooks(igniter, "test/support/data_case.ex") == @data_case_hooks
    end

    test "asks nothing new of the code of a Phoenix project with a home page of its own" do
      igniter =
        phx_test_project()
        |> replace_file("lib/test_web/controllers/page_html/home.html.heex", "<h1>Mine</h1>\n")
        |> install_on()

      assert [_notice] = notices(igniter, "docs/elixir.md's rules are held")

      igniter = apply_igniter!(igniter)

      assert Igniter.Project.Deps.get_dep(igniter, :credo) == {:ok, nil}
      refute Igniter.exists?(igniter, ".credo.exs")
      refute Igniter.exists?(igniter, "test/conventions_test.exs")
      refute Igniter.exists?(igniter, "lib/test/clock.ex")

      assert precommit(igniter) == """
                   precommit: [
                     &hex_audit/1,
                     "compile --warnings-as-errors",
                     "deps.unlock --unused",
                     "format",
                     "test --warnings-as-errors",
                     "ehos_contract.check"
                   ]
             """

      igniter |> Igniter.compose_task("ehos_app.install", []) |> assert_unchanged()
    end

    test "says no check holds what a project made before does not run" do
      igniter = apply_igniter!(made_before())

      assert rule(igniter, "docs/elixir.md", "- **A table is read only") == ~S'''
             - **A table is read only by the module that owns it.** It answers rows, never a query for the
               caller to finish, and is the only module that uses `Ecto.Query`. No test holds this here yet: a review reads for it. A contract's
               part, a projection or a query, owns or reads its read model's table as its contract says.
             '''

      docs = content(igniter, "docs/elixir.md")

      assert lines_with(docs, "No test holds this or") == [
               "  is a value, not a block. No test holds this or the two steps"
             ]

      assert lines_with(docs, "this project runs no Credo") == [
               "- A review reads for these rules: this project runs no Credo."
             ]
    end

    test "leaves Credo's configuration of an earlier version, and says what this one checks" do
      earlier = File.read!("test/fixtures/credo_0.22.0.exs.txt")

      igniter =
        installed()
        |> replace_file(".credo.exs", earlier)
        |> replace_file("test/conventions_test.exs", "defmodule ConventionsTest do\nend\n")
        |> install_on()

      assert notices(igniter, ".credo.exs is as an earlier version") == [
               """
               .credo.exs is as an earlier version of ehos_app wrote it, and was left as it is. This
               version's is strict and has more checks, and its test/conventions_test.exs also holds
               docs/elixir.md's rules on control flow; the project's code may already break either. To
               adopt them, take both files from ehos_app's priv/templates/ehos_app.install/
               (credo.exs, and conventions_test.exs.eex as test/conventions_test.exs), keep what the
               project's test lists, fix what `mix credo` finds, and list in the test's @older_flow, in
               place of its <%= %> tag, the files that already break the rules on control flow, or [].
               """
             ]

      igniter = apply_igniter!(igniter)

      assert content(igniter, ".credo.exs") == earlier

      assert content(igniter, "test/conventions_test.exs") ==
               "defmodule ConventionsTest do\nend\n"

      # The docs name no check that the project does not have.
      docs = content(igniter, "docs/elixir.md")
      assert lines_with(docs, "No test holds this or the two steps") != []

      assert lines_with(docs, "`.credo.exs` holds") == [
               "- `.credo.exs` holds what Credo can check; `mix precommit` runs it, and `ehosctl verify`"
             ]

      igniter |> Igniter.compose_task("ehos_app.install", []) |> assert_unchanged()
    end

    test "says nothing of Credo to a project with this version's configuration" do
      assert notices(install_on(installed()), ".credo.exs is as") == []
    end

    test "says nothing of Credo to a project with a configuration of its own" do
      own = installed() |> replace_file(".credo.exs", "%{configs: []}\n") |> install_on()
      assert notices(own, ".credo.exs is as") == []
      assert notices(own, "test/conventions_test.exs is as") == []
    end

    test "takes no comment for what the lint's files hold" do
      igniter =
        installed()
        |> replace_file(".credo.exs", """
        # strict: true reports too much for us.
        %{configs: [%{name: "default", strict: false}]}
        """)
        |> replace_file("test/conventions_test.exs", """
        defmodule ConventionsTest do
          # No @older_flow here: we keep @own_tables alone.
          @own_tables []
        end
        """)
        |> install_on()

      assert [_notice] = notices(igniter, "test/conventions_test.exs is as an earlier version")

      docs = igniter |> apply_igniter!() |> content("docs/elixir.md")
      assert lines_with(docs, "No test holds this or the two steps") != []

      assert lines_with(docs, "`.credo.exs` holds") == [
               "- `.credo.exs` holds what Credo can check; `mix precommit` runs it, and `ehosctl verify`"
             ]
    end

    test "leaves a configuration of Credo that does not parse to the project" do
      # Put on the disk of the test project, since `replace_file/3` would parse it.
      project = apply_igniter!(installed())
      files = Map.put(project.assigns.test_files, ".credo.exs", "%{configs: [\n")
      igniter = project |> Igniter.assign(:test_files, files) |> install_on()

      assert notices(igniter, ".credo.exs is as") == []
      assert apply_igniter!(igniter).assigns.test_files[".credo.exs"] == "%{configs: [\n"
    end

    test "leaves a configuration of Credo that is not UTF-8 to the project" do
      latin1 = "# Regu" <> <<0xB3>> <> "y\n%{configs: []}\n"
      project = apply_igniter!(installed())
      files = Map.put(project.assigns.test_files, ".credo.exs", latin1)
      igniter = project |> Igniter.assign(:test_files, files) |> install_on()

      assert notices(igniter, ".credo.exs is as") == []
      assert apply_igniter!(igniter).assigns.test_files[".credo.exs"] == latin1
    end

    test "calls Credo strict only where the configuration it takes by itself is" do
      igniter =
        installed()
        |> replace_file(".credo.exs", """
        %{configs: [%{name: "default", strict: false}, %{name: "ci", strict: true}]}
        """)
        |> install_on()

      docs = igniter |> apply_igniter!() |> content("docs/elixir.md")

      assert lines_with(docs, "`.credo.exs` holds") == [
               "- `.credo.exs` holds what Credo can check; `mix precommit` runs it, and `ehosctl verify`"
             ]
    end

    test "lists Phoenix's components where the folder and the module have different names" do
      # `mix phx.new shop --module Test` writes TestWeb.CoreComponents there. Put on the disk of the
      # test project, since Igniter moves a file that it makes to the folder of its module.
      project = phx_test_project()
      written = "lib/shop_web/components/core_components.ex"

      {components, files} =
        Map.pop!(project.assigns.test_files, "lib/test_web/components/core_components.ex")

      igniter =
        project
        |> Igniter.assign(:test_files, Map.put(files, written, components))
        |> install_on()

      assert igniter |> content("test/conventions_test.exs") |> lines_with("@older_flow [") == [
               "  @older_flow [#{inspect(written)}]"
             ]
    end

    test "lists no components that keep the rules, whatever a comment in them says" do
      igniter =
        phx_test_project()
        |> replace_file("lib/test_web/components/core_components.ex", """
        defmodule TestWeb.CoreComponents do
          # Was: with %{rows: %Phoenix.LiveView.LiveStream{}} <- assigns do
          def rows(assigns), do: assigns.rows
        end
        """)
        |> install_on()

      assert igniter |> content("test/conventions_test.exs") |> lines_with("@older_flow [") == [
               "  @older_flow []"
             ]
    end

    test "says what the conventions test now checks where Credo's configuration is the project's" do
      earlier = "defmodule ConventionsTest do\n  @own_tables []\nend\n"

      igniter =
        installed()
        |> replace_file(".credo.exs", "%{configs: []}\n")
        |> replace_file("test/conventions_test.exs", earlier)
        |> install_on()

      assert notices(igniter, ".credo.exs is as") == []

      assert notices(igniter, "test/conventions_test.exs is as") == [
               """
               test/conventions_test.exs is as an earlier version of ehos_app wrote it, and was left as
               it is. This version's also holds docs/elixir.md's rules on control flow, which the
               project's code may already break. To adopt them, take conventions_test.exs.eex from
               ehos_app's priv/templates/ehos_app.install/ as test/conventions_test.exs, keep what the
               project's test lists, and list in its @older_flow, in place of its <%= %> tag, the files
               that already break the rules, or [].
               """
             ]

      assert igniter |> apply_igniter!() |> content("test/conventions_test.exs") == earlier
    end

    test "leaves a project with a mocks module of its own to its way" do
      igniter =
        phx_test_project()
        |> Igniter.create_new_file(
          "test/support/mocks.ex",
          "Mox.defmock(Test.Mock, for: Test.B)\n"
        )
        |> install_on()

      assert [_notice] = notices(igniter, "docs/elixir.md's rules are held")

      igniter = apply_igniter!(igniter)

      # Hammox alone, for the access page this run gave it, whose test holds Access to its
      # behaviour. This file defines no Test.Mocks to declare the mock in, so it is left as it
      # is, and the run says what to add.
      assert Igniter.Project.Deps.get_dep(igniter, :hammox) ==
               {:ok, ~s({:hammox, "~> 1.0", only: :test})}

      assert Igniter.Project.Deps.get_dep(igniter, :ex_machina) == {:ok, nil}

      assert content(igniter, "test/support/mocks.ex") == "Mox.defmock(Test.Mock, for: Test.B)\n"

      # No `"credo"` in precommit without the dependency that runs it.
      assert precommit(igniter) == """
                   precommit: [
                     &hex_audit/1,
                     "compile --warnings-as-errors",
                     "deps.unlock --unused",
                     "format",
                     "test --warnings-as-errors",
                     "ehos_contract.check"
                   ]
             """

      assert hooks(igniter, "test/support/data_case.ex") == """
               use ExUnit.CaseTemplate

               using do
                 quote do
                   alias Test.Repo

                   import Ecto
                   import Ecto.Changeset
                   import Ecto.Query
                   import Test.DataCase
                 end
               end
             """

      assert content(igniter, "test/support/mocks.ex") == "Mox.defmock(Test.Mock, for: Test.B)\n"
    end

    test "gives a case that imports a factory module of its own no second one" do
      igniter =
        phx_test_project()
        |> Igniter.update_elixir_file("test/support/data_case.ex", fn zipper ->
          {:ok, zipper} = Igniter.Code.Function.move_to_function_call(zipper, :quote, 1)
          {:ok, body} = Igniter.Code.Common.move_to_do_block(zipper)
          {:ok, Igniter.Code.Common.add_code(body, "import Test.Factory")}
        end)
        |> install_again()

      assert hooks(igniter, "test/support/data_case.ex") == """
               use ExUnit.CaseTemplate

               setup {Test.Mocks, :setup_mocks}

               using do
                 quote do
                   alias Test.Repo

                   import Ecto
                   import Ecto.Changeset
                   import Ecto.Query
                   import Test.DataCase
                   import Test.Factory
                 end
               end
             """
    end

    test "brings back no hook the developer removed" do
      igniter = installed()

      removed =
        igniter
        |> content("test/support/data_case.ex")
        |> String.replace("  setup {Test.Mocks, :setup_mocks}\n\n", "")

      igniter =
        igniter
        |> replace_file("test/support/data_case.ex", removed)
        |> install_again()

      assert hooks(igniter, "test/support/data_case.ex") == """
               use ExUnit.CaseTemplate

               using do
                 quote do
                   alias Test.Repo

                   import Ecto
                   import Ecto.Changeset
                   import Ecto.Query
                   import Test.DataCase
                   import Test.Factories
                 end
               end
             """
    end

    test "tells a project whose case it cannot place the hooks in what to add" do
      igniter =
        phx_test_project()
        |> replace_file("test/support/data_case.ex", "defmodule Test.DataCase do\nend\n")
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", [])

      assert notices(igniter, "Test.DataCase is not as Phoenix wrote it") == [
               """
               Test.DataCase is not as Phoenix wrote it, so the installer placed none of the lines below.
               For the mocks and factories TESTING.md describes, a test case carries each once:

                   # after `use ExUnit.CaseTemplate`
                   setup {Test.Mocks, :setup_mocks}

                   # inside the quote of `using`
                   import Test.Factories
               """
             ]
    end
  end

  # ehos-tools#1166: a drain on the real clock fires the timers of a story fixed in the past.
  describe "the drain at the application's clock" do
    test "names the clock as the drain's in a new project's config/test.exs, as TESTING.md says" do
      igniter = installed()

      assert drain_clock(igniter) == [@drain_clock]
      assert igniter |> content("test/support/data_case.ex") |> lines_with("drain") == []
      assert hooks(igniter, "test/support/conn_case.ex") == @conn_case_hooks

      assert igniter |> content("TESTING.md") |> lines_with("drain") == [
               "do not run on their own in tests, and a test that needs one drains it with",
               "`EhosContract.Testing.drain/1`.",
               "A drain runs the timers that are due too. `config/test.exs` names `Test.ClockMock` as the",
               "drain's clock (`config :ehos_contract, EhosContract.Testing, now: ...`), so a drain runs at the",
               "days pass. The drain asks the clock on every call, so a test that fixes the time stubs it,",
               "every later call gets the real time. To see a timer come due, drain later with",
               "`EhosContract.Testing.drain(at: DateTime.add(opened, 25, :hour))`. The clock does not stamp the"
             ]

      # A single `expect` is used up before the drain, which then runs at the real time.
      assert igniter |> content("TESTING.md") |> lines_with("ClockMock, :now") == [
               "`stub(Test.ClockMock, :now, fn -> opened end)`: an `expect` answers its calls alone, and"
             ]

      assert notices(igniter, @drain_notice) == []
    end

    test "names it once, and changes nothing on a second run" do
      installed()
      |> Igniter.compose_task("ehos_app.install", [])
      |> assert_unchanged()
    end

    test "names it in a project made before with the template's clock, and says nothing" do
      igniter = installed() |> without_drain_clock() |> install_on()

      assert notices(igniter, @drain_notice) == []
      assert igniter |> apply_igniter!() |> drain_clock() == [@drain_clock]
    end

    test "tells a project with drain/1 in DataCase that it may go, once, and keeps it" do
      igniter = installed() |> without_drain_clock() |> with_drain() |> install_on()

      assert notices(igniter, @drain_notice) == [
               """
               config/test.exs now names Test.ClockMock as the clock of ehos_contract's
               drain, so EhosContract.Testing.drain/1 runs the timers at the time it gives.
               Test.DataCase defines drain/1. If it is the one ehos_app
               0.39.0 wrote, which drains at the same clock, it is no longer needed: a test can drain with
               EhosContract.Testing.drain/1, with `at:` for a later time, and drain/1 can then go.
               """
             ]

      igniter = apply_igniter!(igniter)

      assert drain_clock(igniter) == [@drain_clock]

      assert igniter |> content("test/support/data_case.ex") |> lines_with("def drain") ==
               ["  def drain(opts \\\\ []), do: opts"]

      assert igniter |> Igniter.compose_task("ehos_app.install", []) |> notices(@drain_notice) ==
               []
    end

    test "leaves a clock the project named for the drain as it is, and says nothing" do
      own = "config :ehos_contract, EhosContract.Testing, now: {Test.OtherClock, :now, []}"

      igniter =
        installed()
        |> without_drain_clock()
        |> edit_file("config/test.exs", &(&1 <> "\n" <> own <> "\n"))
        |> with_drain()
        |> install_on()

      assert notices(igniter, @drain_notice) == []
      assert igniter |> apply_igniter!() |> drain_clock() == [own]
    end

    test "names no clock where mocks.ex declares another clock's mock, or the template's in a comment" do
      igniter = apply_igniter!(made_before())

      mocks =
        igniter
        |> content("test/support/mocks.ex")
        |> String.replace_suffix(
          "end\n",
          """
            # Hammox.defmock(Test.ClockMock, for: Test.Clock)
            Hammox.defmock(Test.Billing.ClockMock, for: Test.Billing.Clock)
          end
          """
        )

      igniter = igniter |> replace_file("test/support/mocks.ex", mocks) |> install_again()

      # The engine refuses to start on a `now:` that names a module that is not there.
      assert drain_clock(igniter) == []
      assert igniter |> content("TESTING.md") |> lines_with("Test.ClockMock") == []
    end

    test "names no clock in a project kept on a commit of ehos_contract of its own, and says what to add" do
      run = kept_project() |> install_on(["--yes"])
      igniter = apply_igniter!(run)

      # The engine on that commit may not read the setting, and may not take `at:`.
      assert drain_clock(igniter) == []

      assert warnings(run, @drain_left) == [
               """
               config/test.exs does not name Test.ClockMock as the clock of ehos_contract's
               drain, because ehos_contract is on a source or a commit that this ehos_app does not know.
               Until config/test.exs names it, a drain with no `at:`, outside EhosContract.Clock.at/2, runs
               the timers due at the real time. ehos_contract reads the setting from v0.18.0. On a source or a commit
               from v0.18.0 on, add this line to config/test.exs, or move the project to the release this
               ehos_app pins, v0.23.0, and run the installer again:

                   config :ehos_contract, EhosContract.Testing, now: {Test.ClockMock, :now, []}
               """
             ]

      assert igniter |> content("TESTING.md") |> lines_with("ClockMock, :now") == []
      assert igniter |> content("TESTING.md") |> lines_with("drain(at:") == []
      assert igniter |> content("lib/test/clock.ex") |> lines_with("drain") == []
    end

    test "says nothing of the drain's clock to a kept project that names it already" do
      igniter =
        kept_project()
        |> install_again(["--yes"])
        |> edit_file("config/test.exs", &(&1 <> "\n" <> @drain_clock <> "\n"))
        |> install_on(["--yes"])

      assert warnings(igniter, @drain_left) == []
      assert igniter |> apply_igniter!() |> drain_clock() == [@drain_clock]
    end

    test "says nothing of the drain's clock to a kept project whose mocks.ex does not declare the template's clock" do
      igniter =
        kept_project()
        |> Igniter.create_new_file("test/support/mocks.ex", """
        defmodule Test.Mocks do
          @moduledoc false
        end
        """)
        |> install_on(["--yes"])

      assert warnings(igniter, @drain_left) == []
    end

    test "names no clock in a project without the template's, and TESTING.md names none" do
      igniter = apply_igniter!(made_before())

      assert drain_clock(igniter) == []

      assert igniter |> content("TESTING.md") |> lines_with("ClockMock") == []

      assert igniter |> content("TESTING.md") |> lines_with("`EhosContract.Testing.drain/1`.") ==
               ["`EhosContract.Testing.drain/1`."]
    end
  end

  describe "the test of every callback's @doc" do
    test "gives a new project the test that holds every callback of its behaviours to a @doc" do
      test = content(installed(), "test/callback_docs_test.exs")

      assert lines_with(test, "defmodule") == ["defmodule CallbackDocsTest do"]

      assert lines_with(test, ":application.get_key") == [
               "    {:ok, modules} = :application.get_key(:test, :modules)"
             ]
    end

    test "gives a project made before the test too, and says what its failures ask" do
      igniter = made_before()

      assert Igniter.exists?(igniter, "test/callback_docs_test.exs")

      assert notices(igniter, "test/callback_docs_test.exs now holds") == [
               """
               test/callback_docs_test.exs now holds docs/elixir.md's rule that every @callback of the
               application's behaviours has a @doc: run mix test, and give each callback it lists one
               saying what it does, what it answers and how it fails.
               """
             ]

      assert igniter |> content("docs/elixir.md") |> lines_with("callback_docs_test") == [
               "  `test/callback_docs_test.exs` holds this."
             ]

      igniter
      |> apply_igniter!()
      |> Igniter.compose_task("ehos_app.install", [])
      |> assert_unchanged()
    end

    test "says what its failures ask to a Phoenix project with code of its own" do
      run =
        phx_test_project()
        |> replace_file("lib/test_web/controllers/page_html/home.html.heex", "<h1>Mine</h1>\n")
        |> install_on()

      assert notices(run, "test/callback_docs_test.exs now holds") != []
      assert notices(install(), "test/callback_docs_test.exs now holds") == []
    end

    test "leaves a test of that name the project has as it is" do
      mine = "defmodule CallbackDocsTest do\nend\n"

      igniter =
        phx_test_project()
        |> Igniter.create_new_file("test/callback_docs_test.exs", mine)
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", [])

      assert content(igniter, "test/callback_docs_test.exs") == mine
      assert notices(igniter, "test/callback_docs_test.exs now holds") == []
    end
  end

  describe "the generated conventions test" do
    @describetag :tmp_dir

    # ehos-tools#908's module, with `submit/2` as one `with` of one step inside another.
    @nested """
    defmodule Order do
      def add(order, item) do
        case Map.fetch(order, :items) do
          {:ok, items} ->
            case Enum.find(items, &(&1 == item)) do
              nil -> {:ok, [item | items]}
              _found -> {:error, :already_added}
            end

          :error ->
            {:error, :no_items}
        end
      end

      def submit(order) do
        if order.open? do
          with {:ok, items} <- Map.fetch(order, :items) do
            {:ok, items}
          end
        else
          {:error, :closed}
        end
      end
    end
    """

    @flat """
    defmodule Order do
      def add(order, item) do
        case Map.fetch(order, :items) do
          {:ok, items} -> if item in items, do: {:error, :already_added}, else: {:ok, [item | items]}
          :error -> {:error, :no_items}
        end
      end

      def submit(%{open?: false}), do: {:error, :closed}

      def submit(%{open?: true} = order) do
        with {:ok, items} <- Map.fetch(order, :items),
             :ok <- some(items) do
          {:ok, items}
        end
      end

      defp some([]), do: {:error, :no_items}
      defp some([_ | _]), do: :ok
    end
    """

    test "names each block inside another, and each with of one step", %{tmp_dir: dir} do
      {output, status} = run_on_order(dir, @nested)

      assert status != 0
      assert output =~ "function of its own (docs/elixir.md): lib/order.ex:5, lib/order.ex:17"
      assert output =~ "A with of one step is a case (docs/elixir.md): lib/order.ex:17"
    end

    test "passes flat code, a one-line if as a value included", %{tmp_dir: dir} do
      assert {_output, 0} = run_on_order(dir, @flat)
    end

    test "passes flat code in a module that an if around it compiles", %{tmp_dir: dir} do
      assert {_output, 0} =
               run_on_order(dir, "if Code.ensure_loaded?(Mix) do\n#{@flat}end\n")
    end

    test "leaves a file its list names, until the file keeps the rules", %{tmp_dir: dir} do
      listed = &String.replace(&1, "@older_flow []", ~s(@older_flow ["lib/order.ex"]))

      assert {_output, 0} = run_on_order(dir, @nested, listed)

      {output, status} = run_on_order(dir, @flat, listed)
      assert status != 0

      assert output =~
               ~s(Keeps the rules now, or is gone; remove it from the list: ["lib/order.ex"])
    end

    test "says to remove a file that is gone from its list", %{tmp_dir: dir} do
      listed = &String.replace(&1, "@older_flow []", ~s(@older_flow ["lib/gone.ex"]))

      {output, status} = run_on_order(dir, @flat, listed)
      assert status != 0
      assert output =~ ~s(or is gone; remove it from the list: ["lib/gone.ex"])
      refute output =~ "File.Error"
    end
  end

  # What `mix precommit` of a new project asks of its code, asked of what `phx.new` and the
  # installer wrote together. The `e2e` job runs the whole gate, for a release of ehosctl alone.
  describe "a new project's own code" do
    @describetag :tmp_dir

    test "keeps the rules of its conventions test", %{tmp_dir: dir} do
      write_project(dir)

      assert {_output, 0} = run_files(dir, ["test/conventions_test.exs"])
    end

    test "gives its Credo nothing to report", %{tmp_dir: dir} do
      write_project(dir)
      {:ok, _started} = Application.ensure_all_started(:credo)

      report =
        ExUnit.CaptureIO.capture_io(fn ->
          config = Path.join(dir, ".credo.exs")
          credo = Credo.run([dir, "--config-file", config, "--format", "oneline"])
          send(self(), {:issues, Credo.Execution.get_issues(credo)})
        end)

      assert_received {:issues, issues}
      assert issues == [], report
    end
  end

  defp write_project(dir) do
    for {path, content} <- installed().assigns.test_files,
        Path.extname(path) in [".ex", ".exs"] do
      file = Path.join(dir, path)
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, content)
    end
  end

  # The generated test, in a project that is the test and `lib/order.ex`.
  defp run_on_order(dir, order, change \\ & &1) do
    File.mkdir_p!(Path.join(dir, "lib"))
    File.write!(Path.join(dir, "lib/order.ex"), order)
    write_conventions(dir, change)
    run_files(dir, ["conventions_test.exs"])
  end

  # The generated test over `parts`, modules that import Ecto.Query and carry the marker
  # ehos_contract gives a part of that kind. This package has neither library, so Ecto.Query is an
  # empty module here, and `test/generated_project/conventions_test.exs` runs the test with both.
  defp run_conventions(dir, parts) do
    File.mkdir_p!(Path.join(dir, "lib"))

    modules =
      for {module, kind} <- parts do
        """
        defmodule #{module} do
          import Ecto.Query
          def __ehos_implementation__, do: %{kind: #{inspect(kind)}}
        end
        """
      end

    File.write!(Path.join(dir, "ecto_query.exs"), "defmodule Ecto.Query, do: nil\n")
    File.write!(Path.join(dir, "lib/parts.ex"), modules)
    write_conventions(dir)
    run_files(dir, ["ecto_query.exs", "lib/parts.ex", "conventions_test.exs"])
  end

  # Without the file of phx.new that its list names, which `dir` does not have.
  defp write_conventions(dir, change \\ & &1) do
    test =
      installed()
      |> content("test/conventions_test.exs")
      |> String.replace(~r/@older_flow \[.*\]/, "@older_flow []")
      |> change.()

    File.write!(Path.join(dir, "conventions_test.exs"), test)
  end

  # Files run by ExUnit in a process of its own, since the test reads `lib/` of its working
  # directory, with nothing of the project compiled.
  defp run_files(dir, files) do
    args = ["-e", "ExUnit.start()" | Enum.flat_map(files, &["-r", &1])]
    System.cmd("elixir", args, cd: dir, stderr_to_stdout: true)
  end

  # A project an earlier version made, which it shows by its `ehos.yaml`, installed again.
  defp made_before do
    phx_test_project()
    |> Igniter.create_new_file("ehos.yaml", "schema: ehos.yaml/v2\n")
    |> apply_igniter!()
    |> Igniter.compose_task("ehos_app.install", [])
  end

  defp notices(igniter, start), do: Enum.filter(igniter.notices, &String.starts_with?(&1, start))

  # A project whose ehos_contract is on a commit this version does not know.
  defp kept_project do
    Igniter.Project.Deps.add_dep(
      phx_test_project(),
      {:ehos_contract, "~> 0.17.0",
       github: "EmpoweredHouse/ehos_contract",
       sparse: "packages/ehos_contract",
       ref: "ffffffffffffffffffffffffffffffffffffffff",
       override: true},
      yes?: true
    )
  end

  defp warnings(igniter, fragment),
    do: Enum.filter(igniter.warnings, &String.contains?(&1, fragment))

  # A project the template gave its clock before it named the clock as the drain's.
  defp without_drain_clock(igniter),
    do: edit_file(igniter, "config/test.exs", &String.replace(&1, @drain_clock <> "\n", ""))

  # Its DataCase with a drain/1 of its own, as 0.39.0 wrote one.
  defp with_drain(igniter) do
    edit_file(
      igniter,
      "test/support/data_case.ex",
      &String.replace_suffix(&1, "end\n", "\n  def drain(opts \\\\ []), do: opts\nend\n")
    )
  end

  # The lines of config/test.exs that configure `EhosContract.Testing`.
  defp drain_clock(igniter),
    do: igniter |> content("config/test.exs") |> lines_with("EhosContract.Testing")

  defp hooks(igniter, path),
    do: igniter |> content(path) |> lines("  use ExUnit.CaseTemplate", "  end")

  # The rule of the Markdown file at `path` whose item starts with `start`, to the next item.
  defp rule(igniter, path, start) do
    [first | rest] =
      igniter
      |> content(path)
      |> String.split("\n")
      |> Enum.drop_while(&(not String.starts_with?(&1, start)))

    rest = Enum.take_while(rest, &(&1 != "" and not String.starts_with?(&1, "- ")))
    Enum.join([first | rest], "\n") <> "\n"
  end
end
