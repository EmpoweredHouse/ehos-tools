defmodule Ehosctl.ServerTest do
  # Not async: capture_io(:stderr) captures stderr for every process, so tests that run beside
  # each other would read each other's errors.
  use Ehosctl.Case, async: false

  import ExUnit.CaptureIO

  alias Ehosctl.Config
  alias Ehosctl.FakeGitHub
  alias Ehosctl.FakeHTTP

  @moduletag :tmp_dir

  # In place of `EhosPlatform.Server`: says what it was asked, with which options, and answers.
  defmodule Platform do
    @moduledoc false

    # A test makes one fail with `answer_platform/2`.
    for fun <- [:up, :adopt, :down, :status, :tunnel, :close_tunnel, :allow, :remove_entry] do
      def unquote(fun)(opts) do
        send(self(), {:platform, unquote(fun), opts})

        case Process.get(
               {__MODULE__, unquote(fun)},
               {:ok, %EhosPlatform.Report{outcome: "#{unquote(fun)} done."}}
             ) do
          answer when is_function(answer, 1) -> answer.(opts)
          answer -> answer
        end
      end
    end

    # The entries a test gives with `answer_platform(:entries, …)`, else none.
    def entries(opts) do
      send(self(), {:platform, :entries, opts})
      Process.get({__MODULE__, :entries}, {:ok, %{entries: [], copy?: false}})
    end

    defdelegate made?(opts), to: EhosPlatform.Server
  end

  # In place of `EhosPlatform.Install`: says what it was asked to invite, and answers.
  defmodule Invite do
    @moduledoc false

    def invite(opts) do
      send(self(), {:invite, opts})
      Process.get({__MODULE__, :invite})
    end
  end

  # In place of the platform's runner, for the invitation run through `EhosPlatform.Install`:
  # says what kubectl was asked, and answers as EHOS's release command printed.
  defmodule Kubectl do
    @moduledoc false

    def run_bounded("kubectl", args, _timeout) do
      send(self(), {:kubectl, args})
      Process.get({__MODULE__, :answer})
    end
  end

  @chart "oci://ghcr.io/empoweredhouse/charts/ehos@sha256:" <> String.duplicate("a", 64)
  @passphrase String.duplicate("p", 16)

  @name_rule "The installation's name is 2 to 16 lowercase letters, digits and hyphens"

  @modules_gone "ehosctl: The release of EHOS 0.5.0 on GitHub no longer names the " <>
                  "modules that made this server, and their archive is not on this " <>
                  "machine. ehosctl changed nothing.\n"

  @yes_refused "ehosctl removed nothing. --yes needs --installation on the " <>
                 "command line, with the installation whose server it removes. Without " <>
                 "it, ehosctl came to acme, and a name from EHOSCTL_INSTALLATION, the " <>
                 "current installation or a default does not count.\n"

  @link "https://ehos.192-0-2-7.sslip.io/people/log-in/" <> String.duplicate("aB3_-", 9)
  @invited_line "Invited ada@example.com. This link signs them in once, within 15 minutes:"
  # The terminal asks for a password, which the link does not set (ehos-tools#2007).
  @no_password "The link sets no password. `ehosctl login` asks for a password. Tell the " <>
                 "person to set one in their account in EHOS within 10 minutes after they open the link."

  setup %{tmp_dir: dir} do
    github = FakeGitHub.start()

    opts =
      [
        server: Platform,
        home: Path.join(dir, "ehos"),
        config_dir: Path.join(dir, "config"),
        passphrase: @passphrase
      ]

    %{github: github, opts: opts, home: Path.join(dir, "ehos")}
  end

  describe "installation/2" do
    test "is --installation, else EHOSCTL_INSTALLATION, else the current one, else trial", %{
      opts: opts,
      home: home
    } do
      for name <- ~w(trial acme staging check), do: made(home, name)
      assert Ehosctl.Server.installation(nil, opts) == {:ok, "trial"}

      :ok =
        Config.write(
          %Config{current: "acme", installations: %{"acme" => %{"url" => "https://ehos.acme"}}},
          opts[:config_dir]
        )

      assert Ehosctl.Server.installation(nil, opts) == {:ok, "acme"}

      stub_env(%{"EHOSCTL_INSTALLATION" => "staging"})
      assert Ehosctl.Server.installation(nil, opts) == {:ok, "staging"}
      assert Ehosctl.Server.installation("check", opts) == {:ok, "check"}
    end

    test "is the installation the repository is linked to, after the names given, before the " <>
           "current one",
         %{opts: opts, home: home} do
      for name <- ~w(acme staging check), do: made(home, name)

      :ok =
        Config.write(
          %Config{
            current: "acme",
            installations: %{
              "acme" => %{"url" => "https://a"},
              "staging" => %{"url" => "https://s"}
            },
            links: %{"github.com/acme/shop" => "staging"}
          },
          opts[:config_dir]
        )

      shop = Keyword.put(opts, :here, %{project: "github.com/acme/shop", application: nil})
      notes = Keyword.put(opts, :here, %{project: "github.com/acme/notes", application: nil})

      assert Ehosctl.Server.installation(nil, shop) == {:ok, "staging"}
      assert Ehosctl.Server.installation(nil, shop, :up) == {:ok, "staging"}
      assert Ehosctl.Server.installation(nil, notes) == {:ok, "acme"}
      assert Ehosctl.Server.installation("check", shop) == {:ok, "check"}

      stub_env(%{"EHOSCTL_INSTALLATION" => "check"})
      assert Ehosctl.Server.installation(nil, shop) == {:ok, "check"}
    end

    test "says the link, or that the repository has none, on stderr", %{opts: opts, home: home} do
      made(home, "staging")
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)

      :ok =
        Config.write(
          %Config{
            installations: %{"staging" => %{"url" => "https://s"}},
            links: %{"github.com/acme/shop" => "staging"}
          },
          opts[:config_dir]
        )

      shop = Keyword.put(opts, :here, %{project: "github.com/acme/shop", application: "shop"})
      notes = Keyword.put(opts, :here, %{project: "github.com/acme/notes", application: nil})

      assert capture_io(:stderr, fn ->
               assert Ehosctl.Server.installation(nil, shop) == {:ok, "staging"}
             end) == "Installation: staging, from this project, for the application shop\n\n"

      assert capture_io(:stderr, fn ->
               assert Ehosctl.Server.installation(nil, notes) == {:ok, "staging"}
             end) ==
               "Installation: staging, the only server on this computer\nThis project has no " <>
                 "link to an installation; `ehosctl link` makes one.\n\n"
    end

    test "up refuses the link's installation that has no server here, as it does the current one",
         %{opts: opts, home: home} do
      made(home, "acme")

      :ok =
        Config.write(
          %Config{
            installations: %{
              "acme" => %{"url" => "https://a"},
              "staging" => %{"url" => "https://s"}
            },
            links: %{"github.com/acme/shop" => "staging"}
          },
          opts[:config_dir]
        )

      shop = Keyword.put(opts, :here, %{project: "github.com/acme/shop", application: nil})

      assert {:error, :invalid, message} = Ehosctl.Server.installation(nil, shop, :up)
      assert message =~ "staging (the link of this project)"
      assert message =~ "`up` makes a new server only for a name that you give"
    end

    test "reads the repository itself for a local command, which the CLI hands none", %{
      opts: opts,
      home: home
    } do
      for name <- ~w(acme staging), do: made(home, name)

      :ok =
        Config.write(
          %Config{
            current: "acme",
            installations: %{
              "acme" => %{"url" => "https://a"},
              "staging" => %{"url" => "https://s"}
            },
            links: %{"github.com/acme/shop" => "staging"}
          },
          opts[:config_dir]
        )

      expect(Ehosctl.HereMock, :here, fn ->
        %{project: "github.com/acme/shop", application: nil}
      end)

      assert Ehosctl.Server.installation(nil, opts) == {:ok, "staging"}
    end

    test "refuses the link's installation when this computer has no server for it", %{
      opts: opts,
      home: home
    } do
      made(home, "acme")

      :ok =
        Config.write(
          %Config{
            installations: %{"staging" => %{"url" => "https://s"}},
            links: %{"github.com/acme/shop" => "staging"}
          },
          opts[:config_dir]
        )

      shop = Keyword.put(opts, :here, %{project: "github.com/acme/shop", application: nil})

      assert Ehosctl.Server.installation(nil, shop) ==
               {:error, :invalid,
                "This computer has no server for the installation staging (the link of this " <>
                  "project). It has a server for the installation acme. Run the command again " <>
                  "with --installation acme."}
    end

    test "is the only server on this computer when no installation is named or current", %{
      opts: opts,
      home: home
    } do
      made(home, "acme")

      assert Ehosctl.Server.installation(nil, opts) == {:ok, "acme"}
    end

    test "is not the only server for up, which refuses as before but for trial's", %{
      opts: opts,
      home: home
    } do
      made(home, "acme")

      # After `down` the folder stays: a bare `up` that took it would make the server again.
      assert Ehosctl.Server.installation(nil, opts, :up) ==
               {:error, :invalid,
                "This computer has no server for the installation trial (no installation is " <>
                  "named or current). It has a server for the installation acme. `up` makes a " <>
                  "new server only for a name that you give. Run it again with --installation " <>
                  "acme to change that server, or with --installation trial --provider PROVIDER " <>
                  "(aws, gcp, oci, ovh) to make a new server."}

      {0, help, ""} = ehosctl(~w(server up --help), opts)
      assert help =~ "installation, else trial.\n"
      refute help =~ "only server"

      # The only server under `trial` is the one a bare `up` makes again, as before.
      File.rm_rf!(Path.join(home, "acme"))
      made(home, "trial")
      assert Ehosctl.Server.installation(nil, opts, :up) == {:ok, "trial"}
    end

    test "is not the only server on this computer when another installation is current", %{
      opts: opts,
      home: home
    } do
      made(home, "acme")

      :ok =
        Config.write(
          %Config{current: "office", installations: %{"office" => %{"url" => "https://ehos.o"}}},
          opts[:config_dir]
        )

      assert Ehosctl.Server.installation(nil, opts) ==
               {:error, :invalid,
                "This computer has no server for the installation office (the current " <>
                  "installation). It has a server for the installation acme. Run the command " <>
                  "again with --installation acme."}
    end

    test "is trial when this computer has no server, or several", %{opts: opts, home: home} do
      assert {:error, :failed, _no_server} = Ehosctl.Server.installation(nil, opts)
      assert Ehosctl.Server.installation(nil, opts, :up) == {:ok, "trial"}

      for name <- ~w(acme staging), do: made(home, name)

      assert Ehosctl.Server.installation(nil, opts) ==
               {:error, :invalid,
                "This computer has no server for the installation trial (no installation is " <>
                  "named or current). It has servers for the installations acme, staging. Run " <>
                  "the command again with --installation and one of them."}
    end

    test "is looked for in ~/.ehos when no home is given", %{opts: opts, tmp_dir: dir} do
      stub_home(dir)
      made(Path.join(dir, ".ehos"), "acme")

      assert Ehosctl.Server.installation("acme", Keyword.delete(opts, :home)) == {:ok, "acme"}
    end
  end

  describe "server adopt" do
    test "writes the state from the newest release's modules, and keeps them", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir, "gcp"))])

      argv =
        ~w(server adopt --installation office --provider gcp --gcp-project office-project --ssh-key /keys/owner --ssh-from 192.0.2.1)

      assert ehosctl(argv, opts) == {0, "✓ adopt done.\n", ""}

      assert platform_calls() == [
               adopt:
                 platform_opts(home, "office",
                   source: source(home, "office", "release.next"),
                   provider: "gcp",
                   gcp_project: "office-project",
                   ssh_key: "/keys/owner",
                   ssh_from: ["192.0.2.1"]
                 )
             ]

      assert kept(home, "office") == "0.6.0"
    end

    test "gives --oci-profile to the platform", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir))])

      assert ehosctl(
               ~w(server adopt --installation office --provider oci --oci-profile OFFICE),
               opts
             ) ==
               {0, "✓ adopt done.\n", ""}

      assert platform_calls() == [
               adopt:
                 platform_opts(home, "office",
                   source: source(home, "office", "release.next"),
                   provider: "oci",
                   oci_profile: "OFFICE"
                 )
             ]
    end

    test "keeps no release when it is refused", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir, "gcp"))])
      answer_platform(:adopt, {:error, "The account has more resources."})

      assert ehosctl(~w(server adopt --installation office --provider gcp), opts) ==
               {1, "", "ehosctl: The account has more resources.\n"}

      assert kept(home, "office") == nil
      refute File.exists?(Path.join([home, "office", "release.next"]))
    end

    test "takes no installation but the one --installation names", %{opts: opts} do
      current!(opts, "acme")

      assert ehosctl(~w(server adopt --provider gcp), opts) ==
               {2, "",
                "ehosctl: Name the installation with --installation. `adopt` writes the state " <>
                  "of the server ehos-<installation>, which this computer does not know yet, so " <>
                  "ehosctl does not take acme (the current installation).\n"}

      assert platform_calls() == []
    end

    test "names the provider it needs before it downloads anything", %{opts: opts} do
      assert ehosctl(~w(server adopt --installation office), opts) ==
               {2, "",
                "ehosctl: Name the cloud to make ehos-office in with --provider aws, gcp, oci, " <>
                  "ovh; EHOS does not choose one for you. The server stays there: every later " <>
                  "command reads it from the installation\n"}

      assert platform_calls() == []
    end

    test "with no EHOS_STATE_PASSPHRASE, refuses the keychain's passphrase of a removed or moved folder, " <>
           "before it downloads a release",
         %{github: github, opts: opts} do
      opts = Keyword.delete(opts, :passphrase)
      FakeHTTP.down(github)
      mock_kept_passphrase("office")

      assert ehosctl(~w(server adopt --installation office --provider gcp), opts) ==
               {1, "",
                "ehosctl changed nothing.\n" <>
                  "  The Secret Service keeps a state passphrase for the installation office, " <>
                  "but the folder of the installation holds no state. That passphrase is from a " <>
                  "folder that was removed or moved, and a new state must not use it.\n" <>
                  "What to do:\n" <>
                  "  Set EHOS_STATE_PASSPHRASE to a new passphrase, and run the command again. " <>
                  "Do not run the next command after you import office again: it then removes " <>
                  "the passphrase of that import. If no folder that you moved and no backup of its " <>
                  "database uses the old passphrase, remove it:\n" <>
                  "  secret-tool clear service ehosctl-state-passphrase account office\n"}

      assert platform_calls() == []
    end

    test "with the plain copy an adopt that stopped leaves, lets the platform name it", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir, "gcp"))])
      opts = Keyword.delete(opts, :passphrase)
      File.mkdir_p!(Path.join(home, "office"))
      File.write!(Path.join([home, "office", "adopt.tfstate"]), "{}")
      mock_kept_passphrase("office")

      assert {0, "✓ adopt done.\n", ""} =
               ehosctl(~w(server adopt --installation office --provider gcp), opts)

      assert [adopt: adopt] = platform_calls()
      assert adopt[:passphrase] == "kept passphrase!!"
    end

    # A refusal of adopt on Oracle Cloud names the same statements as the page.
    test "the reference page gives the policy that adopt's refusals name" do
      page = File.read!(Path.expand("../../docs/commands/server.md", __DIR__))

      policy = Enum.map_join(EhosPlatform.Server.Adopt.oci_policy("<group>"), "", &"  #{&1}\n")

      assert page =~ "  ```text\n" <> policy <> "  ```\n"
    end
  end

  describe "server up" do
    test "makes the server from the newest release's modules, checked, and keeps them", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir)), release("0.5.0", modules(dir))])

      argv =
        ~w(server up --provider oci --ssh-from 192.0.2.1 --ssh-from 198.51.100.0/24 --ocpus 1 --replace --move-address --force --public-certificates)

      assert ehosctl(argv, opts) ==
               {0,
                "✓ up done.\n\n" <>
                  ssh_from_notice("trial", ["192.0.2.1", "198.51.100.0/24"]) <>
                  kit_reminder("trial"), ""}

      # Planned from where it was checked, and kept once `up` succeeded.
      assert platform_calls() == [
               up:
                 up_opts(home, "trial",
                   source: source(home, "trial", "release.next"),
                   provider: "oci",
                   ssh_from: ["192.0.2.1", "198.51.100.0/24"],
                   ocpus: 1,
                   replace: true,
                   move_address: true,
                   force: true,
                   public_certificates: true
                 )
             ]

      kept = Path.join([home, "trial", "release", "modules", "deploy/tofu/oci/main.tf"])
      assert File.read!(kept) == "# oci\n"
      assert kept(home) == "0.6.0"
    end

    test "gives --oci-profile to the platform, which records it", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir))])

      assert ehosctl(~w(server up --provider oci --oci-profile WRITER), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("trial"), ""}

      assert platform_calls() == [
               up:
                 up_opts(home, "trial",
                   source: source(home, "trial", "release.next"),
                   provider: "oci",
                   oci_profile: "WRITER"
                 )
             ]
    end

    test "makes the first server under the current installation's name", %{
      opts: opts,
      home: home,
      github: github,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir))])
      current!(opts, "acme")

      assert ehosctl(~w(server up --provider oci), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("acme"), ""}

      assert platform_calls() == [
               up:
                 up_opts(home, "acme",
                   source: source(home, "acme", "release.next"),
                   provider: "oci"
                 )
             ]
    end

    test "takes the release --version names", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir)), release("0.5.0", modules(dir))])

      assert ehosctl(~w(server up --provider oci --version 0.5.0), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("trial"), ""}

      assert kept(home) == "0.5.0"

      assert ehosctl(~w(server up --provider oci --version 0.4.0), opts) ==
               {2, "", "ehosctl: EHOS has no release 0.4.0.\n"}
    end

    test "keeps a release it downloaded only once up has succeeded", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir)), release("0.5.0", modules(dir))])

      {0, _stdout, ""} = ehosctl(~w(server up --provider oci --version 0.5.0), opts)
      _up = platform_calls()

      answer_platform(:up, {:error, "the plan would replace the server"})

      assert ehosctl(~w(server up --provider oci --version 0.6.0), opts) ==
               {1, "", "ehosctl: the plan would replace the server\n"}

      # The modules kept, which made the server, lift GCP's deletion protection.
      assert platform_calls() == [
               up:
                 up_opts(home, "trial",
                   source: source(home, "trial", "release.next"),
                   provider: "oci",
                   lift_source: source(home, "trial", "release")
                 )
             ]

      assert kept(home) == "0.5.0"
      refute File.exists?(Path.join([home, "trial", "release.next"]))

      answer_platform(:up, nil)

      assert ehosctl(~w(server up --provider oci --version 0.6.0), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("trial"), ""}

      assert kept(home) == "0.6.0"
    end

    # ehos-tools#1467: the platform is told that the kept modules cannot be read, so that the lift
    # with the new modules is said, and what to run after it.
    test "says it keeps a release whose modules it cannot read", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir)), release("0.5.0", modules(dir))])

      {0, _stdout, ""} = ehosctl(~w(server up --provider oci --version 0.5.0), opts)
      _up = platform_calls()
      File.rm!(Path.join([home, "trial", "release", "ehos-modules.tar.gz"]))
      File.rm!(Path.join([home, "trial", "release", "modules.sha256"]))

      assert ehosctl(~w(server up --provider oci --version 0.6.0), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("trial"), ""}

      assert platform_calls() == [
               up:
                 up_opts(home, "trial",
                   source: source(home, "trial", "release.next"),
                   provider: "oci",
                   lift_source: :unreadable
                 )
             ]
    end

    test "gives no modules to lift with when up downloads the kept release again", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.5.0", modules(dir))])

      {0, _stdout, ""} = ehosctl(~w(server up --provider oci --version 0.5.0), opts)
      _up = platform_calls()
      File.rm!(Path.join([home, "trial", "release", "ehos-modules.tar.gz"]))

      assert ehosctl(~w(server up --provider oci --version 0.5.0), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("trial"), ""}

      assert platform_calls() == [
               up:
                 up_opts(home, "trial",
                   source: source(home, "trial", "release.next"),
                   provider: "oci"
                 )
             ]
    end

    test "keeps a release whose apply was reached, though what came after it failed", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir)), release("0.5.0", modules(dir))])

      {0, _stdout, ""} = ehosctl(~w(server up --provider oci --version 0.5.0), opts)

      answer_platform(
        :up,
        {:error, EhosPlatform.Failure.applied("The server's first boot did not finish cleanly")}
      )

      assert ehosctl(~w(server up --provider oci --version 0.6.0), opts) ==
               {1, "", "ehosctl: The server's first boot did not finish cleanly\n"}

      assert kept(home) == "0.6.0"
      refute File.exists?(Path.join([home, "trial", "release.next"]))
    end

    # ehos-tools#1435: on GCP, the lift of the deletion protection changes the state before a
    # check refuses the plan made again; the modules of the newer release were never applied.
    test "keeps the release kept before when up is refused after it changed the state", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [
        release("0.6.0", modules(dir, "gcp")),
        release("0.5.0", modules(dir, "gcp"))
      ])

      {0, _stdout, ""} = ehosctl(~w(server up --provider gcp --version 0.5.0), opts)

      # What the platform says when the plan made again after the lift moves the address, as when
      # the address was removed between the two plans: any refusal there has no mark.
      refused =
        "ehosctl changed nothing. Applying this moves ehos-trial from 203.0.113.10 to a new " <>
          "address. Google Cloud releases 203.0.113.10 and can give it to someone else. Until " <>
          "you act, these stop working:\n  - the console and each application: a host of " <>
          "sslip.io names 203.0.113.10, so install EHOS again with --host and the new address; " <>
          "a host of your own needs its DNS record changed;\n  - each rule that admits " <>
          "203.0.113.10, such as a mail relay's rule, and each pipeline that names the " <>
          "console.\nChoose a time, then run `ehosctl server up --installation trial` again, " <>
          "with the same options and --move-address. ehosctl says the new address when the " <>
          "apply is done\nThe deletion protection is lifted from ehos-trial; `ehosctl server " <>
          "up --installation trial` turns it back on for a server still there"

      answer_platform(:up, fn up ->
        File.write!(Path.join(EhosPlatform.Server.dir(up), "terraform.tfstate"), "lifted")
        {:error, refused}
      end)

      assert ehosctl(~w(server up --provider gcp --version 0.6.0 --replace), opts) ==
               {1, "", refused <> "\n"}

      assert kept(home) == "0.5.0"
      refute File.exists?(Path.join([home, "trial", "release.next"]))
    end

    test "without --version, keeps to the release kept, though a newer one is out", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir)), release("0.5.0", modules(dir))])

      {0, _stdout, ""} = ehosctl(~w(server up --provider oci --version 0.5.0), opts)

      assert ehosctl(~w(server up --provider oci), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("trial"), ""}

      assert kept(home) == "0.5.0"
    end

    test "refuses a name the OpenTofu module would refuse, before anything runs", %{
      opts: opts
    } do
      assert ehosctl(["server", "up", "--installation", "a-name-longer-than-sixteen"], opts) ==
               {2, "",
                "ehosctl: a-name-longer-than-sixteen cannot be the name of a server: " <>
                  @name_rule <> "\n"}

      assert platform_calls() == []
    end

    test "makes no new server under the current installation's name while another has one",
         %{opts: opts, home: home, github: github, tmp_dir: dir} do
      serve_releases(github, [release("0.6.0", modules(dir))])
      made(home, "trial")
      current!(opts, "acme")

      assert ehosctl(~w(server up --provider oci), opts) ==
               {2, "",
                "ehosctl: This computer has no server for the installation acme (the current " <>
                  "installation). It has a server for the installation trial. `up` makes a new " <>
                  "server only for a name that you give. Run it again with --installation " <>
                  "trial to change that server, or with --installation acme --provider " <>
                  "PROVIDER (aws, gcp, oci, ovh) to make a new server.\n"}

      current!(opts, "ehos-92-5-148-138")

      assert ehosctl(~w(server up --provider oci), opts) ==
               {2, "",
                "ehosctl: This computer has no server for the installation ehos-92-5-148-138 " <>
                  "(the current installation). It has a server for the installation trial. " <>
                  "`up` makes a new server only for a name that you give. Run it again with " <>
                  "--installation trial to change that server, or with a new name to make a " <>
                  "new server (" <> @name_rule <> ").\n"}

      assert platform_calls() == []

      assert ehosctl(~w(server up --provider oci --installation acme), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("acme"), ""}

      assert platform_calls() == [
               up:
                 up_opts(home, "acme",
                   source: source(home, "acme", "release.next"),
                   provider: "oci"
                 )
             ]
    end

    test "makes no new trial server, when no installation is named or current, while " <>
           "others have one",
         %{opts: opts, home: home, github: github, tmp_dir: dir} do
      serve_releases(github, [release("0.6.0", modules(dir))])
      made(home, "acme")
      made(home, "office")

      assert ehosctl(~w(server up --provider oci), opts) ==
               {2, "",
                "ehosctl: This computer has no server for the installation trial (no " <>
                  "installation is named or current). It has servers for the installations " <>
                  "acme, office. `up` makes a new server only for a name that you give. Run it " <>
                  "again with --installation and one of them to change that server, or with " <>
                  "--installation trial --provider PROVIDER (aws, gcp, oci, ovh) to make a new " <>
                  "server.\n"}

      assert platform_calls() == []

      assert ehosctl(~w(server up --provider oci --installation trial), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("trial"), ""}

      assert platform_calls() == [
               up:
                 up_opts(home, "trial",
                   source: source(home, "trial", "release.next"),
                   provider: "oci"
                 )
             ]
    end

    # eh-os D-126: no cloud is chosen for the operator, and nothing is downloaded for an `up` that
    # will be refused for it.
    test "downloads no release for a server not made yet when no --provider names its cloud", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir))])

      assert ehosctl(~w(server up), opts) ==
               {2, "",
                "ehosctl: Name the cloud to make ehos-trial in with --provider aws, gcp, oci, ovh; " <>
                  "EHOS does not choose one for you. The server stays there: every later command " <>
                  "reads it from the installation\n"}

      assert platform_calls() == []
      refute File.exists?(Path.join([home, "trial", "release.next"]))
      assert kept(home) == nil

      assert ehosctl(~w(server up --provider aws), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("trial"), ""}

      assert platform_calls() == [
               up:
                 up_opts(home, "trial",
                   source: source(home, "trial", "release.next"),
                   provider: "aws"
                 )
             ]
    end

    # ehos-tools#345: a damaged record is a failure, exit 1, not a usage error.
    test "fails, rather than refusing the command line, when the installation's record is damaged",
         %{opts: opts, home: home} do
      made(home, "trial")
      File.write!(Path.join([home, "trial", "installation.json"]), "{")

      assert ehosctl(~w(server up), opts) ==
               {1, "",
                "ehosctl: #{home}/trial/installation.json cannot be read as an installation's " <>
                  "place; restore it\n"}

      assert platform_calls() == []
    end

    test "refuses a modules' archive whose SHA-256 is not the one release.json names, and keeps " <>
           "the release it had",
         %{github: github, opts: opts, home: home, tmp_dir: dir} do
      {archive, sha256} = modules(dir)

      serve_releases(github, [
        release("0.6.0", {archive, String.duplicate("0", 64)}),
        release("0.5.0", modules(dir))
      ])

      assert ehosctl(~w(server up --provider oci --version 0.5.0), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("trial"), ""}

      _up = platform_calls()

      assert ehosctl(~w(server up --provider oci --version 0.6.0), opts) ==
               {1, "",
                "ehosctl: #{home}/trial/release.next/ehos-modules.tar.gz has the SHA-256 " <>
                  "#{sha256}, not #{String.duplicate("0", 64)}, which the release names; nothing " <>
                  "was unpacked\n"}

      assert platform_calls() == []
      assert kept(home) == "0.5.0"
      refute File.exists?(Path.join([home, "trial", "release.next"]))

      # And the kept release still makes the server, with no download.
      FakeHTTP.down(github)

      assert ehosctl(~w(server up --provider oci), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("trial"), ""}
    end

    test "refuses to guess which release to plan with when the kept one cannot be read", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir)), release("0.5.0", modules(dir))])

      {0, _stdout, ""} = ehosctl(~w(server up --provider oci --version 0.5.0), opts)
      made(home, "trial")
      file = Path.join([home, "trial", "release", "release.json"])
      File.write!(file, File.read!(file) |> String.replace(~s("0.5.0"), ~s("0.5.0\\u001b[2J")))

      for command <- ~w(up status) do
        assert ehosctl(["server", command, "--provider", "oci"], opts) ==
                 {1, "",
                  "ehosctl: #{home}/trial/release/release.json is missing or does not describe " <>
                    "a release.\n" <>
                    "What to do:\n" <>
                    "  To keep one again, run this with the release of the server as VERSION:\n" <>
                    "  ehosctl server up --installation trial --version VERSION\n"}
      end

      _calls = platform_calls()

      assert ehosctl(~w(server up --provider oci --version 0.5.0), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("trial"), ""}

      # ehos-tools#1467: the platform is told that the kept modules cannot be read.
      assert platform_calls() == [
               up:
                 up_opts(home, "trial",
                   source: source(home, "trial", "release.next"),
                   provider: "oci",
                   lift_source: :unreadable
                 )
             ]

      assert kept(home) == "0.5.0"
    end

    test "takes the kept version again only if it still names the same archive", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.5.0", modules(dir))])
      {0, _stdout, ""} = ehosctl(~w(server up --provider oci), opts)
      _up = platform_calls()
      File.rm!(Path.join([home, "trial", "release", "ehos-modules.tar.gz"]))
      serve_releases(github, [release("0.5.0", modules(dir, "aws"))])

      assert ehosctl(~w(server up --provider oci), opts) == {1, "", @modules_gone}
      assert platform_calls() == []
    end

    test "refuses a release whose chart is outside EHOS's repository before it downloads it", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      chart = "oci://elsewhere.example/charts/ehos@sha256:" <> String.duplicate("a", 64)
      {tag, release} = release("0.5.0", modules(dir))
      # With no archive to download: the chart is refused before ehosctl asks for it.
      release =
        release
        |> put_in(["assets", "release.json", "chart"], chart)
        |> update_in(["assets"], &Map.delete(&1, "ehos-modules.tar.gz"))

      serve_releases(github, [{tag, release}])

      assert ehosctl(~w(server up --provider oci), opts) ==
               {1, "",
                "ehosctl: The chart #{chart} is not in EHOS's repository, " <>
                  "oci://ghcr.io/empoweredhouse/charts/ehos. The installer takes a release's " <>
                  "chart only from that repository. Install a release of EHOS, whose chart is in that repository\n"}

      assert platform_calls() == []
      assert kept(home) == nil
    end

    test "refuses a release that names no modules", %{github: github, opts: opts} do
      serve_releases(github, [
        {"v0.4.0",
         %{
           "assets" => %{
             "release.json" => %{
               "schema" => "ehos.release/v1",
               "component" => "ehos",
               "version" => "0.4.0"
             }
           }
         }}
      ])

      assert ehosctl(~w(server up --provider oci), opts) ==
               {1, "",
                "ehosctl: v0.4.0 names no chart and no modules to make a server from. " <>
                  "Give a later release with --version.\n"}
    end

    test "in a copy with --force, downloads the release and leaves the take-over to the platform",
         %{github: github, opts: opts, home: home, tmp_dir: dir} do
      made(home, "trial")

      File.write!(
        Path.join([home, "trial", "installation.json"]),
        ~s({"provider":"oci","owner":false})
      )

      serve_releases(github, [release("0.6.0", modules(dir))])

      assert ehosctl(~w(server up --force), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("trial"), ""}

      assert platform_calls() == [
               up:
                 up_opts(home, "trial",
                   source: source(home, "trial", "release.next"),
                   force: true
                 )
             ]
    end

    # ehos-tools#1391: GitHub is down, so a download would fail with another message.
    test "in a copy, refuses before it downloads a release", %{
      github: github,
      opts: opts,
      home: home
    } do
      made(home, "trial")

      File.write!(
        Path.join([home, "trial", "installation.json"]),
        ~s({"provider":"oci","owner":false})
      )

      FakeHTTP.down(github)

      assert ehosctl(~w(server up), opts) ==
               {1, "",
                "ehosctl: This computer holds a copy of the installation trial, and another " <>
                  "installation administrator owns its state. Ask them to run " <>
                  "`ehosctl server up --installation trial`: from a copy, it plans from a state " <>
                  "that misses their changes. If they handed the installation over to you, or no " <>
                  "owner is left, run `ehosctl server up --force --installation trial`: this copy " <>
                  "then owns the state, and every other copy of it is stale\n"}

      assert platform_calls() == []
    end

    test "with no state in the folder, refuses the keychain's passphrase of a removed or moved folder, " <>
           "before it downloads a release",
         %{github: github, opts: opts} do
      opts = Keyword.delete(opts, :passphrase)
      FakeHTTP.down(github)
      mock_kept_passphrase("office")

      assert ehosctl(~w(server up --installation office --provider oci), opts) ==
               {1, "",
                "ehosctl changed nothing.\n" <>
                  "  The Secret Service keeps a state passphrase for the installation office, " <>
                  "but the folder of the installation holds no state. That passphrase is from a " <>
                  "folder that was removed or moved, and a new state must not use it.\n" <>
                  "What to do:\n" <>
                  "  Set EHOS_STATE_PASSPHRASE to a new passphrase, and run the command again. " <>
                  "Do not run the next command after you import office again: it then removes " <>
                  "the passphrase of that import. If no folder that you moved and no backup of its " <>
                  "database uses the old passphrase, remove it:\n" <>
                  "  secret-tool clear service ehosctl-state-passphrase account office\n"}

      assert platform_calls() == []
    end

    # A state that cannot be read is still a state.
    test "with a state in the folder, or with EHOS_STATE_PASSPHRASE, uses the passphrase it reads",
         %{github: github, opts: opts, home: home, tmp_dir: dir} do
      serve_releases(github, [release("0.5.0", modules(dir))])
      opts = Keyword.delete(opts, :passphrase)
      made(home, "office")
      mock_kept_passphrase("office")
      state = Path.join([home, "office", "terraform.tfstate"])
      File.write!(state, "{}")
      File.chmod!(state, 0o000)

      assert ehosctl(~w(server up --installation office), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("office"), ""}

      assert [up: up] = platform_calls()
      assert up[:passphrase] == "kept passphrase!!"

      File.rm!(state)

      stub_env(%{"EHOS_STATE_PASSPHRASE" => @passphrase})

      {0, stdout, stderr} = ehosctl(~w(server up --installation office), opts)
      assert stdout == "✓ up done.\n" <> kit_reminder("office")

      assert stderr ==
               "! EHOS_STATE_PASSPHRASE differs from the state passphrase that the Secret " <>
                 "Service keeps for the installation office.\n" <>
                 "  The folder of the installation holds no state, so that passphrase is from a " <>
                 "folder that was removed or moved. ehosctl uses EHOS_STATE_PASSPHRASE. Do not run " <>
                 "the next command after you import office again: it then removes the passphrase " <>
                 "of that import. If no folder that you moved and no backup of its database uses that passphrase, remove it:\n" <>
                 "    secret-tool clear service ehosctl-state-passphrase account office\n"

      assert [up: up] = platform_calls()
      assert up[:passphrase] == @passphrase
    end

    # A backup or the plain copy an `adopt` that stopped leaves is not a state that OpenTofu
    # reads, but the keychain's passphrase may be the only one that opens it.
    test "with a backup or a copy of a state alone, refuses the keychain's passphrase and says " <>
           "to keep it",
         %{github: github, opts: opts, home: home, tmp_dir: dir} do
      serve_releases(github, [release("0.5.0", modules(dir))])
      opts = Keyword.delete(opts, :passphrase)
      made(home, "office")
      mock_kept_passphrase("office")

      for file <- ~w(terraform.tfstate.backup adopt.tfstate backups/ehos-office.age) do
        path = Path.join([home, "office", file])
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, "{}")

        assert ehosctl(~w(server up --installation office), opts) ==
                 {1, "",
                  "ehosctl changed nothing.\n" <>
                    "  The Secret Service keeps a state passphrase for the installation office, " <>
                    "but ehosctl finds no state that it can use in the folder of the " <>
                    "installation. The folder can hold a backup of the database, a backup or a copy of a state, or files " <>
                    "that ehosctl cannot read. ehosctl does not make a new state with that " <>
                    "passphrase.\n" <>
                    "What to do:\n" <>
                    "  Keep that passphrase while the folder can need it. If ehosctl cannot read " <>
                    "the folder, give yourself access to it. Else, set EHOS_STATE_PASSPHRASE to " <>
                    "the passphrase of the new state, and run the command again.\n"}

        assert platform_calls() == []
        File.rm!(path)
      end

      # Backups that cannot be looked at may need the passphrase too.
      backups = Path.join([home, "office", "backups"])
      File.chmod!(backups, 0o000)
      on_exit(fn -> File.chmod(backups, 0o700) end)
      assert {1, "", stderr} = ehosctl(~w(server up --installation office), opts)
      assert stderr =~ "Keep that passphrase while the folder can need it."
      File.rmdir!(backups)

      File.write!(Path.join([home, "office", "terraform.tfstate.backup"]), "{}")
      stub_env(%{"EHOS_STATE_PASSPHRASE" => @passphrase})

      assert ehosctl(~w(server up --installation office), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("office"),
                "! EHOS_STATE_PASSPHRASE differs from the state passphrase that the Secret " <>
                  "Service keeps for the installation office.\n" <>
                  "  ehosctl finds no state that it can use in the folder of the installation. " <>
                  "The folder can hold a backup of the database, a backup or a copy of a state, or files that ehosctl " <>
                  "cannot read. ehosctl uses EHOS_STATE_PASSPHRASE. Keep the other passphrase " <>
                  "while the folder can need it.\n"}

      assert [up: up] = platform_calls()
      assert up[:passphrase] == @passphrase

      # A folder that cannot be looked into may hold a state too: the warning, which comes before
      # anything reads the folder, does not say to remove the passphrase.
      File.rm!(Path.join([home, "office", "terraform.tfstate.backup"]))
      File.write!(Path.join([home, "office", "terraform.tfstate"]), "{}")
      File.chmod!(Path.join(home, "office"), 0o000)

      on_exit(fn -> File.chmod(Path.join(home, "office"), 0o755) end)

      assert ExUnit.CaptureIO.capture_io(:stderr, fn ->
               assert Ehosctl.Server.passphrase("office", home: home) == @passphrase
             end) ==
               "! EHOS_STATE_PASSPHRASE differs from the state passphrase that the Secret " <>
                 "Service keeps for the installation office.\n" <>
                 "  ehosctl finds no state that it can use in the folder of the installation. " <>
                 "The folder can hold a backup of the database, a backup or a copy of a state, or files that ehosctl " <>
                 "cannot read. ehosctl uses EHOS_STATE_PASSPHRASE. Keep the other passphrase " <>
                 "while the folder can need it.\n"
    end
  end

  describe "server admin" do
    setup %{github: github, opts: opts, home: home, tmp_dir: dir} do
      serve_releases(github, [release("0.5.0", modules(dir))])
      {0, _stdout, ""} = ehosctl(~w(server up --provider oci), opts)
      made(home, "trial")
      _up = platform_calls()
      FakeHTTP.down(github)

      mock_administrators({:ok, %EhosPlatform.Report{outcome: "Done."}})
      %{opts: opts}
    end

    test "adds, removes and lists over the release up kept, with the key given", %{
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      key = Path.join(dir, "bob.pub")

      assert ehosctl(["server", "admin", "add", "bob", "--public-key", key], opts) ==
               {0, "✓ Done.\n", ""}

      assert ehosctl(~w(server admin remove shared --ssh-key /keys/ada), opts) ==
               {0, "✓ Done.\n" <> kit_reminder("trial"), ""}

      assert ehosctl(~w(server admin list), opts) == {0, "✓ Done.\n", ""}

      kept = platform_opts(home, "trial", source: source(home, "trial", "release"))

      assert administrators_calls() == [
               {{:add, "bob", key}, kept},
               {{:remove, "shared"}, Map.put(kept, :ssh_key, "/keys/ada")},
               {:list, kept}
             ]
    end

    test "up names the first administrator and the provisioning key it is given", %{
      opts: opts,
      home: home
    } do
      assert ehosctl(~w(server up --administrator ada --provisioning-key /keys/ada.pub), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("trial"), ""}

      assert platform_calls() == [
               up:
                 up_opts(home, "trial",
                   source: source(home, "trial", "release"),
                   administrator: "ada",
                   provisioning_key: "/keys/ada.pub"
                 )
             ]
    end

    # eh-os D-199: the person who makes a server is its first installation administrator by their
    # user name, which EhosPlatform.Server.up/1 makes a name of; `--administrator` overrides it
    # there.
    test "up passes the user name, else the login name, for the first administrator", %{
      opts: opts,
      home: home
    } do
      for {env, user} <- [
            {%{"USER" => "ada", "LOGNAME" => "root"}, "ada"},
            {%{"USER" => "", "LOGNAME" => "bob"}, "bob"},
            {%{}, ""}
          ] do
        stub_env(env)
        assert ehosctl(~w(server up), opts) == {0, "✓ up done.\n" <> kit_reminder("trial"), ""}

        assert platform_calls() == [
                 up:
                   platform_opts(home, "trial",
                     source: source(home, "trial", "release"),
                     default_administrator: user
                   )
               ]
      end

      # Only up names an administrator.
      assert ehosctl(~w(server status), opts) == {0, "✓ status done.\n", ""}

      assert platform_calls() == [
               status: platform_opts(home, "trial", source: source(home, "trial", "release"))
             ]
    end

    test "remove removes the person's SSH entry after their key, under the lock", %{
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      entries(
        [
          %{name: "ana", blocks: ["198.51.100.4/32"], changed_at: nil},
          %{name: "bob", blocks: ["192.0.2.7/32"], changed_at: nil}
        ],
        false
      )

      answer_platform(:remove_entry, fn _opts ->
        send(self(), {:export, hand_over("trial", Path.join(dir, "trial.age"), opts)})

        {:ok,
         %EhosPlatform.Report{
           outcome: "SSH is no longer admitted from 198.51.100.4/32.",
           warnings: [{"SSH still admits addresses of 198.51.100.4/32.", "An entry holds them."}]
         }}
      end)

      assert ehosctl(~w(server admin remove ana), opts) ==
               {0,
                """
                ✓ Done. SSH is no longer admitted from 198.51.100.4/32.

                ! SSH still admits addresses of 198.51.100.4/32.
                  An entry holds them.
                """ <> kit_reminder("trial"), ""}

      kept = platform_opts(home, "trial", source: source(home, "trial", "release"))
      assert administrators_calls() == [{{:remove, "ana"}, kept}]
      assert platform_calls() == [entries: kept, remove_entry: Map.put(kept, :entry, "ana")]
      assert_received {:export, export}
      assert export == {:error, :failed, busy(home, "trial")}
    end

    test "remove removes only the key when no entry has the person's name", %{
      opts: opts,
      home: home
    } do
      entries([%{name: "ana", blocks: ["198.51.100.4/32"], changed_at: nil}], false)

      assert ehosctl(~w(server admin remove bob), opts) ==
               {0, "✓ Done.\n" <> kit_reminder("trial"), ""}

      kept = platform_opts(home, "trial", source: source(home, "trial", "release"))
      assert platform_calls() == [entries: kept]
    end

    test "remove from a copy removes the key, and prints the command the owner runs", %{
      opts: opts,
      home: home
    } do
      entries(
        [
          %{name: "ana", blocks: ["198.51.100.4/32"], changed_at: nil},
          %{name: "bob", blocks: ["192.0.2.7/32"], changed_at: nil}
        ],
        true
      )

      assert ehosctl(~w(server admin remove ana), opts) ==
               {0,
                """
                ✓ Done.

                ! SSH to the server still admits the addresses of the entry ana.
                  Ask the owner of the state to run:
                    ehosctl server allow --installation trial --remove ana
                """ <> copy_reminder("trial"), ""}

      kept = platform_opts(home, "trial", source: source(home, "trial", "release"))
      assert platform_calls() == [entries: kept]
    end

    test "remove says how to remove the entry later when the platform keeps it, with what " <>
           "OpenTofu printed apart",
         %{opts: opts} do
      entries(
        [
          %{name: "ana", blocks: ["198.51.100.4/32"], changed_at: nil},
          %{name: "bob", blocks: ["192.0.2.7/32"], changed_at: nil}
        ],
        false
      )

      answer_platform(
        :remove_entry,
        {:error, EhosPlatform.Failure.new("The plan failed.", "tofu", "Error: expired token\n")}
      )

      assert ehosctl(~w(server admin remove ana), opts) ==
               {0,
                """
                ✓ Done.

                ! SSH to the server still admits the addresses of the entry ana.
                  The plan failed. To remove it later, run:
                    ehosctl server allow --installation trial --remove ana
                #{String.trim_trailing(kit_reminder("trial"))}

                tofu printed:
                  Error: expired token
                """, ""}
    end

    test "remove says when the firewall may already have the change", %{opts: opts} do
      entries(
        [
          %{name: "ana", blocks: ["198.51.100.4/32"], changed_at: nil},
          %{name: "bob", blocks: ["192.0.2.7/32"], changed_at: nil}
        ],
        false
      )

      answer_platform(
        :remove_entry,
        {:error, EhosPlatform.Failure.applied("The entries were not written")}
      )

      assert ehosctl(~w(server admin remove ana), opts) ==
               {0,
                """
                ✓ Done.

                ! The firewall may already have stopped admitting the addresses of the entry ana.
                  The entries were not written. To see the entries that are left, run:
                    ehosctl server allow --installation trial --list
                """ <> kit_reminder("trial"), ""}
    end

    test "remove from a copy whose entries cannot be read asks the owner for the new kit", %{
      opts: opts,
      home: home
    } do
      answer_platform(:entries, {:error, "ssh_from.json cannot be read"})
      record = Path.join([home, "trial", "installation.json"])

      for {place, reminder} <- [
            {~s({"provider":"oci","owner":false}), copy_reminder("trial")},
            {~s({"provider":"oci","handed_over":{"at":"2026-12-28T10:00:00Z"}}),
             copy_reminder("trial")},
            {~s({"provider":"oci"}), kit_reminder("trial")}
          ] do
        File.write!(record, place)

        assert ehosctl(~w(server admin remove ana), opts) == {0, "✓ Done.\n" <> reminder, ""}
      end
    end

    test "remove from a copy that holds only the person's entry asks the owner, whose entries " <>
           "may differ",
         %{opts: opts} do
      entries([%{name: "ana", blocks: ["198.51.100.4/32"], changed_at: nil}], true)

      assert ehosctl(~w(server admin remove ana --aws-profile ops), opts) ==
               {0,
                """
                ✓ Done.

                ! SSH to the server still admits the addresses of the entry ana.
                  Ask the owner of the state to run:
                    ehosctl server allow --installation trial --remove ana
                """ <> copy_reminder("trial"), ""}

      assert [entries: listed] = platform_calls()
      assert listed[:aws_profile] == "ops"
    end

    test "remove keeps the last entry, and says to admit another first", %{
      opts: opts,
      home: home
    } do
      entries([%{name: "ana", blocks: ["198.51.100.4/32"], changed_at: nil}], false)

      assert ehosctl(~w(server admin remove ana), opts) ==
               {0,
                """
                ✓ Done.

                ! SSH to the server still admits the addresses of the entry ana.
                  It is the last entry, and ehosctl keeps at least one. Once another entry admits SSH, run:
                    ehosctl server allow --installation trial --remove ana
                """ <> kit_reminder("trial"), ""}

      kept = platform_opts(home, "trial", source: source(home, "trial", "release"))
      assert platform_calls() == [entries: kept]
    end

    test "remove changes nothing while another command holds the lock", %{
      opts: opts,
      home: home
    } do
      entries(
        [
          %{name: "ana", blocks: ["198.51.100.4/32"], changed_at: nil},
          %{name: "bob", blocks: ["192.0.2.7/32"], changed_at: nil}
        ],
        false
      )

      held =
        Ehosctl.Server.with_lock(home, "trial", fn ->
          ehosctl(~w(server admin remove ana), opts)
        end)

      assert held == {1, "", "ehosctl: #{busy(home, "trial")}\n"}
      assert administrators_calls() == []
      assert [entries: _kept] = platform_calls()
    end

    test "remove removes no entry when the key stays", %{opts: opts} do
      entries([%{name: "ana", blocks: ["198.51.100.4/32"], changed_at: nil}], false)
      mock_administrators({:error, "ana is the last installation administrator."})

      assert ehosctl(~w(server admin remove ana), opts) ==
               {1, "", "ehosctl: ana is the last installation administrator.\n"}

      assert [entries: _kept] = platform_calls()
    end

    test "fails with what the server said", %{opts: opts} do
      mock_administrators(
        {:error,
         "ehosctl did not remove ada, because ada is the last installation administrator."}
      )

      assert ehosctl(~w(server admin remove ada), opts) ==
               {1, "",
                "ehosctl did not remove ada, because ada is the last installation " <>
                  "administrator.\n"}
    end

    test "needs a name, and --public-key to add", %{opts: opts} do
      assert {2, "", error} = ehosctl(~w(server admin add bob), opts)
      assert error =~ "--public-key"
      assert administrators_calls() == []
    end
  end

  describe "server status, tunnel and down" do
    test "say on stderr which installation they act on and why, when a person reads stderr", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.5.0", modules(dir))])
      {0, _stdout, ""} = ehosctl(~w(server up --provider oci), opts)
      made(home, "trial")
      _up = platform_calls()
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)

      assert ehosctl(~w(server status), opts) ==
               {0, "✓ status done.\n",
                "Installation: trial, the only server on this computer\n\n"}

      assert ehosctl(~w(server status --installation trial), opts) ==
               {0, "✓ status done.\n", "Installation: trial, from --installation\n\n"}

      made(home, "acme")

      assert ehosctl(~w(server status), opts) ==
               {0, "✓ status done.\n",
                "Installation: trial, no installation is named or current\n\n"}

      :ok =
        Config.write(
          %Config{current: "trial", installations: %{"trial" => %{"url" => "https://ehos.t"}}},
          opts[:config_dir]
        )

      assert ehosctl(~w(server status), opts) ==
               {0, "✓ status done.\n", "Installation: trial, the current installation\n\n"}

      stub_env(%{"EHOSCTL_INSTALLATION" => "trial"})

      assert ehosctl(~w(server status), opts) ==
               {0, "✓ status done.\n", "Installation: trial, from EHOSCTL_INSTALLATION\n\n"}

      stub_env(%{"EHOSCTL_INSTALLATION" => "trial", "CI" => "true"})
      assert ehosctl(~w(server status), opts) == {0, "✓ status done.\n", ""}
    end

    test "plan against the release up kept, without asking GitHub", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.5.0", modules(dir))])
      {0, _stdout, ""} = ehosctl(~w(server up --provider oci), opts)
      made(home, "trial")
      write_state(home, "trial")
      _up = platform_calls()

      # A newer release is out, and then GitHub no longer answers: neither changes the modules.
      serve_releases(github, [release("0.6.0", modules(dir)), release("0.5.0", modules(dir))])
      FakeHTTP.down(github)

      assert ehosctl(~w(server status), opts) == {0, "✓ status done.\n", ""}
      assert ehosctl(~w(server tunnel --port 16500), opts) == {0, "✓ tunnel done.\n", ""}

      # ehosctl knows no installation trial, so it has nothing to forget.
      assert ehosctl(~w(server down --installation trial --yes), opts) ==
               {0, "✓ down done.\n", ""}

      kept = source(home, "trial", "release")

      assert platform_calls() == [
               status: platform_opts(home, "trial", source: kept),
               tunnel: platform_opts(home, "trial", source: kept, port: 16_500),
               down: platform_opts(home, "trial", source: kept)
             ]

      assert kept(home) == "0.5.0"
    end

    # Run as printed, a command that left the installation out would reach whichever is current
    # by then (ehos-tools#194).
    test "name the installation in every command the platform suggests", %{
      opts: opts,
      home: home,
      github: github,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir))])
      made(home, "trial")

      assert ehosctl(~w(server status), opts) == {0, "✓ status done.\n", ""}

      assert platform_calls() == [
               status: platform_opts(home, "trial", source: source(home, "trial", "release"))
             ]
    end

    test "download the kept release again when its archive is gone, and only that one", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir)), release("0.5.0", modules(dir))])

      {0, _stdout, ""} = ehosctl(~w(server up --provider oci --version 0.5.0), opts)
      made(home, "trial")
      File.rm!(Path.join([home, "trial", "release", "ehos-modules.tar.gz"]))

      assert ehosctl(~w(server status), opts) == {0, "✓ status done.\n", ""}
      assert kept(home) == "0.5.0"

      # A release that no longer names that archive is refused, and nothing is changed.
      File.rm!(Path.join([home, "trial", "release", "ehos-modules.tar.gz"]))
      serve_releases(github, [release("0.5.0", modules(dir, "aws"))])

      assert ehosctl(~w(server status), opts) == {1, "", @modules_gone}
      assert kept(home) == "0.5.0"
    end

    test "take the newest release for a server made with Mix, and keep it", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      made(home, "trial")
      serve_releases(github, [release("0.5.0", modules(dir))])

      assert ehosctl(~w(server status), opts) == {0, "✓ status done.\n", ""}

      assert platform_calls() == [
               status: platform_opts(home, "trial", source: source(home, "trial", "release"))
             ]

      assert kept(home) == "0.5.0"
    end

    test "need no release to close a tunnel", %{github: github, opts: opts, home: home} do
      made(home, "trial")
      FakeHTTP.down(github)

      assert ehosctl(~w(server tunnel --close), opts) == {0, "✓ close_tunnel done.\n", ""}
      assert platform_calls() == [close_tunnel: platform_opts(home, "trial", [])]
    end

    test "download nothing without the state's passphrase, which the platform then refuses", %{
      github: github,
      opts: opts,
      home: home
    } do
      made(home, "trial")
      FakeHTTP.down(github)
      stub_env(%{})
      opts = opts |> Keyword.delete(:passphrase)

      assert ehosctl(~w(server status), opts) == {0, "✓ status done.\n", ""}
      assert platform_calls() == [status: platform_opts(home, "trial", passphrase: nil)]
      refute File.exists?(Path.join([home, "trial", "release"]))
    end

    test "unpack the kept archive again only when modules/ is not known to be its", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.5.0", modules(dir))])
      {0, _stdout, ""} = ehosctl(~w(server up --provider oci), opts)
      made(home, "trial")
      main_tf = Path.join([home, "trial", "release", "modules", "deploy/tofu/oci/main.tf"])

      File.write!(main_tf, "# changed\n")
      assert ehosctl(~w(server status), opts) == {0, "✓ status done.\n", ""}
      assert File.read!(main_tf) == "# changed\n"

      File.rm!(Path.join([home, "trial", "release", "modules.sha256"]))
      assert ehosctl(~w(server status), opts) == {0, "✓ status done.\n", ""}
      assert File.read!(main_tf) == "# oci\n"
    end

    test "finish a keep that was interrupted between its renames", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir)), release("0.5.0", modules(dir))])

      {0, _stdout, ""} = ehosctl(~w(server up --provider oci --version 0.6.0), opts)
      {0, _stdout, ""} = ehosctl(~w(server up --provider oci --version 0.5.0), opts)
      made(home, "trial")
      FakeHTTP.down(github)

      # As keep/1 leaves it when stopped after moving the old release aside: 0.5.0 is the new one.
      base = Path.join([home, "trial", "release"])
      File.rename!(base, base <> ".next")
      File.cp_r!(base <> ".next", base <> ".previous")

      File.write!(
        Path.join(base <> ".previous", "release.json"),
        File.read!(Path.join(base <> ".next", "release.json")) |> String.replace("0.5.0", "0.6.0")
      )

      assert ehosctl(~w(server status), opts) == {0, "✓ status done.\n", ""}
      assert kept(home) == "0.5.0"
      refute File.exists?(base <> ".previous") or File.exists?(base <> ".next")

      # Stopped with no new release beside it, the old one is put back.
      File.rename!(base, base <> ".previous")
      assert ehosctl(~w(server status), opts) == {0, "✓ status done.\n", ""}
      assert kept(home) == "0.5.0"
    end

    test "down says what is lost, and removes the server once the installation's name is typed",
         %{github: github, opts: opts, home: home, tmp_dir: dir} do
      serve_releases(github, [release("0.5.0", modules(dir, "aws"))])
      made(home, "acme")
      write_state(home, "acme")

      File.write!(
        Path.join([home, "acme", "installation.json"]),
        ~s({"provider": "aws", "region": "eu-central-1"})
      )

      current!(opts, "acme")
      mock_answer("acme\n")

      # ehosctl still knows the installation, and may keep a sign-in to it: a warning says how
      # to forget both if the server is not made again (ehos-tools#1016).
      assert ehosctl(~w(server down), opts) ==
               {0,
                """
                ✓ down done.

                ! ehosctl still knows the installation acme.
                  If you do not make the server again, remove your sign-in and the installation from ehosctl:
                    ehosctl logout --installation acme
                    ehosctl installations remove acme
                """, ""}

      assert_received {:asked, question}

      assert question ==
               """
               This removes the server of the installation acme on AWS in eu-central-1, permanently:
                 - the server ehos-acme and its disk, with the database of EHOS and the database of
                   each application on it;
                 - its network;
                 - its public address, which goes back to AWS, who can give it to anyone:
                   remove it from each rule that admits it, such as the rule of a mail relay.
               You cannot get back what this removes. EHOS makes no backups by itself.
               `ehosctl server backup --installation acme` writes a copy of the database of EHOS to this
               computer. The copy does not hold the databases of the applications.
               The installation acme serves https://ehos.example.org.

               """ <> "Type the name of the installation, acme, to remove its server: "

      assert platform_calls() == [
               down: platform_opts(home, "acme", source: source(home, "acme", "release"))
             ]
    end

    test "down takes --yes only with --installation on the command line, and then asks nothing",
         %{github: github, opts: opts, home: home, tmp_dir: dir} do
      made(home, "acme")
      write_state(home, "acme")
      mock_no_question()

      # Neither the only server, the current installation nor EHOSCTL_INSTALLATION names it for
      # --yes.
      assert ehosctl(~w(server down --yes), opts) == {2, "", @yes_refused}

      current!(opts, "acme")
      assert ehosctl(~w(server down --yes), opts) == {2, "", @yes_refused}

      stub_env(%{"EHOSCTL_INSTALLATION" => "acme"})
      assert ehosctl(~w(server down --yes), opts) == {2, "", @yes_refused}
      assert platform_calls() == []

      serve_releases(github, [release("0.5.0", modules(dir))])
      stub_env(%{})

      assert ehosctl(~w(server down --installation acme --yes), opts) ==
               {0,
                "✓ down done.\n\n! ehosctl still knows the installation acme.\n" <>
                  "  If you do not make the server again, remove your sign-in and the " <>
                  "installation from ehosctl:\n" <>
                  "    ehosctl logout --installation acme\n" <>
                  "    ehosctl installations remove acme\n", ""}

      assert platform_calls() == [
               down: platform_opts(home, "acme", source: source(home, "acme", "release"))
             ]
    end

    test "down says to move the backups in the folder before the folder is removed",
         %{github: github, opts: opts, home: home, tmp_dir: dir} do
      made(home, "acme")
      write_state(home, "acme")
      mock_no_question()
      serve_releases(github, [release("0.5.0", modules(dir))])
      backups = Path.join([home, "acme", "backups"])
      File.mkdir_p!(backups)
      File.write!(Path.join(backups, "ehos-acme-0.48.0-20261226T100000Z.age"), "")
      kept = {"The folder stays on this computer.", "To remove it: rm -r acme"}
      answer_platform(:down, {:ok, %EhosPlatform.Report{outcome: "Removed.", warnings: [kept]}})

      assert ehosctl(~w(server down --installation acme --yes), opts) ==
               {0,
                """
                ✓ Removed.

                ! If you remove the folder of the installation, you remove the backups of the database of EHOS in #{backups} with it.
                  Move them to another place first. Keep the state passphrase, or the private key of --to, as long as you keep them.

                ! The folder stays on this computer.
                  To remove it: rm -r acme
                """, ""}
    end

    test "down says to move the recovery kits and the backups before the folder is removed",
         %{github: github, opts: opts, home: home, tmp_dir: dir} do
      made(home, "acme")
      write_state(home, "acme")
      mock_no_question()
      serve_releases(github, [release("0.5.0", modules(dir))])

      for {folder, file} <- [
            {"backups", "ehos-acme-0.48.0-20261226T100000Z.age"},
            {"recovery-kits", "ehos-acme-recovery-kit-2026-12-28.age"}
          ] do
        File.mkdir_p!(Path.join([home, "acme", folder]))
        File.write!(Path.join([home, "acme", folder, file]), "")
      end

      kept = {"The folder stays on this computer.", "To remove it: rm -r acme"}
      answer_platform(:down, {:ok, %EhosPlatform.Report{outcome: "Removed.", warnings: [kept]}})

      assert ehosctl(~w(server down --installation acme --yes), opts) ==
               {0,
                """
                ✓ Removed.

                ! If you remove the folder of the installation, you remove the backups of the database of EHOS in #{Path.join([home, "acme", "backups"])} with it.
                  Move them to another place first. Keep the state passphrase, or the private key of --to, as long as you keep them.

                ! If you remove the folder of the installation, you remove the recovery kits in #{Path.join([home, "acme", "recovery-kits"])} with it.
                  Move them to another place first. Keep a kit as long as you keep a snapshot of OpenBao or a backup of the database from before the next kit.

                ! The folder stays on this computer.
                  To remove it: rm -r acme
                """, ""}
    end

    test "down says that the keychain keeps the state passphrase, and how to remove it with " <>
           "the folder",
         %{github: github, opts: opts, home: home, tmp_dir: dir} do
      made(home, "acme")
      File.write!(Path.join([home, "acme", "terraform.tfstate"]), "{}")
      opts = Keyword.delete(opts, :passphrase)
      stub_env(%{})
      mock_no_question()
      serve_releases(github, [release("0.5.0", modules(dir))])
      Hammox.stub(Ehosctl.StatePassphraseMock, :get, fn "acme" -> {:ok, "kept passphrase!!"} end)
      Hammox.stub(Ehosctl.StatePassphraseMock, :where, fn -> "the Secret Service" end)

      Hammox.stub(Ehosctl.StatePassphraseMock, :commands, fn "acme" ->
        %{
          read: "secret-tool lookup service ehosctl-state-passphrase account acme",
          remove: "secret-tool clear service ehosctl-state-passphrase account acme"
        }
      end)

      {0, stdout, ""} = ehosctl(~w(server down --installation acme --yes), opts)

      assert stdout =~
               "! The Secret Service keeps the state passphrase of the installation acme.\n" <>
                 "  ehosctl server up reads it there to make the server again. Do not run " <>
                 "the next command after you import acme again: it then removes the passphrase " <>
                 "of that import. A folder that you moved, or a backup of its database, can need " <>
                 "the passphrase. If none does, remove it when you remove the folder:\n" <>
                 "    secret-tool clear service ehosctl-state-passphrase account acme\n"
    end

    # `tofu destroy` with no state removes nothing, and writes an empty state with the passphrase
    # it was given, which can be the one of a folder that was moved (ehos-tools#1876).
    test "down refuses a folder that holds no state, before it asks anything",
         %{github: github, opts: opts, home: home, tmp_dir: dir} do
      made(home, "acme")
      serve_releases(github, [release("0.5.0", modules(dir))])
      mock_no_question()
      command = ~w(server down --installation acme)

      no_state =
        {1, "",
         """
         ehosctl removed nothing.
           The folder of the installation acme, #{Path.join(home, "acme")}, holds no state. The state says what to remove.
         What to do:
           If you moved the folder or its state, move it back, and run the command again. If the console of the provider shows nothing of this installation, remove the folder. If the state is lost on GCP or Oracle Cloud, move the folder to another place, run `ehosctl server adopt`, and then this command. If it is lost on AWS or OVHcloud, or `adopt` refuses, remove the server, its network and its public address in the console of the provider. On AWS and GCP, turn off the deletion protection of the server first.
         """}

      assert ehosctl(command, opts) == no_state

      # Also with the keychain's passphrase.
      stub_env(%{})
      mock_kept_passphrase("acme")
      assert ehosctl(command, Keyword.delete(opts, :passphrase)) == no_state

      # The folder can hold kits, which removing it would remove.
      kits = Path.join([home, "acme", "recovery-kits"])
      File.mkdir_p!(kits)
      File.write!(Path.join(kits, "ehos-acme-recovery-kit-2026-12-28.age"), "")
      {1, "", said} = no_state

      assert ehosctl(command, opts) ==
               {1, "",
                String.replace(
                  said,
                  "this installation, remove the folder.",
                  "this installation, move the recovery kits in #{kits} to another place, then " <>
                    "remove the folder."
                )}

      # The file of 0 bytes that an apply which was killed leaves.
      File.write!(Path.join([home, "acme", "terraform.tfstate"]), "")

      assert ehosctl(command, opts) ==
               {1, "",
                """
                ehosctl removed nothing.
                  ehosctl finds no state that it can use in the folder of the installation acme, #{Path.join(home, "acme")}. The folder can hold a backup of the database, a backup or a copy of a state, or files that ehosctl cannot read.
                What to do:
                  Keep the state passphrase while the folder can need it. If ehosctl cannot read the folder, give yourself access to it. If you moved the state, move it back. Then run the command again. If the state is lost on GCP or Oracle Cloud, move the folder to another place, run `ehosctl server adopt`, and then this command. If it is lost on AWS or OVHcloud, or `adopt` refuses, remove the server, its network and its public address in the console of the provider. On AWS and GCP, turn off the deletion protection of the server first.
                """}

      assert platform_calls() == []
    end

    test "down does not say to remove a passphrase of the keychain that it did not use",
         %{github: github, opts: opts, home: home, tmp_dir: dir} do
      made(home, "acme")
      File.write!(Path.join([home, "acme", "terraform.tfstate"]), "{}")
      mock_no_question()
      serve_releases(github, [release("0.5.0", modules(dir))])
      opts = Keyword.delete(opts, :passphrase)
      stub_env(%{"EHOS_STATE_PASSPHRASE" => @passphrase})
      Hammox.stub(Ehosctl.StatePassphraseMock, :get, fn "acme" -> {:ok, "kept passphrase!!"} end)
      Hammox.stub(Ehosctl.StatePassphraseMock, :where, fn -> "the Secret Service" end)

      Hammox.stub(Ehosctl.StatePassphraseMock, :commands, fn "acme" ->
        %{
          read: "secret-tool lookup service ehosctl-state-passphrase account acme",
          remove: "secret-tool clear service ehosctl-state-passphrase account acme"
        }
      end)

      {0, stdout, _warned} = ehosctl(~w(server down --installation acme --yes), opts)

      assert stdout =~ "✓ down done."
      refute stdout =~ "secret-tool clear"
    end

    # A server made before Stage 13 is under `trial`, while the installation signed in to, and
    # current, is named after its host, too long to name a server (ehos-tools#194).
    test "with no server under the installation, refuse naming the installations that have " <>
           "one, before anything runs",
         %{opts: opts, home: home, github: github, tmp_dir: dir} do
      serve_releases(github, [release("0.6.0", modules(dir))])
      made(home, "trial")
      File.mkdir_p!(Path.join(home, "plugin-cache"))
      current!(opts, "ehos-92-5-148-138")

      for argv <- [~w(status), ~w(tunnel), ~w(tunnel --close), ~w(down --yes)] do
        assert ehosctl(["server" | argv], opts) ==
                 {2, "",
                  "ehosctl: This computer has no server for the installation " <>
                    "ehos-92-5-148-138 (the current installation). It has a server for the " <>
                    "installation trial. Run the command again with --installation trial.\n"}
      end

      made(home, "check")

      assert ehosctl(~w(server status --installation acme), opts) ==
               {2, "",
                "ehosctl: This computer has no server for the installation acme. It has " <>
                  "servers for the installations check, trial. Run the command again with " <>
                  "--installation and one of them.\n"}

      assert platform_calls() == []

      assert ehosctl(~w(server status --installation trial), opts) ==
               {0, "✓ status done.\n", ""}
    end

    test "with no server on this machine at all, refuse saying how to make one", %{
      opts: opts,
      home: home
    } do
      assert ehosctl(~w(server status), opts) ==
               {1, "",
                "ehosctl: This computer has no server for the installation trial (no " <>
                  "installation is named or current), or for another installation in #{home}.\n" <>
                  "What to do:\n" <>
                  "  Make one, where PROVIDER is one of aws, gcp, oci, ovh:\n" <>
                  "  ehosctl server up --provider PROVIDER --installation trial\n"}

      stub_env(%{"EHOSCTL_INSTALLATION" => "acme"})

      assert ehosctl(~w(server status), opts) ==
               {1, "",
                "ehosctl: This computer has no server for the installation acme " <>
                  "(EHOSCTL_INSTALLATION), or for another installation in #{home}.\n" <>
                  "What to do:\n" <>
                  "  Make one, where PROVIDER is one of aws, gcp, oci, ovh:\n" <>
                  "  ehosctl server up --provider PROVIDER --installation acme\n"}

      # `server up` refuses the name local, so the advice does not give it.
      assert {1, "", stderr} = ehosctl(~w(server status --installation local), opts)
      assert stderr =~ "  ehosctl server up --provider PROVIDER --installation NAME\n"

      assert platform_calls() == []
    end

    test "refuse another --version than up kept", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir)), release("0.5.0", modules(dir))])

      {0, _stdout, ""} = ehosctl(~w(server up --provider oci --version 0.5.0), opts)
      made(home, "trial")

      assert ehosctl(~w(server status --version 0.6.0), opts) ==
               {2, "",
                "ehosctl: This server was made from the modules of EHOS 0.5.0.\n" <>
                  "What to do:\n" <>
                  "  To move it to the modules of 0.6.0, run ehosctl server up with --version.\n" <>
                  "  ehosctl server up --installation trial --version 0.6.0\n"}

      # A version that a shell would expand is quoted for one, and with a character a terminal
      # acts on, no command is offered.
      assert ehosctl(["server", "status", "--version", "x$(id)'y"], opts) ==
               {2, "",
                "ehosctl: This server was made from the modules of EHOS 0.5.0.\n" <>
                  "What to do:\n" <>
                  "  To move it to the modules of x$(id)'y, run ehosctl server up with --version.\n" <>
                  "  ehosctl server up --installation trial --version 'x$(id)'\\''y'\n"}

      assert ehosctl(["server", "status", "--version", "x$(id)'\e"], opts) ==
               {2, "",
                "ehosctl: This server was made from the modules of EHOS 0.5.0.\n" <>
                  "What to do:\n" <>
                  ~S|  To move it to the modules of "x$(id)'\e", run ehosctl server up with | <>
                  "--version.\n"}
    end

    # ehos-tools#430: a `y` out of habit, a wrong installation's name, or no answer, as a
    # script's stdin gives, removes nothing, downloads nothing, and fails so a script sees it.
    test "down removes nothing unless the installation's exact name is typed", %{
      github: github,
      opts: opts,
      home: home
    } do
      made(home, "acme")
      write_state(home, "acme")
      FakeHTTP.down(github)

      for answer <- ["y\n", "yes\n", "Acme\n", "trial\n", "acm\n", "\n", nil] do
        mock_answer(answer)

        assert ehosctl(~w(server down --installation acme), opts) ==
                 {1, "",
                  "ehosctl removed nothing.\n" <>
                    "  You did not type the name of the installation, acme.\n" <>
                    "What to do:\n" <>
                    "  To remove its server, run the command again:\n" <>
                    "  ehosctl server down --installation acme\n"}

        assert_received {:asked, question}

        assert question ==
                 """
                 This removes the server of the installation acme on Oracle Cloud, permanently:
                   - the server ehos-acme and its disk, with the database of EHOS and the database of
                     each application on it;
                   - its network;
                   - its public address, which goes back to Oracle Cloud, who can give it to anyone:
                     remove it from each rule that admits it, such as the rule of a mail relay.
                 You cannot get back what this removes. EHOS makes no backups by itself.
                 `ehosctl server backup --installation acme` writes a copy of the database of EHOS to this
                 computer. The copy does not hold the databases of the applications.

                 """ <> "Type the name of the installation, acme, to remove its server: "
      end

      assert platform_calls() == []
      refute File.exists?(Path.join([home, "acme", "release"]))
    end

    test "down refuses an installation that was never made, and asks nothing", %{
      opts: opts,
      home: home
    } do
      mock_no_question()

      assert ehosctl(~w(server down --installation acme), opts) ==
               {1, "",
                "ehosctl: This computer has no server for the installation acme, or for " <>
                  "another installation in #{home}.\n" <>
                  "What to do:\n" <>
                  "  Make one, where PROVIDER is one of aws, gcp, oci, ovh:\n" <>
                  "  ehosctl server up --provider PROVIDER --installation acme\n"}

      assert platform_calls() == []
    end

    test "take the options that size a server on up alone", %{opts: opts} do
      assert ehosctl(~w(server status --ocpus 1), opts) ==
               {2, "",
                """
                ehosctl: unrecognized arguments: "--ocpus", "1"

                See `ehosctl help server status`.
                """}
    end

    test "say how to go on when config.json cannot be read", %{
      opts: opts,
      home: home,
      github: github,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir))])
      made(home, "trial")
      File.mkdir_p!(opts[:config_dir])
      File.write!(Path.join(opts[:config_dir], "config.json"), "{not json")

      assert ehosctl(~w(server status), opts) ==
               {1, "",
                "ehosctl: #{opts[:config_dir]}/config.json is not JSON. Correct or remove the " <>
                  "file. You can also name the installation with --installation or " <>
                  "EHOSCTL_INSTALLATION.\n"}

      assert ehosctl(~w(server status --installation trial), opts) ==
               {0, "✓ status done.\n", ""}
    end

    test "down in a copy refuses before it asks for the installation's name", %{
      opts: opts,
      home: home
    } do
      made(home, "acme")

      File.write!(
        Path.join([home, "acme", "installation.json"]),
        ~s({"provider":"oci","owner":false})
      )

      mock_no_question()

      assert ehosctl(~w(server down --installation acme), opts) ==
               {1, "",
                "ehosctl: This computer holds a copy of the installation acme, and another " <>
                  "installation administrator owns its state. Ask them to run " <>
                  "`ehosctl server down --installation acme`: from a copy, it plans from a state " <>
                  "that misses their changes. If they handed the installation over to you, or no " <>
                  "owner is left, run `ehosctl server down --force --installation acme`: this copy " <>
                  "then owns the state, and every other copy of it is stale\n"}

      assert platform_calls() == []
    end

    test "down in a copy with --force asks for the name, and leaves the take-over to the platform",
         %{github: github, opts: opts, home: home, tmp_dir: dir} do
      made(home, "acme")
      write_state(home, "acme")

      File.write!(
        Path.join([home, "acme", "installation.json"]),
        ~s({"provider":"oci","owner":false})
      )

      serve_releases(github, [release("0.5.0", modules(dir))])
      expect(Ehosctl.TerminalMock, :gets, fn _question -> "acme\n" end)

      assert ehosctl(~w(server down --installation acme --force), opts) ==
               {0, "✓ down done.\n", ""}

      assert platform_calls() == [
               down:
                 platform_opts(home, "acme",
                   source: source(home, "acme", "release"),
                   force: true
                 )
             ]
    end
  end

  # ehos-tools#197: EHOS's release command, which an operator ran with a line of kubectl.
  describe "server invite" do
    setup %{opts: opts, home: home} do
      # An invitation is refused under an installation no server's state is kept under
      # (ehos-tools#194).
      for name <- ~w(trial acme), do: made(home, name)

      answer_invite(
        {:ok, %{invited: @invited_line, link: @link, administrator: nil, interrupted: nil}}
      )

      # No passphrase and no release: the invitation needs neither.
      %{opts: opts |> Keyword.delete(:passphrase) |> Keyword.put(:install, Invite)}
    end

    test "prints EHOS's line, the link on a line of its own, that the link is a password, and " <>
           "that the person sets a password for `ehosctl login`",
         %{
           opts: opts,
           home: home
         } do
      assert ehosctl(~w(server invite ada@example.com --installation acme), opts) ==
               {0,
                """
                ✓ #{@invited_line}

                    #{@link}

                #{@no_password}
                """, link_is_a_password("acme")}

      assert_received {:invite, invited}
      assert invited == invitation(home, "acme")
    end

    test "says when the person became the platform's administrator, and when kubectl failed " <>
           "after the link",
         %{opts: opts, home: home} do
      administrator = "Nobody was administrator yet: ada@example.com is ehos.administrator now."

      answer_invite(
        {:ok,
         %{
           invited: @invited_line,
           link: @link,
           administrator: administrator,
           interrupted: {"kubectl failed after it.", "What EHOS said after it may be missing."}
         }}
      )

      assert ehosctl(~w(server invite ada@example.com), opts) ==
               {0,
                """
                ✓ #{@invited_line}

                    #{@link}

                #{administrator}

                #{@no_password}
                """,
                link_is_a_password("trial") <>
                  "! kubectl failed after it.\n  What EHOS said after it may be missing.\n"}

      assert_received {:invite, invited}
      assert invited == invitation(home, "trial")
    end

    test "leaves out the command to disable the person when the address starts with a dash, " <>
           "which `people disable` would read as an option",
         %{opts: opts, home: home} do
      File.mkdir_p!(Path.join(home, "acme"))
      File.write!(Path.join([home, "acme", "kubeconfig"]), "{}")
      answer_kubectl({"#{@invited_line}\n#{@link}\n", 0})

      opts = opts |> Keyword.delete(:install) |> Keyword.put(:runner, Kubectl)

      {0, _stdout, stderr} =
        ehosctl(["server", "invite", "--yes@example.com", "--installation", "acme"], opts)

      assert stderr ==
               String.replace(
                 link_is_a_password("acme"),
                 "If another person possibly saw it, run `ehosctl people disable " <>
                   "ada@example.com --installation acme`.",
                 "If another person possibly saw it, disable the person with " <>
                   "`ehosctl people disable --installation acme`."
               )
    end

    test "writes the address into what EHOS evaluates as a string, through the installation's " <>
           "kubeconfig",
         %{opts: opts, home: home} do
      File.mkdir_p!(Path.join(home, "acme"))
      File.write!(Path.join([home, "acme", "kubeconfig"]), "{}")
      answer_kubectl({"#{@invited_line}\n#{@link}\n", 0})

      opts = opts |> Keyword.delete(:install) |> Keyword.put(:runner, Kubectl)
      email = ~S|a")<>throw(:injected)<>("@example.com|

      # Quoted, so that a shell passes it as one argument.
      assert ehosctl(["server", "invite", email, "--installation", "acme"], opts) ==
               {0,
                """
                ✓ #{@invited_line}

                    #{@link}

                #{@no_password}
                """, link_is_a_password(~S|'a")<>throw(:injected)<>("@example.com'|, "acme")}

      assert_received {:kubectl, args}

      assert args == [
               "--kubeconfig",
               Path.join([home, "acme", "kubeconfig"]),
               "--context",
               "ehos-acme",
               "--namespace",
               "ehos-system",
               "exec",
               "deployment/ehos-governance",
               "--container",
               "governance",
               "--",
               "bin/ehos",
               "eval",
               ~S|Ehos.Release.invite("a\")<>throw(:injected)<>(\"@example.com")|
             ]
    end

    test "is listed in the help, which says the link is a password", %{opts: opts} do
      assert ehosctl(~w(server --help), opts) == {0, server_help(), ""}
      {0, help, ""} = ehosctl(~w(server invite --help), opts)

      assert help == """
             ehosctl #{Ehosctl.version()}
             Print a link that signs a person in one time, within 15 minutes. It invites a new person. If the platform has no administrator, the person becomes it. The link is a password. The command goes through the tunnel that `ehosctl server tunnel` opens.

             USAGE:
                 ehosctl server invite [--installation NAME] EMAIL

             ARGS:

                 EMAIL        The email of a new person, or of a person who forgot their
                              password.

             OPTIONS:

                 --installation        The installation of the server. By default
                                       EHOSCTL_INSTALLATION, else the current installation,
                                       else the only server on this computer, else trial.

             Plane: platform. This command acts with an account that EHOS does not issue: an account of a cloud provider, an SSH key or a kubeconfig.

             """
    end

    test "refuses an installation no server's state is kept under, before inviting", %{opts: opts} do
      assert ehosctl(~w(server invite ada@example.com --installation ghost), opts) ==
               {2, "",
                "ehosctl: This computer has no server for the installation ghost. It has " <>
                  "servers for the installations acme, trial. Run the command again with " <>
                  "--installation and one of them.\n"}

      refute_received {:invite, _opts}
    end

    test "refuses an address EHOS would refuse before anything runs", %{opts: opts} do
      not_an_address =
        "is not an email address EHOS takes: one @ with something on each side, and no " <>
          "space, comma or semicolon"

      for {email, refusal} <- [
            {"ada@example.com,alan@example.com",
             ~s("ada@example.com,alan@example.com" #{not_an_address})},
            {"ada", ~s("ada" #{not_an_address})},
            {"ada\e[2J@example.com",
             ~S("ada\e[2J@example.com") <>
               " is not an email address EHOS takes: it holds bytes that are not UTF-8, a " <>
               "control or formatting character, or a space"}
          ] do
        assert ehosctl(["server", "invite", email], opts) == {2, "", "ehosctl: #{refusal}\n"}
        refute_received {:invite, _opts}
      end
    end

    test "says why it could not invite, and exits 1", %{opts: opts} do
      answer_invite({:error, "EHOS did not invite ada@example.com: (ArgumentError) no"})

      assert ehosctl(~w(server invite ada@example.com), opts) ==
               {1, "", "ehosctl: EHOS did not invite ada@example.com: (ArgumentError) no\n"}
    end
  end

  describe "what the platform says" do
    test "is printed in its shapes: the outcome, its values, a table, what a program printed, and next",
         %{opts: opts, home: home, github: github, tmp_dir: dir} do
      serve_releases(github, [release("0.6.0", modules(dir))])
      made(home, "trial")

      answer_platform(
        :status,
        {:ok,
         %EhosPlatform.Report{
           outcome: "The server ehos-trial answered.",
           values: [
             {"Address", "203.0.113.10"},
             {"SSH host key", "ssh-ed25519 SHA256:abc\nTrusted on first contact."}
           ],
           tables: [
             {"Nodes", ~w(NAME STATE VERSION AGE), [["ehos", "Ready", "v1.37.1+k3s1", "61d"]]}
           ],
           tool_output: [{"cloud-init status", "status: done\n"}],
           next: ["ehosctl server tunnel --installation trial"]
         }}
      )

      assert ehosctl(~w(server status), opts) ==
               {0,
                """
                ✓ The server ehos-trial answered.
                  Address        203.0.113.10
                  SSH host key   ssh-ed25519 SHA256:abc
                                 Trusted on first contact.

                Nodes
                NAME  STATE  VERSION       AGE
                ehos  Ready  v1.37.1+k3s1  61d

                cloud-init status printed:
                  status: done

                Next:
                  ehosctl server tunnel --installation trial
                """, ""}
    end

    test "names the secrets of a run, with a warning for one that is new",
         %{opts: opts, home: home, github: github, tmp_dir: dir} do
      serve_releases(github, [release("0.6.0", modules(dir))])
      made(home, "trial")
      kubeconfig = Path.join([home, "trial", "kubeconfig"])

      answer_platform(
        :tunnel,
        {:ok,
         %EhosPlatform.Report{
           outcome: "The tunnel to the API server of ehos-trial is open.",
           values: [{"Address", "127.0.0.1:16443"}],
           secrets: [
             %EhosPlatform.Secret{kind: :ssh_key, place: "/home/a/.ssh/ehos_oci"},
             %EhosPlatform.Secret{kind: :kubeconfig, place: kubeconfig, new?: true}
           ]
         }}
      )

      assert ehosctl(~w(server tunnel), opts) ==
               {0,
                """
                ✓ The tunnel to the API server of ehos-trial is open.
                  Address      127.0.0.1:16443
                  SSH key      /home/a/.ssh/ehos_oci
                  Kubeconfig   #{kubeconfig}

                ! The kubeconfig gives administrator access to the cluster until its certificate expires, within 12 hours.
                  Keep it to yourself. Do not share it. Do not copy it: `ehosctl server tunnel` writes it again.
                """, ""}
    end

    test "names up's secrets, warning of each shared one when up changed the server", %{
      opts: opts,
      home: home,
      github: github,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir))])

      share =
        "https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#share-an-installation-with-another-installation-administrator"

      secrets = fn new? ->
        [
          %EhosPlatform.Secret{
            kind: :state_passphrase,
            place: "EHOS_STATE_PASSPHRASE",
            new?: new?
          },
          %EhosPlatform.Secret{
            kind: :encrypted_state,
            place: "/h/trial/terraform.tfstate",
            new?: new?
          },
          %EhosPlatform.Secret{kind: :shared_ssh_key, place: "/h/.ssh/ehos_oci", new?: new?}
        ]
      end

      values = """
      ✓ The server ehos-trial is up, with k3s.
        Address            203.0.113.10
        State passphrase   EHOS_STATE_PASSPHRASE
        Encrypted state    /h/trial/terraform.tfstate
        Shared SSH key     /h/.ssh/ehos_oci
      """

      answer_platform(:up, fn _opts ->
        File.mkdir_p!(Path.join(home, "trial"))

        {:ok,
         %EhosPlatform.Report{
           outcome: "The server ehos-trial is up, with k3s.",
           values: [{"Address", "203.0.113.10"}],
           secrets: secrets.(Process.get(:changed?, true))
         }}
      end)

      {0, changed, ""} = ehosctl(~w(server up --provider oci), opts)

      assert changed ==
               values <>
                 """

                 ! Without the state passphrase, ehosctl cannot change or remove the server.
                   Keep it in the password manager that the installation administrators share, and give a copy to the recovery kit of the company that owns the installation.
                   The installation guide says how: #{share}

                 ! Without a current copy of the state, ehosctl cannot change or remove the server.
                   Keep it in the password manager that the installation administrators share, and give a copy to the recovery kit of the company that owns the installation. Copy it again after each `ehosctl server up`.
                   The installation guide says how: #{share}

                 ! The shared SSH key gives a shell on the server, as root, to each person who holds it.
                   Keep it in the password manager that the installation administrators share. Move to keys of your own: `ehosctl server admin add` for each person, then `ehosctl server admin remove shared`.
                   The installation guide says how: #{share}
                 """ <> kit_reminder("trial")

      Process.put(:changed?, false)

      assert ehosctl(~w(server up --provider oci), opts) ==
               {0, values <> kit_reminder("trial"), ""}
    end

    test "a failure shows what the program printed under its name", %{
      opts: opts,
      home: home,
      github: github,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir))])
      made(home, "trial")

      answer_platform(
        :tunnel,
        {:error,
         EhosPlatform.Failure.new(
           "`ssh` could not open the tunnel (exit status 255).",
           "ssh",
           "bind [127.0.0.1]:16443: Address already in use\n"
         )}
      )

      assert ehosctl(~w(server tunnel), opts) ==
               {1, "",
                """
                ehosctl: `ssh` could not open the tunnel (exit status 255).
                ssh printed:
                  bind [127.0.0.1]:16443: Address already in use
                """}
    end

    test "while it runs is on stderr, a wait with the whole minutes it has lasted", %{
      opts: opts,
      home: home,
      github: github,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.6.0", modules(dir))])
      made(home, "trial")

      answer_platform(:status, fn platform_opts ->
        say = platform_opts[:progress]
        say.({:step, "Opening the tunnel to 203.0.113.10"})
        for elapsed <- [0, 75_000, 125_000], do: say.({:waiting, "Waiting for SSH.", elapsed})
        say.({:warning, "The first boot finished with recoverable errors.", nil})
        say.({:tool_output, "cloud-init status --long", "status: done\n"})
        say.({:warning, "The key is another.", "The server can refuse it."})
        {:ok, %EhosPlatform.Report{outcome: "No tunnel is open.", ending: :unchanged}}
      end)

      assert ehosctl(~w(server status), opts) ==
               {0, "· No tunnel is open.\n",
                """
                ==> Opening the tunnel to 203.0.113.10
                ==> Waiting for SSH.
                ==> The wait has lasted 1 minute
                ==> The wait has lasted 2 minutes
                ! The first boot finished with recoverable errors.
                cloud-init status --long printed:
                  status: done
                ! The key is another.
                  The server can refuse it.
                """}
    end

    test "after an up whose release ehosctl could not keep is said with what to run", %{
      opts: opts,
      home: home,
      github: github,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.5.0", modules(dir))])

      # The release downloaded for this `up` is gone by the time `up` has applied it.
      answer_platform(:up, fn _opts ->
        File.rm_rf!(Path.join([home, "trial", "release.next"]))
        {:ok, %EhosPlatform.Report{outcome: "The server ehos-trial is up, with k3s."}}
      end)

      assert ehosctl(~w(server up --provider oci), opts) ==
               {1, "",
                not_kept(
                  home,
                  "ehosctl made the server with `up`:\n✓ The server ehos-trial is up, with k3s.\n" <>
                    String.trim_trailing(kit_reminder("trial"))
                )}
    end

    test "after an up that failed once it applied the modules is said with the failure", %{
      opts: opts,
      home: home,
      github: github,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.5.0", modules(dir))])

      answer_platform(:up, fn _opts ->
        File.rm_rf!(Path.join([home, "trial", "release.next"]))
        {:error, EhosPlatform.Failure.applied("The server's first boot did not finish cleanly.")}
      end)

      assert ehosctl(~w(server up --provider oci), opts) ==
               {1, "",
                not_kept(
                  home,
                  "ehosctl applied the modules, and then `up` failed: The server's first boot did not finish cleanly."
                )}
    end
  end

  # What `server up` says when it made the server `trial` from release 0.5.0 and could not keep
  # the release, and then what `up` said.
  defp not_kept(home, said) do
    """
    ehosctl could not keep the modules in #{home}/trial/release.next that made the \
    server. #{home}/trial/release: ehosctl cannot keep the release there (no such file or \
    directory).
    What to do:
      To keep them, run:
      ehosctl server up --installation trial --version 0.5.0

    #{said}
    """
  end

  describe "server allow" do
    setup %{github: github, opts: opts, home: home, tmp_dir: dir} do
      serve_releases(github, [release("0.5.0", modules(dir))])
      {0, _stdout, ""} = ehosctl(~w(server up --provider oci), opts)
      made(home, "trial")
      _up = platform_calls()
      FakeHTTP.down(github)
      %{opts: opts}
    end

    test "gives the entry, its addresses and the user name to the platform, with the release " <>
           "up kept",
         %{opts: opts, home: home} do
      stub_env(%{"USER" => "ana"})

      assert ehosctl(
               ~w(server allow --name office --address 192.0.2.0/24 --address 198.51.100.4),
               opts
             ) == {0, "✓ allow done.\n" <> kit_reminder("trial"), ""}

      assert ehosctl(~w(server allow --aws-profile ana), opts) ==
               {0, "✓ allow done.\n" <> kit_reminder("trial"), ""}

      kept = platform_opts(home, "trial", source: source(home, "trial", "release"))

      # It asks whether the folder is a copy before it reads the release.
      assert platform_calls() == [
               entries: platform_opts(home, "trial", []),
               allow:
                 Map.merge(kept, %{
                   entry: "office",
                   addresses: ["192.0.2.0/24", "198.51.100.4"],
                   default_administrator: "ana"
                 }),
               entries: platform_opts(home, "trial", aws_profile: "ana"),
               allow:
                 Map.merge(kept, %{
                   entry: nil,
                   addresses: [],
                   default_administrator: "ana",
                   aws_profile: "ana"
                 })
             ]
    end

    test "--remove gives the entry to remove to the platform", %{opts: opts, home: home} do
      assert ehosctl(~w(server allow --remove 192.0.2.0/24), opts) ==
               {0, "✓ remove_entry done.\n" <> kit_reminder("trial"), ""}

      assert platform_calls() == [
               entries: platform_opts(home, "trial", []),
               remove_entry:
                 platform_opts(home, "trial",
                   source: source(home, "trial", "release"),
                   entry: "192.0.2.0/24"
                 )
             ]
    end

    test "reads the state passphrase once: a keychain that differs is warned of once", %{
      opts: opts
    } do
      mock_kept_passphrase("trial")
      stub_env(%{"EHOS_STATE_PASSPHRASE" => @passphrase, "USER" => "ana"})

      {0, _allowed, stderr} =
        ehosctl(~w(server allow --address 203.0.113.9/32), Keyword.delete(opts, :passphrase))

      assert length(String.split(stderr, "EHOS_STATE_PASSPHRASE differs")) == 2
      assert [entries: _listed, allow: allow] = platform_calls()
      assert allow[:passphrase] == @passphrase
    end

    test "--list reads the folder alone: it takes no release", %{opts: opts, home: home} do
      File.rm_rf!(Path.join([home, "trial", "release"]))

      assert {0, _listed, ""} = ehosctl(~w(server allow --list), opts)
      assert [entries: listed] = platform_calls()
      refute Map.has_key?(listed, :source)
    end

    test "--list shows each entry with its blocks and when it changed", %{opts: opts} do
      answer_platform(
        :entries,
        {:ok,
         %{
           entries: [
             %{name: "ana", blocks: ["198.51.100.4/32"], changed_at: ~U[2026-12-04 10:00:00Z]},
             %{name: nil, blocks: ["192.0.2.0/24"], changed_at: nil}
           ],
           copy?: false
         }}
      )

      assert ehosctl(~w(server allow --list), opts) ==
               {0,
                """
                ✓ SSH to ehos-trial is admitted from 2 entries.
                  ana       198.51.100.4/32, changed 4 December 2026, 10:00 UTC
                  No name   192.0.2.0/24
                """, ""}
    end

    test "--list in a copy says that the entries are as they were when it was made", %{
      opts: opts
    } do
      answer_platform(
        :entries,
        {:ok,
         %{entries: [%{name: "ana", blocks: ["198.51.100.4/32"], changed_at: nil}], copy?: true}}
      )

      assert ehosctl(~w(server allow --list), opts) ==
               {0,
                """
                ✓ SSH to ehos-trial is admitted from 1 entry.
                  ana   198.51.100.4/32

                ! This computer does not own the state of the installation.
                  The entries are as they were when the state was copied or handed over. Only the owner of the state changes them.
                """, ""}
    end

    test "--list in a copy with no entry says nothing of up, which a copy cannot run", %{
      opts: opts
    } do
      answer_platform(:entries, {:ok, %{entries: [], copy?: true}})

      assert ehosctl(~w(server allow --list), opts) ==
               {0,
                """
                ✓ ehosctl keeps no SSH entry for ehos-trial.

                ! This computer does not own the state of the installation.
                  The entries are as they were when the state was copied or handed over. Only the owner of the state changes them.
                """, ""}
    end

    test "--list after adopt says that the next up writes the first entry", %{opts: opts} do
      assert ehosctl(~w(server allow --list), opts) ==
               {0,
                """
                ✓ ehosctl keeps no SSH entry for ehos-trial.

                ! The next up writes the first entry.
                  It admits the public addresses of this computer, under your name.

                Next:
                  ehosctl server up --installation trial
                """, ""}
    end

    test "refuses --list or --remove with an entry's name or address, before anything runs", %{
      opts: opts
    } do
      assert ehosctl(~w(server allow --list --name ana), opts) ==
               {2, "",
                "ehosctl: --list changes nothing, so it takes no --name, --address or --remove.\n"}

      assert ehosctl(~w(server allow --remove ana --address 192.0.2.1), opts) ==
               {2, "",
                "ehosctl: --remove takes the entry alone. Give --name and --address without it " <>
                  "to change an entry.\n"}

      assert platform_calls() == []
    end

    test "a change refuses at once while up holds the lock; --list reads meanwhile", %{
      opts: opts,
      home: home
    } do
      mock_no_question()

      held =
        Ehosctl.Server.with_lock(home, "trial", fn ->
          {ehosctl(~w(server allow --address 192.0.2.1), opts),
           ehosctl(~w(server allow --remove ana), opts), ehosctl(~w(server allow --list), opts)}
        end)

      assert {{1, "", refused}, {1, "", refused}, {0, _listed, ""}} = held
      assert refused == "ehosctl: #{busy(home, "trial")}\n"
      assert [entries: _opts] = platform_calls()
    end

    test "holds the lock while it changes the entries: export --hand-over refuses meanwhile", %{
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      for {fun, argv} <- [
            allow: ~w(server allow --address 192.0.2.1),
            remove_entry: ~w(server allow --remove ana)
          ] do
        answer_platform(fun, fn _opts ->
          send(self(), {:export, hand_over("trial", Path.join(dir, "trial.age"), opts)})
          {:ok, %EhosPlatform.Report{outcome: "#{fun} done."}}
        end)

        assert ehosctl(argv, opts) == {0, "✓ #{fun} done.\n" <> kit_reminder("trial"), ""}
        assert_received {:export, export}
        assert export == {:error, :failed, busy(home, "trial")}
      end

      refute File.exists?(Path.join(home, "trial.lock"))
    end

    test "from a copy, refuses and prints the command its owner runs", %{
      opts: opts,
      home: home
    } do
      File.write!(
        Path.join([home, "trial", "installation.json"]),
        ~s({"provider":"oci","owner":false})
      )

      File.write!(
        Path.join([home, "trial", "server.tfvars.json"]),
        ~s({"ssh_from":["198.51.100.4/32"]})
      )

      # ehos-tools#1391: GitHub is down and no release is kept, so a download would fail.
      File.rm_rf!(Path.join([home, "trial", "release"]))
      opts = Keyword.put(opts, :server, EhosPlatform.Server)

      assert ehosctl(~w(server allow --name ana --address 203.0.113.9), opts) ==
               {1, "",
                "ehosctl: This computer holds a copy of the installation trial, and another " <>
                  "installation administrator owns its state. Ask them to run " <>
                  "`ehosctl server allow --name ana --address 203.0.113.9/32 --installation " <>
                  "trial`: their next up would undo a change from a copy\n"}
    end
  end

  describe "server up --ssh-from" do
    setup %{github: github, opts: opts, tmp_dir: dir} do
      serve_releases(github, [release("0.5.0", modules(dir))])
      %{opts: opts}
    end

    test "still admits the blocks, and says that the next release removes it", %{
      opts: opts,
      home: home
    } do
      assert ehosctl(~w(server up --provider oci --ssh-from 192.0.2.1), opts) ==
               {0,
                "✓ up done.\n\n" <>
                  ssh_from_notice("trial", ["192.0.2.1"]) <> kit_reminder("trial"), ""}

      assert [up: %{ssh_from: ["192.0.2.1"]}] = platform_calls()
      assert File.exists?(Path.join([home, "trial", "release"]))
    end

    test "says nothing without --ssh-from, nor when up fails", %{opts: opts} do
      assert ehosctl(~w(server up --provider oci), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("trial"), ""}

      answer_platform(:up, {:error, "The plan failed."})

      assert ehosctl(~w(server up --provider oci --ssh-from 192.0.2.1), opts) ==
               {1, "", "ehosctl: The plan failed.\n"}
    end
  end

  # What `up --ssh-from` says after it succeeds, with the blocks given (T-48).
  defp ssh_from_notice(name, blocks),
    do: """
    ! The next release of ehosctl removes --ssh-from from up.
      Give the blocks of each entry to allow in its place. NAME is the name of the installation administrator or range:
        ehosctl server allow --installation #{name} --name NAME#{Enum.map_join(blocks, &" --address #{&1}")}
    """

  # What a command that changed the server says last: a kit from before holds an earlier state.
  defp kit_reminder(name),
    do: """

    ! A recovery kit of the installation #{name} from before this command can be old.
      A kit holds a copy of the state of the server, which this command can change. Keep the old kit while you keep a snapshot of OpenBao or a copy of the governance database from before the new kit. The command that writes a kit needs an open tunnel, and EHOS 0.48.0 or later on the server. If an earlier EHOS runs, first back up OpenBao's key by hand, as the installation guide of EHOS says in "Backing up and restoring OpenBao", and then upgrade EHOS. If EHOS runs on the server, write a new kit on the computer that owns the state of the server, and give it to the company that owns the installation:
        ehosctl server recovery-kit --installation #{name}
    """

  # The same from a copy, whose state can be old: only the owner writes a kit.
  defp copy_reminder(name),
    do: """

    ! A recovery kit of the installation #{name} from before this command can be old.
      A kit holds a copy of the state of the server, which this command can change. This computer does not own the state of the server: ask the person who owns it to write a new kit.
    """

  # T-47: the commands that change the state hold the installation's lock from their start to
  # their end, and `export --hand-over` takes it too, so it never hands over a state that one of
  # them changes after it.
  describe "the installation's lock" do
    test "is held by up, down and adopt while they run: export --hand-over refuses meanwhile", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.5.0", modules(dir, "gcp"))])
      made(home, "acme")
      write_state(home, "acme")

      for {command, name, argv} <- [
            {:up, "trial",
             ~w(server up --installation trial --provider gcp --gcp-project trial-project)},
            {:down, "acme", ~w(server down --installation acme --yes)},
            {:adopt, "office",
             ~w(server adopt --installation office --provider gcp --gcp-project office-project --ssh-key /keys/owner --ssh-from 192.0.2.1)}
          ] do
        # The export runs while the platform changes the state, once the folder is there.
        answer_platform(command, fn _opts ->
          made(home, name)
          send(self(), {:export, hand_over(name, Path.join(dir, "#{name}.age"), opts)})
          {:ok, %EhosPlatform.Report{outcome: "#{command} done."}}
        end)

        reminder = if command == :up, do: kit_reminder(name), else: ""
        assert ehosctl(argv, opts) == {0, "✓ #{command} done.\n" <> reminder, ""}
        assert_received {:export, export}
        assert export == {:error, :failed, busy(home, name)}
        refute File.exists?(Path.join(dir, "#{name}.age"))
        refute File.exists?(Path.join(home, "#{name}.lock"))
      end
    end

    test "refuses up, down and adopt at once while another command holds it, before they ask " <>
           "or download anything",
         %{opts: opts, home: home} do
      made(home, "acme")
      mock_no_question()
      stub_virtual_clock()

      for {name, argv} <- [
            {"trial",
             ~w(server up --installation trial --provider gcp --gcp-project trial-project)},
            {"acme", ~w(server down --installation acme)},
            {"office",
             ~w(server adopt --installation office --provider gcp --gcp-project office-project)}
          ] do
        held = Ehosctl.Server.with_lock(home, name, fn -> ehosctl(argv, opts) end)

        assert held == {1, "", "ehosctl: #{busy(home, name)}\n"}
        refute File.exists?(Path.join(home, "#{name}.lock"))
      end

      assert platform_calls() == []
      assert Ehosctl.Clock.current().monotonic() == 0
    end

    test "is held by tunnel while it runs: export --hand-over refuses meanwhile", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.5.0", modules(dir))])
      made(home, "acme")

      # The hand-over runs between the tunnel's read of `installation.json` and its write.
      answer_platform(:tunnel, fn _opts ->
        send(self(), {:export, hand_over("acme", Path.join(dir, "acme.age"), opts)})
        {:ok, %EhosPlatform.Report{outcome: "tunnel done."}}
      end)

      assert ehosctl(~w(server tunnel --installation acme), opts) == {0, "✓ tunnel done.\n", ""}
      assert_received {:export, export}
      assert export == {:error, :failed, busy(home, "acme")}
      refute File.exists?(Path.join(dir, "acme.age"))
      refute File.exists?(Path.join(home, "acme.lock"))
    end

    test "refuses tunnel at once while another command holds it, and leaves the mark of a " <>
           "hand-over",
         %{opts: opts, home: home} do
      made(home, "acme")
      place = Path.join([home, "acme", "installation.json"])
      File.write!(place, ~s({"provider": "oci", "handed_over": {"to": ["SHA256:anna"]}}))
      stub_virtual_clock()

      held =
        Ehosctl.Server.with_lock(home, "acme", fn ->
          ehosctl(~w(server tunnel --installation acme), opts)
        end)

      assert held == {1, "", "ehosctl: #{busy(home, "acme")}\n"}
      assert File.read!(place) == ~s({"provider": "oci", "handed_over": {"to": ["SHA256:anna"]}})
      assert platform_calls() == []
      assert Ehosctl.Clock.current().monotonic() == 0
    end

    test "is not taken by tunnel --close, which writes nothing it reads", %{
      opts: opts,
      home: home
    } do
      made(home, "acme")

      held =
        Ehosctl.Server.with_lock(home, "acme", fn ->
          ehosctl(~w(server tunnel --installation acme --close), opts)
        end)

      assert held == {0, "✓ close_tunnel done.\n", ""}
      assert platform_calls() == [close_tunnel: platform_opts(home, "acme", [])]
    end

    # The lock takes its name by a hard link to a file written first, which is gone once the lock
    # has its name. No test can stop a command between two writes to see that it is never empty.
    test "holds the holder's id while it runs, and leaves no other file", %{
      home: home
    } do
      File.mkdir_p!(home)

      held =
        Ehosctl.Server.with_lock(home, "acme", fn ->
          {File.ls!(home), File.read!(Path.join(home, "acme.lock"))}
        end)

      assert {["acme.lock"], contents} = held
      assert contents =~ ~r/\A#{System.pid()} \S+\z/
      assert File.ls!(home) == []
    end

    test "is taken from a command that stopped, once its process no longer runs", %{
      github: github,
      opts: opts,
      home: home,
      tmp_dir: dir
    } do
      serve_releases(github, [release("0.5.0", modules(dir))])
      File.mkdir_p!(home)
      File.write!(Path.join(home, "trial.lock"), dead_pid() <> " tag")

      assert ehosctl(~w(server up --provider oci), opts) ==
               {0, "✓ up done.\n" <> kit_reminder("trial"), ""}

      refute File.exists?(Path.join(home, "trial.lock"))
    end
  end

  # `server export --installation NAME --to KEY --hand-over --output OUTPUT`, as the CLI parses
  # it: run in the platform's place, it cannot print beside the command that runs it. With
  # `--passphrase` it would need a terminal.
  defp hand_over(name, output, opts) do
    {public, _private} = :crypto.generate_key(:eddsa, :ed25519)
    blob = Base.encode64(<<11::32, "ssh-ed25519", 32::32, public::binary>>)

    parsed = %Optimus.ParseResult{
      options: %{installation: name, to: ["ssh-ed25519 #{blob}"], output: output},
      flags: %{passphrase: false, hand_over: true, force: false, json: false}
    }

    Ehosctl.ServerExport.call([], parsed, opts)
  end

  defp busy(home, name),
    do:
      "Another ehosctl command runs for the installation #{name}: server up, down, adopt, " <>
        "allow, admin remove, tunnel, import, recovery-kit, restore-keys or export --hand-over. When it has finished, run " <>
        "this command again. If no other ehosctl runs, remove #{home}/#{name}.lock and #{home}/#{name}.lock.break."

  # The id of a process that has exited.
  defp dead_pid do
    {pid, 0} = System.cmd("sh", ["-c", "echo $$"])
    String.trim(pid)
  end

  describe "server" do
    test "says in its help that it is on the platform plane", %{opts: opts} do
      assert ehosctl(~w(server --help), opts) == {0, server_help(), ""}
    end
  end

  # What the platform was asked since the last call, oldest first, each `{function, options}`
  # with the options as a map. Its progress, a function, is left out: no test can name it.
  defp platform_calls do
    receive do
      {:platform, fun, opts} ->
        [{fun, opts |> Map.new() |> Map.delete(:progress)} | platform_calls()]
    after
      0 -> []
    end
  end

  # `Ehosctl.ServerAdministrators` answering `answer`, each call recorded with its options.
  defp mock_administrators(answer) do
    test = self()

    said = fn call, opts ->
      send(test, {:administrators, call, opts |> Map.new() |> Map.delete(:progress)})
    end

    Hammox.stub(Ehosctl.ServerAdministratorsMock, :add, fn name, key, opts ->
      said.({:add, name, key}, opts)
      answer
    end)

    Hammox.stub(Ehosctl.ServerAdministratorsMock, :remove, fn name, opts ->
      said.({:remove, name}, opts)
      answer
    end)

    Hammox.stub(Ehosctl.ServerAdministratorsMock, :list, fn opts ->
      said.(:list, opts)
      answer
    end)
  end

  defp administrators_calls do
    receive do
      {:administrators, call, opts} -> [{call, opts} | administrators_calls()]
    after
      0 -> []
    end
  end

  # The SSH entries the platform's `entries/1` gives, and whether the folder is a copy.
  defp entries(entries, copy?),
    do: answer_platform(:entries, {:ok, %{entries: entries, copy?: copy?}})

  # Makes the platform's `fun` answer `answer`, or as it does by default for `nil`.
  defp answer_platform(fun, nil), do: Process.delete({Platform, fun})
  defp answer_platform(fun, answer), do: Process.put({Platform, fun}, answer)

  defp answer_invite(answer), do: Process.put({Invite, :invite}, answer)

  defp answer_kubectl(answer), do: Process.put({Kubectl, :answer}, answer)

  # What the platform is asked to do with the server `name` in `home`: what every command gives,
  # with `fields` over it.
  defp platform_opts(home, name, fields) do
    Map.merge(
      %{
        name: name,
        home: home,
        ssh_from: [],
        replace: false,
        move_address: false,
        force: false,
        public_certificates: false,
        runner: Ehosctl.PlatformRunner,
        command: "ehosctl server",
        release_option: "--version",
        name_option: "--installation",
        name_in_commands: true,
        passphrase: @passphrase
      },
      Map.new(fields)
    )
  end

  # What `up` is given: `platform_opts/3`, and the user name of a test's empty environment.
  defp up_opts(home, name, fields),
    do: platform_opts(home, name, Keyword.put_new(fields, :default_administrator, ""))

  # The release's chart, and its modules as unpacked under `release` (`release` or
  # `release.next`) of the server `name`.
  defp source(home, name, release),
    do: %EhosPlatform.Source{
      chart: {:oci, @chart},
      modules: Path.join([home, name, release, "modules"])
    }

  # What `EhosPlatform.Install` is asked, to invite ada@example.com through the server `name`.
  defp invitation(home, name) do
    [
      email: "ada@example.com",
      name: name,
      home: home,
      runner: Ehosctl.PlatformRunner,
      server_command: "ehosctl server",
      name_option: "--installation",
      name_in_commands: true
    ]
  end

  # The warning on stderr, before the link: T-30's for the link, with what to do here.
  defp link_is_a_password(email \\ "ada@example.com", name) do
    "! The link is a password: it signs in as that person one time, within 15 minutes.\n" <>
      "  Give it only to that person. Send it in a direct message to an account that you know " <>
      "is theirs. Do not put it in a channel, a ticket or a thread that others read. A new link " <>
      "does not end it. If another person possibly saw it, run `ehosctl people disable " <>
      "#{email} --installation #{name}`. This ends each link of the person. Then enable the " <>
      "person and run this command again. Nobody can disable the only administrator of the " <>
      "platform: that person must open the link at once, which uses it.\n"
  end

  defp server_help do
    """
    ehosctl #{Ehosctl.version()}
    Make, reach, read and remove the server of an installation in Oracle Cloud, AWS, GCP or OVHcloud. Add and remove its installation administrators. Invite a person through the server, and print what to hand over to another installation administrator.

    USAGE:
        ehosctl server

    SUBCOMMANDS:

        up                  Make the server, or change it to match the modules, and
                            wait until k3s runs.
        tunnel              Open an SSH tunnel to the Kubernetes API of the server,
                            and write its kubeconfig. If you are an installation
                            administrator, the kubeconfig holds a key of your own
                            and a certificate for 12 hours.
        status              Show the address, CPUs, memory and load of the server,
                            its first boot, its node and its last recovery kit. It
                            works when EHOS is stopped.
        down                Remove the server and all that was made with it, after
                            you type the name of the installation. You cannot get
                            back what it removes.
        adopt               Write a new state for a server that exists, from the
                            resources of its module in the cloud account, on GCP and
                            Oracle Cloud. It changes nothing in the account. For
                            the company that owns the installation, when its copy of
                            the state is old or lost.
        invite              Print a link that signs a person in one time, within 15
                            minutes. It invites a new person. If the platform has no
                            administrator, the person becomes it. The link is a
                            password. The command goes through the tunnel that
                            `ehosctl server tunnel` opens.
        admin               Add, remove and list the installation administrators of
                            the server. Each one logs in with an SSH key of their
                            own and has a ClusterRoleBinding of their own. ehosctl
                            changes the server over SSH. It needs the state
                            passphrase. Only remove needs a sign-in to the cloud
                            account, for the SSH entry of the person.
        allow               Admit SSH to the server from the addresses of one
                            installation administrator, or of another holder of a
                            range, and change nothing else. Each entry has a name.
                            ehosctl changes the firewall rule of SSH alone. It needs
                            the state passphrase and a sign-in to the cloud
                            account, as up does. Only the owner of the state changes
                            the entries.
        backup              Write an encrypted copy of EHOS's own database to
                            ~/.ehos/<NAME>/backups, and check that it arrived whole.
                            The state passphrase opens it, or the SSH keys of --to.
                            The copy does not hold the databases of the
                            applications. It needs the tunnel (ehosctl server
                            tunnel).
        handover            Print what another installation administrator needs to
                            take over the installation, and the commands that each
                            of you runs. ehosctl contacts nothing, changes nothing
                            and shows no secret.
        export              Write one file that holds a copy of the installation and
                            its state passphrase, for another installation
                            administrator. The file is encrypted to their SSH key,
                            or with a passphrase. They open it with ehosctl server
                            import. ehosctl contacts no server.
        import              Open a file that ehosctl server export or ehosctl server
                            recovery-kit wrote, with your SSH key or its
                            passphrase, and put the copy of the installation in
                            ~/.ehos. Of a recovery kit, it writes no key. ehosctl
                            contacts nothing.
        recovery-kit        Write one encrypted file for the company that owns the
                            installation. It holds a copy of the installation, its
                            state passphrase, OpenBao's key and the key of second
                            factors. age asks for a passphrase of the file at the
                            terminal. The command reads the keys through the tunnel
                            that ehosctl server tunnel opens.
        restore-keys        Put OpenBao's key and the key of second factors of a
                            recovery kit back into the cluster. age asks for the
                            passphrase of the kit at the terminal. ehosctl asks
                            before it writes each key, and keeps each key that it
                            replaces in the cluster. It restores no data. It works
                            through the tunnel that ehosctl server tunnel opens.

    Plane: platform. This command acts with an account that EHOS does not issue: an account of a cloud provider, an SSH key or a kubeconfig.

    """
  end

  defp serve_releases(github, releases),
    do: FakeGitHub.releases(github, "EmpoweredHouse/eh-os", releases)

  # An archive of the modules, as eh-os's release attaches it, and its SHA-256.
  defp modules(dir, provider \\ "oci") do
    path = Path.join(dir, "modules-#{System.unique_integer([:positive])}.tar.gz")

    :ok =
      :erl_tar.create(
        String.to_charlist(path),
        [{~c"deploy/tofu/#{provider}/main.tf", "# #{provider}\n"}],
        [:compressed]
      )

    bytes = File.read!(path)
    {bytes, :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)}
  end

  defp release(version, {archive, sha256}) do
    {"v#{version}",
     %{
       "assets" => %{
         "release.json" => %{
           "schema" => "ehos.release/v1",
           "component" => "ehos",
           "version" => version,
           "chart" => @chart,
           "modules" => %{"asset" => "ehos-modules.tar.gz", "sha256" => sha256}
         },
         "ehos-modules.tar.gz" => archive
       }
     }}
  end

  defp kept(home, name \\ "trial"),
    do: Ehosctl.ServerRelease.kept_version(Path.join([home, name, "release"]))

  defp current!(opts, name) do
    :ok =
      Config.write(
        %Config{current: name, installations: %{name => %{"url" => "https://ehos.example.org"}}},
        opts[:config_dir]
      )
  end

  # In place of the question: says what was asked, and gives `answer`.
  # The person types `answer`, or nothing, as a script's stdin gives, with `nil`.
  defp mock_answer(answer) do
    test = self()

    stub(Ehosctl.TerminalMock, :gets, fn question ->
      send(test, {:asked, question})
      answer
    end)
  end

  defp mock_no_question, do: expect(Ehosctl.TerminalMock, :gets, 0, fn _question -> nil end)

  defp mock_kept_passphrase(name) do
    Hammox.stub(Ehosctl.StatePassphraseMock, :get, fn ^name -> {:ok, "kept passphrase!!"} end)
    Hammox.stub(Ehosctl.StatePassphraseMock, :where, fn -> "the Secret Service" end)

    Hammox.stub(Ehosctl.StatePassphraseMock, :commands, fn ^name ->
      %{
        read: "secret-tool lookup service ehosctl-state-passphrase account #{name}",
        remove: "secret-tool clear service ehosctl-state-passphrase account #{name}"
      }
    end)
  end

  # The state that `down` needs, in the folder `made/2` wrote.
  defp write_state(home, name),
    do: File.write!(Path.join([home, name, "terraform.tfstate"]), "{}")

  defp made(home, name) do
    File.mkdir_p!(Path.join(home, name))
    File.write!(Path.join([home, name, "server.tfvars.json"]), "{}")
    File.write!(Path.join([home, name, "installation.json"]), ~s({"provider": "oci"}))
  end
end
