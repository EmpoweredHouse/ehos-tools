defmodule Ehosctl.License do
  @moduledoc """
  `ehosctl license show` and `ehosctl license install FILE`: the licenses of an installation, through
  EHOS's API (eh-os
  [`docs/installation-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/installation-api.md),
  D-212), as the console's License page does. Each call needs `ehos.license.manage` at the whole
  platform; EHOS decides and records it, and its refusal is printed in its words.

  `show` prints the identifier of the installation, its state, the license in force, each
  Enterprise feature that EHOS knows and whether it is on, and each license the
  installation holds, and, from an EHOS that reports, the license server, the last
  registration, and when the last report was sent and its result; the report itself, a signed
  JWT, only under `--json`. `install` reads the license from a file, or from stdin as `-`, and
  sends it as it is: EHOS checks it, with no connection to EmpoweredHouse. `register` asks EHOS
  for a code to enter on the license server, and waits until the registration ends; `refresh`
  has EHOS send its report now; `report on` and `report off` send the full report or only its
  minimum. `request-enterprise` prints the address of the license server's page where a person
  asks for an Enterprise license, which the installation signs for that person (eh-os D-251), and
  `show` says the state of the last request. `--json` prints EHOS's answer, kept to the fields
  read.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Api
  alias Ehosctl.Config
  alias Ehosctl.Failure
  alias Ehosctl.HTTP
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
  # The state of an Enterprise request, in the bounds of eh-os `docs/licensing-protocol.md`. Its
  # `decide_by` and `license_by` are EmpoweredHouse's own targets, which ehosctl leaves out.
  @request_fields ~w(id state asked_at terms_agreed license reason)
  @request_states ~w(waiting accepted licensed closed)
  @request_token ~r/\A[A-Za-z0-9._-]{1,128}\z/
  # The issuer writes 1000 bytes at most, and EHOS serves each control or format character in it
  # as `<U+XXXX>`, 8 bytes for 1, so the reason EHOS serves can be 8 times longer.
  @max_reason 8_000
  # How often `register` reads the registration while it waits.
  @poll_ms 5_000
  # How long `register` waits at most, on this computer's monotonic clock: longer than the hour a
  # code lives at most (eh-os `docs/licensing-protocol.md`), so EHOS, which marks a code past its
  # end as expired, ends the wait first. The workstation's wall clock is not compared with the
  # license server's.
  @wait_ms :timer.minutes(65)
  @answered "EHOS sent the report, and the license server answered."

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
        "Show the licenses of the installation, install one, or get them from the license " <>
          "server. A license turns on the " <>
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
        request_enterprise: [
          name: "request-enterprise",
          about:
            "Ask EmpoweredHouse for an Enterprise license. ehosctl prints the address of a page " <>
              "on the license server. On that page, give the data of the company and send the " <>
              "request. The address works one time, for 10 minutes. ehosctl license show shows " <>
              "the state of the request.",
          flags: Output.json_flag()
        ],
        refresh: [
          name: "refresh",
          about:
            "Send the report of the installation to the license server now, and keep the " <>
              "licenses and revocations that the answer brings. While a registration waits, " <>
              "EHOS first asks for its license. If the license server does not answer, the " <>
              "licenses that the installation holds stay in force.",
          flags: Output.json_flag()
        ],
        report: [
          name: "report",
          about:
            "Send the full report to the license server, or only its minimum. The minimum " <>
              "is the identifier of the installation, the license and the version of EHOS. " <>
              "In an EHOS newer than 0.45.0, the minimum also names the digest and the commit " <>
              "of the image that runs. The answer brings licenses and revocations in both cases.",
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
      {:ok, %{text: shown(reading, installation), json: reading}}
    end
  end

  def call([:install], %{args: %{file: file}}, opts) do
    read = [what: "license file", file_bytes: @file_bytes]
    installation = Keyword.fetch!(opts, :installation)
    look = Config.command(@look, installation)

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
          look: @look,
          refused: &install_refused(&1, installation)
        ],
        &installed(&1, look)
      )
    end
  end

  def call([:register], parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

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
             &code_lines(&1, installation)
           ) do
      waited(registration, parsed.flags[:no_wait], parsed.flags[:json], opts)
    end
  end

  def call([:refresh], _parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

    Api.write(
      opts,
      {:post, @path <> "/refresh", %{}},
      [
        status: 200,
        key: nil,
        valid?: &refresh_valid?(&1, installation),
        only: &refresh_readable(&1, installation),
        look: @look
      ],
      &Output.lines([refreshed_said(&1), "", shown(&1, installation)])
    )
  end

  def call([:request_enterprise], _parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, page} <- page(installation, opts),
         do: {:ok, %{text: page_said(page, installation), json: page}}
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

  # The address changes nothing at EHOS but its audit record, and a new one is as good as one that
  # never arrived, so a request that went unanswered is said as one to send again, as a read is.
  defp page(installation, opts) do
    case Api.answer(installation, :post, @path <> "/enterprise-page", :none, opts) do
      {:ok, %{status: 200, body: %{} = body}} -> page_read(body, installation)
      {:ok, answer} -> Api.refusal(answer, installation)
      {:error, _kind, _message, :sent} = unanswered -> HTTP.unanswered_read(unanswered)
      error -> error
    end
  end

  # An https address with a host, as EHOS takes only an https license server, that a terminal
  # prints as it is: the page carries the token and the company's data, which plain http would
  # show on the way.
  defp page_read(%{"url" => url, "expires_at" => expires_at} = body, installation)
       when is_binary(url) do
    if Regex.match?(~r{\Ahttps://[\x21-\x7E]+\z}, url) and host?(url) and time?(expires_at),
      do: {:ok, Map.take(body, ~w(url expires_at))},
      else: Api.unexpected(installation)
  end

  defp page_read(_body, installation), do: Api.unexpected(installation)

  defp host?(url), do: URI.parse(url).host not in [nil, ""]

  # The address is a credential for 10 minutes: it goes to stdout, the only place it is written,
  # and to no program's arguments, which another user of the computer can read.
  defp page_said(page, installation) do
    Output.lines([
      Output.outcome(
        :done,
        "Got the address of a page to ask EmpoweredHouse for an Enterprise license.",
        "Open the address in a browser. It works one time, until " <>
          "#{Output.date(page["expires_at"])}.\nDo not give it to another person: whoever " <>
          "opens it can ask for this installation."
      ),
      "",
      Output.values([{"Address", page["url"]}]),
      "",
      Output.mentioned([
        {:command, Config.command(@look, installation)},
        " shows the state of the request."
      ])
    ])
  end

  defp extent_said(%{"full" => true}),
    do: Output.outcome(:done, "EHOS sends the full report from now on.")

  defp extent_said(%{"full" => false}),
    do:
      Output.outcome(
        :done,
        "EHOS sends only the minimum of the report from now on.",
        "The minimum names the installation, the license and the version of EHOS. In an EHOS " <>
          "newer than 0.45.0, the minimum also names the digest and the commit of the image " <>
          "that runs."
      )

  defp readable(body, installation) do
    {:ok, reading} = reading(body, installation)
    reading
  end

  # An EHOS newer than 0.46.0 says what the refresh did beside the reading; an older one sent the
  # report whenever it answered 200.
  defp refresh_readable(%{"refreshed" => refreshed} = body, installation),
    do:
      Map.put(
        readable(body, installation),
        "refreshed",
        Map.take(refreshed, ~w(registration report))
      )

  defp refresh_readable(body, installation), do: readable(body, installation)

  defp refresh_valid?(body, installation) do
    case reading(body, installation) do
      {:ok, reading} -> refreshed?(body, reading)
      _unexpected -> false
    end
  end

  # The state that `refreshed` names is the registration's in the reading as ehosctl checked it,
  # which has none when EHOS sends no report.
  defp refreshed?(
         %{"refreshed" => %{"registration" => registration, "report" => report}},
         reading
       )
       when report in ["answered", "none"],
       do: is_nil(registration) or registration == get_in(reading, ["registration", "state"])

  defp refreshed?(%{"refreshed" => _malformed}, _reading), do: false
  defp refreshed?(_older, _reading), do: true

  # What the refresh did first, and the state of the registration under it, when it has one.
  defp refreshed_said(%{"refreshed" => %{"report" => "answered"} = refreshed} = reading),
    do:
      Output.outcome(
        :done,
        @answered,
        refreshed["registration"] &&
          Enum.join(registration_now(refreshed["registration"], reading["registration"]), " ")
      )

  defp refreshed_said(%{"refreshed" => %{"registration" => state}} = reading)
       when is_binary(state) do
    [head | explanation] = registration_now(state, reading["registration"])
    Output.outcome(registration_ending(state), head, Enum.join(explanation, " "))
  end

  defp refreshed_said(%{"refreshed" => _nothing}),
    do: Output.outcome(:unchanged, "The license server sent nothing new.")

  defp refreshed_said(_reading), do: Output.outcome(:done, @answered)

  # The sentences of the state of a registration, the first one its outcome.
  defp registration_now("pending", registration),
    do: [
      "The license server has not sent the license for the code " <>
        "#{Refusal.shown(registration["user_code"])} yet.",
      "Enter the code on the license server.",
      "EHOS asks for the license again at the interval that the license server sets."
    ]

  defp registration_now("registered", _registration), do: ["The installation is registered."]
  defp registration_now(state, _registration), do: [registration_ended(state)]

  defp registration_ending("pending"), do: :unchanged
  defp registration_ending("registered"), do: :done
  defp registration_ending(_ended), do: :warning

  # The address and the code each have a line of their own, bold at a terminal, so that a person
  # finds them at once and copies them whole.
  defp code_lines(registration, installation) do
    address = registration["verification_uri_complete"] || registration["verification_uri"]

    Output.lines([
      Output.outcome(
        :done,
        "Started the registration of the installation.",
        "Open the address, sign in and enter the code."
      ),
      "",
      Output.values([
        {"Address", Refusal.shown(address)},
        {"Code", Refusal.shown(registration["user_code"])},
        {"Ends", Output.date(registration["expires_at"])}
      ]),
      "",
      [
        "  ",
        Output.mentioned(
          [
            "Compare the installation identifier on that page with the one that ",
            {:command, Config.command("ehosctl license show", installation)},
            " prints."
          ],
          "Compare the installation identifier on that page with the identifier of this " <>
            "installation."
        )
      ]
    ])
  end

  defp waited(registration, true = _no_wait, json?, opts) do
    lines = code_lines(registration, Keyword.fetch!(opts, :installation))
    if json?, do: Output.aside(lines)
    {:ok, %{text: lines, json: registration}}
  end

  # Under `--json` the code still goes to stderr: without it, nobody can enter the code, and
  # stdout keeps the one JSON document.
  defp waited(registration, _no_wait, json?, opts) do
    Output.aside(code_lines(registration, Keyword.fetch!(opts, :installation)))

    # An empty line sets the wait apart from what a person reads to enter the code.
    if not json? do
      Output.aside("")
      Output.progress("Waiting until someone enters the code on the license server")
    end

    polled(registration["user_code"], Ehosctl.Clock.current().monotonic() + @wait_ms, opts)
  end

  defp polled(code, deadline, opts) do
    clock = Ehosctl.Clock.current()

    if clock.monotonic() > deadline do
      {:error, :failed, again("Nobody entered the code in time.", opts)}
    else
      clock.sleep(@poll_ms)
      read_registration(code, deadline, opts)
    end
  end

  defp read_registration(code, deadline, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, body} <- Api.read(installation, @path, opts),
         {:ok, reading} <- reading(body, installation) do
      ended(reading["registration"], code, reading, {deadline, opts})
    end
  end

  # Another administrator started a registration since: its code is not this one's.
  defp ended(%{"user_code" => other}, code, _reading, {_deadline, opts}) when other != code,
    do:
      {:error, :failed,
       again(
         "Someone started another registration of this installation, so this code no longer " <>
           "counts.",
         opts
       ), %{"code" => "replaced"}}

  defp ended(%{"state" => "pending"}, code, _reading, {deadline, opts}),
    do: polled(code, deadline, opts)

  defp ended(%{"state" => "registered"}, _code, reading, {_deadline, opts}),
    do:
      {:ok,
       %{
         text:
           Output.lines([
             Output.outcome(:done, "The installation is registered."),
             "",
             shown(reading, Keyword.fetch!(opts, :installation))
           ]),
         json: reading
       }}

  defp ended(%{"state" => state}, _code, _reading, {_deadline, opts}),
    do: {:error, :failed, again(registration_ended(state), opts), %{"code" => state}}

  defp ended(nil, _code, _reading, {_deadline, opts}),
    do: Api.unexpected(Keyword.fetch!(opts, :installation))

  defp registration_ended("denied"),
    do: "A person refused the registration on the license server."

  defp registration_ended("expired"), do: "The code ended before someone entered it."

  defp registration_ended(_failed),
    do: "The license server refused the registration, or sent a license that EHOS refused."

  defp again(said, opts),
    do:
      Failure.new(said,
        advice: "To get a new code, run:",
        to_do: [Config.command("ehosctl license register", Keyword.fetch!(opts, :installation))]
      )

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
         |> Map.merge(enterprise(body))
         |> Map.merge(feature_list(body))
         |> Map.merge(warnings(body))
       )}
    else
      Api.unexpected(installation)
    end
  end

  defp reading(_body, installation), do: Api.unexpected(installation)

  defp licenses?(licenses, in_force),
    do: Enum.all?(licenses, &license?/1) and (is_nil(in_force) or license?(in_force))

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

  # An EHOS before eh-os D-247 has no `features`; one after lists each Enterprise feature it knows,
  # with its label and whether the license in force turns it on. A list ehosctl cannot read is
  # read as none, as a field that only informs.
  defp feature_list(%{"features" => features}) when is_list(features) do
    if Enum.all?(features, &feature?/1),
      do: %{"features" => Enum.map(features, &Map.take(&1, ~w(name label on)))},
      else: %{}
  end

  defp feature_list(_body), do: %{}

  defp feature?(%{"name" => name, "label" => label, "on" => on}),
    do: is_binary(name) and is_binary(label) and is_boolean(on)

  defp feature?(_feature), do: false

  # An EHOS before eh-os D-247's warnings has no `enterprise`, `warning` and `lapses`; one after has
  # all three. Each only informs, so a value ehosctl cannot read is left out rather than refused.
  defp warnings(body) do
    %{}
    |> kept("enterprise", body["enterprise"], &ends?/1, ~w(ends_at days_left ended))
    |> kept("warning", body["warning"], &warning?/1, ~w(state date days_left message))
    |> lapses(body["lapses"])
  end

  defp kept(reading, key, value, valid?, fields) do
    if is_map(value) and valid?.(value),
      do: Map.put(reading, key, Map.take(value, fields)),
      else: reading
  end

  defp lapses(reading, lapses) when is_list(lapses) do
    if Enum.all?(lapses, &lapse?/1),
      do: Map.put(reading, "lapses", Enum.map(lapses, &Map.take(&1, ~w(date message)))),
      else: reading
  end

  defp lapses(reading, _lapses), do: reading

  defp ends?(%{"days_left" => days, "ended" => ended} = enterprise)
       when is_integer(days) and is_boolean(ended),
       do: time?(enterprise["ends_at"])

  defp ends?(_enterprise), do: false

  defp warning?(%{"state" => state, "days_left" => days} = warning)
       when state in ["ending", "lapsed"] and is_integer(days),
       do: lapse?(warning)

  defp warning?(_warning), do: false

  defp lapse?(%{"date" => date, "message" => message})
       when is_binary(date) and is_binary(message),
       do: match?({:ok, _date}, Date.from_iso8601(date)) and String.valid?(message)

  defp lapse?(_lapse), do: false

  # An EHOS before Enterprise requests has no `enterprise_request`; one after has it, `null` when the
  # installation has no request. A state outside the protocol's bounds is read as none, as the protocol
  # says: it only informs, and the rest of the reading stays.
  defp enterprise(%{"enterprise_request" => request}),
    do: %{"enterprise_request" => kept_request(request)}

  defp enterprise(_body), do: %{}

  defp kept_request(request) do
    case enterprise_state(request) do
      {:ok, state} -> state
      :error -> nil
    end
  end

  defp enterprise_state(%{"id" => id, "state" => state} = request)
       when is_binary(id) and state in @request_states do
    request = Map.put(request, "terms_agreed", terms_agreed(request))

    if Regex.match?(@request_token, id) and time?(request["asked_at"]) and
         is_boolean(request["terms_agreed"]) and state_fields?(state, request),
       do: {:ok, Map.take(request, @request_fields)},
       else: :error
  end

  defp enterprise_state(_request), do: :error

  # An EHOS before `terms_agreed` says that the terms are agreed by a `license_by`, as the
  # protocol says; a `null` is no `terms_agreed` too.
  defp terms_agreed(%{"terms_agreed" => agreed}) when not is_nil(agreed), do: agreed
  defp terms_agreed(request), do: time?(request["license_by"])

  defp state_fields?("licensed", %{"license" => license}) when is_binary(license),
    do: Regex.match?(@request_token, license)

  defp state_fields?("licensed", _request), do: false

  defp state_fields?("closed", %{"reason" => reason}) when is_binary(reason),
    do: String.valid?(reason) and byte_size(reason) in 1..@max_reason

  defp state_fields?("closed", _request), do: false
  defp state_fields?(_open, _request), do: true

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

  # EHOS's sentence names the console's button that sends a report; ehosctl names its command.
  defp install_refused(%{"error" => "online_not_from_report"}, installation),
    do:
      Failure.new("",
        advice: "To send a report from ehosctl, run:",
        to_do: [Config.command("ehosctl license refresh", installation)]
      )

  defp install_refused(_body, _installation), do: nil

  defp installed(license, look) do
    said =
      "Installed the #{edition(license["edition"])} license for #{Refusal.shown(license["org"])}."

    in_force(license["in_force"], said, look)
  end

  defp in_force(true, said, _look), do: Output.outcome(:done, said, "It is in force.")

  defp in_force(false, said, look),
    do:
      Output.lines([
        Output.outcome(:warning, said, "It is not in force now."),
        Output.next([look])
      ])

  # The installation's license, then what it reports, both aligned as one record; then each
  # license held. The body of the last report is a signed JWT, which a person cannot read, so only
  # `--json` prints it, as `report.last.body`.
  defp shown(reading, installation) do
    Output.lines([
      Output.fields([
        [
          {"Installation identifier", Refusal.shown(reading["identifier"])},
          {"State", state(reading["state"])}
          | in_force_fields(reading["in_force"]) ++
              ends_fields(reading["enterprise"]) ++ feature_fields(reading)
        ],
        online_fields(reading)
      ]),
      warning_lines(reading),
      "",
      table(reading["licenses"]),
      ask_enterprise(reading, installation)
    ])
  end

  # EHOS's sentences, with each control or format character shown as its code. The warning is
  # the first lapse when the warning is about one, so that lapse is not said twice.
  defp warning_lines(reading) do
    warning = reading["warning"]
    lapses = Enum.reject(reading["lapses"] || [], &(warning && &1["date"] == warning["date"]))

    case Enum.reject([warning | lapses], &is_nil/1) do
      [] -> nil
      said -> Output.lines(["" | Enum.map(said, &Refusal.shown(&1["message"]))])
    end
  end

  defp online_fields(%{"report" => report} = reading) do
    [
      {"License server", server(reading["server"])},
      {"Report content", if(report["full"], do: "full", else: "only its minimum")},
      {"Next report", until_report(report["next_at"])}
    ] ++
      registration_field(reading["registration"]) ++
      enterprise_fields(reading) ++ [{"Last report", last_report(report["last"])}]
  end

  defp online_fields(_reading), do: []

  defp enterprise_fields(reading) when not is_map_key(reading, "enterprise_request"), do: []

  defp enterprise_fields(%{"enterprise_request" => nil}),
    do: [{"Enterprise request", "no request"}]

  defp enterprise_fields(%{"enterprise_request" => request}),
    do: [
      {"Enterprise request", request_state(request)},
      {"Asked", Output.date(request["asked_at"])}
      | request_outcome(request)
    ]

  # An installation that reports and has no request that ehosctl can read can ask for one.
  defp ask_enterprise(%{"enterprise_request" => nil}, installation),
    do: Output.next([Config.command("ehosctl license request-enterprise", installation)])

  defp ask_enterprise(_reading, _installation), do: nil

  defp request_state(%{"state" => "waiting"}), do: "waiting for a decision"

  defp request_state(%{"state" => "accepted", "terms_agreed" => true}),
    do: "accepted, the terms are agreed"

  defp request_state(%{"state" => "accepted"}), do: "accepted, the terms are not agreed yet"
  defp request_state(%{"state" => "licensed"}), do: "licensed"
  defp request_state(%{"state" => "closed"}), do: "closed with no license"

  defp request_outcome(%{"state" => "licensed"} = request),
    do: [{"Enterprise license", Refusal.shown(request["license"])}]

  # The issuer's sentence, with each control or format character shown as its code.
  defp request_outcome(%{"state" => "closed"} = request),
    do: [{"Reason", Refusal.shown(request["reason"])}]

  defp request_outcome(_open), do: []

  defp server(nil), do: "not set, so EHOS makes no call to it"
  defp server(server), do: Refusal.shown(server)

  defp until_report(nil), do: "not scheduled"
  defp until_report(at), do: Output.date(at)

  defp registration_field(nil), do: []

  defp registration_field(%{"state" => state, "user_code" => code}),
    do: [{"Registration", "#{state}, code #{Refusal.shown(code)}"}]

  defp last_report(nil), do: "never sent"
  defp last_report(last), do: "#{Output.date(last["sent_at"])}, #{Refusal.shown(last["result"])}"

  defp ends_fields(%{"ended" => false} = enterprise),
    do: [{"Enterprise ends", "#{Output.date(enterprise["ends_at"])}, in #{days(enterprise)}"}]

  defp ends_fields(%{"ended" => true} = enterprise),
    do: [{"Enterprise ended", Output.date(enterprise["ends_at"])}]

  defp ends_fields(_none), do: []

  defp days(%{"days_left" => 1}), do: "1 day"
  defp days(%{"days_left" => days}), do: "#{days} days"

  defp feature_fields(%{"features" => features}),
    do: [{"Enterprise features", feature_states(features)}]

  defp feature_fields(_reading), do: []

  defp feature_states([]), do: "none in this version of EHOS"

  defp feature_states(features),
    do: Enum.map_join(features, ", ", &"#{Refusal.shown(&1["label"])}: #{on(&1["on"])}")

  defp on(true), do: "on"
  defp on(false), do: "off"

  defp in_force_fields(nil), do: []

  defp in_force_fields(license),
    do: [
      {"Organization", Refusal.shown(license["org"])},
      {"Features", features(license["features"])},
      {"Valid until", until(license["expires_at"])},
      {"Report", report(license["report"])}
    ]

  @columns ["EDITION", "FEATURES", "FROM", "UNTIL", "IN FORCE"]

  defp table([]),
    do:
      Output.mentioned(
        [
          "No licenses. A license shows here when an administrator installs one with ",
          {:command, "ehosctl license install"},
          "."
        ],
        "No licenses."
      )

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
    do: "Community: the Enterprise license has ended, and its features add nothing new"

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
