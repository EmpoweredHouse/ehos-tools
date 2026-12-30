defmodule Ehosctl.UpgradeTest do
  # Not async: capture_io(:stderr) captures stderr for every process.
  use Ehosctl.Case, async: false

  # The mark of a release another command changed since it was read.
  @moved %{revision: 4, status: "deployed", updated: "2026-12-15T10:00:00+00:00"}

  alias Ehosctl.Config
  alias Ehosctl.FakeGitHub
  alias Ehosctl.FakeHTTP

  @moduletag :tmp_dir

  @env %{"GHCR_TOKEN" => "ghp_token", "EHOS_STATE_PASSPHRASE" => "a passphrase of 16+"}

  @host "ehos.acme.example.org"

  # A database outside the installation, as the running release lists it (eh-os D-170).
  @external %{
    "name" => "ledger",
    "version" => 17,
    "host" => "ledger.db.example.com",
    "port" => 5432,
    "database" => "ledger",
    "ca" => "-----BEGIN CERTIFICATE-----\n",
    "addressRanges" => ["10.20.0.0/24"],
    "managingRoleSecret" => "ehos-external-ledger"
  }

  @mail %{
    "from" => "ehos@example.com",
    "smtp" => %{"host" => "smtp.example.com", "port" => 587, "username" => "ehos"}
  }

  @no_user %{
    "from" => "ehos@example.com",
    "smtp" => %{"host" => "smtp.example.com", "port" => 587}
  }

  # eh-os D-141: a relay that admits the server by its address admits every application on it.
  @no_user_warning "! EHOS sends mail through smtp.example.com:587 with no SMTP user.\n" <>
                     "  If the relay admits the server by its address, it admits each " <>
                     "application on the server. An application that names smtp.example.com " <>
                     "under needs.egress can then send as anyone in the domain of the " <>
                     "company, outside its mail agreement. If applications of others run " <>
                     "here, give EHOS a user of the relay (--smtp-username, with " <>
                     "SMTP_PASSWORD). Then make the relay require that user, not the address " <>
                     "of the server.\n"

  # What a move says it keeps, as the setup's EHOS runs: its console, and no mail; and with four
  # eyes off.
  @console_alone "Console   https://ehos.acme.example.org\nMail      none: EHOS sends no mail"
  @self_approval "Console    https://ehos.acme.example.org\n" <>
                   "Approval   the person who deployed or asked for a promotion approves it, " <>
                   "without a second person\nMail       none: EHOS sends no mail"

  # What a stop of the role `ei` leaves.
  @role_leaves "The recipients, their keys and the pseudonym key stay"

  @installed_trial """
  ✓ EHOS is running at https://ehos.acme.example.org.

  Next:
    ehosctl login --installation trial
  """

  # In place of `EhosPlatform.Install`: answers what runs as the test puts it, and on an install
  # says what it was asked and writes what the real one leaves beside the installation.
  defmodule Platform do
    @moduledoc false

    # The first read gives `:installed`; a later one `:installed_again` when a test sets it, as
    # when another command installed while upgrade asked its question.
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

    def second_factor_key(name, _opts) do
      send(self(), {:second_factor_key, name})
      Process.get({__MODULE__, :second_factor_key})
    end

    def ei_pseudonym_key(own, _opts) do
      send(self(), {:ei_pseudonym_key, own})
      Process.get({__MODULE__, :ei_pseudonym_key})
    end

    def server(opts) do
      send(self(), {:server, Ehosctl.Case.without_held(opts)})
      # Said on stderr too where a test asks, so it sees what came before the install.
      if Process.get({__MODULE__, :on_stderr}), do: IO.write(:stderr, "==> [installed]\n")
      dir = opts[:home] |> Path.expand() |> Path.join(opts[:name])
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "install.json"), ~s({"host":"ehos.acme.example.org"}))
      File.write!(Path.join(dir, "ca.crt"), Process.get({__MODULE__, :ca}))

      Process.get(
        {__MODULE__, :server},
        {:ok, %EhosPlatform.Report{outcome: "EHOS is running at https://ehos.acme.example.org."}}
      )
    end
  end

  setup %{tmp_dir: dir} do
    github = FakeGitHub.start()
    %{cert: der} = :public_key.pkix_test_root_cert(~c"EHOS CA", [])
    Process.put({Platform, :ca}, :public_key.pem_encode([{:Certificate, der, :not_encrypted}]))
    test_pid = self()
    stub_env(@env)

    opts =
      [
        install: Platform,
        home: Path.join(dir, "ehos"),
        config_dir: Path.join(dir, "config")
      ]

    # The person answers the question with what `:answer` holds, no unless a test says.
    stub(Ehosctl.TerminalMock, :gets, fn question ->
      send(test_pid, {:asked, question})
      if Process.get(:answer, false), do: "y\n", else: "n\n"
    end)

    # The servers these tests upgrade: their state, as `ehosctl server up` leaves it.
    for name <- ~w(trial acme) do
      File.mkdir_p!(Path.join(opts[:home], name))
      File.write!(Path.join([opts[:home], name, "server.tfvars.json"]), "{}")
      File.write!(Path.join([opts[:home], name, "installation.json"]), ~s({"provider": "oci"}))
    end

    FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
      release("0.7.0", %{"migrates" => false}),
      release("0.6.0", %{"migrates" => true}),
      release("0.5.0", %{"migrates" => true})
    ])

    runs(recorded("0.5.0"))
    %{github: github, opts: opts}
  end

  describe "upgrade" do
    test "moves to the newest release after the notes on the way, asking first since one migrates",
         %{opts: opts} do
      Process.put(:answer, true)

      # Newest first, the releases after 0.5.0 up to 0.7.0, and not 0.5.0 itself.
      assert ehosctl(~w(upgrade --installation acme), opts) ==
               {0,
                """
                acme runs EHOS 0.5.0. ehosctl moves it to 0.7.0.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                #{note("0.7.0")}

                #{note("0.6.0")}

                ✓ EHOS is running at https://ehos.acme.example.org.

                Next:
                  ehosctl login --installation acme
                """, ""}

      assert_received {:installed, installed}

      assert installed == [
               name: "acme",
               home: opts[:home],
               runner: Ehosctl.PlatformRunner,
               server_command: "ehosctl server",
               release_option: "--version",
               name_option: "--installation",
               name_in_commands: true
             ]

      # The console stays where it is; eh-os#823: the switch, for a server running k3s's Traefik,
      # only when asked.
      assert said() == [
               {:asked, migrates("0.6.0", "0.7.0", "acme")},
               {:server, install(opts, "acme", "0.7.0")}
             ]
    end

    # eh-os#823: a server running k3s's Traefik is switched only when asked, with the key given.
    test "passes --switch-traefik and --ssh-key to the install", %{opts: opts} do
      Process.put(:answer, true)

      {0, _stdout, ""} =
        ehosctl(~w(upgrade --installation acme --switch-traefik --ssh-key /keys/acme), opts)

      assert said() == [
               {:asked, migrates("0.6.0", "0.7.0", "acme")},
               {:server,
                install(opts, "acme", "0.7.0",
                  switch_traefik: true,
                  ssh_key: "/keys/acme",
                  passphrase: "a passphrase of 16+"
                )}
             ]
    end

    # eh-os D-141: the person answers knowing that a relay without a user admits every application.
    test "warns of an SMTP server with no user before it asks", %{opts: opts} do
      runs(recorded("0.5.0"), %{mail: @no_user})
      mock_asked_on_stderr()

      assert ehosctl(~w(upgrade), opts) ==
               {0,
                """
                trial runs EHOS 0.5.0. ehosctl moves it to 0.7.0.
                Console   https://ehos.acme.example.org
                Mail      from ehos@example.com through smtp.example.com:587

                #{note("0.7.0")}

                #{note("0.6.0")}

                """ <> @installed_trial, @no_user_warning <> "[asked]\n"}

      assert said() == [
               {:asked, migrates("0.6.0", "0.7.0")},
               {:server, install(opts, "trial", "0.7.0", mail: @no_user)}
             ]
    end

    # eh-os D-124: the console's host of sslip.io would name the server's old address.
    test "is refused while the console's host names the server's old address, and --host moves it",
         %{opts: opts, github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.10.0", %{"migrates" => false}),
        release("0.9.0", %{"migrates" => false})
      ])

      runs(recorded("0.9.0"), %{host: "ehos.192-0-2-1.sslip.io"})

      File.write!(
        Path.join([opts[:home], "trial", "tunnel.json"]),
        ~s({"address": "198.51.100.9"})
      )

      assert ehosctl(~w(upgrade --yes), opts) ==
               {2, "",
                "ehosctl: EHOS on trial serves its console at ehos.192-0-2-1.sslip.io, " <>
                  "which names 192.0.2.1, but the server is at 198.51.100.9 now. To move " <>
                  "the console and the address of each application, give --host " <>
                  "ehos.198-51-100-9.sslip.io. ehosctl changed nothing.\n"}

      assert said() == []

      # `upgrade` moves the host itself, which an EHOS whose version nothing recorded needs:
      # `install` refuses it.
      assert ehosctl(~w(upgrade --yes --host ehos.198-51-100-9.sslip.io), opts) ==
               {0,
                """
                trial runs EHOS 0.9.0. ehosctl moves it to 0.10.0.
                Console   https://ehos.198-51-100-9.sslip.io
                Mail      none: EHOS sends no mail

                #{note("0.10.0")}

                """ <> @installed_trial, ""}

      assert said() == [
               {:server, install(opts, "trial", "0.10.0", host: "ehos.198-51-100-9.sslip.io")}
             ]
    end

    test "asks nothing with --yes, nor when no release on the way migrates", %{opts: opts} do
      assert ehosctl(~w(upgrade --yes), opts) ==
               {0,
                """
                trial runs EHOS 0.5.0. ehosctl moves it to 0.7.0.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                #{note("0.7.0")}

                #{note("0.6.0")}

                """ <> @installed_trial, ""}

      assert said() == [{:server, install(opts, "trial", "0.7.0")}]

      runs(recorded("0.6.0"))

      assert ehosctl(~w(upgrade), opts) ==
               {0,
                """
                trial runs EHOS 0.6.0. ehosctl moves it to 0.7.0.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                #{note("0.7.0")}

                """ <> @installed_trial, ""}

      assert said() == [{:server, install(opts, "trial", "0.7.0")}]
    end

    # ehos-tools#1700: an upgrade to the version that runs refuses, so the same install is offered.
    test "says to install the new version again when the Lease is lost after Helm", %{opts: opts} do
      Process.put(
        {Platform, :server},
        {:error,
         EhosPlatform.Failure.applied(
           "Lost. Helm installed the chart, and the install stopped before the restarts."
         )}
      )

      assert {1, _stdout, stderr} = ehosctl(~w(upgrade --yes), opts)

      assert stderr ==
               "ehosctl: Lost. Helm installed the chart, and the install stopped before the " <>
                 "restarts.\n" <>
                 "What to do:\n" <>
                 "  Once no other ehosctl command runs on trial, run the install again, which does them:\n" <>
                 "  ehosctl install --installation trial --version 0.7.0\n"
    end

    test "asks when a release on the way does not say whether it migrates", %{
      github: github,
      opts: opts
    } do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.7.0", %{}),
        release("0.6.0", %{"migrates" => false})
      ])

      runs(recorded("0.6.0"))

      assert ehosctl(~w(upgrade), opts) ==
               {0,
                """
                trial runs EHOS 0.6.0. ehosctl moves it to 0.7.0.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                #{note("0.7.0")}

                · ehosctl changed nothing.
                """, ""}

      assert said() == [{:asked, migrates("0.7.0", "0.7.0")}]
    end

    test "moves to the release --to names, and refuses one EHOS does not have", %{opts: opts} do
      Process.put(:answer, true)

      assert ehosctl(~w(upgrade --to 0.6.0), opts) ==
               {0,
                """
                trial runs EHOS 0.5.0. ehosctl moves it to 0.6.0.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                #{note("0.6.0")}

                """ <> @installed_trial, ""}

      assert said() == [
               {:asked, migrates("0.6.0", "0.6.0")},
               {:server, install(opts, "trial", "0.6.0")}
             ]

      assert ehosctl(~w(upgrade --to 0.4.0), opts) ==
               {2, "", "ehosctl: EHOS has no release 0.4.0.\n"}
    end

    test "refuses a downgrade without --allow-downgrade, and asks before one with it", %{
      opts: opts
    } do
      runs(recorded("0.7.0"))

      assert ehosctl(~w(upgrade --to 0.5.0), opts) ==
               {2, "",
                "ehosctl: trial runs EHOS 0.7.0, and 0.5.0 is older. Migrations do not " <>
                  "run backwards, so the code of 0.5.0 meets the database that 0.7.0 left. " <>
                  "Give --allow-downgrade to move down anyway. ehosctl changed nothing.\n"}

      assert said() == []

      Process.put(:answer, true)

      assert ehosctl(~w(upgrade --to 0.5.0 --allow-downgrade), opts) ==
               {0,
                """
                trial runs EHOS 0.7.0. ehosctl moves it down to 0.5.0.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                #{note("0.7.0")}

                #{note("0.6.0")}

                """ <> @installed_trial, ""}

      assert said() == [
               {:asked,
                "EHOS 0.5.0 will run on the governance database as 0.7.0 left it, and " <>
                  "possibly cannot read it. " <> backup() <> " Move down to 0.5.0? [y/N] "},
               {:server, install(opts, "trial", "0.5.0")}
             ]
    end

    test "warns of the key of second factors once on the version that runs, and names its Secret",
         %{opts: opts} do
      runs(recorded("0.7.0"), %{second_factor_key_secret: "office-key"})

      key = %EhosPlatform.Secret{kind: :second_factor_key, place: "ehos-system/office-key"}
      Process.put({Platform, :second_factor_key}, key)

      :ok =
        Config.write(Config.put(%Config{}, "trial", "https://#{@host}"), opts[:config_dir])

      warned = """
      · trial runs EHOS 0.7.0 already. ehosctl changed nothing.
        Key of second factors   ehos-system/office-key

      ! If you restore the governance database without the key of second factors, EHOS refuses every code from an app.
        Give it to the recovery kit of the company that owns the installation. Do not keep it in the password manager that the installation administrators share. `ehosctl server recovery-kit` writes it in the encrypted file of the recovery kit. Keep it in another place than the copies of the database: a person who has both can make the codes. If you named a Secret of your own for this key, make sure first that EHOS still uses that Secret.
        The installation guide says how: https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#back-up-the-key-of-second-factors

      Next:
        ehosctl install --installation trial --version 0.7.0
      """

      assert ehosctl(~w(upgrade), opts) == {0, warned, ""}
      assert_received {:second_factor_key, "office-key"}

      assert ehosctl(~w(upgrade), opts) == {0, already("0.7.0"), ""}

      # A run since then found the key new, and failed before it could say so.
      Process.put({Platform, :second_factor_key}, %{key | new?: true})
      assert ehosctl(~w(upgrade), opts) == {0, warned, ""}
      Process.put({Platform, :second_factor_key}, key)

      # The configuration names another host: the mark there is not this installation's.
      other = Config.put(%Config{}, "trial", "https://ehos.other.example")
      :ok = Config.write(Config.put_warned(other, "trial", :second_factor_key), opts[:config_dir])
      {:ok, before} = Config.read(opts[:config_dir])

      assert ehosctl(~w(upgrade), opts) == {0, warned, ""}
      assert Config.read(opts[:config_dir]) == {:ok, before}
    end

    test "warns of the pseudonym key once on the version that runs, where the role ei runs",
         %{opts: opts} do
      key = %EhosPlatform.Secret{kind: :ei_pseudonym_key, place: "ehos-system/office-key"}
      Process.put({Platform, :ei_pseudonym_key}, key)

      :ok =
        Config.write(Config.put(%Config{}, "trial", "https://#{@host}"), opts[:config_dir])

      runs(recorded("0.7.0"), %{ei: false})
      assert ehosctl(~w(upgrade), opts) == {0, already("0.7.0"), ""}
      refute_received {:ei_pseudonym_key, _name}

      own = %{"ei.pseudonymKey.existingSecret" => "office-key"}
      runs(recorded("0.7.0"), %{ei: true, own_secrets: own})

      assert ehosctl(~w(upgrade), opts) ==
               {0,
                """
                · trial runs EHOS 0.7.0 already. ehosctl changed nothing.
                  Pseudonym key   ehos-system/office-key

                ! If the pseudonym key is lost after a recipient has read, EHOS refuses every read of every recipient.
                  Give it to the recovery kit of the company that owns the installation. Do not keep it in the password manager that the installation administrators share. `ehosctl server recovery-kit` writes it in the encrypted file of the recovery kit. Do not give it to a recipient: a person who has the key and a list of identifiers can tell who is behind each pseudonym. An earlier kit can hold another pseudonym key, and so can the Secret that the role used before, or an earlier revision of Helm. If one does, and nobody replaced that key on purpose, keep the role `ei` off until it is back. Without that key, EHOS refuses every read, or it takes the new key and each recipient gets new pseudonyms.
                  The installation guide says how: https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#back-up-the-pseudonym-key-of-the-role-ei

                Next:
                  ehosctl install --installation trial --version 0.7.0
                """, ""}

      assert_received {:ei_pseudonym_key, ^own}
      assert ehosctl(~w(upgrade), opts) == {0, already("0.7.0"), ""}
    end

    # T-64
    test "compares the keys with the last recovery kit after the move, and on the version that " <>
           "runs, and does not fail",
         %{opts: opts} do
      Process.put(:answer, true)
      kit_compared(%{record: {:ok, nil}, keys: {:error, "Helm did not answer"}})

      test = self()

      stub(Ehosctl.ClusterLeaseMock, :replace, fn _platform, _spec, _version ->
        send(test, {:asked, :lease_freed})
        {:ok, "2"}
      end)

      warned = """
      ! No recovery kit of the installation trial is recorded.
        ehosctl cannot write one yet, because it could not read the keys. Helm did not answer. When ehosctl can read the keys, write a kit on the computer that owns the state of the server:
          ehosctl server recovery-kit --installation trial
      """

      assert {0, _stdout, ^warned} = ehosctl(~w(upgrade), opts)

      # The comparison can take a minute, so the Lease is free by then (T-58).
      assert [{:asked, _question}, {:server, _server}, {:asked, :lease_freed}, compared] = said()
      assert {:compared, compared} = compared
      assert compared == Ehosctl.Install.platform_options("trial", opts)

      runs(recorded("0.7.0"))
      assert ehosctl(~w(upgrade), opts) == {0, already("0.7.0"), warned}
      assert said() == [{:compared, compared}]
    end

    test "changes nothing for the version that runs, and refuses it when its release changed", %{
      opts: opts
    } do
      runs(recorded("0.7.0"))

      assert ehosctl(~w(upgrade), opts) ==
               {0, already("0.7.0"), ""}

      assert said() == []

      runs(%{recorded("0.7.0") | "image" => image("0.1.0")})

      assert ehosctl(~w(upgrade), opts) ==
               {1, "",
                "ehosctl: trial runs EHOS 0.7.0 as #{image("0.1.0")}, from #{chart("0.7.0")}, " <>
                  "but its release now names #{image("0.7.0")}, from #{chart("0.7.0")}. Nobody changes a release after it is published. " <>
                  "Find out who changed it before you install anything from it. ehosctl " <>
                  "changed nothing.\n"}

      assert said() == []
    end

    # ehos-tools#1805: a revision that was not read may have changed OpenBao's key.
    test "asks before it goes on over revisions it did not check, with no migration", %{
      github: github,
      opts: opts
    } do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.7.0", %{"migrates" => false}),
        release("0.6.0", %{"migrates" => false})
      ])

      runs(recorded("0.6.0"), %{
        unchecked: [5],
        warnings: [{"ehosctl did not check revision 5 of Helm.", "Finish that change first."}]
      })

      test_pid = self()

      stub(Ehosctl.TerminalMock, :gets, fn question ->
        send(test_pid, {:asked, question})
        "n\n"
      end)

      assert {0, stdout, stderr} = ehosctl(~w(upgrade), opts)
      assert stdout =~ "ehosctl changed nothing."
      assert stderr =~ "ehosctl did not check revision 5 of Helm."
      assert said() == [{:asked, "Install EHOS all the same? [y/N] "}]
    end

    test "frames the notes as another program's text, a line a terminal would act on escaped", %{
      github: github,
      opts: opts
    } do
      {tag, fields} = release("0.7.0", %{"migrates" => false})

      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        {tag, Map.put(fields, "body", "## Fixed\r\n\r\n- A line\e[2J that clears.\n")},
        release("0.6.0", %{"migrates" => false})
      ])

      runs(recorded("0.6.0"))

      assert ehosctl(~w(upgrade), opts) ==
               {0,
                """
                trial runs EHOS 0.6.0. ehosctl moves it to 0.7.0.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                #{note("0.7.0", "Fixed\n\n" <> ~S|• "A line\u{1B}[2J that clears."|)}

                """ <> @installed_trial, ""}
    end

    test "says <none> for empty notes, and leaves out a date GitHub does not give", %{
      github: github,
      opts: opts
    } do
      {tag, fields} = release("0.7.0", %{"migrates" => false})

      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        {tag, fields |> Map.put("body", "   \r\n") |> Map.put("published_at", nil)},
        release("0.6.0", %{"migrates" => false})
      ])

      runs(recorded("0.6.0"))

      assert ehosctl(~w(upgrade), opts) ==
               {0,
                """
                trial runs EHOS 0.6.0. ehosctl moves it to 0.7.0.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                The notes of ehos 0.7.0, at https://github.com/EmpoweredHouse/eh-os/releases/tag/v0.7.0: <none>

                """ <> @installed_trial, ""}
    end

    test "says why a release's notes could not be read, under its version", %{
      github: github,
      opts: opts
    } do
      {tag, fields} = release("0.7.0", %{"migrates" => false})
      too_long = String.duplicate("x", 2 * 1024 * 1024 + 1)

      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        {tag, put_in(fields, ["assets", "notes.md"], too_long)},
        release("0.6.0", %{"migrates" => false})
      ])

      runs(recorded("0.6.0"))

      assert ehosctl(~w(upgrade), opts) ==
               {0,
                """
                trial runs EHOS 0.6.0. ehosctl moves it to 0.7.0.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                #{note("0.7.0", "ehosctl cannot read the notes of this release. https://api.github.com answered with more than 2097152 bytes, more than ehosctl reads from it.")}

                """ <> @installed_trial, ""}
    end

    test "says a release it could not read, rather than that no release's image matches", %{
      github: github,
      opts: opts
    } do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.7.0", %{}),
        {"v0.6.0", %{"assets" => %{"release.json" => "not json"}}}
      ])

      runs(:unknown, %{digest: digest("0.6.0")})

      assert ehosctl(~w(upgrade), opts) ==
               {2, "",
                "ehosctl: trial runs an EHOS whose version nobody recorded, and ehosctl " <>
                  "could not read each release to find the release of its image (v0.6.0: " <>
                  "The release.json of v0.6.0 is not a JSON object.). So ehosctl cannot " <>
                  "tell if 0.7.0 is newer: the EHOS that runs can be a build of a later " <>
                  "commit. Give --allow-unrecorded to move it to 0.7.0 anyway. ehosctl " <>
                  "changed nothing.\n"}

      assert said() == []

      # Which --allow-unrecorded then gets past, after the question.
      Process.put(:answer, true)

      assert ehosctl(~w(upgrade --allow-unrecorded), opts) ==
               {0,
                """
                trial runs an EHOS whose version nobody recorded. ehosctl moves it to 0.7.0.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                #{note("0.7.0")}

                """ <> @installed_trial, ""}

      assert said() == [
               {:asked, unrecorded("0.7.0")},
               {:server, install(opts, "trial", "0.7.0")}
             ]

      runs(:unknown, %{digest: nil})

      assert ehosctl(~w(upgrade), opts) ==
               {2, "", not_recorded("ehosctl could not read the digest of its image")}
    end

    test "asks when a release on the way could not be read, and says so", %{
      github: github,
      opts: opts
    } do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.7.0", %{"migrates" => false}),
        {"v0.6.0", %{"assets" => %{"release.json" => "not json"}}},
        release("0.5.0", %{"migrates" => false})
      ])

      assert ehosctl(~w(upgrade), opts) ==
               {0,
                """
                trial runs EHOS 0.5.0. ehosctl moves it to 0.7.0.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                #{note("0.7.0")}

                #{note("0.6.0", "Notes of v0.6.0.")}

                · ehosctl changed nothing.
                """, ""}

      assert said() == [
               {:asked,
                "ehosctl could not read the release.json of EHOS 0.6.0 to see if it changes " <>
                  "the governance database. After a change, you cannot go back. " <>
                  backup() <> " Move to 0.7.0? [y/N] "}
             ]
    end

    test "prints the notes of the newest 50 releases on the way, and weighs the rest as migrating",
         %{github: github, opts: opts} do
      releases = for n <- 52..0//-1, do: release("1.0.#{n}", %{"migrates" => false})
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", releases)
      runs(recorded("1.0.0"))

      assert ehosctl(~w(upgrade), opts) ==
               {0,
                """
                trial runs EHOS 1.0.0. ehosctl moves it to 1.0.52.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                #{Enum.map_join(52..3//-1, "\n\n", &note("1.0.#{&1}"))}

                ehosctl leaves out 2 older releases. The notes are at https://github.com/EmpoweredHouse/eh-os/releases.

                · ehosctl changed nothing.
                """, ""}

      assert said() == [
               {:asked,
                "ehosctl did not read 2 older releases on the way, which can change the " <>
                  "governance database. After a change, you cannot go back. " <>
                  backup() <> " Move to 1.0.52? [y/N] "}
             ]
    end

    test "takes over an EHOS that recorded nothing by its image's digest", %{opts: opts} do
      Process.put(:answer, true)
      runs(:unknown, %{digest: digest("0.6.0")})

      assert ehosctl(~w(upgrade), opts) ==
               {0,
                """
                trial runs EHOS 0.6.0, by the digest of its image. ehosctl moves it to 0.7.0.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                #{note("0.7.0")}

                """ <> @installed_trial, ""}

      assert said() == [{:server, install(opts, "trial", "0.7.0")}]

      # Matched to the target itself, it is installed again from its release, which records it.
      # Nothing on the way, so no notes: the heading alone.
      runs(:unknown, %{digest: digest("0.7.0")})

      assert ehosctl(~w(upgrade), opts) ==
               {0,
                """
                trial runs EHOS 0.7.0, by the digest of its image, but nothing recorded its version. ehosctl installs it again from its release, which records the version.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                """ <> @installed_trial, ""}

      assert said() == [{:server, install(opts, "trial", "0.7.0")}]
    end

    test "moves an EHOS no release's image matches only with --allow-unrecorded, after asking", %{
      opts: opts
    } do
      for {digest, why} <- [
            {digest("0.1.0"), "its image is in no release"},
            {nil, "ehosctl could not read the digest of its image"}
          ] do
        runs(:unknown, %{digest: digest})
        assert ehosctl(~w(upgrade), opts) == {2, "", not_recorded(why)}
        assert said() == []
      end

      Process.put(:answer, true)

      assert ehosctl(~w(upgrade --allow-unrecorded), opts) ==
               {0,
                """
                trial runs an EHOS whose version nobody recorded. ehosctl moves it to 0.7.0.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                #{note("0.7.0")}

                """ <> @installed_trial, ""}

      assert said() == [
               {:asked, unrecorded("0.7.0")},
               {:server, install(opts, "trial", "0.7.0")}
             ]
    end

    test "moves on from what deployed after an attempt that failed, and says so", %{opts: opts} do
      runs(recorded("0.6.0"), %{
        last: %{revision: 3, status: "failed", description: "timed out waiting"}
      })

      assert ehosctl(~w(upgrade), opts) ==
               {0,
                """
                trial runs EHOS 0.6.0. ehosctl moves it to 0.7.0.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                #{note("0.7.0")}

                """ <> @installed_trial,
                "! The last attempt, revision 3 of Helm, failed (timed out waiting).\n"}

      assert said() == [{:server, install(opts, "trial", "0.7.0")}]
    end

    test "says in its help that it is on the platform plane", %{opts: opts} do
      assert ehosctl(~w(upgrade --help), opts) ==
               {0,
                """
                ehosctl #{Ehosctl.version()}
                Move EHOS on the server of an installation to another release, through the tunnel to the server. ehosctl shows the release notes first. Needs GHCR_TOKEN only for private packages, and SMTP_PASSWORD for a user of an SMTP server.

                USAGE:
                    ehosctl upgrade [--allow-downgrade] [--allow-unrecorded] [--yes] [--four-eyes] [--no-four-eyes] [--ei] [--no-ei] [--no-mail] [--switch-traefik] [--no-allowed-domains] [--no-allowed-image-prefixes] [--github-app] [--no-ingress-uncapped] [--installation NAME] [--to V] [--host HOST] [--sign-in-absolute DURATION] [--sign-in-idle DURATION] [--smtp-host HOST] [--smtp-port PORT] [--smtp-username USER] [--mail-from ADDRESS] [--ssh-key PATH] [--allowed-domain DOMAIN] [--allowed-image-prefix PREFIX] [--remove-allowed-image-prefix PREFIX] [--github-app-owner ORG] [--ingress-uncapped ADDRESS]

                FLAGS:

                    --allow-downgrade                  Also move to a lower version. Migrations
                                                       do not run backwards: the older code
                                                       meets the database that the newer code
                                                       left.
                    --allow-unrecorded                 Move an EHOS whose version nobody
                                                       recorded and whose image matches no
                                                       release, as `mix ehos.install` can leave
                                                       it.
                    --yes                              Do not ask for confirmation.
                    --four-eyes                        Turn on four eyes: a second person
                                                       approves each promotion to production,
                                                       not the person who deployed the candidate
                                                       or asked. A new EHOS 0.14.0 or later
                                                       starts without four eyes.
                    --no-four-eyes                     Let the person who deployed or asked
                                                       approve their own promotion. EHOS records
                                                       it as a self-approval. For an
                                                       installation of one person. Later
                                                       upgrades keep it.
                    --ei                               Run the role ei. A recipient, a system
                                                       outside the installation, reads through
                                                       it what production applications export.
                                                       Make sure first that your data processing
                                                       agreement covers it. To add a recipient,
                                                       the installation needs an Enterprise
                                                       license. Needs EHOS 0.52.0 or later.
                    --no-ei                            Stop the role ei: no recipient can read.
                                                       The recipients, their keys and the
                                                       pseudonym key stay.
                    --no-mail                          Stop the mail of EHOS: EHOS forgets its
                                                       SMTP server. The password stays in the
                                                       cluster.
                    --switch-traefik                   Replace the Traefik of k3s with the
                                                       Traefik of EHOS, on a server made before
                                                       EHOS 0.15.0. k3s restarts, and the
                                                       console and its applications stop for a
                                                       few minutes. Without this flag, ehosctl
                                                       refuses such a server. Needs
                                                       EHOS_STATE_PASSPHRASE.
                    --no-allowed-domains               Remove all allowed domains. Remove each
                                                       mapped domain first: EHOS refuses a route
                                                       for a domain that is not allowed.
                    --no-allowed-image-prefixes        Allow images from ghcr.io/empoweredhouse/
                                                       alone. An application whose image comes
                                                       from another prefix then cannot start.
                    --github-app                       Register a GitHub App on GitHub for this
                                                       installation, in the browser. Each person
                                                       then links a GitHub account by signing
                                                       in with GitHub. Needs EHOS 0.40.0 or
                                                       later.
                    --no-ingress-uncapped              Limit the connections of each client
                                                       address again, of the addresses listed
                                                       too.

                OPTIONS:

                    --installation                       The installation of the server. By
                                                         default EHOSCTL_INSTALLATION, else the
                                                         current installation, else the only
                                                         server on this computer, else trial.
                    --to                                 The release of EHOS to move to. By
                                                         default the newest release.
                    --host                               The host of the console. By default the
                                                         host that EHOS serves now. The address
                                                         of each application follows it.
                    --sign-in-absolute                   How long a sign-in of a person to an
                                                         application lasts after the person
                                                         signs in at EHOS. Format: hours or
                                                         days, such as 12h or 30d, at most 366d.
                                                         By default the value that EHOS uses
                                                         now, else 12h.
                    --sign-in-idle                       How long such a sign-in lasts when the
                                                         person does not use it, at most the
                                                         absolute limit. Format: hours or days.
                                                         By default the value that EHOS uses
                                                         now, else 1h.
                    --smtp-host                          The SMTP server that EHOS sends mail
                                                         through, such as invitations. By
                                                         default the server that EHOS uses now,
                                                         else none. TLS is always on and
                                                         verified.
                    --smtp-port                          The port of the SMTP server: 587 for
                                                         STARTTLS (the default), or 465 for TLS
                                                         from the first byte.
                    --smtp-username                      The user that EHOS signs in to the SMTP
                                                         server as, with SMTP_PASSWORD. By
                                                         default the user that EHOS uses now.
                                                         Give "" for none.
                    --mail-from                          The address that EHOS sends mail from.
                                                         EHOS needs it with an SMTP server.
                    --ssh-key                            The private key that made the server,
                                                         for --switch-traefik. By default the
                                                         key that `ehosctl server up` recorded,
                                                         else ~/.ssh/ehos_oci.
                    --allowed-domain                     A domain of your company, such as
                                                         client.example. A person can then map
                                                         it, or a name under it, to an
                                                         application in production. Give it once
                                                         for each domain; the list replaces the
                                                         list that EHOS has. By default EHOS
                                                         keeps its list. Needs public
                                                         certificates. Format: lowercase, as an
                                                         A-label, never on the Public Suffix
                                                         List.
                    --allowed-image-prefix               A registry and path that an
                                                         application's image may come from, such
                                                         as ghcr.io/client-org/. EHOS's own,
                                                         ghcr.io/empoweredhouse/, is always
                                                         allowed. Give it once for each prefix;
                                                         the list replaces the list that EHOS
                                                         has. By default EHOS keeps its list.
                                                         Format: lowercase, a host with a dot or
                                                         a port, a path, and a slash at the
                                                         end.
                    --remove-allowed-image-prefix        A prefix to take out of the list that
                                                         EHOS has. The other prefixes stay. Give
                                                         it once for each prefix.
                    --github-app-owner                   The GitHub organization that owns the
                                                         GitHub App that --github-app registers.
                                                         By default the GitHub account that you
                                                         are signed in to GitHub with.
                    --ingress-uncapped                   A client address that EHOS does not
                                                         limit to 64 open connections, such as a
                                                         proxy in front of EHOS or an office
                                                         behind one address. Give it once for
                                                         each address; the list replaces the
                                                         list that EHOS has. By default EHOS
                                                         keeps its list. Format: an IPv4
                                                         address, or a range such as
                                                         198.51.100.0/24.

                Plane: platform. This command acts with an account that EHOS does not issue: an account of a cloud provider, an SSH key or a kubeconfig.

                """, ""}
    end

    test "changes nothing when the question is not answered yes", %{opts: opts} do
      assert ehosctl(~w(upgrade), opts) ==
               {0,
                """
                trial runs EHOS 0.5.0. ehosctl moves it to 0.7.0.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                #{note("0.7.0")}

                #{note("0.6.0")}

                · ehosctl changed nothing.
                """, ""}

      assert said() == [{:asked, migrates("0.6.0", "0.7.0")}]
    end

    test "says nothing is installed before it asks GitHub", %{github: github, opts: opts} do
      FakeHTTP.down(github)
      runs(:none)

      assert ehosctl(~w(upgrade), opts) ==
               {2, "",
                "ehosctl: trial runs no EHOS to upgrade.\n" <>
                  "What to do:\n" <>
                  "  To install EHOS, run:\n" <>
                  "  ehosctl install --installation trial\n"}
    end

    test "refuses where nothing is installed, or under a revision still pending", %{opts: opts} do
      runs(:none)

      assert ehosctl(~w(upgrade), opts) ==
               {2, "",
                "ehosctl: trial runs no EHOS to upgrade.\n" <>
                  "What to do:\n" <>
                  "  To install EHOS, run:\n" <>
                  "  ehosctl install --installation trial\n"}

      # ehos-tools#1253: the upgrade stopped after Helm applied its objects, so a Deployment names
      # revision 34's image, and a rollback to 33 would run older EHOS.
      runs(recorded("0.5.0"), %{
        revision: 33,
        last: %{
          revision: 34,
          status: "pending-upgrade",
          description: "Preparing upgrade",
          applied: true
        }
      })

      helm = "helm --kubeconfig #{opts[:home]}/trial/kubeconfig --kube-context ehos-trial"

      assert ehosctl(~w(upgrade), opts) ==
               {1, "",
                "ehosctl: The last change to EHOS on trial, revision 34 of Helm, is " <>
                  "pending-upgrade (Preparing upgrade). An install or upgrade is running, or one " <>
                  "stopped before it ended. Wait for it to end. If it stopped, `#{helm} -n " <>
                  "ehos-system history ehos` shows the revisions. A Deployment of EHOS names the " <>
                  "image of revision 34. Run `#{helm} -n ehos-system rollback ehos 34` to end " <>
                  "it. That rollback writes a new revision from revision 34 and marks it " <>
                  "deployed. Then run this command again. ehosctl changed nothing.\n"}

      assert said() == []
    end

    test "says what stops it before it asks GitHub, as an unopened tunnel", %{
      github: github,
      opts: opts
    } do
      FakeHTTP.down(github)

      Process.put(
        {Platform, :installed},
        {:error, "Open the tunnel first: `ehosctl server tunnel`"}
      )

      assert ehosctl(~w(upgrade), opts) ==
               {1, "", "ehosctl: Open the tunnel first: `ehosctl server tunnel`\n"}
    end

    # A server made before Stage 13 is under `trial`, while the current installation is named after
    # its host (ehos-tools#194).
    test "refuses an installation no server is known under, naming those that are, before " <>
           "anything runs",
         %{opts: opts} do
      :ok =
        Ehosctl.Config.write(
          %Ehosctl.Config{
            current: "ehos-92-5-148-138",
            installations: %{"ehos-92-5-148-138" => %{"url" => "https://ehos.192-0-2-7.sslip.io"}}
          },
          opts[:config_dir]
        )

      assert ehosctl(~w(upgrade --yes), opts) ==
               {2, "",
                "ehosctl: This computer has no server for the installation ehos-92-5-148-138 " <>
                  "(the current installation). It has servers for the installations acme, " <>
                  "trial. Run the command again with --installation and one of them.\n"}

      refute_received {:installed, _opts}
      assert said() == []
    end
  end

  # eh-os D-113: the limits it was installed with stay, unless the options give others.
  describe "upgrade with sign-in limits" do
    setup %{github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.10.0", %{"migrates" => false}),
        release("0.7.0", %{"migrates" => false})
      ])

      :ok
    end

    test "keeps them, and takes others the options give", %{opts: opts} do
      runs(recorded("0.7.0"), %{sign_in: %{"absolute" => "30d", "idle" => "14d"}})

      assert ehosctl(~w(upgrade), opts) ==
               {0,
                moved(
                  "0.7.0",
                  "0.10.0",
                  "Console   https://ehos.acme.example.org\n" <>
                    "Sign-in   lasts 30d, and 14d when the person does not use it\nMail      none: EHOS sends no mail"
                ), ""}

      assert said() == [
               {:server,
                install(opts, "trial", "0.10.0", sign_in: %{"absolute" => "30d", "idle" => "14d"})}
             ]

      runs(recorded("0.7.0"), %{sign_in: %{"absolute" => "30d", "idle" => "14d"}})

      assert ehosctl(~w(upgrade --sign-in-idle 2d), opts) ==
               {0,
                moved(
                  "0.7.0",
                  "0.10.0",
                  "Console   https://ehos.acme.example.org\n" <>
                    "Sign-in   lasts 30d, and 2d when the person does not use it\nMail      none: EHOS sends no mail"
                ), ""}

      assert said() == [
               {:server,
                install(opts, "trial", "0.10.0", sign_in: %{"absolute" => "30d", "idle" => "2d"})}
             ]

      runs(recorded("0.7.0"))

      assert ehosctl(~w(upgrade), opts) ==
               {0, moved("0.7.0", "0.10.0", @console_alone), ""}

      assert said() == [{:server, install(opts, "trial", "0.10.0")}]
    end

    test "given to the version that runs, names them in the command that installs them",
         %{opts: opts} do
      runs(recorded("0.10.0"))

      assert ehosctl(~w(upgrade --sign-in-absolute 30d --sign-in-idle 14d), opts) ==
               {0, already("0.10.0", " --sign-in-absolute 30d --sign-in-idle 14d"),
                not_applied("the sign-in limits")}

      assert said() == []
    end

    test "sends them to no EHOS before 0.10.0, and does not say them", %{opts: opts} do
      runs(recorded("0.10.0"), %{sign_in: %{"absolute" => "30d"}})

      assert ehosctl(~w(upgrade --to 0.7.0 --allow-downgrade --yes), opts) ==
               {0,
                """
                trial runs EHOS 0.10.0. ehosctl moves it down to 0.7.0.
                Console   https://ehos.acme.example.org
                Mail      none: EHOS sends no mail

                #{note("0.10.0")}

                """ <> @installed_trial, ""}

      assert said() == [{:server, install(opts, "trial", "0.7.0")}]
    end

    test "refuses them as the chart would refuse them, before anything changes", %{opts: opts} do
      runs(recorded("0.7.0"), %{sign_in: %{"absolute" => "30d"}})

      assert ehosctl(~w(upgrade --sign-in-idle 31d), opts) ==
               {2, "",
                "ehosctl: --sign-in-idle (31d) must be at most the absolute limit that " <>
                  "EHOS uses now (30d). Give a shorter --sign-in-idle or a longer " <>
                  "--sign-in-absolute.\n"}

      assert said() == []
    end
  end

  # eh-os D-105, ehos-tools#296: four eyes turned off stay off, unless --four-eyes says otherwise.
  describe "upgrade with four eyes" do
    setup %{github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.10.0", %{"migrates" => false}),
        release("0.9.0", %{"migrates" => false}),
        release("0.8.0", %{"migrates" => false})
      ])

      :ok
    end

    test "keeps them and says so when off, and the flags change them", %{opts: opts} do
      runs(recorded("0.9.0"), %{four_eyes: false})

      assert ehosctl(~w(upgrade --yes), opts) ==
               {0, moved("0.9.0", "0.10.0", @self_approval), ""}

      assert said() == [{:server, install(opts, "trial", "0.10.0", four_eyes: false)}]

      runs(recorded("0.9.0"), %{four_eyes: false})

      assert ehosctl(~w(upgrade --four-eyes --yes), opts) ==
               {0, moved("0.9.0", "0.10.0", @console_alone), ""}

      assert said() == [{:server, install(opts, "trial", "0.10.0", four_eyes: true)}]

      runs(recorded("0.9.0"))

      assert ehosctl(~w(upgrade --no-four-eyes --yes), opts) ==
               {0, moved("0.9.0", "0.10.0", @self_approval), ""}

      assert said() == [{:server, install(opts, "trial", "0.10.0", four_eyes: false)}]
    end

    test "given to the version that runs, names them in the command that installs them",
         %{opts: opts} do
      runs(recorded("0.10.0"))

      assert ehosctl(~w(upgrade --no-four-eyes --sign-in-absolute 30d), opts) ==
               {0, already("0.10.0", " --sign-in-absolute 30d --no-four-eyes"),
                not_applied("the sign-in limits and the four-eyes setting")}

      assert said() == []

      assert ehosctl(~w(upgrade --no-four-eyes), opts) ==
               {0, already("0.10.0", " --no-four-eyes"), not_applied("the four-eyes setting")}

      argv = ~w(upgrade --sign-in-idle 1h --four-eyes --smtp-host h.example.com --mail-from a@b.c)

      assert ehosctl(argv, opts) ==
               {0,
                already(
                  "0.10.0",
                  " --sign-in-idle 1h --four-eyes --mail-from a@b.c --smtp-host h.example.com"
                ), not_applied("the sign-in limits, the four-eyes setting and the mail settings")}
    end

    # eh-os D-128, ehos-tools#350: left to a chart that keeps what runs, they are as the server runs
    # them.
    test "left to the chart, says them when off as the server runs them, where the chart keeps that",
         %{github: github, opts: opts} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.14.0", %{"migrates" => false}),
        release("0.13.0", %{"migrates" => false}),
        release("0.12.0", %{"migrates" => false})
      ])

      runs(recorded("0.13.0"), %{four_eyes_runs: false})

      assert ehosctl(~w(upgrade --yes), opts) ==
               {0, moved("0.13.0", "0.14.0", @self_approval), ""}

      assert said() == [{:server, install(opts, "trial", "0.14.0")}]

      runs(recorded("0.13.0"), %{four_eyes_runs: true})

      assert ehosctl(~w(upgrade --yes), opts) ==
               {0, moved("0.13.0", "0.14.0", @console_alone), ""}

      assert said() == [{:server, install(opts, "trial", "0.14.0")}]

      # Not read, as on a server before 0.9.0 or a call that failed, it is not said.
      runs(recorded("0.13.0"))

      assert ehosctl(~w(upgrade --yes), opts) ==
               {0, moved("0.13.0", "0.14.0", @console_alone), ""}

      assert said() == [{:server, install(opts, "trial", "0.14.0")}]

      # Turned on by the flag, whatever runs.
      runs(recorded("0.13.0"), %{four_eyes_runs: false})

      assert ehosctl(~w(upgrade --four-eyes --yes), opts) ==
               {0, moved("0.13.0", "0.14.0", @console_alone), ""}

      assert said() == [{:server, install(opts, "trial", "0.14.0", four_eyes: true)}]

      # A chart before 0.14.0 turns them on when given nothing, whatever runs.
      runs(recorded("0.12.0"), %{four_eyes_runs: false})

      assert ehosctl(~w(upgrade --to 0.13.0 --yes), opts) ==
               {0,
                """
                trial runs EHOS 0.12.0. ehosctl moves it to 0.13.0.
                #{@console_alone}

                #{note("0.13.0")}

                """ <> @installed_trial, ""}

      assert said() == [{:server, install(opts, "trial", "0.13.0")}]
    end

    test "sends them to no EHOS before 0.9.0, and does not say them", %{opts: opts} do
      runs(recorded("0.9.0"), %{four_eyes: false})

      assert ehosctl(~w(upgrade --to 0.8.0 --allow-downgrade --yes), opts) ==
               {0,
                """
                trial runs EHOS 0.9.0. ehosctl moves it down to 0.8.0.
                #{@console_alone}

                #{note("0.9.0")}

                """ <> @installed_trial, ""}

      assert said() == [{:server, install(opts, "trial", "0.8.0")}]
    end
  end

  # The role `ei` stays as the running EHOS has it, since Helm would otherwise stop it.
  describe "upgrade with the role ei" do
    setup %{github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.53.0", %{"migrates" => false}),
        release("0.52.0", %{"migrates" => false}),
        release("0.51.0", %{"migrates" => false})
      ])

      :ok
    end

    test "keeps it and says where it runs, and the flags stop and start it", %{opts: opts} do
      own = %{"ei.pseudonymKey.existingSecret" => "office-key"}
      runs(recorded("0.52.0"), %{ei: true, own_secrets: own})

      assert ehosctl(~w(upgrade --yes), opts) ==
               {0,
                moved(
                  "0.52.0",
                  "0.53.0",
                  "#{@console_alone}\n" <>
                    "Role ei   runs after the move, at https://ei.ehos.acme.example.org/"
                ), ""}

      assert said() == [
               {:server, install(opts, "trial", "0.53.0", ei: true, own_secrets: own)}
             ]

      assert ehosctl(~w(upgrade --no-ei --yes), opts) ==
               {0,
                moved(
                  "0.52.0",
                  "0.53.0",
                  "#{@console_alone}\nRole ei   stops: no recipient can read. #{@role_leaves}"
                ), ""}

      assert said() == [
               {:server, install(opts, "trial", "0.53.0", ei: false, own_secrets: own)}
             ]

      runs(recorded("0.52.0"), %{ei: false})

      assert ehosctl(~w(upgrade --yes), opts) ==
               {0, moved("0.52.0", "0.53.0", @console_alone), ""}

      assert said() == [{:server, install(opts, "trial", "0.53.0", ei: false)}]

      assert ehosctl(~w(upgrade --ei --host ehos.other.example.org --yes), opts) ==
               {0,
                moved(
                  "0.52.0",
                  "0.53.0",
                  "Console   https://ehos.other.example.org\n" <>
                    "Mail      none: EHOS sends no mail\n" <>
                    "Role ei   starts, at https://ei.ehos.other.example.org/"
                ), ""}

      assert said() == [
               {:server,
                install(opts, "trial", "0.53.0", ei: true, host: "ehos.other.example.org")}
             ]
    end

    test "sends it to no EHOS without the role, and says that it stops", %{opts: opts} do
      runs(recorded("0.52.0"), %{ei: true})

      assert ehosctl(~w(upgrade --to 0.51.0 --allow-downgrade --yes), opts) ==
               {0,
                """
                trial runs EHOS 0.52.0. ehosctl moves it down to 0.51.0.
                #{@console_alone}
                Role ei   stops: EHOS 0.51.0 has no such role. #{@role_leaves}

                #{note("0.52.0")}

                """ <> @installed_trial, ""}

      assert said() == [{:server, install(opts, "trial", "0.51.0")}]
    end

    # The deployed revision does not say if it runs: the change that failed can have been applied.
    test "asks for a flag after a change of it that failed, but for an EHOS without the role", %{
      opts: opts
    } do
      last = %{revision: 5, status: "failed", description: "context deadline exceeded"}
      warned = "! The last attempt, revision 5 of Helm, failed (context deadline exceeded).\n"
      failed = %{revision: 4, failed_ei: 5, failed_version: "0.52.0", last: last}

      for deployed <- [true, false] do
        runs(recorded("0.52.0"), Map.put(failed, :ei, deployed))

        assert {2, "", refusal} = ehosctl(~w(upgrade --yes), opts)

        assert refusal =~
                 "ehosctl cannot tell if the role ei runs. ehosctl changed nothing.\n"

        assert refusal =~ "\n  Give --no-ei to stop the role, or --ei to run it.\n"
        assert said() == []

        for {flag, ei, row} <- [
              {"--no-ei", false, "stops: no recipient can read. #{@role_leaves}"},
              {"--ei", true, "runs after the move, at https://ei.ehos.acme.example.org/"}
            ] do
          assert {0, stdout, ^warned} = ehosctl(["upgrade", flag, "--yes"], opts)
          assert stdout == moved("0.52.0", "0.53.0", "#{@console_alone}\nRole ei   #{row}")
          assert said() == [{:server, install(opts, "trial", "0.53.0", ei: ei)}]
        end

        assert {0, moved, ^warned} =
                 ehosctl(~w(upgrade --to 0.51.0 --allow-downgrade --yes), opts)

        assert moved =~ "\nRole ei   stops: EHOS 0.51.0 has no such role. #{@role_leaves}\n"
        assert said() == [{:server, install(opts, "trial", "0.51.0")}]
      end
    end

    # An upgrade to the version that runs installs nothing, so its flag would change nothing.
    test "names the install that settles it after a change of it that failed, on the version that runs",
         %{opts: opts} do
      last = %{revision: 5, status: "failed", description: "context deadline exceeded"}
      runs(recorded("0.53.0"), %{revision: 4, ei: true, failed_ei: 5, last: last})

      assert ehosctl(~w(upgrade --yes), opts) ==
               {2, "",
                """
                ehosctl cannot tell if the role ei runs. ehosctl changed nothing.
                  The role runs in revision 4 of Helm, the last deployed one. Revision 5 came later and stops it, and Helm can have applied that one. While the role runs, production data can leave the installation.
                What to do:
                  An upgrade to the version that runs does not change the role. Stop the role with this command. To run the role, give --ei in place of --no-ei:
                  ehosctl install --installation trial --version 0.53.0 --no-ei
                """}

      assert said() == []
    end

    test "says where it runs without the host, when the cluster does not say it", %{opts: opts} do
      runs(recorded("0.52.0"), %{ei: true, host: nil})

      assert {0, moved, ""} = ehosctl(~w(upgrade --yes), opts)
      assert moved =~ "\nRole ei   runs after the move, at https://ei.<host of the console>/\n"
    end

    test "given to the version that runs, names it in the command that installs it", %{opts: opts} do
      runs(recorded("0.53.0"))

      assert ehosctl(~w(upgrade --ei --no-four-eyes), opts) ==
               {0, already("0.53.0", " --no-four-eyes --ei"),
                not_applied("the four-eyes setting and the setting of the role ei")}

      assert ehosctl(~w(upgrade --no-ei), opts) ==
               {0, already("0.53.0", " --no-ei"), not_applied("the setting of the role ei")}

      assert said() == []
    end
  end

  # eh-os D-36, ehos-tools#298: kept as the sign-in limits are.
  describe "upgrade with an SMTP server" do
    setup %{github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.10.0", %{"migrates" => false}),
        release("0.7.0", %{"migrates" => false})
      ])

      :ok
    end

    test "keeps it and says it, and the options change it", %{opts: opts} do
      runs(recorded("0.7.0"), %{mail: @mail})

      assert ehosctl(~w(upgrade), opts) ==
               {0,
                moved(
                  "0.7.0",
                  "0.10.0",
                  "Console   https://ehos.acme.example.org\n" <>
                    "Mail      from ehos@example.com through smtp.example.com:587 as ehos"
                ), ""}

      assert said() == [{:server, install(opts, "trial", "0.10.0", mail: @mail)}]

      runs(recorded("0.7.0"), %{mail: @mail})

      assert ehosctl(~w(upgrade --mail-from team@example.com), opts) ==
               {0,
                moved(
                  "0.7.0",
                  "0.10.0",
                  "Console   https://ehos.acme.example.org\n" <>
                    "Mail      from team@example.com through smtp.example.com:587 as ehos"
                ), ""}

      assert said() == [
               {:server,
                install(opts, "trial", "0.10.0", mail: %{@mail | "from" => "team@example.com"})}
             ]

      runs(recorded("0.7.0"), %{mail: @mail})

      assert ehosctl(~w(upgrade --no-mail), opts) ==
               {0, moved("0.7.0", "0.10.0", @console_alone), ""}

      assert said() == [{:server, install(opts, "trial", "0.10.0")}]
    end

    test "without a user, warns of it, and the upgrade goes on", %{opts: opts} do
      runs(recorded("0.7.0"), %{mail: @no_user})

      assert ehosctl(~w(upgrade), opts) ==
               {0,
                moved(
                  "0.7.0",
                  "0.10.0",
                  "Console   https://ehos.acme.example.org\n" <>
                    "Mail      from ehos@example.com through smtp.example.com:587"
                ), @no_user_warning}

      assert said() == [{:server, install(opts, "trial", "0.10.0", mail: @no_user)}]

      # With a user, nothing is said.
      runs(recorded("0.7.0"), %{mail: @mail})

      assert ehosctl(~w(upgrade), opts) ==
               {0,
                moved(
                  "0.7.0",
                  "0.10.0",
                  "Console   https://ehos.acme.example.org\n" <>
                    "Mail      from ehos@example.com through smtp.example.com:587 as ehos"
                ), ""}

      assert said() == [{:server, install(opts, "trial", "0.10.0", mail: @mail)}]
    end

    # A user EHOS runs with, cleared by `--smtp-username ""`: the warning comes through progress,
    # before the install, and the user is gone.
    test "with its kept user cleared, warns of it, and installs it without one", %{opts: opts} do
      runs(recorded("0.7.0"), %{mail: @mail})
      Process.put({Platform, :on_stderr}, true)

      assert ehosctl(["upgrade", "--smtp-username", ""], opts) ==
               {0,
                moved(
                  "0.7.0",
                  "0.10.0",
                  "Console   https://ehos.acme.example.org\n" <>
                    "Mail      from ehos@example.com through smtp.example.com:587"
                ), @no_user_warning <> "==> [installed]\n"}

      assert said() == [{:server, install(opts, "trial", "0.10.0", mail: @no_user)}]
    end

    test "given to the version that runs, names it in the command that installs it",
         %{opts: opts} do
      runs(recorded("0.10.0"))

      assert ehosctl(~w(upgrade --smtp-host smtp.example.com --mail-from ehos@example.com), opts) ==
               {0,
                already("0.10.0", " --mail-from ehos@example.com --smtp-host smtp.example.com"),
                not_applied("the mail settings")}

      assert said() == []

      runs(recorded("0.10.0"))
      stub_env(Map.put(@env, "SMTP_PASSWORD", "pw"))

      argv = [
        "upgrade",
        "--smtp-host",
        "smtp.example.com",
        "--smtp-username",
        "ehos",
        "--mail-from",
        "o'brien@example.com"
      ]

      # Quoted as a POSIX shell reads it, so the command can be pasted.
      assert ehosctl(argv, opts) ==
               {0,
                already(
                  "0.10.0",
                  ~S( --mail-from 'o'\''brien@example.com') <>
                    " --smtp-host smtp.example.com --smtp-username ehos"
                ), not_applied("the mail settings") <> "! ehosctl did not write SMTP_PASSWORD.\n"}

      # On the version that runs, the answer is the install command, not a refusal it would make.
      runs(recorded("0.10.0"), %{mail: @mail})
      stub_env(Map.delete(@env, "SMTP_PASSWORD"))

      assert ehosctl(~w(upgrade --smtp-username bob), opts) ==
               {0, already("0.10.0", " --smtp-username bob"), not_applied("the mail settings")}

      assert said() == []
    end
  end

  # What `upgrade` says on the version `version` that runs: nothing changed, and the command that
  # installs it again with `options`.
  defp already(version, options \\ ""),
    do:
      "· trial runs EHOS #{version} already. ehosctl changed nothing.\n\nNext:\n" <>
        "  ehosctl install --installation trial --version #{version}#{options}\n"

  # The warning of the settings `what` given to the version that runs, which it did not apply.
  defp not_applied(what),
    do:
      "! ehosctl did not apply #{what}.\n" <>
        "  To apply them, install the version that runs again, with the command under Next.\n"

  # The questions asked and the installs run, in the order they came, each install with what it
  # was given but its progress, a function.
  defp said do
    receive do
      {:asked, question} -> [{:asked, question} | said()]
      {:server, server} -> [{:server, Keyword.delete(server, :progress)} | said()]
      {:compared, opts} -> [{:compared, opts} | said()]
    after
      0 -> []
    end
  end

  # Asks on stderr too, so a test sees where the question came among the warnings.
  defp mock_asked_on_stderr do
    test_pid = self()

    stub(Ehosctl.TerminalMock, :gets, fn question ->
      send(test_pid, {:asked, question})
      IO.write(:stderr, "[asked]\n")
      "y\n"
    end)
  end

  # eh-os D-155, ehos-tools#853: Helm would otherwise empty the list on the upgrade.
  describe "upgrade's allowed domains" do
    setup %{github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.27.0", %{"migrates" => false}),
        release("0.26.0", %{"migrates" => false})
      ])

      :ok
    end

    test "keeps the domains the running EHOS allows", %{opts: opts} do
      runs(recorded("0.26.0"), %{allowed_domains: ["client.example"]})

      assert {0, moved, ""} = ehosctl(~w(upgrade), opts)
      refute moved =~ "Domains"

      assert said() == [
               {:server, install(opts, "trial", "0.27.0", allowed_domains: ["client.example"])}
             ]
    end

    # ehos-tools#902: `install` refuses another version than the one that runs.
    test "replaces the list with the domains given, or empties it", %{opts: opts} do
      runs(recorded("0.26.0"), %{allowed_domains: ["legacy.example"]})

      assert {0, moved, ""} =
               ehosctl(
                 ~w(upgrade --allowed-domain client.example --allowed-domain other.example),
                 opts
               )

      assert moved =~
               "\nDomains   client.example and other.example, and the names under them, and " <>
                 "no other domain\n"

      assert said() == [
               {:server,
                install(opts, "trial", "0.27.0",
                  allowed_domains: ["client.example", "other.example"]
                )}
             ]

      runs(recorded("0.26.0"), %{allowed_domains: ["client.example"]})
      assert {0, moved, ""} = ehosctl(~w(upgrade --no-allowed-domains), opts)
      assert moved =~ "\nDomains   none: a person can map no domain of your company\n"
      assert said() == [{:server, install(opts, "trial", "0.27.0", allowed_domains: [])}]
    end

    test "given to the version that runs, names them in the command that installs them",
         %{opts: opts} do
      runs(recorded("0.27.0"), %{allowed_domains: ["client.example"]})

      assert ehosctl(~w(upgrade --allowed-domain other.example), opts) ==
               {0, already("0.27.0", " --allowed-domain other.example"),
                not_applied("the allowed domains")}

      assert said() == []

      # Quoted as a shell word, so the command runs as given.
      assert {0, text, _not_applied} = ehosctl(["upgrade", "--allowed-domain", "a b"], opts)
      assert text =~ "--allowed-domain 'a b'\n"
    end

    # eh-os D-229: the uncapped addresses, as the allowed domains.
    test "given the uncapped addresses on the version that runs, names them in the command that installs them",
         %{opts: opts} do
      runs(recorded("0.27.0"))

      assert ehosctl(~w(upgrade --ingress-uncapped 203.0.113.7), opts) ==
               {0, already("0.27.0", " --ingress-uncapped 203.0.113.7"),
                not_applied("the uncapped addresses")}

      assert ehosctl(~w(upgrade --no-ingress-uncapped), opts) ==
               {0, already("0.27.0", " --no-ingress-uncapped"),
                not_applied("the uncapped addresses")}

      assert said() == []
    end

    test "refuses an uncapped address that is not IPv4 before it reads the installation",
         %{opts: opts} do
      runs(recorded("0.26.0"))

      assert ehosctl(~w(upgrade --ingress-uncapped proxy.example), opts) ==
               {2, "",
                "ehosctl: \"proxy.example\" is not an IPv4 address or range. Give an address, " <>
                  "such as 203.0.113.7, or a range in CIDR notation, such as 198.51.100.0/24. " <>
                  "Nothing was changed\n"}

      assert said() == []
    end

    test "gives the uncapped addresses to the platform", %{opts: opts} do
      runs(recorded("0.26.0"))

      assert {0, _moved, ""} = ehosctl(~w(upgrade --ingress-uncapped 203.0.113.7), opts)

      assert said() == [
               {:server, install(opts, "trial", "0.27.0", ingress_uncapped: ["203.0.113.7"])}
             ]
    end
  end

  # eh-os D-55, ehos-tools#1646: Helm would otherwise leave EHOS's own prefix alone, and an
  # application from another registry could no longer start.
  describe "upgrade's image prefixes" do
    setup %{github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.27.0", %{"migrates" => false}),
        release("0.26.0", %{"migrates" => false})
      ])

      :ok
    end

    test "keeps the prefixes the running EHOS allows", %{opts: opts} do
      runs(recorded("0.26.0"), %{allowed_image_prefixes: ["ghcr.io/demo-org/"]})

      assert {0, moved, ""} = ehosctl(~w(upgrade), opts)
      refute moved =~ "Images"

      assert said() == [
               {:server,
                install(opts, "trial", "0.27.0", allowed_image_prefixes: ["ghcr.io/demo-org/"])}
             ]
    end

    # Helm has no compare-and-set: the platform reads the history again just before it writes.
    test "gives the platform the mark of the release it read", %{opts: opts} do
      read = %{revision: 3, status: "deployed", updated: "2026-12-15T09:00:00+00:00"}
      runs(recorded("0.26.0"), %{mark: read})

      assert {0, _moved, ""} = ehosctl(~w(upgrade), opts)
      assert said() == [{:server, install(opts, "trial", "0.27.0", expected_mark: read)}]
    end

    test "replaces the list with the prefixes given, or sets it back to EHOS's own", %{
      opts: opts
    } do
      runs(recorded("0.26.0"), %{allowed_image_prefixes: ["ghcr.io/legacy-org/"]})

      assert {0, moved, ""} =
               ehosctl(~w(upgrade --allowed-image-prefix ghcr.io/demo-org/), opts)

      assert moved =~
               "\nImages    from ghcr.io/empoweredhouse/ and ghcr.io/demo-org/, and from no " <>
                 "other prefix\n"

      assert said() == [
               {:server,
                install(opts, "trial", "0.27.0", allowed_image_prefixes: ["ghcr.io/demo-org/"])}
             ]

      runs(recorded("0.26.0"), %{allowed_image_prefixes: ["ghcr.io/demo-org/"]})
      assert {0, moved, ""} = ehosctl(~w(upgrade --no-allowed-image-prefixes), opts)
      assert moved =~ "\nImages    from ghcr.io/empoweredhouse/, and from no other prefix\n"
      assert said() == [{:server, install(opts, "trial", "0.27.0")}]
    end

    # Two administrators at once: the prefix the other removed while this one waited would come back.
    test "writes nothing when another command moved the release since it read it", %{opts: opts} do
      runs(recorded("0.26.0"), %{allowed_image_prefixes: ["ghcr.io/demo-org/"]})
      {:ok, installed} = Process.get({Platform, :installed})

      Process.put(
        {Platform, :installed_again},
        {:ok, %{installed | mark: @moved, allowed_image_prefixes: nil}}
      )

      assert {1, _moved, stderr} = ehosctl(~w(upgrade), opts)

      assert stderr ==
               "ehosctl: The Helm release of EHOS on trial changed while ehosctl waited: " <>
                 "another command installed or upgraded it. ehosctl wrote nothing. Run this " <>
                 "command again.\n"

      assert said() == []
    end

    test "given to the version that runs, names them in the command that installs them",
         %{opts: opts} do
      runs(recorded("0.27.0"))

      assert ehosctl(~w(upgrade --allowed-image-prefix ghcr.io/demo-org/), opts) ==
               {0, already("0.27.0", " --allowed-image-prefix ghcr.io/demo-org/"),
                not_applied("the image prefixes")}

      assert said() == []
    end

    test "takes out the prefix --remove-allowed-image-prefix gives, and says the list it leaves",
         %{opts: opts} do
      runs(recorded("0.26.0"), %{
        allowed_image_prefixes: ["ghcr.io/legacy-org/", "ghcr.io/demo-org/"]
      })

      assert {0, moved, ""} =
               ehosctl(~w(upgrade --remove-allowed-image-prefix ghcr.io/legacy-org/), opts)

      assert moved =~
               "\nImages    from ghcr.io/empoweredhouse/ and ghcr.io/demo-org/, and from no " <>
                 "other prefix\n"

      assert said() == [
               {:server,
                install(opts, "trial", "0.27.0", allowed_image_prefixes: ["ghcr.io/demo-org/"])}
             ]
    end

    test "given --remove-allowed-image-prefix on the version that runs, names it in the command that installs it",
         %{opts: opts} do
      runs(recorded("0.27.0"), %{allowed_image_prefixes: ["ghcr.io/legacy-org/"]})

      assert ehosctl(~w(upgrade --remove-allowed-image-prefix ghcr.io/legacy-org/), opts) ==
               {0, already("0.27.0", " --remove-allowed-image-prefix ghcr.io/legacy-org/"),
                not_applied("the image prefixes")}

      assert said() == []
    end

    # Before the cluster is read or a GitHub App is registered.
    test "refuses a prefix that is not a registry and a path ending in a slash", %{opts: opts} do
      runs(recorded("0.26.0"))

      assert ehosctl(~w(upgrade --allowed-image-prefix ghcr.io/*/), opts) ==
               {2, "",
                "ehosctl: \"ghcr.io/*/\" is not an image prefix that can be allowed. Give a " <>
                  "registry host and a path, in lowercase, ending in a slash, such as " <>
                  "ghcr.io/client-org/. The host has a dot or a port, or is localhost. A prefix " <>
                  "has no wildcard and at most 200 characters. Nothing was changed\n"}

      assert said() == []
    end
  end

  # eh-os D-170, T-29: Helm would otherwise drop the list on the upgrade.
  describe "upgrade's databases outside the installation" do
    setup %{github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.31.0", %{"migrates" => false}),
        release("0.30.0", %{"migrates" => false}),
        release("0.29.0", %{"migrates" => false})
      ])

      :ok
    end

    test "writes the list of the running EHOS and its development flag again", %{opts: opts} do
      runs(recorded("0.30.0"), %{
        external_databases: [@external],
        external_under_development: true
      })

      assert {0, _moved, ""} = ehosctl(~w(upgrade), opts)

      assert said() == [
               {:server,
                install(opts, "trial", "0.31.0",
                  external_databases: [@external],
                  external_under_development: true
                )}
             ]
    end

    test "refuses a move to an EHOS before 0.30.0 while the running EHOS lists a database", %{
      opts: opts
    } do
      runs(recorded("0.30.0"), %{
        external_databases: [@external, %{@external | "name" => "audit"}],
        external_under_development: true
      })

      assert ehosctl(~w(upgrade --to 0.29.0 --allow-downgrade --yes), opts) ==
               {2, "",
                "ehosctl: EHOS 0.29.0 cannot use a database outside the installation, and the " <>
                  "EHOS that runs uses ledger and audit. Databases outside the installation " <>
                  "start in 0.30.0. Install 0.30.0 or later. ehosctl changed nothing.\n"}

      assert said() == []
    end

    test "names each database it refuses for as a name, never as raw text", %{opts: opts} do
      runs(recorded("0.30.0"), %{external_databases: [%{@external | "name" => "led\e[2Jger"}]})

      assert {2, "", stderr} = ehosctl(~w(upgrade --to 0.29.0 --allow-downgrade --yes), opts)
      refute stderr =~ "\e"
      assert stderr =~ ~S(uses "led\e[2Jger".)
    end

    test "sends no list to an EHOS before 0.30.0 when the running EHOS lists none", %{
      opts: opts
    } do
      runs(recorded("0.5.0"), %{external_under_development: false})

      assert {0, _moved, ""} = ehosctl(~w(upgrade --to 0.29.0), opts)
      assert said() == [{:server, install(opts, "trial", "0.29.0")}]
    end

    test "says each database it leaves out of the list before it installs", %{opts: opts} do
      warning =
        {"The install leaves out the database outside the installation other.",
         "It keeps its managing role in the Secret other-admin, and the installer keeps only " <>
           "ehos-external-other."}

      runs(recorded("0.30.0"), %{warnings: [warning]})
      Process.put({Platform, :on_stderr}, true)

      assert {0, _moved, stderr} = ehosctl(~w(upgrade), opts)

      assert stderr ==
               "! #{elem(warning, 0)}\n  #{elem(warning, 1)}\n==> [installed]\n"
    end
  end

  # eh-os D-240: an EHOS before 0.43.0 binds no sign-in to a database outside the installation.
  describe "upgrade's move below the channel binding" do
    setup %{github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.43.0", %{"migrates" => false}),
        release("0.42.0", %{"migrates" => false}),
        release("0.41.0", %{"migrates" => false})
      ])

      Process.put({Platform, :on_stderr}, true)
      :ok
    end

    test "says before the move that it binds no sign-in, and which lowered value it keeps", %{
      opts: opts
    } do
      listed = [
        Map.put(@external, "channelBinding", "prefer"),
        %{@external | "name" => "audit"} |> Map.put("channelBinding", "require"),
        %{@external | "name" => "orders"}
      ]

      runs(recorded("0.43.0"), %{external_databases: listed, external_under_development: false})

      assert {0, _moved, stderr} =
               ehosctl(~w(upgrade --to 0.42.0 --allow-downgrade --yes), opts)

      assert stderr ==
               "! EHOS 0.42.0 binds no sign-in to a database outside the installation to TLS.\n" <>
                 "  Its Jobs, and the applications bound to ledger, audit and orders, sign in " <>
                 "to them without channel binding. A person on the path with a certificate " <>
                 "from the CA of an entry can take the passwords of the managing role and of " <>
                 "the applications' roles.\n" <>
                 "  The move keeps the channelBinding of ledger (prefer), and EHOS 0.43.0 or " <>
                 "later applies it again.\n" <>
                 "  Upgrade to 0.43.0 or later as soon as you can.\n" <>
                 "==> [installed]\n"

      assert said() == [
               {:server,
                install(opts, "trial", "0.42.0",
                  external_databases: listed,
                  external_under_development: false
                )}
             ]
    end

    test "says it with no list of values when every database requires the binding", %{
      opts: opts
    } do
      runs(recorded("0.43.0"), %{
        external_databases: [@external],
        external_under_development: false
      })

      assert {0, _moved, stderr} =
               ehosctl(~w(upgrade --to 0.42.0 --allow-downgrade --yes), opts)

      assert stderr ==
               "! EHOS 0.42.0 binds no sign-in to a database outside the installation to TLS.\n" <>
                 "  Its Jobs, and the applications bound to ledger, sign in to them without " <>
                 "channel binding. A person on the path with a certificate from the CA of an " <>
                 "entry can take the passwords of the managing role and of the applications' " <>
                 "roles.\n" <>
                 "  Upgrade to 0.43.0 or later as soon as you can.\n" <>
                 "==> [installed]\n"
    end

    test "says nothing on a move to 0.43.0, or from an EHOS that binds none already", %{
      opts: opts
    } do
      runs(recorded("0.42.0"), %{
        external_databases: [@external],
        external_under_development: false
      })

      assert {0, _moved, "==> [installed]\n"} = ehosctl(~w(upgrade --to 0.43.0), opts)

      runs(recorded("0.41.0"), %{
        external_databases: [@external],
        external_under_development: false
      })

      assert {0, _moved, "==> [installed]\n"} = ehosctl(~w(upgrade --to 0.42.0), opts)
    end
  end

  # eh-os D-222: the GitHub App through which each person links a GitHub account.
  describe "upgrade's GitHub App" do
    setup %{github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.41.0", %{"migrates" => true}),
        release("0.40.0", %{"migrates" => false}),
        release("0.39.0", %{"migrates" => false})
      ])

      :ok
    end

    @registered %{
      "name" => "EHOS trial a1b2c3",
      "html_url" => "https://github.com/apps/ehos-trial-a1b2c3",
      "owner" => "acme-corp",
      "client_id" => "Iv23liAbC",
      "client_secret" => "the-client-secret"
    }

    test "is registered with --github-app once the move is confirmed, and goes to the install",
         %{opts: opts} do
      runs(recorded("0.39.0"))

      expect(Ehosctl.GitHubAppMock, :register, fn request ->
        assert request == %{installation: "trial", host: @host, owner: nil}
        {:ok, @registered}
      end)

      assert {0, stdout, ""} = ehosctl(~w(upgrade --to 0.40.0 --github-app --yes), opts)

      assert stdout =~
               "GitHub App   ehosctl registers a new one on GitHub, in the browser, and EHOS " <>
                 "uses it to link GitHub accounts\n"

      assert stdout =~
               "People link their GitHub accounts through the GitHub App EHOS trial a1b2c3: " <>
                 "https://github.com/apps/ehos-trial-a1b2c3\n"

      assert said() == [
               {:server,
                install(opts, "trial", "0.40.0",
                  github_app: %{
                    "client_id" => "Iv23liAbC",
                    "client_secret" => "the-client-secret"
                  }
                )}
             ]
    end

    # T-58: the Lease is taken before GitHub is asked, so a run refused at it leaves no app.
    test "registers no app when another install holds the installation's Lease", %{opts: opts} do
      runs(recorded("0.39.0"))

      stub(Ehosctl.ClusterLeaseMock, :read, fn _platform ->
        {:ok,
         %{holder: "abc other@desk", renewed: DateTime.utc_now(), duration: 120, version: "3"}}
      end)

      assert {3, _stdout, stderr} = ehosctl(~w(upgrade --to 0.40.0 --github-app --yes), opts)

      assert stderr =~
               "Another ehosctl command runs on trial: abc other@desk holds the installation's Lease"

      assert said() == []
    end

    # The settings it keeps were read before the browser: another command's change would be lost.
    test "installs nothing when the release moved while GitHub registered the app, and names it",
         %{opts: opts} do
      runs(recorded("0.39.0"))

      expect(Ehosctl.GitHubAppMock, :register, fn _request ->
        {:ok, installed} = Process.get({Platform, :installed})
        Process.put({Platform, :installed_again}, {:ok, %{installed | mark: @moved}})
        {:ok, @registered}
      end)

      assert {1, _moved, stderr} = ehosctl(~w(upgrade --to 0.40.0 --github-app --yes), opts)

      assert stderr ==
               "ehosctl: The Helm release of EHOS on trial changed while ehosctl waited: " <>
                 "another command installed or upgraded it. ehosctl wrote nothing. Delete the " <>
                 "GitHub App EHOS trial a1b2c3 on GitHub: " <>
                 "https://github.com/apps/ehos-trial-a1b2c3. Then run this command again.\n"

      assert said() == []
    end

    test "registers nothing when the move is not confirmed", %{opts: opts} do
      runs(recorded("0.40.0"))

      assert {0, stdout, ""} = ehosctl(~w(upgrade --github-app), opts)
      assert stdout =~ "· ehosctl changed nothing.\n"
      assert said() == [asked: migrates("0.41.0", "0.41.0")]
    end

    test "is kept from the running EHOS", %{opts: opts} do
      runs(recorded("0.40.0"), %{github_app: "Iv23liAbC"})
      stub_env(Map.put(@env, "GITHUB_APP_CLIENT_SECRET", "rotated"))

      assert {0, _moved, ""} = ehosctl(~w(upgrade --yes), opts)

      assert said() == [
               {:server,
                install(opts, "trial", "0.41.0",
                  github_app: %{"client_id" => "Iv23liAbC", "client_secret" => "rotated"}
                )}
             ]
    end

    # ehos-tools T-58: asked before the installation's Lease, so an open question holds nothing.
    test "asks whether to replace the running EHOS's app before the Lease, and registers none at a no",
         %{opts: opts} do
      runs(recorded("0.40.0"), %{github_app: "Iv23liAbC"})
      test = self()

      stub(Ehosctl.TerminalMock, :gets, fn question ->
        send(test, {:asked, question})
        if question =~ "GitHub App already", do: "n\n", else: "y\n"
      end)

      stub(Ehosctl.ClusterLeaseMock, :read, fn _platform ->
        send(test, :lease_read)
        {:ok, nil}
      end)

      assert {0, stdout, ""} = ehosctl(~w(upgrade --github-app), opts)
      assert stdout =~ "· ehosctl changed nothing.\n"

      assert [asked: _move, asked: replace] = said()

      assert replace ==
               "EHOS on trial has a GitHub App already. The new app replaces it, and the GitHub " <>
                 "accounts that people linked stay linked. The old app stays on GitHub until " <>
                 "you delete it. Register a new GitHub App? [y/N] "

      refute_received :lease_read
    end

    test "refuses a move to an EHOS before 0.40.0 while the running EHOS has one", %{opts: opts} do
      runs(recorded("0.40.0"), %{github_app: "Iv23liAbC"})

      assert ehosctl(~w(upgrade --to 0.39.0 --allow-downgrade --yes), opts) ==
               {2, "",
                "ehosctl: EHOS on this server has a GitHub App, and EHOS 0.39.0 cannot use it: " <>
                  "no one could link a GitHub account. Install 0.40.0 or later. ehosctl changed " <>
                  "nothing.\n"}

      assert said() == []
    end

    test "given to the version that runs, names it in the command that installs it",
         %{opts: opts} do
      runs(recorded("0.40.0"))
      stub_env(Map.put(@env, "GITHUB_APP_CLIENT_SECRET", "rotated"))

      assert ehosctl(
               ~w(upgrade --to 0.40.0 --github-app --github-app-owner EmpoweredHouse),
               opts
             ) ==
               {0, already("0.40.0", " --github-app --github-app-owner EmpoweredHouse"),
                not_applied("the GitHub App") <>
                  "! ehosctl did not write GITHUB_APP_CLIENT_SECRET.\n"}

      assert said() == []
    end
  end

  # eh-os D-257: Helm reuses no value of the release, and a chart without the name makes another key,
  # with which EHOS refuses every code from an app.
  test "upgrade keeps the Secret the installation names for the key of second factors",
       %{opts: opts, github: github} do
    FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
      release("0.49.0", %{"migrates" => false}),
      release("0.48.0", %{"migrates" => false})
    ])

    runs(recorded("0.48.0"), %{second_factor_key_secret: "ehos-second-factor-key-restored"})

    assert {0, _moved, ""} = ehosctl(~w(upgrade --yes), opts)

    assert said() == [
             {:server,
              install(opts, "trial", "0.49.0",
                second_factor_key_secret: "ehos-second-factor-key-restored"
              )}
           ]
  end

  # ehos-tools#1804: with another key or id, OpenBao cannot read its data.
  test "upgrade keeps the other Secrets of the installation's own", %{opts: opts, github: github} do
    FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
      release("0.49.0", %{"migrates" => false}),
      release("0.48.0", %{"migrates" => false})
    ])

    own = %{
      "secrets.seal.existingSecret" => "office-seal",
      "secrets.seal.currentKeyId" => "ehos-2"
    }

    runs(recorded("0.48.0"), %{own_secrets: own})

    assert {0, _moved, ""} = ehosctl(~w(upgrade --yes), opts)
    assert said() == [{:server, install(opts, "trial", "0.49.0", own_secrets: own)}]
  end

  # ehos-tools#1812: dropped, EHOS would start on the new, empty database its chart makes.
  test "upgrade refuses a governance database of the installation's own, and changes nothing",
       %{opts: opts, github: github} do
    FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
      release("0.49.0", %{"migrates" => false}),
      release("0.48.0", %{"migrates" => false})
    ])

    own = ["governance.database.cloudnativepg.enabled", "governance.database.secretName"]
    runs(recorded("0.48.0"), %{own_database: own})

    assert ehosctl(~w(upgrade --yes), opts) ==
             {2, "",
              "ehosctl: The Helm release ehos sets up EHOS's database with values that ehosctl " <>
                "cannot keep: governance.database.cloudnativepg.enabled and " <>
                "governance.database.secretName. ehosctl changed nothing.\n  Without them, EHOS " <>
                "would use the database and the password that its chart makes. That database " <>
                "can be new and empty.\nWhat to do:\n  If EHOS uses a database or a password of " <>
                "your own, make this change with Helm, and give the chart every value that the " <>
                "release has now. Helm can put a value that you leave out back to its default, " <>
                "such as the name of the Secret of a key. For another version of EHOS, give " <>
                "image.digest of that version, and leave out installed, which names the old " <>
                "version. If EHOS already uses the database and " <>
                "the password that its chart makes, remove these values alone with Helm, and " <>
                "keep every other value. Then run this command again. Helm moves no data from " <>
                "one database to another.\n"}

    assert said() == []
  end

  # eh-os D-237: the chart allows the images of the organization that owns the GitHub App.
  describe "upgrade's GitHub App owner" do
    setup %{github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.43.0", %{"migrates" => false}),
        release("0.42.0", %{"migrates" => false}),
        release("0.41.0", %{"migrates" => false})
      ])

      :ok
    end

    test "is kept from the running EHOS", %{opts: opts} do
      runs(recorded("0.42.0"), %{github_app: "Iv23liAbC", github_app_owner: "Client-Org"})

      assert ehosctl(~w(upgrade --yes), opts) ==
               {0,
                "trial runs EHOS 0.42.0. ehosctl moves it to 0.43.0.\n" <>
                  "Console   https://ehos.acme.example.org\n" <>
                  "Mail      none: EHOS sends no mail\n\n" <>
                  notes("0.43.0") <> running_at(), ""}

      assert said() == [
               {:server,
                install(opts, "trial", "0.43.0",
                  github_app: %{"client_id" => "Iv23liAbC", "owner" => "Client-Org"}
                )}
             ]
    end

    test "is named among the image prefixes the options give", %{opts: opts} do
      runs(recorded("0.42.0"), %{github_app: "Iv23liAbC", github_app_owner: "Client-Org"})

      assert ehosctl(~w(upgrade --allowed-image-prefix registry.example/team/ --yes), opts) ==
               {0,
                "trial runs EHOS 0.42.0. ehosctl moves it to 0.43.0.\n" <>
                  "Console   https://ehos.acme.example.org\n" <>
                  "Mail      none: EHOS sends no mail\n" <>
                  "Images    from ghcr.io/empoweredhouse/, registry.example/team/ and " <>
                  "ghcr.io/client-org/, and from no other prefix\n\n" <>
                  notes("0.43.0") <> running_at(), ""}
    end

    # The chart of 0.41.0 ignores the owner: without the prefix, its images would stop running.
    test "moves into the allowed image prefixes on a move to an EHOS before 0.42.0, said before the question",
         %{opts: opts} do
      runs(recorded("0.42.0"), %{github_app: "Iv23liAbC", github_app_owner: "Client-Org"})

      assert ehosctl(~w(upgrade --to 0.41.0 --allow-downgrade --yes), opts) ==
               {0,
                "trial runs EHOS 0.42.0. ehosctl moves it down to 0.41.0.\n" <>
                  "Console   https://ehos.acme.example.org\n" <>
                  "Mail      none: EHOS sends no mail\n" <>
                  "Images    ehosctl keeps ghcr.io/client-org/ allowed, which the owner of " <>
                  "the GitHub App allowed until now\n\n" <>
                  notes("0.42.0") <>
                  running_at() <>
                  "\nThe images under ghcr.io/client-org/ stay allowed: ehosctl added the " <>
                  "prefix to the allowed image prefixes, so that applications that use them " <>
                  "keep running. When no application uses them, remove the prefix with " <>
                  "`ehosctl install --installation trial --version 0.41.0 " <>
                  "--remove-allowed-image-prefix ghcr.io/client-org/`.\n", ""}

      assert said() == [
               {:server,
                install(opts, "trial", "0.41.0",
                  github_app: %{"client_id" => "Iv23liAbC"},
                  allowed_image_prefixes: ["ghcr.io/client-org/"]
                )}
             ]
    end

    test "said not to be given to an EHOS before 0.42.0 before the question", %{opts: opts} do
      runs(recorded("0.42.0"))

      expect(Ehosctl.GitHubAppMock, :register, fn _request ->
        {:ok,
         %{
           "name" => "EHOS trial a1b2c3",
           "html_url" => "https://github.com/apps/ehos-trial-a1b2c3",
           "owner" => "Client-Org",
           "client_id" => "Iv23liAbC",
           "client_secret" => "the-client-secret"
         }}
      end)

      assert {0, stdout, ""} =
               ehosctl(
                 ~w(upgrade --to 0.41.0 --allow-downgrade --github-app --github-app-owner Client-Org --yes),
                 opts
               )

      assert stdout ==
               "trial runs EHOS 0.42.0. ehosctl moves it down to 0.41.0.\n" <>
                 "Console      https://ehos.acme.example.org\n" <>
                 "Mail         none: EHOS sends no mail\n" <>
                 "Images       EHOS 0.41.0 does not allow the images under " <>
                 "ghcr.io/client-org/ of the organization that owns the GitHub App\n" <>
                 "GitHub App   ehosctl registers a new one on GitHub, in the browser, and " <>
                 "EHOS uses it to link GitHub accounts\n\n" <>
                 notes("0.42.0") <>
                 running_at() <>
                 "\nPeople link their GitHub accounts through the GitHub App EHOS trial " <>
                 "a1b2c3: https://github.com/apps/ehos-trial-a1b2c3\n" <>
                 "EHOS 0.41.0 does not allow the images under ghcr.io/client-org/. EHOS 0.42.0 " <>
                 "or later allows the images of the organization that owns the GitHub App. To " <>
                 "allow them now, give `--allowed-image-prefix ghcr.io/client-org/`.\n"
    end
  end

  # The notes of `version` as the setup's releases give them, and what an install says after.
  defp notes(version),
    do:
      "The notes of ehos #{version}, 9 October 2026, 12:00 UTC, at " <>
        "https://github.com/EmpoweredHouse/eh-os/releases/tag/v#{version}:\n" <>
        "  What #{version} changed.\n\n"

  defp running_at,
    do:
      "\u2713 EHOS is running at https://ehos.acme.example.org.\n\n" <>
        "Next:\n  ehosctl login --installation trial\n"

  defp runs(running, fields \\ %{}),
    do:
      Process.put(
        {Platform, :installed},
        {:ok,
         Map.merge(
           %{
             running: running,
             digest: nil,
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

  # What `EhosPlatform.Install` is given to install `version` on `name`, as the setup's servers
  # and options leave it, with `fields` in place of what they would be.
  defp install(opts, name, version, fields \\ []) do
    Enum.reduce(
      fields,
      [
        name: name,
        home: opts[:home],
        runner: Ehosctl.PlatformRunner,
        server_command: "ehosctl server",
        release_option: "--version",
        name_option: "--installation",
        name_in_commands: true,
        source: %EhosPlatform.Source{chart: {:oci, chart(version)}, modules: nil},
        digest: digest(version),
        installed: recorded(version),
        host: @host,
        sign_in: nil,
        four_eyes: nil,
        mail: nil,
        allowed_domains: nil,
        allowed_image_prefixes: nil,
        ingress_uncapped: nil,
        external_databases: nil,
        external_under_development: nil,
        second_factor_key_secret: nil,
        own_secrets: %{},
        ei: nil,
        smtp_password: nil,
        github_app: nil,
        token: "ghp_token",
        username: nil,
        passphrase: nil,
        switch_traefik: false,
        public_certificates: false,
        skip_port_53_check: false,
        ssh_key: nil,
        expected_mark: nil
      ],
      fn {key, value}, install -> Keyword.replace!(install, key, value) end
    )
  end

  # The question asked before a move to `target` past `version`, which migrates.
  defp migrates(version, target, name \\ "trial"),
    do:
      "EHOS #{version} changes the governance database, or does not say if it does. " <>
        "After a change, you cannot go back. " <> backup(name) <> " Move to #{target}? [y/N] "

  defp unrecorded(target),
    do:
      "The move to #{target} can change the governance database. After a change, you cannot " <>
        "go back. " <> backup() <> " Continue? [y/N] "

  defp backup(name \\ "trial"),
    do:
      "EHOS keeps no backup of that database. To write a copy of it first, answer no and run " <>
        "`ehosctl server backup --installation #{name}`. No ehosctl command puts a copy back."

  defp not_recorded(why),
    do:
      "ehosctl: trial runs an EHOS whose version nobody recorded, and #{why}. So ehosctl " <>
        "cannot tell if 0.7.0 is newer: the EHOS that runs can be a build of a later commit. " <>
        "Give --allow-unrecorded to move it to 0.7.0 anyway. ehosctl changed nothing.\n"

  # A release's notes as `upgrade` prints them.
  defp note(version, body \\ nil) do
    indented =
      (body || "What #{version} changed.")
      |> String.split("\n")
      |> Enum.map_join("\n", &if(&1 == "", do: "", else: "  " <> &1))

    "The notes of ehos #{version}, 9 October 2026, 12:00 UTC, at " <>
      "https://github.com/EmpoweredHouse/eh-os/releases/tag/v#{version}:\n" <> indented
  end

  # What a move of trial from `from` to `to` prints, with one release on the way, `said` about
  # what it keeps.
  defp moved(from, to, said) do
    """
    trial runs EHOS #{from}. ehosctl moves it to #{to}.
    #{said}

    #{note(to)}

    """ <> @installed_trial
  end

  defp image(version), do: "ghcr.io/empoweredhouse/ehos@" <> digest(version)
  defp digest(version), do: "sha256:" <> String.duplicate(hex(version), 64)
  defp hex("0.7.0"), do: "7"
  defp hex("0.6.0"), do: "6"
  defp hex("0.5.0"), do: "5"
  defp hex(_other), do: "0"

  defp chart(version),
    do: "oci://ghcr.io/empoweredhouse/charts/ehos@sha256:" <> String.duplicate(hex(version), 64)

  defp release(version, fields) do
    described =
      Map.merge(
        %{
          "schema" => "ehos.release/v1",
          "component" => "ehos",
          "version" => version,
          "image" => image(version),
          "chart" => chart(version)
        },
        fields
      )

    {"v#{version}",
     %{"assets" => %{"release.json" => described}, "body" => "What #{version} changed."}}
  end

  defp recorded(version),
    do: %{"version" => version, "image" => image(version), "chart" => chart(version)}
end
