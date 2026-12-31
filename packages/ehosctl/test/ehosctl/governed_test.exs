defmodule Ehosctl.GovernedTest do
  # What `Ehosctl.CLI` does for every governed command, shown on one that exists only here:
  # it takes `--installation`, and runs only with an installation to talk to (T-07).
  # Not async: capture_io(:stderr) captures stderr for every process, so tests that run
  # beside each other would read each other's errors.
  use Ehosctl.Case, async: false

  import ExUnit.CaptureIO

  alias Ehosctl.Config

  @moduletag :tmp_dir

  defmodule Whoami do
    @moduledoc false
    @behaviour Ehosctl.Command

    @impl true
    def name, do: :whoami
    @impl true
    def plane, do: :governed
    @impl true
    def group, do: :access
    @impl true
    def summary, do: "A command of this test."
    @impl true
    def spec, do: [about: "Say which installation.", flags: Ehosctl.Output.json_flag()]
    @impl true
    def call([], _parsed, opts) do
      {name, installation} = Keyword.fetch!(opts, :installation)
      {:ok, %{text: "#{name} at #{installation["url"]}", json: %{installation: name}}}
    end
  end

  defmodule People do
    @moduledoc false
    @behaviour Ehosctl.Command

    @impl true
    def name, do: :people
    @impl true
    def plane, do: :governed
    @impl true
    def group, do: :access
    @impl true
    def summary, do: "A command of this test."
    @impl true
    def spec, do: [about: "People.", subcommands: [list: [name: "list", about: "List them."]]]
    @impl true
    def call([:list], _parsed, opts), do: {:ok, %{text: elem(opts[:installation], 0), json: nil}}
  end

  defmodule Apps do
    @moduledoc false
    @behaviour Ehosctl.Command

    @impl true
    def name, do: :apps
    @impl true
    def plane, do: :governed
    @impl true
    def group, do: :access
    @impl true
    def summary, do: "A command of this test."
    @impl true
    def runs_bare?, do: true
    @impl true
    def spec, do: [about: "Apps.", subcommands: [show: [name: "show", about: "Show one."]]]
    @impl true
    def call(path, _parsed, opts),
      do: {:ok, %{text: "#{inspect(path)} #{elem(opts[:installation], 0)}", json: nil}}
  end

  # Say the CA they were handed to trust (T-14): one governed command handed its installation, and
  # one that chooses it itself, as `verify` and `versions` do.
  defmodule Trust do
    @moduledoc false
    @behaviour Ehosctl.Command

    @impl true
    def name, do: :trust
    @impl true
    def plane, do: :governed
    @impl true
    def group, do: :access
    @impl true
    def summary, do: "A command of this test."
    @impl true
    def spec, do: [about: "Say which CA.", flags: Ehosctl.Output.json_flag()]
    @impl true
    def call([], _parsed, opts), do: {:ok, %{text: inspect(opts[:ca]), json: nil}}
  end

  defmodule Chooser do
    @moduledoc false
    @behaviour Ehosctl.Command

    @impl true
    def name, do: :chooser
    @impl true
    def plane, do: :governed
    @impl true
    def group, do: :access
    @impl true
    def summary, do: "A command of this test."
    @impl true
    def chooses_installation?, do: true
    @impl true
    def spec, do: [about: "Say which CA.", flags: Ehosctl.Output.json_flag()]
    @impl true
    def call([], _parsed, opts), do: {:ok, %{text: inspect(opts[:ca]), json: nil}}
  end

  # Chooses its installation as `verify` does, after another process made staging current.
  defmodule Switched do
    @moduledoc false
    @behaviour Ehosctl.Command

    @impl true
    def name, do: :switched
    @impl true
    def plane, do: :governed
    @impl true
    def group, do: :access
    @impl true
    def summary, do: "A command of this test."
    @impl true
    def chooses_installation?, do: true
    @impl true
    def spec, do: [about: "Say which installation."]
    @impl true
    def call([], parsed, opts) do
      {:ok, config} = Config.read(opts[:config_dir])
      :ok = Config.write(%{config | current: "staging"}, opts[:config_dir])
      {:ok, chosen} = Config.chosen(parsed.options[:installation], opts)
      {:ok, %{text: "#{inspect(chosen && elem(chosen, 0))} #{inspect(opts[:ca])}", json: nil}}
    end
  end

  # Named as `ehosctl login`, which the person gives its installation: the CLI says none for it.
  defmodule Login do
    @moduledoc false
    @behaviour Ehosctl.Command

    @impl true
    def name, do: :login
    @impl true
    def plane, do: :governed
    @impl true
    def group, do: :access
    @impl true
    def summary, do: "A command of this test."
    @impl true
    def chooses_installation?, do: true
    @impl true
    def spec, do: [about: "Sign in."]
    @impl true
    def call([], _parsed, _opts), do: {:ok, %{text: "signed in", json: nil}}
  end

  # Needs an application, as `secrets` does: its `--app` is the directory's when left out.
  defmodule Secrets do
    @moduledoc false
    @behaviour Ehosctl.Command

    @impl true
    def name, do: :secrets
    @impl true
    def plane, do: :governed
    @impl true
    def group, do: :applications
    @impl true
    def summary, do: "A command of this test."
    @impl true
    def takes_project_app?(path), do: path == []
    @impl true
    def spec,
      do: [about: "Say which application.", options: [app: [long: "--app", value_name: "APP"]]]

    @impl true
    def call([], parsed, opts),
      do: {:ok, %{text: "#{parsed.options.app} #{opts[:application]}", json: nil}}
  end

  # Its `--app` is optional, and means something when it is left out, as `roles` does.
  defmodule Roles do
    @moduledoc false
    @behaviour Ehosctl.Command

    @impl true
    def name, do: :roles
    @impl true
    def plane, do: :governed
    @impl true
    def group, do: :access
    @impl true
    def summary, do: "A command of this test."
    @impl true
    def spec,
      do: [about: "Say which application.", options: [app: [long: "--app", value_name: "APP"]]]

    @impl true
    def call([], parsed, _opts), do: {:ok, %{text: inspect(parsed.options.app), json: nil}}
  end

  setup %{tmp_dir: dir} do
    :ok =
      Config.write(
        %Config{
          current: "localhost",
          installations: %{
            "localhost" => %{"url" => "u1"},
            "staging" => %{"url" => "u2", "ca" => "staging pem"}
          }
        },
        dir
      )
  end

  describe "a governed command" do
    test "talks to the current installation", %{tmp_dir: dir} do
      assert governed(["whoami"], dir) == {0, "localhost at u1\n"}
    end

    test "talks to the one --installation names", %{tmp_dir: dir} do
      assert governed(["whoami", "--installation", "staging"], dir) == {0, "staging at u2\n"}
    end

    test "a governed subcommand takes --installation, and its command does not", %{tmp_dir: dir} do
      assert governed(["people", "list", "--installation", "staging"], dir, [People]) ==
               {0, "staging\n"}

      assert governed(["people", "--help"], dir, [People]) ==
               {0,
                """
                ehosctl #{Ehosctl.version()}
                People.

                USAGE:
                    ehosctl people

                SUBCOMMANDS:

                    list        List them.

                Plane: governed. This command acts as you, through EHOS. EHOS decides and records each request.

                """}
    end

    # ehos-tools#901: `ehosctl env --installation x list` was refused.
    test "takes --installation before the subcommand's name too", %{tmp_dir: dir} do
      for argv <- [
            ["people", "--installation", "staging", "list"],
            ["people", "--installation=staging", "list"],
            ["--installation", "staging", "people", "list"]
          ] do
        assert governed(argv, dir, [People]) == {0, "staging\n"}
      end

      assert {0, help} =
               governed(["people", "--installation", "staging", "list", "--help"], dir, [People])

      assert help =~ "ehosctl people list [--installation NAME]"
    end

    test "leaves --installation given twice where it is, so the line is refused", %{tmp_dir: dir} do
      stderr =
        capture_io(:stderr, fn ->
          argv = ["people", "--installation", "localhost", "list", "--installation", "staging"]
          assert {2, ""} = governed(argv, dir, [People])
        end)

      assert stderr =~ "unrecognized arguments"
    end

    test "a command that runs bare takes --installation itself, as its subcommands do",
         %{tmp_dir: dir} do
      assert governed(["apps"], dir, [Apps]) == {0, "[] localhost\n"}
      assert governed(["apps", "--installation", "staging"], dir, [Apps]) == {0, "[] staging\n"}

      assert governed(["apps", "show", "--installation", "staging"], dir, [Apps]) ==
               {0, "[:show] staging\n"}
    end

    test "trusts the CA kept for the installation it talks to, and no other's", %{tmp_dir: dir} do
      for command <- [Trust, Chooser] do
        argv = [to_string(command.name())]
        staging = ~s({"staging", "staging pem"}\n)

        assert governed(argv ++ ["--installation", "staging"], dir, [command]) == {0, staging}
        assert governed(argv, dir, [command]) == {0, "nil\n"}
      end
    end

    test "says --installation in its help", %{tmp_dir: dir} do
      assert governed(["whoami", "--help"], dir) ==
               {0,
                """
                ehosctl #{Ehosctl.version()}
                Say which installation.

                USAGE:
                    ehosctl whoami [--json] [--installation NAME]

                FLAGS:

                    --json        Print one JSON document instead of words.

                OPTIONS:

                    --installation        The installation to talk to, instead of
                                          EHOSCTL_INSTALLATION, the link of this project or the
                                          current installation.

                Plane: governed. This command acts as you, through EHOS. EHOS decides and records each request.

                """}
    end

    test "says on stderr which installation it acts on and why, when a person reads stderr",
         %{tmp_dir: dir} do
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)

      stderr =
        capture_io(:stderr, fn ->
          assert governed(["whoami", "--installation", "staging"], dir) == {0, "staging at u2\n"}
        end)

      assert stderr == "Installation: staging (u2), from --installation\n\n"

      stderr = capture_io(:stderr, fn -> assert {0, _stdout} = governed(["whoami"], dir) end)

      assert stderr == "Installation: localhost (u1), the current installation\n\n"

      stderr =
        capture_io(:stderr, fn ->
          assert governed(["whoami", "--json"], dir) ==
                   {0, ~s({"installation":"localhost"}\n)}
        end)

      assert stderr == ""

      stub(Ehosctl.SystemEnvMock, :all, fn -> %{"EHOSCTL_INSTALLATION" => "staging"} end)
      stderr = capture_io(:stderr, fn -> assert {0, _stdout} = governed(["whoami"], dir) end)

      assert stderr == "Installation: staging (u2), from EHOSCTL_INSTALLATION\n\n"
    end

    test "that chooses its installation says it on stderr too, as verify does", %{tmp_dir: dir} do
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)

      stderr =
        capture_io(:stderr, fn ->
          assert {0, _stdout} = governed(["chooser", "--installation", "staging"], dir, [Chooser])
        end)

      assert stderr == "Installation: staging (u2), from --installation\n\n"

      stderr =
        capture_io(:stderr, fn -> assert {0, _stdout} = governed(["chooser"], dir, [Chooser]) end)

      assert stderr == "Installation: localhost (u1), the current installation\n\n"

      stderr =
        capture_io(:stderr, fn ->
          assert {0, _stdout} = governed(["chooser", "--json"], dir, [Chooser])
        end)

      assert stderr == ""

      stderr =
        capture_io(:stderr, fn ->
          assert governed(["login"], dir, [Login]) == {0, "signed in\n"}
        end)

      assert stderr == ""

      # None chosen: the command runs without one, and says none.
      stderr =
        capture_io(:stderr, fn ->
          assert {0, _stdout} = governed(["chooser"], Path.join(dir, "none"), [Chooser])
        end)

      assert stderr == ""
    end

    test "that chooses its installation acts on the one it said, also if another became current",
         %{tmp_dir: dir} do
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)

      stderr =
        capture_io(:stderr, fn ->
          assert governed(["switched"], dir, [Switched]) == {0, ~s("localhost" nil\n)}
        end)

      assert stderr == "Installation: localhost (u1), the current installation\n\n"

      # With none current when the CLI read, the command acts on none, as no line named one.
      {:ok, config} = Config.read(dir)
      :ok = Config.write(%{config | current: nil}, dir)

      stderr =
        capture_io(:stderr, fn ->
          assert governed(["switched"], dir, [Switched]) == {0, "nil nil\n"}
        end)

      assert stderr == ""
    end

    test "says nothing of its installation when stderr is not a terminal", %{tmp_dir: dir} do
      assert capture_io(:stderr, fn -> assert {0, _stdout} = governed(["whoami"], dir) end) == ""
    end

    test "says nothing of its installation in CI, at a terminal too", %{tmp_dir: dir} do
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)
      stub(Ehosctl.SystemEnvMock, :all, fn -> %{"CI" => "true"} end)

      assert capture_io(:stderr, fn -> assert {0, _stdout} = governed(["whoami"], dir) end) == ""
    end

    test "names an address EHOSCTL_URL gives by the address, not by the variable",
         %{tmp_dir: dir} do
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)
      stub(Ehosctl.SystemEnvMock, :all, fn -> %{"EHOSCTL_URL" => "https://ehos.ci.example"} end)

      stderr =
        capture_io(:stderr, fn ->
          assert {0, _stdout} = governed(["whoami"], Path.join(dir, "none"))
        end)

      assert stderr == "Installation: https://ehos.ci.example, from EHOSCTL_URL\n\n"
    end

    test "a --json after -- is an argument, so the error is in words", %{tmp_dir: dir} do
      stderr =
        capture_io(:stderr, fn -> assert governed(["whoami", "--", "--json"], dir) == {2, ""} end)

      assert stderr == """
             ehosctl: unrecognized arguments: "--json"

             See `ehosctl help whoami`.
             """
    end

    test "does not run without an installation, and exits as not signed in", %{tmp_dir: dir} do
      stderr =
        capture_io(:stderr, fn ->
          assert governed(["whoami", "--installation", "nope"], dir) == {4, ""}
        end)

      assert stderr ==
               ~s(ehosctl: No installation is named "nope".\nWhat to do:\n  See the names, or sign in to a new installation with its address:\n  ehosctl installations list\n  ehosctl login URL\n)

      stderr =
        capture_io(:stderr, fn ->
          assert governed(["whoami", "--json"], Path.join(dir, "none")) == {4, ""}
        end)

      assert JSON.decode!(stderr) == %{
               "error" => %{
                 "kind" => "not_signed_in",
                 "message" =>
                   "No installation is current. Sign in to an installation with its address: " <>
                     "`ehosctl login URL`.",
                 "what_to_do" => ["ehosctl login URL"]
               }
             }
    end
  end

  describe "a governed command in a repository" do
    setup %{tmp_dir: dir} do
      {:ok, config} = Config.read(dir)
      {:ok, config} = Config.link(config, "github.com/acme/shop", "staging")
      :ok = Config.write(config, dir)
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)
      :ok
    end

    test "talks to the installation the repository is linked to, and says so", %{tmp_dir: dir} do
      here("github.com/acme/shop", "shop")

      stderr =
        capture_io(:stderr, fn -> assert governed(["whoami"], dir) == {0, "staging at u2\n"} end)

      assert stderr ==
               "Installation: staging (u2), from this project, for the application shop\n\n"
    end

    test "takes a name given for the command over the link", %{tmp_dir: dir} do
      here("github.com/acme/shop", nil)

      stderr =
        capture_io(:stderr, fn ->
          assert governed(["whoami", "--installation", "localhost"], dir) ==
                   {0, "localhost at u1\n"}
        end)

      assert stderr == "Installation: localhost (u1), from --installation\n\n"

      stub(Ehosctl.SystemEnvMock, :all, fn -> %{"EHOSCTL_INSTALLATION" => "localhost"} end)

      stderr =
        capture_io(:stderr, fn -> assert {0, "localhost at u1\n"} = governed(["whoami"], dir) end)

      assert stderr == "Installation: localhost (u1), from EHOSCTL_INSTALLATION\n\n"
    end

    test "in a repository with no link, talks to the current installation and says how to link",
         %{tmp_dir: dir} do
      here("github.com/acme/notes", nil)

      stderr =
        capture_io(:stderr, fn -> assert governed(["whoami"], dir) == {0, "localhost at u1\n"} end)

      assert stderr ==
               "Installation: localhost (u1), the current installation\nThis project has no link " <>
                 "to an installation; `ehosctl link` makes one.\n\n"
    end

    test "that chooses its installation takes the link too", %{tmp_dir: dir} do
      here("github.com/acme/shop", nil)

      stderr =
        capture_io(:stderr, fn ->
          assert governed(["chooser"], dir, [Chooser]) == {0, ~s({"staging", "staging pem"}\n)}
        end)

      assert stderr == "Installation: staging (u2), from this project\n\n"
    end

    test "takes the directory's application for a required --app left out", %{tmp_dir: dir} do
      here("github.com/acme/shop", "shop")

      capture_io(:stderr, fn ->
        assert governed(["secrets"], dir, [Secrets]) == {0, "shop shop\n"}
        assert governed(["secrets", "--app", "ledger"], dir, [Secrets]) == {0, "ledger ledger\n"}
        assert governed(["roles"], dir, [Roles]) == {0, "nil\n"}
      end)
    end

    test "names on its line the application the command acts on, not the directory's",
         %{tmp_dir: dir} do
      here("github.com/acme/shop", "shop")

      stderr =
        capture_io(:stderr, fn ->
          assert governed(["secrets", "--app", "ledger"], dir, [Secrets]) ==
                   {0, "ledger ledger\n"}
        end)

      assert stderr ==
               "Installation: staging (u2), from this project, for the application ledger\n\n"
    end

    test "refuses a required --app left out where no application is known", %{tmp_dir: dir} do
      here("github.com/acme/shop", nil)
      # Not at a terminal, so the error has no colour.
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> false end)

      stderr =
        capture_io(:stderr, fn -> assert governed(["secrets"], dir, [Secrets]) == {2, ""} end)

      assert stderr ==
               "ehosctl: Name the application with --app. ehosctl knows the application of a " <>
                 "directory only after `ehosctl verify` ran there.\nWhat to do:\n  Give the " <>
                 "application, or check it in its directory:\n  ehosctl verify\n"
    end
  end

  defp here(project, application),
    do: stub(Ehosctl.HereMock, :here, fn -> %{project: project, application: application} end)

  defp governed(argv, dir, commands \\ [Whoami]) do
    capture_io(fn ->
      send(self(), {:code, Ehosctl.CLI.main(argv, commands: commands, config_dir: dir)})
    end)
    |> then(fn stdout -> {receive(do: ({:code, code} -> code)), stdout} end)
  end
end
