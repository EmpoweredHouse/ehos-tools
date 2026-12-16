defmodule Ehosctl.License do
  @moduledoc """
  `ehosctl license show` and `ehosctl license install FILE`: the licenses of an installation, through
  EHOS's API (eh-os
  [`docs/installation-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/installation-api.md),
  D-212), as the console's License page does. Each call needs `ehos.license.manage` at the whole
  platform; EHOS decides and records it, and its refusal is printed in its words.

  `show` prints the identifier of the installation, its state, the license in force and each
  license the installation holds, and, from an EHOS that reports, the license server, the last
  registration and the last report exactly as it was sent. `install` reads the license from a
  file, or from stdin as `-`, and sends it as it is: EHOS checks it, with no connection to
  EmpoweredHouse. `register` asks EHOS for a code to enter on the license server, and waits until
  the registration ends; `refresh` has EHOS send its report now; `report on` and `report off` send
  the full report or only its minimum. `--json` prints EHOS's answer, kept to the fields read.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Api
  alias Ehosctl.Config
  alias Ehosctl.ManifestFile
  alias Ehosctl.Output
  alias Ehosctl.Refusal

  @path "/api/v1/license"
  @look "ehosctl license show"
  # EHOS keeps a license of at most 16 000 bytes, once the line break at its end is trimmed; the
  # file is read with room for that line break.
  @max_bytes 16_000
  @file_bytes @max_bytes + 2
  @fields ~w(jti edition org features report issued_at not_before expires_at in_force)
  @states ~w(unregistered ce ee ee_lapsed)
  @registration_fields ~w(user_code verification_uri verification_uri_complete expires_at state)
  @registration_states ~w(pending registered denied expired failed)
  # How often `register` reads the registration while it waits, and the most it waits past the
  # code's end.
  @poll_ms 5_000
  @grace_ms 10_000

  @impl Ehosctl.Command
  def name, do: :license

  @impl Ehosctl.Command
  def plane, do: :governed

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary,
    do: "Show, install and get the licenses of the installation."

  @impl Ehosctl.Command
  def runs_bare?, do: false

  @impl Ehosctl.Command
  def spec do
    [
      about:
        "Show the licenses of the installation, and install one. A license turns on the " <>
          "Enterprise features that it names. EHOS runs in full without a license.",
      subcommands: [
        show: [
          name: "show",
          about:
            "Show the identifier of the installation, its state, the license in force and each " <>
              "license that the installation holds.",
          flags: Output.json_flag()
        ],
        install: [
          name: "install",
          about:
            "Install a license from the file that EmpoweredHouse gave you. EHOS checks the " <>
              "license before it keeps it. The license in force is the newest Enterprise " <>
              "license in its period, or else the newest Community license.",
          args: [
            file: [
              value_name: "FILE",
              required: true,
              help: "The license file, or - to read the license from stdin."
            ]
          ],
          flags: Output.json_flag()
        ],
        register: [
          name: "register",
          about:
            "Register the installation with the license server of EmpoweredHouse. EHOS shows a " <>
              "code. Open the address, sign in and enter the code. The installation then gets a " <>
              "Community license. The command waits until the registration ends.",
          flags:
            Output.json_flag() ++
              [
                no_wait: [
                  long: "--no-wait",
                  help: "Print the code and the address, and do not wait for the license."
                ]
              ]
        ],
        refresh: [
          name: "refresh",
          about:
            "Send the report of the installation to the license server now, and keep the " <>
              "licenses and revocations that the answer brings. If the license server does not " <>
              "answer, the licenses that the installation holds stay in force.",
          flags: Output.json_flag()
        ],
        report: [
          name: "report",
          about:
            "Send the full report to the license server, or only its minimum: the license and " <>
              "the version of EHOS. The answer brings licenses and revocations in both cases.",
          args: [
            extent: [
              value_name: "on|off",
              required: true,
              help: "on sends the full report, off only its minimum.",
              parser: &extent/1
            ]
          ],
          flags: Output.json_flag()
        ]
      ]
    ]
  end

  defp extent(value) when value in ["on", "off"], do: {:ok, value}
  defp extent(_value), do: {:error, "say on or off"}

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([:show], _parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, body} <- Api.read(installation, @path, opts),
         {:ok, reading} <- reading(body, installation) do
      {:ok, %{text: shown(reading), json: reading}}
    end
  end

  def call([:install], %{args: %{file: file}}, opts) do
    read = [what: "license file", file_bytes: @file_bytes]
    look = Config.command(@look, Keyword.fetch!(opts, :installation))

    with {:ok, content} <- ManifestFile.read(file, read),
         {:ok, token} <- token(content, file) do
      Api.write(
        opts,
        {:post, @path, %{license: token}},
        [
          status: 201,
          key: nil,
          valid?: &license?/1,
          only: &Map.take(&1, @fields),
          # `Api.write` names the installation in its own advice.
          look: @look
        ],
        &installed(&1, look)
      )
    end
  end

  def call([:register], parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)
    look = Config.command(@look, installation)

    with {:ok, %{json: registration}} <-
           Api.write(
             opts,
             {:post, @path <> "/register", %{}},
             [
               status: 201,
               key: nil,
               valid?: &registration?/1,
               only: &Map.take(&1, @registration_fields),
               look: @look
             ],
             &started(&1, look)
           ) do
      waited(registration, parsed.flags[:no_wait], parsed.flags[:json], opts)
    end
  end

  def call([:refresh], _parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, reading} <-
           Api.write(
             opts,
             {:post, @path <> "/refresh", %{}},
             [status: 200, key: nil, valid?: &reading?/1, only: & &1, look: @look],
             fn _reading -> "" end
           ),
         {:ok, reading} <- reading(reading.json, installation) do
      {:ok,
       %{
         text: "EHOS sent the report, and the license server answered.\n\n" <> shown(reading),
         json: reading
       }}
    end
  end

  def call([:report], %{args: %{extent: extent}}, opts) do
    Api.write(
      opts,
      {:put, @path <> "/report", %{report: extent}},
      [
        status: 200,
        key: nil,
        valid?: &report?/1,
        only: &Map.take(&1, ~w(full next_at last)),
        look: @look
      ],
      &extent_said/1
    )
  end

  defp extent_said(%{"full" => true}), do: "EHOS sends the full report from now on."

  defp extent_said(%{"full" => false}),
    do: "EHOS sends only the minimum of the report from now on: the license and its version."

  defp started(registration, _look), do: code_lines(registration)

  defp code_lines(registration) do
    """
    Open #{Refusal.shown(registration["verification_uri_complete"] || registration["verification_uri"])}
    and enter the code #{Refusal.shown(registration["user_code"])}. Compare the installation identifier
    on that page with the one that ehosctl license show prints. The code ends at
    #{Output.date(registration["expires_at"])}.
    """
    |> String.trim_trailing()
  end

  defp waited(registration, true = _no_wait, _json?, _opts),
    do: {:ok, %{text: code_lines(registration), json: registration}}

  defp waited(registration, _no_wait, json?, opts) do
    Output.aside(code_lines(registration), json?)
    if not json?, do: Output.progress("Waiting for the code to be entered on the license server")
    clock = Ehosctl.Clock.current()
    {:ok, expires_at, _offset} = DateTime.from_iso8601(registration["expires_at"])
    wait = max(DateTime.diff(expires_at, clock.now(), :millisecond), 0)
    polled(clock.monotonic() + wait + @grace_ms, opts)
  end

  defp polled(deadline, opts) do
    clock = Ehosctl.Clock.current()

    if clock.monotonic() > deadline do
      {:error, :failed,
       "The code ended before someone entered it. Run ehosctl license register again."}
    else
      clock.sleep(@poll_ms)
      read_registration(deadline, opts)
    end
  end

  defp read_registration(deadline, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, body} <- Api.read(installation, @path, opts),
         {:ok, reading} <- reading(body, installation) do
      ended(reading["registration"], reading, deadline, opts)
    end
  end

  defp ended(%{"state" => "pending"}, _reading, deadline, opts), do: polled(deadline, opts)

  defp ended(%{"state" => "registered"}, reading, _deadline, _opts),
    do:
      {:ok,
       %{
         text: "The installation is registered.\n\n" <> shown(reading),
         json: reading
       }}

  defp ended(%{"state" => state}, _reading, _deadline, _opts),
    do: {:error, :failed, registration_ended(state), %{"code" => state}}

  defp ended(nil, _reading, _deadline, opts),
    do: Api.unexpected(Keyword.fetch!(opts, :installation))

  defp registration_ended("denied"),
    do:
      "The registration was refused on the license server. Run ehosctl license register " <>
        "again to get a new code."

  defp registration_ended("expired"),
    do: "The code ended before someone entered it. Run ehosctl license register again."

  defp registration_ended(_failed),
    do:
      "The license server refused the registration, or sent a license that EHOS refused. " <>
        "Run ehosctl license register again."

  defp token(content, file) do
    case String.trim(content) do
      "" ->
        {:error, :invalid, "#{where(file)} is empty, so it is not a license file."}

      token when byte_size(token) > @max_bytes ->
        {:error, :invalid,
         "#{where(file)} is larger than #{@max_bytes} bytes. A license can have " <>
           "#{@max_bytes} bytes at most."}

      token ->
        {:ok, token}
    end
  end

  defp where("-"), do: "stdin"
  defp where(file), do: Refusal.shown(file)

  # What a reading is (eh-os `docs/installation-api.md`); fields a later EHOS adds are dropped.
  defp reading(
         %{
           "identifier" => identifier,
           "state" => state,
           "licenses" => licenses,
           "known_features" => known
         } = body,
         installation
       )
       when is_binary(identifier) and state in @states and is_list(licenses) and is_list(known) do
    in_force = body["in_force"]

    if licenses?(licenses, in_force) and Enum.all?(known, &is_binary/1) and online?(body) do
      {:ok,
       Map.merge(
         %{
           "identifier" => identifier,
           "state" => state,
           "in_force" => in_force && Map.take(in_force, @fields),
           "licenses" => Enum.map(licenses, &Map.take(&1, @fields)),
           "known_features" => known
         },
         online(body)
       )}
    else
      Api.unexpected(installation)
    end
  end

  defp reading(_body, installation), do: Api.unexpected(installation)

  defp licenses?(licenses, in_force),
    do: Enum.all?(licenses, &license?/1) and (is_nil(in_force) or license?(in_force))

  defp reading?(body), do: is_map(body) and is_map_key(body, "identifier")

  # An EHOS before registration has none of `server`, `registration` and `report`; one after has
  # all three.
  defp online?(body) when not is_map_key(body, "report"), do: true

  defp online?(body) do
    (is_nil(body["server"]) or is_binary(body["server"])) and
      (is_nil(body["registration"]) or registration?(body["registration"])) and
      report?(body["report"])
  end

  defp online(body) when not is_map_key(body, "report"), do: %{}

  defp online(body) do
    %{
      "server" => body["server"],
      "registration" =>
        body["registration"] && Map.take(body["registration"], @registration_fields),
      "report" => Map.take(body["report"], ~w(full next_at last))
    }
  end

  defp registration?(%{"user_code" => code, "verification_uri" => uri, "state" => state} = r)
       when is_binary(code) and is_binary(uri) and state in @registration_states,
       do: time?(r["expires_at"])

  defp registration?(_registration), do: false

  defp report?(%{"full" => full} = report) when is_boolean(full) do
    (is_nil(report["next_at"]) or time?(report["next_at"])) and last?(report["last"])
  end

  defp report?(_report), do: false

  defp last?(nil), do: true

  defp last?(%{"body" => body, "result" => result} = last)
       when is_binary(body) and is_binary(result),
       do: time?(last["sent_at"])

  defp last?(_last), do: false

  defp license?(%{"jti" => jti, "edition" => edition, "org" => org} = license),
    do:
      is_binary(jti) and edition in ["ce", "ee"] and is_binary(org) and
        names?(license["features"]) and is_boolean(license["in_force"]) and
        report_days?(license["report"]) and times?(license)

  defp license?(_license), do: false

  defp names?(features), do: is_list(features) and Enum.all?(features, &is_binary/1)

  defp times?(license),
    do:
      time?(license["issued_at"]) and time?(license["not_before"]) and
        (is_nil(license["expires_at"]) or time?(license["expires_at"]))

  defp report_days?("none"), do: true
  defp report_days?(days), do: is_integer(days) and days in 1..30

  defp time?(at) when is_binary(at),
    do: match?({:ok, _datetime, _offset}, DateTime.from_iso8601(at))

  defp time?(_at), do: false

  defp installed(license, look),
    do:
      "Installed the #{edition(license["edition"])} license for #{Refusal.shown(license["org"])}." <>
        in_force(license["in_force"], look)

  defp in_force(true, _look), do: " It is in force."

  defp in_force(false, look),
    do:
      " It is not in force now." <>
        Output.offered([" ", {:command, look}, " shows the license in force."])

  defp shown(reading) do
    """
    Installation identifier  #{Refusal.shown(reading["identifier"])}
    State                    #{state(reading["state"])}
    """ <>
      in_force_lines(reading["in_force"]) <>
      "\n" <> table(reading["licenses"]) <> online_lines(reading)
  end

  defp online_lines(%{"report" => report} = reading) do
    "\n\n" <>
      """
      License server           #{server(reading["server"])}
      Report                   #{if report["full"], do: "full", else: "only its minimum"}
      Next report              #{until_report(report["next_at"])}
      """ <> registration_line(reading["registration"]) <> last_lines(report["last"])
  end

  defp online_lines(_reading), do: ""

  defp server(nil), do: "none: EHOS makes no call to it"
  defp server(server), do: Refusal.shown(server)

  defp until_report(nil), do: "none scheduled"
  defp until_report(at), do: Output.date(at)

  defp registration_line(nil), do: ""

  defp registration_line(%{"state" => state, "user_code" => code}),
    do: "Registration             #{state}, code #{Refusal.shown(code)}\n"

  defp last_lines(nil), do: "Last report              none sent"

  defp last_lines(last) do
    """
    Last report              #{Output.date(last["sent_at"])}, #{Refusal.shown(last["result"])}

    The last report, exactly as EHOS sent it:
    #{body(last["body"])}\
    """
  end

  # The body whole, as EHOS sent it: a JWT holds only base64url and dots, so it prints as it is,
  # and anything else is quoted rather than cut.
  defp body(body) do
    if Regex.match?(~r/\A[A-Za-z0-9_.-]+\z/, body), do: body, else: inspect(body)
  end

  defp in_force_lines(nil), do: ""

  defp in_force_lines(license) do
    """
    Organization             #{Refusal.shown(license["org"])}
    Features                 #{features(license["features"])}
    Valid until              #{until(license["expires_at"])}
    Report                   #{report(license["report"])}
    """
  end

  @columns ["EDITION", "FEATURES", "FROM", "UNTIL", "IN FORCE"]

  defp table([]),
    do:
      "No licenses. A license shows here when an administrator installs one with ehosctl license install."

  defp table(licenses) do
    licenses
    |> Enum.map(fn license ->
      %{
        "EDITION" => edition(license["edition"]),
        "FEATURES" => features(license["features"]),
        "FROM" => Output.date(license["not_before"]),
        "UNTIL" => until(license["expires_at"]),
        "IN FORCE" => if(license["in_force"], do: "yes", else: "no")
      }
    end)
    |> Output.table(@columns)
  end

  defp state("unregistered"), do: "unregistered: no license is installed"
  defp state("ce"), do: "Community"
  defp state("ee"), do: "Enterprise"

  defp state("ee_lapsed"),
    do: "Community: the Enterprise license has ended, and its features are off"

  defp edition("ce"), do: "Community"
  defp edition("ee"), do: "Enterprise"

  defp features([]), do: "no Enterprise features"
  defp features(features), do: Enum.map_join(features, ", ", &Refusal.shown/1)

  defp until(nil), do: "no end"
  defp until(at), do: Output.date(at)

  defp report("none"), do: "the license allows no report"
  defp report(1), do: "every day"
  defp report(days), do: "every #{days} days"
end
