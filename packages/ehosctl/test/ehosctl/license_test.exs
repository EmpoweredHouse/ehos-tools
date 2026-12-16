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

  describe "license show, from an EHOS that reports" do
    test "shows the license server, the registration and the last report exactly as sent",
         %{provider: provider, opts: opts} do
      api(
        provider,
        "GET",
        "/api/v1/license",
        200,
        reading(%{@registration | "state" => "registered"})
      )

      assert {0, stdout, ""} = ehosctl(~w(license show), opts)
      assert stdout =~ "License server           https://get-license.empowered.house\n"
      assert stdout =~ "Report                   full\n"
      assert stdout =~ "Registration             registered, code KQTR-WMZB\n"
      assert stdout =~ "Last report              16 December 2026, 10:00 UTC, ok\n"
      assert stdout =~ "\n" <> @report["last"]["body"] <> "\n"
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
      {:ok, answers} = Agent.start_link(fn -> [reading(@registration, "unregistered")] end)

      FakeProvider.stub_api(provider, "GET", "/api/v1/license", fn _request ->
        case Agent.get_and_update(answers, fn
               [one] -> {one, []}
               [one | rest] -> {one, rest}
               [] -> {nil, []}
             end) do
          nil -> {200, reading(%{@registration | "state" => "registered"})}
          answer -> {200, answer}
        end
      end)

      assert {0, stdout, stderr} = ehosctl(~w(license register), opts)
      assert stderr =~ "https://get-license.empowered.house/register?code=KQTR-WMZB"
      assert stderr =~ "KQTR-WMZB"
      assert stdout =~ "The installation is registered.\n"
      assert stdout =~ "State                    Community\n"
    end

    test "with --no-wait, prints the code and does not wait", %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/register", 201, @registration)

      assert {0, stdout, ""} = ehosctl(~w(license register --no-wait), opts)
      assert stdout =~ "enter the code KQTR-WMZB"
      assert FakeProvider.requests(provider, "GET /api/v1/license") == []
    end

    test "says when the administrator refused the registration", %{provider: provider, opts: opts} do
      api(provider, "POST", "/api/v1/license/register", 201, @registration)

      api(
        provider,
        "GET",
        "/api/v1/license",
        200,
        reading(%{@registration | "state" => "denied"}, "unregistered")
      )

      assert {1, "", stderr} = ehosctl(~w(license register), opts)
      assert stderr =~ "The registration was refused on the license server."
    end

    test "says EHOS's refusal when the chart names no license server",
         %{provider: provider, opts: opts} do
      message = "This installation has no address of the license server."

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
      api(provider, "POST", "/api/v1/license/refresh", 200, reading(nil))

      assert {0, stdout, ""} = ehosctl(~w(license refresh), opts)
      assert stdout =~ "EHOS sent the report, and the license server answered.\n"
      assert stdout =~ "State                    Community\n"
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

      assert {_code, "", stderr} = ehosctl(~w(license refresh), opts)
      assert stderr =~ message
    end
  end

  describe "license report" do
    test "turns the full report off and on", %{provider: provider, opts: opts} do
      api(provider, "PUT", "/api/v1/license/report", 200, %{@report | "full" => false})

      assert ehosctl(~w(license report off), opts) ==
               {0,
                "EHOS sends only the minimum of the report from now on: the license and its version.\n",
                ""}

      assert json_requests(provider, "PUT /api/v1/license/report") == [
               json_request("/api/v1/license/report", %{"report" => "off"})
             ]
    end

    test "refuses a word other than on or off before anything is sent",
         %{provider: provider, opts: opts} do
      assert {2, "", _stderr} = ehosctl(~w(license report maybe), opts)
      assert FakeProvider.requests(provider, "PUT /api/v1/license/report") == []
    end
  end

  defp mock_stdin(input) do
    stub(Ehosctl.TerminalMock, :read_input, fn count ->
      binary_part(input, 0, min(count, byte_size(input)))
    end)
  end
end
