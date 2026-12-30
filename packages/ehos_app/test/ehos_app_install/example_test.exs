defmodule Mix.Tasks.EhosApp.InstallTest.Example do
  use Mix.Tasks.EhosApp.InstallCase, async: true

  describe "--example" do
    test "generates a domain named as the application is in EHOS, a contract and its implementation" do
      igniter = installed(["--example"])

      assert lines_starting(content(igniter, "lib/test/domain.ex"), "  use ") == [
               "  use EhosContract.Domain, name: :test, language: :en"
             ]

      assert lines_starting(content(igniter, "lib/test/contracts/entries.ex"), "  use ") == [
               ~s|  use EhosContract.Contract, domain: Test.Domain, context: :entries, id: "test.entries"|
             ]

      assert lines_starting(content(igniter, "lib/test/entries/entry.ex"), "  use ") == [
               "  use Test.Contracts.Entries, aggregate: :entry"
             ]

      assert igniter
             |> content("test/test_web/entries_api_test.exs")
             |> lines("    assert_every_entry_refuses([Test.Contracts.Entries], %{", "    })") ==
               """
                   assert_every_entry_refuses([Test.Contracts.Entries], %{
                     "test.record_entry" =>
                       &command(conn, &1, "test.record_entry", %{entry_id: "e-1", amount: 10}),
                     "test.flag_entry" => &command(conn, &1, "test.flag_entry", %{entry_id: "e-1"})
                   })
               """
    end

    # ehos-tools#1346: a new project offers an AI assistant its capabilities from the first
    # commit. The domain lists them all and has each command and recording confirmed; it cannot
    # feature one, which ehos_contract refuses (E1). The contract adds guidance alone.
    test "opens every capability to an AI assistant from the domain, each command confirmed" do
      igniter = installed(["--example"])

      assert igniter
             |> content("lib/test/domain.ex")
             |> lines("  @behaviour EhosContract.Assistant", "end") == """
               @behaviour EhosContract.Assistant

               @impl EhosContract.Assistant
               def exposure(_capability), do: :listed

               @impl EhosContract.Assistant
               def confirm?(%EhosContract.Assistant.Capability{kind: kind}), do: kind in [:command, :record]
             end
             """

      assert igniter
             |> content("lib/test/contracts/entries.ex")
             |> lines("  @behaviour EhosContract.Assistant", "end") == """
               @behaviour EhosContract.Assistant

               @impl EhosContract.Assistant
               def guidance(%EhosContract.Assistant.Capability{name: :record_entry}),
                 do:
                   "Ask the person for the amount, a whole number. Give each new entry a fresh UUID as " <>
                     "entry_id: an id in use records onto that entry."

               def guidance(_capability), do: nil
             end
             """
    end

    # ehos_contract's `word-without-term` notes each word of a context's names of things that no
    # term of the context's glossary covers: without one, a new project's first check says
    # 1 notice (ehos-tools#125). ehos_contract is not a dependency of ehos_app, so this models that
    # one rule as ehos_contract 0.3.0 has it; the whole check, 0 errors, 0 warnings, 0 notices,
    # runs only in a generated project, as CI's `e2e` job makes one.
    test "gives the domain a term for every word the example contract names a thing with" do
      igniter = installed(["--example"])

      terms =
        igniter
        |> content("lib/test/domain.ex")
        |> calls(:term)
        |> Enum.map(fn [text | _] -> code_words(text) end)

      names =
        igniter
        |> content("lib/test/contracts/entries.ex")
        |> names_of_things()

      assert names == [:entry, :amount, :amount]
      assert untermed(names, terms) == []

      # A term covers its words only where they stand in a name in a row.
      assert untermed([:amount], [["entry", "amount"]]) == ["amount"]
      assert untermed([:entry_amount], [["entry", "amount"]]) == []
    end

    test "says that the caller gives an entry's identity, a fresh one" do
      contract = installed(["--example"]) |> content("lib/test/contracts/entries.ex")

      assert lines(
               contract,
               "    # The caller gives the entry's identity: it is not `generated: :uuid` with a `creates:`",
               "    identity :entry_id"
             ) ==
               """
                   # The caller gives the entry's identity: it is not `generated: :uuid` with a `creates:`
                   # command, which together would have the engine generate it. So a call without `entry_id` is
                   # refused as invalid. Give each new entry a fresh id, a UUID: an id in use records onto that
                   # entry, and `Entry` does not read its state, so even onto a flagged one. A UUID only avoids
                   # collisions; it does not guard an entry, since whoever may `record_entry` may name any id.
                   identity :entry_id
               """
    end

    test "serves the contract under /api, behind the credential check" do
      router = installed(["--example"]) |> content("lib/test_web/router.ex")

      # The in-memory project formats without Phoenix's `locals_without_parens`.
      assert lines(router, "  pipeline :commands do", "  end") == """
               pipeline :commands do
                 plug(:accepts, ["json"])
                 plug(EhosContract.Auth.Plug)
               end
             """

      assert lines(router, ~s|  scope "/api" do|, "  end") == """
               scope "/api" do
                 pipe_through(:commands)

                 forward("/", EhosContract.Plug, contracts: [Test.Contracts.Entries])
               end
             """
    end

    # The library is not fetched yet when a new project's files are written, as here, and
    # `mix format` keeps parentheses it finds (ehos-tools#1931).
    test "writes the contract and the domain without parentheses, as the library's docs do" do
      igniter = installed(["--example"])

      for path <- ["lib/test/contracts/entries.ex", "lib/test/domain.ex"] do
        assert Regex.scan(~r/^ *[a-z_]+\(.*/m, content(igniter, path)) == []
      end
    end

    test "publishes a recorded entry under the application's name" do
      assert installed(["--example"])
             |> content("lib/test/contracts/entries.ex")
             |> lines("  publish :entry_recorded,", "    fields: [:entry_id, :amount]") == """
               publish :entry_recorded,
                 from: :recorded,
                 fields: [:entry_id, :amount]
             """
    end

    test "names the example contract's id under the application's name, as the engine requires" do
      assert installed(["--example"])
             |> content("lib/test/contracts/entries.ex")
             |> lines_starting("  use ") == [
               ~s|  use EhosContract.Contract, domain: Test.Domain, context: :entries, id: "test.entries"|
             ]

      assert my_shop_example()
             |> content("lib/my_shop/contracts/entries.ex")
             |> lines_starting("  use ") == [
               ~s|  use EhosContract.Contract, domain: MyShop.Domain, context: :entries, id: "my-shop.entries"|
             ]
    end

    test "says the name the library builds from the name EHOS gives the application, a dash included" do
      igniter = my_shop_example()

      assert content(igniter, "lib/my_shop/contracts/entries.ex")
             |> lines(
               "  # What other applications may learn of an entry: the one way an event leaves this one. The",
               "    fields: [:entry_id, :amount]"
             ) == """
               # What other applications may learn of an entry: the one way an event leaves this one. The
               # library names each from the domain's name, the publication and its version, 1 unless
               # `version:` says otherwise. Other applications receive the first as
               # "my-shop.entry_recorded.v1" and subscribe to it as
               # `{:"my-shop", :entry_recorded, 1}`.
               publish :entry_recorded,
                 from: :recorded,
                 fields: [:entry_id, :amount]
             """

      assert igniter.warnings == []
    end

    test "names EHOS's application with dashes, which allow no underscore" do
      assert Install.ehos_name(:my_shop) == "my-shop"
      assert Install.ehos_name(:shop) == "shop"
    end

    test "writes a page that issues a command as the person signed in, through a context" do
      igniter = installed(["--example"])

      entries = content(igniter, "lib/test/entries.ex")

      assert lines_with(entries, "EhosContract.call(") == [
               ~s|    EhosContract.call({:command, "test.record_entry"}, params,|
             ]

      assert lines_with(entries, "      form: true,") == ["      form: true,"]

      live = content(igniter, "lib/test_web/live/entry_live.ex")
      assert lines_with(live, "defmodule") == ["defmodule TestWeb.EntryLive do"]
      assert lines_with(live, "Session.actor(") |> length() == 2
      assert lines_with(live, "Entries.record_entry(") |> length() == 1
      assert lines_with(live, "Form.changeset(") |> length() == 1
      refute live =~ "dispatch"

      # A duplicate's receipt says what the first submit recorded (ehos-tools#1921).
      assert lines_with(live, "duplicate: true") == [
               "  defp recorded(%Receipt{duplicate: true, events: [%{amount: amount}]}),"
             ]

      assert lines_with(content(igniter, "test/test_web/live/entry_live_test.exs"), "sign_in(") ==
               [~s|    token = sign_in("u-person", capabilities)|]

      assert lines_with(content(igniter, "lib/test_web/AGENTS.md"), "`EntryLive`") == [
               "  params. `EntryLive`, at `/entries/new`, is such a page, with its context"
             ]
    end

    test "serves the page behind :signed_in, in a scope of its own" do
      igniter = installed(["--example"])

      assert igniter
             |> content("lib/test_web/router.ex")
             |> lines(~s|  scope "/entries", TestWeb do|, "  end") ==
               """
                 scope "/entries", TestWeb do
                   pipe_through([:browser, :signed_in])

                   live("/new", EntryLive)
                 end
               """
    end

    test "keeps a route to the page the developer moved, and adds none" do
      igniter =
        installed(["--example"])
        |> edit_file("lib/test_web/router.ex", fn content ->
          content
          |> String.replace(~s|live("/new", EntryLive)|, ~s|live("/record", EntryLive)|)
        end)
        |> install_again(["--example"])

      router = content(igniter, "lib/test_web/router.ex")
      assert lines_with(router, "EntryLive") == [~s|    live("/record", EntryLive)|]
    end

    test "writes no page in an API alone, which has no sign-in to put it behind" do
      igniter =
        phx_test_project()
        |> replace_file("lib/test_web/router.ex", """
        defmodule TestWeb.Router do
          use TestWeb, :router

          pipeline :api do
            plug :accepts, ["json"]
          end
        end
        """)
        |> Igniter.compose_task("ehos_app.install", ["--example"])
        |> apply_igniter!()

      refute content(igniter, "lib/test_web/router.ex") =~ "EntryLive"
      refute Igniter.exists?(igniter, "lib/test_web/live/entry_live.ex")
      refute Igniter.exists?(igniter, "lib/test/entries.ex")
    end

    test "writes no page behind a :signed_in pipeline of the project's own without :browser" do
      igniter =
        phx_test_project()
        |> replace_file("lib/test_web/router.ex", """
        defmodule TestWeb.Router do
          use TestWeb, :router

          pipeline :signed_in do
            plug :accepts, ["json"]
          end
        end
        """)
        |> Igniter.compose_task("ehos_app.install", ["--example"])
        |> apply_igniter!()

      refute content(igniter, "lib/test_web/router.ex") =~ "EntryLive"
      refute Igniter.exists?(igniter, "lib/test_web/live/entry_live.ex")
    end

    test "writes no page beside an <App>.Entries of the project's own, and says why" do
      run =
        phx_test_project()
        |> Igniter.create_new_file("lib/test/ledger/entries.ex", """
        defmodule Test.Entries do
          def all, do: []
        end
        """)
        |> Igniter.compose_task("ehos_app.install", ["--example"])

      igniter = apply_igniter!(run)

      refute Igniter.exists?(igniter, "lib/test_web/live/entry_live.ex")
      refute content(igniter, "lib/test_web/router.ex") =~ "EntryLive"
      refute content(igniter, "lib/test_web/AGENTS.md") =~ "`EntryLive`"
      assert [_notice] = notices_about(run, "so the example's page that records an entry was not")
    end

    test "routes no page of the project's own through pipelines its router lacks" do
      igniter =
        phx_test_project()
        |> replace_file("lib/test_web/router.ex", """
        defmodule TestWeb.Router do
          use TestWeb, :router

          pipeline :api do
            plug :accepts, ["json"]
          end
        end
        """)
        |> Igniter.create_new_file("lib/test_web/live/entry_live.ex", """
        defmodule TestWeb.EntryLive do
        end
        """)
        |> Igniter.compose_task("ehos_app.install", ["--example"])
        |> apply_igniter!()

      refute content(igniter, "lib/test_web/router.ex") =~ "EntryLive"
    end

    test "writes no page beside an EntryLive of the project's own, nor names it in the docs" do
      run =
        phx_test_project()
        |> Igniter.create_new_file("lib/test_web/live/entry_live.ex", """
        defmodule TestWeb.EntryLive do
          use TestWeb, :live_view

          # Unlike Entries.record_entry(actor, params), this page records nothing.
        end
        """)
        |> Igniter.compose_task("ehos_app.install", ["--example"])

      igniter = apply_igniter!(run)

      refute content(igniter, "lib/test_web/router.ex") =~ "EntryLive"
      refute Igniter.exists?(igniter, "lib/test/entries.ex")
      refute content(igniter, "lib/test_web/AGENTS.md") =~ "`EntryLive`"
      assert [_notice] = notices_about(run, "so the example's page that records an entry was not")
    end

    test "names in the docs an EntryLive an earlier version wrote, which sends the form's params alone" do
      igniter =
        phx_test_project()
        |> Igniter.create_new_file("lib/test_web/live/entry_live.ex", """
        defmodule TestWeb.EntryLive do
          use TestWeb, :live_view

          def handle_event("record", %{"entry" => params}, socket) do
            Entries.record_entry(socket.assigns.actor, params)
            {:noreply, socket}
          end
        end
        """)
        |> Igniter.compose_task("ehos_app.install", [])
        |> apply_igniter!()

      assert lines_with(content(igniter, "lib/test_web/AGENTS.md"), "`EntryLive`") == [
               "  params. `EntryLive`, at `/entries/new`, is such a page, with its context"
             ]
    end

    test "routes the page beside a route to a LiveView under its name" do
      igniter =
        phx_test_project()
        |> edit_file("lib/test_web/router.ex", fn content ->
          String.replace(
            content,
            ~s|    get("/", PageController, :home)\n|,
            ~s|    get("/", PageController, :home)\n    live("/ledger/new", EntryLive.Form, :new)\n|
          )
        end)
        |> Igniter.compose_task("ehos_app.install", ["--example"])
        |> apply_igniter!()

      router = content(igniter, "lib/test_web/router.ex")

      assert lines_with(router, "EntryLive.Form") == [
               ~s|    live("/ledger/new", EntryLive.Form, :new)|
             ]

      assert lines_with(router, "EntryLive)") == [~s|    live("/new", EntryLive)|]
    end

    test "writes no page where the router names /entries already, and says why" do
      run =
        phx_test_project()
        |> edit_file("lib/test_web/router.ex", fn content ->
          String.replace(
            content,
            ~s|    get("/", PageController, :home)\n|,
            ~s|    get("/", PageController, :home)\n    resources("/entries", EntryController)\n|
          )
        end)
        |> Igniter.compose_task("ehos_app.install", ["--example"])

      igniter = apply_igniter!(run)

      refute content(igniter, "lib/test_web/router.ex") =~ "EntryLive"
      refute Igniter.exists?(igniter, "lib/test/entries.ex")
      refute content(igniter, "lib/test_web/AGENTS.md") =~ "`EntryLive`"
      assert [_notice] = notices_about(run, "The router names /entries already")
    end

    test "writes nothing of it unless asked" do
      igniter = installed()

      refute Igniter.exists?(igniter, "lib/test/domain.ex")
      refute Igniter.exists?(igniter, "lib/test/entries.ex")
      refute Igniter.exists?(igniter, "lib/test_web/live/entry_live.ex")
      refute content(igniter, "lib/test_web/router.ex") =~ "EhosContract.Plug"
    end
  end

  # The example, installed in a project whose application is `:my_shop`.
  defp my_shop_example do
    [app_name: :my_shop]
    |> phx_test_project()
    |> Igniter.compose_task("ehos_app.install", ["--example"])
    |> apply_igniter!()
  end

  # What `word-without-term` reads of a contract, as ehos_contract 0.3.0's `CodeWords.names/1`
  # does: the names of its units (aggregates and DCBs), its read models and its fields, but not
  # its commands and events, a unit's identity, or a field typed `{:id, entity}`.
  defp names_of_things(contract) do
    for [name | rest] <- calls(contract, [:aggregate, :dcb, :read_model, :field]),
        not match?([{:id, _} | _], rest),
        do: name
  end

  # Each word of more than two letters, of the `names`, that no term (as its words) covers
  # where it stands whole and in order in the name.
  defp untermed(names, terms) do
    for name <- names,
        words = code_words(name),
        covered = Enum.flat_map(terms, &covered_positions(words, &1)),
        {word, position} <- Enum.with_index(words),
        position not in covered,
        String.length(word) > 2,
        uniq: true,
        do: word
  end

  defp covered_positions(words, term) do
    size = length(term)

    for start <- 0..(length(words) - size)//1,
        Enum.slice(words, start, size) == term,
        position <- start..(start + size - 1),
        do: position
  end

  defp code_words(name) when is_atom(name), do: name |> Atom.to_string() |> code_words()

  defp code_words(text),
    do: text |> String.downcase() |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true)
end
