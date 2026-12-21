defmodule Mix.Tasks.EhosApp.InstallTest.Dependencies do
  use Mix.Tasks.EhosApp.InstallCase, async: true

  # ehos_contract's release this ehos_app pins, by the commit its tag names.
  @release_ref "09b544f9300905e4307793fe61fafc7ae3a212e8"

  # The commit an earlier ehos_app pinned.
  @earlier_ref "da9f56f3da4f1d5737bf0b5fc917254b7b2a6dfb"

  # ehos_contract's release v0.20.0, which `main` pinned before ehos_app 0.43.0's release.
  @twenty_ref "cb7d90d9cac62209848a1c4b98166e789e415a17"

  # ehos_contract's release v0.22.0, which ehos_app 0.46.0 to 0.48.0 pinned.
  @twenty_two_ref "18bcf1f5897f4f4ec592b31ff8793edf5969b5b9"

  # ehos_contract's release v0.21.0, which ehos_app 0.43.0 to 0.45.0 pinned.
  @twenty_one_ref "49fc60a048cbb48779c08ce61452a46178d03161"

  # ehos_contract's release v0.19.0, which ehos_app 0.42.0 pinned.
  @nineteen_ref "3b6bf859106c456a737840b2a5e1cb02b868e2ae"

  # ehos_contract's release v0.18.0, which ehos_app 0.40.0 and 0.41.0 pinned.
  @last_release_ref "aa9f396472f1208c5d6009c1818d135339a9c694"

  # ehos_contract's release v0.12.0, which ehos_app 0.22.0 to 0.26.0 pinned.
  @previous_release_ref "190105d1fe87a7418cd1b92eadd29dba27edb3b3"

  @license_notice """
  LICENSE is the Apache License 2.0, with no copyright holder yet. Before the first push, replace
  [name of copyright owner] in it with the person or company that owns the application. If the
  application takes other terms, replace LICENSE.
  """

  # What the notice of a move says after the packages it names.
  @moved_to_release """
   from ehos_contract's main, or the commit an earlier ehos_app
  pinned, to its release v0.23.0, commit 09b544f9300905e4307793fe61fafc7ae3a212e8
  (ehos-tools' T-11). The next `mix deps.get` takes that commit into mix.lock, which may be
  older than the one main had locked: read the diff of mix.lock before committing it.

  From 0.3.0, ehos_contract's 0.4.0 to 0.7.0 change what a project must do (their release
  notes say how): the engine's tables move to version 4, and the release before them must be
  stopped before they move, since it does not refuse the newer tables; every contract's
  version moves once, and read models are marked stale; a contract's own `process`, stage
  groups and `terminal:` no longer compile, and a run is a module of its own,
  `use EhosContract.Process`; a duration longer than 100 years no longer compiles; and
  ehos_contract.lock holds every event's fields, recorded before any event changes.

  ehos_contract's 0.14.0, 0.15.0 and 0.16.0 change what a project must do; their release
  notes list each change. Among them: the engine's tables move to version 7, through a
  migration this run adds where none goes there yet, and the engine does not start before it
  runs; a release on an earlier ehos_contract does not start on version 7
  either, so stop it before the migration runs, and to go back to it, roll the migration back
  with the new release first; an append wakes the subscriptions when it commits, through
  Oban's Postgres notifier on Oban's prefix, and otherwise waits for their poll, now every 30
  seconds, so a project that gave Oban another notifier or prefix, or whose schema's name is
  44 bytes or longer, gives the `EhosContract` child in application.ex a lower
  `subscription_poll:`;
  `EhosContract.Plug` refuses a command or a recorded event that is not JSON, so a test or a
  caller of `/api` sends `content-type: application/json`, which the example's test of `/api`
  that an earlier ehos_app wrote with --example does not; and a project with personal data
  reads the changes to the rewrap and to a data key that does not unwrap at boot. Nothing
  asks it, but `EhosContract.call/3` now reads a form's params with `form: true`, so a
  context need not convert a form's text by hand
  (deps/ehos_contract/packages/ehos_contract/docs/forms.md).

  ehos_contract's 0.18.0 changes what a project must do too: a query's param that a query
  string cannot carry, such as a list of values made of fields, no longer compiles; and the
  engine does not start with a key in `config :ehos_contract` that looks like a misspelling
  of `EhosContract.Testing`.

  ehos_contract's 0.19.0 changes what a project must do too: the library builds the name of a
  published event from the domain's name, the publication and its version, so a `publish`
  that names itself with `as:` and a `subscribe` named by a string no longer compile;
  ehos_contract.lock records each publication's fields beside the events, so run
  `mix ehos_contract.schema` once the project compiles and commit the file; and the manifest
  of a project whose contracts publish an event, or subscribe to one that a policy handles,
  is `ehos.manifest/v10`, which EHOS 0.33.0 and later deploy.

  ehos_contract's 0.20.0 asks nothing of a project. It lets a project open its capabilities
  to an AI assistant. Each capability stays hidden until its contract or the domain
  implements `EhosContract.Assistant`, and `mix ehos_contract.check` gives a notice until
  then. The domain of a new project opens them all. To open them in this project, read "Open
  a capability to an AI assistant" in deps/ehos_contract/packages/ehos_contract/docs/contract.md.

  ehos_contract's 0.21.0 changes the bundle: `mix ehos_contract.bundle` writes
  `ehos.bundle/v3`, with the assistant document `ehos.assistant.json`, and only for the
  domain that the manifest names. `ehosctl` reads it from 0.61.0, and the CI workflow of this
  ehos_app installs one that does. If this run left your workflow as it is, move its
  `ehosctl` to 0.61.0 or later. An EHOS that does not read `ehos.bundle/v3` gets the build
  without the document. Code that calls `EhosContract.Auth.Bundle.index/3` calls `index/4` now.

  ehos_contract's 0.22.0 records the client of each call, and who acted for its subject, in
  the metadata of each event the call appends and on its command's row. The engine's tables
  move to version 8 and the verifier's to version 5, through the migrations this run
  adds where none goes there yet. Run them before the release starts, which it does not do on
  older tables, and stop a release on an earlier ehos_contract before they run, since it does
  not start on version 8 either. `EhosContract.Actor.credential/4` raises on a subject that
  is not UTF-8, holds a NUL or is longer than 255 bytes, and `EhosContract.Auth.verify/2`
  refuses such a credential.

  ehos_contract's 0.23.0 accepts the domain's seed actor only in the seed run that EHOS
  marks from its release after 0.41.0, or under Mix in `:dev` or `:test` where
  `config :ehos_contract, allow_seed: true` allows it. This run adds that line to
  config/dev.exs and config/test.exs; never move it to config/config.exs. On an EHOS that
  does not mark the seed run, the seed fails and an ephemeral environment does not start.
  The seed's `records:` can list an event that only an outside system sends:
  /ehos-app:sample-data says how.
  """

  describe "dependencies" do
    # T-11: ehos_contract's release, by the commit its tag names.
    test "adds the engine and the credential verifier from ehos_contract's release" do
      igniter = installed()

      assert dep(igniter, :ehos_contract) ==
               {:ehos_contract, "~> 0.23.0",
                github: "EmpoweredHouse/ehos_contract",
                sparse: "packages/ehos_contract",
                ref: @release_ref,
                override: true}

      assert dep(igniter, :ehos_contract_auth) ==
               {:ehos_contract_auth, "~> 0.23.0",
                github: "EmpoweredHouse/ehos_contract",
                sparse: "packages/ehos_contract_auth",
                ref: @release_ref}
    end

    test "adds the bus adapter from its release" do
      assert dep(installed(), :ehos_bus) ==
               {:ehos_bus, "~> 0.1.0",
                github: "EmpoweredHouse/ehos-tools",
                sparse: "packages/ehos_bus",
                ref: EhosApp.Pins.fetch!("ehos_bus").ref}
    end

    # A release says it requires `EhosApp.requires/0` (eh-os D-91): it has to be what the
    # installer writes.
    test "writes each requirement a release says this ehos_app has" do
      igniter = installed()

      written =
        Map.new(
          [:ehos_contract, :ehos_contract_auth, :ehos_design, :ehos_bus],
          &{Atom.to_string(&1), igniter |> dep(&1) |> elem(1)}
        )

      assert written == EhosApp.requires()
    end

    test "runs Boundary's compiler first, and the contract's after Elixir's" do
      assert installed() |> trimmed_lines_starting("mix.exs", "compilers:") == [
               "compilers: [:boundary, :phoenix_live_view] ++ Mix.compilers() ++ [:ehos_contract],"
             ]
    end

    test "runs the contract check in precommit" do
      install()
      |> assert_has_patch("mix.exs", """
      + |        "ehos_contract.check"
      """)
    end

    test "keeps itself out of the application: needed only for upgrades, in development" do
      igniter =
        phx_test_project()
        |> Igniter.Project.Deps.add_dep(
          {:ehos_app, github: "EmpoweredHouse/ehos-tools", sparse: "packages/ehos_app"}
        )
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", [])
        |> apply_igniter!()

      assert dep(igniter, :ehos_app) ==
               {:ehos_app,
                github: "EmpoweredHouse/ehos-tools",
                sparse: "packages/ehos_app",
                only: :dev,
                runtime: false}
    end

    test "keeps itself to development when ehosctl pinned it with a version requirement" do
      igniter =
        phx_test_project()
        |> Igniter.Project.Deps.add_dep(
          {:ehos_app, "== 0.3.0",
           github: "EmpoweredHouse/ehos-tools",
           sparse: "packages/ehos_app",
           ref: "bc23245f0e07d49ad5a2969707727b9e650ccc28"}
        )
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", [])
        |> apply_igniter!()

      assert dep(igniter, :ehos_app) ==
               {:ehos_app, "== 0.3.0",
                github: "EmpoweredHouse/ehos-tools",
                sparse: "packages/ehos_app",
                ref: "bc23245f0e07d49ad5a2969707727b9e650ccc28",
                only: :dev,
                runtime: false}
    end

    test "moves both packages from the commit 0.4 pinned to the release" do
      igniter =
        phx_test_project()
        |> Igniter.Project.Deps.add_dep(
          {:ehos_contract, "~> 0.3.0-dev",
           github: "EmpoweredHouse/ehos_contract",
           sparse: "packages/ehos_contract",
           ref: @earlier_ref,
           override: true},
          yes?: true
        )
        |> Igniter.Project.Deps.add_dep(
          {:ehos_contract_auth, "~> 0.1.0-dev",
           github: "EmpoweredHouse/ehos_contract",
           sparse: "packages/ehos_contract_auth",
           ref: @earlier_ref},
          yes?: true
        )
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", ["--yes"])
        |> apply_igniter!()

      assert dep(igniter, :ehos_contract) ==
               {:ehos_contract, "~> 0.23.0",
                github: "EmpoweredHouse/ehos_contract",
                sparse: "packages/ehos_contract",
                ref: @release_ref,
                override: true}

      assert dep(igniter, :ehos_contract_auth) ==
               {:ehos_contract_auth, "~> 0.23.0",
                github: "EmpoweredHouse/ehos_contract",
                sparse: "packages/ehos_contract_auth",
                ref: @release_ref}
    end

    test "moves both packages from v0.12.0, which 0.22.0 to 0.26.0 pinned, to the release" do
      igniter =
        phx_test_project()
        |> Igniter.Project.Deps.add_dep(
          {:ehos_contract, "~> 0.12.0",
           github: "EmpoweredHouse/ehos_contract",
           sparse: "packages/ehos_contract",
           ref: @previous_release_ref,
           override: true},
          yes?: true
        )
        |> Igniter.Project.Deps.add_dep(
          {:ehos_contract_auth, "~> 0.9.0",
           github: "EmpoweredHouse/ehos_contract",
           sparse: "packages/ehos_contract_auth",
           ref: @previous_release_ref},
          yes?: true
        )
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", ["--yes"])
        |> apply_igniter!()

      assert dep(igniter, :ehos_contract) ==
               {:ehos_contract, "~> 0.23.0",
                github: "EmpoweredHouse/ehos_contract",
                sparse: "packages/ehos_contract",
                ref: @release_ref,
                override: true}

      assert dep(igniter, :ehos_contract_auth) ==
               {:ehos_contract_auth, "~> 0.23.0",
                github: "EmpoweredHouse/ehos_contract",
                sparse: "packages/ehos_contract_auth",
                ref: @release_ref}
    end

    # T-02: ehos_contract 0.19.0 builds a published event's name, so the example 0.41.0 wrote
    # with --example, which names its publications with `as:`, no longer compiles. The installer
    # says so and leaves the contract to the developer: the new name moves its subscribers.
    test "moves a project 0.41.0 made to the release, and names its contracts' self-named publications" do
      igniter =
        phx_test_project()
        |> Igniter.Project.Deps.add_dep(
          {:ehos_contract, "~> 0.18.0",
           github: "EmpoweredHouse/ehos_contract",
           sparse: "packages/ehos_contract",
           ref: @last_release_ref,
           override: true},
          yes?: true
        )
        |> Igniter.Project.Deps.add_dep(
          {:ehos_contract_auth, "~> 0.19.0",
           github: "EmpoweredHouse/ehos_contract",
           sparse: "packages/ehos_contract_auth",
           ref: @last_release_ref},
          yes?: true
        )
        |> Igniter.create_new_file("lib/test/contracts/entries.ex", """
        defmodule Test.Contracts.Entries do
          use EhosContract.Contract, domain: Test.Domain, context: :entries, id: "test.entries"

          publish :entry_recorded,
            as: "test.entry.recorded.v1",
            from: :recorded,
            fields: [:entry_id, :amount]
        end
        """)
        |> Igniter.create_new_file("lib/test/contracts/ledger.ex", """
        defmodule Test.Contracts.Ledger do
          use EhosContract.Contract, domain: Test.Domain, context: :ledger, id: "test.ledger"

          subscribe "billing.invoice.issued.v1", as: :invoice_issued
        end
        """)
        |> Igniter.create_new_file("lib/test/contracts/audit.ex", """
        defmodule Test.Contracts.Audit do
          use EhosContract.Contract, domain: Test.Domain, context: :audit, id: "test.audit"

          publish :entry_audited do
            as "test.entry.audited.v1"
            from :audited
          end

          subscribe "\#{@billing}.invoice.paid.v1", as: :invoice_paid
        end
        """)
        |> Igniter.create_new_file("lib/test/contracts/corrections.ex", """
        defmodule Test.Contracts.Corrections do
          use EhosContract.Contract, domain: Test.Domain, context: :corrections, id: "test.corrections"

          publish :entry_corrected, as: "test.entry.corrected.v1" do
            from :corrected
          end
        end
        """)
        |> Igniter.create_new_file("lib/test/contracts/voids.ex", """
        defmodule Test.Contracts.Voids do
          use EhosContract.Contract, domain: Test.Domain, context: :voids, id: "test.voids"

          subscribe "billing." <> "invoice.voided.v1", as: :invoice_voided
        end
        """)
        |> Igniter.create_new_file("lib/test/notifications.ex", """
        defmodule Test.Notifications do
          def listen, do: subscribe("entries")

          defp subscribe(topic), do: Phoenix.PubSub.subscribe(Test.PubSub, topic)
        end
        """)
        |> Igniter.create_new_file("lib/test/contracts/orders.ex", """
        defmodule Test.Contracts.Orders do
          use EhosContract.Contract, domain: Test.Domain, context: :orders, id: "test.orders"

          publish :order_placed, from: :placed, fields: [:order_id]
          subscribe {:billing, :invoice_issued, 1}, as: :invoice_issued
        end
        """)
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", ["--yes"])

      assert dep(igniter, :ehos_contract) ==
               {:ehos_contract, "~> 0.23.0",
                github: "EmpoweredHouse/ehos_contract",
                sparse: "packages/ehos_contract",
                ref: @release_ref,
                override: true}

      assert dep(igniter, :ehos_contract_auth) ==
               {:ehos_contract_auth, "~> 0.23.0",
                github: "EmpoweredHouse/ehos_contract",
                sparse: "packages/ehos_contract_auth",
                ref: @release_ref}

      assert ("ehos_contract and ehos_contract_auth were moved" <> @moved_to_release) in igniter.notices

      assert igniter.warnings == [
               """
               lib/test/contracts/audit.ex, lib/test/contracts/corrections.ex, lib/test/contracts/entries.ex, lib/test/contracts/ledger.ex, lib/test/contracts/voids.ex: a `publish` with `as:` or a `subscribe` named by a
               string, which ehos_contract v0.23.0 refuses to compile. Take `as:`
               out: the library names the event `<domain>.<publication>.v<version>`, so
               `publish :entry_recorded` publishes `<domain>.entry_recorded.v1`. Subscribe as
               `subscribe {:<domain>, :entry_recorded, 1}`, with a domain name that has a dash
               quoted, `{:"my-shop", :entry_recorded, 1}`. A name that changes moves the publisher
               and its subscribers together, and the relay of a renamed publication starts at the
               head of the log, so let the old relay publish what it holds before you deploy;
               ehos_contract's CHANGELOG.md for 0.19.0 says how.
               """
             ]

      assert content(igniter, "lib/test/contracts/entries.ex") =~ ~s(as: "test.entry.recorded.v1")
    end

    # ehos-tools#1346: the move from 0.19.0, which 0.42.0 pinned, leaves the project's domain as it
    # is, so its capabilities stay hidden until its team opens them.
    test "moves a project 0.42.0 made to the release, and leaves its domain's capabilities hidden" do
      domain = """
      defmodule Test.Domain do
        use EhosContract.Domain, name: :test, language: :en

        actor :clerk, :human, "Clerk"
      end
      """

      igniter =
        phx_test_project()
        |> Igniter.Project.Deps.add_dep(
          {:ehos_contract, "~> 0.19.0",
           github: "EmpoweredHouse/ehos_contract",
           sparse: "packages/ehos_contract",
           ref: @nineteen_ref,
           override: true},
          yes?: true
        )
        |> Igniter.Project.Deps.add_dep(
          {:ehos_contract_auth, "~> 0.20.0",
           github: "EmpoweredHouse/ehos_contract",
           sparse: "packages/ehos_contract_auth",
           ref: @nineteen_ref},
          yes?: true
        )
        |> Igniter.create_new_file("lib/test/domain.ex", domain)
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", ["--yes"])

      assert dep(igniter, :ehos_contract) ==
               {:ehos_contract, "~> 0.23.0",
                github: "EmpoweredHouse/ehos_contract",
                sparse: "packages/ehos_contract",
                ref: @release_ref,
                override: true}

      assert dep(igniter, :ehos_contract_auth) ==
               {:ehos_contract_auth, "~> 0.23.0",
                github: "EmpoweredHouse/ehos_contract",
                sparse: "packages/ehos_contract_auth",
                ref: @release_ref}

      assert ("ehos_contract and ehos_contract_auth were moved" <> @moved_to_release) in igniter.notices
      assert igniter.warnings == []
      refute content(igniter, "lib/test/domain.ex") =~ "EhosContract.Assistant"
    end

    for {version, ref, pinned_by} <- [
          {"0.20.0", @twenty_ref, "main pinned before 0.43.0's release"},
          {"0.21.0", @twenty_one_ref, "0.43.0 to 0.45.0 pinned"},
          {"0.22.0", @twenty_two_ref, "0.46.0 to 0.48.0 pinned"}
        ] do
      test "moves a project on v#{version}, which #{pinned_by}, to the release, and allows its seed" do
        igniter =
          phx_test_project()
          |> Igniter.Project.Deps.add_dep(
            {:ehos_contract, "~> #{unquote(version)}",
             github: "EmpoweredHouse/ehos_contract",
             sparse: "packages/ehos_contract",
             ref: unquote(ref),
             override: true},
            yes?: true
          )
          |> Igniter.Project.Deps.add_dep(
            {:ehos_contract_auth, "~> #{unquote(version)}",
             github: "EmpoweredHouse/ehos_contract",
             sparse: "packages/ehos_contract_auth",
             ref: unquote(ref)},
            yes?: true
          )
          |> apply_igniter!()
          |> Igniter.compose_task("ehos_app.install", ["--yes"])

        assert dep(igniter, :ehos_contract) ==
                 {:ehos_contract, "~> 0.23.0",
                  github: "EmpoweredHouse/ehos_contract",
                  sparse: "packages/ehos_contract",
                  ref: @release_ref,
                  override: true}

        assert dep(igniter, :ehos_contract_auth) ==
                 {:ehos_contract_auth, "~> 0.23.0",
                  github: "EmpoweredHouse/ehos_contract",
                  sparse: "packages/ehos_contract_auth",
                  ref: @release_ref}

        assert content(igniter, "config/dev.exs") =~ "allow_seed: true"
        assert content(igniter, "config/test.exs") =~ "allow_seed: true"

        assert ("ehos_contract and ehos_contract_auth were moved" <> @moved_to_release) in igniter.notices
        assert igniter.warnings == []
      end
    end

    test "moves both packages from main, which 0.5.0 to 0.6.1 followed, to the release" do
      igniter =
        phx_test_project()
        |> Igniter.Project.Deps.add_dep(
          {:ehos_contract, "~> 0.3.0-dev",
           github: "EmpoweredHouse/ehos_contract",
           sparse: "packages/ehos_contract",
           branch: "main",
           override: true},
          yes?: true
        )
        |> Igniter.Project.Deps.add_dep(
          {:ehos_contract_auth, "~> 0.1.0-dev",
           github: "EmpoweredHouse/ehos_contract",
           sparse: "packages/ehos_contract_auth",
           branch: "main"},
          yes?: true
        )
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", ["--yes"])

      assert messages_starting(
               igniter.notices,
               "ehos_contract and ehos_contract_auth were moved"
             ) ==
               ["ehos_contract and ehos_contract_auth were moved" <> @moved_to_release]

      igniter = apply_igniter!(igniter)

      assert dep(igniter, :ehos_contract) ==
               {:ehos_contract, "~> 0.23.0",
                github: "EmpoweredHouse/ehos_contract",
                sparse: "packages/ehos_contract",
                ref: @release_ref,
                override: true}

      assert dep(igniter, :ehos_contract_auth) ==
               {:ehos_contract_auth, "~> 0.23.0",
                github: "EmpoweredHouse/ehos_contract",
                sparse: "packages/ehos_contract_auth",
                ref: @release_ref}
    end

    test "says that a package it moved to the release is still locked to the old commit" do
      igniter =
        phx_test_project()
        |> Igniter.Project.Deps.add_dep(
          {:ehos_contract_auth, "~> 0.1.0-dev",
           github: "EmpoweredHouse/ehos_contract",
           sparse: "packages/ehos_contract_auth",
           ref: @earlier_ref},
          yes?: true
        )
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", ["--yes"])

      assert messages_starting(igniter.notices, "ehos_contract_auth was moved") ==
               ["ehos_contract_auth was moved" <> @moved_to_release]

      # Read before the run is applied: applying it clears what it said.
      assert install().notices == [ready_notice(), no_contract_notice(), @license_notice]
    end

    test "says both that it moved one package and kept the other" do
      igniter =
        phx_test_project()
        |> Igniter.Project.Deps.add_dep(
          {:ehos_contract, "~> 0.3.0-dev",
           git: "git@github.com:EmpoweredHouse/ehos_contract.git",
           sparse: "packages/ehos_contract",
           ref: @earlier_ref,
           override: true},
          yes?: true
        )
        |> Igniter.Project.Deps.add_dep(
          {:ehos_contract_auth, "~> 0.1.0-dev",
           github: "EmpoweredHouse/ehos_contract",
           sparse: "packages/ehos_contract_auth",
           ref: "ffffffffffffffffffffffffffffffffffffffff"},
          yes?: true
        )
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", ["--yes"])

      assert messages_starting(igniter.notices, "ehos_contract was moved") ==
               ["ehos_contract was moved" <> @moved_to_release]

      assert igniter.warnings == [auth_left_warning()]
    end

    test "leaves a project on the release as it is, and says nothing of moving it" do
      igniter = installed() |> Igniter.compose_task("ehos_app.install", [])

      assert igniter.issues == []
      assert igniter.notices == [ready_notice(), no_contract_notice()]
      assert igniter.warnings == []
    end

    test "keeps a fork on its own main, and does not take it for ehos_contract" do
      fork =
        {:ehos_contract_auth, "~> 0.1.0-dev",
         github: "EmpoweredHouse/ehos_contract-fork",
         sparse: "packages/ehos_contract_auth",
         branch: "main"}

      igniter =
        phx_test_project()
        |> Igniter.Project.Deps.add_dep(fork, yes?: true)
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", ["--yes"])

      assert dep(igniter, :ehos_contract_auth) == fork
      assert igniter.warnings == [auth_left_warning()]
    end
  end
end
