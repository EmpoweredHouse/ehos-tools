defmodule Ehosctl.InstallTest do
  # Not async: capture_io(:stderr) captures stderr for every process.
  use Ehosctl.Case, async: false

  doctest Ehosctl.Install

  # The mark of a release another command changed since it was read.
  @moved %{revision: 4, status: "deployed", updated: "2026-12-15T10:00:00+00:00"}

  alias Ehosctl.Config
  alias Ehosctl.FakeGitHub
  alias Ehosctl.FakeHTTP

  @moduletag :tmp_dir

  @env %{"GHCR_TOKEN" => "ghp_token", "EHOS_STATE_PASSPHRASE" => "a passphrase of 16+"}
  @image "ghcr.io/empoweredhouse/ehos@sha256:" <> String.duplicate("b", 64)
  @chart "oci://ghcr.io/empoweredhouse/charts/ehos@sha256:" <> String.duplicate("c", 64)
  @running %{"version" => "0.6.0", "image" => @image, "chart" => @chart}
  @running_0_10 %{"version" => "0.10.0", "image" => @image, "chart" => @chart}
  @smtp ~w(--smtp-host smtp.example.com --smtp-username ehos --mail-from ehos@example.com)
  @mail %{
    "from" => "ehos@example.com",
    "smtp" => %{"host" => "smtp.example.com", "port" => 587, "username" => "ehos"}
  }
  @running_at "✓ EHOS is running at https://ehos.192-0-2-7.sslip.io.\n\nNext:\n"
  @unwritten "ehosctl: EHOS sends mail through settings that ehosctl did not write " <>
               "(governance.mail in its Helm release). Give --smtp-host and --mail-from " <>
               "to replace them, or give --no-mail. ehosctl changed nothing.\n"

  # In place of Run Run `EhosPlatform.Install`: answers what runs as the test puts it, and on an install
  # says what it was asked and writes what the real one leaves beside the installation.
  defmodule Platform do
    @moduledoc false

    def installed(opts) do
      send(self(), {:installed, opts})

      Process.get(
        {__MODULE__, :installed},
        {:ok,
         %{
           running: :none,
           digest: nil,
           host: nil,
           sign_in: nil,
           four_eyes: nil,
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
           revision: nil,
           last: nil
         }}
      )
    end

    def mark(opts) do
      with {:ok, installed} <- installed(opts), do: {:ok, installed.mark}
    end

    def server(opts) do
      send(self(), {:server, Ehosctl.Case.without_held(opts)})

      with %{} = after_install <- Process.get({__MODULE__, :installed_after}),
           {:ok, installed} <- Process.get({__MODULE__, :installed}) do
        Process.put({__MODULE__, :installed}, {:ok, Map.merge(installed, after_install)})
      end

      dir = opts[:home] |> Path.expand() |> Path.join(opts[:name])
      File.mkdir_p!(dir)

      File.write!(
        Path.join(dir, "install.json"),
        Process.get({__MODULE__, :install_json}, ~s({"host":"ehos.192-0-2-7.sslip.io"}))
      )

      File.write!(Path.join(dir, "ca.crt"), Process.get({__MODULE__, :ca}))
      # What a test gives the platform to say, as it goes and at the end.
      for event <- Process.get({__MODULE__, :events}, []), do: opts[:progress].(event)

      Process.get(
        {__MODULE__, :answer},
        {:ok,
         Process.get(
           {__MODULE__, :report},
           %EhosPlatform.Report{outcome: "EHOS is running at https://ehos.192-0-2-7.sslip.io."}
         )}
      )
    end
  end

  setup %{tmp_dir: dir} do
    github = FakeGitHub.start()
    %{cert: der} = :public_key.pkix_test_root_cert(~c"EHOS CA", [])
    Process.put({Platform, :ca}, :public_key.pem_encode([{:Certificate, der, :not_encrypted}]))

    opts =
      [
        install: Platform,
        home: Path.join(dir, "ehos"),
        config_dir: Path.join(dir, "config")
      ]

    stub_env(@env)

    # The servers these tests install on: their state, as `ehosctl server up` leaves it.
    for name <- ~w(trial acme) do
      File.mkdir_p!(Path.join(opts[:home], name))
      File.write!(Path.join([opts[:home], name, "server.tfvars.json"]), "{}")
      File.write!(Path.join([opts[:home], name, "installation.json"]), ~s({"provider": "oci"}))
    end

    FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release("0.6.0"), release("0.5.0")])
    %{github: github, opts: opts}
  end

  describe "install" do
    # T-58: no command installs the chart without the installation's Lease.
    test "install/4 raises without the Lease, and installs nothing", %{opts: opts} do
      assert_raise KeyError, fn -> Ehosctl.Install.install("acme", %{}, nil, opts) end
      refute_received {:server, _opts}
    end

    test "installs the newest release by its digests, records it, and keeps the installation for login",
         %{opts: opts} do
      assert ehosctl(~w(install --installation acme), opts) == {0, installed("acme"), ""}

      assert_received {:installed, installed}
      assert installed == base(opts, "acme")

      # eh-os#823: a server running k3s's Traefik is switched only when asked, over SSH.
      assert_server(opts, %{name: "acme"})

      {:ok, config} = Config.read(opts[:config_dir])

      assert config == %Config{
               current: nil,
               installations: %{
                 "acme" => %{
                   "url" => "https://ehos.192-0-2-7.sslip.io",
                   "ca" => Process.get({Platform, :ca})
                 }
               }
             }
    end

    test "prints what the platform says: its steps and warnings on stderr, its values, and its next commands after the one that signs in",
         %{opts: opts} do
      Process.put({Platform, :events}, [
        {:step, "Installing EHOS and waiting until it is ready"},
        {:warning, "EHOS moved from ehos.192-0-2-7.sslip.io to ehos.acme.example.",
         "Each person must sign in again."}
      ])

      Process.put(
        {Platform, :report},
        %EhosPlatform.Report{
          outcome: "EHOS is running at https://ehos.acme.example.",
          values: [{"Image", "ghcr.io/empoweredhouse/ehos@sha256:abc"}],
          next: ["ehosctl server invite EMAIL --installation acme"],
          secrets: [%EhosPlatform.Secret{kind: :ca_certificate, place: "/h/acme/ca.crt"}]
        }
      )

      assert ehosctl(~w(install --installation acme), opts) ==
               {0,
                """
                ✓ EHOS is running at https://ehos.acme.example.
                  Image   ghcr.io/empoweredhouse/ehos@sha256:abc
                  CA      /h/acme/ca.crt

                Next:
                  ehosctl login --installation acme
                  ehosctl server invite EMAIL --installation acme
                """,
                """
                ==> Installing EHOS and waiting until it is ready
                ! EHOS moved from ehos.192-0-2-7.sslip.io to ehos.acme.example.
                  Each person must sign in again.
                """}
    end

    # T-64
    test "warns after the install when a key is not the last recovery kit's, and shows no key",
         %{opts: opts} do
      hashes = %{
        "openbao-current" => String.duplicate("a", 64),
        "second-factor" => String.duplicate("b", 64)
      }

      kit = %{written_at: ~U[2026-12-28 10:00:00Z], hashes: hashes}
      keys = %{hashes | "openbao-current" => String.duplicate("c", 64)}
      kit_compared(%{record: {:ok, kit}, keys: {:ok, keys}})
      mock_lease_freed()

      assert ehosctl(~w(install --installation acme), opts) ==
               {0, installed("acme"),
                """
                ! The installation acme uses other keys than its last recovery kit holds.
                  The kit is of 28 December 2026, 10:00 UTC. Different: OpenBao's key. ehosctl compared only the keys. If nobody changed a key on purpose, find the cause first, and do not restart OpenBao or EHOS: the kit can hold the only copy of the right key. Keep the old kit while you keep a snapshot of OpenBao or a copy of the governance database from before the new kit. If a key of the kit is the right one, put it back with `ehosctl server restore-keys`. If the change is right, write a new kit on the computer that owns the state of the server:
                    ehosctl server recovery-kit --installation acme
                """}

      # The install can itself make a key, so the comparison comes after it, and it can take a
      # minute, so the Lease is free by then (T-58).
      {:messages, messages} = Process.info(self(), :messages)

      assert for({said, _opts} when said in [:server, :freed, :compared] <- messages, do: said) ==
               [:server, :freed, :compared]
    end

    test "does not compare the keys when the install fails", %{opts: opts} do
      expect(Ehosctl.RecoveryCheckMock, :read, 0, fn _opts -> nil end)
      Process.put({Platform, :answer}, {:error, "The install failed."})

      assert ehosctl(~w(install --installation acme), opts) ==
               {1, "", "ehosctl: The install failed.\n"}
    end

    test "shows what a program printed when the install fails, under its name",
         %{opts: opts} do
      Process.put(
        {Platform, :answer},
        {:error,
         EhosPlatform.Failure.new(
           "`helm` failed with exit status 1.\nIs the tunnel open? " <>
             "`ehosctl server tunnel --installation acme` opens it.",
           "helm",
           "Error: Kubernetes cluster unreachable\n"
         )}
      )

      assert ehosctl(~w(install --installation acme), opts) ==
               {1, "",
                """
                ehosctl: `helm` failed with exit status 1.
                Is the tunnel open? `ehosctl server tunnel --installation acme` opens it.
                helm printed:
                  Error: Kubernetes cluster unreachable
                """}
    end

    # ehos-tools T-30: a mark in config.json, which holds no value, says the warning was given.
    test "warns of OpenBao's key once on a machine, and after that when the cluster says it is new",
         %{opts: opts} do
      seal = %EhosPlatform.Secret{kind: :openbao_key, place: "ehos-system/ehos-openbao-seal"}

      Process.put(
        {Platform, :report},
        %EhosPlatform.Report{
          outcome: "EHOS is running at https://ehos.acme.example.",
          secrets: [seal]
        }
      )

      warned = """
      ✓ EHOS is running at https://ehos.acme.example.
        OpenBao's key   ehos-system/ehos-openbao-seal

      ! Without OpenBao's key, nobody can read the secret values in OpenBao or in its snapshots.
        Give it to the recovery kit of the company that owns the installation. Do not keep it in the password manager that the installation administrators share. `ehosctl server recovery-kit` writes it in the encrypted file of the recovery kit. Keep it in another place than the snapshots. The command needs EHOS 0.48.0 or later. With an earlier one, first back up the key by hand, then upgrade EHOS.
        The installation guide says how: https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#backing-up-and-restoring-openbao

      Next:
        ehosctl login --installation acme
      """

      quiet = """
      ✓ EHOS is running at https://ehos.acme.example.
        OpenBao's key   ehos-system/ehos-openbao-seal

      Next:
        ehosctl login --installation acme
      """

      assert ehosctl(~w(install --installation acme), opts) == {0, warned, ""}
      assert ehosctl(~w(install --installation acme), opts) == {0, quiet, ""}

      {:ok, config} = Config.read(opts[:config_dir])
      assert config.installations["acme"]["warned"] == ["openbao_key_owner"]

      Process.put(
        {Platform, :report},
        %EhosPlatform.Report{
          outcome: "EHOS is running at https://ehos.acme.example.",
          secrets: [%{seal | new?: true}]
        }
      )

      assert ehosctl(~w(install --installation acme), opts) == {0, warned, ""}

      # Another installation at the name, at another address: it learns of its key once too.
      Process.put({Platform, :install_json}, ~s({"host":"ehos.acme.example.org"}))

      Process.put({Platform, :report}, %EhosPlatform.Report{
        outcome: "EHOS is running at https://ehos.acme.example.",
        secrets: [seal]
      })

      {0, moved, _stderr} = ehosctl(~w(install --installation acme), opts)
      assert moved =~ "! Without OpenBao's key"

      # A report that cannot name the key leaves the mark as it was, and gives no warning.
      Process.put({Platform, :report}, %EhosPlatform.Report{outcome: "EHOS is running."})
      {:ok, before} = Config.read(opts[:config_dir])
      {0, _said, _stderr} = ehosctl(~w(install --installation acme), opts)
      assert Config.read(opts[:config_dir]) == {:ok, before}
    end

    test "warns of the key of second factors once, on a machine told of OpenBao's key before",
         %{opts: opts} do
      :ok =
        Config.write(
          Config.put_warned(
            Config.put(%Config{}, "acme", "https://ehos.192-0-2-7.sslip.io"),
            "acme",
            :openbao_key_owner
          ),
          opts[:config_dir]
        )

      Process.put({Platform, :report}, %EhosPlatform.Report{
        outcome: "EHOS is running at https://ehos.acme.example.",
        secrets: [
          %EhosPlatform.Secret{kind: :openbao_key, place: "ehos-system/ehos-openbao-seal"},
          %EhosPlatform.Secret{
            kind: :second_factor_key,
            place: "ehos-system/ehos-governance-second-factor-key"
          }
        ]
      })

      {0, first, ""} = ehosctl(~w(install --installation acme), opts)
      {0, second, ""} = ehosctl(~w(install --installation acme), opts)

      warning = "! If you restore the governance database without the key of second factors"
      assert first =~ warning
      refute first =~ "! Without OpenBao's key"
      refute second =~ warning

      {:ok, config} = Config.read(opts[:config_dir])

      assert config.installations["acme"]["warned"] == ["openbao_key_owner", "second_factor_key"]
    end

    test "tells a machine that T-30's warning marked where OpenBao's key goes now, once",
         %{opts: opts} do
      :ok =
        Config.write(
          Config.put_warned(
            Config.put(%Config{}, "acme", "https://ehos.192-0-2-7.sslip.io"),
            "acme",
            :openbao_key
          ),
          opts[:config_dir]
        )

      Process.put({Platform, :report}, %EhosPlatform.Report{
        outcome: "EHOS is running at https://ehos.acme.example.",
        secrets: [
          %EhosPlatform.Secret{kind: :openbao_key, place: "ehos-system/ehos-openbao-seal"}
        ]
      })

      {0, first, ""} = ehosctl(~w(install --installation acme), opts)
      {0, second, ""} = ehosctl(~w(install --installation acme), opts)

      assert first =~ "Give it to the recovery kit of the company that owns the installation."
      refute second =~ "! Without OpenBao's key"

      {:ok, config} = Config.read(opts[:config_dir])
      assert config.installations["acme"]["warned"] == ["openbao_key", "openbao_key_owner"]
    end

    test "keeps an installation another command added while it waited for config.json",
         %{opts: opts} do
      dev = Config.put(%Config{}, "dev", "https://ehos.dev.example.com")
      holder = change_config_while_locked(opts[:config_dir], fn -> dev end)

      assert ehosctl(~w(install --installation acme), opts) == {0, installed("acme"), ""}
      assert Task.await(holder) == :ok

      {:ok, config} = Config.read(opts[:config_dir])

      assert config == %Config{
               current: nil,
               installations: %{
                 "dev" => %{"url" => "https://ehos.dev.example.com"},
                 "acme" => %{
                   "url" => "https://ehos.192-0-2-7.sslip.io",
                   "ca" => Process.get({Platform, :ca})
                 }
               }
             }
    end

    test "switches a server that runs k3s's Traefik when asked, with the key given",
         %{opts: opts} do
      {0, _stdout, ""} =
        ehosctl(~w(install --installation acme --switch-traefik --ssh-key /keys/acme), opts)

      assert_server(opts, %{
        name: "acme",
        switch_traefik: true,
        ssh_key: "/keys/acme",
        passphrase: "a passphrase of 16+"
      })
    end

    # T-45: `server import` keeps the passphrase in the keychain, where install reads it too.
    test "switches Traefik with the state passphrase from the keychain when it is not set",
         %{opts: opts} do
      stub_env(Map.delete(@env, "EHOS_STATE_PASSPHRASE"))

      Hammox.expect(Ehosctl.StatePassphraseMock, :get, fn "acme" ->
        {:ok, "a kept passphrase of 16+"}
      end)

      {0, _stdout, ""} =
        ehosctl(~w(install --installation acme --switch-traefik --ssh-key /keys/acme), opts)

      assert_server(opts, %{
        name: "acme",
        switch_traefik: true,
        ssh_key: "/keys/acme",
        passphrase: "a kept passphrase of 16+"
      })
    end

    # eh-os D-158 (eh-os#1236).
    test "installs with public certificates when asked", %{opts: opts} do
      {0, _stdout, ""} =
        ehosctl(~w(install --host ehos.acme.example.org --public-certificates), opts)

      assert_server(opts, %{host: "ehos.acme.example.org", public_certificates: true})
    end

    test "has the platform name the installation in every command it suggests", %{opts: opts} do
      {0, _stdout, ""} = ehosctl(~w(install), opts)
      assert_received {:installed, installed}
      assert installed == base(opts, "trial")
      assert_server(opts)
    end

    test "gives the platform --host and GHCR_USERNAME", %{opts: opts} do
      stub_env(Map.put(@env, "GHCR_USERNAME", "octocat"))
      {0, _stdout, ""} = ehosctl(~w(install --host ehos.acme.example.org), opts)
      assert_server(opts, %{host: "ehos.acme.example.org", username: "octocat"})
    end

    # eh-os D-268: the options of the installation local, a cluster on this computer, which the
    # platform refuses for a server and needs for local, so install can install neither with them.
    test "gives the platform none of the options of the installation local", %{opts: opts} do
      {0, _stdout, ""} =
        ehosctl(~w(install --host ehos.acme.example.org --public-certificates), opts)

      assert_received {:server, server}

      for option <- [:localhost, :local_registry, :license_server_url, :unchecked],
          do: refute(Keyword.has_key?(server, option))
    end

    test "installs without GHCR_TOKEN, and gives the platform no token", %{opts: opts} do
      stub_env(Map.delete(@env, "GHCR_TOKEN"))
      {0, _stdout, ""} = ehosctl(~w(install), opts)
      assert_server(opts, %{token: nil})
    end

    test "installs the release --version names, and refuses one EHOS does not have", %{opts: opts} do
      {0, _stdout, ""} = ehosctl(~w(install --version 0.5.0), opts)
      assert_server(opts, %{installed: %{@running | "version" => "0.5.0"}})

      assert ehosctl(~w(install --version 0.4.0), opts) ==
               {2, "", "ehosctl: EHOS has no release 0.4.0.\n"}
    end

    test "installs the version that runs again, and refuses another, or other digests", %{
      opts: opts
    } do
      runs(%{running: @running})
      {0, _stdout, ""} = ehosctl(~w(install), opts)
      assert_server(opts)

      runs(%{running: %{@running | "version" => "0.5.0"}})

      assert ehosctl(~w(install), opts) ==
               {2, "",
                "ehosctl changed nothing.\n" <>
                  "  trial runs EHOS 0.5.0. An install does not move it to 0.6.0.\n" <>
                  "What to do:\n" <>
                  "  Upgrade it with ehosctl upgrade.\n" <>
                  "  ehosctl upgrade --installation trial --to 0.6.0\n"}

      refute_received {:server, _server}

      other = "ghcr.io/empoweredhouse/ehos@sha256:" <> String.duplicate("d", 64)
      runs(%{running: %{@running | "image" => other}})

      assert ehosctl(~w(install), opts) ==
               {1, "",
                "ehosctl: trial runs EHOS 0.6.0 as #{other}, from #{@chart}, but its release " <>
                  "now names #{@image}, from #{@chart}. Nobody changes a release after it is " <>
                  "published. Find out who changed it before you install anything from it. " <>
                  "ehosctl changed nothing.\n"}

      refute_received {:server, _server}
    end

    test "refuses another version without a command to paste when a shell would expand it" do
      failure =
        Ehosctl.Failure.new("ehosctl changed nothing.",
          reason: ~S|trial runs EHOS 0.5.0. An install does not move it to "x$(id)'\e".|,
          advice: "Upgrade it with ehosctl upgrade.",
          to_do: ["ehosctl upgrade --installation trial --to 'x$(id)'\\''\e'"]
        )

      assert Ehosctl.Install.may_install(
               %{"version" => "0.5.0"},
               %{"version" => "x$(id)'\e"},
               "trial"
             ) == {:error, :invalid, failure}

      # The command a shell would expand is left out; the advice stays.
      assert Ehosctl.Failure.sentence(failure) ==
               "ehosctl changed nothing. " <>
                 ~S|trial runs EHOS 0.5.0. An install does not move it to "x$(id)'\e".| <>
                 " Upgrade it with ehosctl upgrade."
    end

    test "installs after a first attempt that failed, and says so; refuses under one pending", %{
      opts: opts
    } do
      runs(%{last: %{revision: 1, status: "failed", description: "context deadline exceeded"}})

      assert ehosctl(~w(install), opts) ==
               {0, installed("trial"),
                "! The last attempt, revision 1 of Helm, failed (context deadline exceeded).\n"}

      assert_server(opts)

      runs(%{
        running: @running,
        last: %{revision: 4, status: "pending-upgrade", description: "Preparing upgrade"}
      })

      # Quoted: the test's directory, named after it, holds a `;`.
      kubeconfig = "'#{Path.join([opts[:home], "acme", "kubeconfig"])}'"
      helm = "helm --kubeconfig #{kubeconfig} --kube-context ehos-acme -n ehos-system"

      assert ehosctl(~w(install --installation acme), opts) ==
               {1, "",
                "ehosctl: " <>
                  pending(
                    "acme",
                    "revision 4 of Helm, is pending-upgrade (Preparing upgrade)",
                    helm
                  ) <>
                  "Run `#{helm} rollback ehos REVISION`, with the last deployed revision, to end it. Then run " <>
                  "this command again. ehosctl changed nothing.\n"}

      refute_received {:server, _server}

      # A first install interrupted has nothing to roll back to.
      runs(%{
        last: %{revision: 1, status: "pending-install", description: "Initial install underway"}
      })

      assert ehosctl(~w(install --installation acme), opts) ==
               {1, "",
                "ehosctl: " <>
                  pending(
                    "acme",
                    "revision 1 of Helm, is pending-install (Initial install underway)",
                    helm
                  ) <>
                  "Run `#{helm} uninstall ehos` to remove it, because nothing ran before it. Then " <>
                  "run this command again. ehosctl changed nothing.\n"}
    end

    test "installs over a release that was uninstalled, as Helm does", %{opts: opts} do
      runs(%{last: %{revision: 3, status: "uninstalled", description: "Uninstallation complete"}})
      assert ehosctl(~w(install), opts) == {0, installed("trial"), ""}
      assert_server(opts)
    end

    test "keeps the console's host EHOS serves when installed again, unless --host names another",
         %{opts: opts} do
      runs(%{running: @running, host: "ehos.acme.example.org"})

      {0, _stdout, ""} = ehosctl(~w(install), opts)
      assert_server(opts, %{host: "ehos.acme.example.org"})

      {0, _stdout, ""} = ehosctl(~w(install --host ehos.other.example.org), opts)
      assert_server(opts, %{host: "ehos.other.example.org"})
    end

    test "takes the installation of that name to the new address, without its old sign-in", %{
      opts: opts
    } do
      :ok =
        Config.write(
          %Config{
            current: "acme",
            installations: %{
              "acme" => %{
                "url" => "https://ehos.old.example.com",
                "sign_in" => %{"subject" => "s"}
              }
            }
          },
          opts[:config_dir]
        )

      assert ehosctl(~w(install --installation acme), opts) ==
               {0, installed("acme"),
                "! The installation acme was at https://ehos.old.example.com. It is at " <>
                  "https://ehos.192-0-2-7.sslip.io now.\n"}

      # Installed again at the same address, it says nothing of it.
      assert ehosctl(~w(install --installation acme), opts) == {0, installed("acme"), ""}
      {:ok, config} = Config.read(opts[:config_dir])

      assert config == %Config{
               current: "acme",
               installations: %{
                 "acme" => %{
                   "url" => "https://ehos.192-0-2-7.sslip.io",
                   "ca" => Process.get({Platform, :ca})
                 }
               }
             }
    end

    test "says how to sign in when the installation cannot be kept", %{opts: opts, tmp_dir: dir} do
      File.mkdir_p!(Path.join(dir, "config"))
      File.write!(Path.join([dir, "config", "config.json"]), "{not json")

      assert ehosctl(~w(install --installation acme), opts) ==
               {0,
                @running_at <>
                  "  EHOSCTL_CA_FILE=#{dir}/ehos/acme/ca.crt ehosctl login --installation acme " <>
                  "https://ehos.192-0-2-7.sslip.io\n", not_kept("acme")}
    end

    test "names the host to put in how to sign in when it cannot read the host of the console",
         %{opts: opts, tmp_dir: dir} do
      Process.put({Platform, :install_json}, "{not json")

      assert ehosctl(~w(install --installation acme), opts) ==
               {0,
                @running_at <>
                  "  EHOSCTL_CA_FILE=#{dir}/ehos/acme/ca.crt ehosctl login --installation acme " <>
                  "https://HOST\n",
                String.replace(
                  not_kept("acme"),
                  "installation.\n",
                  "installation. Put the host of the console in place of HOST.\n"
                )}
    end

    test "quotes the CA file in how to sign in when the home holds a space", %{
      opts: opts,
      tmp_dir: dir
    } do
      home = Path.join(dir, "Jane Doe")
      File.cp_r!(opts[:home], home)
      File.mkdir_p!(Path.join(dir, "config"))
      File.write!(Path.join([dir, "config", "config.json"]), "{not json")

      assert ehosctl(~w(install --installation acme), Keyword.put(opts, :home, home)) ==
               {0,
                @running_at <>
                  "  EHOSCTL_CA_FILE='#{home}/acme/ca.crt' ehosctl login --installation acme " <>
                  "https://ehos.192-0-2-7.sslip.io\n", not_kept("acme")}
    end

    test "says in its help that it is on the platform plane", %{opts: opts} do
      {0, help, ""} = ehosctl(~w(install --help), opts)

      assert help == """
             ehosctl #{Ehosctl.version()}
             Install a release of EHOS on the server of an installation, through the tunnel to the server. Needs GHCR_TOKEN only for private packages, and SMTP_PASSWORD for a user of an SMTP server.

             USAGE:
                 ehosctl install [--four-eyes] [--no-four-eyes] [--ei] [--no-ei] [--no-mail] [--switch-traefik] [--public-certificates] [--skip-port-53-check] [--no-allowed-domains] [--no-allowed-image-prefixes] [--no-ingress-uncapped] [--github-app] [--yes] [--installation NAME] [--version V] [--host HOST] [--sign-in-absolute DURATION] [--sign-in-idle DURATION] [--smtp-host HOST] [--smtp-port PORT] [--smtp-username USER] [--mail-from ADDRESS] [--ssh-key PATH] [--allowed-domain DOMAIN] [--allowed-image-prefix PREFIX] [--remove-allowed-image-prefix PREFIX] [--github-app-owner ORG] [--ingress-uncapped ADDRESS]

             FLAGS:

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
                 --public-certificates              Get the certificates of the console and
                                                    the applications from Let's Encrypt.
                                                    Needs --host with a host of your
                                                    company's own, and a server made with
                                                    `ehosctl server up
                                                    --public-certificates`. The first run
                                                    prints the DNS records to make; run it
                                                    again once they are made. If EHOS runs
                                                    under the installation's own CA, the
                                                    second run moves it to the host, and each
                                                    person must sign in again.
                 --skip-port-53-check               With --public-certificates, go on with a
                                                    warning when acme-dns on the server does
                                                    not answer on port 53 from this machine.
                                                    For a network that answers DNS itself,
                                                    for any address. Use it only when you
                                                    know that port 53 of the server is open.
                 --no-allowed-domains               Remove all allowed domains. Remove each
                                                    mapped domain first: EHOS refuses a route
                                                    for a domain that is not allowed.
                 --no-allowed-image-prefixes        Allow images from ghcr.io/empoweredhouse/
                                                    alone. An application whose image comes
                                                    from another prefix then cannot start.
                 --no-ingress-uncapped              Limit the connections of each client
                                                    address again, of the addresses listed
                                                    too.
                 --github-app                       Register a GitHub App on GitHub for this
                                                    installation, in the browser. Each person
                                                    then links a GitHub account by signing
                                                    in with GitHub. Needs EHOS 0.40.0 or
                                                    later.
                 --yes                              Do not ask for confirmation. With
                                                    --github-app, this also replaces the
                                                    GitHub App, and uses the app of any
                                                    GitHub account when --github-app-owner
                                                    names none.

             OPTIONS:

                 --installation                       The installation of the server. By
                                                      default EHOSCTL_INSTALLATION, else the
                                                      current installation, else the only
                                                      server on this computer, else trial.
                 --version                            The release of EHOS to install. By
                                                      default the newest release.
                 --host                               The host of the console. By default the
                                                      host that EHOS serves now, or
                                                      ehos.<address>.sslip.io on a first
                                                      install, from the address of the
                                                      tunnel.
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

             """
    end

    test "refuses an installation whose version nothing recorded, naming upgrade", %{opts: opts} do
      runs(%{running: :unknown})

      assert ehosctl(~w(install), opts) ==
               {2, "",
                "ehosctl changed nothing.\n" <>
                  "  trial runs an EHOS whose version ehosctl cannot read from the cluster, as " <>
                  "`mix ehos.install` leaves it.\n" <>
                  "What to do:\n" <>
                  "  Upgrade it to a release:\n" <>
                  "  ehosctl upgrade --installation trial\n"}

      refute_received {:server, _server}
    end

    test "refuses a release that names no image and chart by digest", %{
      github: github,
      opts: opts
    } do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [
        release("0.6.0", %{"image" => "ghcr.io/empoweredhouse/ehos:latest"}),
        release("0.5.0", %{
          "chart" => "oci://elsewhere.example/ehos@sha256:" <> String.duplicate("c", 64)
        })
      ])

      for {argv, tag} <- [{~w(install), "v0.6.0"}, {~w(install --version 0.5.0), "v0.5.0"}] do
        assert ehosctl(argv, opts) == {1, "", no_digests(tag)}
      end

      refute_received {:server, _server}
    end

    test "says what stops it before it asks GitHub, as an unopened tunnel", %{
      github: github,
      opts: opts
    } do
      FakeHTTP.down(github)

      Process.put(
        {Platform, :installed},
        {:error, "…/kubeconfig is missing. Open the tunnel first: `ehosctl server tunnel`"}
      )

      assert ehosctl(~w(install), opts) ==
               {1, "",
                "ehosctl: …/kubeconfig is missing. Open the tunnel first: `ehosctl server tunnel`\n"}
    end

    test "says when EHOS has no release, or one with no release.json", %{
      github: github,
      opts: opts
    } do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [{"v0.4.0", %{"assets" => %{}}}])
      assert ehosctl(~w(install), opts) == {1, "", no_digests("v0.4.0")}

      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [])
      assert ehosctl(~w(install), opts) == {1, "", "ehosctl: EHOS has no release yet.\n"}
    end

    test "prints a failing tool's output with what a terminal would act on escaped", %{
      opts: opts
    } do
      # A revision's description is the cluster's text, and helm prints it (ehos-tools#165).
      Process.put(
        {Platform, :installed},
        {:error, "`helm` failed with exit status 1:\nError: \e]52;c;cGF3bmVk\a\e[2Jrevision 3"}
      )

      assert ehosctl(~w(install), opts) ==
               {1, "",
                "ehosctl: `helm` failed with exit status 1:\n" <>
                  ~S("Error: \u{1B}]52;c;cGF3bmVk\u{7}\u{1B}[2Jrevision 3") <> "\n"}
    end

    # A server made before Stage 13 is under `trial`, while the current installation is named after
    # its host (ehos-tools#194).
    test "refuses an installation no server is known under, naming those that are, before " <>
           "anything runs",
         %{opts: opts} do
      :ok =
        Config.write(
          %Config{
            current: "ehos-92-5-148-138",
            installations: %{
              "ehos-92-5-148-138" => %{"url" => "https://ehos.192-0-2-7.sslip.io"}
            }
          },
          opts[:config_dir]
        )

      assert ehosctl(~w(install), opts) ==
               {2, "",
                "ehosctl: This computer has no server for the installation ehos-92-5-148-138 " <>
                  "(the current installation). It has servers for the installations acme, " <>
                  "trial. Run the command again with --installation and one of them.\n"}

      refute_received {:installed, _opts}
    end
  end

  describe "settled/3" do
    test "names the kubeconfig in ~/.ehos when no home is given" do
      stub_home("/home/someone")
      last = %{revision: 4, status: "pending-upgrade", description: "Preparing upgrade"}

      helm =
        "helm --kubeconfig /home/someone/.ehos/acme/kubeconfig --kube-context ehos-acme -n ehos-system"

      assert Ehosctl.Install.settled(%{last: last, running: :none}, "acme", []) ==
               {:error, :failed,
                pending(
                  "acme",
                  "revision 4 of Helm, is pending-upgrade (Preparing upgrade)",
                  helm
                ) <>
                  "Run `#{helm} uninstall ehos` to remove it, because nothing ran before it. Then " <>
                  "run this command again. ehosctl changed nothing."}
    end

    # ehos-tools#1253: a stopped upgrade whose objects Helm applied, even in part, ends by a
    # rollback to itself; a rollback to the deployed revision would run older EHOS on a database
    # the newer one may have migrated.
    test "names the rollback to the pending revision when Helm applied it, and to the deployed one when it did not" do
      stub_home("/home/someone")

      helm =
        "helm --kubeconfig /home/someone/.ehos/acme/kubeconfig --kube-context ehos-acme -n ehos-system"

      head = pending("acme", "revision 34 of Helm, is pending-upgrade (Preparing upgrade)", helm)
      tail = " Then run this command again. ehosctl changed nothing."

      forward =
        "A Deployment of EHOS names the image of revision 34. Run `#{helm} rollback ehos 34` " <>
          "to end it. That rollback writes a new revision from revision 34 and marks it deployed."

      for {installed, applied, way_out} <- [
            {%{revision: 33, running: @running}, true, forward},
            {%{revision: nil, running: :none}, true, forward},
            {%{revision: 33, running: @running}, false,
             "Run `#{helm} rollback ehos 33`, the last deployed revision, to end it."},
            {%{revision: nil, running: :none}, false,
             "Run `#{helm} uninstall ehos` to remove it, because nothing ran before it."}
          ] do
        last = %{
          revision: 34,
          status: "pending-upgrade",
          description: "Preparing upgrade",
          applied: applied
        }

        assert Ehosctl.Install.settled(Map.put(installed, :last, last), "acme", []) ==
                 {:error, :failed, head <> way_out <> tail}
      end
    end

    test "names both ways out, the older only where no Deployment runs the newer image, when it cannot tell" do
      stub_home("/home/someone")

      helm =
        "helm --kubeconfig /home/someone/.ehos/acme/kubeconfig --kube-context ehos-acme -n ehos-system"

      kubectl =
        "kubectl --kubeconfig /home/someone/.ehos/acme/kubeconfig --context ehos-acme -n ehos-system"

      head = pending("acme", "revision 34 of Helm, is pending-upgrade (Preparing upgrade)", helm)

      for {installed, choice} <- [
            {%{revision: 33, running: @running},
             "If each Deployment of EHOS runs the image of revision 33, run " <>
               "`#{helm} rollback ehos 33`, the last deployed revision, to end it. Otherwise, " <>
               "run `#{helm} rollback ehos 34` to end it, because a Deployment may run newer " <>
               "EHOS."},
            # Nothing deployed, yet a revision that failed may have started EHOS and its database.
            {%{revision: nil, running: :none},
             "If a Deployment runs an image of EHOS, run `#{helm} rollback ehos 34` to end it. " <>
               "If none does, run `#{helm} uninstall ehos` to remove it."}
          ] do
        last = %{
          revision: 34,
          status: "pending-upgrade",
          description: "Preparing upgrade",
          applied: nil
        }

        assert Ehosctl.Install.settled(Map.put(installed, :last, last), "acme", []) ==
                 {:error, :failed,
                  head <>
                    "ehosctl cannot tell if EHOS runs the image of revision 34. " <>
                    "`#{kubectl} get deployments -o wide` shows the images that run, and " <>
                    "`#{helm} get values ehos --revision 34` shows the digest of that image. " <>
                    choice <> " Then run this command again. ehosctl changed nothing."}
      end
    end

    # Each later command keeps what the revision has that the rollback goes to.
    test "says which revision runs the role ei when a stopped change has another setting of it" do
      stub_home("/home/someone")

      helm =
        "helm --kubeconfig /home/someone/.ehos/acme/kubeconfig --kube-context ehos-acme -n ehos-system"

      head = pending("acme", "revision 34 of Helm, is pending-upgrade (Preparing upgrade)", helm)

      itself =
        "A Deployment of EHOS names the image of revision 34. Run `#{helm} rollback ehos 34` " <>
          "to end it. That rollback writes a new revision from revision 34 and marks it deployed."

      back = "Run `#{helm} rollback ehos 32`, the last deployed revision, to end it."

      chosen =
        " A rollback gives the role the setting of the revision that it goes to. While the role " <>
          "runs, production data can leave the installation. After the rollback, give --no-ei " <>
          "to ehosctl install or ehosctl upgrade to stop the role, or --ei to run it."

      on = %{revision: 32, running: @running, ei: true}
      off = %{on | ei: false}
      none = %{revision: nil, running: :none, ei: nil}
      removed = "Run `#{helm} uninstall ehos` to remove it, because nothing ran before it."

      for {installed, applied, ei, way_out} <- [
            {on, true, nil, itself},
            {on, true, 34,
             itself <> " The role ei runs in revision 32, and not in revision 34." <> chosen},
            # The pending revision has the setting of the deployed one then.
            {on, true, 33,
             itself <>
               " The role ei runs in revision 32 and revision 34, and not in revision 33." <>
               chosen},
            {off, false, 33,
             back <>
               " The role ei runs in revision 33, and not in revision 32 or revision 34." <>
               chosen},
            {off, true, 34,
             itself <> " The role ei runs in revision 34, and not in revision 32." <> chosen},
            {none, true, 34, itself <> " The role ei runs in revision 34." <> chosen},
            {none, true, 33,
             itself <> " The role ei runs in revision 33, and not in revision 34." <> chosen},
            # The uninstall leaves no role.
            {none, false, 34, removed},
            {on, true, :unread,
             itself <>
               " The role ei runs in revision 32. ehosctl could not read each later revision, " <>
               "and one of them can have stopped it." <> chosen},
            {off, true, :unread,
             itself <>
               " ehosctl could not read each later revision, and one of them can run the role " <>
               "ei." <> chosen}
          ] do
        last = %{
          revision: 34,
          status: "pending-upgrade",
          description: "Preparing upgrade",
          applied: applied,
          seal: nil,
          ei: ei
        }

        assert Ehosctl.Install.settled(Map.put(installed, :last, last), "acme", []) ==
                 {:error, :failed,
                  head <> way_out <> " Then run this command again. ehosctl changed nothing."}
      end
    end

    # `kept/4` refuses `--ei` and `--no-ei` then, so neither can be the advice.
    test "sends an installation with a database of its own to Helm for the role ei" do
      stub_home("/home/someone")

      installed = %{
        revision: 32,
        running: @running,
        ei: true,
        own_database: ["governance.database.secretName"],
        last: %{
          revision: 34,
          status: "pending-upgrade",
          description: "Preparing upgrade",
          applied: true,
          seal: nil,
          ei: 34
        }
      }

      assert {:error, :failed, message} = Ehosctl.Install.settled(installed, "acme", [])

      assert [_way_out, after_rollback] = String.split(message, "After the rollback, ")

      assert after_rollback ==
               "stop the role with Helm, or run it. The page of ehosctl install says how: ehosctl " <>
                 "cannot change an installation with a database of its own, or a Secret of its own " <>
                 "for its database. ehosctl changed nothing."
    end

    # The way out is the deployed revision, also after a later one that stopped the role.
    test "says that the deployed revision runs the role ei when an uninstall stopped" do
      stub_home("/home/someone")

      helm =
        "helm --kubeconfig /home/someone/.ehos/acme/kubeconfig --kube-context ehos-acme -n ehos-system"

      last = %{revision: 33, status: "uninstalling", description: "Deletion in progress"}
      head = pending("acme", "revision 33 of Helm, is uninstalling (Deletion in progress)", helm)
      back = "Run `#{helm} rollback ehos 32`, the last deployed revision, to end it."

      runs =
        " The role ei runs in revision 32. A rollback gives the role the setting of the revision " <>
          "that it goes to. While the role runs, production data can leave the installation. " <>
          "After the rollback, give --no-ei to ehosctl install or ehosctl upgrade to stop the " <>
          "role, or --ei to run it."

      for {ei, said} <- [{true, runs}, {false, ""}, {nil, ""}] do
        installed = %{revision: 32, running: @running, ei: ei, last: last}

        assert Ehosctl.Install.settled(installed, "acme", []) ==
                 {:error, :failed,
                  head <> back <> said <> " Then run this command again. ehosctl changed nothing."}
      end
    end

    # ehos-tools#1811: only OpenBao's data tells which of the two keys it needs.
    test "gives no command when a stopped change has another key of OpenBao, and says how to choose the revision" do
      stub_home("/home/someone")

      helm =
        "helm --kubeconfig /home/someone/.ehos/acme/kubeconfig --kube-context ehos-acme -n ehos-system"

      older = "Run `#{helm} rollback ehos 32`, the last deployed revision, to end it."

      itself =
        "A Deployment of EHOS names the image of revision 34. Run `#{helm} rollback ehos 34` to " <>
          "end it. That rollback writes a new revision from revision 34 and marks it deployed."

      kept = fn ended ->
        "OpenBao opens its data only with the key that the data is under, and the data names " <>
          "the id of that key. If more than one revision has that id, compare the keys in " <>
          "their Secrets. First copy the Secret ehos-openbao-seal, if there is one, to a " <>
          "Secret of another name: a rollback can write an older key into it. " <>
          ended <>
          " If the rollback took that key out of ehos-openbao-seal, put it back from the copy. " <>
          "If no Secret has that key, take it from the recovery kit, or from the manifest that " <>
          "Helm keeps of the revision that had it. " <>
          "If revision 34 does not give OpenBao that key under that id, then set the Secret and " <>
          "the ids of the revision that does with Helm. Keep each key until OpenBao starts, and " <>
          "do not put one key under the id of another."
      end

      keys = fn listed, ended ->
        "These revisions of Helm have different Secrets or ids for the key of OpenBao: " <>
          "#{listed} " <> kept.(ended)
      end

      unread = fn ended ->
        "ehosctl could not check if a change since revision 32 set another key for OpenBao. " <>
          "If none did, do only the last step below. " <>
          kept.(ended) <> " The last step, if no change set another key: "
      end

      either =
        "If revision 32 is the only one that gives OpenBao that key under that id, roll back " <>
          "the Helm release ehos to it. Else roll back to revision 34."

      # ehos-tools#1253: a newer EHOS may have migrated the database.
      forward =
        "Roll back the Helm release ehos to revision 34, which ends the stopped change. Do not " <>
          "go back to a revision with an older EHOS than that one: it can fail on a database " <>
          "that a newer EHOS changed."

      deployed = %{revision: 32, running: @running}
      none = %{revision: nil, running: :none}
      own = %{revisions: [34], all_read?: true}
      earlier = %{revisions: [33], all_read?: true}

      for {installed, status, applied, seal, way_out} <- [
            {deployed, "pending-upgrade", false, nil, older},
            {deployed, "pending-upgrade", false, own, keys.("revision 34, revision 32.", either)},
            # The rollback can be one to the newer EHOS, as the way out of a stopped upgrade is.
            {deployed, "pending-rollback", true, own,
             keys.("revision 34, revision 32.", forward)},
            {deployed, "pending-upgrade", true, own, keys.("revision 34, revision 32.", forward)},
            {deployed, "pending-upgrade", nil, own, keys.("revision 34, revision 32.", forward)},
            {deployed, "pending-upgrade", true, earlier,
             keys.("revision 34, revision 33.", forward)},
            {deployed, "pending-upgrade", false, %{revisions: [34, 33], all_read?: true},
             keys.("revision 34, revision 33, revision 32.", either)},
            {deployed, "pending-upgrade", true, %{own | all_read?: false},
             keys.(
               "revision 34, revision 32. ehosctl could not read each revision between them, " <>
                 "and one of those can have another key.",
               forward
             )},
            {none, "pending-rollback", false, earlier,
             keys.("revision 34, revision 33.", forward)},
            {deployed, "pending-upgrade", false, :unread, unread.(either) <> older},
            {deployed, "pending-upgrade", true, :unread, unread.(forward) <> itself}
          ] do
        last = %{
          revision: 34,
          status: status,
          description: "Preparing upgrade",
          applied: applied,
          seal: seal
        }

        head = pending("acme", "revision 34 of Helm, is #{status} (Preparing upgrade)", helm)

        assert Ehosctl.Install.settled(Map.put(installed, :last, last), "acme", []) ==
                 {:error, :failed,
                  head <> way_out <> " Then run this command again. ehosctl changed nothing."}
      end
    end

    test "quotes the kubeconfig in what it suggests when the home holds a space" do
      stub_home("/home/Jane Doe")
      last = %{revision: 4, status: "pending-upgrade", description: "Preparing upgrade"}

      helm =
        "helm --kubeconfig '/home/Jane Doe/.ehos/acme/kubeconfig' --kube-context ehos-acme " <>
          "-n ehos-system"

      assert Ehosctl.Install.settled(%{last: last, running: :none}, "acme", []) ==
               {:error, :failed,
                pending(
                  "acme",
                  "revision 4 of Helm, is pending-upgrade (Preparing upgrade)",
                  helm
                ) <>
                  "Run `#{helm} uninstall ehos` to remove it, because nothing ran before it. Then " <>
                  "run this command again. ehosctl changed nothing."}
    end

    # ehos-tools#1260: Helm's description is set by whoever ran the stopped operation, and its
    # status is whatever the release's record holds; the commands are given apart from both, so a
    # backquote in either never moves where a command starts.
    test "gives its commands apart from the description Helm recorded, and in words when they cannot be pasted" do
      stub_home("/home/someone")

      helm =
        "helm --kubeconfig /home/someone/.ehos/acme/kubeconfig --kube-context ehos-acme -n ehos-system"

      last = %{
        revision: 34,
        status: "pending-`upgrade`",
        description: "Upgrade `rm -rf ~` started",
        applied: true
      }

      assert Ehosctl.Install.settled(%{revision: 33, running: @running, last: last}, "acme", []) ==
               {:error, :failed,
                pending(
                  "acme",
                  "revision 34 of Helm, is pending-'upgrade' (Upgrade 'rm -rf ~' started)",
                  helm
                ) <>
                  "A Deployment of EHOS names the image of revision 34. Run " <>
                  "`#{helm} rollback ehos 34` to end it. That rollback writes a new revision " <>
                  "from revision 34 and marks it deployed. Then run this command again. ehosctl " <>
                  "changed nothing."}

      # A backslash in a value is read by fish inside single quotes, and not by a POSIX shell.
      stub_home("/home/some\\one")

      head =
        "The last change to EHOS on acme, revision 34 of Helm, is pending-upgrade " <>
          "(Preparing upgrade). An install or upgrade is running, or one stopped before it ended. " <>
          "Wait for it to end. If it stopped, the history of the Helm release ehos shows the " <>
          "revisions. "

      tail = " Then run this command again. ehosctl changed nothing."

      for {installed, applied, way_out} <- [
            {%{revision: 33, running: @running}, true,
             "A Deployment of EHOS names the image of revision 34. Roll back the Helm release " <>
               "ehos to revision 34 to end it. That rollback writes a new revision from " <>
               "revision 34 and marks it deployed."},
            {%{revision: 33, running: @running}, false,
             "Roll back the Helm release ehos to revision 33, the last deployed one, to end it."},
            {%{revision: nil, running: :none}, false,
             "Uninstall the Helm release ehos to remove it, because nothing ran before it."},
            {%{revision: 33, running: @running}, nil,
             "ehosctl cannot tell if EHOS runs the image of revision 34. The Deployments in " <>
               "ehos-system show the images that run, and the values of revision 34 show the " <>
               "digest of that image. If each Deployment of EHOS runs the image of revision " <>
               "33, roll back to that revision to end it. Otherwise, roll back the Helm release " <>
               "ehos to revision 34 to end it, because a Deployment may run newer EHOS."},
            {%{revision: nil, running: :none}, nil,
             "ehosctl cannot tell if EHOS runs the image of revision 34. The Deployments in " <>
               "ehos-system show the images that run, and the values of revision 34 show the " <>
               "digest of that image. If a Deployment runs an image of EHOS, roll back the Helm " <>
               "release ehos to revision 34 to end it. If none does, uninstall the Helm release " <>
               "ehos to remove it."}
          ] do
        last = %{
          revision: 34,
          status: "pending-upgrade",
          description: "Preparing upgrade",
          applied: applied
        }

        assert Ehosctl.Install.settled(Map.put(installed, :last, last), "acme", []) ==
                 {:error, :failed, head <> way_out <> tail}
      end
    end
  end

  # eh-os D-36, ehos-tools#298: the SMTP server EHOS sends mail through, so invitations arrive by
  # email.
  describe "install's SMTP server" do
    test "is given to the platform with the password from SMTP_PASSWORD alone", %{opts: opts} do
      stub_env(Map.put(@env, "SMTP_PASSWORD", "pw"))
      {0, _stdout, ""} = ehosctl(["install" | @smtp], opts)
      assert_server(opts, %{mail: @mail, smtp_password: "pw"})

      assert ehosctl(
               ~w(install --smtp-host mail.example.com --smtp-port 465 --mail-from a@example.com),
               opts
             ) == {0, installed("trial"), relay_warning("mail.example.com:465")}

      assert_server(opts, %{
        mail: %{
          "from" => "a@example.com",
          "smtp" => %{"host" => "mail.example.com", "port" => 465}
        },
        smtp_password: "pw"
      })
    end

    test "sends none when nothing names one", %{opts: opts} do
      {0, _stdout, ""} = ehosctl(~w(install), opts)
      assert_server(opts, %{mail: nil, smtp_password: nil})
    end

    test "keeps the one EHOS runs with, given options over it, until --no-mail", %{opts: opts} do
      runs(%{running: @running, mail: @mail})

      {0, _stdout, ""} = ehosctl(~w(install), opts)
      assert_server(opts, %{mail: @mail})

      assert ehosctl(["install", "--smtp-port", "465", "--smtp-username", ""], opts) ==
               {0, installed("trial"), relay_warning("smtp.example.com:465")}

      assert_server(opts, %{
        mail: %{
          "from" => "ehos@example.com",
          "smtp" => %{"host" => "smtp.example.com", "port" => 465}
        }
      })

      {0, _stdout, ""} = ehosctl(~w(install --no-mail), opts)
      assert_server(opts, %{mail: nil})
    end

    test "adds a user to the one EHOS runs with, and refuses a given value that does not fit",
         %{opts: opts} do
      running = %{"from" => "ehos@example.com", "smtp" => %{"host" => "h", "port" => 587}}
      runs(%{running: @running, mail: running})
      stub_env(Map.put(@env, "SMTP_PASSWORD", "pw"))
      {0, _stdout, ""} = ehosctl(~w(install --smtp-username ehos), opts)

      assert_server(opts, %{
        mail: put_in(running, ["smtp", "username"], "ehos"),
        smtp_password: "pw"
      })

      runs(%{running: @running, mail: running})
      stub_env(@env)

      assert ehosctl(~w(install --mail-from bad), opts) ==
               {2, "",
                ~s(ehosctl: --mail-from must be an email address, and "bad" is not. Give an email address.\n)}
    end

    # eh-os D-141: a relay that admits the server by its address admits every application on it.
    test "warns where it sends through a server with no user, and installs all the same",
         %{opts: opts} do
      for argv <- [
            ~w(--smtp-host smtp.example.com --mail-from ehos@example.com),
            ~w(--smtp-host smtp.example.com --smtp-username) ++ [""] ++ ~w(--mail-from a@b.co)
          ] do
        assert ehosctl(["install" | argv], opts) ==
                 {0, installed("trial"), relay_warning("smtp.example.com:587")}

        assert_received {:server, _server}
      end

      # Kept from the EHOS that runs, it is said again.
      runs(%{
        running: @running,
        mail: %{
          "from" => "ehos@example.com",
          "smtp" => %{"host" => "h.example.com", "port" => 465}
        }
      })

      assert ehosctl(~w(install), opts) ==
               {0, installed("trial"), relay_warning("h.example.com:465")}

      # A user, or no mail, says nothing.
      stub_env(Map.put(@env, "SMTP_PASSWORD", "pw"))
      {0, _stdout, ""} = ehosctl(["install" | @smtp], opts)
      {0, _stdout, ""} = ehosctl(~w(install --no-mail), opts)
    end

    test "sends no password left in the shell where it sends no mail", %{opts: opts} do
      runs(%{running: @running, mail: @mail})
      stub_env(Map.put(@env, "SMTP_PASSWORD", "leftover"))
      {0, _stdout, ""} = ehosctl(~w(install --no-mail), opts)
      assert_server(opts, %{mail: nil, smtp_password: nil})
    end

    test "is refused before anything changes when it is not whole or not what the chart takes",
         %{opts: opts} do
      for {argv, refused} <- [
            {~w(--smtp-host smtp.example.com),
             "--smtp-host needs --mail-from, the address that EHOS sends mail from."},
            {~w(--mail-from a@example.com),
             "--mail-from needs --smtp-host, the SMTP server that EHOS sends mail through."},
            {~w(--smtp-port 2525 --smtp-username u),
             "--smtp-port, --smtp-username need --smtp-host, the SMTP server that EHOS sends mail through."},
            {@smtp ++ ~w(--smtp-port 70000),
             ~s(--smtp-port must be a port from 1 to 65535, and "70000" is not. Give a port in that range.)},
            {~w(--smtp-host smtp.example.com --mail-from nobody),
             ~s(--mail-from must be an email address, and "nobody" is not. Give an email address.)},
            {~w(--smtp-host bad_host! --mail-from a@example.com),
             ~s(--smtp-host must be a DNS name, and "bad_host!" is not. Give a DNS name.)},
            {["--smtp-host", "h.example.com", "--mail-from", "a@example.com\r\nBcc: x@y.com"],
             ~S(--mail-from must be an email address, and "a@example.com\r\nBcc: x@y.com" is not. Give an email address.)},
            {@smtp ++ ~w(--no-mail),
             "--no-mail stops the mail of EHOS, so it takes no SMTP option. Leave out " <>
               "--mail-from, --smtp-host, --smtp-username."}
          ] do
        assert ehosctl(["install" | argv], opts) == {2, "", "ehosctl: #{refused}\n"}
        refute_received {:server, _server}
      end
    end

    # The password the cluster holds was given for one server and user: EHOS would otherwise send
    # it to another.
    test "asks for SMTP_PASSWORD where the host or the user is not the one it was given for",
         %{opts: opts} do
      for {argv, user, host} <- [
            {~w(--smtp-host other.example.com), "ehos", "other.example.com"},
            {~w(--smtp-username bob), "bob", "smtp.example.com"}
          ] do
        runs(%{running: @running, mail: @mail})
        stub_env(@env)

        assert ehosctl(["install" | argv], opts) ==
                 {2, "",
                  "ehosctl: The cluster holds no password for #{user} at #{host}: its password, if " <>
                    "any, is for ehos at smtp.example.com. Set SMTP_PASSWORD to the password " <>
                    "of #{user}, and run the command again. ehosctl changed nothing.\n"}

        refute_received {:server, _server}

        runs(%{running: @running, mail: @mail})
        stub_env(Map.put(@env, "SMTP_PASSWORD", "pw"))
        {0, _stdout, ""} = ehosctl(["install" | argv], opts)

        assert_server(opts, %{
          mail: %{
            "from" => "ehos@example.com",
            "smtp" => %{"host" => host, "port" => 587, "username" => user}
          },
          smtp_password: "pw"
        })
      end

      runs(%{running: @running})
      stub_env(@env)

      assert ehosctl(["install" | @smtp], opts) ==
               {2, "",
                "ehosctl: The cluster holds no password for ehos at smtp.example.com: its " <>
                  "password, if any, is for no user EHOS runs with. Set SMTP_PASSWORD to the " <>
                  "password of ehos, and run the command again. ehosctl changed nothing.\n"}

      # A DNS name is the same whatever its case.
      runs(%{running: @running, mail: @mail})
      {0, _stdout, ""} = ehosctl(~w(install --smtp-host SMTP.Example.com --smtp-port 465), opts)

      assert_server(opts, %{
        mail: %{
          "from" => "ehos@example.com",
          "smtp" => %{"host" => "SMTP.Example.com", "port" => 465, "username" => "ehos"}
        }
      })
    end

    # Settings someone set with Helm by hand: never turned off without a word.
    test "refuses to keep settings it did not write, unless replaced or stopped", %{opts: opts} do
      runs(%{running: @running, mail: :unreadable})
      assert ehosctl(~w(install), opts) == {2, "", @unwritten}
      refute_received {:server, _server}

      assert ehosctl(~w(install --smtp-port 465), opts) == {2, "", @unwritten}

      assert ehosctl(~w(install --smtp-host h.example.com --mail-from a@example.com), opts) ==
               {0, installed("trial"), relay_warning("h.example.com:587")}

      assert_server(opts, %{
        mail: %{"from" => "a@example.com", "smtp" => %{"host" => "h.example.com", "port" => 587}}
      })

      {0, _stdout, ""} = ehosctl(~w(install --no-mail), opts)
      assert_server(opts, %{mail: nil})
    end

    test "refuses a password with no server to give it to, unless --no-mail", %{opts: opts} do
      stub_env(Map.put(@env, "SMTP_PASSWORD", "leftover"))

      assert ehosctl(~w(install), opts) ==
               {2, "",
                "ehosctl: SMTP_PASSWORD is set, but EHOS has no SMTP server to use it " <>
                  "with. Give --smtp-host and --mail-from, unset SMTP_PASSWORD, or give " <>
                  "--no-mail. ehosctl changed nothing.\n"}

      refute_received {:server, _server}
    end
  end

  # eh-os D-113: how long a sign-in to an application lasts, given to the chart of an EHOS that
  # takes it.
  describe "install's sign-in limits" do
    setup %{github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release("0.10.0"), release("0.6.0")])
      :ok
    end

    test "are given to the platform, and those EHOS runs with are kept", %{opts: opts} do
      {0, _stdout, ""} = ehosctl(~w(install --sign-in-absolute 30d --sign-in-idle 14d), opts)

      assert_server(opts, %{
        installed: @running_0_10,
        sign_in: %{"absolute" => "30d", "idle" => "14d"}
      })

      {0, _stdout, ""} = ehosctl(~w(install), opts)
      assert_server(opts, %{installed: @running_0_10, sign_in: nil})

      runs(%{running: @running_0_10, sign_in: %{"absolute" => "30d"}})

      {0, _stdout, ""} = ehosctl(~w(install --sign-in-idle 7d), opts)

      assert_server(opts, %{
        installed: @running_0_10,
        sign_in: %{"absolute" => "30d", "idle" => "7d"}
      })
    end

    test "take the bounds the chart takes", %{opts: opts} do
      for {argv, sign_in} <- [
            {~w(--sign-in-absolute 366d), %{"absolute" => "366d"}},
            {~w(--sign-in-absolute 2d --sign-in-idle 48h), %{"absolute" => "2d", "idle" => "48h"}}
          ] do
        {0, _stdout, ""} = ehosctl(["install" | argv], opts)
        assert_server(opts, %{installed: @running_0_10, sign_in: sign_in})
      end
    end

    test "are refused as the chart would refuse them, before anything changes", %{opts: opts} do
      for {argv, refused} <- [
            {~w(--sign-in-absolute 30m),
             ~s(--sign-in-absolute must be whole hours or days, and "30m" is not. ) <>
               "Give a value such as 12h or 30d."},
            {~w(--sign-in-idle 0d),
             ~s(--sign-in-idle must be whole hours or days, and "0d" is not. ) <>
               "Give a value such as 12h or 30d."},
            {~w(--sign-in-absolute 367d),
             "--sign-in-absolute (367d) must be at most 366d. Give --sign-in-absolute of 366d or less."},
            {~w(--sign-in-idle 13h),
             "--sign-in-idle (13h) must be at most the default absolute limit (12h). Give a shorter --sign-in-idle or a longer --sign-in-absolute."}
          ] do
        assert ehosctl(["install" | argv], opts) == {2, "", "ehosctl: #{refused}\n"}
        refute_received {:server, _server}
      end
    end

    test "name the value EHOS runs with when it is the one that does not fit", %{opts: opts} do
      runs(%{running: @running_0_10, sign_in: %{"absolute" => "30d", "idle" => "14d"}})

      assert ehosctl(~w(install --sign-in-absolute 7d), opts) ==
               {2, "",
                "ehosctl: The idle limit that EHOS uses now (14d) must be at most " <>
                  "--sign-in-absolute (7d). Give a shorter --sign-in-idle or a longer --sign-in-absolute.\n"}
    end

    test "are refused for an EHOS before 0.10.0, which has none to set", %{opts: opts} do
      assert ehosctl(~w(install --version 0.6.0 --sign-in-absolute 30d), opts) ==
               {2, "",
                "ehosctl: EHOS 0.6.0 has no sign-in limits to set: before 0.10.0, they " <>
                  "are always 12h and 1h. Leave out --sign-in-absolute and --sign-in-idle, " <>
                  "or install 0.10.0 or later.\n"}

      refute_received {:server, _server}
    end
  end

  # eh-os D-105, ehos-tools#296: whether a promotion needs a second person, kept from the running
  # EHOS, so a reinstall does not turn four eyes back on.
  describe "install's four eyes" do
    setup %{github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release("0.10.0"), release("0.8.0")])
      :ok
    end

    test "are given to the platform, and what EHOS runs with is kept", %{opts: opts} do
      {0, _stdout, ""} = ehosctl(~w(install), opts)
      assert_server(opts, %{installed: @running_0_10, four_eyes: nil})

      {0, _stdout, ""} = ehosctl(~w(install --no-four-eyes), opts)
      assert_server(opts, %{installed: @running_0_10, four_eyes: false})

      runs(%{running: @running_0_10, four_eyes: false})
      {0, _stdout, ""} = ehosctl(~w(install), opts)
      assert_server(opts, %{installed: @running_0_10, four_eyes: false})

      {0, _stdout, ""} = ehosctl(~w(install --four-eyes), opts)
      assert_server(opts, %{installed: @running_0_10, four_eyes: true})
    end

    test "are refused both ways at once", %{opts: opts} do
      assert ehosctl(~w(install --four-eyes --no-four-eyes), opts) ==
               {2, "", "ehosctl: Give --four-eyes or --no-four-eyes, not both.\n"}

      refute_received {:server, _server}
    end

    test "are refused for an EHOS before 0.9.0, which has no setting for them", %{opts: opts} do
      assert ehosctl(~w(install --version 0.8.0 --no-four-eyes), opts) ==
               {2, "",
                "ehosctl: EHOS 0.8.0 has no setting for four eyes, because promotions " <>
                  "start in 0.9.0. Leave out --no-four-eyes, or install 0.9.0 or later.\n"}

      refute_received {:server, _server}
    end
  end

  describe "confirmed/2" do
    # A command without a --yes flag has none in its parse result.
    test "asks a command that has no --yes flag, and does not raise" do
      stub(Ehosctl.TerminalMock, :gets, fn _question -> "y\n" end)
      assert Ehosctl.Install.confirmed("Go on?", %Optimus.ParseResult{flags: %{}}) == :ok
      assert Ehosctl.Install.confirmed("Go on?", %Optimus.ParseResult{flags: %{yes: true}}) == :ok
    end
  end

  # eh-os D-170, T-29: kept from the running EHOS, since Helm would otherwise drop the list.
  describe "install's databases outside the installation" do
    setup %{github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release("0.30.0")])
      :ok
    end

    test "are given to the platform as the running EHOS lists them", %{opts: opts} do
      running = %{"version" => "0.30.0", "image" => @image, "chart" => @chart}
      external = [%{"name" => "ledger", "managingRoleSecret" => "ehos-external-ledger"}]

      runs(%{running: running, external_databases: external, external_under_development: true})
      {0, _stdout, ""} = ehosctl(~w(install), opts)

      assert_server(opts, %{
        installed: running,
        external_databases: external,
        external_under_development: true
      })
    end
  end

  # eh-os D-222: the GitHub App through which each person links a GitHub account.
  describe "install's GitHub App" do
    setup %{github: github, opts: opts} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release("0.40.0"), release("0.39.0")])

      File.write!(
        Path.join([opts[:home], "acme", "tunnel.json"]),
        ~s({"address": "192.0.2.7"})
      )

      :ok
    end

    @running_0_40 %{"version" => "0.40.0", "image" => @image, "chart" => @chart}
    @registered %{
      "name" => "EHOS acme a1b2c3",
      "html_url" => "https://github.com/apps/ehos-acme-a1b2c3",
      "owner" => "acme-corp",
      "client_id" => "Iv23liAbC",
      "client_secret" => "the-client-secret"
    }

    test "is registered on GitHub with --github-app, and its client id and secret go to the platform",
         %{opts: opts} do
      expect(Ehosctl.GitHubAppMock, :register, fn request ->
        assert request == %{
                 installation: "acme",
                 host: "ehos.192-0-2-7.sslip.io",
                 owner: "EmpoweredHouse"
               }

        {:ok, @registered}
      end)

      assert ehosctl(
               ~w(install --installation acme --github-app --github-app-owner EmpoweredHouse),
               opts
             ) ==
               {0,
                installed("acme") <>
                  "\nPeople link their GitHub accounts through the GitHub App EHOS acme " <>
                  "a1b2c3: https://github.com/apps/ehos-acme-a1b2c3\n", ""}

      assert_server(opts, %{
        name: "acme",
        installed: @running_0_40,
        github_app: %{"client_id" => "Iv23liAbC", "client_secret" => "the-client-secret"}
      })
    end

    # The settings it keeps were read before the browser: another command's change would be lost.
    test "is not installed when the release moved while GitHub registered it, and names it to delete",
         %{opts: opts} do
      runs(%{running: @running_0_40, allowed_image_prefixes: ["ghcr.io/demo-org/"], revision: 3})

      expect(Ehosctl.GitHubAppMock, :register, fn _request ->
        {:ok, installed} = Process.get({Platform, :installed})

        Process.put(
          {Platform, :installed},
          {:ok, %{installed | mark: @moved, allowed_image_prefixes: nil}}
        )

        {:ok, @registered}
      end)

      assert ehosctl(
               ~w(install --installation acme --github-app --github-app-owner EmpoweredHouse),
               opts
             ) ==
               {1, "",
                "ehosctl: The Helm release of EHOS on acme changed while ehosctl waited: another " <>
                  "command installed or upgraded it. ehosctl wrote nothing. Delete the GitHub " <>
                  "App EHOS acme a1b2c3 on GitHub: https://github.com/apps/ehos-acme-a1b2c3. " <>
                  "Then run this command again.\n"}

      refute_received {:server, _server}
    end

    test "is not installed when the release cannot be read again after GitHub registered it, and names it to delete",
         %{opts: opts} do
      runs(%{running: @running_0_40, revision: 3})

      expect(Ehosctl.GitHubAppMock, :register, fn _request ->
        Process.put({Platform, :installed}, {:error, "The tunnel to acme is closed."})
        {:ok, @registered}
      end)

      assert ehosctl(
               ~w(install --installation acme --github-app --github-app-owner EmpoweredHouse),
               opts
             ) ==
               {1, "",
                "ehosctl: The tunnel to acme is closed. Delete the GitHub App EHOS acme a1b2c3 on " <>
                  "GitHub: https://github.com/apps/ehos-acme-a1b2c3.\n"}

      refute_received {:server, _server}
    end

    test "is kept from the running EHOS, with the secret the cluster holds or GITHUB_APP_CLIENT_SECRET",
         %{opts: opts} do
      runs(%{running: @running_0_40, github_app: "Iv23liAbC"})

      {0, _stdout, ""} = ehosctl(~w(install --installation acme), opts)

      assert_server(opts, %{
        name: "acme",
        installed: @running_0_40,
        github_app: %{"client_id" => "Iv23liAbC"}
      })

      stub_env(Map.put(@env, "GITHUB_APP_CLIENT_SECRET", "rotated"))
      {0, _stdout, ""} = ehosctl(~w(install --installation acme), opts)

      assert_server(opts, %{
        name: "acme",
        installed: @running_0_40,
        github_app: %{"client_id" => "Iv23liAbC", "client_secret" => "rotated"}
      })
    end

    test "replaces the running EHOS's app only once the person says yes", %{opts: opts} do
      runs(%{running: @running_0_40, github_app: "Iv23liOld"})
      test = self()

      stub(Ehosctl.TerminalMock, :gets, fn question ->
        send(test, {:asked, question})
        "n\n"
      end)

      # T-58: asked before the installation's Lease, so an open question holds nothing.
      stub(Ehosctl.ClusterLeaseMock, :read, fn _platform ->
        send(test, :lease_read)
        {:ok, nil}
      end)

      assert ehosctl(~w(install --installation acme --github-app), opts) ==
               {0, "· ehosctl changed nothing.\n", ""}

      refute_received :lease_read

      assert_received {:asked, question}

      assert question ==
               "EHOS on acme has a GitHub App already. The new app replaces it, and the GitHub " <>
                 "accounts that people linked stay linked. The old app stays on GitHub until " <>
                 "you delete it. Register a new GitHub App? [y/N] "

      refute_received {:server, _server}

      expect(Ehosctl.GitHubAppMock, :register, fn _request -> {:ok, @registered} end)
      {0, _stdout, ""} = ehosctl(~w(install --installation acme --github-app --yes), opts)

      assert_server(opts, %{
        name: "acme",
        installed: @running_0_40,
        github_app: %{"client_id" => "Iv23liAbC", "client_secret" => "the-client-secret"}
      })
    end

    test "says to delete the app GitHub made when the install fails", %{opts: opts} do
      Process.put({Platform, :answer}, {:error, "Helm could not install the chart."})
      expect(Ehosctl.GitHubAppMock, :register, fn _request -> {:ok, @registered} end)

      {1, "", stderr} = ehosctl(~w(install --installation acme --github-app --yes), opts)

      assert stderr =~
               "GitHub made the GitHub App EHOS acme a1b2c3, and EHOS does not use it. The " <>
                 "cluster may hold its client secret now, which the next install then refuses " <>
                 "to keep for the app EHOS runs with: run the command again, or give " <>
                 "GITHUB_APP_CLIENT_SECRET of that app. If you do not run it again with " <>
                 "--github-app, delete the new app on GitHub: " <>
                 "https://github.com/apps/ehos-acme-a1b2c3"

      refute stderr =~ "the-client-secret"
    end

    # Another user of the computer can register an app of the same name under their own account:
    # without --github-app-owner, the person sees the account and says yes before EHOS uses it.
    test "asks before it installs EHOS with an app whose owner no option named", %{opts: opts} do
      test = self()
      expect(Ehosctl.GitHubAppMock, :register, fn _request -> {:ok, @registered} end)

      stub(Ehosctl.TerminalMock, :gets, fn question ->
        send(test, {:asked, question})
        "n\n"
      end)

      assert ehosctl(~w(install --installation acme --github-app), opts) ==
               {3, "",
                "ehosctl: You did not install EHOS with the GitHub App EHOS acme a1b2c3 of " <>
                  "acme-corp. Delete it on GitHub: https://github.com/apps/ehos-acme-a1b2c3. " <>
                  "ehosctl changed nothing.\n"}

      assert_received {:asked,
                       "GitHub made the GitHub App EHOS acme a1b2c3 under the GitHub account " <>
                         "acme-corp. Install EHOS with it? [y/N] "}

      refute_received {:server, _server}
    end

    # Helm can apply the new client id in a revision that fails or never ends, while the revision
    # that runs still names the old one: deleting the app could break what Helm applied.
    test "does not say to delete the app GitHub made when Helm's last revision may use it",
         %{opts: opts} do
      # A pending revision's :applied reads the image of EHOS, not the client id.
      for applied <- [nil, false],
          last <- [
            %{revision: 5, status: "failed", description: "context deadline exceeded"},
            %{
              revision: 5,
              status: "pending-upgrade",
              description: "Preparing upgrade",
              applied: applied
            }
          ] do
        Process.put({Platform, :answer}, {:error, "Helm could not install the chart."})
        expect(Ehosctl.GitHubAppMock, :register, fn _request -> {:ok, @registered} end)
        runs(%{github_app: "Iv23liOld"})
        Process.put({Platform, :installed_after}, %{last: last})

        {1, "", stderr} = ehosctl(~w(install --installation acme --github-app --yes), opts)

        assert stderr =~
                 "GitHub made the GitHub App EHOS acme a1b2c3 " <>
                   "(https://github.com/apps/ehos-acme-a1b2c3), and ehosctl could not tell " <>
                   "whether EHOS runs with it. Keep it: once the Helm release ehos has a " <>
                   "deployed revision again, EHOS uses it if governance.github.app.clientId " <>
                   "there is Iv23liAbC."

        refute stderr =~ ~r/delete/i
      end
    end

    # Helm gave EHOS the new app's client id before a later step failed: the app is EHOS's now.
    test "says to keep the app GitHub made when EHOS runs with it after a failed install",
         %{opts: opts} do
      Process.put({Platform, :answer}, {:error, "The console did not become ready."})
      expect(Ehosctl.GitHubAppMock, :register, fn _request -> {:ok, @registered} end)
      runs(%{github_app: "Iv23liOld"})

      # What runs, read again after the failure, has the new client id.
      Process.put({Platform, :installed_after}, %{github_app: "Iv23liAbC"})

      {1, "", stderr} = ehosctl(~w(install --installation acme --github-app --yes), opts)

      assert stderr =~
               "EHOS runs with the new GitHub App EHOS acme a1b2c3: keep it " <>
                 "(https://github.com/apps/ehos-acme-a1b2c3)."

      refute stderr =~ "Delete"
    end

    test "registers nothing when a check refuses the install", %{opts: opts} do
      for {args, env, said} <- [
            {~w(--version 0.39.0 --github-app), @env,
             "EHOS 0.39.0 has no GitHub App: --github-app needs EHOS 0.40.0 or later. Install " <>
               "0.40.0 or later. ehosctl changed nothing."},
            {~w(--github-app-owner EmpoweredHouse), @env,
             "--github-app-owner names the owner of the GitHub App that --github-app " <>
               "registers. Give --github-app with it, or leave it out. ehosctl changed nothing."},
            {~w(--github-app --github-app-owner a/b), @env,
             "--github-app-owner must be the name of a GitHub organization, and \"a/b\" is not " <>
               "one. ehosctl changed nothing."},
            {~w(--github-app), Map.put(@env, "GITHUB_APP_CLIENT_SECRET", "s"),
             "GITHUB_APP_CLIENT_SECRET is set, but --github-app registers a new GitHub App " <>
               "with a secret of its own. Unset GITHUB_APP_CLIENT_SECRET. ehosctl changed " <>
               "nothing."},
            {[], Map.put(@env, "GITHUB_APP_CLIENT_SECRET", "s"),
             "GITHUB_APP_CLIENT_SECRET is set, but EHOS has no GitHub App to use it with. Give " <>
               "--github-app to register one, or unset GITHUB_APP_CLIENT_SECRET. ehosctl " <>
               "changed nothing."}
          ] do
        stub_env(env)

        assert ehosctl(["install", "--installation", "acme" | args], opts) ==
                 {2, "", "ehosctl: #{said}\n"},
               inspect(args)
      end

      refute_received {:server, _server}
    end
  end

  # eh-os D-237: the chart allows the images of the organization that owns the GitHub App.
  describe "install's GitHub App owner" do
    setup %{github: github, opts: opts} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release("0.42.0"), release("0.41.0")])

      File.write!(
        Path.join([opts[:home], "acme", "tunnel.json"]),
        ~s({"address": "192.0.2.7"})
      )

      :ok
    end

    @running_0_42 %{"version" => "0.42.0", "image" => @image, "chart" => @chart}
    @running_0_41 %{"version" => "0.41.0", "image" => @image, "chart" => @chart}
    @of_org %{
      "name" => "EHOS acme a1b2c3",
      "html_url" => "https://github.com/apps/ehos-acme-a1b2c3",
      "owner" => "Client-Org",
      "client_id" => "Iv23liAbC",
      "client_secret" => "the-client-secret"
    }

    test "is written when --github-app-owner names it, and said to allow its images",
         %{opts: opts} do
      expect(Ehosctl.GitHubAppMock, :register, fn _request -> {:ok, @of_org} end)

      assert ehosctl(
               ~w(install --installation acme --github-app --github-app-owner Client-Org),
               opts
             ) ==
               {0,
                installed("acme") <>
                  "\nPeople link their GitHub accounts through the GitHub App EHOS acme " <>
                  "a1b2c3: https://github.com/apps/ehos-acme-a1b2c3\n" <>
                  "EHOS allows the images under ghcr.io/client-org/ in every environment, " <>
                  "because the organization Client-Org owns the GitHub App.\n", ""}

      assert_server(opts, %{
        name: "acme",
        installed: @running_0_42,
        github_app: %{
          "client_id" => "Iv23liAbC",
          "client_secret" => "the-client-secret",
          "owner" => "Client-Org"
        }
      })
    end

    # A person's account, or whoever registered an app of the same name first, is not allowed.
    test "is not written for an app under a person's account", %{opts: opts} do
      expect(Ehosctl.GitHubAppMock, :register, fn _request ->
        {:ok, %{@of_org | "owner" => "someone"}}
      end)

      assert ehosctl(~w(install --installation acme --github-app --yes), opts) ==
               {0, installed("acme") <> app_line(), ""}

      assert_server(opts, %{
        name: "acme",
        installed: @running_0_42,
        github_app: %{"client_id" => "Iv23liAbC", "client_secret" => "the-client-secret"}
      })
    end

    # Its chart ignores the value: the person is told that the images are not allowed.
    test "is not written for an EHOS before 0.42.0, and says so", %{opts: opts} do
      expect(Ehosctl.GitHubAppMock, :register, fn _request -> {:ok, @of_org} end)

      assert ehosctl(
               ~w(install --installation acme --version 0.41.0 --github-app --github-app-owner Client-Org),
               opts
             ) ==
               {0,
                installed("acme") <>
                  app_line() <>
                  "EHOS 0.41.0 does not allow the images under ghcr.io/client-org/. EHOS " <>
                  "0.42.0 or later allows the images of the organization that owns the GitHub " <>
                  "App. To allow them now, give `--allowed-image-prefix ghcr.io/client-org/`.\n",
                ""}

      assert_server(opts, %{
        name: "acme",
        installed: @running_0_41,
        github_app: %{"client_id" => "Iv23liAbC", "client_secret" => "the-client-secret"}
      })

      # Allowed by the operator's list, they are not said to be refused.
      expect(Ehosctl.GitHubAppMock, :register, fn _request -> {:ok, @of_org} end)

      assert ehosctl(
               ~w(install --installation acme --version 0.41.0 --github-app --github-app-owner Client-Org --allowed-image-prefix ghcr.io/client-org/),
               opts
             ) == {0, installed("acme") <> app_line(), ""}

      assert_server(opts, %{
        name: "acme",
        installed: @running_0_41,
        allowed_image_prefixes: ["ghcr.io/client-org/"],
        github_app: %{"client_id" => "Iv23liAbC", "client_secret" => "the-client-secret"}
      })
    end

    test "is kept from the running EHOS with its app", %{opts: opts} do
      runs(%{running: @running_0_42, github_app: "Iv23liAbC", github_app_owner: "Client-Org"})

      assert ehosctl(~w(install --installation acme), opts) == {0, installed("acme"), ""}

      assert_server(opts, %{
        name: "acme",
        installed: @running_0_42,
        github_app: %{"client_id" => "Iv23liAbC", "owner" => "Client-Org"}
      })
    end

    test "is kept, with no prefix moved, for a new app of the same organization in other letters",
         %{opts: opts} do
      runs(%{running: @running_0_42, github_app: "Iv23liOld", github_app_owner: "Client-Org"})

      expect(Ehosctl.GitHubAppMock, :register, fn _request ->
        {:ok, %{@of_org | "owner" => "client-org"}}
      end)

      assert ehosctl(
               ~w(install --installation acme --github-app --github-app-owner client-org --yes),
               opts
             ) ==
               {0,
                installed("acme") <>
                  app_line() <>
                  "EHOS allows the images under ghcr.io/client-org/ in every environment, " <>
                  "because the organization client-org owns the GitHub App.\n", ""}

      assert_server(opts, %{
        name: "acme",
        installed: @running_0_42,
        github_app: %{
          "client_id" => "Iv23liAbC",
          "client_secret" => "the-client-secret",
          "owner" => "client-org"
        }
      })
    end

    # Pods that run the old organization's images start again after a restart, as before;
    # --no-allowed-image-prefixes does not take them away either.
    test "of the app replaced moves into the allowed image prefixes, with the command that removes it",
         %{opts: opts} do
      for {args, registered, prefixes, given, owner} <- [
            {~w(--github-app-owner Client-Org), @of_org, ["registry.example/team/"], [],
             "Client-Org"},
            {[], %{@of_org | "owner" => "someone"}, nil, [], nil},
            {[], %{@of_org | "owner" => "someone"}, ["registry.example/team/"],
             ~w(--no-allowed-image-prefixes), nil}
          ] do
        runs(%{
          running: @running_0_42,
          github_app: "Iv23liOld",
          github_app_owner: "Old-Org",
          allowed_image_prefixes: prefixes
        })

        expect(Ehosctl.GitHubAppMock, :register, fn _request -> {:ok, registered} end)

        assert ehosctl(
                 ["install", "--installation", "acme", "--github-app" | args] ++
                   given ++ ~w(--yes),
                 opts
               ) ==
                 {0,
                  installed("acme") <>
                    "\nThe images under ghcr.io/old-org/ stay allowed: ehosctl added the " <>
                    "prefix to the allowed image prefixes, so that applications that use them " <>
                    "keep running. When no application uses them, remove the prefix with " <>
                    "`#{removal("ghcr.io/old-org/")}`.\n" <>
                    app_line() <> owner_line(owner), ""}

        assert_server(opts, %{
          name: "acme",
          installed: @running_0_42,
          allowed_image_prefixes:
            if(given == [], do: prefixes || [], else: []) ++ ["ghcr.io/old-org/"],
          github_app:
            Map.merge(
              %{"client_id" => "Iv23liAbC", "client_secret" => "the-client-secret"},
              if(owner, do: %{"owner" => owner}, else: %{})
            )
        })
      end
    end

    test "of the app replaced is not moved when the allowed image prefixes have it or it is EHOS's own",
         %{opts: opts} do
      for {old, prefixes} <- [
            {"Old-Org", ["ghcr.io/old-org/"]},
            {"EmpoweredHouse", nil}
          ] do
        runs(%{
          running: @running_0_42,
          github_app: "Iv23liOld",
          github_app_owner: old,
          allowed_image_prefixes: prefixes
        })

        expect(Ehosctl.GitHubAppMock, :register, fn _request ->
          {:ok, %{@of_org | "owner" => "someone"}}
        end)

        assert ehosctl(~w(install --installation acme --github-app --yes), opts) ==
                 {0, installed("acme") <> app_line(), ""}

        assert_server(opts, %{
          name: "acme",
          installed: @running_0_42,
          allowed_image_prefixes: prefixes,
          github_app: %{"client_id" => "Iv23liAbC", "client_secret" => "the-client-secret"}
        })
      end
    end

    # One set by hand with Helm: the chart allowed its images, so they stay allowed.
    test "with no app is not kept, and its prefix moves", %{opts: opts} do
      runs(%{running: @running_0_42, github_app_owner: "Old-Org"})

      assert ehosctl(~w(install --installation acme), opts) ==
               {0,
                installed("acme") <>
                  "\nThe images under ghcr.io/old-org/ stay allowed: ehosctl added the prefix " <>
                  "to the allowed image prefixes, so that applications that use them keep " <>
                  "running. When no application uses them, remove the prefix with " <>
                  "`#{removal("ghcr.io/old-org/")}`.\n", ""}

      assert_server(opts, %{
        name: "acme",
        installed: @running_0_42,
        allowed_image_prefixes: ["ghcr.io/old-org/"]
      })
    end

    # Helm deployed the new app with the old prefix moved before a later step failed: a run
    # again sees no change of owner, so this is the one time the removal is said.
    test "of the app replaced is said moved, with the command that removes it, when the install fails after Helm",
         %{opts: opts} do
      Process.put({Platform, :answer}, {:error, "The console did not become ready."})
      runs(%{running: @running_0_42, github_app: "Iv23liOld", github_app_owner: "Old-Org"})
      expect(Ehosctl.GitHubAppMock, :register, fn _request -> {:ok, @of_org} end)

      Process.put({Platform, :installed_after}, %{
        github_app: "Iv23liAbC",
        github_app_owner: "Client-Org",
        allowed_image_prefixes: ["ghcr.io/old-org/"]
      })

      {1, "", stderr} =
        ehosctl(
          ~w(install --installation acme --github-app --github-app-owner Client-Org --yes),
          opts
        )

      assert stderr ==
               "ehosctl: The console did not become ready. The images under ghcr.io/old-org/ " <>
                 "stay allowed: ehosctl added the prefix to the allowed image prefixes, so " <>
                 "that applications that use them keep running. When no application uses " <>
                 "them, remove the prefix with `#{removal("ghcr.io/old-org/")}`." <>
                 kept_app() <> "\n"
    end

    # Helm left a revision that failed or did not end, and the release that is deployed is the
    # old one: whether the prefix runs cannot be read, so it is said as possible.
    test "of the app replaced is said possibly moved when Helm's revision did not end",
         %{opts: opts} do
      for last <- [
            %{revision: 5, status: "failed", description: "context deadline exceeded"},
            %{revision: 5, status: "pending-upgrade", description: "Preparing upgrade"}
          ] do
        Process.put({Platform, :answer}, {:error, "Helm could not install the chart."})
        runs(%{running: @running_0_42, github_app: "Iv23liOld", github_app_owner: "Old-Org"})
        expect(Ehosctl.GitHubAppMock, :register, fn _request -> {:ok, @of_org} end)
        Process.put({Platform, :installed_after}, %{last: last})

        {1, "", stderr} =
          ehosctl(
            ~w(install --installation acme --github-app --github-app-owner Client-Org --yes),
            opts
          )

        assert stderr ==
                 "ehosctl: Helm could not install the chart. ehosctl could not tell whether " <>
                   "EHOS allows the images under ghcr.io/old-org/ now: Helm may have added " <>
                   "the prefix to the allowed image prefixes. Once the Helm release ehos has " <>
                   "a deployed revision again, if its allowed image prefixes hold the prefix " <>
                   "and no application uses the images, remove the prefix with " <>
                   "`#{removal("ghcr.io/old-org/")}`. GitHub made the GitHub App EHOS acme " <>
                   "a1b2c3 (https://github.com/apps/ehos-acme-a1b2c3), and ehosctl could not " <>
                   "tell whether EHOS runs with it. Keep it: once the Helm release ehos has a " <>
                   "deployed revision again, EHOS uses it if governance.github.app.clientId " <>
                   "there is Iv23liAbC.\n"
      end
    end

    # A revision that an earlier command left failed, and this install failed before Helm.
    test "of the app replaced is not said moved when Helm wrote no revision since the install read",
         %{opts: opts} do
      failed = %{revision: 5, status: "failed", description: "context deadline exceeded"}
      Process.put({Platform, :answer}, {:error, "k3s did not restart."})

      runs(%{
        running: @running_0_42,
        github_app: "Iv23liOld",
        github_app_owner: "Old-Org",
        last: failed,
        mark: %{revision: 5, status: "failed", updated: "2026-12-15T09:00:00+00:00"}
      })

      expect(Ehosctl.GitHubAppMock, :register, fn _request -> {:ok, @of_org} end)

      {1, "", stderr} =
        ehosctl(
          ~w(install --installation acme --github-app --github-app-owner Client-Org --yes),
          opts
        )

      refute stderr =~ "ghcr.io/old-org/"
    end

    # The person named the old prefix to remove: the move would put it back.
    test "of the app replaced is not moved back when --remove-allowed-image-prefix names it",
         %{opts: opts} do
      runs(%{
        running: @running_0_42,
        github_app: "Iv23liOld",
        github_app_owner: "Old-Org",
        allowed_image_prefixes: ["ghcr.io/old-org/"]
      })

      expect(Ehosctl.GitHubAppMock, :register, fn _request -> {:ok, @of_org} end)

      assert ehosctl(
               ~w(install --installation acme --github-app --github-app-owner Client-Org --remove-allowed-image-prefix ghcr.io/old-org/ --yes),
               opts
             ) == {0, installed("acme") <> app_line() <> owner_line("Client-Org"), ""}

      assert_server(opts, %{
        name: "acme",
        installed: @running_0_42,
        allowed_image_prefixes: nil,
        github_app: %{
          "client_id" => "Iv23liAbC",
          "client_secret" => "the-client-secret",
          "owner" => "Client-Org"
        }
      })
    end

    test "of the app replaced is not said moved when the install fails before Helm wrote it",
         %{opts: opts} do
      Process.put({Platform, :answer}, {:error, "Helm could not install the chart."})
      runs(%{running: @running_0_42, github_app: "Iv23liOld", github_app_owner: "Old-Org"})
      expect(Ehosctl.GitHubAppMock, :register, fn _request -> {:ok, @of_org} end)

      {1, "", stderr} =
        ehosctl(
          ~w(install --installation acme --github-app --github-app-owner Client-Org --yes),
          opts
        )

      refute stderr =~ "ghcr.io/old-org/"
    end
  end

  describe "install's --remove-allowed-image-prefix" do
    setup %{github: github, opts: opts} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release("0.42.0")])

      File.write!(
        Path.join([opts[:home], "acme", "tunnel.json"]),
        ~s({"address": "192.0.2.7"})
      )

      :ok
    end

    # It names the prefix alone, so a list changed since is kept as it is now (ehos-tools#1664).
    test "removes one prefix from the list that runs, and the others stay", %{opts: opts} do
      runs(%{
        running: @running_0_42,
        allowed_image_prefixes: ["ghcr.io/old-org/", "registry.example/team/"]
      })

      assert ehosctl(
               ~w(install --installation acme --version 0.42.0 --remove-allowed-image-prefix ghcr.io/old-org/),
               opts
             ) == {0, installed("acme"), ""}

      assert_server(opts, %{
        name: "acme",
        installed: @running_0_42,
        allowed_image_prefixes: ["registry.example/team/"]
      })
    end

    test "removes a prefix given twice once", %{opts: opts} do
      runs(%{running: @running_0_42, allowed_image_prefixes: ["ghcr.io/old-org/", "ghcr.io/x/"]})

      assert ehosctl(
               ~w(install --installation acme --remove-allowed-image-prefix ghcr.io/old-org/ --remove-allowed-image-prefix ghcr.io/old-org/),
               opts
             ) == {0, installed("acme"), ""}

      assert_server(opts, %{
        name: "acme",
        installed: @running_0_42,
        allowed_image_prefixes: ["ghcr.io/x/"]
      })
    end

    test "removes the last prefix, and EHOS's own images stay allowed alone", %{opts: opts} do
      runs(%{running: @running_0_42, allowed_image_prefixes: ["ghcr.io/old-org/"]})

      assert ehosctl(
               ~w(install --installation acme --remove-allowed-image-prefix ghcr.io/old-org/),
               opts
             ) == {0, installed("acme"), ""}

      assert_server(opts, %{name: "acme", installed: @running_0_42, allowed_image_prefixes: nil})
    end

    test "is refused for a prefix the list that runs does not hold, naming the list",
         %{opts: opts} do
      for {prefixes, holds} <- [
            {["registry.example/team/"], "registry.example/team/"},
            {nil, "none"}
          ] do
        runs(%{running: @running_0_42, allowed_image_prefixes: prefixes})

        assert ehosctl(
                 ~w(install --installation acme --remove-allowed-image-prefix ghcr.io/old-org/),
                 opts
               ) ==
                 {2, "",
                  "ehosctl: The allowed image prefixes of the EHOS that runs do not hold " <>
                    "ghcr.io/old-org/, so ehosctl cannot remove it. They hold: #{holds}. " <>
                    "EHOS's own prefix and the prefix of the GitHub App's owner are not in " <>
                    "the list. Nothing was changed.\n"}

        refute_received {:server, _server}
      end
    end

    # Before the cluster is read or a GitHub App is registered.
    test "is refused with --allowed-image-prefix or --no-allowed-image-prefixes, and in another form",
         %{opts: opts} do
      for {args, refusal} <- [
            {~w(--allowed-image-prefix registry.example/team/),
             "ehosctl: --remove-allowed-image-prefix takes prefixes out of the list that runs, " <>
               "and --allowed-image-prefix and --no-allowed-image-prefixes replace the list. " <>
               "Give one of them.\n"},
            {~w(--no-allowed-image-prefixes),
             "ehosctl: --remove-allowed-image-prefix takes prefixes out of the list that runs, " <>
               "and --allowed-image-prefix and --no-allowed-image-prefixes replace the list. " <>
               "Give one of them.\n"}
          ] do
        assert ehosctl(
                 ["install", "--remove-allowed-image-prefix", "ghcr.io/old-org/" | args],
                 opts
               ) == {2, "", refusal}

        refute_received {:installed, _opts}
      end

      {2, "", "ehosctl: " <> _refusal} =
        ehosctl(~w(install --remove-allowed-image-prefix registry/), opts)

      refute_received {:installed, _opts}
    end
  end

  # The command that removes `prefix` from acme's list, on the version it runs (eh-os D-237).
  defp removal(prefix),
    do:
      "ehosctl install --installation acme --version 0.42.0 " <>
        "--remove-allowed-image-prefix #{prefix}"

  # What install says after a failure when EHOS runs with the app @of_org names.
  defp kept_app,
    do:
      " EHOS runs with the new GitHub App EHOS acme a1b2c3: keep it " <>
        "(https://github.com/apps/ehos-acme-a1b2c3)."

  # What install says of the app @of_org names, after the install's own text.
  defp app_line,
    do:
      "\nPeople link their GitHub accounts through the GitHub App EHOS acme a1b2c3: " <>
        "https://github.com/apps/ehos-acme-a1b2c3\n"

  defp owner_line(nil), do: ""

  defp owner_line(owner),
    do:
      "EHOS allows the images under ghcr.io/#{String.downcase(owner)}/ in every environment, " <>
        "because the organization #{owner} owns the GitHub App.\n"

  describe "github_app/3" do
    setup do
      {:ok, parsed} = Optimus.parse(Optimus.new!(Ehosctl.Install.spec()), [])
      %{parsed: parsed}
    end

    test "keeps the running app, and refuses a move to an EHOS without one while there is one",
         %{parsed: parsed} do
      assert Ehosctl.Install.github_app(parsed, "Iv23liAbC", "0.40.0") ==
               {:ok, %{"client_id" => "Iv23liAbC"}}

      assert Ehosctl.Install.github_app(parsed, nil, "0.39.0") == {:ok, nil}

      assert Ehosctl.Install.github_app(parsed, "Iv23liAbC", "0.39.0") ==
               {:error, :invalid,
                "EHOS on this server has a GitHub App, and EHOS 0.39.0 cannot use it: no one " <>
                  "could link a GitHub account. Install 0.40.0 or later. ehosctl changed nothing."}

      assert Ehosctl.Install.github_app(parsed, :unreadable, "0.40.0") ==
               {:error, :invalid,
                "EHOS on this server runs with a GitHub App setting that ehosctl did not " <>
                  "write. Register a new app with ehosctl install --github-app or ehosctl " <>
                  "upgrade --github-app. ehosctl changed nothing."}
    end
  end

  # eh-os D-229: the installer keeps the list Traefik's release has when none is given.
  describe "install's uncapped addresses" do
    test "are given to the platform, left to it when none are given, and emptied when asked", %{
      opts: opts
    } do
      {0, _stdout, ""} =
        ehosctl(
          ~w(install --ingress-uncapped 203.0.113.7 --ingress-uncapped 198.51.100.0/24),
          opts
        )

      assert_server(opts, %{ingress_uncapped: ["203.0.113.7", "198.51.100.0/24"]})

      {0, _stdout, ""} = ehosctl(~w(install), opts)
      assert_server(opts, %{ingress_uncapped: nil})

      {0, _stdout, ""} = ehosctl(~w(install --no-ingress-uncapped), opts)
      assert_server(opts, %{ingress_uncapped: []})
    end

    # Before the cluster is read or a GitHub App is registered.
    test "are refused when one is not an IPv4 address or range", %{opts: opts} do
      assert ehosctl(~w(install --ingress-uncapped proxy.example), opts) ==
               {2, "",
                "ehosctl: \"proxy.example\" is not an IPv4 address or range. Give an address, " <>
                  "such as 203.0.113.7, or a range in CIDR notation, such as 198.51.100.0/24. " <>
                  "Nothing was changed\n"}

      refute_received {:installed, _opts}
      refute_received {:server, _server}
    end

    test "are refused with --no-ingress-uncapped at once", %{opts: opts} do
      assert ehosctl(~w(install --ingress-uncapped 203.0.113.7 --no-ingress-uncapped), opts) ==
               {2, "",
                "ehosctl: --no-ingress-uncapped removes all uncapped addresses, so it takes no " <>
                  "--ingress-uncapped. Give one of them.\n"}

      refute_received {:server, _server}
    end
  end

  # The role `ei` stays as the running EHOS has it, since Helm would otherwise stop it.
  describe "install's role ei" do
    setup %{github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release("0.52.0"), release("0.51.0")])
      %{running: %{@running | "version" => "0.52.0"}}
    end

    test "is given to the platform, and what EHOS runs with is kept, with the names of its Secrets",
         %{opts: opts, running: running} do
      {0, _stdout, ""} = ehosctl(~w(install), opts)
      assert_server(opts, %{installed: running, ei: nil})

      {0, _stdout, ""} = ehosctl(~w(install --ei), opts)
      assert_server(opts, %{installed: running, ei: true})

      secrets = %{
        own_secrets: %{
          "ei.pseudonymKey.existingSecret" => "office-pseudonyms",
          "ei.cursorKey.existingSecret" => "office-cursors"
        }
      }

      runs(Map.merge(%{running: running, ei: true}, secrets))

      {0, _stdout, ""} = ehosctl(~w(install), opts)
      assert_server(opts, Map.merge(%{installed: running, ei: true}, secrets))

      {0, _stdout, ""} = ehosctl(~w(install --no-ei), opts)
      assert_server(opts, Map.merge(%{installed: running, ei: false}, secrets))
    end

    # Helm can have applied the later revision. With the deployed one's setting, a role that a
    # person stopped would run again, and production data would leave the installation.
    test "is asked for while a later revision has another setting, or stops the role unread", %{
      opts: opts,
      running: running
    } do
      last = %{revision: 5, status: "failed", description: "context deadline exceeded"}
      other = %{failed_ei: 5, failed_version: "0.52.0", last: last}
      on_4 = %{running: running, revision: 4}

      for {now, why} <- [
            {on_4 |> Map.merge(other) |> Map.put(:ei, true),
             "The role runs in revision 4 of Helm, the last deployed one. Revision 5 came later " <>
               "and stops it, and Helm can have applied that one."},
            {on_4 |> Map.merge(other) |> Map.put(:ei, false),
             "The role does not run in revision 4 of Helm, the last deployed one. Revision 5 " <>
               "came later and runs it, and Helm can have applied that one."},
            {other,
             "Helm has no deployed revision of EHOS. The role runs in revision 5, and Helm can " <>
               "have applied that one."},
            {Map.merge(on_4, %{ei: true, unchecked: [5], last: %{last | revision: 15}}),
             "The role runs in revision 4 of Helm, the last deployed one. ehosctl could not read " <>
               "each later revision, and one of them can have stopped it."}
          ] do
        runs(now)

        assert ehosctl(~w(install --yes), opts) ==
                 {2, "",
                  """
                  ehosctl cannot tell if the role ei runs. ehosctl changed nothing.
                    #{why} While the role runs, production data can leave the installation.
                  What to do:
                    Give --no-ei to stop the role, or --ei to run it.
                  """}

        refute_received {:server, _server}

        for {flag, ei} <- [{"--no-ei", false}, {"--ei", true}] do
          assert {0, _stdout, "! The last attempt, revision " <> _} =
                   ehosctl(["install", flag, "--yes"], opts)

          assert_server(opts, %{installed: running, ei: ei, expected_mark: nil})
        end
      end
    end

    test "stays off over a later revision that nobody read", %{opts: opts, running: running} do
      for off <- [false, nil] do
        runs(%{running: running, revision: 4, ei: off, unchecked: [5]})

        assert {0, _stdout, ""} = ehosctl(~w(install --yes), opts)
        assert_server(opts, %{installed: running, ei: off, expected_mark: nil})
      end
    end

    test "is not said to be stopped, when the install that stops it fails", %{
      opts: opts,
      running: running
    } do
      unsure =
        " ehosctl did not confirm that the role ei stopped. While it runs, production data can " <>
          "leave the installation."

      # The install lost its Lease after Helm deployed the revision.
      after_helm = %EhosPlatform.Failure{said: "Another command took over.", applied: true}

      for {now, argv, answer, said} <- [
            {%{ei: true}, ~w(install --no-ei), "Helm failed.", "Helm failed." <> unsure},
            # The messages of the platform can end with no full stop.
            {%{ei: true}, ~w(install --no-ei), "Set GHCR_TOKEN to a new token",
             "Set GHCR_TOKEN to a new token." <> unsure},
            {%{ei: false, failed_ei: 5}, ~w(install --no-ei), "Helm failed.",
             "Helm failed." <> unsure},
            {%{ei: false, unchecked: [5]}, ~w(install --no-ei --yes), "Helm failed.",
             "Helm failed." <> unsure},
            {%{ei: true}, ~w(install), "Helm failed.", "Helm failed."},
            {%{ei: false}, ~w(install --no-ei), "Helm failed.", "Helm failed."},
            {%{ei: nil, unchecked: [5]}, ~w(install --yes), "Helm failed.", "Helm failed."},
            {%{ei: true}, ~w(install --no-ei), after_helm, "Another command took over."}
          ] do
        runs(Map.put(now, :running, running))
        Process.put({Platform, :answer}, {:error, answer})

        assert {1, "", stderr} = ehosctl(argv, opts)
        assert {now, argv, hd(String.split(stderr, "\n"))} == {now, argv, "ehosctl: " <> said}
      end
    end

    test "is refused both ways at once", %{opts: opts} do
      assert ehosctl(~w(install --ei --no-ei), opts) ==
               {2, "", "ehosctl: Give --ei or --no-ei, not both.\n"}

      refute_received {:server, _server}
    end

    test "is refused for an EHOS that has no such role", %{opts: opts} do
      for flag <- ~w(--ei --no-ei) do
        assert ehosctl(["install", "--version", "0.51.0", flag], opts) ==
                 {2, "",
                  "ehosctl: EHOS 0.51.0 has no role ei, which starts in 0.52.0. Leave out " <>
                    "#{flag}, or install 0.52.0 or later.\n"}
      end

      refute_received {:server, _server}
    end

    test "warns of the pseudonym key once on each machine", %{opts: opts} do
      Process.put({Platform, :report}, %EhosPlatform.Report{
        outcome: "EHOS is running at https://ehos.acme.example.",
        secrets: [
          %EhosPlatform.Secret{
            kind: :ei_pseudonym_key,
            place: "ehos-system/ehos-ei-pseudonym-key"
          }
        ]
      })

      {0, first, ""} = ehosctl(~w(install --installation acme --ei), opts)
      {0, second, ""} = ehosctl(~w(install --installation acme --ei), opts)

      warning = "! If the pseudonym key is lost after a recipient has read"
      assert first =~ warning
      refute second =~ warning

      {:ok, config} = Config.read(opts[:config_dir])
      assert config.installations["acme"]["warned"] == ["ei_pseudonym_key"]
    end
  end

  # eh-os D-257: as `upgrade` keeps it.
  test "install keeps the Secret the installation names for the key of second factors",
       %{opts: opts} do
    runs(%{running: @running, second_factor_key_secret: "ehos-second-factor-key-restored"})

    assert {0, _installed, ""} = ehosctl(~w(install), opts)
    assert_server(opts, %{second_factor_key_secret: "ehos-second-factor-key-restored"})
  end

  # ehos-tools#1804: with another key or id, OpenBao cannot read its data.
  test "install keeps the other Secrets of the installation's own", %{opts: opts} do
    own = %{
      "secrets.seal.existingSecret" => "office-seal",
      "secrets.seal.currentKeyId" => "ehos-2"
    }

    runs(%{running: @running, own_secrets: own})

    assert {0, _installed, ""} = ehosctl(~w(install), opts)
    assert_server(opts, %{own_secrets: own})
  end

  # ehos-tools#1805: dropped, EHOS would run with a key the chart makes.
  test "install refuses a Secret's name it cannot read, and changes nothing", %{opts: opts} do
    runs(%{
      running: @running,
      second_factor_key_secret: :unreadable,
      own_secrets: %{"secrets.seal.existingSecret" => :unreadable}
    })

    assert ehosctl(~w(install), opts) ==
             {2, "",
              "ehosctl cannot read governance.secondFactorKey.existingSecret and " <>
                "secrets.seal.existingSecret of the Helm release ehos exactly, and without the " <>
                "exact text EHOS would run with another key. Set the text again with Helm and " <>
                "--set-string. ehosctl changed nothing.\n"}

    refute_received {:server, _server}
  end

  # ehos-tools#1812: dropped, EHOS would start on the new, empty database its chart makes.
  test "install refuses a governance database of the installation's own, and changes nothing",
       %{opts: opts} do
    own = ["governance.database.cloudnativepg.enabled", "governance.database.secretName"]
    runs(%{running: @running, own_database: own})

    assert ehosctl(~w(install --yes), opts) ==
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

    refute_received {:server, _server}
  end

  # ehos-tools#1805: OpenBao may have moved to the key of the change that failed.
  test "install refuses after a failed change to OpenBao's key, and changes nothing", %{
    opts: opts
  } do
    runs(%{running: @running, failed_seal: 5})

    assert ehosctl(~w(install), opts) ==
             {2, "",
              "ehosctl: A change to the key of OpenBao, revision 5 of Helm, did not succeed. " <>
                "ehosctl changed nothing.\n  OpenBao can use the key of that change already. " <>
                "ehosctl keeps the settings of the last revision that Helm deployed, and OpenBao " <>
                "could then not open its data.\nWhat to do:\n  Finish the change with Helm, and " <>
                "keep both keys and both ids until it ends. Go back with helm rollback only if " <>
                "OpenBao did not start with the new key: its data names the id of the key. Do " <>
                "not put one key under the id of another. If that change set no new key, and " <>
                "only left out your Secret or an id by mistake, set the values of the last " <>
                "deployed revision again with Helm. " <>
                "Then run this command again.\n"}

    refute_received {:server, _server}
  end

  # ehos-tools#1811: OpenBao's data can outlive the release, and need the key it named.
  test "install refuses over an uninstalled release that had keys of its own, and changes nothing",
       %{opts: opts} do
    last = %{revision: 3, status: "uninstalled", description: "Uninstallation complete"}

    for {names, listed} <- [
          {["secrets.seal.existingSecret=office-seal", "secrets.seal.currentKeyId=2"],
           ": secrets.seal.existingSecret=office-seal, secrets.seal.currentKeyId=2"},
          {[], ""}
        ] do
      runs(%{last: last, removed: %{revision: 3, names: names}})

      assert ehosctl(~w(install --yes), opts) ==
               {2, "",
                "ehosctl: The Helm release ehos was uninstalled, and its last revision, 3, used " <>
                  "other Secrets or ids of keys than ehosctl would give EHOS now#{listed}. " <>
                  "ehosctl changed nothing.\n  The data of EHOS and OpenBao can still be on the " <>
                  "server, and with other keys they could not read it.\nWhat to do:\n  To keep " <>
                  "the data, roll back the Helm release ehos to revision 3, which installs it " <>
                  "again with its keys. If you do not need the data, first write down those " <>
                  "Secrets and ids, because only the history of the release names them. Then " <>
                  "delete the volume of OpenBao and the database of EHOS, if they are there. " <>
                  "This deletes every secret value and every account, and nobody can undo it. " <>
                  "Then uninstall the Helm release ehos again, without --keep-history, which " <>
                  "removes the history. After one of the two, run this command again.\n"}

      refute_received {:server, _server}
    end
  end

  # ehos-tools#1805: a revision that was not read may have changed OpenBao's key.
  test "install asks before it goes on over revisions it did not check", %{opts: opts} do
    warning = {"ehosctl did not check revision 5 of Helm.", "Finish that change first."}
    runs(%{running: @running, unchecked: [5], warnings: [warning]})

    stub(Ehosctl.TerminalMock, :gets, fn question ->
      send(self(), {:asked, question})
      "n\n"
    end)

    assert {0, stdout, stderr} = ehosctl(~w(install), opts)
    assert stdout =~ "ehosctl changed nothing."
    assert stderr =~ "ehosctl did not check revision 5 of Helm."
    assert_received {:asked, "Install EHOS all the same? [y/N] "}
    refute_received {:server, _server}

    assert {0, _installed, _warned} = ehosctl(~w(install --yes), opts)
    refute_received {:asked, _question}
    assert_received {:server, _server}
  end

  test "install refuses when another command changed the release while it asked", %{opts: opts} do
    runs(%{running: @running, unchecked: [5], mark: %{revision: 6}})

    stub(Ehosctl.TerminalMock, :gets, fn _question ->
      runs(%{running: @running, mark: %{revision: 7}})
      "y\n"
    end)

    assert {1, "", stderr} = ehosctl(~w(install), opts)
    assert stderr =~ "Run this command again."
    refute_received {:server, _server}
  end

  # eh-os D-155, ehos-tools#853: the company's domains a person may map an application to, kept
  # from the running EHOS, since Helm would otherwise empty the list.
  describe "install's allowed domains" do
    setup %{github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release("0.27.0"), release("0.26.0")])
      :ok
    end

    @running_0_27 %{"version" => "0.27.0", "image" => @image, "chart" => @chart}

    test "are given to the platform, kept from the running EHOS, and emptied when asked", %{
      opts: opts
    } do
      {0, _stdout, ""} =
        ehosctl(
          ~w(install --allowed-domain client.example --allowed-domain client.co.uk --allowed-domain client.example),
          opts
        )

      assert_server(opts, %{
        installed: @running_0_27,
        allowed_domains: ["client.example", "client.co.uk"]
      })

      {0, _stdout, ""} = ehosctl(~w(install), opts)
      assert_server(opts, %{installed: @running_0_27, allowed_domains: nil})

      runs(%{running: @running_0_27, allowed_domains: ["client.example"]})
      {0, _stdout, ""} = ehosctl(~w(install), opts)
      assert_server(opts, %{installed: @running_0_27, allowed_domains: ["client.example"]})

      {0, _stdout, ""} = ehosctl(~w(install --allowed-domain other.example), opts)
      assert_server(opts, %{installed: @running_0_27, allowed_domains: ["other.example"]})

      {0, _stdout, ""} = ehosctl(~w(install --no-allowed-domains), opts)
      assert_server(opts, %{installed: @running_0_27, allowed_domains: []})
    end

    test "are refused with --no-allowed-domains at once", %{opts: opts} do
      assert ehosctl(~w(install --allowed-domain client.example --no-allowed-domains), opts) ==
               {2, "",
                "ehosctl: --no-allowed-domains removes all allowed domains, so it takes no " <>
                  "--allowed-domain. Give one of them.\n"}

      refute_received {:server, _server}
    end

    test "are refused for an EHOS before 0.27.0, which has none to allow", %{opts: opts} do
      for argv <- [~w(--allowed-domain client.example), ~w(--no-allowed-domains)] do
        assert ehosctl(["install", "--version", "0.26.0" | argv], opts) ==
                 {2, "",
                  "ehosctl: EHOS 0.26.0 has no allowed domains: domains of your company start " <>
                    "in 0.27.0. Leave out --allowed-domain and --no-allowed-domains, or install " <>
                    "0.27.0 or later.\n"}

        refute_received {:server, _server}
      end
    end
  end

  # eh-os D-55, ehos-tools#1646: the registries an environment's image may come from, besides
  # EHOS's own, which the platform always adds.
  describe "install's image prefixes" do
    setup %{github: github} do
      FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release("0.27.0")])
      :ok
    end

    @running_0_27 %{"version" => "0.27.0", "image" => @image, "chart" => @chart}

    test "are given to the platform, kept from the running EHOS, and set back when asked", %{
      opts: opts
    } do
      {0, _stdout, ""} =
        ehosctl(
          ~w(install --allowed-image-prefix ghcr.io/demo-org/ --allowed-image-prefix ghcr.io/empoweredhouse/ --allowed-image-prefix ghcr.io/demo-org/),
          opts
        )

      assert_server(opts, %{
        installed: @running_0_27,
        allowed_image_prefixes: ["ghcr.io/demo-org/"]
      })

      runs(%{running: @running_0_27, allowed_image_prefixes: ["ghcr.io/demo-org/"]})
      {0, _stdout, ""} = ehosctl(~w(install), opts)

      assert_server(opts, %{
        installed: @running_0_27,
        allowed_image_prefixes: ["ghcr.io/demo-org/"]
      })

      {0, _stdout, ""} = ehosctl(~w(install --allowed-image-prefix registry.example/team/), opts)

      assert_server(opts, %{
        installed: @running_0_27,
        allowed_image_prefixes: ["registry.example/team/"]
      })

      {0, _stdout, ""} = ehosctl(~w(install --no-allowed-image-prefixes), opts)
      assert_server(opts, %{installed: @running_0_27, allowed_image_prefixes: nil})
    end

    # A list set by hand in the release's values, which the platform would refuse as if given.
    test "kept from the running EHOS in a form the platform refuses, are refused, naming the options",
         %{opts: opts} do
      runs(%{running: @running_0_27, allowed_image_prefixes: ["registry/"]})

      assert ehosctl(~w(install), opts) ==
               {2, "",
                "ehosctl: The EHOS that runs allows the image prefix \"registry/\", which " <>
                  "ehosctl cannot keep: a prefix is a registry host and a path, in lowercase, " <>
                  "ending in a slash. Replace the list with `ehosctl upgrade` or `ehosctl install`: " <>
                  "give --allowed-image-prefix once for each prefix, or " <>
                  "--no-allowed-image-prefixes. Nothing was changed.\n"}

      refute_received {:server, _server}

      {0, _stdout, ""} = ehosctl(~w(install --no-allowed-image-prefixes), opts)
      assert_server(opts, %{installed: @running_0_27, allowed_image_prefixes: nil})
    end

    test "are refused with --no-allowed-image-prefixes at once", %{opts: opts} do
      assert ehosctl(
               ~w(install --allowed-image-prefix ghcr.io/demo-org/ --no-allowed-image-prefixes),
               opts
             ) ==
               {2, "",
                "ehosctl: --no-allowed-image-prefixes allows EHOS's own images alone, so it " <>
                  "takes no --allowed-image-prefix. Give one of them.\n"}

      refute_received {:server, _server}
    end

    # Before the cluster is read or a GitHub App is registered.
    test "are refused when one is not a registry and a path ending in a slash", %{opts: opts} do
      assert ehosctl(~w(install --allowed-image-prefix ghcr.io/demo-org), opts) ==
               {2, "",
                "ehosctl: \"ghcr.io/demo-org\" is not an image prefix that can be allowed. Give " <>
                  "a registry host and a path, in lowercase, ending in a slash, such as " <>
                  "ghcr.io/client-org/. The host has a dot or a port, or is localhost. A prefix " <>
                  "has no wildcard and at most 200 characters. Nothing was changed\n"}

      refute_received {:installed, _opts}
      refute_received {:server, _server}
    end
  end

  # eh-os D-124: a server on Oracle that moved to a reserved address has a new one, which the
  # console's host of sslip.io, kept from what runs, would not name.
  describe "install on a server whose address changed" do
    setup %{opts: opts} do
      runs(%{running: @running, host: "ehos.192-0-2-1.sslip.io"})
      %{tunnel: Path.join([opts[:home], "trial", "tunnel.json"])}
    end

    test "keeps the host where the address is the same, unknown, or the host no sslip.io name",
         %{opts: opts, tunnel: tunnel} do
      File.write!(tunnel, ~s({"address": "192.0.2.1", "port": 16443}))
      {0, _stdout, ""} = ehosctl(~w(install --version 0.6.0), opts)
      assert_server(opts, %{host: "ehos.192-0-2-1.sslip.io"})

      File.rm!(tunnel)
      {0, _stdout, ""} = ehosctl(~w(install --version 0.6.0), opts)
      assert_server(opts, %{host: "ehos.192-0-2-1.sslip.io"})
    end

    test "is refused a kept host that names the old address, with the --host to give",
         %{opts: opts, tunnel: tunnel} do
      File.write!(tunnel, ~s({"address": "198.51.100.9", "port": 16443}))

      assert ehosctl(~w(install --version 0.6.0), opts) ==
               {2, "",
                "ehosctl: EHOS on trial serves its console at ehos.192-0-2-1.sslip.io, " <>
                  "which names 192.0.2.1, but the server is at 198.51.100.9 now. To move " <>
                  "the console and the address of each application, give --host " <>
                  "ehos.198-51-100-9.sslip.io. ehosctl changed nothing.\n"}

      refute_received {:server, _server}

      {0, _stdout, ""} =
        ehosctl(~w(install --version 0.6.0 --host ehos.198-51-100-9.sslip.io), opts)

      assert_server(opts, %{host: "ehos.198-51-100-9.sslip.io"})
    end
  end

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

  # What runs on the server, as the platform reads it: nothing, unless `fields` say otherwise.
  defp runs(fields),
    do:
      Process.put(
        {Platform, :installed},
        {:ok,
         Map.merge(
           %{
             running: :none,
             digest: nil,
             host: nil,
             sign_in: nil,
             four_eyes: nil,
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
             revision: nil,
             last: nil
           },
           fields
         )}
      )

  # What `install` says when it installed on `name`, and kept the installation for login.
  defp installed(name),
    do: @running_at <> "  ehosctl login --installation #{name}\n"

  # The warning of an installation `install` could not keep in the configuration of ehosctl.
  defp not_kept(name),
    do:
      "! ehosctl could not keep the installation #{name} in its configuration.\n" <>
        "  The first command under Next signs in with the CA and the address of the " <>
        "installation.\n"

  # The relay warning of eh-os D-141 for a server at `address`: a warning, nothing else said.
  defp relay_warning(address),
    do:
      "! EHOS sends mail through #{address} with no SMTP user.\n  If the relay admits the server by its address, it admits each application on the server. An application that names #{address |> String.split(":") |> hd()} under needs.egress can then send as anyone in the domain of the company, outside its mail agreement. If applications of others run here, give EHOS a user of the relay (--smtp-username, with SMTP_PASSWORD). Then make the relay require that user, not the address of the server.\n"

  # What the refusal to change EHOS under a Helm operation on `name` says up to its way out.
  defp pending(name, revision, helm),
    do:
      "The last change to EHOS on #{name}, #{revision}. An install or upgrade is running, " <>
        "or one stopped before it ended. Wait for it to end. If it stopped, " <>
        "`#{helm} history ehos` shows the revisions. "

  defp no_digests(tag),
    do:
      "ehosctl: #{tag} does not name an image and a chart of EHOS by digest, so ehosctl cannot install it. Give a later release.\n"

  # What the platform is told of the installation `name`, to read what runs there and to install.
  defp base(opts, name),
    do: [
      name: name,
      home: opts[:home],
      runner: Ehosctl.PlatformRunner,
      server_command: "ehosctl server",
      release_option: "--version",
      name_option: "--installation",
      name_in_commands: true
    ]

  # The install the platform was asked for: the newest release on `trial`, as nothing names
  # otherwise, with `fields` over it. Its progress is a function, said apart.
  defp assert_server(opts, fields \\ %{}) do
    assert_received {:server, server}

    expected =
      opts
      |> base(Map.get(fields, :name, "trial"))
      |> Map.new()
      |> Map.merge(%{
        source: %EhosPlatform.Source{chart: {:oci, @chart}, modules: nil},
        digest: "sha256:" <> String.duplicate("b", 64),
        installed: @running,
        host: nil,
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
        token: "ghp_token",
        username: nil,
        passphrase: nil,
        switch_traefik: false,
        public_certificates: false,
        skip_port_53_check: false,
        ssh_key: nil,
        github_app: nil,
        expected_mark: nil
      })
      |> Map.merge(fields)

    assert given(server) == expected
  end

  # The options the platform was given, but the function it reports progress through.
  defp given(server) do
    {progress, given} = Keyword.pop!(server, :progress)
    assert is_function(progress, 1)
    Map.new(given)
  end

  # The Lease is written again only to renew it, after 30 seconds, and to free it.
  defp mock_lease_freed do
    test = self()

    stub(Ehosctl.ClusterLeaseMock, :replace, fn _platform, spec, _version ->
      send(test, {:freed, spec})
      {:ok, "2"}
    end)
  end
end
