defmodule Ehosctl.Upgrade do
  @moduledoc """
  `ehosctl upgrade`: moves the EHOS on an installation's server to another release, by version
  (eh-os D-79, D-92), through the same install as `ehosctl install` (`Ehosctl.Install.install/4`).

  What runs is read from the cluster, as `install` reads it: the Helm release's last deployed
  revision, never EHOS's API. The target is `--to`, the newest release by default. Before
  anything changes, `upgrade` prints the notes of every release after the one that runs, up to
  the target, as `ehosctl changelog` prints them, and:

    * refuses a lower version unless `--allow-downgrade`, since migrations do not run backwards;
    * changes nothing for the version that runs, which `install` installs again, and warns
      once of the key of second factors and of the pseudonym key of the role `ei`, and again of a
      new key that an earlier run could not name;
    * asks first when a release on the way changes the governance database (`migrates` in its
      `release.json`, or none said), since EHOS keeps no backup of it (eh-os#249), and before any
      downgrade: the question names `ehosctl server backup`, which makes one; `--yes` answers, and with no answer nothing changes.

  An EHOS that `mix ehos.install` installed recorded no version. Its image's digest is matched
  against the releases' images: one that matches runs that release. One that matches none cannot
  be told from a newer build, so it is moved only with `--allow-unrecorded`, after the question,
  and its version is recorded from then on (eh-os#422).

  The console's host stays the one the running revision serves, so an installation made with
  `--host` keeps its address, unless `--host` gives another; one of sslip.io that names another
  address than the server's is refused, so `--host` must move it (eh-os D-124). So do the sign-in limits it was installed with (eh-os D-113), unless
  `--sign-in-absolute` or `--sign-in-idle` give others, checked as `install` checks them, whether
  its promotions need a second person (eh-os D-105), unless `--four-eyes` or `--no-four-eyes` say
  otherwise (ehos-tools#296), whether it runs the role `ei`, unless `--ei` or `--no-ei` say
  otherwise, and the SMTP server it sends mail through (eh-os D-36), unless the
  `--smtp-*` options, `--mail-from` or `--no-mail` say otherwise. The databases outside the
  installation it lists are kept too (eh-os D-170, T-29), and a move to an EHOS before 0.30.0,
  which has none, is refused while it lists one. A move to an EHOS before 0.43.0, which binds no
  sign-in to them to TLS (eh-os D-240), is warned of before the question, and not refused. The
  installation's GitHub App is kept too (eh-os D-222), unless `--github-app` registers another once the move is confirmed, and a move to an
  EHOS before 0.40.0, which has none, is refused while there is one. The registry credential is
  `GHCR_TOKEN`, and the SMTP user's password `SMTP_PASSWORD`, as for `install`.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.EhosRelease
  alias Ehosctl.Failure
  alias Ehosctl.GitHub
  alias Ehosctl.Install
  alias Ehosctl.Refusal

  # The most releases whose notes one run prints, as `ehosctl changelog` does; past them, a
  # release is weighed as one that migrates, unread.
  @max_printed 50
  # The most releases whose images are matched against the one an unrecorded EHOS runs.
  @max_scanned 100

  @impl Ehosctl.Command
  def name, do: :upgrade

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Move EHOS on the server to another release."

  @impl Ehosctl.Command
  def spec do
    [
      about:
        "Move EHOS on the server of an installation to another release, through the tunnel to " <>
          "the server. ehosctl shows the release notes first. Needs GHCR_TOKEN " <>
          "only for private packages, and " <>
          "SMTP_PASSWORD for a user of an SMTP server.",
      options:
        [
          installation: [
            long: "--installation",
            value_name: "NAME",
            help:
              "The installation of the server. By default EHOSCTL_INSTALLATION, else the current " <>
                "installation, else the only server on this computer, else trial."
          ],
          to: [
            long: "--to",
            value_name: "V",
            help: "The release of EHOS to move to. By default the newest release."
          ],
          host: [
            long: "--host",
            value_name: "HOST",
            help:
              "The host of the console. By default the host that EHOS serves now. The address " <>
                "of each application follows it."
          ]
        ] ++
          Install.sign_in_options() ++
          Install.mail_options() ++
          Install.switch_options() ++
          Install.allowed_domains_options() ++
          Install.image_prefix_options() ++
          Install.github_app_options() ++ Install.ingress_options(),
      flags:
        [
          allow_downgrade: [
            long: "--allow-downgrade",
            help:
              "Also move to a lower version. Migrations do not run backwards: the older code " <>
                "meets the database that the newer code left."
          ],
          allow_unrecorded: [
            long: "--allow-unrecorded",
            help:
              "Move an EHOS whose version nobody recorded and whose image matches no release, " <>
                "as `mix ehos.install` can leave it."
          ],
          yes: [long: "--yes", help: "Do not ask for confirmation."]
        ] ++
          Install.four_eyes_flags() ++
          Install.ei_flags() ++
          Install.mail_flags() ++
          Install.switch_flags() ++
          Install.allowed_domains_flags() ++
          Install.image_prefix_flags() ++ Install.github_app_flags() ++ Install.ingress_flags()
    ]
  end

  @doc """
  Upgrades. `opts` as `Ehosctl.Install.call/3`'s. The question is asked of `Ehosctl.Terminal`.
  """
  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    with {:ok, _uncapped} <- Install.ingress_uncapped(parsed),
         {:ok, _prefixes} <- Install.allowed_image_prefixes(parsed, nil),
         {:ok, name} <- Ehosctl.Server.installation(parsed.options[:installation], opts),
         {:ok, installed} <- Install.installed(name, opts),
         :ok <- Install.settled(installed, name, opts),
         :ok <- something_runs(installed, name),
         {:ok, releases} <- GitHub.releases("ehos", opts),
         {:ok, target} <- EhosRelease.chosen(releases, parsed.options[:to]),
         {:ok, described} <- GitHub.release_json(target, opts),
         {:ok, wanted} <- EhosRelease.installable(target, described),
         {:ok, from} <- running(installed, releases, opts),
         :ok <-
           Install.host_kept(parsed.options[:host], installed.host, name, opts, &"give #{&1}"),
         {:ok, kept} <- Install.kept(parsed, installed, name, wanted["version"]),
         {:ok, move} <- move(from, wanted, parsed, name),
         # Nothing moves on the version that runs: its answer names the install that would ask.
         :ok <-
           if(move == :none,
             do: :ok,
             else:
               Install.password_given(
                 kept[:mail],
                 installed.mail,
                 Ehosctl.SystemEnv.current().all(),
                 parsed.flags[:no_mail] == true
               )
           ),
         {:ok, github_app} <-
           Install.github_app_secret(
             kept[:github_app],
             parsed,
             if(move == :none, do: %{}, else: Ehosctl.SystemEnv.current().all())
           ) do
      opts =
        opts
        |> Keyword.merge(kept)
        |> Keyword.put(:github_app, github_app)
        |> Keyword.merge(Install.switch(parsed))

      upgrade(move, from, {target, described, wanted}, releases, installed, name, parsed, opts)
    end
  end

  # The sign-in limits, four eyes, role `ei`, SMTP settings and allowed domains given are named in
  # the command that installs them, rather than dropped.
  defp upgrade(:none, from, _target, _releases, installed, name, parsed, opts) do
    limits =
      parsed
      |> Install.given_sign_in()
      |> Enum.sort()
      |> Enum.map_join(fn {key, value} -> " --sign-in-#{key} #{value}" end)

    four_eyes = parsed |> Install.given_four_eyes() |> Install.four_eyes_argument() |> spaced()
    role = parsed |> Install.given_ei() |> Install.ei_argument() |> spaced()
    mail = Install.mail_arguments(Install.given_mail(parsed))
    mail = if parsed.flags[:no_mail], do: mail <> " --no-mail", else: mail

    domains = domain_arguments(parsed)
    prefixes = prefix_arguments(parsed)
    github_app = github_app_arguments(parsed)
    uncapped = uncapped_arguments(parsed)

    not_applied =
      for {given, what} <- [
            {limits, "the sign-in limits"},
            {four_eyes, "the four-eyes setting"},
            {role, "the setting of the role ei"},
            {mail, "the mail settings"},
            {domains, "the allowed domains"},
            {prefixes, "the image prefixes"},
            {github_app, "the GitHub App"},
            {uncapped, "the uncapped addresses"}
          ],
          given != "",
          do: what

    host =
      if parsed.options[:host],
        do: " --host #{EhosPlatform.Shell.word(parsed.options[:host])}",
        else: ""

    options =
      Enum.join([host, limits, four_eyes, role, mail, domains, prefixes, github_app, uncapped])

    again = "ehosctl install --installation #{name} --version #{from.version}#{options}"

    if not_applied != [],
      do:
        Ehosctl.Output.warn(
          "ehosctl did not apply #{and_list(not_applied)}.",
          "To apply them, install the version that runs again, with the command under Next."
        )

    env = Ehosctl.SystemEnv.current().all()

    if env["SMTP_PASSWORD"] not in [nil, ""],
      do: Ehosctl.Output.warn("ehosctl did not write SMTP_PASSWORD.")

    if env["GITHUB_APP_CLIENT_SECRET"] not in [nil, ""],
      do: Ehosctl.Output.warn("ehosctl did not write GITHUB_APP_CLIENT_SECRET.")

    Ehosctl.RecoveryCheck.warn(name, Install.platform_options(name, opts))

    report = %EhosPlatform.Report{
      outcome: "#{name} runs EHOS #{from.version} already. ehosctl changed nothing.",
      ending: :unchanged,
      # Another machine, or an earlier ehosctl, may have moved it here with no warning.
      secrets: Install.keys_untold(name, installed, opts),
      next: [again]
    }

    {:ok, %{text: Ehosctl.PlatformReport.text(report), json: nil}}
  end

  defp upgrade(move, from, {target, described, wanted}, releases, installed, name, parsed, opts) do
    on_the_way = on_the_way(move, from, wanted, releases)
    read = read(on_the_way, {target, described}, opts)
    host = parsed.options[:host] || installed.host

    # What the move keeps, and the notes on the way, before the question, so it is answered
    # knowing; an empty line sets them apart from the outcome.
    Ehosctl.Output.result(
      %{
        text: [
          Ehosctl.Output.lines([
            Ehosctl.Output.fields([
              {heading(move, from, wanted, name),
               [where(host)] ++
                 signs_in(Keyword.get(opts, :sign_in)) ++
                 approves(Keyword.get(opts, :four_eyes), installed, wanted["version"]) ++
                 [mails(Keyword.get(opts, :mail))] ++
                 role(
                   Install.role_can_run?(installed),
                   Keyword.get(opts, :ei),
                   wanted["version"],
                   host
                 ) ++
                 allows(Keyword.get(opts, :allowed_domains), installed.allowed_domains) ++
                 pulls(
                   parsed,
                   Keyword.get(opts, :allowed_image_prefixes),
                   Keyword.get(opts, :github_app_owner)
                 ) ++
                 keeps(Keyword.get(opts, :moved_image_prefix)) ++
                 Install.owner_not_given_row(
                   Keyword.get(opts, :owner_not_given),
                   wanted["version"]
                 ) ++
                 registers(parsed)}
            ])
            | notes(read)
          ]),
          "\n"
        ],
        json: nil
      },
      false
    )

    # Before the question, so it is answered knowing.
    Install.warn_relay(Keyword.get(opts, :mail))
    Install.warn_left_out(installed)
    Install.warn_unbound(installed, wanted["version"])

    # eh-os D-222: the app is registered once the move is confirmed, so a move not made leaves
    # no app on GitHub.
    asked = question(move, from, wanted, read, name) || Install.unchecked_question(installed)

    with :ok <- Install.confirmed(asked, parsed),
         :ok <- Install.replacing_confirmed(parsed, installed, name) do
      # T-58: under the installation's Lease from the answers on, before GitHub registers an app.
      Ehosctl.InstallLease.held(name, opts, fn lease ->
        upgraded(parsed, installed, {name, host, wanted}, Keyword.put(opts, :lease, lease))
      end)
      # T-64: after the move, which can itself make or change a key.
      |> Ehosctl.RecoveryCheck.compared(name, Install.platform_options(name, opts))
    else
      :not_confirmed -> unchanged()
    end
  end

  defp upgraded(parsed, installed, {name, host, wanted}, opts) do
    # The settings it keeps were read before the question: a change another command made while
    # it waited, such as a prefix removed, would be written back.
    with :ok <- Install.unmoved(installed, name, opts),
         {:ok, registered} <- Install.registered_github_app(parsed, name, host, opts),
         :ok <- Install.unmoved_after_app(installed, name, opts, registered),
         {:ok, done} <- Install.install_with_app(name, wanted, host, opts, registered) do
      Install.warn_failed_before(installed)
      {:ok, done}
    end
  end

  defp unchanged,
    do: {:ok, %{text: Ehosctl.Output.outcome(:unchanged, "ehosctl changed nothing."), json: nil}}

  # eh-os D-237: said before the question, as the list grows by it.
  defp keeps(nil), do: []

  defp keeps(moved),
    do: [
      {"Images",
       "ehosctl keeps #{moved} allowed, which the owner of the GitHub App allowed until now"}
    ]

  # eh-os D-222: said before the question, since GitHub is asked to make an app after it.
  defp registers(parsed) do
    if parsed.flags[:github_app] == true,
      do: [
        {"GitHub App",
         "ehosctl registers a new one on GitHub, in the browser, and EHOS uses it to link " <>
           "GitHub accounts"}
      ],
      else: []
  end

  defp github_app_arguments(parsed) do
    owner =
      case parsed.options[:github_app_owner] do
        nil -> ""
        owner -> " --github-app-owner #{EhosPlatform.Shell.word(owner)}"
      end

    if parsed.flags[:github_app] == true, do: " --github-app" <> owner, else: ""
  end

  # Said before GitHub is asked anything, so it is said offline too.
  defp something_runs(%{running: :none}, name),
    do:
      {:error, :invalid,
       Failure.new("#{name} runs no EHOS to upgrade.",
         advice: "To install EHOS, run:",
         to_do: ["ehosctl install --installation #{name}"]
       )}

  defp something_runs(_installed, _name), do: :ok

  # What runs, as a version and how it is known: recorded by `install` (`:as`, what it recorded),
  # or found by the digest of the image an EHOS that recorded nothing runs; else `nil`, with why,
  # which only --allow-unrecorded moves.
  defp running(%{running: %{"version" => version} = recorded} = installed, releases, opts) do
    case Version.parse(version) do
      {:ok, _version} -> {:ok, %{version: version, recorded?: true, as: recorded}}
      :error -> running(%{installed | running: :unknown}, releases, opts)
    end
  end

  defp running(%{running: :unknown, digest: nil}, _releases, _opts),
    do: {:ok, %{version: nil, recorded?: false, why: :no_digest}}

  defp running(%{running: :unknown, digest: digest}, releases, opts) do
    # Newest first, stopping at the first release whose image it is: the stream is lazy.
    scanned =
      releases
      |> Enum.take(@max_scanned)
      |> Task.async_stream(&{&1, GitHub.release_json(&1, opts)},
        timeout: :infinity,
        max_concurrency: 4
      )
      |> Enum.reduce_while([], fn {:ok, {release, json}}, unread ->
        scan_step(json, release, unread, digest)
      end)

    case scanned do
      {:matched, release} ->
        {:ok, %{version: release.version, recorded?: false}}

      [] ->
        {:ok,
         %{
           version: nil,
           recorded?: false,
           why: if(length(releases) > @max_scanned, do: :not_among_newest, else: :no_match)
         }}

      unread ->
        {release, message} = List.last(unread)
        {:ok, %{version: nil, recorded?: false, why: {:unread, release, message}}}
    end
  end

  defp scan_step({:ok, described}, release, unread, digest) do
    if EhosRelease.image_digest(described) == digest,
      do: {:halt, {:matched, release}},
      else: {:cont, unread}
  end

  defp scan_step({:error, _kind, message}, release, unread, _digest),
    do: {:cont, [{release, message} | unread]}

  # Which way it goes: :up, :down, :none, or :unrecorded, each refused as the flags say.
  defp move(%{version: nil, why: why}, wanted, parsed, name) do
    if parsed.flags.allow_unrecorded,
      do: {:ok, :unrecorded},
      else:
        {:error, :invalid,
         "#{name} runs an EHOS whose version nobody recorded, and #{unmatched(why)}. So " <>
           "ehosctl cannot tell if #{wanted["version"]} is newer: the EHOS that runs can be a " <>
           "build of a later commit. Give --allow-unrecorded to move it to " <>
           "#{wanted["version"]} anyway. ehosctl changed nothing."}
  end

  defp move(%{version: from, recorded?: recorded?} = running, wanted, parsed, name) do
    case Version.compare(wanted["version"], from) do
      :gt ->
        {:ok, :up}

      # An EHOS that recorded nothing is installed from its own release, which records it.
      :eq when not recorded? ->
        {:ok, :up}

      :eq ->
        if Map.take(running.as, ["image", "chart"]) == Map.take(wanted, ["image", "chart"]),
          do: {:ok, :none},
          else:
            {:error, :failed,
             "#{name} runs EHOS #{from} as #{Refusal.shown(running.as["image"])}, from " <>
               "#{Refusal.shown(running.as["chart"])}, but its release now names " <>
               "#{wanted["image"]}, from #{wanted["chart"]}. Nobody changes a release after it " <>
               "is published. Find out who changed it before you install anything from it. " <>
               "ehosctl changed nothing."}

      :lt ->
        if parsed.flags.allow_downgrade,
          do: {:ok, :down},
          else:
            {:error, :invalid,
             "#{name} runs EHOS #{from}, and #{wanted["version"]} is older. Migrations do not " <>
               "run backwards, so the code of #{wanted["version"]} meets the database that " <>
               "#{from} left. Give --allow-downgrade to move down anyway. ehosctl changed nothing."}
    end
  end

  defp unmatched({:unread, release, message}),
    do:
      "ehosctl could not read each release to find the release of its image " <>
        "(#{release.tag}: #{message})"

  defp unmatched(:no_digest), do: "ehosctl could not read the digest of its image"
  defp unmatched(:no_match), do: "its image is in no release"

  defp unmatched(:not_among_newest),
    do: "its image is in none of the newest #{@max_scanned} releases"

  # The releases whose notes are printed and whose migrations are weighed, newest first: those
  # after the one that runs up to the target; going down, those whose migrations stay behind.
  defp on_the_way(:unrecorded, _from, wanted, releases),
    do: Enum.filter(releases, &(&1.version == wanted["version"]))

  defp on_the_way(:up, %{version: from}, wanted, releases),
    do: Enum.filter(releases, &between?(&1.version, from, wanted["version"]))

  defp on_the_way(:down, %{version: from}, wanted, releases),
    do: Enum.filter(releases, &between?(&1.version, wanted["version"], from))

  defp between?(version, low, high),
    do: Version.compare(version, low) == :gt and Version.compare(version, high) != :gt

  # Each release's `release.json` and notes, newest first, for the first @max_printed: one
  # further on is `:left_out`, read for neither, and weighed as one that migrates. The target's
  # `release.json` is the one already read.
  defp read(releases, {target, described}, opts) do
    {read, left_out} = Enum.split(releases, @max_printed)

    read =
      read
      |> Task.async_stream(
        fn release ->
          json =
            if release.tag == target.tag,
              do: {:ok, described},
              else: GitHub.release_json(release, opts)

          {release, json, GitHub.notes(release, opts)}
        end,
        timeout: :infinity,
        max_concurrency: 4
      )
      |> Enum.map(fn {:ok, read} -> read end)

    read ++ for(release <- left_out, do: {release, :left_out, nil})
  end

  # Where the console will be: where it is now, as the running revision serves it.
  defp where(nil),
    do:
      {"Console",
       "ehos.<address>.sslip.io, from the address of the tunnel: ehosctl could not read the " <>
         "address from the cluster"}

  defp where(host), do: {"Console", "https://#{host}"}

  # eh-os D-113: the limits it will run with, when they are not the chart's.
  defp signs_in(nil), do: []

  defp signs_in(limits),
    do: [
      {"Sign-in",
       "lasts #{Map.get(limits, "absolute", "12h")}, and #{Map.get(limits, "idle", "1h")} " <>
         "when the person does not use it"}
    ]

  # eh-os D-105: said when four eyes is off, by a value given or, left to a chart that keeps what
  # runs (D-128), as the server runs (ehos-tools#350).
  defp approves(false, _installed, _version), do: without_second_person()

  defp approves(nil, %{four_eyes_runs: false}, version) do
    if Install.four_eyes_kept?(version), do: without_second_person(), else: []
  end

  defp approves(_on, _installed, _version), do: []

  defp without_second_person,
    do: [
      {"Approval",
       "the person who deployed or asked for a promotion approves it, without a second person"}
    ]

  # The role `ei`, where it can run now or runs after the move: `then` as the chart of `version` is
  # given it, nil also for an EHOS that has no such role. One that is on now does not have to run:
  # the change that turned it on can have failed, or this EHOS can lack the role.
  defp role(true, true, _version, host),
    do: [{"Role ei", "runs after the move, at #{role_address(host)}"}]

  defp role(false, true, _version, host), do: [{"Role ei", "starts, at #{role_address(host)}"}]

  defp role(true, false, _version, _host),
    do: [{"Role ei", "stops: no recipient can read. " <> role_leaves()}]

  defp role(true, nil, version, _host),
    do: [{"Role ei", "stops: EHOS #{version} has no such role. " <> role_leaves()}]

  defp role(false, _then, _version, _host), do: []

  defp role_address(nil), do: "https://ei.<host of the console>/"
  defp role_address(host), do: "https://ei.#{host}/"

  defp role_leaves, do: "The recipients, their keys and the pseudonym key stay"

  defp and_list([only]), do: only
  defp and_list([first, second]), do: "#{first} and #{second}"
  defp and_list([first | rest]), do: "#{first}, #{and_list(rest)}"

  # A flag as it follows a command, after a space; nothing for one not given.
  defp spaced(""), do: ""
  defp spaced(flag), do: " " <> flag

  defp domain_arguments(parsed) do
    given =
      Enum.map_join(
        parsed.options[:allowed_domain] || [],
        &" --allowed-domain #{EhosPlatform.Shell.word(&1)}"
      )

    given <> no_domains(parsed.flags[:no_allowed_domains])
  end

  defp prefix_arguments(parsed) do
    given =
      Enum.map_join(
        parsed.options[:allowed_image_prefix] || [],
        &" --allowed-image-prefix #{EhosPlatform.Shell.word(&1)}"
      )

    removed =
      Enum.map_join(
        parsed.options[:remove_allowed_image_prefix] || [],
        &" --remove-allowed-image-prefix #{EhosPlatform.Shell.word(&1)}"
      )

    if parsed.flags[:no_allowed_image_prefixes],
      do: given <> removed <> " --no-allowed-image-prefixes",
      else: given <> removed
  end

  defp uncapped_arguments(parsed) do
    given =
      Enum.map_join(
        parsed.options[:ingress_uncapped] || [],
        &" --ingress-uncapped #{EhosPlatform.Shell.word(&1)}"
      )

    if parsed.flags[:no_ingress_uncapped], do: given <> " --no-ingress-uncapped", else: given
  end

  defp no_domains(true), do: " --no-allowed-domains"
  defp no_domains(_not_given), do: ""

  # Said when the options change the list, which they replace as a whole (ehos-tools#902).
  defp allows(same, same), do: []
  defp allows(nil, _running), do: []

  defp allows([], _running),
    do: [{"Domains", "none: a person can map no domain of your company"}]

  defp allows(domains, _running),
    do: [
      {"Domains",
       "#{and_list(Enum.map(domains, &Refusal.shown/1))}, and the names under them, and no " <>
         "other domain"}
    ]

  # eh-os D-55: said when the options give or change the list, with the prefix of the GitHub
  # App's owner, which the chart adds (eh-os D-237).
  defp pulls(parsed, prefixes, owner) do
    allowed =
      Enum.uniq(EhosPlatform.ImagePrefixes.with_ehos(prefixes) ++ owner_prefixes(owner))

    if (parsed.options[:allowed_image_prefix] || []) != [] or
         (parsed.options[:remove_allowed_image_prefix] || []) != [] or
         parsed.flags[:no_allowed_image_prefixes] == true,
       do: [
         {"Images",
          "from #{and_list(Enum.map(allowed, &Refusal.shown/1))}, and from no other prefix"}
       ],
       else: []
  end

  defp owner_prefixes(nil), do: []
  defp owner_prefixes(owner), do: [EhosPlatform.ImagePrefixes.owner(owner)]

  defp mails(nil), do: {"Mail", "none: EHOS sends no mail"}

  defp mails(%{"from" => from, "smtp" => smtp}),
    do:
      {"Mail",
       "from #{Refusal.shown(from)} through #{Refusal.shown(smtp["host"])}:#{smtp["port"]}" <>
         if(smtp["username"], do: " as #{Refusal.shown(smtp["username"])}", else: "")}

  defp heading(:up, %{version: same, recorded?: false}, %{"version" => same}, name),
    do:
      "#{name} runs EHOS #{same}, by the digest of its image, but nothing recorded its " <>
        "version. ehosctl installs it again from its release, which records the version."

  defp heading(:up, %{version: from, recorded?: recorded?}, wanted, name),
    do:
      "#{name} runs EHOS #{from}#{if recorded?, do: "", else: ", by the digest of its image"}. " <>
        "ehosctl moves it to #{wanted["version"]}."

  defp heading(:down, %{version: from}, wanted, name),
    do: "#{name} runs EHOS #{from}. ehosctl moves it down to #{wanted["version"]}."

  defp heading(:unrecorded, _from, wanted, name),
    do:
      "#{name} runs an EHOS whose version nobody recorded. ehosctl moves it to " <>
        "#{wanted["version"]}."

  defp notes([]), do: []

  defp notes(read) do
    printed = for {release, _described, notes} <- read, notes != nil, do: {release, notes}

    left_out =
      case length(read) - length(printed) do
        0 -> nil
        1 -> "ehosctl leaves out 1 older release."
        n -> "ehosctl leaves out #{n} older releases."
      end

    ["", Ehosctl.ReleaseNotes.framed("ehos", printed)] ++
      if left_out,
        do: [
          "",
          left_out <>
            " The notes are at https://github.com/#{GitHub.repository("ehos")}/releases."
        ],
        else: []
  end

  # The question before a change that cannot be taken back, or nil when there is none: the
  # database is changed, or may be, and EHOS keeps no backup of it (eh-os#249).
  defp question(:down, %{version: from}, wanted, _read, name),
    do:
      "EHOS #{wanted["version"]} will run on the governance database as #{from} left it, and " <>
        "possibly cannot read it. " <> backup(name) <> " Move down to #{wanted["version"]}?"

  defp question(:unrecorded, _from, wanted, _read, name),
    do:
      "The move to #{wanted["version"]} can change the governance database. After a change, " <>
        "you cannot go back. " <> backup(name) <> " Continue?"

  defp question(:up, _from, wanted, read, name) do
    migrating =
      for {release, {:ok, described}, _notes} <- read,
          not match?(%{"migrates" => false}, described),
          do: release.version

    unread = for {release, {:error, _kind, _message}, _notes} <- read, do: release.version
    left_out = Enum.count(read, &match?({_release, :left_out, _notes}, &1))

    case migrations_said(migrating, unread, left_out) do
      [] ->
        nil

      [first | rest] ->
        Enum.map_join([first | rest], "", &(&1 <> ". ")) <>
          "After a change, you cannot go back. " <>
          backup(name) <> " Move to #{wanted["version"]}?"
    end
  end

  # It promises no way back: no command of ehosctl loads a copy yet (ehos-tools#1795).
  defp backup(name),
    do:
      Ehosctl.Output.mentioned(
        [
          "EHOS keeps no backup of that database. To write a copy of it first, answer no and run ",
          {:command, "ehosctl server backup --installation #{EhosPlatform.Shell.word(name)}"},
          ". No ehosctl command puts a copy back."
        ],
        "EHOS keeps no backup of that database. To write a copy of it first, answer no and run " <>
          "ehosctl server backup. No ehosctl command puts a copy back."
      )

  defp migrations_said(migrating, unread, left_out) do
    Enum.reject(
      [
        migrating != [] &&
          "EHOS #{Enum.join(Enum.reverse(migrating), ", ")} changes the governance " <>
            "database, or does not say if it does",
        unread != [] &&
          "ehosctl could not read the release.json of EHOS " <>
            "#{Enum.join(Enum.reverse(unread), ", ")} to see if it changes the governance " <>
            "database",
        left_out > 0 &&
          "ehosctl did not read #{left_out} older release#{if left_out > 1, do: "s"} on the " <>
            "way, which can change the governance database"
      ],
      &(&1 == false)
    )
  end
end
