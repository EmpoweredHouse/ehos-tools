defmodule Mix.Tasks.EhosApp.InstallTest.DevelopmentDatabase do
  use Mix.Tasks.EhosApp.InstallCase, async: true

  # The port both configurations give the repo in a new project.
  @port_line ~S'  port: String.to_integer(System.get_env("PGPORT", "5435"))'

  describe "development database" do
    test "gives a new project PostgreSQL from compose.yaml, on the port PGPORT names" do
      igniter = installed()

      compose = content(igniter, "compose.yaml")
      assert lines_with(compose, "image:") == ["    image: postgres:18-alpine"]
      assert lines_with(compose, "5432\"") == [~S'      - "127.0.0.1:${PGPORT:-5435}:5432"']

      assert lines_with(content(igniter, "config/dev.exs"), "port: String") == [@port_line]
      # The test project's `config/test.exs` configures no repo, as phx.new's does: here the port
      # is the repo's whole configuration.
      assert lines_with(content(igniter, "config/test.exs"), "PGPORT") ==
               ["config :test, Test.Repo, " <> String.trim_leading(@port_line)]

      assert setup_alias(igniter) == [
               "deps.get",
               "cmd docker compose up --detach --wait",
               "ecto.setup",
               "assets.setup",
               "assets.build"
             ]
    end

    test "says in the guides that mix setup starts PostgreSQL in Docker" do
      igniter = installed()

      assert lines_with(content(igniter, "DEVELOPMENT.md"), "PostgreSQL") == [
               "`mix setup` fetches the dependencies, starts PostgreSQL, creates and migrates the database `test_dev`,",
               "- **PostgreSQL runs in Docker**, from `compose.yaml`, on port 5435 or the one `PGPORT` names. Start",
               "  own PostgreSQL, export its `PGPORT`, and run the steps of `setup` in `mix.exs` after Docker's."
             ]

      assert lines_with(content(igniter, "README.md"), "PostgreSQL") == [
               "You need [mise](https://mise.jdx.dev), Docker, which runs PostgreSQL from `compose.yaml`, and"
             ]

      assert install().notices |> messages_starting("EHOS: the project is ready.") ==
               [ready_notice()]
    end

    test "leaves a project made before with its own database, and says so" do
      igniter =
        phx_test_project()
        |> Igniter.create_new_file("ehos.yaml", "schema: ehos.yaml/v2\n")
        |> install_again()

      refute Igniter.exists?(igniter, "compose.yaml")
      assert lines_with(content(igniter, "config/dev.exs"), "PGPORT") == []
      assert lines_with(content(igniter, "config/test.exs"), "PGPORT") == []
      assert setup_alias(igniter) == phx_test_project() |> setup_alias()

      assert lines_with(content(igniter, "DEVELOPMENT.md"), "PostgreSQL") == [
               "- **PostgreSQL** runs where `config/dev.exs` and `config/test.exs` say: start it before `mix setup`."
             ]

      assert lines_with(content(igniter, "README.md"), "PostgreSQL") == [
               "You need [mise](https://mise.jdx.dev), PostgreSQL 16 or later where `config/dev.exs` says, and"
             ]
    end

    test "says to start a database where the project's setup does not start one" do
      notices =
        phx_test_project()
        |> Igniter.create_new_file("ehos.yaml", "schema: ehos.yaml/v2\n")
        |> install_on()
        |> Map.fetch!(:notices)

      assert messages_starting(notices, "EHOS: the project is ready.") ==
               [ready_notice(:own_database)]
    end

    test "names no database setup starts once the developer comments its step out" do
      igniter =
        installed()
        |> edit_file(
          "mix.exs",
          &String.replace(
            &1,
            ~s("cmd docker compose up --detach --wait",),
            ~s(# "cmd docker compose up --detach --wait",)
          )
        )
        |> install_again()

      assert lines_with(content(igniter, "DEVELOPMENT.md"), "PostgreSQL") == [
               "- **PostgreSQL** runs where `config/dev.exs` and `config/test.exs` say: start it before `mix setup`."
             ]

      assert lines_with(content(igniter, "README.md"), "PostgreSQL") == [
               "You need [mise](https://mise.jdx.dev), PostgreSQL 16 or later where `config/dev.exs` says, and"
             ]
    end

    test "leaves a new project with a Compose file of its own to it" do
      mine = "services: {}\n"

      igniter =
        phx_test_project()
        |> Igniter.create_new_file("docker-compose.yml", mine)
        |> install_again()

      assert content(igniter, "docker-compose.yml") == mine
      refute Igniter.exists?(igniter, "compose.yaml")
      assert lines_with(content(igniter, "config/dev.exs"), "PGPORT") == []
      assert setup_alias(igniter) == phx_test_project() |> setup_alias()
    end
  end

  # `mix test --partitions` gives each part of the suite a database of its own by
  # MIX_TEST_PARTITION. Read at compile time, as phx.new has it, a change of that variable has Mix
  # compile the whole application again.
  describe "test database" do
    @tag :tmp_dir
    test "is named by MIX_TEST_PARTITION as the tests start, in a new project", %{tmp_dir: dir} do
      igniter = phx_test_project() |> with_phoenix_repo() |> install_again()

      assert lines_with(content(igniter, "config/test.exs"), "database:") == []

      # What phx.new says there of the variable says now where the name is.
      assert lines_with(content(igniter, "config/test.exs"), "MIX_TEST_PARTITION") ==
               [
                 "# Its name is in config/runtime.exs, by the MIX_TEST_PARTITION environment variable:"
               ]

      assert test_repo(igniter, dir, nil) == {nil, "test_test"}
      assert test_repo(igniter, dir, "3") == {nil, "test_test3"}

      # The rest of the repo's configuration is as phx.new wrote it.
      assert lines_with(content(igniter, "config/test.exs"), "hostname") ==
               [~s|  hostname: "localhost",|]

      igniter |> Igniter.compose_task("ehos_app.install", []) |> assert_unchanged()
    end

    test "stays in config/test.exs in a project made before" do
      igniter =
        phx_test_project()
        |> with_phoenix_repo()
        |> Igniter.create_new_file("ehos.yaml", "schema: ehos.yaml/v2\n")
        |> install_again()

      assert lines_with(content(igniter, "config/test.exs"), "MIX_TEST_PARTITION\")") ==
               [~S|  database: "test_test#{System.get_env("MIX_TEST_PARTITION")}",|]

      assert lines_with(content(igniter, "config/runtime.exs"), "MIX_TEST_PARTITION") == []
    end

    test "stays where a new project names it another way, or says another thing of it" do
      for {phoenix, own} <- [
            {"test_test\#{", "mine\#{"},
            {"# to provide built-in test partitioning in CI environment.",
             "# to split the suite."}
          ] do
        igniter =
          phx_test_project()
          |> with_phoenix_repo()
          |> edit_file("config/test.exs", &String.replace(&1, phoenix, own))

        before = lines_with(content(igniter, "config/test.exs"), "MIX_TEST_PARTITION")
        igniter = install_again(igniter)

        assert length(before) == 2
        assert lines_with(content(igniter, "config/test.exs"), "MIX_TEST_PARTITION") == before
        assert lines_with(content(igniter, "config/runtime.exs"), "MIX_TEST_PARTITION") == []
      end
    end
  end

  # The test database's name as the project is compiled, and as its tests start with
  # MIX_TEST_PARTITION set to `partition`.
  defp test_repo(igniter, dir, partition) do
    started =
      igniter
      |> content("config/runtime.exs")
      |> read_runtime(if(partition, do: %{"MIX_TEST_PARTITION" => partition}, else: %{}), :test)

    {read_config(igniter, :test, dir)[:test][Test.Repo][:database],
     started[:test][Test.Repo][:database]}
  end

  # The test project's `config/test.exs` configures no repo; this is what phx.new writes there.
  defp with_phoenix_repo(igniter) do
    edit_file(
      igniter,
      "config/test.exs",
      &String.replace(
        &1,
        "import Config\n",
        ~S"""
        import Config

        # Configure your database
        #
        # The MIX_TEST_PARTITION environment variable can be used
        # to provide built-in test partitioning in CI environment.
        # Run `mix help test` for more information.
        config :test, Test.Repo,
          username: "postgres",
          password: "postgres",
          hostname: "localhost",
          database: "test_test#{System.get_env("MIX_TEST_PARTITION")}",
          pool: Ecto.Adapters.SQL.Sandbox,
          pool_size: System.schedulers_online() * 2
        """,
        global: false
      )
    )
  end

  # The steps of the project's `setup` alias, as Mix reads them.
  defp setup_alias(igniter) do
    [_, rest] = igniter |> content("mix.exs") |> String.split("      setup: ", parts: 2)
    [steps | _] = String.split(rest, "],", parts: 2)
    {steps, []} = Code.eval_string(steps <> "]")
    steps
  end
end
