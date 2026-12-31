defmodule Ehosctl.LicenseTest do
  # `ehosctl license show` and `install` (eh-os D-212, EmpoweredHouse/eh-os#2589): the licenses of
  # an installation, from `/api/v1/license`.
  use Ehosctl.SignInCase

  @moduletag :tmp_dir

  # EHOS's own sentences, as its API answers them (eh-os `docs/installation-api.md`).
  @forbidden "Reading and installing a license needs ehos.license.manage. Ask an administrator " <>
               "of EHOS for the role ehos.administrator."
  @sub "The license is for another installation. Ask EmpoweredHouse for a license for the " <>
         "identifier of this installation."

  # A license as eh-os's `docs/installation-api.md` gives it.
  @ee %{
    "jti" => "license-2",
    "edition" => "ee",
    "org" => "Kestrow",
    "features" => ["sso"],
    "report" => 7,
    "issued_at" => "2026-12-16T10:00:00Z",
    "not_before" => "2026-12-16T10:00:00Z",
    "expires_at" => "2027-12-16T10:00:00Z",
    "in_force" => true
  }

  @ce %{
    @ee
    | "jti" => "license-1",
      "edition" => "ce",
      "features" => [],
      "expires_at" => nil,
      "in_force" => false
  }

  setup %{provider: provider, opts: opts} do
    login!(provider, opts)
    :ok
  end

  describe "license show" do
    test "shows the identifier, the state, the license in force and each license held",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/license", 200, %{
        "identifier" => "installation-id",
        "state" => "ee",
        "in_force" => Map.put(@ee, "later", 1),
        "licenses" => [@ee, @ce],
        "known_features" => ["sso"]
      })

      assert ehosctl(~w(license show), opts) ==
               {0,
                """
                Installation identifier   installation-id
                State                     Enterprise
                Organization              Kestrow
                Features                  sso
                Valid until               16 December 2027, 10:00 UTC
                Report                    every 7 days

                EDITION     FEATURES                FROM                         UNTIL                        IN FORCE
                Enterprise  sso                     16 December 2026, 10:00 UTC  16 December 2027, 10:00 UTC  yes
                Community   no Enterprise features  16 December 2026, 10:00 UTC  no end                       no
                """, ""}
    end

    test "lists each Enterprise feature the installation knows, and whether it is on",
         %{provider: provider, opts: opts} do
      features = [
        %{
          "name" => "sso",
          "label" => "Sign-in through the company's identity provider",
          "on" => true
        },
        %{"name" => "audit_export", "label" => "Export of the audit record", "on" => false}
      ]

      reading = %{
        "identifier" => "installation-id",
        "state" => "ee",
        "in_force" => @ee,
        "licenses" => [@ee],
        "known_features" => ["sso", "audit_export"],
        "features" => features
      }

      api(provider, "GET", "/api/v1/license", 200, reading)

      assert ehosctl(~w(license show), opts) ==
               {0,
                """
                Installation identifier   installation-id
                State                     Enterprise
                Organization              Kestrow
                Features                  sso
                Valid until               16 December 2027, 10:00 UTC
                Report                    every 7 days
                Enterprise features       Sign-in through the company's identity provider: on, Export of the audit record: off

                EDITION     FEATURES  FROM                         UNTIL                        IN FORCE
                Enterprise  sso       16 December 2026, 10:00 UTC  16 December 2027, 10:00 UTC  yes
                """, ""}

      api(provider, "GET", "/api/v1/license", 200, reading)
      assert {0, json, ""} = ehosctl(~w(license show --json), opts)
      assert Jason.decode!(json) == reading
    end

    test "says when Enterprise ends, EHOS's warning before it, and each lapse",
         %{provider: provider, opts: opts} do
      warning = %{
        "state" => "ending",
        "ends_at" => "2027-12-16T10:00:00Z",
        "date" => "2027-12-16",
        "days_left" => 7,
        "closable" => false,
        "features" => [%{"name" => "sso", "label" => "Single sign-on"}],
        "message" =>
          "The Enterprise license of this installation ends on 16 December 2027. Then single " <>
            "sign-on adds nothing new. Install a new Enterprise license on the License page, " <>
            "or with `ehosctl license install <file>`."
      }

      lapse = %{
        "date" => "2026-12-01",
        "features" => [%{"name" => "audit_export", "label" => "Export of the audit record"}],
        "message" =>
          "The Enterprise license ended on 1 December 2026, so export of the audit record adds " <>
            "nothing new. What it set up still holds."
      }

      reading = %{
        "identifier" => "installation-id",
        "state" => "ee",
        "in_force" => @ee,
        "licenses" => [@ee],
        "known_features" => ["sso"],
        "enterprise" => %{
          "ends_at" => "2027-12-16T10:00:00Z",
          "days_left" => 7,
          "renewal_from" => "2027-10-17T10:00:00Z",
          "renewal_open" => true,
          "ended" => false,
          "notice" => "ending"
        },
        "warning" => warning,
        "lapses" => [lapse]
      }

      api(provider, "GET", "/api/v1/license", 200, reading)

      assert ehosctl(~w(license show), opts) ==
               {0,
                """
                Installation identifier   installation-id
                State                     Enterprise
                Organization              Kestrow
                Features                  sso
                Valid until               16 December 2027, 10:00 UTC
                Report                    every 7 days
                Enterprise ends           16 December 2027, 10:00 UTC, in 7 days

                #{warning["message"]}
                #{lapse["message"]}

                EDITION     FEATURES  FROM                         UNTIL                        IN FORCE
                Enterprise  sso       16 December 2026, 10:00 UTC  16 December 2027, 10:00 UTC  yes
                """, ""}

      api(provider, "GET", "/api/v1/license", 200, reading)
      assert {0, json, ""} = ehosctl(~w(license show --json), opts)

      assert Jason.decode!(json) == %{
               reading
               | "enterprise" => %{
                   "ends_at" => "2027-12-16T10:00:00Z",
                   "days_left" => 7,
                   "ended" => false
                 },
                 "warning" => Map.take(warning, ~w(state date days_left message)),
                 "lapses" => [Map.take(lapse, ~w(date message))]
             }
    end

    test "says a lapse once when the warning is about it, and that Enterprise ended",
         %{provider: provider, opts: opts} do
      message =
        "The Enterprise license ended on 1 December 2026, so single sign-on adds nothing new. " <>
          "What it set up still holds."

      api(
        provider,
        "GET",
        "/api/v1/license",
        200,
        community(%{
          "state" => "ee_lapsed",
          "enterprise" => %{
            "ends_at" => "2026-12-01T10:00:00Z",
            "days_left" => 0,
            "ended" => true
          },
          "warning" => %{
            "state" => "lapsed",
            "date" => "2026-12-01",
            "days_left" => 0,
            "message" => message <> " Ask an administrator of EHOS for a new Enterprise license."
          },
          "lapses" => [%{"date" => "2026-12-01", "message" => message}]
        })
      )

      assert {0, shown, ""} = ehosctl(~w(license show), opts)

      assert shown =~
               "State                     Community: the Enterprise license has ended, and its features add nothing new\n"

      assert shown =~ "Enterprise ended          1 December 2026, 10:00 UTC\n"

      assert shown =~
               "\n\n#{message} Ask an administrator of EHOS for a new Enterprise license.\n\nEDITION"
    end

    test "leaves out an end, a warning or lapses it cannot read, and shows the rest",
         %{provider: provider, opts: opts} do
      for broken <- [
            %{"enterprise" => %{"ends_at" => "soon", "days_left" => 7, "ended" => false}},
            %{"warning" => %{"state" => "ending", "date" => "2027-12-16", "days_left" => 7}},
            %{
              "warning" => %{"state" => "over", "date" => "x", "days_left" => 7, "message" => ""}
            },
            %{"lapses" => [%{"date" => "2026-12-01"}]},
            %{"lapses" => "none"}
          ] do
        api(provider, "GET", "/api/v1/license", 200, community(broken))
        assert ehosctl(~w(license show), opts) == {0, community_shown([]), ""}
      end
    end

    test "says that this version of EHOS knows no Enterprise feature",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/license", 200, community(%{"features" => []}))

      assert ehosctl(~w(license show), opts) ==
               {0, community_shown(["none in this version of EHOS"]), ""}
    end

    test "reads a list of features it cannot read as none, and the rest of the reading",
         %{provider: provider, opts: opts} do
      for features <- [
            "sso",
            [1],
            [%{"name" => "sso"}],
            [%{"name" => "sso", "label" => "Single sign-on", "on" => "yes"}]
          ] do
        api(provider, "GET", "/api/v1/license", 200, community(%{"features" => features}))
        assert ehosctl(~w(license show), opts) == {0, community_shown([]), ""}
      end
    end

    test "says EHOS's refusal of an action that needs an Enterprise feature that is off, and its state with --json",
         %{provider: provider, opts: opts} do
      message =
        "The Enterprise license ended on 20 January 2030, so the example feature sso adds " <>
          "nothing new. What it set up still holds. Ask an administrator of EHOS for a new " <>
          "Enterprise license."

      body = %{
        "error" => "enterprise_required",
        "feature" => "sso",
        "state" => "lapsed",
        "message" => message
      }

      api(provider, "GET", "/api/v1/license", 409, body)
      assert ehosctl(~w(license show), opts) == {1, "", "ehosctl: #{message}\n"}

      api(provider, "GET", "/api/v1/license", 409, body)
      assert {1, "", json} = ehosctl(~w(license show --json), opts)

      assert Jason.decode!(json) == %{
               "error" => %{
                 "code" => "enterprise_required",
                 "feature" => "sso",
                 "state" => "lapsed",
                 "kind" => "failed",
                 "message" => message
               }
             }
    end

    test "says that an installation with no license is unregistered",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/license", 200, %{
        "identifier" => "installation-id",
        "state" => "unregistered",
        "in_force" => nil,
        "licenses" => [],
        "known_features" => []
      })

      assert ehosctl(~w(license show --json), opts) ==
               {0,
                Jason.encode!(%{
                  "identifier" => "installation-id",
                  "state" => "unregistered",
                  "in_force" => nil,
                  "licenses" => [],
                  "known_features" => []
                }) <> "\n", ""}

      assert {0, stdout, ""} = ehosctl(~w(license show), opts)
      assert stdout =~ "State                     unregistered: no license is installed\n"

      assert stdout =~
               "No licenses. A license shows here when an administrator installs one with " <>
                 "`ehosctl license install`."
    end

    test "says EHOS's refusal, and refuses an answer it cannot read",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/license", 403, %{
        "error" => "forbidden",
        "message" => @forbidden
      })

      assert ehosctl(~w(license show), opts) == {3, "", "ehosctl: #{@forbidden}\n"}

      api(provider, "GET", "/api/v1/license", 200, %{"identifier" => "x", "state" => "gold"})

      assert ehosctl(~w(license show), opts) ==
               {1, "",
                "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"}
    end
  end

  describe "license install" do
    test "sends the license of a file, trimmed, and says it is in force",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      file = Path.join(tmp_dir, "kestrow.license")
      File.write!(file, "eyJ.token.sig\n")
      api(provider, "POST", "/api/v1/license", 201, @ee)

      assert ehosctl(["license", "install", file], opts) ==
               {0, "✓ Installed the Enterprise license for Kestrow.\n  It is in force.\n", ""}

      assert json_requests(provider, "POST /api/v1/license") == [
               json_request("/api/v1/license", %{"license" => "eyJ.token.sig"})
             ]
    end

    test "says when the license it installed is not in force now",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      file = Path.join(tmp_dir, "ahead.license")
      File.write!(file, "eyJ.token.sig")
      api(provider, "POST", "/api/v1/license", 201, %{@ee | "in_force" => false})

      assert ehosctl(["license", "install", file], opts) ==
               {0,
                "! Installed the Enterprise license for Kestrow.\n  It is not in force now.\n\n" <>
                  "Next:\n  ehosctl license show --installation localhost\n", ""}
    end

    test "reads the license from stdin with -", %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license", 201, %{@ce | "in_force" => true})
      mock_stdin("eyJ.token.sig\r\n")

      assert ehosctl(~w(license install -), opts) ==
               {0, "✓ Installed the Community license for Kestrow.\n  It is in force.\n", ""}

      assert json_requests(provider, "POST /api/v1/license") == [
               json_request("/api/v1/license", %{"license" => "eyJ.token.sig"})
             ]
    end

    test "refuses an empty license before anything is sent", %{provider: provider, opts: opts} do
      mock_stdin("\n")

      assert ehosctl(~w(license install -), opts) ==
               {2, "", "ehosctl: stdin is empty, so it is not a license file.\n"}

      assert FakeProvider.requests(provider, "POST /api/v1/license") == []
    end

    test "names the installation once in the command that shows whether an install happened",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      file = Path.join(tmp_dir, "kestrow.license")
      File.write!(file, "eyJ.token.sig")
      api(provider, "POST", "/api/v1/license", 502, %{})

      assert {_code, "", stderr} = ehosctl(["license", "install", file], opts)
      assert stderr =~ "ehosctl license show --installation localhost\n"
      refute stderr =~ "--installation localhost --installation"
    end

    test "refuses a license longer than EHOS keeps, its line break aside",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      file = Path.join(tmp_dir, "long.license")
      File.write!(file, String.duplicate("a", 16_000) <> "\r\n")
      api(provider, "POST", "/api/v1/license", 201, %{@ee | "in_force" => true})
      assert {0, _stdout, ""} = ehosctl(["license", "install", file], opts)

      File.write!(file, " " <> String.duplicate("a", 16_001))
      assert {2, "", stderr} = ehosctl(["license", "install", file], opts)
      assert stderr =~ "is larger than 16000 bytes. A license can have 16000 bytes at most."
    end

    test "says EHOS's refusal of a license", %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      file = Path.join(tmp_dir, "other.license")
      File.write!(file, "eyJ.token.sig")
      api(provider, "POST", "/api/v1/license", 422, %{"error" => "sub", "message" => @sub})

      assert {2, "", "ehosctl: " <> @sub <> "\n"} == ehosctl(["license", "install", file], opts)
    end

    test "says how to send a report when EHOS takes the license only from the license server",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      # EHOS's sentence (eh-os `license_live.ex`, `refusal/1`) names the console's button.
      message =
        "EHOS takes this Enterprise license only from the license server, with the answer to a " <>
          "report. Select Check now to send a report."

      file = Path.join(tmp_dir, "online.license")
      File.write!(file, "eyJ.token.sig")

      api(provider, "POST", "/api/v1/license", 422, %{
        "error" => "online_not_from_report",
        "message" => message
      })

      assert ehosctl(["license", "install", file], opts) ==
               {2, "",
                "ehosctl: #{message}\nWhat to do:\n  To send a report from ehosctl, run:\n" <>
                  "  ehosctl license refresh --installation localhost\n"}
    end

    test "refuses a file it cannot read before anything is sent",
         %{provider: provider, opts: opts, tmp_dir: tmp_dir} do
      missing = Path.join(tmp_dir, "missing.license")

      assert {2, "", stderr} = ehosctl(["license", "install", missing], opts)
      assert stderr =~ "ehosctl cannot read it"
      assert FakeProvider.requests(provider, "POST /api/v1/license") == []
    end
  end

  # How the installation reports, as eh-os `docs/installation-api.md` gives it.
  @report %{
    "full" => true,
    "next_at" => "2026-12-23T10:00:00Z",
    "last" => %{
      "body" => "eyJhbGciOiJFZDI1NTE5In0.eyJsaWNlbnNlIjoibGljZW5zZS0xIn0.c2ln",
      "sent_at" => "2026-12-16T10:00:00Z",
      "result" => "ok"
    }
  }

  @registration %{
    "user_code" => "KQTR-WMZB",
    "verification_uri" => "https://get-license.empowered.house/register",
    "verification_uri_complete" => "https://get-license.empowered.house/register?code=KQTR-WMZB",
    "expires_at" => "2026-12-16T10:15:00Z",
    "state" => "pending"
  }

  defp reading(registration, state \\ "ce") do
    %{
      "identifier" => "installation-id",
      "state" => state,
      "in_force" => if(state == "ce", do: %{@ce | "in_force" => true}),
      "licenses" => if(state == "ce", do: [%{@ce | "in_force" => true}], else: []),
      "known_features" => [],
      "server" => "https://get-license.empowered.house",
      "registration" => registration,
      "report" => @report
    }
  end

  @code_lines """
  ✓ Started the registration of the installation.
    Open the address, sign in and enter the code.

    Address   https://get-license.empowered.house/register?code=KQTR-WMZB
    Code      KQTR-WMZB
    Ends      16 December 2026, 10:15 UTC

    Compare the installation identifier on that page with the one that `ehosctl license show --installation localhost` prints.
  """

  @again [
    "What to do:",
    "  To get a new code, run:",
    "  ehosctl license register --installation localhost",
    ""
  ]

  @shown """
  Installation identifier   installation-id
  State                     Community
  Organization              Kestrow
  Features                  no Enterprise features
  Valid until               no end
  Report                    every 7 days

  License server            https://get-license.empowered.house
  Report content            full
  Next report               23 December 2026, 10:00 UTC
  Registration              registered, code KQTR-WMZB
  Last report               16 December 2026, 10:00 UTC, ok

  EDITION    FEATURES                FROM                         UNTIL   IN FORCE
  Community  no Enterprise features  16 December 2026, 10:00 UTC  no end  yes
  """

  describe "license show, from an EHOS that reports" do
    test "shows the license server, the registration and when the last report was sent",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/license", 200, registered())

      assert ehosctl(~w(license show), opts) == {0, @shown, ""}
    end

    test "with --json, prints the last report exactly as EHOS sent it",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/license", 200, registered())

      assert {0, json, ""} = ehosctl(~w(license show --json), opts)
      assert Jason.decode!(json)["report"]["last"]["body"] == @report["last"]["body"]
    end

    test "says when no license server is set, no report is due and none was sent",
         %{provider: provider, opts: opts} do
      reading = %{
        reading(nil)
        | "server" => nil,
          "report" => %{"full" => false, "next_at" => nil, "last" => nil}
      }

      api(provider, "GET", "/api/v1/license", 200, reading)

      assert {0, stdout, ""} = ehosctl(~w(license show), opts)

      assert stdout |> String.split("\n\n") |> Enum.at(1) ==
               """
               License server            not set, so EHOS makes no call to it
               Report content            only its minimum
               Next report               not scheduled
               Last report               never sent
               """
               |> String.trim_trailing()
    end
  end

  describe "license register" do
    setup do
      stub_virtual_clock()
      :ok
    end

    test "prints the code and the address, and waits until the installation is registered",
         %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/register", 201, @registration)
      answer_in_turn(provider, [reading(@registration, "unregistered"), registered()])

      assert ehosctl(~w(license register), opts) ==
               {0, "✓ The installation is registered.\n\n" <> @shown,
                @code_lines <>
                  "\n==> Waiting until someone enters the code on the license server\n"}
    end

    test "with --json, prints the code on stderr and the reading as JSON",
         %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/register", 201, @registration)
      answer_in_turn(provider, [registered()])

      assert {0, stdout, @code_lines} = ehosctl(~w(license register --json), opts)
      assert Jason.decode!(stdout)["registration"]["state"] == "registered"
    end

    test "at a terminal, prints the address, the code and its end in bold",
         %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/register", 201, @registration)
      stub(Ehosctl.TerminalMock, :output_terminal?, fn -> true end)

      assert {0, stdout, ""} = ehosctl(~w(license register --no-wait), opts)

      assert stdout ==
               """
               \e[32m✓\e[0m Started the registration of the installation.
                 Open the address, sign in and enter the code.

                 \e[2mAddress\e[0m   \e[1mhttps://get-license.empowered.house/register?code=KQTR-WMZB\e[0m
                 \e[2mCode   \e[0m   \e[1mKQTR-WMZB\e[0m
                 \e[2mEnds   \e[0m   \e[1m16 December 2026, 10:15 UTC\e[0m

                 Compare the installation identifier on that page with the one that `ehosctl license show --installation localhost` prints.
               """
    end

    test "with --json and stderr at a terminal, prints the address, the code and its end in bold on stderr",
         %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/register", 201, @registration)
      stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)

      assert {0, stdout, stderr} = ehosctl(~w(license register --no-wait --json), opts)
      assert Jason.decode!(stdout) == @registration

      assert stderr ==
               """
               \e[32m✓\e[0m Started the registration of the installation.
                 Open the address, sign in and enter the code.

                 \e[2mAddress\e[0m   \e[1mhttps://get-license.empowered.house/register?code=KQTR-WMZB\e[0m
                 \e[2mCode   \e[0m   \e[1mKQTR-WMZB\e[0m
                 \e[2mEnds   \e[0m   \e[1m16 December 2026, 10:15 UTC\e[0m

                 Compare the installation identifier on that page with the one that `ehosctl license show --installation localhost` prints.
               """
    end

    test "with --no-wait, prints the code and does not wait", %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/register", 201, @registration)

      assert ehosctl(~w(license register --no-wait), opts) == {0, @code_lines, ""}
      assert FakeProvider.requests(provider, "GET /api/v1/license") == []
    end

    test "with --no-wait and --json, prints the code on stderr and the registration as JSON",
         %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/register", 201, @registration)

      assert {0, stdout, @code_lines} = ehosctl(~w(license register --no-wait --json), opts)
      assert Jason.decode!(stdout) == @registration
      assert FakeProvider.requests(provider, "GET /api/v1/license") == []
    end

    test "says when a person refused the registration", %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/register", 201, @registration)
      answer_in_turn(provider, [reading(%{@registration | "state" => "denied"}, "unregistered")])

      assert {1, "", stderr} = ehosctl(~w(license register), opts)

      assert stderr |> String.split("\n") |> Enum.take(-5) ==
               ["ehosctl: A person refused the registration on the license server." | @again]
    end

    test "stops when another registration replaced this one", %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/register", 201, @registration)
      other = %{@registration | "user_code" => "WXYZ-ABCD"}
      answer_in_turn(provider, [reading(other, "unregistered")])

      assert {1, "", stderr} = ehosctl(~w(license register), opts)

      assert stderr |> String.split("\n") |> Enum.take(-5) == [
               "ehosctl: Someone started another registration of this installation, so this " <>
                 "code no longer counts."
               | @again
             ]
    end

    test "stops after 65 minutes on this computer's clock, whatever time the code ends",
         %{provider: provider, opts: opts} do
      far = %{@registration | "expires_at" => "2999-01-01T00:00:00Z"}
      api(provider, "POST", "/api/v1/license/register", 201, far)
      api(provider, "GET", "/api/v1/license", 200, reading(far, "unregistered"))

      assert {1, "", stderr} = ehosctl(~w(license register), opts)

      assert stderr |> String.split("\n") |> Enum.take(-5) ==
               ["ehosctl: Nobody entered the code in time." | @again]

      assert length(FakeProvider.requests(provider, "GET /api/v1/license")) == 781
    end

    test "says EHOS's refusal when the chart names no license server",
         %{provider: provider, opts: opts} do
      message =
        "This installation has no address of the license server, so it makes no call to it. " <>
          "Set governance.license.serverUrl in the chart, or install a license from its file."

      api(provider, "POST", "/api/v1/license/register", 409, %{
        "error" => "off",
        "message" => message
      })

      assert {_code, "", "ehosctl: " <> ^message <> "\n"} = ehosctl(~w(license register), opts)
    end
  end

  describe "license refresh" do
    test "says that EHOS sent the report, and shows the licenses after it",
         %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/refresh", 200, registered())

      assert ehosctl(~w(license refresh), opts) ==
               {0, "✓ EHOS sent the report, and the license server answered.\n\n" <> @shown, ""}
    end

    test "says what EHOS did: the license of the registration came, then the report went",
         %{provider: provider, opts: opts} do
      refreshed = %{"registration" => "registered", "report" => "answered"}

      api(
        provider,
        "POST",
        "/api/v1/license/refresh",
        200,
        Map.put(registered(), "refreshed", refreshed)
      )

      assert ehosctl(~w(license refresh), opts) ==
               {0,
                "✓ EHOS sent the report, and the license server answered.\n" <>
                  "  The installation is registered.\n\n" <> @shown, ""}

      api(
        provider,
        "POST",
        "/api/v1/license/refresh",
        200,
        Map.put(registered(), "refreshed", Map.put(refreshed, "later", true))
      )

      # A field that a later EHOS adds is left out, as in the rest of the reading.
      assert {0, json, ""} = ehosctl(~w(license refresh --json), opts)
      assert JSON.decode!(json)["refreshed"] == refreshed
    end

    test "says that the code still waits, and sends no report while no license is in force",
         %{provider: provider, opts: opts} do
      api(
        provider,
        "POST",
        "/api/v1/license/refresh",
        200,
        Map.put(reading(@registration, "unregistered"), "refreshed", %{
          "registration" => "pending",
          "report" => "none"
        })
      )

      assert {0, stdout, ""} = ehosctl(~w(license refresh), opts)

      assert String.starts_with?(
               stdout,
               "· The license server has not sent the license for the code KQTR-WMZB yet.\n" <>
                 "  Enter the code on the license server. EHOS asks for the license again at " <>
                 "the interval that the license server sets.\n\n"
             )
    end

    test "says that the code ended, and that nothing else came",
         %{provider: provider, opts: opts} do
      api(
        provider,
        "POST",
        "/api/v1/license/refresh",
        200,
        Map.put(reading(%{@registration | "state" => "expired"}, "unregistered"), "refreshed", %{
          "registration" => "expired",
          "report" => "none"
        })
      )

      assert {0, "! The code ended before someone entered it.\n\n" <> _shown, ""} =
               ehosctl(~w(license refresh), opts)

      api(
        provider,
        "POST",
        "/api/v1/license/refresh",
        200,
        Map.put(registered(), "refreshed", %{"registration" => nil, "report" => "none"})
      )

      assert {0, "· The license server sent nothing new.\n\n" <> _shown, ""} =
               ehosctl(~w(license refresh), opts)
    end

    test "refuses an answer whose refreshed is malformed, or disagrees with its registration",
         %{provider: provider, opts: opts} do
      for refreshed <- [
            "x",
            nil,
            %{"registration" => nil},
            %{"registration" => "lost", "report" => "none"},
            %{"registration" => "pending", "report" => "sent"},
            %{"registration" => "registered", "report" => "none"}
          ] do
        api(
          provider,
          "POST",
          "/api/v1/license/refresh",
          200,
          Map.put(reading(@registration, "unregistered"), "refreshed", refreshed)
        )

        assert {code, "", "ehosctl: " <> _unexpected} = ehosctl(~w(license refresh), opts)
        assert code != 0
      end

      # A reading with no report carries no registration that ehosctl checked, so a state that
      # refreshed names has nothing to agree with.
      api(
        provider,
        "POST",
        "/api/v1/license/refresh",
        200,
        reading(%{@registration | "state" => "lost"}, "unregistered")
        |> Map.delete("report")
        |> Map.put("refreshed", %{"registration" => "lost", "report" => "none"})
      )

      assert {code, "", "ehosctl: " <> _unexpected} = ehosctl(~w(license refresh), opts)
      assert code != 0
    end

    test "says EHOS's words when the license server does not answer",
         %{provider: provider, opts: opts} do
      message =
        "The license server did not answer as expected: The license server gave no answer " <>
          "within 10 seconds. The licenses that the installation holds stay in force."

      api(provider, "POST", "/api/v1/license/refresh", 502, %{
        "error" => "license_server",
        "message" => message
      })

      assert {_code, "", "ehosctl: " <> ^message <> "\n"} = ehosctl(~w(license refresh), opts)
    end
  end

  describe "license report" do
    test "turns the full report off and on", %{provider: provider, opts: opts} do
      api(provider, "PUT", "/api/v1/license/report", 200, %{@report | "full" => false})

      assert ehosctl(~w(license report off), opts) ==
               {0,
                "✓ EHOS sends only the minimum of the report from now on.\n" <>
                  "  The minimum names the installation, the license and the version of EHOS. " <>
                  "In an EHOS newer than " <>
                  "0.45.0, the minimum also names the digest and the commit of the image " <>
                  "that runs.\n", ""}

      api(provider, "PUT", "/api/v1/license/report", 200, @report)

      assert ehosctl(~w(license report on), opts) ==
               {0, "✓ EHOS sends the full report from now on.\n", ""}

      assert json_requests(provider, "PUT /api/v1/license/report") == [
               json_request("/api/v1/license/report", %{"report" => "off"}),
               json_request("/api/v1/license/report", %{"report" => "on"})
             ]
    end

    test "refuses a word other than on or off before anything is sent",
         %{provider: provider, opts: opts} do
      assert {2, "", _stderr} = ehosctl(~w(license report maybe), opts)
      assert FakeProvider.requests(provider, "PUT /api/v1/license/report") == []
    end
  end

  # The state of an Enterprise request, as eh-os `docs/installation-api.md` gives it. EHOS still
  # passes on the license server's `decide_by` and `license_by`, which ehosctl does not show.
  @waiting %{
    "id" => "request-1",
    "state" => "waiting",
    "asked_at" => "2026-12-18T11:05:00Z",
    "decide_by" => "2026-12-20T11:05:00Z",
    "license_by" => nil,
    "terms_agreed" => false,
    "license" => nil,
    "reason" => nil
  }

  @waiting_lines """
  Enterprise request        waiting for a decision
  Asked                     18 December 2026, 11:05 UTC
  """

  @agreed_lines """
  Enterprise request        accepted, the terms are agreed
  Asked                     18 December 2026, 11:05 UTC
  """

  @not_agreed_lines """
  Enterprise request        accepted, the terms are not agreed yet
  Asked                     18 December 2026, 11:05 UTC
  """

  describe "license show, with an Enterprise request" do
    test "shows the state of the request, when it was asked, and the license or the reason",
         %{provider: provider, opts: opts} do
      states = [
        {@waiting, @waiting_lines},
        {%{@waiting | "state" => "accepted"}, @not_agreed_lines},
        {Map.merge(@waiting, %{
           "state" => "accepted",
           "license_by" => "2026-12-22T09:00:00Z",
           "terms_agreed" => true
         }), @agreed_lines},
        {Map.merge(@waiting, %{
           "state" => "licensed",
           "license_by" => "2026-12-22T09:00:00Z",
           "terms_agreed" => true,
           "license" => "license-3"
         }),
         """
         Enterprise request        licensed
         Asked                     18 December 2026, 11:05 UTC
         Enterprise license        license-3
         """},
        {Map.merge(@waiting, %{"state" => "closed", "reason" => "No terms were agreed.\e[2J"}),
         """
         Enterprise request        closed with no license
         Asked                     18 December 2026, 11:05 UTC
         Reason                    "No terms were agreed.\\e[2J"
         """}
      ]

      for {request, lines} <- states do
        api(provider, "GET", "/api/v1/license", 200, asked(request))

        assert {0, stdout, ""} = ehosctl(~w(license show), opts)
        assert enterprise_lines(stdout) == lines
      end
    end

    test "with --json, prints whether the terms are agreed, and no deadline",
         %{provider: provider, opts: opts} do
      accepted =
        Map.merge(@waiting, %{
          "state" => "accepted",
          "license_by" => "2026-12-22T09:00:00Z",
          "terms_agreed" => true
        })

      api(provider, "GET", "/api/v1/license", 200, asked(accepted))

      assert {0, json, ""} = ehosctl(~w(license show --json), opts)

      assert Map.fetch!(Jason.decode!(json), "enterprise_request") == %{
               "id" => "request-1",
               "state" => "accepted",
               "asked_at" => "2026-12-18T11:05:00Z",
               "terms_agreed" => true,
               "license" => nil,
               "reason" => nil
             }
    end

    test "reads whether the terms are agreed from license_by, in a state from an older EHOS",
         %{provider: provider, opts: opts} do
      older = Map.delete(@waiting, "terms_agreed")

      for {request, lines, agreed} <- [
            {older, @waiting_lines, false},
            {%{older | "state" => "accepted"}, @not_agreed_lines, false},
            {%{older | "state" => "accepted", "license_by" => "2026-12-22T09:00:00Z"},
             @agreed_lines, true},
            {%{older | "state" => "accepted", "license_by" => ""}, @not_agreed_lines, false},
            {%{@waiting | "state" => "accepted", "terms_agreed" => nil}, @not_agreed_lines,
             false},
            {%{
               @waiting
               | "state" => "accepted",
                 "license_by" => "2026-12-22T09:00:00Z",
                 "terms_agreed" => nil
             }, @agreed_lines, true}
          ] do
        api(provider, "GET", "/api/v1/license", 200, asked(request))

        assert {0, stdout, ""} = ehosctl(~w(license show), opts)
        assert enterprise_lines(stdout) == lines

        assert {0, json, ""} = ehosctl(~w(license show --json), opts)
        assert get_in(Jason.decode!(json), ["enterprise_request", "terms_agreed"]) == agreed
      end
    end

    test "reads a state that carries no deadline",
         %{provider: provider, opts: opts} do
      request =
        @waiting
        |> Map.drop(["decide_by", "license_by"])
        |> Map.merge(%{"state" => "accepted", "terms_agreed" => true})

      api(provider, "GET", "/api/v1/license", 200, asked(request))

      assert {0, stdout, ""} = ehosctl(~w(license show), opts)
      assert enterprise_lines(stdout) == @agreed_lines
    end

    test "says that the installation has no request, and how to ask",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/license", 200, asked(nil))

      assert {0, stdout, ""} = ehosctl(~w(license show), opts)

      assert enterprise_lines(stdout) == "Enterprise request        no request\n"

      assert String.ends_with?(
               stdout,
               "\n\nNext:\n  ehosctl license request-enterprise --installation localhost\n"
             )

      assert {0, json, ""} = ehosctl(~w(license show --json), opts)
      assert Map.fetch!(Jason.decode!(json), "enterprise_request") == nil
    end

    test "ignores a state outside the protocol's bounds, and keeps the rest of the reading",
         %{provider: provider, opts: opts} do
      for request <- [
            %{@waiting | "state" => "lost"},
            %{@waiting | "id" => "a b"},
            %{@waiting | "asked_at" => "yesterday"},
            %{@waiting | "terms_agreed" => "yes"},
            %{@waiting | "state" => "licensed"},
            Map.merge(@waiting, %{"state" => "closed", "reason" => ""}),
            Map.merge(@waiting, %{"state" => "closed", "reason" => String.duplicate("a", 8001)})
          ] do
        api(provider, "GET", "/api/v1/license", 200, asked(request))

        assert {0, json, ""} = ehosctl(~w(license show --json), opts)
        assert Map.fetch!(Jason.decode!(json), "enterprise_request") == nil

        # Read as none, it is no request, which does not say that the installation never asked.
        assert {0, stdout, ""} = ehosctl(~w(license show), opts)
        assert enterprise_lines(stdout) == "Enterprise request        no request\n"
      end
    end

    test "keeps a reason that EHOS made longer than 1000 bytes when it escaped it",
         %{provider: provider, opts: opts} do
      # 990 bytes from the issuer, 3 of them newlines that EHOS serves as <U+000A>.
      reason = String.duplicate("a", 987) <> String.duplicate("<U+000A>", 3)

      api(
        provider,
        "GET",
        "/api/v1/license",
        200,
        asked(Map.merge(@waiting, %{"state" => "closed", "reason" => reason}))
      )

      assert {0, stdout, ""} = ehosctl(~w(license show), opts)

      assert enterprise_lines(stdout) ==
               """
               Enterprise request        closed with no license
               Asked                     18 December 2026, 11:05 UTC
               Reason                    #{reason}
               """
    end

    test "shows no line for the request from an EHOS that does not report one",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/license", 200, registered())

      assert {0, @shown, ""} = ehosctl(~w(license show), opts)
    end
  end

  # The address of the license server's page, as EHOS answers `POST /api/v1/license/enterprise-page`.
  @url "https://get-license.example/enterprise#eyJhbGciOiJFZERTQSJ9.e30.c2ln"
  @page %{"url" => @url, "expires_at" => "2026-12-20T11:15:00Z"}

  @page_said """
  ✓ Got the address of a page to ask EmpoweredHouse for an Enterprise license.
    Open the address in a browser. It works one time, until 20 December 2026, 11:15 UTC.
    Do not give it to another person: whoever opens it can ask for this installation.

    Address   #{@url}

  `ehosctl license show --installation localhost` shows the state of the request.
  """

  describe "license request-enterprise" do
    test "prints the address of the license server's page, and when it ends",
         %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/enterprise-page", 200, Map.put(@page, "x", 1))

      assert ehosctl(~w(license request-enterprise), opts) == {0, @page_said, ""}

      assert [%{body: "", content_type: nil}] =
               FakeProvider.requests(provider, "POST /api/v1/license/enterprise-page")
    end

    test "with --json, prints only the address and when it ends",
         %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/enterprise-page", 200, Map.put(@page, "x", 1))

      assert {0, stdout, ""} = ehosctl(~w(license request-enterprise --json), opts)
      assert Jason.decode!(stdout) == @page
    end

    test "says EHOS's words when EHOS refuses",
         %{provider: provider, opts: opts} do
      message =
        "The license in force allows no report, so EHOS sends nothing to the license server. " <>
          "Install a new license from its file to change it."

      api(provider, "POST", "/api/v1/license/enterprise-page", 409, %{
        "error" => "no_report",
        "message" => message
      })

      assert ehosctl(~w(license request-enterprise), opts) == {1, "", "ehosctl: #{message}\n"}
    end

    test "says to try again when a gateway answers, as nothing was changed",
         %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/enterprise-page", 504, %{})

      assert ehosctl(~w(license request-enterprise), opts) ==
               {5, "",
                "ehosctl: #{provider.issuer} is unavailable (HTTP 504). Try again later.\n"}
    end

    test "says to run the command again when EHOS does not answer",
         %{provider: provider, opts: opts} do
      Ehosctl.FakeHTTP.stub(provider.http, "POST", "/api/v1/license/enterprise-page", fn _conn ->
        {:error, :unreachable, "#{provider.issuer} did not answer.", :sent}
      end)

      assert ehosctl(~w(license request-enterprise), opts) ==
               {5, "",
                "ehosctl: #{provider.issuer} did not answer.\nWhat to do:\n  Check the network " <>
                  "connection of this computer, then run the command again.\n"}
    end

    test "prints no address that is not https with a host, or has a control character",
         %{provider: provider, opts: opts} do
      for url <- [
            "file:///etc/passwd",
            "http://get-license.example/enterprise#eyJhbGciOiJFZERTQSJ9.e30.c2ln",
            "https://#eyJhbGciOiJFZERTQSJ9.e30.c2ln",
            "https://get-license.example/enterprise#a\e[2J",
            1
          ] do
        api(provider, "POST", "/api/v1/license/enterprise-page", 200, %{@page | "url" => url})

        assert {code, "", stderr} = ehosctl(~w(license request-enterprise), opts)
        assert code != 0
        refute stderr =~ "passwd"
        refute stderr =~ "eyJhbGci"
        refute stderr =~ "\e[2J"
      end
    end
  end

  defp registered, do: reading(%{@registration | "state" => "registered"})

  # EHOS's readings, one for each GET in turn, and the last for any GET after them.
  defp answer_in_turn(provider, readings) do
    {:ok, answers} = Agent.start_link(fn -> readings end)

    FakeProvider.stub_api(provider, "GET", "/api/v1/license", fn _request ->
      Agent.get_and_update(answers, fn
        [last] -> {{200, last}, [last]}
        [one | rest] -> {{200, one}, rest}
      end)
    end)
  end

  # A registered reading with `request` as its Enterprise request.
  defp asked(request), do: Map.put(registered(), "enterprise_request", request)

  # The lines of `ehosctl license show` about the Enterprise request.
  defp enterprise_lines(stdout) do
    stdout
    |> String.split("\n")
    |> Enum.drop_while(&(not String.starts_with?(&1, "Enterprise request")))
    |> Enum.take_while(&(not String.starts_with?(&1, "Last report")))
    |> Enum.map_join(&(&1 <> "\n"))
  end

  defp mock_stdin(input) do
    stub(Ehosctl.TerminalMock, :read_input, fn count ->
      binary_part(input, 0, min(count, byte_size(input)))
    end)
  end

  # A reading with a Community license in force, and `more` in it.
  defp community(more) do
    Map.merge(
      %{
        "identifier" => "installation-id",
        "state" => "ce",
        "in_force" => %{@ce | "in_force" => true},
        "licenses" => [%{@ce | "in_force" => true}],
        "known_features" => []
      },
      more
    )
  end

  # What `license show` prints of `community/1`, with an "Enterprise features" line for each of
  # `features`, none or one.
  defp community_shown(features) do
    lines = Enum.map_join(features, fn said -> "Enterprise features       #{said}\n" end)

    """
    Installation identifier   installation-id
    State                     Community
    Organization              Kestrow
    Features                  no Enterprise features
    Valid until               no end
    Report                    every 7 days
    #{lines}
    EDITION    FEATURES                FROM                         UNTIL   IN FORCE
    Community  no Enterprise features  16 December 2026, 10:00 UTC  no end  yes
    """
  end
end
