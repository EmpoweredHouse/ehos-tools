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
  the full report or only its minimum. `request-enterprise` has EHOS send a request for an
  Enterprise license, which it signs with the key of the installation (eh-os D-251), and `show`
  says the state of the last request. `--json` prints EHOS's answer, kept to the fields read.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Api
  alias Ehosctl.Config
  alias Ehosctl.ManifestFile
  alias Ehosctl.Output
  alias Ehosctl.Refusal
  alias Ehosctl.Terminal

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
  # The state of an Enterprise request, in the bounds of eh-os `docs/licensing-protocol.md`.
  @request_fields ~w(id state asked_at decide_by license_by license reason)
  @request_states ~w(waiting accepted licensed closed)
  @request_token ~r/\A[A-Za-z0-9._-]{1,128}\z/
  @max_legal_name 200
  # The issuer writes 1000 bytes at most, and EHOS serves each control or format character in it
  # as `<U+XXXX>`, 8 bytes for 1, so the reason EHOS serves can be 8 times longer.
  @max_reason 8_000
  # An address of RFC 5321 in ASCII with no control character or space, as the protocol bounds a
  # contact; the license server checks it again.
  @contact ~r/\A[\x21-\x3F\x41-\x7E]+@[\x21-\x3F\x41-\x7E]+\z/
  @max_contact 254
  @ask_country "Country of registration, as two letters such as PL"
  @ask_contact "Contact email [the email of the registration]"
  # The column of the values in `show`.
  @label_width 25
  # How often `register` reads the registration while it waits.
  @poll_ms 5_000
  # How long `register` waits at most, on this computer's monotonic clock: longer than the hour a
  # code lives at most (eh-os `docs/licensing-protocol.md`), so EHOS, which marks a code past its
  # end as expired, ends the wait first. The workstation's wall clock is not compared with the
  # license server's.
  @wait_ms :timer.minutes(65)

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
            "Ask EmpoweredHouse for an Enterprise license. EHOS sends the request to the license " <>
              "server, signed by the installation. EmpoweredHouse checks the legal name of the " <>
              "company, and promises a decision within 2 days. ehosctl license show shows the " <>
              "state of the request. At a terminal, ehosctl asks for each value that a flag " <>
              "does not give.",
          options: [
            legal_name: [
              long: "--legal-name",
              value_name: "NAME",
              help: "The legal name of the company, 200 bytes at most."
            ],
            country: [
              long: "--country",
              value_name: "CODE",
              help: "The country where the company is registered, as ISO 3166-1, such as PL."
            ],
            contact: [
              long: "--contact",
              value_name: "EMAIL",
              help:
                "The email of the person to contact. If you leave it out, EmpoweredHouse " <>
                  "writes to the email of the registration."
            ]
          ],
          flags:
            Output.json_flag() ++
              [yes: [long: "--yes", help: "Send the request without a question."]]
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
        valid?: &match?({:ok, _reading}, reading(&1, installation)),
        only: &readable(&1, installation),
        look: @look
      ],
      &("EHOS sent the report, and the license server answered.\n\n" <> shown(&1, installation))
    )
  end

  def call([:request_enterprise], parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, request} <- request(parsed.options, Terminal.can_ask?(), opts),
         :ok <- confirmed(request, parsed.flags[:yes]) do
      opts
      |> Api.write(
        {:post, @path <> "/enterprise-request", request},
        [
          status: 201,
          key: nil,
          valid?: &match?({:ok, _state}, enterprise_state(&1)),
          only: &Map.take(&1, @request_fields),
          look: @look,
          refused: &request_refused/1
        ],
        &requested(&1, installation)
      )
      |> with_open(opts)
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

  # The values of the request: from the flags, else typed at a terminal, then checked against the
  # protocol's bounds, so that a value the license server would refuse is not sent.
  defp request(options, ask?, opts) do
    with {:ok, legal_name} <- legal_name(given(options[:legal_name]), ask?, opts),
         {:ok, country} <-
           country(given(options[:country]) || typed(ask?, @ask_country, nil), ask?),
         {:ok, contact} <- contact(given(options[:contact]) || typed(ask?, @ask_contact, nil)) do
      {:ok, maybe_put(%{"legal_name" => legal_name, "country" => country}, "contact", contact)}
    end
  end

  # A flag's value trimmed, as EHOS trims it; one that is blank is not given.
  defp given(nil), do: nil

  defp given(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  # At a terminal, the company that the license in force names is offered as the legal name: the
  # company that the person declared at the registration.
  defp legal_name(nil, true = ask?, opts) do
    with {:ok, declared} <- declared(opts),
         do: checked_legal_name(typed(ask?, "Legal name of the company", declared), ask?)
  end

  defp legal_name(given, ask?, _opts), do: checked_legal_name(given, ask?)

  # A refusal of the reading, or no answer, ends the command before any question: the request
  # needs the same capability and the same installation, so it would fail the same way after the
  # person typed every value. A reading that ehosctl cannot read only offers nothing.
  defp declared(opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, body} <- Api.read(installation, @path, opts),
         do: {:ok, offered(reading(body, installation))}
  end

  defp offered({:ok, reading}), do: printable_org(reading["in_force"])
  defp offered(_unreadable), do: nil

  defp printable_org(%{"org" => org}), do: if(Output.printable?(org), do: org)
  defp printable_org(nil), do: nil

  # A question on stderr, so `--json` keeps stdout to its document; the default is shown in
  # brackets, and is the answer when the person types nothing.
  defp typed(false, _question, _default), do: nil

  defp typed(true, question, default) do
    IO.write(:stderr, question <> brackets(default) <> ": ")
    answer = Terminal.current().gets("")
    if blank?(answer), do: default, else: String.trim(answer)
  end

  defp brackets(nil), do: ""
  defp brackets(default), do: " [" <> default <> "]"

  defp blank?(answer), do: is_nil(answer) or String.trim(answer) == ""

  defp checked_legal_name(name, ask?) when name in [nil, ""],
    do: lacking("the legal name of the company", "--legal-name", ask?)

  defp checked_legal_name(name, _ask?) do
    name = String.trim(name)

    cond do
      byte_size(name) > @max_legal_name ->
        {:error, :invalid,
         "The legal name has more than #{@max_legal_name} bytes. Give a legal name of " <>
           "#{@max_legal_name} bytes or fewer."}

      not Output.printable?(name) ->
        {:error, :invalid,
         "The legal name has a control or format character. Give the legal name as text."}

      true ->
        {:ok, name}
    end
  end

  defp country(code, ask?) when code in [nil, ""],
    do: lacking("the country where the company is registered", "--country", ask?)

  defp country(code, _ask?) do
    code = code |> String.trim() |> String.upcase()

    if Regex.match?(~r/\A[A-Z]{2}\z/, code),
      do: {:ok, code},
      else:
        {:error, :invalid,
         "The country is not two letters. Give the code of ISO 3166-1, such as PL."}
  end

  defp contact(address) when address in [nil, ""], do: {:ok, nil}

  defp contact(address) do
    address = String.trim(address)

    if byte_size(address) <= @max_contact and Regex.match?(@contact, address),
      do: {:ok, address},
      else:
        {:error, :invalid,
         "The contact is not an email address. Give an address such as anna@example.com, or " <>
           "leave out --contact to use the email of the registration."}
  end

  defp lacking(what, flag, true = _asked),
    do:
      {:error, :invalid,
       "The request needs #{what}. Type it when ehosctl asks, or give it with #{flag}."}

  defp lacking(what, flag, false = _asked),
    do:
      {:error, :invalid,
       "The request needs #{what}. Give it with #{flag}, or run the command at a terminal, " <>
         "where ehosctl asks for it."}

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  # Asked only where a person can answer; a command that gives each value as a flag, as in a
  # script, sends the request without a question.
  defp confirmed(_request, true), do: :ok

  defp confirmed(request, _yes) do
    question =
      "Send the request for Enterprise for #{Refusal.shown(request["legal_name"])} " <>
        "(#{request["country"]}) to EmpoweredHouse? EmpoweredHouse checks the legal name, and " <>
        "writes to #{request["contact"] || "the email of the registration"}."

    case Terminal.confirm_at_terminal(question) do
      false -> {:error, :invalid, "You did not confirm, so nothing was sent."}
      _yes_or_nobody_to_ask -> :ok
    end
  end

  defp requested(state, installation) do
    "EHOS sent the request for Enterprise to the license server. EmpoweredHouse decides by " <>
      "#{Output.date(state["decide_by"])}.\n\n" <>
      request_lines(state) <>
      Output.offered([
        {:command, Config.command(@look, installation)},
        " shows the state of the request."
      ])
  end

  # EHOS checks each value as ehosctl does; its refusal names the value, and ehosctl the flag.
  defp request_refused(%{"error" => "invalid_legal_name"}), do: " Check --legal-name."
  defp request_refused(%{"error" => "invalid_country"}), do: " Check --country."
  defp request_refused(%{"error" => "invalid_contact"}), do: " Check --contact."
  # EHOS's sentence is the one every call to the license server gives; ehosctl adds why it holds
  # for a request.
  defp request_refused(%{"error" => "no_report"}),
    do:
      " The state of a request and the Enterprise license come only in the answer to a " <>
        "report, so EHOS sent no request."

  defp request_refused(_body), do: nil

  # EHOS's refusal of a second open request does not carry the open one: EHOS keeps it from the
  # license server's refusal, so the reading shows it, and `--json` keeps it beside the code. If
  # the reading fails, or holds no request that is open (a report answer can replace it between
  # the two calls), EHOS's own sentence stands alone.
  defp with_open({:error, _kind, _message, %{"code" => "request_open"}} = refused, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, body} <- Api.read(installation, @path, opts),
         {:ok, %{"enterprise_request" => %{"state" => state} = open}}
         when state in ["waiting", "accepted"] <- reading(body, installation) do
      {:error, kind, message, fields} = Refusal.added(refused, open_said(open))
      {:error, kind, message, Map.put(fields, "enterprise_request", open)}
    else
      _no_open_request -> refused
    end
  end

  defp with_open(result, _opts), do: result

  defp open_said(%{"state" => "waiting"} = state),
    do:
      " The request of #{Output.date(state["asked_at"])} waits for a decision, which " <>
        "EmpoweredHouse promises by #{Output.date(state["decide_by"])}." <> ask_again()

  defp open_said(%{"license_by" => license_by} = state) when is_binary(license_by),
    do:
      " EmpoweredHouse accepted the request of #{Output.date(state["asked_at"])}, and promises " <>
        "the license by #{Output.date(license_by)}." <> ask_again()

  defp open_said(state),
    do:
      " EmpoweredHouse accepted the request of #{Output.date(state["asked_at"])}, and agrees " <>
        "the terms with the company." <> ask_again()

  defp ask_again, do: " You can ask again when the request is licensed or closed."

  defp extent_said(%{"full" => true}), do: "EHOS sends the full report from now on."

  defp extent_said(%{"full" => false}),
    do:
      "EHOS sends only the minimum of the report from now on. The minimum names the " <>
        "installation, the license and the version of EHOS. In an EHOS newer than 0.45.0, " <>
        "the minimum also names the digest and the commit of the image that runs."

  defp readable(body, installation) do
    {:ok, reading} = reading(body, installation)
    reading
  end

  # The address and the code each have a line of their own, bold at a terminal, so that a person
  # finds them at once and copies them whole.
  defp code_lines(registration, installation) do
    address = registration["verification_uri_complete"] || registration["verification_uri"]

    [
      "Open the address, sign in and enter the code.\n\n",
      Output.values([
        {"Address", Refusal.shown(address)},
        {"Code", Refusal.shown(registration["user_code"])},
        {"Ends", Output.date(registration["expires_at"])}
      ]),
      "\n\n",
      Output.offered(
        [
          "Compare the installation identifier on that page with the one that ",
          {:command, Config.command("ehosctl license show", installation)},
          " prints."
        ],
        "Compare the installation identifier on that page with the identifier of this " <>
          "installation."
      )
    ]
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

    if not json?,
      do: Output.progress("Waiting until someone enters the code on the license server")

    polled(registration["user_code"], Ehosctl.Clock.current().monotonic() + @wait_ms, opts)
  end

  defp polled(code, deadline, opts) do
    clock = Ehosctl.Clock.current()

    if clock.monotonic() > deadline do
      {:error, :failed, "Nobody entered the code in time." <> again(opts)}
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
       "Someone started another registration of this installation, so this code no longer " <>
         "counts." <> again(opts), %{"code" => "replaced"}}

  defp ended(%{"state" => "pending"}, code, _reading, {deadline, opts}),
    do: polled(code, deadline, opts)

  defp ended(%{"state" => "registered"}, _code, reading, {_deadline, opts}),
    do:
      {:ok,
       %{
         text:
           "The installation is registered.\n\n" <>
             shown(reading, Keyword.fetch!(opts, :installation)),
         json: reading
       }}

  defp ended(%{"state" => state}, _code, _reading, {_deadline, opts}),
    do: {:error, :failed, registration_ended(state) <> again(opts), %{"code" => state}}

  defp ended(nil, _code, _reading, {_deadline, opts}),
    do: Api.unexpected(Keyword.fetch!(opts, :installation))

  defp registration_ended("denied"),
    do: "A person refused the registration on the license server."

  defp registration_ended("expired"), do: "The code ended before someone entered it."

  defp registration_ended(_failed),
    do: "The license server refused the registration, or sent a license that EHOS refused."

  defp again(opts),
    do:
      Output.offered([
        " Run ",
        {:command,
         Config.command("ehosctl license register", Keyword.fetch!(opts, :installation))},
        " to get a new code."
      ])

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
         Map.merge(online(body), enterprise(body))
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

  # An EHOS before Enterprise requests has no `enterprise_request`; one after has it, `null` when the
  # installation never asked. A state outside the protocol's bounds is read as none, as the protocol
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
    if Regex.match?(@request_token, id) and time?(request["asked_at"]) and
         time?(request["decide_by"]) and
         (is_nil(request["license_by"]) or time?(request["license_by"])) and
         state_fields?(state, request),
       do: {:ok, Map.take(request, @request_fields)},
       else: :error
  end

  defp enterprise_state(_request), do: :error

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

  defp installed(license, look),
    do:
      "Installed the #{edition(license["edition"])} license for #{Refusal.shown(license["org"])}." <>
        in_force(license["in_force"], look)

  defp in_force(true, _look), do: " It is in force."

  defp in_force(false, look),
    do:
      " It is not in force now." <>
        Output.offered([" ", {:command, look}, " shows the license in force."])

  defp shown(reading, installation) do
    """
    Installation identifier  #{Refusal.shown(reading["identifier"])}
    State                    #{state(reading["state"])}
    """ <>
      in_force_lines(reading["in_force"]) <>
      "\n" <> table(reading["licenses"]) <> online_lines(reading, installation)
  end

  defp online_lines(%{"report" => report} = reading, installation) do
    "\n\n" <>
      """
      License server           #{server(reading["server"])}
      Report content           #{if report["full"], do: "full", else: "only its minimum"}
      Next report              #{until_report(report["next_at"])}
      """ <>
      registration_line(reading["registration"]) <>
      enterprise_lines(reading, installation) <> last_lines(report["last"])
  end

  defp online_lines(_reading, _installation), do: ""

  defp enterprise_lines(reading, _installation)
       when not is_map_key(reading, "enterprise_request"),
       do: ""

  defp enterprise_lines(%{"enterprise_request" => nil}, installation),
    do:
      labelled([
        {"Enterprise request",
         "no request." <>
           Output.offered([
             " Ask for one with ",
             {:command, Config.command("ehosctl license request-enterprise", installation)},
             "."
           ])}
      ])

  defp enterprise_lines(%{"enterprise_request" => request}, _installation),
    do: request_lines(request)

  defp request_lines(request) do
    labelled([
      {"Enterprise request", request_state(request)},
      {"Asked", Output.date(request["asked_at"])}
      | request_dates(request)
    ])
  end

  defp request_state(%{"state" => "waiting"}), do: "waiting for a decision"

  defp request_state(%{"state" => "accepted", "license_by" => at}) when is_binary(at),
    do: "accepted, the terms are agreed"

  defp request_state(%{"state" => "accepted"}), do: "accepted, the terms are not agreed yet"
  defp request_state(%{"state" => "licensed"}), do: "licensed"
  defp request_state(%{"state" => "closed"}), do: "closed with no license"

  defp request_dates(%{"state" => "waiting"} = request),
    do: [{"Decision by", Output.date(request["decide_by"])}]

  defp request_dates(%{"state" => "accepted"} = request),
    do: [{"License by", license_by(request["license_by"])}]

  defp request_dates(%{"state" => "licensed"} = request),
    do: [{"Enterprise license", Refusal.shown(request["license"])}]

  # The issuer's sentence, with each control or format character shown as its code.
  defp request_dates(%{"state" => "closed"} = request),
    do: [{"Reason", Refusal.shown(request["reason"])}]

  defp license_by(nil), do: "set when the terms are agreed"
  defp license_by(at), do: Output.date(at)

  defp labelled(lines),
    do:
      Enum.map_join(lines, fn {label, value} ->
        String.pad_trailing(label, @label_width) <> value <> "\n"
      end)

  defp server(nil), do: "not set, so EHOS makes no call to it"
  defp server(server), do: Refusal.shown(server)

  defp until_report(nil), do: "not scheduled"
  defp until_report(at), do: Output.date(at)

  defp registration_line(nil), do: ""

  defp registration_line(%{"state" => state, "user_code" => code}),
    do: "Registration             #{state}, code #{Refusal.shown(code)}\n"

  defp last_lines(nil), do: "Last report              never sent"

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
