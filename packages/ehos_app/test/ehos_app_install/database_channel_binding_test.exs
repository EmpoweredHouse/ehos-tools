defmodule Mix.Tasks.EhosApp.InstallTest.DatabaseChannelBinding do
  # The application's database login is bound to its TLS connection unless EHOS gives another
  # value, and the application requires a Postgrex that binds it.
  use Mix.Tasks.EhosApp.InstallCase, async: true

  alias EhosApp.FakePostgres

  # Postgrex logs each login it refuses; what the server received is what the tests read.
  @moduletag :capture_log

  # What the production configuration fetches beside the channel binding.
  @given %{
    "EHOS_ISSUER" => "https://ehos.example.org",
    "EHOS_AUDIENCE" => "ledger/production",
    "PHX_HOST" => "ledger.example.org",
    "SECRET_KEY_BASE" => "base",
    "DATABASE_URL" => "ecto://ledger:secret@localhost/ledger"
  }

  @refused """
  DATABASE_CHANNEL_BINDING is not require, prefer or disable. \
  Set it to one of these values, or unset it to require channel binding.\
  """

  @password "correct horse battery staple"

  @unread "The installer could not read Postgrex's dependency"

  @unread_warning """
  The installer could not read Postgrex's dependency in mix.exs, so it was left as it is.
  Require `">= 0.23.1"` or later: an earlier Postgrex ignores the channel binding
  that config/runtime.exs sets, and sends the database password to a server that asks for
  it in clear. A git or path dependency needs a source at 0.23.1 or later. A
  requirement that already allows nothing earlier needs no change.
  """

  describe "the Repo's channel binding in production" do
    setup do
      %{runtime: installed() |> content("config/runtime.exs")}
    end

    test "is required when EHOS gives no value, or an empty one", %{runtime: runtime} do
      assert channel_binding(runtime, %{}) == :require
      assert channel_binding(runtime, %{"DATABASE_CHANNEL_BINDING" => ""}) == :require
    end

    for {value, binding} <- [require: :require, prefer: :prefer, disable: :disable] do
      test "is #{inspect(binding)} when EHOS gives #{value}", %{runtime: runtime} do
        env = %{"DATABASE_CHANNEL_BINDING" => unquote(Atom.to_string(value))}

        assert channel_binding(runtime, env) == unquote(binding)
      end
    end

    # The message names the variable and the values it takes, not the value given.
    for value <- ["REQUIRE", "verify-full", " require"] do
      test "stops the start at #{inspect(value)}", %{runtime: runtime} do
        assert_raise RuntimeError, @refused, fn ->
          read_runtime(runtime, Map.put(@given, "DATABASE_CHANNEL_BINDING", unquote(value)))
        end
      end
    end

    test "is configured once, in the production block" do
      runtime = installed() |> install_again() |> content("config/runtime.exs")

      assert lines_with(runtime, "channel_binding:") == [
               "  config :test, Test.Repo, channel_binding: database_channel_binding"
             ]
    end

    test "is added to a runtime.exs an earlier version configured without it" do
      runtime =
        installed()
        |> edit_file("config/runtime.exs", &without_channel_binding/1)
        |> install_again()
        |> content("config/runtime.exs")

      assert channel_binding(runtime, %{}) == :require

      assert lines_with(runtime, ~s|"EHOS_ISSUER"|) == [
               ~s|    issuer: System.fetch_env!("EHOS_ISSUER"),|
             ]
    end
  end

  # The Repo's options as the written configuration gives them, with the server's address and
  # authority, against a server that asks for the password without binding. At `prefer` the
  # server gets it, so a refusal at `require` comes from the value the configuration passes.
  describe "a login with the configuration ehos_app writes" do
    @describetag :tmp_dir

    setup %{tmp_dir: tmp_dir} do
      %{runtime: installed() |> content("config/runtime.exs"), tmp_dir: tmp_dir}
    end

    test "sends no password to a server that asks for it in clear", context do
      server = FakePostgres.start!(:cleartext)

      assert login(server, context, %{}) == [startup(), :terminate]
    end

    test "sends no md5 digest of the password to a server that asks for one", context do
      server = FakePostgres.start!(:md5)

      assert login(server, context, %{}) == [startup(), :terminate]
    end

    test "ends the login with a server that offers SCRAM-SHA-256 without binding", context do
      server = FakePostgres.start!(:scram)

      assert login(server, context, %{}) == [startup(), :terminate]
    end

    test "sends the password in clear at prefer, which EHOS gives only when told to", context do
      server = FakePostgres.start!(:cleartext)

      assert login(server, context, %{"DATABASE_CHANNEL_BINDING" => "prefer"}) ==
               [startup(), {:password, @password}]
    end
  end

  describe "the Postgrex dependency" do
    test "is raised from Phoenix's requirement to the first release that binds the login" do
      assert dep(phx_test_project(), :postgrex) == {:postgrex, ">= 0.0.0"}
      assert dep(installed(), :postgrex) == {:postgrex, ">= 0.23.1"}
    end

    for requirement <- ["~> 0.22", "~> 0.23", "~> 0.23.0", ">= 0.22.0 and < 1.0.0"] do
      test "is raised from #{requirement}, which allows an earlier release" do
        assert postgrex_after(~s|{:postgrex, "#{unquote(requirement)}"}|) ==
                 {:postgrex, ">= 0.23.1"}
      end
    end

    for requirement <- ["~> 0.23.1", ">= 0.23.1", "> 0.23.0", "~> 0.24", ">= 1.0.0 or ~> 0.23.2"] do
      test "keeps #{requirement}, which allows none earlier than 0.23.1" do
        assert postgrex_after(~s|{:postgrex, "#{unquote(requirement)}"}|) ==
                 {:postgrex, unquote(requirement)}
      end
    end

    test "keeps the dependency's options when it raises it" do
      assert postgrex_after(~s|{:postgrex, ">= 0.0.0", override: true}|) ==
               {:postgrex, ">= 0.23.1", override: true}
    end

    test "is added to a project that names none" do
      igniter = phx_test_project() |> Igniter.Project.Deps.remove_dep(:postgrex)

      assert igniter |> install_again() |> dep(:postgrex) == {:postgrex, ">= 0.23.1"}
    end

    for {what, dep} <- [
          {"its requirement is not a string", "{:postgrex, @postgrex}"},
          {"its options are not literals", ~s|{:postgrex, ">= 0.0.0", only: @envs}|}
        ] do
      test "is said, and left as it is, when #{what}" do
        igniter = postgrex_in(unquote(dep))

        assert messages_starting(igniter.warnings, @unread) == [@unread_warning]
        assert Igniter.Project.Deps.get_dep(igniter, :postgrex) == {:ok, unquote(dep)}
      end
    end

    test "keeps a requirement at the floor, whatever its options, and says nothing" do
      igniter = postgrex_in(~s|{:postgrex, ">= 0.23.1", only: @envs}|)

      assert messages_starting(igniter.warnings, @unread) == []

      assert Igniter.Project.Deps.get_dep(igniter, :postgrex) ==
               {:ok, ~s|{:postgrex, ">= 0.23.1", only: @envs}|}
    end

    test "is said when the project's deps are not a list the installer reads" do
      igniter =
        phx_test_project()
        |> edit_file(
          "mix.exs",
          &String.replace(
            &1,
            "defp deps do",
            "defp deps, do: Enum.concat([], listed_deps())\n\n  defp listed_deps do"
          )
        )
        |> install_on()

      assert messages_starting(igniter.warnings, @unread) == [@unread_warning]
    end
  end

  defp channel_binding(runtime, env),
    do: read_runtime(runtime, Map.merge(@given, env))[:test][Test.Repo][:channel_binding]

  # The first login's messages: Postgrex tries again after a second or more, and the test has its
  # answer before that. Postgrex stops inside the test, so that its log is captured.
  defp login(server, %{runtime: runtime, tmp_dir: tmp_dir}, env) do
    ca_file = Path.join(tmp_dir, "ca.pem")
    File.write!(ca_file, server.ca)

    env =
      @given
      |> Map.put("DATABASE_CA_CERT_FILE", ca_file)
      |> Map.merge(env)

    repo = read_runtime(runtime, env)[:test][Test.Repo]

    options =
      Keyword.merge(Keyword.delete(repo, :url),
        hostname: "localhost",
        port: server.port,
        username: "ledger",
        password: @password,
        database: "ledger",
        pool_size: 1
      )

    start_supervised!(Supervisor.child_spec({Postgrex, options}, id: :postgrex))
    assert_receive {FakePostgres, :received, received}, 5_000
    stop_supervised!(:postgrex)
    received
  end

  defp startup,
    do: {:startup, %{"user" => "ledger", "database" => "ledger", "search_path" => "public"}}

  # The runtime configuration as ehos_app 0.49.0 and earlier wrote it.
  defp without_channel_binding(runtime) do
    [before, rest] = String.split(runtime, "  # The database login is bound to", parts: 2)

    [_block, after_block] =
      String.split(rest, "channel_binding: database_channel_binding\n", parts: 2)

    before <> after_block
  end

  defp postgrex_after(dep), do: dep |> postgrex_in() |> apply_igniter!() |> dep(:postgrex)

  defp postgrex_in(dep) do
    phx_test_project()
    |> edit_file("mix.exs", &String.replace(&1, ~s|{:postgrex, ">= 0.0.0"}|, dep))
    |> install_on()
  end
end
