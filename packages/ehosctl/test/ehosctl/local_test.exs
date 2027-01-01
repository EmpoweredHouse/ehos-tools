defmodule Ehosctl.LocalTest do
  # `ehosctl local` (eh-os D-268). No test runs Docker, k3d, kubectl or Helm: the cluster's code,
  # the ports' check and the install are fakes that say what they were asked, mise and Docker are
  # mocks that answer as they do, and GitHub is a fake. The real ones run in CI's end-to-end job.
  # Not async: it captures stderr.
  use Ehosctl.Case, async: false

  alias Ehosctl.CommandRunnerMock
  alias Ehosctl.Config
  alias Ehosctl.FakeGitHub
  alias Ehosctl.FakeHTTP
  alias Ehosctl.RunnerMock
  alias Ehosctl.TerminalMock
  alias EhosPlatform.K3d.Definition

  doctest Ehosctl.Local
  doctest Ehosctl.Local.Docker
  doctest Ehosctl.Local.Invite
  doctest Ehosctl.Local.Release
  doctest Ehosctl.Local.Push

  @moduletag :tmp_dir

  @image "ghcr.io/empoweredhouse/ehos@sha256:" <> String.duplicate("b", 64)
  @chart "oci://ghcr.io/empoweredhouse/charts/ehos@sha256:" <> String.duplicate("c", 64)
  @running %{"version" => "0.51.0", "image" => @image, "chart" => @chart}
  @link "https://ehos.localhost/invitations/a-secret"
  # Said before an install, once the Lease is held, since nothing is said after Ctrl-C (T-70).
  @again "==> If you stop this with Ctrl-C, run the same command again to finish it\n"
  @digest "sha256:" <> String.duplicate("e", 64)
  @now ~U[2026-12-30 10:00:00Z]

  # In place of `EhosPlatform.K3d`: says what it was asked, and answers as the test puts it.
  defmodule K3d do
    @moduledoc false

    def presence(_cluster, _opts), do: Process.get({__MODULE__, :presence}, :absent)

    def create(cluster, opts) do
      send(self(), {:create, cluster, Keyword.keys(opts)})
      File.mkdir_p!(Path.dirname(cluster.kubeconfig))
      File.write!(cluster.kubeconfig, "{}")
      File.write!(cluster.config_file, "{}")
      Process.put({__MODULE__, :presence}, :present)
      {:ok, :created}
    end

    def start(cluster, _opts) do
      send(self(), {:start, cluster.name})
      Process.get({__MODULE__, :start}, {:ok, :current})
    end

    def stop(cluster, _opts) do
      send(self(), {:stop, cluster.name})
      {:ok, :stopped}
    end

    def delete(cluster, _opts) do
      send(self(), {:delete, cluster.name})
      {:ok, :deleted}
    end

    def definition(_cluster, _opts),
      do: {:ok, Process.get({__MODULE__, :definition}, Definition.number())}

    def kubernetes(_cluster, _opts),
      do: {:ok, Process.get({__MODULE__, :kubernetes}, ["v1.37.1+k3s1"])}

    def push(cluster, name, source, opts) do
      send(self(), {:push, cluster.name, name, source, opts[:tag]})

      Process.get(
        {__MODULE__, :push},
        {:ok,
         %{
           digest: "sha256:" <> String.duplicate("d", 64),
           reference:
             "k3d-ehos-local-registry.localhost:5111/#{name}@sha256:" <> String.duplicate("d", 64)
         }}
      )
    end
  end

  # In place of `EhosPlatform.K3d.Ports`.
  defmodule Ports do
    @moduledoc false

    def taken(_cluster, _opts), do: Process.get({__MODULE__, :taken}, [])
  end

  # In place of `EhosPlatform.K3d.Subnet`.
  defmodule Subnet do
    @moduledoc false

    def taken(_cluster, _opts), do: Process.get({__MODULE__, :taken}, [])
  end

  # In place of `EhosPlatform.Install`: answers what runs as the test puts it, and on an install
  # says what it was asked and writes what the real one leaves beside the installation. Each call
  # that would run `helm history`, given no `:history`, says `{:history_read, call}`; each read of
  # what runs gives a history of its own, `history(n)` for the nth, and each call says the history
  # it was given, as `{:given_history, call, history}`.
  defmodule Install do
    @moduledoc false

    def installed(opts) do
      history_read(:installed, opts)
      send(self(), {:installed, opts[:name]})

      {:ok,
       %{
         running: Process.get({__MODULE__, :running}, :none),
         warnings: [],
         unchecked: Process.get({__MODULE__, :unchecked}, [])
       }}
    end

    # A list in `:runs` is what each read in turn finds running, as another command changes it.
    def what_runs(opts) do
      history_read(:what_runs, opts)

      running =
        case Process.get({__MODULE__, :runs}, []) do
          [now | later] ->
            Process.put({__MODULE__, :runs}, later)
            now

          [] ->
            Process.get({__MODULE__, :running}, :none)
        end

      reads = Process.get({__MODULE__, :reads}, 0) + 1
      Process.put({__MODULE__, :reads}, reads)

      {:ok,
       %{
         running: running,
         digest: nil,
         last: Process.get({__MODULE__, :last}),
         history: history(reads)
       }}
    end

    def history(n),
      do: [%{revision: n, status: "deployed", description: "read #{n}", updated: nil}]

    def stopped_release(opts) do
      history_read(:stopped_release, opts)
      send(self(), :stopped_release)
      {:ok, Process.get({__MODULE__, :stopped})}
    end

    def server(opts) do
      history_read(:server, opts)
      send(self(), {:server, opts |> Ehosctl.Case.without_held() |> Keyword.delete(:history)})
      dir = Path.join(opts[:home], opts[:name])
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "install.json"), ~s({"host":"ehos.localhost"}))
      File.write!(Path.join(dir, "ca.crt"), Process.get({__MODULE__, :ca}))

      Process.put(
        {__MODULE__, :running},
        Map.take(opts[:installed], ["version", "image", "chart"])
      )

      # As EHOS's install reports to a server: its next command and its secrets, which local
      # leaves out.
      {:ok,
       %EhosPlatform.Report{
         outcome: "EHOS is running at https://ehos.localhost.",
         next: ["ehosctl local invite EMAIL"],
         secrets: [
           %EhosPlatform.Secret{kind: :openbao_key, place: "ehos-system/ehos-openbao-seal"}
         ]
       }}
    end

    defp history_read(call, opts) do
      send(self(), {:given_history, call, opts[:history]})
      unless Keyword.has_key?(opts, :history), do: send(self(), {:history_read, call})
    end

    def invite(opts) do
      send(self(), {:invite, Keyword.take(opts, [:email, :name, :server_command])})

      {:ok,
       %{
         invited: "Invited #{opts[:email]}. The link signs them in once, within 15 minutes.",
         link: "https://ehos.localhost/invitations/a-secret",
         administrator: "#{opts[:email]} is the administrator of the platform.",
         interrupted: nil
       }}
    end
  end

  setup %{tmp_dir: dir} do
    dir = Path.expand(dir)
    github = FakeGitHub.start()
    %{cert: der} = :public_key.pkix_test_root_cert(~c"EHOS CA", [])
    ca = :public_key.pem_encode([{:Certificate, der, :not_encrypted}])
    # As EHOS's install writes it, from cert-manager's Secret.
    Process.put({Install, :ca}, go_pem(ca))

    FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
      release("0.51.0", %{"oldest_kubernetes" => "1.37"}),
      release("0.50.0")
    ])

    stub_env(%{"GHCR_TOKEN" => "ghp_a_token_that_must_stay_here", "USER" => "ada"})
    stub_now(@now)
    stub(Ehosctl.ClockMock, :monotonic, fn -> 0 end)
    # A wait that never ends fails a test at once, rather than when ExUnit's timeout ends it.
    stub(Ehosctl.ClockMock, :sleep, fn _wait ->
      flunk("ehosctl waited with a clock that stands")
    end)

    stub(Ehosctl.OSMock, :find_executable, fn
      "mise" -> "/mise"
      _other -> nil
    end)

    stub(Ehosctl.OSMock, :type, fn -> {:unix, :darwin} end)
    stub_home(dir)
    stub_mise(dir)
    stub_docker(%{})

    opts = [
      k3d: K3d,
      ports: Ports,
      subnet: Subnet,
      install: Install,
      runner: CommandRunnerMock,
      home: Path.join(dir, ".ehos"),
      config_dir: Path.join(dir, "config")
    ]

    # EHOS answers at its address, unless a test says otherwise.
    ehos = FakeHTTP.open(origin: "https://ehos.localhost")

    FakeHTTP.stub(ehos, "GET", "/.well-known/openid-configuration", fn conn ->
      Plug.Conn.send_resp(conn, 200, "{}")
    end)

    %{opts: opts, dir: dir, ca: ca, github: github, ehos: ehos}
  end

  describe "up" do
    test "makes the cluster, installs the newest release as local's, keeps local, and asks nothing with --yes",
         %{opts: opts, ca: ca} do
      {code, stdout, stderr} = ehosctl(~w(local up --yes), opts)
      assert code == 0

      # The three tools, each by its backend, after the yes.
      assert Process.get(:mise_installed) == [
               "aqua:k3d-io/k3d@5.9.0",
               "aqua:helm/helm@4.3.0",
               "aqua:kubernetes/kubernetes/kubectl@1.37.1"
             ]

      kubeconfig = Path.join([opts[:home], "local", "kubeconfig"])

      assert_received {:create, %{name: "ehos-local", kubeconfig: ^kubeconfig},
                       [:runner, :progress]}

      assert_received {:installed, "local"}
      assert_received {:server, server}

      assert Keyword.drop(server, [:progress, :runner]) == [
               name: "local",
               home: opts[:home],
               server_command: "ehosctl local",
               release_option: "--version",
               name_option: "--installation",
               name_in_commands: false,
               source: %EhosPlatform.Source{chart: {:oci, @chart}, modules: nil},
               digest: "sha256:" <> String.duplicate("b", 64),
               installed: @running,
               localhost: true,
               local_registry: "k3d-ehos-local-registry.localhost:5111/",
               license_server_url: ""
             ]

      # No pull credential: GHCR_TOKEN is set, and the install is given none of it.
      refute inspect(server) =~ "ghp_"

      {:ok, config} = Config.read(opts[:config_dir])

      assert config.installations == %{
               "local" => %{"url" => "https://ehos.localhost", "ca" => ca}
             }

      assert config.current == nil

      # With --yes, no link, and the command a person runs in a terminal of their own.
      refute stdout =~ @link
      refute_received {:invite, _invite}
      assert stdout =~ "✓ EHOS is running at https://ehos.localhost."
      assert stdout =~ "Next:\n  ehosctl local invite EMAIL"
      assert length(String.split(stdout, "Next:")) == 2
      refute stdout =~ "OpenBao"
      assert stdout =~ "With --yes, ehosctl prints no link."
      assert stdout =~ "it waits for `ehosctl local start`"
      assert stdout =~ "An ephemeral environment ends at its time"
      assert stderr =~ "! This adds to this computer:"
      assert stderr =~ @again
    end

    test "lists all it adds, and changes nothing before the yes", %{opts: opts} do
      expect(TerminalMock, :gets, fn "Add them and start EHOS? [y/N] " -> "n\n" end)

      {code, stdout, stderr} = ehosctl(~w(local up), opts)
      assert {code, stdout} == {0, "· ehosctl changed nothing.\n"}

      for added <- [
            "The tools k3d 5.9.0, helm 4.3.0, kubectl 1.37.1, installed with mise.",
            "The images of k3s #{Definition.k3s()}, and of k3d's load balancer, tools and registry",
            "The k3d cluster ehos-local in Docker: the containers k3d-ehos-local-server-0, " <>
              "k3d-ehos-local-serverlb and k3d-ehos-local-registry.localhost, the network " <>
              "k3d-ehos-local (10.249.0.0/24) and a volume of images.",
            "EHOS 0.51.0 at https://ehos.localhost, with its databases.",
            "Ports 443 and 5111, and one that k3d chooses for the Kubernetes API, on 127.0.0.1 alone.",
            "Its files in #{opts[:home]}/local",
            "The installation local in #{opts[:config_dir]}/config.json. It never becomes the " <>
              "current installation."
          ] do
        assert String.replace(stderr, ~r/\n\s+/, " ") =~ added
      end

      assert Process.get(:mise_installed, []) == []
      refute_received {:create, _cluster, _opts}
      refute_received {:server, _server}
      refute File.exists?(opts[:config_dir])
      refute File.exists?(Path.join(opts[:home], "local"))
    end

    test "prints the link at a terminal, after the yes", %{opts: opts} do
      stub(TerminalMock, :output_terminal?, fn -> true end)
      expect(TerminalMock, :gets, fn _question -> "y\n" end)

      {0, stdout, stderr} = ehosctl(~w(local up --email ada@example.com), opts)
      stdout = plain(stdout)

      assert_received {:invite,
                       [email: "ada@example.com", name: "local", server_command: "ehosctl local"]}

      assert stdout =~ "✓ Invited ada@example.com."
      assert stdout =~ "    " <> @link
      assert stdout =~ "ada@example.com is the administrator of the platform."
      assert stderr =~ "Whoever opens it first signs in as that person"
    end

    test "prints no link with --yes, even at a terminal, nor where its output is no terminal",
         %{opts: opts} do
      stub(TerminalMock, :output_terminal?, fn -> true end)
      {0, stdout, _stderr} = ehosctl(~w(local up --yes --email ada@example.com), opts)
      stdout = plain(stdout)
      refute stdout =~ @link
      assert stdout =~ "Next:\n  ehosctl local invite ada@example.com"
      refute_received {:invite, _invite}

      Process.delete({K3d, :presence})
      stub(TerminalMock, :output_terminal?, fn -> false end)
      expect(TerminalMock, :gets, fn _question -> "yes\n" end)
      {0, stdout, _stderr} = ehosctl(~w(local up --email ada@example.com), opts)
      refute stdout =~ @link
      assert stdout =~ "ehosctl prints the link only in a terminal."
      refute_received {:invite, _invite}

      Process.delete({K3d, :presence})
      stub(TerminalMock, :output_terminal?, fn -> true end)
      expect(TerminalMock, :gets, fn _question -> "yes\n" end)
      {0, stdout, _stderr} = ehosctl(~w(local up), opts)
      assert plain(stdout) =~ "Without --email, ehosctl prints no link."
      refute_received {:invite, _invite}
    end

    test "refuses a release without the oldest Kubernetes, and names the oldest that has it",
         %{opts: opts} do
      assert {2, "", stderr} = ehosctl(~w(local up --yes --version 0.50.0), opts)
      assert stderr =~ "EHOS 0.50.0 does not name the oldest Kubernetes it runs on"
      assert stderr =~ "ehosctl local up --version 0.51.0"
      refute_received {:create, _cluster, _opts}
      assert Process.get(:mise_installed, []) == []
    end

    test "names the oldest release from 0.51.0 on, with no release.json of the others read",
         %{opts: opts, github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.53.0", %{"oldest_kubernetes" => "1.37"}),
        {"v0.52.0", %{"assets" => %{"release.json" => "not JSON"}}},
        release("0.51.0", %{"oldest_kubernetes" => "1.37"}),
        release("0.50.0")
      ])

      assert {2, "", stderr} = ehosctl(~w(local up --yes --version 0.50.0), opts)
      assert stderr =~ "ehosctl local up --version 0.51.0"
    end

    test "refuses where no release names the oldest Kubernetes yet", %{opts: opts, github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release("0.50.0")])

      assert {2, "", stderr} = ehosctl(~w(local up --yes), opts)
      assert stderr =~ "No release of EHOS names it yet."
      refute_received {:create, _cluster, _opts}
    end

    test "refuses a release that needs a newer Kubernetes than this ehosctl makes", %{
      opts: opts,
      github: github
    } do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.52.0", %{"oldest_kubernetes" => "1.99"})
      ])

      assert {2, "", stderr} = ehosctl(~w(local up --yes), opts)

      assert stderr =~
               "EHOS 0.52.0 needs Kubernetes 1.99 or later, and this ehosctl makes a cluster"

      assert stderr =~ "Update ehosctl"
      refute_received {:create, _cluster, _opts}
    end

    test "refuses a Docker on another computer, by DOCKER_HOST or by its context", %{opts: opts} do
      stub_env(%{"DOCKER_HOST" => "tcp://build:s3cret@192.0.2.10:2376"})
      assert {2, "", stderr} = ehosctl(~w(local up --yes), opts)
      assert stderr =~ "`ehosctl local` runs EHOS only on the Docker of this computer."
      assert stderr =~ "DOCKER_HOST names the Docker at tcp://192.0.2.10."
      refute stderr =~ "s3cret"

      stub_env(%{})
      stub_docker(%{context: "ssh://build@192.0.2.10"})
      assert {2, "", stderr} = ehosctl(~w(local up --yes), opts)
      assert stderr =~ "the Docker context names the Docker at ssh://192.0.2.10."
      refute_received {:create, _cluster, _opts}
    end

    test "refuses a Docker Engine older than 28 on Linux, and not elsewhere", %{opts: opts} do
      stub_docker(%{version: "27.5.1"})
      stub(Ehosctl.OSMock, :type, fn -> {:unix, :linux} end)

      assert {2, "", stderr} = ehosctl(~w(local up --yes), opts)
      assert stderr =~ "`ehosctl local` needs Docker Engine 28 or later, and this one is 27.5.1."
      refute_received {:create, _cluster, _opts}

      stub(Ehosctl.OSMock, :type, fn -> {:unix, :darwin} end)
      assert {0, _stdout, _stderr} = ehosctl(~w(local up --yes), opts)
    end

    test "refuses a name local that another address or a server has", %{opts: opts} do
      {:ok, config} = Config.read(opts[:config_dir])

      :ok =
        Config.write(Config.put(config, "local", "https://localhost:4000"), opts[:config_dir])

      assert {2, "", stderr} = ehosctl(~w(local up --yes), opts)

      assert plain(stderr) ==
               "ehosctl: The name local is taken.\n" <>
                 "  ehosctl knows the installation local at https://localhost:4000, and " <>
                 "`ehosctl local up` gives that name to the EHOS on this computer. ehosctl " <>
                 "changed nothing.\n" <>
                 "What to do:\n" <>
                 "  End its sign-in and forget it, then run the command again. To keep it, sign " <>
                 "in to it again under another name first, with `ehosctl login " <>
                 "https://localhost:4000 --installation NAME`.\n" <>
                 "  ehosctl logout --installation local\n" <>
                 "  ehosctl installations remove local\n"

      :ok = Config.write(%Config{}, opts[:config_dir])
      server = Path.join(opts[:home], "local")
      File.mkdir_p!(server)
      File.write!(Path.join(server, "server.tfvars.json"), "{}")
      File.write!(Path.join(server, "installation.json"), ~s({"provider": "oci"}))

      assert {2, "", stderr} = ehosctl(~w(local up --yes), opts)
      assert stderr =~ "holds a server of `ehosctl server` under the name local"
      assert plain(stderr) =~ "set EHOS_STATE_PASSPHRASE to it for the server's commands."
      refute_received {:create, _cluster, _opts}
    end

    test "names the developer's cluster that holds a port, and the command that stops it", %{
      opts: opts
    } do
      Process.put({Ports, :taken}, [{443, {:cluster, "ehos"}}])

      assert {1, "", stderr} = ehosctl(~w(local up --yes), opts)
      assert stderr =~ "`ehosctl local` needs ports 443 and 5111. ehosctl changed nothing."
      assert stderr =~ "Port 443 is held by the developer's cluster ehos."
      assert stderr =~ "mix ehos.cluster stop"
      refute_received {:create, _cluster, _opts}
    end

    test "refuses while another Docker network holds a part of the subnet, before it writes anything",
         %{opts: opts} do
      Process.put({Subnet, :taken}, [
        {"k3d-old", "10.249.0.0/24"},
        {"vpn$(id)", "10.0.0.0/8"},
        {"-x", "10.249.0.0/25"}
      ])

      assert {1, "", stderr} = ehosctl(~w(local up --yes), opts)

      assert plain(stderr) =~
               "`ehosctl local` needs the subnet 10.249.0.0/24 for its Docker network, and " <>
                 "another network holds a part of it: k3d-old (10.249.0.0/24), vpn$(id) " <>
                 "(10.0.0.0/8), -x (10.249.0.0/25). ehosctl changed nothing."

      assert plain(stderr) =~ "only if you no longer need what runs on it: that can delete data."
      # Docker allows the shell's syntax in a name: the command quotes it, and leaves out one
      # that no command can hold, such as an option's dash, alone.
      assert stderr =~ "docker network inspect k3d-old\n"
      assert stderr =~ "docker network inspect 'vpn$(id)'\n"
      refute stderr =~ "inspect '-x'"
      refute_received {:create, _cluster, _opts}
      assert Process.get(:mise_installed) == nil
      refute File.exists?(Path.join([opts[:home], "local", "k3d.yaml"]))
    end

    test "warns where Docker has less memory, CPUs or disk than EHOS needs, and goes on", %{
      opts: opts
    } do
      stub_docker(%{memory: 2 * 1_073_741_824, cpus: 1, free_kib: 1_048_576})

      {0, _stdout, stderr} = ehosctl(~w(local up --yes), opts)
      assert stderr =~ "Docker has 2048 MiB of memory, and EHOS needs 4952 MiB of memory."
      assert stderr =~ "Docker has 1 CPUs, and EHOS needs 2 CPUs."
      assert stderr =~ "Docker has 1 GiB of free disk, and EHOS needs 20 GiB of free disk."
    end

    test "refuses without mise, and says how to install it", %{opts: opts} do
      stub(Ehosctl.OSMock, :find_executable, fn _program -> nil end)

      assert {1, "", stderr} = ehosctl(~w(local up --yes), opts)
      assert stderr =~ "ehosctl cannot find mise. ehosctl changed nothing."
      assert stderr =~ "https://mise.jdx.dev/installing-mise.html"
    end

    # T-58: no command installs the chart without the installation's Lease.
    test "installs nothing while another run holds the Lease", %{opts: opts} do
      stub(Ehosctl.ClusterLeaseMock, :read, fn _platform ->
        {:ok, %{holder: "abc other@desk", renewed: @now, duration: 120, version: "3"}}
      end)

      assert {3, _stdout, stderr} = ehosctl(~w(local up --yes), opts)
      assert stderr =~ "Another ehosctl command runs on local"
      refute_received {:server, _server}
    end

    test "on a cluster that exists, starts it and keeps the release that runs", %{
      opts: opts,
      ca: ca
    } do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      ca_kept(opts, ca)
      Process.put({Install, :running}, @running)
      # The cluster has its network already: the subnet is checked only before one is made.
      Process.put({Subnet, :taken}, [{"k3d-old", "10.249.0.0/24"}])

      {0, stdout, stderr} = ehosctl(~w(local up --version 0.50.0), opts)
      assert_received {:start, "ehos-local"}
      refute_received {:server, _server}
      assert stdout =~ "✓ EHOS 0.51.0 runs at https://ehos.localhost."
      assert stderr =~ "EHOS 0.51.0 runs on this computer, and `ehosctl local up` keeps it."
    end

    # eh-os D-268: as `start` does, and without saying that it keeps the release that runs.
    test "on a cluster whose last upgrade stopped, ends it with that upgrade's release", %{
      opts: opts,
      ca: ca
    } do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      ca_kept(opts, ca)
      Process.put({Install, :running}, @running)
      newer = %{@running | "version" => "0.52.0"}
      Process.put({Install, :last}, %{revision: 5, status: "pending-upgrade", description: ""})

      Process.put(
        {Install, :stopped},
        %{revision: 5, status: "pending-upgrade", running: newer, digest: @digest}
      )

      {0, _stdout, stderr} = ehosctl(~w(local up --version 0.51.0 --yes), opts)
      assert_received {:server, server}
      assert server[:installed] == newer
      refute stderr =~ "keeps it"

      assert stderr =~
               "! An earlier change to EHOS on this computer stopped before it ended, and " <>
                 "`ehosctl local up` ends it, with EHOS 0.52.0."

      assert stderr =~ "It does not install 0.51.0."

      {0, _stdout, stderr} = ehosctl(~w(local up --version 0.52.0 --yes), opts)
      assert_received {:server, again}
      assert again[:installed] == newer
      refute stderr =~ "!"
    end

    # ehos-tools#2005: once before the Lease, and once under it, to see another command's change.
    test "after an upgrade that stopped, reads Helm's history once before the Lease and once under it",
         %{opts: opts, ca: ca} do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      ca_kept(opts, ca)
      Process.put({Install, :running}, @running)
      Process.put({Install, :last}, %{revision: 5, status: "pending-upgrade", description: ""})
      first = Install.history(1)

      Process.put(
        {Install, :stopped},
        %{revision: 5, status: "pending-upgrade", running: @running, digest: @digest}
      )

      {0, _stdout, _stderr} = ehosctl(~w(local up --yes), opts)
      assert_received {:server, _server}
      assert history_reads() == [:what_runs, :what_runs]

      assert given_history() == [
               stopped_release: first,
               installed: first,
               server: Install.history(2)
             ]
    end

    test "on a cluster whose node moved, installs the release that ran again", %{opts: opts} do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      Process.put({K3d, :start}, {:ok, {:moved, ["10.249.0.4/32"]}})
      Process.put({Install, :running}, @running)

      {0, stdout, _stderr} = ehosctl(~w(local up --yes), opts)
      assert_received {:server, server}
      assert server[:installed] == @running
      assert server[:localhost] == true
      assert stdout =~ "EHOS is running at https://ehos.localhost."
    end

    test "on a cluster where no release was deployed, installs the one asked for", %{opts: opts} do
      installed_tools()
      Process.put({K3d, :presence}, :present)

      {0, _stdout, _stderr} = ehosctl(~w(local up --yes), opts)
      assert_received {:start, "ehos-local"}
      assert_received {:server, server}
      assert server[:installed]["version"] == "0.51.0"
    end

    test "says it started the cluster when the install is declined after the start", %{
      opts: opts
    } do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      Process.put({Install, :unchecked}, [3])
      expect(TerminalMock, :gets, fn "Install EHOS all the same? [y/N] " -> "n\n" end)

      assert {0, stdout, _stderr} = ehosctl(~w(local up), opts)
      assert_received {:start, "ehos-local"}
      refute_received {:server, _server}
      assert stdout == "· The cluster ehos-local runs, and ehosctl installed nothing on it.\n"
    end

    test "on a cluster older than the release needs, changes nothing and says to make it again",
         %{opts: opts} do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      Process.put({K3d, :kubernetes}, ["v1.36.4+k3s1"])

      assert {2, _stdout, stderr} = ehosctl(~w(local up --yes), opts)
      assert stderr =~ "The cluster ehos-local runs Kubernetes 1.36."
      assert stderr =~ "ehosctl local down"
      refute_received {:server, _server}
    end
  end

  describe "start" do
    test "after it installs again for a node that moved, says EHOS runs only once it answers", %{
      opts: opts,
      ehos: ehos
    } do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      Process.put({K3d, :start}, {:ok, {:moved, ["10.249.0.4/32"]}})
      Process.put({Install, :running}, @running)
      FakeHTTP.down(ehos)
      {:ok, now} = Agent.start_link(fn -> 0 end)
      stub(Ehosctl.ClockMock, :monotonic, fn -> Agent.get_and_update(now, &{&1, &1 + 7_000}) end)
      stub(Ehosctl.ClockMock, :sleep, fn 2_000 -> :ok end)

      assert {1, "", stderr} = ehosctl(~w(local start), opts)
      assert_received {:server, _server}

      assert stderr =~
               "The cluster ehos-local started, but EHOS did not answer at " <>
                 "https://ehos.localhost within 2 minutes."
    end

    test "refuses to say EHOS runs when the CA up kept is gone", %{opts: opts} do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      Process.put({Install, :running}, @running)

      assert {1, "", stderr} = ehosctl(~w(local start), opts)
      assert stderr =~ "ca.crt is not there, so ehosctl cannot check EHOS's address."
      assert stderr =~ "ehosctl local down\n  ehosctl local up\n"

      # A file that is there and holds no certificate costs no data.
      File.mkdir_p!(Path.join(opts[:home], "local"))
      File.write!(Path.join([opts[:home], "local", "ca.crt"]), "not a certificate")
      assert {1, "", stderr} = ehosctl(~w(local start), opts)
      assert stderr =~ "ehosctl cannot read the CA of EHOS in "
      refute stderr =~ "ehosctl local down"
      refute stderr =~ "EHOSCTL_CA_FILE"
    end

    test "starts the cluster, and installs the release that ran again when its node moved", %{
      opts: opts,
      ca: ca
    } do
      installed_tools()

      config =
        %Config{} |> Config.put("local", "https://ehos.localhost") |> Config.put_ca("local", ca)

      config = put_in(config.installations["local"]["data_ca"], "the data CA")
      :ok = Config.write(config, opts[:config_dir])
      Process.put({K3d, :presence}, :present)
      Process.put({K3d, :start}, {:ok, {:moved, ["10.249.0.4/32"]}})
      Process.put({Install, :running}, @running)

      {0, stdout, stderr} = ehosctl(~w(local start), opts)
      assert_received {:start, "ehos-local"}
      assert_received {:server, server}
      assert server[:installed] == @running
      assert server[:digest] == "sha256:" <> String.duplicate("b", 64)
      assert server[:license_server_url] == ""
      assert stdout =~ "EHOS is running at https://ehos.localhost."
      assert stderr =~ "The node is at 10.249.0.4/32 now"

      # The cluster kept its CA, so the CAs kept beside it stay.
      {:ok, config} = Config.read(opts[:config_dir])
      assert config.installations["local"]["data_ca"] == "the data CA"
    end

    test "only starts a cluster whose node kept its address", %{opts: opts, ca: ca} do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      ca_kept(opts, ca)
      Process.put({Install, :running}, @running)

      assert ehosctl(~w(local start), opts) ==
               {0, "✓ EHOS 0.51.0 runs at https://ehos.localhost.\n",
                "==> Waiting until EHOS is ready\n"}

      refute_received {:server, _server}
    end

    test "keeps local with its CA again where EHOS runs, as after an up killed before it kept it",
         %{opts: opts, ca: ca} do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      ca_kept(opts, ca)
      Process.put({Install, :running}, @running)

      :ok =
        Config.write(Config.put(%Config{}, "local", "https://ehos.localhost"), opts[:config_dir])

      assert {0, _stdout, _stderr} = ehosctl(~w(local up --yes), opts)
      refute_received {:server, _server}

      {:ok, config} = Config.read(opts[:config_dir])

      assert config.installations == %{
               "local" => %{"url" => "https://ehos.localhost", "ca" => ca}
             }
    end

    test "keeps a name local that another address has, and says so", %{opts: opts, ca: ca} do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      ca_kept(opts, ca)
      Process.put({Install, :running}, @running)

      config =
        %Config{}
        |> Config.put("local", "https://localhost:4000")
        |> Config.put_ca("local", "theirs")

      :ok = Config.write(config, opts[:config_dir])

      assert {0, _stdout, stderr} = ehosctl(~w(local start), opts)

      assert plain(stderr) =~
               "ehosctl could not keep the installation local in its configuration.\n" <>
                 "  ehosctl knows the installation local at https://localhost:4000, and keeps it."

      assert Config.read(opts[:config_dir]) == {:ok, config}
    end

    test "names the developer's cluster and the command that stops it, when it holds a port",
         %{opts: opts} do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      Process.put({Ports, :taken}, [{443, {:cluster, "ehos"}}, {5111, {:cluster, "ehos-local"}}])

      assert {1, "", stderr} = ehosctl(~w(local start), opts)
      assert stderr =~ "Port 443 is held by the developer's cluster ehos."
      assert stderr =~ "`mix ehos.cluster stop`"
      refute stderr =~ "Port 5111"
      refute_received {:start, _name}
    end

    test "refuses, and starts nothing, where another container holds the node's address", %{
      opts: opts
    } do
      installed_tools()
      Process.put({K3d, :presence}, :present)

      stub_docker(%{
        network: "k3d-ehos-local-serverlb 10.249.0.4/24\npostgres-stand-in 10.249.0.3/24\n"
      })

      assert {1, "", stderr} = ehosctl(~w(local start), opts)

      assert stderr =~
               "The container postgres-stand-in holds 10.249.0.3, the address of the node of " <>
                 "ehos-local, so the cluster cannot start. ehosctl changed nothing."

      assert stderr =~ "docker network disconnect k3d-ehos-local postgres-stand-in"
      refute_received {:start, _name}
    end

    test "leaves the cluster's own load balancer on the node's address to the start", %{
      opts: opts,
      ca: ca
    } do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      ca_kept(opts, ca)
      Process.put({Install, :running}, @running)

      stub_docker(%{
        network:
          "k3d-ehos-local-registry.localhost 10.249.0.2/24\nk3d-ehos-local-serverlb 10.249.0.3/24\n"
      })

      assert {0, _stdout, _stderr} = ehosctl(~w(local start), opts)
      assert_received {:start, "ehos-local"}
    end

    test "says EHOS runs only once it answers at its address, with the CA up kept", %{
      opts: opts,
      ca: ca
    } do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      Process.put({Install, :running}, @running)
      ca_kept(opts, ca)

      {:ok, answers} = Agent.start_link(fn -> [503, 503, 200] end)
      # As ehosctl keeps it: the install writes it as Go encodes a PEM.
      {:ok, pem} =
        Ehosctl.TLS.ca_file_pem(%{
          "EHOSCTL_CA_FILE" => Path.join([opts[:home], "local", "ca.crt"])
        })

      # With the CA up kept, as the CA of the installation local.
      expect(Ehosctl.HTTPMock, :request, 3, fn :get,
                                               "https://ehos.localhost/.well-known/openid-configuration",
                                               nil,
                                               :none,
                                               request_opts ->
        assert request_opts[:ca] == {"local", pem}
        status = Agent.get_and_update(answers, fn [status | rest] -> {status, rest} end)
        {:ok, %{status: status, headers: %{}, body: %{}}}
      end)

      expect(Ehosctl.ClockMock, :sleep, 2, fn 2_000 -> :ok end)

      assert {0, "✓ EHOS 0.51.0 runs at https://ehos.localhost.\n", _stderr} =
               ehosctl(~w(local start), opts)

      assert Agent.get(answers, & &1) == []
    end

    test "says EHOS did not answer at its address when it never does", %{
      opts: opts,
      ca: ca,
      ehos: ehos
    } do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      Process.put({Install, :running}, @running)
      ca_kept(opts, ca)
      FakeHTTP.down(ehos)

      # Each request takes up to 5 seconds besides the wait: the bound is on the time, not the tries.
      {:ok, now} = Agent.start_link(fn -> 0 end)
      stub(Ehosctl.ClockMock, :monotonic, fn -> Agent.get_and_update(now, &{&1, &1 + 7_000}) end)
      stub(Ehosctl.ClockMock, :sleep, fn 2_000 -> :ok end)

      assert {1, "", stderr} = ehosctl(~w(local start), opts)

      assert stderr =~
               "The cluster ehos-local started, but EHOS did not answer at " <>
                 "https://ehos.localhost within 2 minutes."

      assert Agent.get(now, & &1) <= 140_000
    end

    test "says at once what the TLS handshake with EHOS's address said, with no second try", %{
      opts: opts,
      ca: ca
    } do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      Process.put({Install, :running}, @running)
      ca_kept(opts, ca)

      expect(Ehosctl.HTTPMock, :request, fn :get, _url, nil, :none, _opts ->
        {:error, :failed, "The certificate of https://ehos.localhost is not trusted."}
      end)

      expect(Ehosctl.ClockMock, :sleep, 0, fn _wait -> :ok end)

      assert {1, "", stderr} = ehosctl(~w(local start), opts)
      assert stderr =~ "The certificate of https://ehos.localhost is not trusted."
    end

    test "says EHOS is not ready when its Deployments are not available in time, and waits for EHOS's alone",
         %{opts: opts} do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      Process.put({Install, :running}, @running)

      stub_docker(%{
        ready: {"error: timed out waiting for the condition on deployments/ehos-gateway\n", 1}
      })

      assert {1, "", stderr} = ehosctl(~w(local start), opts)
      assert stderr =~ "The cluster ehos-local started, but EHOS did not become ready."
      assert stderr =~ "timed out waiting for the condition on deployments/ehos-gateway"

      assert_received {:wait,
                       [
                         "wait",
                         "--for=condition=Available",
                         "deployment",
                         "--all",
                         "--namespace",
                         "ehos-ingress",
                         "--timeout=5m"
                       ]}

      refute_received {:wait, _args}
      assert stderr =~ "ehosctl local status"
    end

    test "warns about a cluster made with an older definition, and goes on", %{
      opts: opts,
      ca: ca
    } do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      ca_kept(opts, ca)
      Process.put({K3d, :definition}, 0)
      Process.put({Install, :running}, @running)

      {0, _stdout, stderr} = ehosctl(~w(local start), opts)
      assert stderr =~ "The cluster ehos-local was made by an earlier ehosctl, and lacks"
      assert stderr =~ "`ehosctl local down`, then `ehosctl local up`"
    end

    # eh-os D-268: an upgrade killed during Helm leaves its revision pending, and its EHOS may
    # have migrated the database: start ends that change with its release, never the older one.
    test "after an upgrade that stopped, installs the release of Helm's last revision", %{
      opts: opts,
      ca: ca
    } do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      ca_kept(opts, ca)
      Process.put({Install, :running}, @running)
      newer = %{@running | "version" => "0.52.0"}

      for status <- ["pending-upgrade", "failed"] do
        Process.put({Install, :last}, %{revision: 5, status: status, description: status})

        Process.put(
          {Install, :stopped},
          %{revision: 5, status: status, running: newer, digest: @digest}
        )

        {0, stdout, stderr} = ehosctl(~w(local start --yes), opts)
        assert_received :stopped_release
        assert_received {:server, server}
        assert server[:installed] == newer
        assert server[:digest] == @digest
        assert stderr =~ "revision 5 of Helm, is #{status}. Installing EHOS 0.52.0, its release"
        assert stderr =~ @again
        assert stdout =~ "EHOS is running at https://ehos.localhost."
      end
    end

    # ehos-tools#2005: once before the Lease, and once under it, to see another command's change.
    test "after an upgrade that stopped, reads Helm's history once before the Lease and once under it",
         %{opts: opts, ca: ca} do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      ca_kept(opts, ca)
      Process.put({Install, :running}, @running)
      newer = %{@running | "version" => "0.52.0"}
      Process.put({Install, :last}, %{revision: 5, status: "pending-upgrade", description: ""})

      Process.put(
        {Install, :stopped},
        %{revision: 5, status: "pending-upgrade", running: newer, digest: @digest}
      )

      first = Install.history(1)
      {0, _stdout, _stderr} = ehosctl(~w(local start --yes), opts)
      assert_received {:server, _server}
      assert history_reads() == [:what_runs, :what_runs]

      assert given_history() == [
               stopped_release: first,
               installed: first,
               server: Install.history(2)
             ]
    end

    test "after its node moved, reads Helm's history once before the Lease and once under it", %{
      opts: opts,
      ca: ca
    } do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      ca_kept(opts, ca)
      Process.put({K3d, :start}, {:ok, {:moved, ["10.249.0.4/32"]}})
      Process.put({Install, :running}, @running)

      {0, _stdout, _stderr} = ehosctl(~w(local start), opts)
      assert_received {:server, _server}
      assert history_reads() == [:what_runs, :server]
      assert given_history() == [installed: Install.history(1), server: nil]
    end

    test "after a rollback to an older release that stopped, installs the deployed release", %{
      opts: opts,
      ca: ca
    } do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      ca_kept(opts, ca)
      deployed = %{@running | "version" => "0.52.0"}
      Process.put({Install, :running}, deployed)
      Process.put({Install, :last}, %{revision: 5, status: "pending-rollback", description: ""})

      Process.put(
        {Install, :stopped},
        %{revision: 5, status: "pending-rollback", running: @running, digest: @digest}
      )

      {0, _stdout, stderr} = ehosctl(~w(local start --yes), opts)
      assert_received {:server, server}
      assert server[:installed] == deployed

      assert stderr =~
               "revision 5 of Helm, is pending-rollback. Its release, EHOS 0.51.0, is older " <>
                 "than 0.52.0, which may have changed the database. Installing EHOS 0.52.0 again"

      {0, _stdout, stderr} = ehosctl(~w(local up --yes --version 0.52.0), opts)
      refute stderr =~ "It does not install"
      assert_received {:server, server}
      assert server[:installed]["version"] == "0.52.0"
    end

    test "after an upgrade that stopped, refuses its release where another moved past it", %{
      opts: opts,
      ca: ca
    } do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      ca_kept(opts, ca)
      Process.put({Install, :runs}, [@running, %{@running | "version" => "0.53.0"}])
      Process.put({Install, :last}, %{revision: 5, status: "pending-upgrade", description: ""})
      newer = %{@running | "version" => "0.52.0"}

      Process.put(
        {Install, :stopped},
        %{revision: 5, status: "pending-upgrade", running: newer, digest: @digest}
      )

      assert {2, _stdout, stderr} = ehosctl(~w(local start --yes), opts)

      assert stderr =~
               "Another command moved the EHOS on this computer to 0.53.0 since this one " <>
                 "read it, and 0.52.0 is an earlier release."

      refute_received {:server, _server}
      refute stderr =~ @again
    end

    test "after an upgrade that stopped, refuses a release it cannot read once it holds the Lease",
         %{
           opts: opts,
           ca: ca
         } do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      ca_kept(opts, ca)

      Process.put({Install, :runs}, [
        @running,
        :unknown,
        @running,
        %{@running | "version" => "next"}
      ])

      Process.put({Install, :last}, %{revision: 5, status: "pending-upgrade", description: ""})

      Process.put(
        {Install, :stopped},
        %{
          revision: 5,
          status: "pending-upgrade",
          running: %{@running | "version" => "0.52.0"},
          digest: @digest
        }
      )

      # A release that is no version, then one whose version does not parse.
      for _read <- 1..2 do
        assert {1, _stdout, stderr} = ehosctl(~w(local start --yes), opts)
        assert stderr =~ "no release of it that ehosctl can read runs now."
        refute_received {:server, _server}
      end
    end

    test "after a change that stopped and records no release, installs nothing", %{
      opts: opts,
      ca: ca
    } do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      ca_kept(opts, ca)
      Process.put({Install, :running}, @running)
      Process.put({Install, :last}, %{revision: 5, status: "pending-upgrade", description: ""})

      Process.put(
        {Install, :stopped},
        %{revision: 5, status: "pending-upgrade", running: :unknown, digest: nil}
      )

      assert {1, "", stderr} = ehosctl(~w(local start --yes), opts)
      assert stderr =~ "revision 5 of Helm, is pending-upgrade, and it records no release."
      refute_received {:server, _server}
    end

    test "reads no stopped release where the last revision runs", %{opts: opts, ca: ca} do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      ca_kept(opts, ca)
      Process.put({Install, :running}, @running)

      {0, _stdout, _stderr} = ehosctl(~w(local start), opts)
      refute_received :stopped_release
      refute_received {:server, _server}
    end

    test "says to run up where there is no cluster", %{opts: opts} do
      assert {1, "", stderr} = ehosctl(~w(local start), opts)
      assert stderr =~ "There is no EHOS on this computer."
      assert stderr =~ "ehosctl local up"
    end
  end

  describe "upgrade" do
    setup %{github: github} do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      Process.put({Install, :running}, @running)

      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.52.0", %{"oldest_kubernetes" => "1.37"}),
        release("0.51.0", %{"oldest_kubernetes" => "1.37"}),
        release("0.50.0")
      ])

      :ok
    end

    test "moves EHOS to the newest release after the yes, through the path of a server", %{
      opts: opts
    } do
      {0, stdout, stderr} = ehosctl(~w(local upgrade --yes), opts)
      assert_received {:server, server}
      assert server[:installed]["version"] == "0.52.0"
      assert server[:localhost] == true
      assert server[:license_server_url] == ""
      refute Keyword.has_key?(server, :token)
      assert stderr =~ "This moves the EHOS on this computer from 0.51.0 to 0.52.0."

      assert stderr =~
               "A migration of its databases cannot be undone: EHOS cannot go back to 0.51.0"

      assert stderr =~ @again
      assert stdout =~ "EHOS is running at https://ehos.localhost."
    end

    # ehos-tools#2005: once before the Lease, and once under it, to see another command's change.
    test "reads Helm's history once before the Lease and once under it", %{opts: opts} do
      {0, _stdout, _stderr} = ehosctl(~w(local upgrade --yes), opts)
      assert_received {:server, _server}
      assert history_reads() == [:what_runs, :what_runs]
      assert given_history() == [installed: Install.history(1), server: Install.history(2)]
    end

    test "refuses a release another command moved past while it asked", %{opts: opts} do
      Process.put({Install, :runs}, [@running, %{@running | "version" => "0.53.0"}])

      assert {2, "", stderr} = ehosctl(~w(local upgrade --yes --to 0.52.0), opts)

      assert stderr =~
               "Another command moved the EHOS on this computer to 0.53.0 since this one " <>
                 "read it, and 0.52.0 is an earlier release."

      refute_received {:server, _server}
      refute stderr =~ @again
    end

    test "changes nothing without a yes", %{opts: opts} do
      expect(TerminalMock, :gets, fn "Move EHOS? [y/N] " -> "n\n" end)

      assert {0, "· ehosctl changed nothing.\n", _stderr} = ehosctl(~w(local upgrade), opts)
      refute_received {:server, _server}
    end

    test "refuses an earlier release, and changes nothing", %{opts: opts} do
      Process.put({Install, :running}, %{@running | "version" => "0.52.0"})

      assert {2, "", stderr} = ehosctl(~w(local upgrade --yes --to 0.51.0), opts)
      assert stderr =~ "EHOS 0.52.0 runs on this computer, and 0.51.0 is an earlier release."
      assert stderr =~ "Migrations do not run backwards"
      refute_received {:server, _server}
    end

    test "changes nothing on the release that runs", %{opts: opts} do
      assert {0, stdout, _stderr} = ehosctl(~w(local upgrade --yes --to 0.51.0), opts)

      assert stdout ==
               "· EHOS 0.51.0 runs on this computer already. ehosctl changed nothing.\n"

      refute_received {:server, _server}
    end

    test "ends a move of the release that runs that stopped", %{opts: opts} do
      Process.put({Install, :last}, %{revision: 5, status: "failed", description: "failed"})

      Process.put(
        {Install, :stopped},
        %{revision: 5, status: "failed", running: @running, digest: @digest}
      )

      {0, _stdout, stderr} = ehosctl(~w(local upgrade --yes --to 0.51.0), opts)
      assert stderr =~ "An earlier move of the EHOS on this computer stopped before it ended."
      assert_received {:server, server}
      assert server[:installed]["version"] == "0.51.0"
    end

    # The database may be at the release of the move that stopped, not at the one deployed.
    test "after a move that stopped, compares with that move's release", %{opts: opts} do
      Process.put({Install, :last}, %{revision: 5, status: "pending-upgrade", description: ""})

      Process.put(
        {Install, :stopped},
        %{
          revision: 5,
          status: "pending-upgrade",
          running: %{@running | "version" => "0.52.0"},
          digest: @digest
        }
      )

      assert {2, "", stderr} = ehosctl(~w(local upgrade --yes --to 0.51.0), opts)

      assert stderr =~
               "A move of the EHOS on this computer to 0.52.0 stopped before it ended, and " <>
                 "0.51.0 is an earlier release."

      refute_received {:server, _server}

      {0, _stdout, stderr} = ehosctl(~w(local upgrade --yes), opts)
      assert stderr =~ "An earlier move of the EHOS on this computer stopped before it ended."
      assert stderr =~ "This ends it, with EHOS 0.52.0."
      assert stderr =~ "EHOS cannot go back to an earlier release afterwards."
      refute stderr =~ "go back to 0.52.0"
      assert_received {:server, server}
      assert server[:installed]["version"] == "0.52.0"
    end

    # A rollback by hand to an older release that stopped: the database is at the deployed one.
    test "after a move to an older release that stopped, compares with the deployed one", %{
      opts: opts
    } do
      Process.put({Install, :running}, %{@running | "version" => "0.52.0"})
      Process.put({Install, :last}, %{revision: 5, status: "pending-rollback", description: ""})

      Process.put(
        {Install, :stopped},
        %{revision: 5, status: "pending-rollback", running: @running, digest: @digest}
      )

      assert {2, "", stderr} = ehosctl(~w(local upgrade --yes --to 0.51.0), opts)
      assert stderr =~ "EHOS 0.52.0 runs on this computer, and 0.51.0 is an earlier release."
      refute_received {:server, _server}

      {0, _stdout, stderr} = ehosctl(~w(local upgrade --yes --to 0.52.0), opts)
      assert stderr =~ "This ends it, with EHOS 0.52.0."
      assert stderr =~ "EHOS cannot go back to an earlier release afterwards."
      assert_received {:server, server}
      assert server[:installed]["version"] == "0.52.0"
    end

    test "after a move that stopped and records no release, changes nothing", %{opts: opts} do
      Process.put({Install, :last}, %{revision: 5, status: "failed", description: "failed"})

      Process.put(
        {Install, :stopped},
        %{revision: 5, status: "failed", running: :unknown, digest: nil}
      )

      assert {1, "", stderr} = ehosctl(~w(local upgrade --yes), opts)
      assert stderr =~ "revision 5 of Helm, is failed, and it records no release."
      refute_received {:server, _server}
    end

    test "refuses a cluster whose Kubernetes is older than the release names, and changes nothing",
         %{opts: opts} do
      Process.put({K3d, :kubernetes}, ["v1.36.4+k3s1"])

      assert {2, "", stderr} = ehosctl(~w(local upgrade --yes), opts)
      assert stderr =~ "The cluster ehos-local runs Kubernetes 1.36."
      assert stderr =~ "EHOS 0.52.0 needs Kubernetes 1.37 or later"
      assert stderr =~ "ehosctl local down"
      refute_received {:server, _server}
    end

    test "refuses a release that needs a newer Kubernetes than this ehosctl makes", %{
      opts: opts,
      github: github
    } do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.52.0", %{"oldest_kubernetes" => "1.99"}),
        release("0.51.0", %{"oldest_kubernetes" => "1.37"})
      ])

      assert {2, "", stderr} = ehosctl(~w(local upgrade --yes), opts)
      assert stderr =~ "EHOS 0.52.0 needs Kubernetes 1.99 or later, and this ehosctl makes"
      assert stderr =~ "Update ehosctl"
      refute_received {:server, _server}
    end

    test "refuses a release that names no oldest Kubernetes", %{opts: opts} do
      assert {2, "", stderr} = ehosctl(~w(local upgrade --yes --to 0.50.0), opts)
      assert stderr =~ "EHOS 0.50.0 does not name the oldest Kubernetes it runs on"
      refute_received {:server, _server}
    end

    test "warns about a cluster made with an older definition, and goes on", %{opts: opts} do
      Process.put({K3d, :definition}, 0)

      {0, _stdout, stderr} = ehosctl(~w(local upgrade --yes), opts)
      assert stderr =~ "The cluster ehos-local was made by an earlier ehosctl, and lacks"
      assert_received {:server, _server}
    end

    # T-58: no command installs the chart without the installation's Lease.
    test "installs nothing while another run holds the Lease", %{opts: opts} do
      stub(Ehosctl.ClusterLeaseMock, :read, fn _platform ->
        {:ok, %{holder: "abc other@desk", renewed: @now, duration: 120, version: "3"}}
      end)

      assert {3, _stdout, stderr} = ehosctl(~w(local upgrade --yes), opts)
      assert stderr =~ "Another ehosctl command runs on local"
      refute_received {:server, _server}
    end

    test "says to run up where no release runs, or there is no cluster", %{opts: opts} do
      Process.put({Install, :running}, :none)
      assert {1, "", stderr} = ehosctl(~w(local upgrade --yes), opts)
      assert stderr =~ "No release of EHOS runs on the cluster ehos-local."

      Process.put({K3d, :presence}, :absent)
      assert {1, "", stderr} = ehosctl(~w(local upgrade --yes), opts)
      assert stderr =~ "There is no EHOS on this computer."
    end
  end

  describe "push" do
    test "sends the image to the cluster's registry, and prints the reference deploy takes", %{
      opts: opts
    } do
      Process.put({K3d, :presence}, :present)
      installed_tools()

      reference =
        "k3d-ehos-local-registry.localhost:5111/shop@sha256:" <> String.duplicate("d", 64)

      assert ehosctl(~w(local push shop:local), opts) ==
               {0,
                """
                ✓ Sent shop to the registry of the EHOS on this computer.
                  Image   #{reference}

                Next:
                  ehosctl deploy APPLICATION --env ENV --image #{reference} --bundle BUNDLE --installation local
                """, ""}

      assert_received {:push, "ehos-local", "shop", "shop:local", "local"}

      assert {0, json, ""} =
               ehosctl(~w(local push ghcr.io/acme/shop:1 --name ledger --json), opts)

      assert JSON.decode!(json) == %{
               "reference" => String.replace(reference, "/shop@", "/ledger@"),
               "digest" => "sha256:" <> String.duplicate("d", 64)
             }
    end

    test "refuses a name no registry takes, and pushes nothing", %{opts: opts} do
      assert {2, "", stderr} = ehosctl(~w(local push Shop:local), opts)
      assert stderr =~ "Shop is not a name an image has in a registry."
      assert stderr =~ "--name"
      refute_received {:push, _cluster, _name, _source, _tag}
    end

    test "says to start one where there is no EHOS on this computer", %{opts: opts} do
      assert {1, "", stderr} = ehosctl(~w(local push shop:local), opts)
      assert stderr =~ "There is no EHOS on this computer."
      refute_received {:push, _cluster, _name, _source, _tag}
    end

    test "says to see whether EHOS runs when Docker cannot push", %{opts: opts} do
      Process.put({K3d, :presence}, :present)
      installed_tools()

      Process.put(
        {K3d, :push},
        {:error, EhosPlatform.Failure.exited("docker", 1, "connection refused\n")}
      )

      assert {1, "", stderr} = ehosctl(~w(local push shop:local), opts)
      assert stderr =~ "ehosctl local start"
      assert stderr =~ "connection refused"
    end
  end

  describe "invite" do
    test "prints no link where its output is not a terminal", %{opts: opts} do
      installed_tools()
      assert {2, "", stderr} = ehosctl(~w(local invite ada@example.com), opts)
      assert stderr =~ "ehosctl printed no link: its output is not a terminal."
      refute_received {:invite, _invite}
    end

    test "prints the link at a terminal", %{opts: opts} do
      stub(TerminalMock, :output_terminal?, fn -> true end)

      {0, stdout, _stderr} = ehosctl(~w(local invite ada@example.com), opts)
      assert_received {:invite, [email: "ada@example.com", name: "local", server_command: _]}
      assert stdout =~ "    " <> @link

      # eh-os D-89: the terminal's sign-in asks for a password, which the link does not set.
      assert plain(stdout) =~
               "The link sets no password. `ehosctl login` asks for a password. Set one in " <>
                 "your account in EHOS within 10 minutes after you open the link, or run " <>
                 "`ehosctl local invite ada@example.com` again for a new link. Then sign in with:\n" <>
                 "  ehosctl login https://ehos.localhost\n"
    end

    test "refuses an address EHOS would refuse", %{opts: opts} do
      stub(TerminalMock, :output_terminal?, fn -> true end)

      assert {2, "", stderr} =
               ehosctl(["local", "invite", "ada@example.com,eve@example.com"], opts)

      assert stderr =~ "is not an email address EHOS takes"
      refute_received {:invite, _invite}
    end
  end

  describe "stop and status" do
    test "stop stops the cluster, and says what its data and environments do", %{opts: opts} do
      installed_tools()
      Process.put({K3d, :presence}, :present)

      {0, stdout, ""} = ehosctl(~w(local stop), opts)
      assert_received {:stop, "ehos-local"}
      assert stdout =~ "✓ EHOS on this computer is stopped. Its data stays."
      assert stdout =~ "An ephemeral environment ends at its time"
      assert stdout =~ "Next:\n  ehosctl local start"
    end

    test "status shows a stopped cluster and the disk its containers take", %{opts: opts} do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      stub_docker(%{running: "false\nfalse\nfalse\n"})

      {0, stdout, ""} = ehosctl(~w(local status), opts)
      assert stdout =~ "State     stopped"
      assert stdout =~ "k3d-ehos-local-server-0: 1.2GB (virtual 1.5GB)"
      assert stdout =~ "Next:\n  ehosctl local start"
    end

    test "status says the release is unknown, not absent, when EHOS runs with no record of it",
         %{opts: opts} do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      Process.put({Install, :running}, :unknown)

      {0, stdout, _stderr} = ehosctl(~w(local status), opts)
      assert stdout =~ "EHOS      unknown: EHOS runs, with no record of its release"
    end

    test "status says there is no EHOS on this computer", %{opts: opts} do
      assert ehosctl(~w(local status), opts) ==
               {0, "· There is no EHOS on this computer.\n\nNext:\n  ehosctl local up\n", ""}
    end
  end

  describe "down" do
    setup %{opts: opts, ca: ca} do
      installed_tools()
      Process.put({K3d, :presence}, :present)
      dir = Path.join(opts[:home], "local")
      File.mkdir_p!(dir)

      for file <- ~w(k3d.yaml kubeconfig install.json secrets-untold.json),
          do: File.write!(Path.join(dir, file), "{}")

      File.write!(Path.join(dir, "ca.crt"), go_pem(ca))

      config =
        %Config{}
        |> Config.put("local", "https://ehos.localhost")
        |> Config.put_ca("local", ca)
        |> Config.put("acme", "https://ehos.acme.example.com")

      {:ok, config} = Config.make_current(config, "acme")
      {:ok, config} = Config.link(config, "github.com/acme/shop", "local")
      :ok = Config.write(config, opts[:config_dir])
      %{local_dir: dir}
    end

    test "deletes nothing where Docker cannot list the cluster's containers", %{opts: opts} do
      Process.delete(:mise_had)
      stub_docker(%{containers: {"Cannot connect to the Docker daemon\n", 1}})
      kubeconfig = Path.join([opts[:home], "local", "kubeconfig"])
      File.mkdir_p!(Path.dirname(kubeconfig))
      File.write!(kubeconfig, "kept")

      assert {1, "", stderr} = ehosctl(~w(local down --yes), opts)
      assert stderr =~ "docker ps failed with exit status 1"
      assert stderr =~ "Cannot connect to the Docker daemon"
      assert File.read!(kubeconfig) == "kept"
    end

    test "refuses, and deletes nothing, where the cluster is in Docker but its k3d is gone",
         %{opts: opts, local_dir: dir} do
      Process.delete(:mise_had)
      stub_docker(%{containers: "4f2a9c1e0b7d\n"})

      assert {2, "", stderr} = ehosctl(~w(local down --yes), opts)
      assert stderr =~ "ehosctl cannot find k3d 5.9.0, which runs the cluster ehos-local."
      assert stderr =~ "mise install aqua:k3d-io/k3d@5.9.0"
      refute_received {:delete, _name}
      assert File.read!(Path.join(dir, "kubeconfig")) == "{}"

      assert {2, "", _stderr} = ehosctl(~w(local status), opts)
    end

    test "refuses, and deletes nothing, where a server of ehosctl server has the name local",
         %{opts: opts, local_dir: dir} do
      Process.put({K3d, :presence}, :absent)
      File.write!(Path.join(dir, "server.tfvars.json"), "{}")
      File.write!(Path.join(dir, "installation.json"), ~s({"provider": "oci"}))

      assert {2, "", stderr} = ehosctl(~w(local down --yes), opts)
      assert stderr =~ "holds a server of `ehosctl server` under the name local"
      refute_received {:delete, _name}
      assert File.read!(Path.join(dir, "kubeconfig")) == "{}"

      assert {2, "", _stderr} = ehosctl(~w(local start), opts)
    end

    test "deletes the cluster and the files up made after a yes, forgets this cluster's CA, and keeps the address and the links",
         %{opts: opts, local_dir: dir} do
      expect(TerminalMock, :gets, fn "Delete EHOS on this computer? [y/N] " -> "y\n" end)

      stub_docker(%{
        pushed:
          "WARNING: Error loading config file\nlocalhost:5111/shop:<none>\n" <>
            "localhost:5111/shop:local\nlocalhost:5111/ledger:local\n"
      })

      {0, stdout, stderr} = ehosctl(~w(local down), opts)
      assert stderr =~ "! This deletes, on this computer, and nobody can get them back:"
      assert_received {:delete, "ehos-local"}
      refute File.exists?(dir)

      {:ok, config} = Config.read(opts[:config_dir])
      assert config.installations["local"] == %{"url" => "https://ehos.localhost"}
      assert config.links == %{"github.com/acme/shop" => "local"}
      assert config.current == "acme"

      assert stdout =~ "✓ EHOS on this computer is deleted, with its data."
      assert stdout =~ "ehosctl logout --installation local"
      assert stdout =~ "Keep Helm and kubectl if you run `ehosctl server`, `install` or `upgrade`"
      assert stdout =~ "docker image rm #{Definition.image(Definition.k3s())} "
      assert stdout =~ "rancher/k3s:v1.37.1-k3s1@sha256:"
      assert stdout =~ "mise uninstall aqua:k3d-io/k3d@5.9.0"

      assert stdout =~
               "The tags that `ehosctl local push` gave images in Docker:\n" <>
                 "  docker image rm localhost:5111/shop:local localhost:5111/ledger:local\n\n" <>
                 "The tools that"
    end

    test "keeps a CA that is another cluster's, and a file it did not make", %{
      opts: opts,
      local_dir: dir
    } do
      File.write!(Path.join(dir, "notes.txt"), "mine")
      {:ok, config} = Config.read(opts[:config_dir])
      :ok = Config.write(Config.put_ca(config, "local", "another CA"), opts[:config_dir])

      {0, _stdout, _stderr} = ehosctl(~w(local down --yes), opts)

      assert File.ls!(dir) == ["notes.txt"]
      {:ok, config} = Config.read(opts[:config_dir])
      assert config.installations["local"]["ca"] == "another CA"
    end

    test "keeps ca.crt when it cannot forget the CA, so that down again forgets it", %{
      opts: opts,
      local_dir: dir
    } do
      config_file = Path.join(opts[:config_dir], "config.json")
      File.chmod!(opts[:config_dir], 0o500)

      try do
        assert {code, _stdout, _stderr} = ehosctl(~w(local down --yes), opts)
        assert code != 0
        assert File.exists?(Path.join(dir, "ca.crt"))
      after
        File.chmod!(opts[:config_dir], 0o700)
      end

      {0, _stdout, _stderr} = ehosctl(~w(local down --yes), opts)
      refute File.exists?(dir)
      assert File.exists?(config_file)
      {:ok, config} = Config.read(opts[:config_dir])
      refute Map.has_key?(config.installations["local"], "ca")
    end

    test "changes nothing without a yes", %{opts: opts, local_dir: dir} do
      assert ehosctl(~w(local down), opts) |> elem(1) == "· ehosctl changed nothing.\n"
      refute_received {:delete, _name}
      assert File.exists?(Path.join(dir, "kubeconfig"))
    end
  end

  describe "the name local" do
    test "is never the current installation", %{opts: opts} do
      {:ok, config} = Config.read(opts[:config_dir])
      config = Config.put(config, "local", "https://ehos.localhost")

      assert {:error, :invalid, %Ehosctl.Failure{said: said}} =
               Config.make_current(config, "local")

      assert said =~ "never the current one"

      # A file from an earlier ehosctl that says it is current is not followed.
      :ok = Config.write(%{config | current: "local"}, opts[:config_dir])
      assert {4, "", stderr} = ehosctl(~w(whoami), opts)
      assert stderr =~ "No installation is current."
      assert stderr =~ "The installation local is never the current one"
    end

    test "is refused for a server", %{opts: opts} do
      for command <- [~w(server up --installation local), ~w(server adopt --installation local)] do
        {code, _stdout, stderr} = ehosctl(command, opts)
        assert code == 2
        assert stderr =~ "local cannot be the name of a server."
        assert stderr =~ "the EHOS that `ehosctl local` runs on this computer"
      end
    end
  end

  # The CA as EHOS's install writes it in ~/.ehos/local when `up` makes the cluster.
  defp ca_kept(opts, ca) do
    File.mkdir_p!(Path.join(opts[:home], "local"))
    File.write!(Path.join([opts[:home], "local", "ca.crt"]), ca)
  end

  # What a terminal shows, without its colours.
  defp plain(text), do: String.replace(text, ~r/\e\[[0-9;]*m/, "")

  # The fake mise: the tools in `:mise_installed` and those `installed_tools/0` puts are there.
  defp stub_mise(dir) do
    stub(RunnerMock, :run, fn
      "/mise", ["which", program, "--tool", tool], _opts ->
        if tool in Process.get(:mise_installed, []) or program in Process.get(:mise_had, []) do
          path = Path.join(dir, program)
          File.write!(path, "")
          {path <> "\n", 0}
        else
          {"mise ERROR #{tool} is not installed\n", 1}
        end

      "/mise", ["install", "--quiet", tool], _opts ->
        Process.put(:mise_installed, Process.get(:mise_installed, []) ++ [tool])
        {"", 0}
    end)
  end

  defp installed_tools, do: Process.put(:mise_had, ~w(k3d kubectl helm))

  # Docker as `fields` say: its context, version, memory, CPUs and free disk, the containers of the
  # cluster it lists, their state, the node's fixed address and who holds which address.
  defp stub_docker(fields) do
    info = %{
      "ServerVersion" => Map.get(fields, :version, "29.1.3"),
      "MemTotal" => Map.get(fields, :memory, 8 * 1_073_741_824),
      "NCPU" => Map.get(fields, :cpus, 4),
      "DockerRootDir" => "/var/lib/docker"
    }

    stub(CommandRunnerMock, :run, fn
      "docker", ["context", "inspect" | _format] ->
        {Map.get(fields, :context, "unix:///var/run/docker.sock") <> "\n", 0}

      "docker", ["info" | _format] ->
        {"WARNING: a warning of Docker's\n" <> JSON.encode!(info) <> "\n", 0}

      "df", ["-Pk", _path] ->
        {"Filesystem 1024-blocks Used Available Capacity Mounted on\n" <>
           "/dev/disk3s5 488245288 1000 #{Map.get(fields, :free_kib, 104_857_600)} 1% /\n", 0}

      "docker", ["inspect", "--type", "container", "--format", _address, _node] ->
        {Map.get(fields, :address, "10.249.0.3") <> "\n", 0}

      # The format as Go's template reads it: `\n` as two characters, not a newline.
      "docker",
      [
        "network",
        "inspect",
        "--format",
        ~S({{range .Containers}}{{.Name}} {{.IPv4Address}}{{"\n"}}{{end}}),
        "k3d-ehos-local"
      ] ->
        {Map.get(
           fields,
           :network,
           "k3d-ehos-local-serverlb 10.249.0.4/24\nk3d-ehos-local-server-0 10.249.0.3/24\n"
         ), 0}

      "docker", ["inspect", "--format", "{{.State.Running}}" | _containers] ->
        {Map.get(fields, :running, "true\ntrue\ntrue\n"), 0}

      "docker", ["image", "ls", "--filter", "reference=localhost:5111/*" | _format] ->
        {Map.get(fields, :pushed, ""), 0}

      "docker", ["ps", "--all", "--quiet" | _filter] ->
        case Map.get(fields, :containers, "") do
          {_output, _status} = failed -> failed
          listed -> {listed, 0}
        end

      "docker", ["ps" | _args] ->
        {"k3d-ehos-local-server-0: 1.2GB (virtual 1.5GB)\n", 0}

      "kubectl", args ->
        if "wait" in args do
          send(self(), {:wait, Enum.drop_while(args, &(&1 != "wait"))})
          Map.get(fields, :ready, {"deployment.apps/ehos-governance condition met\n", 0})
        else
          {"NAME READY STATUS\nehos-governance-0 1/1 Running\n", 0}
        end
    end)
  end

  # As EHOS's install writes the CA, from cert-manager's Secret: Go ends a PEM with one newline,
  # where Erlang's `:public_key.pem_encode/1` ends it with two.
  defp go_pem(pem), do: String.trim_trailing(pem) <> "\n"

  defp release(version, fields \\ %{}) do
    described =
      Map.merge(
        %{
          "schema" => "ehos.release/v1",
          "component" => "ehos",
          "version" => version,
          "image" => @image,
          "chart" => @chart
        },
        fields
      )

    {"v#{version}", %{"assets" => %{"release.json" => described}}}
  end

  # The history each call of the platform but a read of what runs was given, in the order they came.
  defp given_history do
    receive do
      {:given_history, :what_runs, _history} -> given_history()
      {:given_history, call, history} -> [{call, history} | given_history()]
    after
      0 -> []
    end
  end

  # The calls of the platform that would run `helm history`, in the order they came.
  defp history_reads do
    receive do
      {:history_read, call} -> [call | history_reads()]
    after
      0 -> []
    end
  end
end
