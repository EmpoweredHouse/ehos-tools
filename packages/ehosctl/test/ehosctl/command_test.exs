defmodule Ehosctl.CommandTest do
  use Ehosctl.Case, async: true

  import ExUnit.CaptureIO

  # eh-os D-87's confirmation: every command belongs to one plane. A new command fails here
  # until it is added with its plane, so the plane is a choice made in review, not a default.
  @planes %{
    init: :local,
    installations: :local,
    link: :local,
    unlink: :local,
    login: :governed,
    logout: :governed,
    whoami: :governed,
    terminals: :governed,
    assistants: :governed,
    "assistant-clients": :governed,
    "ei-recipients": :governed,
    license: :governed,
    "second-factor": :governed,
    roles: :governed,
    apps: :governed,
    credential: :governed,
    call: :governed,
    db: :governed,
    people: :governed,
    mail: :governed,
    services: :governed,
    deploy: :governed,
    promotions: :governed,
    promote: :governed,
    approve: :governed,
    refuse: :governed,
    builds: :governed,
    landscape: :governed,
    graph: :governed,
    env: :governed,
    resources: :governed,
    "role-bindings": :governed,
    trusts: :governed,
    secrets: :governed,
    github: :governed,
    logs: :governed,
    audit: :governed,
    activity: :governed,
    agents: :governed,
    status: :governed,
    domains: :governed,
    verify: :governed,
    doctor: :platform,
    local: :platform,
    server: :platform,
    install: :platform,
    upgrade: :platform,
    versions: :governed,
    changelog: :governed
  }

  # A command mounted under another as a subcommand, by its path, with its own plane: chosen in
  # review as a command's is.
  @mounted_planes %{
    [:resources, :"add-database"] => :platform,
    [:resources, :"mark-gone"] => :platform,
    [:resources, :"remove-database"] => :platform,
    [:resources, :"prepare-sql"] => :local,
    [:local, :up] => :platform,
    [:local, :invite] => :platform,
    [:local, :setup] => :governed,
    [:local, :push] => :platform,
    [:local, :upgrade] => :platform,
    [:local, :status] => :platform,
    [:local, :stop] => :platform,
    [:local, :start] => :platform,
    [:local, :down] => :platform,
    [:server, :admin] => :platform,
    [:server, :admin, :key] => :local,
    [:server, :allow] => :platform,
    [:server, :handover] => :local,
    [:server, :backup] => :platform,
    [:server, :export] => :local,
    [:server, :import] => :local,
    [:server, :"recovery-kit"] => :platform,
    [:server, :"restore-keys"] => :platform
  }

  # Where `ehosctl --help` lists each command. A new command fails here until it is listed with
  # its group, so the place a newcomer finds it is chosen in review.
  @groups %{
    init: :start,
    verify: :start,
    login: :sign_in,
    logout: :sign_in,
    whoami: :sign_in,
    terminals: :sign_in,
    assistants: :sign_in,
    "assistant-clients": :access,
    "ei-recipients": :access,
    license: :installation,
    "second-factor": :installation,
    installations: :sign_in,
    link: :sign_in,
    unlink: :sign_in,
    credential: :sign_in,
    apps: :applications,
    builds: :applications,
    deploy: :applications,
    promotions: :applications,
    promote: :applications,
    approve: :applications,
    refuse: :applications,
    call: :applications,
    logs: :applications,
    secrets: :applications,
    db: :applications,
    domains: :applications,
    mail: :applications,
    services: :applications,
    env: :applications,
    resources: :applications,
    landscape: :applications,
    graph: :applications,
    people: :access,
    agents: :access,
    roles: :access,
    "role-bindings": :access,
    trusts: :access,
    github: :access,
    audit: :access,
    activity: :access,
    status: :installation,
    versions: :installation,
    changelog: :installation,
    doctor: :installation,
    local: :installation,
    server: :installation,
    install: :installation,
    upgrade: :installation
  }

  # The width of a terminal that nobody has widened: each command's line of `ehosctl --help` fits
  # in it, so the list stays one line for each command.
  @columns 80

  # A governed command acts only with what EHOS issued. These tools act with accounts EHOS
  # does not issue, so a governed command that calls one is a way around EHOS (eh-os D-87).
  @platform_tools ~w(kubectl helm tofu ssh docker k3d)

  test "lists every command with its plane" do
    assert Map.new(Ehosctl.CLI.commands(), &{&1.name(), &1.plane()}) == @planes
  end

  test "lists every mounted command with its plane" do
    mounted =
      Ehosctl.CLI.commands() |> Enum.flat_map(&mounted_planes([&1.name()], &1)) |> Map.new()

    assert mounted == @mounted_planes
  end

  # T-29: a mounted command on the platform plane is not given the governed `--installation`, and
  # its help says its own plane.
  test "a mounted command's help names its own plane" do
    help = capture_io(fn -> Ehosctl.CLI.main(~w(help resources add-database)) end)
    assert help =~ "Plane: platform."
    assert help =~ "The installation of the server."
    refute help =~ "The installation to talk to"
  end

  test "every module that implements a command is on the command line" do
    {:ok, modules} = :application.get_key(:ehosctl, :modules)

    implementing =
      Enum.filter(modules, fn module ->
        Ehosctl.Command in List.flatten(
          Keyword.get_values(module.module_info(:attributes), :behaviour)
        )
      end)

    assert Enum.sort(implementing) == Enum.sort(Ehosctl.CLI.every_command())
  end

  test "lists every command with its group" do
    assert Map.new(Ehosctl.CLI.commands(), &{&1.name(), &1.group()}) == @groups
  end

  test "every command's group is one that ehosctl --help lists" do
    groups = Keyword.keys(Ehosctl.Command.groups())
    assert Enum.reject(Ehosctl.CLI.commands(), &(&1.group() in groups)) == []
  end

  test "every command's summary is one sentence" do
    assert Enum.reject(Ehosctl.CLI.commands(), &(&1.summary() =~ ~r/\A[A-Z][^.]*\.\z/)) == []
  end

  test "every line of ehosctl --help fits in a terminal nobody has widened" do
    help = capture_io(fn -> assert Ehosctl.CLI.main(["--help"]) == 0 end)

    assert Enum.reject(String.split(help, "\n"), &(String.length(&1) <= @columns)) == []
  end

  # The planes are eh-os D-87's.
  test "every command's plane is governed, platform or local" do
    assert Enum.reject(Ehosctl.CLI.every_command(), &(&1.plane() in Ehosctl.Command.planes())) ==
             []
  end

  # A sign-in acts as the person, so only the governed plane may reach it (eh-os D-87, T-08):
  # the token store, the credentials it renews, and the protocol that obtains them.
  # The loopback listener a sign-in comes back to holds no credential: `install --github-app`
  # uses it too.
  @sign_in_files ~w(lib/ehosctl/token_store.ex lib/ehosctl/token_store/ lib/ehosctl/credentials.ex
                    lib/ehosctl/sign_in.ex)

  test "no command outside the governed plane reaches the token store" do
    reaching =
      for command <- Ehosctl.CLI.every_command(),
          command.plane() != :governed,
          not lists_only?(command) do
        source = Path.relative_to_cwd(to_string(command.module_info(:compile)[:source]))

        # Every file the command's file refers to, directly or through others; xref's own
        # output, so only the file it starts from can be known.
        reached = capture_io(fn -> Mix.Task.rerun("xref", ["graph", "--source", source]) end)
        assert reached =~ source

        {command, Enum.filter(@sign_in_files, &(reached =~ &1))}
      end

    assert Enum.reject(reaching, &match?({_command, []}, &1)) == []
  end

  # eh-os D-268: a governed command acts through EHOS's API alone, so none reaches the code that
  # makes, starts or pushes to the cluster on this computer: `local setup` and `deploy` call neither
  # `EhosPlatform.K3d` nor a file of ehosctl's that does.
  test "no governed command reaches the module of the cluster" do
    cluster_files =
      for path <- Path.wildcard("lib/**/*.ex"),
          File.read!(path) =~ ~r/EhosPlatform\.K3d\b/,
          do: path

    assert cluster_files != []

    reaching =
      for command <- Ehosctl.CLI.every_command(),
          command.plane() == :governed,
          not lists_only?(command) do
        source = Path.relative_to_cwd(to_string(command.module_info(:compile)[:source]))
        reached = capture_io(fn -> Mix.Task.rerun("xref", ["graph", "--source", source]) end)
        assert reached =~ source

        {command, Enum.filter(cluster_files, &(reached =~ &1))}
      end

    assert Enum.reject(reaching, &match?({_command, []}, &1)) == []
  end

  test "no governed command calls a tool of the platform plane" do
    calling =
      for command <- Ehosctl.CLI.every_command(),
          command.plane() == :governed,
          source <- [command.module_info(:compile)[:source] |> to_string() |> File.read!()],
          tool <- @platform_tools,
          source =~ ~r/["'`]#{tool}\b/,
          do: {command, tool}

    assert calling == []
  end

  # T-60: `Ehosctl.Case.ehosctl/2` holds what a command prints to the shapes, so a command no
  # test runs through it would print outside them unseen. Read from the sources of the tests
  # that call it, where its command line starts: `~w(server admin key …)` or
  # `["server", "admin", …`, in the call or in what the test gives it. A fast first check, for a
  # run of one file: a source that only names a command passes it, and a run of every test
  # checks that each command had a run the shapes judged (`Ehosctl.Shapes.refute_unjudged/1`).
  test "every command has a test that runs it through ehosctl/2" do
    sources =
      "test/**/*_test.exs"
      |> Path.wildcard()
      |> Enum.map(&File.read!/1)
      |> Enum.filter(&(&1 =~ ~r/\behosctl\(/))
      |> Enum.join("\n")

    paths =
      for command <- Ehosctl.CLI.commands(),
          {path, _plane} <- [{[command.name()], nil} | mounted_planes([command.name()], command)],
          do: Enum.map(path, &Atom.to_string/1)

    assert Enum.reject(paths, &(sources =~ command_line(&1))) == []
  end

  defp command_line(path) do
    words = Enum.map_join(path, "\\s+", &Regex.escape/1)
    strings = Enum.map_join(path, "\"\\s*,\\s*\"", &Regex.escape/1)
    ~r/~w[(\[]\s*#{words}[\s)\]]|\[\s*"#{strings}"/
  end

  defp mounted_planes(path, command) do
    Code.ensure_loaded!(command)
    under = if function_exported?(command, :mounted, 0), do: command.mounted(), else: []

    Enum.flat_map(under, fn mounted ->
      at = path ++ [mounted.name()]
      [{at, mounted.plane()} | mounted_planes(at, mounted)]
    end)
  end

  # eh-os D-268: a group that holds commands of two planes, as `ehosctl local` does, is a file that
  # lists them and runs none: its test looks at each command it lists, not at that file.
  defp lists_only?(command) do
    Code.ensure_loaded!(command)

    function_exported?(command, :mounted, 0) and command.mounted() != [] and
      Keyword.get(command.spec(), :subcommands, []) == [] and
      not (function_exported?(command, :runs_bare?, 0) and command.runs_bare?())
  end
end
