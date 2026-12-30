defmodule Ehosctl.ResourcesAddDatabaseTest do
  # Not async: capture_io(:stderr) captures stderr for every process.
  use Ehosctl.Case, async: false

  # The mark of a release another command changed since it was read.
  @moved %{revision: 4, status: "deployed", updated: "2026-12-15T10:00:00+00:00"}

  alias Ehosctl.CommandRunnerMock
  alias Ehosctl.FakeGitHub
  alias EhosPlatform.ExternalDatabases

  @moduletag :tmp_dir

  doctest Ehosctl.ExternalDatabaseList

  @env %{"GHCR_TOKEN" => "ghp_token", "EHOS_STATE_PASSPHRASE" => "a passphrase of 16+"}
  @password "s3cret-of-the-managing-role"
  @host "ehos.acme.example.org"
  @image "ghcr.io/empoweredhouse/ehos@sha256:" <> String.duplicate("b", 64)
  @chart "oci://ghcr.io/empoweredhouse/charts/ehos@sha256:" <> String.duplicate("c", 64)
  @digest "sha256:" <> String.duplicate("b", 64)
  @running %{"version" => "0.30.0", "image" => @image, "chart" => @chart}

  # In place of `EhosPlatform.Install`: answers what runs as the test puts it, says what it was
  # asked to render and install, and writes the Secret with the real one, whose runner is the
  # test's mock.
  defmodule Platform do
    @moduledoc false

    # The first read gives `:installed`; a later one `:installed_again` when a test sets it, as
    # when another command installed in between.
    def installed(opts) do
      send(self(), {:installed, opts})
      first = Process.get({__MODULE__, :installed})

      if Process.put({__MODULE__, :read}, true),
        do: Process.get({__MODULE__, :installed_again}, first),
        else: first
    end

    def mark(opts) do
      with {:ok, installed} <- installed(opts), do: {:ok, installed.mark}
    end

    def render_running(opts) do
      send(self(), {:render, opts})
      Process.get({__MODULE__, :rendered}, {:ok, "---\n"})
    end

    defdelegate external_secret_held(opts, name), to: EhosPlatform.Install

    defdelegate write_external_secret(opts, name, username, password, held),
      to: EhosPlatform.Install

    # As the platform does: the caller's Secrets before what runs changes.
    def server(opts) do
      # T-58: another run a test starts while this one installs, under its Lease.
      with during when during != nil <- Process.delete({__MODULE__, :during}),
           do: send(self(), {:during, during.()})

      installed(opts, Keyword.get(opts, :secrets_written, fn -> :ok end).())
    end

    defp installed(opts, :ok) do
      send(
        self(),
        {:server, opts |> Keyword.delete(:secrets_written) |> Ehosctl.Case.without_held()}
      )

      dir = opts[:home] |> Path.expand() |> Path.join(opts[:name])
      File.write!(Path.join(dir, "install.json"), ~s({"host":"ehos.acme.example.org"}))
      File.write!(Path.join(dir, "ca.crt"), Process.get({__MODULE__, :ca}))
      {:ok, %EhosPlatform.Report{outcome: "EHOS is running at https://ehos.acme.example.org."}}
    end

    defp installed(_opts, error), do: error
  end

  setup %{tmp_dir: dir} do
    github = FakeGitHub.start()
    FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release(@image, @chart)])
    test = self()

    # The person answers with what `:answer` holds, no unless a test says, and says on stderr
    # where the question came.
    stub(Ehosctl.TerminalMock, :gets, fn question ->
      send(test, {:asked, question})
      IO.write(:stderr, "[asked]\n")
      if Process.get(:answer, false), do: "y\n", else: "n\n"
    end)

    %{cert: der} = :public_key.pkix_test_root_cert(~c"Database CA", [])
    ca = :public_key.pem_encode([{:Certificate, der, :not_encrypted}])
    Process.put({Platform, :ca}, ca)
    stub_env(@env)

    opts = [
      install: Platform,
      runner: CommandRunnerMock,
      home: Path.join(dir, "ehos"),
      config_dir: Path.join(dir, "config")
    ]

    # The server's state as `ehosctl server up` and `tunnel` leave it.
    File.mkdir_p!(Path.join(opts[:home], "acme"))
    File.write!(Path.join([opts[:home], "acme", "server.tfvars.json"]), "{}")
    File.write!(Path.join([opts[:home], "acme", "installation.json"]), ~s({"provider": "oci"}))
    File.write!(Path.join([opts[:home], "acme", "kubeconfig"]), "{}")

    ca_file = Path.join(dir, "ca.pem")
    File.write!(ca_file, ca)
    password_file = Path.join(dir, "password.txt")
    File.write!(password_file, @password <> "\n")

    runs(%{})

    %{
      opts: opts,
      ca: ca,
      argv:
        ~w(resources add-database ledger --installation acme --host ledger.db.example.com
           --database ledger --version 17 --address-range 10.20.0.0/24
           --address-range 10.20.1.0/24 --username ehos_manager --yes) ++
          ["--ca-file", ca_file, "--password-file", password_file],
      password_file: password_file,
      github: github
    }
  end

  describe "resources add-database" do
    test "renders the chart with the new list, writes the Secret, and installs the version that runs again",
         %{opts: opts, argv: argv, ca: ca, password_file: password_file} do
      runs(%{
        external_databases: [listed("audit")],
        external_under_development: true,
        sign_in: %{"absolute" => "30d"},
        four_eyes: false,
        allowed_domains: ["client.example"],
        second_factor_key_secret: "ehos-second-factor-key-restored",
        own_secrets: %{"secrets.seal.existingSecret" => "office-seal"}
      })

      secret = mock_secret_created()

      {code, stdout, stderr} =
        ehosctl(argv ++ ["--administrator-role", "alice@example.com"], opts)

      assert {code, stdout} ==
               {0,
                """
                ehosctl adds the database ledger outside the installation to acme, which runs EHOS 0.30.0:
                Server               ledger.db.example.com:5432
                Database             ledger
                PostgreSQL           17
                Address ranges       10.20.0.0/24, 10.20.1.0/24
                CA                   1 certificate
                Managing role        In the Secret ehos-data/ehos-external-ledger
                Administrator role   alice@example.com

                ehosctl writes the Secret, then installs EHOS 0.30.0 again with the database in its list.

                ✓ acme lists the database ledger outside the installation. ehosctl made the Secret of its managing role.
                  Managing role   ehos-data/ehos-external-ledger

                ! With the password of the managing role, a person can manage that database.
                  The cluster now keeps a copy of the value from #{password_file}. The file is yours to keep or remove.

                Next:
                  ehosctl resources check ledger --installation acme

                ✓ EHOS is running at https://ehos.acme.example.org.

                Next:
                  ehosctl login --installation acme
                """}

      assert stderr ==
               "==> Writing the managing role of ledger (ehos-data/ehos-external-ledger)\n"

      entry = %{
        "name" => "ledger",
        "version" => 17,
        "host" => "ledger.db.example.com",
        "port" => 5432,
        "database" => "ledger",
        "ca" => ca,
        "addressRanges" => ["10.20.0.0/24", "10.20.1.0/24"],
        "managingRoleSecret" => "ehos-external-ledger",
        "administratorRole" => "alice@example.com"
      }

      assert_received {:render, render}
      assert render[:external_databases] == [listed("audit"), entry]
      assert render[:external_under_development] == true
      assert render[:token] == "ghp_token"

      assert_received {:server, server}
      assert server[:external_databases] == [listed("audit"), entry]
      assert server[:external_under_development] == true
      assert server[:installed] == @running
      assert server[:digest] == @digest
      assert server[:host] == @host
      assert server[:sign_in] == %{"absolute" => "30d"}
      assert server[:four_eyes] == false
      assert server[:allowed_domains] == ["client.example"]
      assert server[:second_factor_key_secret] == "ehos-second-factor-key-restored"
      assert server[:own_secrets] == %{"secrets.seal.existingSecret" => "office-seal"}

      # The password reached the temporary file alone, which only this user could read and which
      # is gone.
      assert {written, mode, path, calls} = secret.()
      assert written == ExternalDatabases.secret("ledger", "ehos_manager", @password)
      assert Bitwise.band(mode, 0o777) == 0o600
      refute File.exists?(path)
      refute_holds(Enum.flat_map(calls, &elem(&1, 1)))
      refute_holds(inspect(render) <> inspect(server))
      refute_holds(stdout <> stderr)
    end

    test "reads the password from standard input, and never from a terminal", %{
      opts: opts,
      argv: argv,
      password_file: password_file
    } do
      argv = Enum.map(argv, &if(&1 == password_file, do: "-", else: &1))

      # Standard input holds the password, so nobody can answer a question there.
      assert ehosctl(argv -- ["--yes"], opts) ==
               {2, "",
                "ehosctl: With --password-file -, standard input holds the password, so " <>
                  "ehosctl cannot ask before it writes. Give --yes to write without a " <>
                  "question, or give the password in a file. ehosctl changed nothing.\n"}

      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
      stub_env(%{"SHELL" => "/bin/bash"})

      ca_file = Enum.at(argv, Enum.find_index(argv, &(&1 == "--ca-file")) + 1)

      assert ehosctl(argv, opts) ==
               {2, "",
                """
                ehosctl changed nothing.
                  ehosctl does not read the password from a terminal, which can show or keep it. Give --password-file with a file, or --password-file - with a pipe. With --password-file -, ehosctl cannot ask before it writes, so it needs --yes.
                What to do:
                  For a value of several lines or of more than 1000 bytes, give --password-file. For a shorter value of one line, run this command in bash. It does not show what you type:
                  (unset v; set +ax; IFS= read -rsp 'Password: ' v && echo && printf '%s' "$v" | ehosctl resources add-database ledger --installation acme --host ledger.db.example.com --port 5432 --database ledger --version 17 --ca-file #{ca_file} --address-range 10.20.0.0/24 --address-range 10.20.1.0/24 --username ehos_manager --password-file - --yes)
                """}

      refute_received {:installed, _opts}

      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> false end)
      stub(Ehosctl.TerminalMock, :read_input, fn _count -> @password <> "\r\n" end)
      secret = mock_secret_created()

      assert {0, stdout, stderr} = ehosctl(argv, opts)
      assert {written, _mode, _path, _calls} = secret.()
      assert written["data"]["password"] == Base.encode64(@password)
      refute_holds(stdout <> stderr)
      # A value from a pipe leaves no file to keep or remove, so nothing warns of one.
      assert stdout =~ "  Managing role   ehos-data/ehos-external-ledger\n\nNext:"
    end

    # T-58: two runs from two computers, the second started while the first installs.
    test "is refused while another install holds the installation's Lease, before it writes anything",
         %{opts: opts, argv: argv} do
      lease = Ehosctl.FakeLease.stub()
      secret = mock_secret_created()
      Process.put({Platform, :during}, fn -> ehosctl(argv, opts) end)

      assert {0, _stdout, _stderr} = ehosctl(argv, opts)

      assert_received {:during, {3, _preview, stderr}}
      assert stderr =~ "Another ehosctl command runs on acme: "
      assert stderr =~ "holds the installation's Lease until"
      assert stderr =~ "ehosctl changed nothing. Run the command again once that command ended."

      # One install, one Secret written; the Lease is free again.
      assert_received {:server, _server}
      refute_received {:server, _again}
      {_written, _mode, _path, calls} = secret.()
      assert Enum.count(calls, fn {_program, args} -> "create" in args end) == 1
      assert %{holder: nil} = Ehosctl.FakeLease.lease(lease)
    end

    test "replaces the Secret it made before for the same database", %{opts: opts, argv: argv} do
      test = self()
      held = ExternalDatabases.secret("ledger", "old", "old", "41")

      replace =
        mock_secrets([held, ExternalDatabases.secret("ledger", "ehos_manager", @password, "42")])

      stub(CommandRunnerMock, :run, fn "kubectl", args ->
        case kubectl_step(args) do
          ["get", "secret" | _] ->
            {"Warning: a line first\n" <> Jason.encode!(replace.(), pretty: true), 0}

          [
            "replace",
            "-f",
            path,
            "--request-timeout=10s",
            "-o",
            "jsonpath={.metadata.resourceVersion}"
          ] ->
            send(test, {:replaced, Jason.decode!(File.read!(path))})
            {"Warning: a line first\n42\n", 0}
        end
      end)

      assert {0, stdout, _stderr} = ehosctl(argv, opts)
      assert stdout =~ "ehosctl replaced the Secret of its managing role."
      refute stdout =~ "Another run"
      assert_received {:replaced, replaced}
      assert replaced == ExternalDatabases.secret("ledger", "ehos_manager", @password, "41")
    end

    # ehos-tools#1674: a run for the same database beside this one replaced the Secret after this
    # one wrote it. Which entry and password go together, only the person can tell: a second
    # install can land after any read of the release, so nothing is written again.
    test "says that the Secret changed while it installed, and writes it no more", %{
      opts: opts,
      argv: argv
    } do
      theirs = ExternalDatabases.secret("ledger", "another", "another-password", "2")
      held = mock_secrets([nil, theirs])

      stub(CommandRunnerMock, :run, fn "kubectl", args ->
        case kubectl_step(args) do
          ["get", "secret" | _] -> read(held.())
          ["create", "-f", _path | _version] -> {"1", 0}
        end
      end)

      assert {0, stdout, _stderr} = ehosctl(argv, opts)

      assert stdout =~
               "! The Secret ehos-data/ehos-external-ledger changed while this run " <>
                 "installed.\n  Another run for ledger, or a person, wrote it, and ehosctl " <>
                 "left it as it is. Make sure it holds the managing role of the entry the " <>
                 "release lists, as the guide to databases outside the installation says.\n"

      refute_holds(stdout)
    end

    test "says when the Secret it wrote is gone after the install", %{opts: opts, argv: argv} do
      held = mock_secrets([nil, nil])

      stub(CommandRunnerMock, :run, fn "kubectl", args ->
        case kubectl_step(args) do
          ["get", "secret" | _] ->
            read(held.())

          ["create", "-f", _path | _version] ->
            {"1", 0}
        end
      end)

      assert {0, stdout, _stderr} = ehosctl(argv, opts)

      assert stdout =~
               "! The Secret ehos-data/ehos-external-ledger is gone since ehosctl wrote it.\n" <>
                 "  EHOS cannot sign in to ledger until it is there again."
    end

    test "says when it cannot read the Secret again after the install", %{opts: opts, argv: argv} do
      held = mock_secrets([nil, :refused])

      stub(CommandRunnerMock, :run, fn "kubectl", args ->
        case kubectl_step(args) do
          ["get", "secret" | _] ->
            read(held.())

          ["create", "-f", _path | _version] ->
            {"1", 0}
        end
      end)

      assert {0, stdout, _stderr} = ehosctl(argv, opts)

      assert stdout =~
               "! ehosctl could not check the Secret ehos-data/ehos-external-ledger again after " <>
                 "the install.\n  The release lists the entry of ledger now, so EHOS uses that " <>
                 "Secret: leave it, and make sure it holds the managing role of that entry. " <>
                 "kubectl could not say whether ehos-data holds ehos-external-ledger:\n  " <>
                 "Error from server (Forbidden): secrets \"ehos-external-ledger\" is forbidden\n"
    end

    test "refuses a Secret of that name that it did not make, and installs nothing", %{
      opts: opts,
      argv: argv
    } do
      ours = ExternalDatabases.secret("ledger", "old", "old", "41")

      for {held, why} <- [
            {put_in(ours, ["metadata", "labels"], %{}),
             "it does not have the label app.kubernetes.io/managed-by: ehosctl"},
            {put_in(ours, ["metadata", "annotations"], %{}),
             "its annotation ehos.empowered.house/external-database does not name the " <>
               "database ledger"},
            {put_in(ours, ["metadata", "ownerReferences"], [
               %{"kind" => "Cluster", "name" => "ledger"}
             ]), "it belongs to the Cluster ledger"}
          ] do
        expect(CommandRunnerMock, :run, fn "kubectl", args ->
          assert ["get", "secret" | _] = kubectl_step(args)
          {Jason.encode!(held, pretty: true), 0}
        end)

        assert {1, _preview, stderr} = ehosctl(argv, opts)

        assert stderr =~
                 "ehosctl: The Secret ehos-data/ehos-external-ledger is there, and the " <>
                   "installer did not make it for ledger: #{why}. Nothing was written."

        refute_received {:server, _opts}
      end
    end

    test "prints a failing kubectl without the password or its base64", %{opts: opts, argv: argv} do
      stub(CommandRunnerMock, :run, fn "kubectl", args ->
        case kubectl_step(args) do
          ["get", "secret" | _] ->
            {~s|Error from server (NotFound): secrets "ehos-external-ledger" not found\n|, 1}

          ["create", "-f", _path | _version] ->
            {"error: #{@password} and #{Base.encode64(@password)} refused\n", 1}
        end
      end)

      assert {1, stdout, stderr} = ehosctl(argv, opts)
      assert stderr =~ "error: [the password] and [the password] refused"
      refute_holds(stdout <> stderr)
      refute_received {:server, _opts}
    end

    # The command keeps the image prefixes, and takes neither option that replaces them.
    test "refuses image prefixes it cannot keep, naming the commands that replace them", %{
      opts: opts,
      argv: argv
    } do
      runs(%{allowed_image_prefixes: ["registry/"]})

      assert ehosctl(argv, opts) ==
               {2, "",
                "ehosctl: The EHOS that runs allows the image prefix \"registry/\", which " <>
                  "ehosctl cannot keep: a prefix is a registry host and a path, in lowercase, " <>
                  "ending in a slash. Replace the list with `ehosctl upgrade` or `ehosctl install`: " <>
                  "give --allowed-image-prefix once for each prefix, or " <>
                  "--no-allowed-image-prefixes. Nothing was changed.\n"}

      refute_received {:render, _opts}
    end

    test "refuses a name that the running EHOS lists already", %{opts: opts, argv: argv} do
      runs(%{external_databases: [listed("ledger")], external_under_development: true})

      assert ehosctl(argv, opts) ==
               {2, "",
                "ehosctl changed nothing.\n" <>
                  "  acme lists the database ledger already. This command only adds a database.\n" <>
                  "What to do:\n" <>
                  "  To take it out of the list, run:\n" <>
                  "  ehosctl resources remove-database ledger --installation acme\n"}

      refute_received {:render, _opts}
    end

    test "refuses an EHOS before 0.30.0, or none", %{opts: opts, argv: argv} do
      runs(%{running: %{@running | "version" => "0.29.0"}})

      assert ehosctl(argv, opts) ==
               {2, "",
                "ehosctl changed nothing.\n" <>
                  "  acme runs EHOS 0.29.0, which cannot use a database outside the " <>
                  "installation. Databases outside the installation start in 0.30.0.\n" <>
                  "What to do:\n" <>
                  "  Upgrade EHOS first:\n" <>
                  "  ehosctl upgrade --installation acme\n"}

      runs(%{running: :none, digest: nil, revision: nil})

      assert ehosctl(argv, opts) ==
               {2, "",
                "ehosctl changed nothing.\n" <>
                  "  acme runs no EHOS, so it has no list of resources.\n" <>
                  "What to do:\n" <>
                  "  Install EHOS first:\n" <>
                  "  ehosctl install --installation acme\n"}

      refute_received {:render, _opts}
    end

    # Helm would otherwise stop the role, and give it another pseudonym key.
    test "keeps the role ei and the names of the Secrets with its keys", %{
      opts: opts,
      argv: argv,
      github: github
    } do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release(@image, @chart, "0.52.0")])

      own = %{
        "ei.pseudonymKey.existingSecret" => "office-pseudonyms",
        "ei.cursorKey.existingSecret" => "office-cursors"
      }

      runs(%{running: %{@running | "version" => "0.52.0"}, ei: true, own_secrets: own})

      mock_secret_created()

      assert {0, _stdout, _stderr} = ehosctl(argv, opts)
      assert_received {:server, server}
      assert server[:ei] == true
      assert server[:own_secrets] == own
    end

    test "refuses after a change of the role ei that failed, and says what settles it", %{
      opts: opts,
      argv: argv,
      github: github
    } do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release(@image, @chart, "0.52.0")])
      last = %{revision: 5, status: "failed", description: "context deadline exceeded"}

      for {version, command} <- [
            {"0.52.0", "ehosctl install --installation acme --version 0.52.0 --no-ei"},
            {nil, "ehosctl install --installation acme --version 0.52.0 --no-ei"},
            # An older EHOS can fail on a database that this one changed.
            {"0.53.0", "ehosctl upgrade --installation acme --to 0.53.0 --no-ei"}
          ] do
        runs(%{
          running: %{@running | "version" => "0.52.0"},
          revision: 4,
          ei: true,
          failed_ei: 5,
          failed_version: version,
          last: last
        })

        assert ehosctl(argv, opts) ==
                 {2, "",
                  """
                  ehosctl cannot tell if the role ei runs. ehosctl changed nothing.
                    The role runs in revision 4 of Helm, the last deployed one. Revision 5 came later and stops it, and Helm can have applied that one. While the role runs, production data can leave the installation.
                  What to do:
                    Stop the role before you run this command again. To run the role, give --ei in place of --no-ei:
                    env -u SMTP_PASSWORD -u GITHUB_APP_CLIENT_SECRET #{command}
                  """}

        refute_received {:render, _opts}
        refute_received {:server, _opts}
      end
    end

    # eh-os D-240: an EHOS before 0.43.0 would leave the value out, and bind nothing.
    test "lists a lowered channel binding, and warns before it asks", %{
      opts: opts,
      argv: argv,
      github: github
    } do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release(@image, @chart, "0.43.0")])
      runs(%{running: %{@running | "version" => "0.43.0"}})
      mock_secret_created()

      {code, stdout, _stderr} = ehosctl(argv ++ ["--channel-binding", "prefer"], opts)

      assert code == 0

      assert stdout =~
               """
               Channel binding   prefer

               ehosctl writes the Secret, then installs EHOS 0.43.0 again with the database in its list.

               ! The sign-in to the database is not bound to TLS at --channel-binding prefer.
                 A person on the path with a certificate from its CA can take the managing role's password. Give it only for a server that cannot bind the sign-in.
               """

      assert_received {:server, server}
      assert [%{"channelBinding" => "prefer"}] = server[:external_databases]
    end

    # 0.42.0 is the last EHOS whose chart drops channelBinding, so even require would not hold.
    test "refuses --channel-binding on an EHOS before 0.43.0, whatever its value", %{
      opts: opts,
      argv: argv,
      github: github
    } do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release(@image, @chart, "0.42.0")])

      for version <- ["0.30.0", "0.42.0"], binding <- ["require", "prefer", "disable"] do
        runs(%{running: %{@running | "version" => version}})

        assert ehosctl(argv ++ ["--channel-binding", binding], opts) ==
                 {2, "",
                  "ehosctl changed nothing.\n" <>
                    "  acme runs EHOS #{version}, which does not take --channel-binding. It " <>
                    "starts in 0.43.0.\n" <>
                    "What to do:\n" <>
                    "  Upgrade EHOS first, or add the database without --channel-binding:\n" <>
                    "  ehosctl upgrade --installation acme\n"}

        refute_received {:render, _opts}
        refute_received {:server, _opts}
      end
    end

    test "refuses a field the chart would refuse, before it reads the cluster", %{
      opts: opts,
      argv: argv
    } do
      for {from, to, said} <- [
            {"ledger", "Ledger",
             "NAME must be a DNS label of at most 50 characters: lowercase letters, digits " <>
               "and -, starting with a letter, and Ledger is not."},
            {"17", "15",
             "--version must be the major version of PostgreSQL, 16 or later, such as 17, and " <>
               "15 is not."},
            {"ledger.db.example.com", "10.0.0.5",
             "--host must be a lowercase DNS name with a dot, such as db.example.com, not an " <>
               "address, and 10.0.0.5 is not."},
            {"10.20.1.0/24", "10.0.0.0/16",
             "Each --address-range must be /20 or narrower, and 10.0.0.0/16 is wider: list " <>
               "the subnets of the database."},
            {"ehos_manager", "two words",
             "--username must be the name of a role, of at most 63 characters of printable " <>
               "ASCII without spaces, and two words is not."}
          ] do
        argv = Enum.map(argv, &if(&1 == from, do: to, else: &1))

        assert ehosctl(argv, opts) ==
                 {2, "",
                  "ehosctl: #{String.trim_trailing(said, ".")}. ehosctl changed nothing.\n"}
      end

      assert ehosctl(argv ++ ["--channel-binding", "allow"], opts) ==
               {2, "",
                "ehosctl: --channel-binding must be require, prefer or disable, and allow is " <>
                  "not. ehosctl changed nothing.\n"}

      refute_received {:installed, _opts}
    end

    test "says the chart's refusal, and writes nothing", %{opts: opts, argv: argv} do
      Process.put(
        {Platform, :rendered},
        {:error,
         EhosPlatform.Failure.exited(
           "helm",
           1,
           "Error: dataResources.external: offered for development only\n"
         )}
      )

      assert ehosctl(argv, opts) ==
               {1, "",
                """
                ehosctl: The chart of EHOS refused the database, or could not be rendered. ehosctl changed nothing.
                `helm` failed with exit status 1.
                helm printed:
                  Error: dataResources.external: offered for development only
                """}

      refute_received {:server, _opts}
    end
  end

  describe "resources add-database's checks before it writes" do
    # What runs must be the release GitHub publishes for its version, as `install` checks it.
    test "refuses an EHOS whose release now names another image", %{
      opts: opts,
      argv: argv,
      github: github
    } do
      other = "ghcr.io/empoweredhouse/ehos@sha256:" <> String.duplicate("e", 64)
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release(other, @chart)])

      assert {1, "", stderr} = ehosctl(argv, opts)

      assert stderr =~
               "ehosctl: acme runs EHOS 0.30.0 as #{@image}, from #{@chart}, but its release " <>
                 "now names #{other}"

      refute_received {:render, _opts}
    end

    # Two runs at once: the second's install would drop what the first added.
    test "refuses, and writes nothing, when the release moved since it was read", %{
      opts: opts,
      argv: argv
    } do
      {:ok, installed} = Process.get({Platform, :installed})
      Process.put({Platform, :installed_again}, {:ok, %{installed | mark: @moved}})

      assert {1, _preview, stderr} = ehosctl(argv, opts)

      assert stderr ==
               "ehosctl: The Helm release of EHOS on acme changed while ehosctl waited: " <>
                 "another command installed or upgraded it. ehosctl wrote nothing. Run this " <>
                 "command again.\n"

      refute_received {:server, _opts}
    end

    # A pipe read as `--password-file /dev/stdin` is empty by the time the question comes.
    test "refuses to ask, without --yes, when standard input is not a terminal", %{
      opts: opts,
      argv: argv
    } do
      assert ehosctl(argv -- ["--yes"], opts) ==
               {2, "",
                "ehosctl: Standard input is not a terminal, so ehosctl cannot ask before it " <>
                  "writes. Give --yes to write without a question. ehosctl changed nothing.\n"}

      refute_received {:installed, _opts}
    end

    # add-database never changes the mail: a password left in the shell is neither refused
    # nor written.
    test "neither refuses nor writes an SMTP_PASSWORD left in the shell", %{
      opts: opts,
      argv: argv
    } do
      stub_env(Map.put(@env, "SMTP_PASSWORD", "left in the shell"))

      mock_secret_created()
      assert {0, _stdout, _stderr} = ehosctl(argv, opts)
      assert_received {:server, server}
      assert server[:mail] == nil
      assert server[:smtp_password] == nil

      mail = %{
        "from" => "ehos@example.com",
        "smtp" => %{"host" => "smtp.example.com", "port" => 587, "username" => "ehos"}
      }

      runs(%{mail: mail})
      mock_secret_created()
      assert {0, _stdout, _stderr} = ehosctl(argv, opts)
      assert_received {:server, server}
      assert server[:mail] == mail
      assert server[:smtp_password] == nil
    end

    test "asks after the preview and each warning, and writes nothing without a yes", %{
      opts: opts,
      argv: argv
    } do
      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)

      warning =
        {"The install leaves out keys of the database outside the installation other.",
         "The chart does not name these keys: extra."}

      runs(%{warnings: [warning]})

      assert {0, stdout, stderr} = ehosctl(argv -- ["--yes"], opts)
      assert stdout =~ "ehosctl writes the Secret"
      assert stdout =~ "ehosctl changed nothing.\n"
      assert stderr == "! #{elem(warning, 0)}\n  #{elem(warning, 1)}\n[asked]\n"

      assert_received {:asked,
                       "Write the Secret ehos-data/ehos-external-ledger and install EHOS 0.30.0 " <>
                         "on acme again? [y/N] "}

      refute_received {:server, _opts}

      Process.put(:answer, true)
      mock_secret_created()
      assert {0, _stdout, _stderr} = ehosctl(argv -- ["--yes"], opts)
      assert_received {:server, _opts}
    end

    test "keeps the mail it runs with, warns of a relay without a user, and says a failed revision",
         %{opts: opts, argv: argv} do
      mail = %{
        "from" => "ehos@example.com",
        "smtp" => %{"host" => "smtp.example.com", "port" => 25}
      }

      runs(%{
        mail: mail,
        last: %{revision: 4, status: "failed", description: "timed out"}
      })

      mock_secret_created()
      assert {0, _stdout, stderr} = ehosctl(argv, opts)
      assert_received {:server, server}
      assert server[:mail] == mail

      assert stderr =~
               "! EHOS sends mail through smtp.example.com:25 with no SMTP user.\n  If the relay"

      assert stderr =~ "! The last attempt, revision 4 of Helm, failed (timed out).\n"
    end

    # ehos-tools#1812: dropped, EHOS would start on the new, empty database its chart makes.
    test "refuses a governance database of the installation's own, before anything is written", %{
      opts: opts,
      argv: argv
    } do
      runs(%{own_database: ["governance.database.secretName"]})

      assert {2, "",
              "ehosctl: The Helm release ehos sets up EHOS's database with values that " <> _} =
               ehosctl(argv, opts)

      refute_received {:render, _opts}
      refute_received {:server, _server}
    end

    test "refuses mail settings it did not write, before anything is written", %{
      opts: opts,
      argv: argv
    } do
      runs(%{mail: :unreadable})

      assert ehosctl(argv, opts) ==
               {2, "",
                "ehosctl changed nothing.\n" <>
                  "  EHOS on acme sends mail through settings that ehosctl did not write " <>
                  "(governance.mail in its Helm release).\n" <>
                  "What to do:\n" <>
                  "  Install it again with mail settings of ehosctl's, or with no mail, first:\n" <>
                  "  ehosctl install --installation acme --version 0.30.0 --smtp-host HOST " <>
                  "--mail-from ADDRESS\n" <>
                  "  ehosctl install --installation acme --version 0.30.0 --no-mail\n"}

      refute_received {:render, _opts}
    end
  end

  # What runs on acme, `fields` over EHOS 0.30.0 with nothing else given.
  defp runs(fields),
    do:
      Process.put(
        {Platform, :installed},
        {:ok,
         Map.merge(
           %{
             running: @running,
             digest: @digest,
             host: @host,
             sign_in: nil,
             four_eyes: nil,
             four_eyes_runs: nil,
             mail: nil,
             allowed_domains: nil,
             allowed_image_prefixes: nil,
             mark: nil,
             external_databases: nil,
             external_under_development: nil,
             github_app: nil,
             github_app_owner: nil,
             second_factor_key_secret: nil,
             own_secrets: %{},
             ei: nil,
             own_database: [],
             warnings: [],
             failed_seal: nil,
             failed_ei: nil,
             failed_version: nil,
             removed: nil,
             unchecked: [],
             revision: 3,
             last: nil
           },
           fields
         )}
      )

  # EHOS 0.30.0's release, naming `image` and `chart`.
  defp release(image, chart, version \\ "0.30.0") do
    described = %{
      "schema" => "ehos.release/v1",
      "component" => "ehos",
      "version" => version,
      "image" => image,
      "chart" => chart
    }

    {"v#{version}",
     %{"assets" => %{"release.json" => described}, "body" => "What #{version} changed."}}
  end

  defp listed(name),
    do: %{
      "name" => name,
      "version" => 17,
      "host" => "#{name}.db.example.com",
      "port" => 5432,
      "database" => name,
      "ca" => "-----BEGIN CERTIFICATE-----\n",
      "addressRanges" => ["10.30.0.0/24"],
      "managingRoleSecret" => "ehos-external-#{name}"
    }

  # kubectl finds no Secret of that name and makes it at version 1, which it gives once made.
  # Returns a function that gives what the file kubectl was given held, its mode and path, read
  # while it was there, and every call.
  defp mock_secret_created do
    {:ok, agent} = Agent.start_link(fn -> %{calls: []} end)

    stub(CommandRunnerMock, :run, fn "kubectl" = program, args ->
      Agent.update(agent, &%{&1 | calls: &1.calls ++ [{program, args}]})

      case {kubectl_step(args), Agent.get(agent, &Map.get(&1, :file))} do
        {[
           "get",
           "secret",
           "ehos-external-ledger",
           "-n",
           "ehos-data",
           "-o",
           "json",
           "--request-timeout=10s"
         ], nil} ->
          {~s|Error from server (NotFound): secrets "ehos-external-ledger" not found\n|, 1}

        {[
           "get",
           "secret",
           "ehos-external-ledger",
           "-n",
           "ehos-data",
           "-o",
           "json",
           "--request-timeout=10s"
         ], _made} ->
          {Jason.encode!(ExternalDatabases.secret("ledger", "ehos_manager", @password, "1")), 0}

        {[
           "create",
           "-f",
           path,
           "--request-timeout=10s",
           "-o",
           "jsonpath={.metadata.resourceVersion}"
         ], nil} ->
          read = {Jason.decode!(File.read!(path)), File.stat!(path).mode, path}
          Agent.update(agent, &Map.put(&1, :file, read))
          {"1", 0}
      end
    end)

    fn ->
      %{file: {written, mode, path}, calls: calls} = Agent.get(agent, & &1)
      {written, mode, path, calls}
    end
  end

  # A Secret as kubectl reads it, or its answer when there is none.
  defp read(nil),
    do: {~s|Error from server (NotFound): secrets "ehos-external-ledger" not found\n|, 1}

  defp read(:refused),
    do: {~s|Error from server (Forbidden): secrets "ehos-external-ledger" is forbidden\n|, 1}

  defp read(secret), do: {Jason.encode!(secret), 0}

  # Gives each of `secrets` in turn, one for each read of the Secret, and the last one after.
  defp mock_secrets(secrets) do
    {:ok, agent} = Agent.start_link(fn -> secrets end)

    fn ->
      Agent.get_and_update(agent, fn
        [last] -> {last, [last]}
        [next | rest] -> {next, rest}
      end)
    end
  end

  defp kubectl_step(["--kubeconfig", _, "--context", "ehos-acme" | rest]), do: rest

  defp refute_holds(text) when is_list(text), do: Enum.each(text, &refute_holds/1)

  defp refute_holds(text) do
    refute text =~ @password
    refute text =~ Base.encode64(@password)
  end
end
