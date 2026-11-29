defmodule Mix.Tasks.EhosApp.InstallTest.SupervisionTree do
  use Mix.Tasks.EhosApp.InstallCase, async: true

  describe "the supervision tree" do
    # Oban's installer puts it where `phx.new`'s list has it, before PubSub, which is followed
    # by the endpoint: the layout that once left every EHOS child behind the endpoint.
    test "starts the engine, the key store and the health endpoints in order, before the endpoint" do
      igniter =
        phx_test_project()
        |> Igniter.Project.Application.add_new_child(
          {Oban, {:code, quote(do: Application.fetch_env!(:test, Oban))}},
          after: [Test.Repo]
        )
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", [])
        |> apply_igniter!()

      assert children_of(igniter) == """
             TestWeb.Telemetry,
             Test.Repo,
             {DNSCluster, query: Application.get_env(:test, :dns_cluster_query) || :ignore},
             {Oban, Application.fetch_env!(:test, Oban)},
             {Phoenix.PubSub, name: Test.PubSub},
             Test.InMemoryBus,
             EhosContract,
             {EhosContract.Auth, Application.get_env(:test, EhosContract.Auth, [])},
             TestWeb.Health,
             {Test.SignIn, Application.get_env(:test, EhosContract.Auth.SignIn, [])},
             # Start a worker by calling: Test.Worker.start_link(arg)
             # {Test.Worker, arg},
             # Start to serve requests, typically the last entry
             {EhosContract.Auth.Development, [url: "http://localhost:4000"]},
             TestWeb.Endpoint
             """
    end

    test "starts the bus in memory before the engine in a project an earlier version made" do
      igniter =
        installed()
        |> edit_file(
          "lib/test/application.ex",
          &String.replace(&1, "Test.InMemoryBus,\n", "")
        )
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", [])
        |> apply_igniter!()

      children = String.split(children_of(igniter), "\n")

      assert Enum.find_index(children, &(&1 == "Test.InMemoryBus,")) + 1 ==
               Enum.find_index(children, &(&1 == "EhosContract,"))
    end

    test "starts the bus before the engine where the developer put the engine first" do
      igniter =
        installed()
        |> edit_file("lib/test/application.ex", fn content ->
          content
          |> String.replace("Test.InMemoryBus,\n", "")
          |> String.replace("      EhosContract,\n", "")
          |> String.replace("      Test.Repo,\n", "      Test.Repo,\n      EhosContract,\n")
        end)
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", [])
        |> apply_igniter!()

      children = String.split(children_of(igniter), "\n")

      assert Enum.find_index(children, &(&1 == "Test.InMemoryBus,")) + 1 ==
               Enum.find_index(children, &(&1 == "EhosContract,"))
    end

    test "moves the endpoint last as it is written, comments and options included" do
      igniter =
        phx_test_project()
        |> edit_file(
          "lib/test/application.ex",
          &String.replace(&1, "TestWeb.Endpoint\n", "{TestWeb.Endpoint, []},\n      Test.Last\n")
        )
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", [])
        |> apply_igniter!()

      assert children_of(igniter) == """
             TestWeb.Telemetry,
             Test.Repo,
             {DNSCluster, query: Application.get_env(:test, :dns_cluster_query) || :ignore},
             Test.InMemoryBus,
             EhosContract,
             {Phoenix.PubSub, name: Test.PubSub},
             {EhosContract.Auth, Application.get_env(:test, EhosContract.Auth, [])},
             TestWeb.Health,
             {Test.SignIn, Application.get_env(:test, EhosContract.Auth.SignIn, [])},
             {EhosContract.Auth.Development, [url: "http://localhost:4000"]},
             # Start a worker by calling: Test.Worker.start_link(arg)
             # {Test.Worker, arg},
             # Start to serve requests, typically the last entry
             Test.Last,
             {TestWeb.Endpoint, []}
             """
    end

    test "appends no endpoint where the children have none" do
      igniter =
        phx_test_project()
        |> edit_file(
          "lib/test/application.ex",
          &String.replace(&1, "TestWeb.Endpoint\n", "Test.Last\n")
        )
        |> apply_igniter!()
        |> Igniter.compose_task("ehos_app.install", [])
        |> apply_igniter!()

      assert children_of(igniter) == """
             TestWeb.Telemetry,
             Test.Repo,
             {DNSCluster, query: Application.get_env(:test, :dns_cluster_query) || :ignore},
             Test.InMemoryBus,
             EhosContract,
             {Phoenix.PubSub, name: Test.PubSub},
             {EhosContract.Auth, Application.get_env(:test, EhosContract.Auth, [])},
             TestWeb.Health,
             {Test.SignIn, Application.get_env(:test, EhosContract.Auth.SignIn, [])},
             # Start a worker by calling: Test.Worker.start_link(arg)
             # {Test.Worker, arg},
             # Start to serve requests, typically the last entry
             Test.Last,
             {EhosContract.Auth.Development, [url: "http://localhost:4000"]}
             """
    end
  end

  # The application's children, one a line, as written, without their indentation.
  defp children_of(igniter) do
    igniter
    |> content("lib/test/application.ex")
    |> children()
    |> String.split("\n", trim: true)
    |> Enum.map_join(&(String.trim(&1) <> "\n"))
  end
end
