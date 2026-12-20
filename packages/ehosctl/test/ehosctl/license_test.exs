defmodule Ehosctl.LicenseTest do
  # `ehosctl license show` and `install` (eh-os D-212, EmpoweredHouse/eh-os#2589): the licenses of
  # an installation, from `/api/v1/license`.
  use Ehosctl.SignInCase

  @moduletag :tmp_dir

  # EHOS's own sentences, as its API answers them (eh-os `docs/installation-api.md`).
  @forbidden "Reading and installing a license needs ehos.license.manage. Ask an administrator " <>
               "of EHOS for the role ehos.administrator."
  @request_open "This installation has an open Enterprise request, so the license server " <>
                  "refused another. The License page shows the open request."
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
                Installation identifier  installation-id
                State                    Enterprise
                Organization             Kestrow
                Features                 sso
                Valid until              16 December 2027, 10:00 UTC
                Report                   every 7 days

                 EDITION     FEATURES                FROM                         UNTIL                        IN FORCE
                 Enterprise  sso                     16 December 2026, 10:00 UTC  16 December 2027, 10:00 UTC  yes
                 Community   no Enterprise features  16 December 2026, 10:00 UTC  no end                       no
                """, ""}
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
      assert stdout =~ "State                    unregistered: no license is installed\n"
      assert stdout =~ "No licenses. A license shows here when an administrator installs one"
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
               {0, "Installed the Enterprise license for Kestrow. It is in force.\n", ""}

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
                "Installed the Enterprise license for Kestrow. It is not in force now. " <>
                  "`ehosctl license show --installation local` shows the license in force.\n", ""}
    end

    test "reads the license from stdin with -", %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license", 201, %{@ce | "in_force" => true})
      mock_stdin("eyJ.token.sig\r\n")

      assert ehosctl(~w(license install -), opts) ==
               {0, "Installed the Community license for Kestrow. It is in force.\n", ""}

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
      assert stderr =~ "ehosctl license show --installation local\n"
      refute stderr =~ "--installation local --installation"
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
  Open the address, sign in and enter the code.

    Address   https://get-license.empowered.house/register?code=KQTR-WMZB
    Code      KQTR-WMZB
    Ends      16 December 2026, 10:15 UTC

  Compare the installation identifier on that page with the one that `ehosctl license show --installation local` prints.
  """

  @again " Run `ehosctl license register --installation local` to get a new code.\n"

  @shown """
  Installation identifier  installation-id
  State                    Community
  Organization             Kestrow
  Features                 no Enterprise features
  Valid until              no end
  Report                   every 7 days

   EDITION    FEATURES                FROM                         UNTIL   IN FORCE
   Community  no Enterprise features  16 December 2026, 10:00 UTC  no end  yes

  License server           https://get-license.empowered.house
  Report content           full
  Next report              23 December 2026, 10:00 UTC
  Registration             registered, code KQTR-WMZB
  Last report              16 December 2026, 10:00 UTC, ok

  The last report, exactly as EHOS sent it:
  eyJhbGciOiJFZDI1NTE5In0.eyJsaWNlbnNlIjoibGljZW5zZS0xIn0.c2ln
  """

  describe "license show, from an EHOS that reports" do
    test "shows the license server, the registration and the last report exactly as sent",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/license", 200, registered())

      assert ehosctl(~w(license show), opts) == {0, @shown, ""}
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

      assert stdout |> String.split("\n\n") |> List.last() ==
               """
               License server           not set, so EHOS makes no call to it
               Report content           only its minimum
               Next report              not scheduled
               Last report              never sent
               """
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
               {0, "The installation is registered.\n\n" <> @shown,
                @code_lines <>
                  "==> Waiting until someone enters the code on the license server\n"}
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
               Open the address, sign in and enter the code.

                 \e[2mAddress\e[0m   \e[1mhttps://get-license.empowered.house/register?code=KQTR-WMZB\e[0m
                 \e[2mCode   \e[0m   \e[1mKQTR-WMZB\e[0m
                 \e[2mEnds   \e[0m   \e[1m16 December 2026, 10:15 UTC\e[0m

               Compare the installation identifier on that page with the one that `ehosctl license show --installation local` prints.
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
               Open the address, sign in and enter the code.

                 \e[2mAddress\e[0m   \e[1mhttps://get-license.empowered.house/register?code=KQTR-WMZB\e[0m
                 \e[2mCode   \e[0m   \e[1mKQTR-WMZB\e[0m
                 \e[2mEnds   \e[0m   \e[1m16 December 2026, 10:15 UTC\e[0m

               Compare the installation identifier on that page with the one that `ehosctl license show --installation local` prints.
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

      assert stderr |> String.split("\n") |> Enum.at(-2) ==
               "ehosctl: A person refused the registration on the license server." <>
                 String.trim_trailing(@again)
    end

    test "stops when another registration replaced this one", %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/register", 201, @registration)
      other = %{@registration | "user_code" => "WXYZ-ABCD"}
      answer_in_turn(provider, [reading(other, "unregistered")])

      assert {1, "", stderr} = ehosctl(~w(license register), opts)

      assert stderr |> String.split("\n") |> Enum.at(-2) ==
               "ehosctl: Someone started another registration of this installation, so this " <>
                 "code no longer counts." <> String.trim_trailing(@again)
    end

    test "stops after 65 minutes on this computer's clock, whatever time the code ends",
         %{provider: provider, opts: opts} do
      far = %{@registration | "expires_at" => "2999-01-01T00:00:00Z"}
      api(provider, "POST", "/api/v1/license/register", 201, far)
      api(provider, "GET", "/api/v1/license", 200, reading(far, "unregistered"))

      assert {1, "", stderr} = ehosctl(~w(license register), opts)

      assert stderr |> String.split("\n") |> Enum.at(-2) ==
               "ehosctl: Nobody entered the code in time." <> String.trim_trailing(@again)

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
               {0, "EHOS sent the report, and the license server answered.\n\n" <> @shown, ""}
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
                "EHOS sends only the minimum of the report from now on. The minimum names the " <>
                  "installation, the license and the version of EHOS. In an EHOS newer than " <>
                  "0.45.0, the minimum also names the digest and the commit of the image " <>
                  "that runs.\n", ""}

      api(provider, "PUT", "/api/v1/license/report", 200, @report)

      assert ehosctl(~w(license report on), opts) ==
               {0, "EHOS sends the full report from now on.\n", ""}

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

  # The state of an Enterprise request, as eh-os `docs/installation-api.md` gives it.
  @waiting %{
    "id" => "request-1",
    "state" => "waiting",
    "asked_at" => "2026-12-18T11:05:00Z",
    "decide_by" => "2026-12-20T11:05:00Z",
    "license_by" => nil,
    "license" => nil,
    "reason" => nil
  }

  @look_show "`ehosctl license show --installation local` shows the state of the request.\n"

  @waiting_lines """
  Enterprise request       waiting for a decision
  Asked                    18 December 2026, 11:05 UTC
  Decision by              20 December 2026, 11:05 UTC
  """

  describe "license show, with an Enterprise request" do
    test "shows the state of the request, its dates, and the license or the reason",
         %{provider: provider, opts: opts} do
      states = [
        {@waiting, @waiting_lines},
        {%{@waiting | "state" => "accepted"},
         """
         Enterprise request       accepted, the terms are not agreed yet
         Asked                    18 December 2026, 11:05 UTC
         License by               set when the terms are agreed
         """},
        {Map.merge(@waiting, %{"state" => "accepted", "license_by" => "2026-12-22T09:00:00Z"}),
         """
         Enterprise request       accepted, the terms are agreed
         Asked                    18 December 2026, 11:05 UTC
         License by               22 December 2026, 09:00 UTC
         """},
        {Map.merge(@waiting, %{
           "state" => "licensed",
           "license_by" => "2026-12-22T09:00:00Z",
           "license" => "license-3"
         }),
         """
         Enterprise request       licensed
         Asked                    18 December 2026, 11:05 UTC
         Enterprise license       license-3
         """},
        {Map.merge(@waiting, %{"state" => "closed", "reason" => "No terms were agreed.\e[2J"}),
         """
         Enterprise request       closed with no license
         Asked                    18 December 2026, 11:05 UTC
         Reason                   "No terms were agreed.\\e[2J"
         """}
      ]

      for {request, lines} <- states do
        api(provider, "GET", "/api/v1/license", 200, asked(request))

        assert {0, stdout, ""} = ehosctl(~w(license show), opts)
        assert enterprise_lines(stdout) == lines
      end
    end

    test "says that the installation never asked, and how to ask",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/license", 200, asked(nil))

      assert {0, stdout, ""} = ehosctl(~w(license show), opts)

      assert enterprise_lines(stdout) ==
               "Enterprise request       no request. Ask for one with " <>
                 "`ehosctl license request-enterprise --installation local`.\n"

      assert {0, json, ""} = ehosctl(~w(license show --json), opts)
      assert Map.fetch!(Jason.decode!(json), "enterprise_request") == nil
    end

    test "ignores a state outside the protocol's bounds, and keeps the rest of the reading",
         %{provider: provider, opts: opts} do
      for request <- [
            %{@waiting | "state" => "lost"},
            %{@waiting | "id" => "a b"},
            %{@waiting | "asked_at" => "yesterday"},
            %{@waiting | "state" => "licensed"},
            Map.merge(@waiting, %{"state" => "closed", "reason" => ""}),
            Map.merge(@waiting, %{"state" => "closed", "reason" => String.duplicate("a", 8001)})
          ] do
        api(provider, "GET", "/api/v1/license", 200, asked(request))

        assert {0, json, ""} = ehosctl(~w(license show --json), opts)
        assert Map.fetch!(Jason.decode!(json), "enterprise_request") == nil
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
               Enterprise request       closed with no license
               Asked                    18 December 2026, 11:05 UTC
               Reason                   #{reason}
               """
    end

    test "shows no line for the request from an EHOS that does not report one",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/license", 200, registered())

      assert {0, @shown, ""} = ehosctl(~w(license show), opts)
    end
  end

  describe "license request-enterprise" do
    test "sends the values of the flags, and prints the state of the request",
         %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/enterprise-request", 201, Map.put(@waiting, "x", 1))

      assert ehosctl(
               ["license", "request-enterprise", "--legal-name", "Kestrow sp. z o.o."] ++
                 ~w(--country pl --contact anna@kestrow.example),
               opts
             ) ==
               {0,
                "EHOS sent the request for Enterprise to the license server. EmpoweredHouse " <>
                  "decides by 20 December 2026, 11:05 UTC.\n\n" <> @waiting_lines <> @look_show,
                ""}

      assert json_requests(provider, "POST /api/v1/license/enterprise-request") == [
               json_request("/api/v1/license/enterprise-request", %{
                 "legal_name" => "Kestrow sp. z o.o.",
                 "country" => "PL",
                 "contact" => "anna@kestrow.example"
               })
             ]
    end

    test "with --json, prints the state, and leaves out a contact not given",
         %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/enterprise-request", 201, @waiting)

      assert {0, stdout, ""} =
               ehosctl(
                 ~w(license request-enterprise --legal-name Kestrow --country PL --json),
                 opts
               )

      assert Jason.decode!(stdout) == @waiting

      assert json_requests(provider, "POST /api/v1/license/enterprise-request") == [
               json_request("/api/v1/license/enterprise-request", %{
                 "legal_name" => "Kestrow",
                 "country" => "PL"
               })
             ]
    end

    test "at a terminal, asks for each value, with the declared company first, and asks before it sends",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/license", 200, registered())
      api(provider, "POST", "/api/v1/license/enterprise-request", 201, @waiting)
      mock_terminal_answers(["\n", " pl\n", "\n", "y\n"])

      assert {0, _stdout, stderr} = ehosctl(~w(license request-enterprise), opts)

      assert stderr =~
               "Legal name of the company [Kestrow]: Country of registration, as two letters " <>
                 "such as PL: Contact email [the email of the registration]: "

      assert stderr =~
               "Send the request for Enterprise for Kestrow (PL) to EmpoweredHouse? " <>
                 "EmpoweredHouse checks the legal name, and writes to the email of the " <>
                 "registration. [y/N] "

      assert json_requests(provider, "POST /api/v1/license/enterprise-request") == [
               json_request("/api/v1/license/enterprise-request", %{
                 "legal_name" => "Kestrow",
                 "country" => "PL"
               })
             ]
    end

    test "at a terminal, says to type a value the person left empty",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/license", 200, reading(nil, "unregistered"))
      mock_terminal_answers(["\n"])

      assert {2, "", stderr} = ehosctl(~w(license request-enterprise), opts)

      assert stderr =~
               "The request needs the legal name of the company. Type it when ehosctl asks, " <>
                 "or give it with --legal-name.\n"

      assert FakeProvider.requests(provider, "POST /api/v1/license/enterprise-request") == []
    end

    test "at a terminal, stops before any question when EHOS refuses the reading",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/license", 403, %{
        "error" => "forbidden",
        "message" => @forbidden
      })

      mock_terminal_answers(["Kestrow\n", "PL\n", "\n", "y\n"])

      assert {3, "", stderr} = ehosctl(~w(license request-enterprise), opts)
      assert stderr =~ "#{@forbidden}\n"
      refute stderr =~ "Legal name"
      assert FakeProvider.requests(provider, "POST /api/v1/license/enterprise-request") == []
    end

    test "at a terminal, asks with no offer when the reading cannot be read",
         %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/license", 200, %{"identifier" => "x", "state" => "gold"})
      api(provider, "POST", "/api/v1/license/enterprise-request", 201, @waiting)
      mock_terminal_answers(["Kestrow\n", "PL\n", "\n", "y\n"])

      assert {0, _stdout, stderr} = ehosctl(~w(license request-enterprise), opts)
      assert stderr =~ "Legal name of the company: Country"

      assert json_requests(provider, "POST /api/v1/license/enterprise-request") == [
               json_request("/api/v1/license/enterprise-request", %{
                 "legal_name" => "Kestrow",
                 "country" => "PL"
               })
             ]
    end

    test "sends nothing when the person does not confirm", %{provider: provider, opts: opts} do
      mock_terminal_answers(["n\n"])

      assert {2, "", stderr} =
               ehosctl(
                 ~w(license request-enterprise --legal-name Kestrow --country PL --contact a@b.example),
                 opts
               )

      assert stderr =~ "You did not confirm, so nothing was sent.\n"
      assert FakeProvider.requests(provider, "POST /api/v1/license/enterprise-request") == []
    end

    test "with --yes, sends at a terminal without a question", %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/enterprise-request", 201, @waiting)
      mock_terminal_answers([])

      assert {0, _stdout, _stderr} =
               ehosctl(
                 ~w(license request-enterprise --legal-name Kestrow --country PL --yes),
                 opts
               )
    end

    test "without a terminal, names the flags of the values it lacks",
         %{provider: provider, opts: opts} do
      assert ehosctl(~w(license request-enterprise --country PL), opts) ==
               {2, "",
                "ehosctl: The request needs the legal name of the company. Give it with " <>
                  "--legal-name, or run the command at a terminal, where ehosctl asks for it.\n"}

      assert ehosctl(~w(license request-enterprise --legal-name Kestrow), opts) ==
               {2, "",
                "ehosctl: The request needs the country where the company is registered. Give " <>
                  "it with --country, or run the command at a terminal, where ehosctl asks for " <>
                  "it.\n"}

      assert FakeProvider.requests(provider, "POST /api/v1/license/enterprise-request") == []
    end

    test "reads a blank flag as not given, as EHOS does", %{provider: provider, opts: opts} do
      assert ehosctl(
               ["license", "request-enterprise", "--legal-name", "   ", "--country", "PL"],
               opts
             ) ==
               {2, "",
                "ehosctl: The request needs the legal name of the company. Give it with " <>
                  "--legal-name, or run the command at a terminal, where ehosctl asks for it.\n"}

      assert FakeProvider.requests(provider, "POST /api/v1/license/enterprise-request") == []

      api(provider, "POST", "/api/v1/license/enterprise-request", 201, @waiting)

      assert {0, _stdout, ""} =
               ehosctl(
                 ~w(license request-enterprise --legal-name Kestrow --country PL --contact) ++
                   [" "],
                 opts
               )

      assert json_requests(provider, "POST /api/v1/license/enterprise-request") == [
               json_request("/api/v1/license/enterprise-request", %{
                 "legal_name" => "Kestrow",
                 "country" => "PL"
               })
             ]
    end

    test "refuses a value outside the protocol's bounds before anything is sent",
         %{provider: provider, opts: opts} do
      refused = [
        {["--legal-name", String.duplicate("a", 201), "--country", "PL"],
         "The legal name has more than 200 bytes. Give a legal name of 200 bytes or fewer."},
        {["--legal-name", "Kestrow\u200B", "--country", "PL"],
         "The legal name has a control or format character. Give the legal name as text."},
        {["--legal-name", "Kestrow", "--country", "POL"],
         "The country is not two letters. Give the code of ISO 3166-1, such as PL."},
        {["--legal-name", "Kestrow", "--country", "PL", "--contact", "anna"],
         "The contact is not an email address. Give an address such as anna@example.com, or " <>
           "leave out --contact to use the email of the registration."},
        {["--legal-name", "Kestrow", "--country", "PL", "--contact", "ånna@kestrow.example"],
         "The contact is not an email address. Give an address such as anna@example.com, or " <>
           "leave out --contact to use the email of the registration."}
      ]

      for {flags, message} <- refused do
        assert ehosctl(["license", "request-enterprise" | flags], opts) ==
                 {2, "", "ehosctl: #{message}\n"}
      end

      assert FakeProvider.requests(provider, "POST /api/v1/license/enterprise-request") == []
    end

    test "says the state of the open request when the installation has one",
         %{provider: provider, opts: opts} do
      message = @request_open
      open = Map.merge(@waiting, %{"state" => "accepted", "license_by" => "2026-12-22T09:00:00Z"})

      api(provider, "POST", "/api/v1/license/enterprise-request", 409, %{
        "error" => "request_open",
        "message" => message
      })

      api(provider, "GET", "/api/v1/license", 200, asked(open))

      flags = ~w(license request-enterprise --legal-name Kestrow --country PL)

      assert ehosctl(flags, opts) ==
               {1, "",
                "ehosctl: #{message} EmpoweredHouse accepted the request of 18 December 2026, " <>
                  "11:05 UTC, and promises the license by 22 December 2026, 09:00 UTC. " <>
                  "You can ask again when the request is licensed or closed.\n"}

      assert {1, "", json} = ehosctl(flags ++ ["--json"], opts)

      assert %{"error" => %{"code" => "request_open", "enterprise_request" => ^open}} =
               Jason.decode!(json)

      api(provider, "GET", "/api/v1/license", 403, %{
        "error" => "forbidden",
        "message" => @forbidden
      })

      assert ehosctl(flags, opts) == {1, "", "ehosctl: #{message}\n"}
    end

    test "says EHOS's sentence alone when the request the reading holds is no longer open",
         %{provider: provider, opts: opts} do
      message = @request_open

      api(provider, "POST", "/api/v1/license/enterprise-request", 409, %{
        "error" => "request_open",
        "message" => message
      })

      for request <- [
            Map.merge(@waiting, %{
              "state" => "licensed",
              "license_by" => "2026-12-22T09:00:00Z",
              "license" => "license-3"
            }),
            Map.merge(@waiting, %{"state" => "closed", "reason" => "No terms were agreed."})
          ] do
        api(provider, "GET", "/api/v1/license", 200, asked(request))

        assert ehosctl(~w(license request-enterprise --legal-name Kestrow --country PL), opts) ==
                 {1, "", "ehosctl: #{message}\n"}
      end
    end

    test "says EHOS's refusal of a value, with the flag to check",
         %{provider: provider, opts: opts} do
      # EHOS's sentences (eh-os `license_live.ex`, `refusal/1`).
      for {code, flag, message} <- [
            {"invalid_legal_name", "--legal-name",
             "Write the legal name of the company, from 1 to 200 bytes, with no control characters."},
            {"invalid_country", "--country",
             "Write the country as its code of 2 letters, such as PL."},
            {"invalid_contact", "--contact",
             "Write one email address of at most 254 ASCII characters, or leave the field empty."}
          ] do
        api(provider, "POST", "/api/v1/license/enterprise-request", 422, %{
          "error" => code,
          "message" => message
        })

        assert ehosctl(~w(license request-enterprise --legal-name Kestrow --country PL), opts) ==
                 {2, "", "ehosctl: #{message} Check #{flag}.\n"}
      end
    end

    test "says why a license that allows no report cannot ask for Enterprise",
         %{provider: provider, opts: opts} do
      # EHOS's sentence (eh-os `license_live.ex`, `refusal(:no_report)`).
      message =
        "The license in force allows no report, so EHOS sends nothing to the license server. " <>
          "Install a new license from its file to change it."

      api(provider, "POST", "/api/v1/license/enterprise-request", 409, %{
        "error" => "no_report",
        "message" => message
      })

      assert ehosctl(~w(license request-enterprise --legal-name Kestrow --country PL), opts) ==
               {1, "",
                "ehosctl: #{message} The state of a request and the Enterprise license come " <>
                  "only in the answer to a report, so EHOS sent no request.\n"}
    end

    test "says EHOS's words when the license server refuses or does not answer",
         %{provider: provider, opts: opts} do
      # EHOS's sentence for the license server's refusal invalid_signature (eh-os
      # `license_live.ex`, `refusal({:license_server, error})`).
      message =
        "The license server did not answer as expected: The license server refused the " <>
          "signature of the installation. The licenses that the installation holds stay in force."

      api(provider, "POST", "/api/v1/license/enterprise-request", 502, %{
        "error" => "license_server",
        "message" => message
      })

      assert {_code, "", "ehosctl: " <> ^message <> "\n"} =
               ehosctl(~w(license request-enterprise --legal-name Kestrow --country PL), opts)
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

  # A person at a terminal, who types `answers` in turn.
  defp mock_terminal_answers(answers) do
    {:ok, typed} = Agent.start_link(fn -> answers end)
    stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
    stub(Ehosctl.TerminalMock, :error_terminal?, fn -> true end)

    stub(Ehosctl.TerminalMock, :gets, fn "" ->
      Agent.get_and_update(typed, fn
        [] -> {nil, []}
        [one | rest] -> {one, rest}
      end)
    end)
  end

  defp mock_stdin(input) do
    stub(Ehosctl.TerminalMock, :read_input, fn count ->
      binary_part(input, 0, min(count, byte_size(input)))
    end)
  end
end
