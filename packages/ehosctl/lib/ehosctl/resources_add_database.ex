defmodule Ehosctl.ResourcesAddDatabase do
  @moduledoc """
  `ehosctl resources add-database NAME`: lists a PostgreSQL database outside the installation,
  such as one on Cloud SQL or RDS, as a resource that environments can bind (eh-os D-170, T-29).
  It runs under `ehosctl resources` (`c:Ehosctl.Command.mounted/0`), on the platform plane:
  through the kubeconfig `ehosctl server tunnel` wrote, never through EHOS's API.

  The list lives in the Helm release alone, as the other settings `install` and `upgrade` keep.
  The command runs in this order, and writes nothing before step 7:

    1. It checks each field as the chart does (`EhosPlatform.ExternalDatabases.check/1`), and
       reads the managing role's password from `--password-file`: a file, or `-`, standard input
       from a pipe or a file, never a terminal (`Ehosctl.SecretInput`). The password is never an
       argument. With `-`, standard input is the pipe, so it cannot ask, and needs `--yes`.
    2. It reads what runs (`Ehosctl.Install.installed/2`), and refuses when nothing runs, when
       the EHOS that runs is before `Ehosctl.Install.external_since/0`, or when it lists the name
       already: changing or removing an entry is not this command's. It refuses
       `--channel-binding` on an EHOS before `Ehosctl.Install.channel_binding_since/0`, which
       binds no sign-in to a database outside the installation (eh-os D-240).
    3. It reads the release of the version that runs from GitHub (`Ehosctl.EhosRelease`), and
       refuses, as `install` does, when what runs is not that published release's image and chart.
    4. It renders the chart that runs with the list and the new entry
       (`EhosPlatform.Install.render_running/1`), so the chart's own refusals come first, and
       prints what it adds, without the password. The render uses the release's own values: a
       refusal that only the values the install rebuilds cause shows at step 7, possibly after
       the Secret is written, and a run again replaces that Secret.
    5. It asks before it writes, unless `--yes`, and reads the release's deployed revision again:
       one that moved since step 2, as when another command installed, is refused.
    6. It reads the Secret `ehos-external-<name>` in `ehos-data`
       (`EhosPlatform.Install.external_secret_held/2`), and refuses one it did not make for the
       same database.
    7. It installs the version that runs again, as `upgrade` does (`Ehosctl.Install.install/4`),
       with every other setting kept from what runs (`Ehosctl.Install.kept/3`). The platform
       writes the managing role into that Secret after its read of the release before the
       cluster changes (`EhosPlatform.Install.write_external_secret/5`), at the version step 6
       read: it makes one, or replaces the one step 6 read.
    8. It reads that Secret again. Another run for the same database, started at the same time,
       can replace it after this run wrote it and then be refused at its own last read of the
       release: the release would then go with this run's entry and the other run's password.
       So a Secret of its own at another version, while the release lists this run's entry, is
       written again with this run's managing role. Each of these the outcome says.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.EhosRelease
  alias Ehosctl.ExternalDatabaseList
  alias Ehosctl.Failure
  alias Ehosctl.Install
  alias Ehosctl.Output
  alias Ehosctl.Refusal
  alias Ehosctl.SecretInput
  alias EhosPlatform.ExternalDatabases
  alias EhosPlatform.Shell

  # The most bytes of a password that is read; PostgreSQL takes far fewer.
  @max_password 4_096
  # The most bytes of the CA's file that is read.
  @max_ca 1_048_576

  @impl Ehosctl.Command
  def name, do: :"add-database"

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Add a database outside the installation as a resource."

  @impl Ehosctl.Command
  def spec do
    [
      about:
        "Add a PostgreSQL database outside the installation, such as one on Cloud SQL or RDS, " <>
          "as a resource that environments can bind. ehosctl shows what it adds, writes the " <>
          "managing role into a Secret on the server, and installs the version of EHOS that " <>
          "runs again from its release, through the tunnel to the server. Needs GHCR_TOKEN. " <>
          "EHOS 0.30.0 and 0.31.0 take the database only with " <>
          "dataResources.externalUnderDevelopment, to develop EHOS: keep a client's data there " <>
          "only with a later EHOS.",
      args: [
        name: [
          value_name: "NAME",
          required: true,
          help:
            "The name of the resource. Format: lowercase letters, digits and -, starting with " <>
              "a letter, at most 50 characters."
        ]
      ],
      options: [
        installation: [
          long: "--installation",
          value_name: "NAME",
          help:
            "The installation of the server. By default EHOSCTL_INSTALLATION, else the current " <>
              "installation, else the only server on this computer, else trial."
        ],
        host: [
          long: "--host",
          value_name: "HOST",
          required: true,
          help:
            "The DNS name of the database server, as its certificate writes it. Format: " <>
              "lowercase, such as db.example.com, not an address. Give the trailing dot when " <>
              "the certificate has one, as Cloud SQL's has."
        ],
        port: [
          long: "--port",
          value_name: "PORT",
          parser: :integer,
          default: 5432,
          help: "The port of the database server."
        ],
        database: [
          long: "--database",
          value_name: "DATABASE",
          required: true,
          help: "The database on the server that EHOS gets. Format: a lowercase PostgreSQL name."
        ],
        version: [
          long: "--version",
          value_name: "MAJOR",
          parser: :integer,
          required: true,
          help: "The major version of PostgreSQL on the server, 16 or later, such as 17."
        ],
        ca_file: [
          long: "--ca-file",
          value_name: "PATH",
          required: true,
          help: "A file with the certificates, in PEM, that signed the certificate of the server."
        ],
        address_range: [
          long: "--address-range",
          value_name: "CIDR",
          multiple: true,
          required: true,
          help:
            "An IPv4 range that the database answers from, such as 10.20.0.0/24. Give it once " <>
              "for each range. Each is /20 or narrower."
        ],
        username: [
          long: "--username",
          value_name: "ROLE",
          required: true,
          help: "The managing role that EHOS signs in as. It must not be a superuser."
        ],
        administrator_role: [
          long: "--administrator-role",
          value_name: "ROLE",
          help:
            "Your own role on the server. EHOS lets it grant the groups of each schema. " <>
              "Optional."
        ],
        channel_binding: [
          long: "--channel-binding",
          value_name: "VALUE",
          help:
            "How EHOS binds the sign-in to the TLS connection: require, prefer or disable. " <>
              "If not given, require. Give prefer for a server that cannot bind, and disable behind " <>
              "a proxy that ends TLS."
        ],
        password_file: [
          long: "--password-file",
          value_name: "PATH",
          required: true,
          help:
            "A file that holds the password of the managing role, or - to read it from " <>
              "standard input, from a pipe or a file. ehosctl never reads it from a terminal. " <>
              "With -, give --yes too."
        ]
      ],
      flags: [yes: [long: "--yes", help: "Do not ask for confirmation."]]
    ]
  end

  @doc """
  Adds the database. `opts` as `Ehosctl.Install.call/3`'s: `:install` is the module that does the
  platform's work, `EhosPlatform.Install` by default.
  """
  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    with {:ok, name} <- Ehosctl.Server.installation(parsed.options[:installation], opts),
         :ok <- answerable(parsed),
         {:ok, ca} <- ca(parsed.options.ca_file),
         entry = entry(parsed, ca),
         :ok <- checked(entry),
         :ok <- username_checked(parsed.options.username),
         {:ok, password} <- password(parsed, name),
         {:ok, installed} <- Install.installed(name, opts),
         :ok <- Install.settled(installed, name, opts),
         {:ok, version} <- running_version(installed.running, name),
         :ok <- channel_binding_taken(entry, version, name),
         :ok <- not_listed(installed.external_databases, entry["name"], name),
         {:ok, release, described} <- EhosRelease.find(version, opts),
         {:ok, wanted} <- EhosRelease.installable(release, described),
         :ok <- Install.may_install(installed.running, wanted, name),
         :ok <-
           Install.host_kept(
             nil,
             installed.host,
             name,
             opts,
             &ExternalDatabaseList.upgrade_first(name, &1)
           ),
         :ok <- ExternalDatabaseList.readable_mail(installed.mail, name, version),
         listed = (installed.external_databases || []) ++ [entry],
         {:ok, kept} <-
           Install.kept(parsed, %{installed | external_databases: listed}, version),
         env = Ehosctl.SystemEnv.current().all(),
         # The mail is kept as it runs, so no refusal names an SMTP option it does not take, and
         # a stray SMTP_PASSWORD is neither refused nor written.
         :ok <- Install.password_given(kept[:mail], installed.mail, env, true),
         :ok <-
           ExternalDatabaseList.rendered(name, listed, installed, env, opts, "the database"),
         :ok <-
           ExternalDatabaseList.previewed(preview(entry, name, wanted), installed, kept[:mail]),
         :ok <- asked(entry, name, version, parsed),
         :ok <- Install.unmoved(installed, name, opts),
         # A Secret of another's is refused before anything changes; this one is written by the
         # platform after its last read of the release before the cluster changes, at the version
         # read here: refused later, it would be left beside another command's entry.
         {:ok, held} <- secret_held(name, entry, opts),
         ref = make_ref(),
         role = fn ->
           secret_written(name, entry, {parsed.options.username, password, held}, ref, opts)
         end,
         {:ok, done} <-
           Install.install(
             name,
             wanted,
             installed.host,
             opts
             |> Keyword.merge(kept)
             |> Keyword.put(:keep_smtp_password, true)
             |> Keyword.put(:secrets_written, role)
           ) do
      # The platform runs `role` in this process, and an install never ends without it.
      written =
        receive do
          {^ref, written} -> written
        after
          0 -> raise "the install ended without writing the managing role's Secret"
        end

      Install.warn_failed_before(installed)
      {made, secret_version} = written
      credentials = {parsed.options.username, password}
      sent = List.last(kept[:external_databases])

      secret = %EhosPlatform.Secret{
        kind: :external_database_role,
        place: "#{ExternalDatabases.namespace()}/#{entry["managingRoleSecret"]}",
        read_from: read_from(parsed.options.password_file)
      }

      rewritten = still_written(name, sent, credentials, secret_version, opts)
      added = added(entry["name"], name, made, secret, rewritten)
      {:ok, %{done | text: Output.lines([added, "", done.text])}}
    end
  end

  # With `--password-file -`, standard input is the pipe that holds the password, so nobody can
  # answer the question there.
  defp answerable(%{options: %{password_file: "-"}, flags: flags}) do
    if flags[:yes] == true,
      do: :ok,
      else:
        {:error, :invalid,
         "With --password-file -, standard input holds the password, so ehosctl cannot ask " <>
           "before it writes. Give --yes to write without a question, or give the password in " <>
           "a file. ehosctl changed nothing."}
  end

  # Any other standard input that is not a terminal cannot answer either: a pipe read as
  # `--password-file /dev/stdin` is empty by the time the question comes.
  defp answerable(parsed), do: ExternalDatabaseList.answerable(parsed)

  # After the preview and every warning, so the question is answered knowing.
  defp asked(entry, name, version, parsed) do
    question =
      "Write the Secret #{ExternalDatabases.namespace()}/#{entry["managingRoleSecret"]} and " <>
        "install EHOS #{version} on #{name} again?"

    case Install.confirmed(question, parsed) do
      :ok -> :ok
      :not_confirmed -> {:ok, %{text: "ehosctl changed nothing.", json: nil}}
    end
  end

  # The CA as the file holds it, bounded, so a device or a huge file is refused.
  defp ca(path) do
    texts = %{
      subject: "The file of --ca-file",
      of: "the CA",
      most: "the most that ehosctl reads",
      nothing: "ehosctl changed nothing.",
      from: "Give --ca-file with a file.",
      advice: nil,
      to_do: []
    }

    with {:ok, pem} <- SecretInput.read(path, @max_ca, texts) do
      if String.valid?(pem),
        do: {:ok, pem},
        else:
          {:error, :invalid,
           "The file of --ca-file is not text. Give the certificates in PEM. " <>
             "ehosctl changed nothing."}
    end
  end

  # The entry as the chart lists it, the Secret named by ehosctl and never by the person.
  defp entry(parsed, ca) do
    name = parsed.args.name

    %{
      "name" => name,
      "version" => parsed.options.version,
      "host" => parsed.options.host,
      "port" => parsed.options.port,
      "database" => parsed.options.database,
      "ca" => ca,
      "addressRanges" => parsed.options.address_range,
      "managingRoleSecret" => ExternalDatabases.secret_name(name)
    }
    |> maybe_put("administratorRole", parsed.options[:administrator_role])
    |> maybe_put("channelBinding", parsed.options[:channel_binding])
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp checked(entry) do
    case ExternalDatabases.check(entry) do
      :ok ->
        :ok

      {:error, field, rule} ->
        {:error, :invalid,
         "#{subject(field)} #{rule}#{refused_value(field, entry[field])}. ehosctl changed nothing."}
    end
  end

  # A role's name as PostgreSQL takes one, at most 63 bytes, and nothing a terminal acts on.
  defp username_checked(username) do
    if byte_size(username) in 1..63 and username =~ ~r/\A[!-~]+\z/,
      do: :ok,
      else:
        {:error, :invalid,
         "--username must be the name of a role, of at most 63 characters of printable ASCII " <>
           "without spaces, and #{Refusal.shown(username)} is not. ehosctl changed nothing."}
  end

  defp subject("name"), do: "NAME"
  defp subject("version"), do: "--version"
  defp subject("host"), do: "--host"
  defp subject("port"), do: "--port"
  defp subject("database"), do: "--database"
  defp subject("ca"), do: "The file of --ca-file"
  defp subject("addressRanges"), do: "Each --address-range"
  defp subject("managingRoleSecret"), do: "The Secret of the managing role"
  defp subject("administratorRole"), do: "--administrator-role"
  defp subject("channelBinding"), do: "--channel-binding"

  # The command the person ran, with the password on standard input, which needs --yes.
  defp again(%{args: args, options: options}, installation) do
    ranges = Enum.map_join(options.address_range, &" --address-range #{Shell.word(&1)}")

    role =
      if options[:administrator_role],
        do: " --administrator-role #{Shell.word(options.administrator_role)}",
        else: ""

    binding =
      if options[:channel_binding],
        do: " --channel-binding #{Shell.word(options.channel_binding)}",
        else: ""

    "ehosctl resources add-database #{Shell.word(args.name)} " <>
      "--installation #{Shell.word(installation)} --host #{Shell.word(options.host)} " <>
      "--port #{options.port} --database #{Shell.word(options.database)} " <>
      "--version #{options.version} --ca-file #{Shell.word(options.ca_file)}#{ranges} " <>
      "--username #{Shell.word(options.username)}#{role}#{binding} --password-file - --yes"
  end

  # The value refused, where the rule does not name it already.
  defp refused_value(field, _value) when field in ["ca", "addressRanges"], do: ""

  defp refused_value(_field, value) when is_binary(value),
    do: ", and #{Refusal.shown(value)} is not"

  defp refused_value(_field, value), do: ", and #{inspect(value)} is not"

  defp password(parsed, installation) do
    path = parsed.options.password_file

    {advice, to_do} =
      SecretInput.hidden(
        again(parsed, installation),
        {"Password: ", "--password-file"},
        Ehosctl.SystemEnv.current().get("SHELL")
      )

    texts = %{
      subject: "The password",
      of: "the password",
      most: "the most that ehosctl reads",
      nothing: "ehosctl changed nothing.",
      from:
        "Give --password-file with a file, or --password-file - with a pipe. With " <>
          "--password-file -, ehosctl cannot ask before it writes, so it needs --yes.",
      advice: advice,
      to_do: to_do
    }

    source = if path == "-", do: :stdin, else: path

    with {:ok, read} <- SecretInput.read(source, @max_password, texts) do
      password = SecretInput.chomp(read)

      cond do
        password == "" ->
          {:error, :invalid, "The password is empty. ehosctl changed nothing."}

        not String.valid?(password) or String.contains?(password, ["\n", "\r", <<0>>]) ->
          {:error, :invalid,
           "The password is not one line of UTF-8 text. ehosctl changed nothing."}

        true ->
          {:ok, password}
      end
    end
  end

  # The version that runs, which is installed again from its published release.
  defp running_version(:none, name),
    do:
      {:error, :invalid,
       Failure.new("ehosctl changed nothing.",
         reason: "#{name} runs no EHOS, so it has no list of resources.",
         advice: "Install EHOS first:",
         to_do: ["ehosctl install --installation #{name}"]
       )}

  defp running_version(%{"version" => version}, name) do
    if Install.external_databases?(version),
      do: {:ok, version},
      else:
        {:error, :invalid,
         Failure.new("ehosctl changed nothing.",
           reason:
             "#{name} runs EHOS #{Refusal.shown(version)}, which cannot use a database " <>
               "outside the installation. Databases outside the installation start in " <>
               "#{Install.external_since()}.",
           advice: "Upgrade EHOS first:",
           to_do: ["ehosctl upgrade --installation #{name}"]
         )}
  end

  defp running_version(_unrecorded, name),
    do:
      {:error, :invalid,
       Failure.new("ehosctl changed nothing.",
         reason: "#{name} runs an EHOS whose version ehosctl cannot read from the cluster.",
         advice: "Upgrade it to a release first:",
         to_do: ["ehosctl upgrade --installation #{name}"]
       )}

  # An EHOS before it binds no sign-in to a database outside: even require, asked for, would not
  # be held.
  defp channel_binding_taken(%{"channelBinding" => _binding}, version, name) do
    if Install.channel_binding?(version),
      do: :ok,
      else:
        {:error, :invalid,
         Failure.new("ehosctl changed nothing.",
           reason:
             "#{name} runs EHOS #{Refusal.shown(version)}, which does not take " <>
               "--channel-binding. It starts in #{Install.channel_binding_since()}.",
           advice: "Upgrade EHOS first, or add the database without --channel-binding:",
           to_do: ["ehosctl upgrade --installation #{name}"]
         )}
  end

  defp channel_binding_taken(_entry, _version, _name), do: :ok

  defp not_listed(listed, database, name) do
    if Enum.any?(listed || [], &(&1["name"] == database)),
      do:
        {:error, :invalid,
         Failure.new("ehosctl changed nothing.",
           reason:
             "#{name} lists the database #{Refusal.shown(database)} already. This command " <>
               "only adds a database.",
           advice: "To take it out of the list, run:",
           to_do: [
             "ehosctl resources remove-database #{Shell.word(database)} " <>
               "--installation #{Shell.word(name)}"
           ]
         )},
      else: :ok
  end

  defp secret_held(name, entry, opts) do
    platform = Keyword.get(opts, :install, EhosPlatform.Install)

    case platform.external_secret_held(Install.platform_options(name, opts), entry["name"]) do
      {:ok, held} -> {:ok, held}
      {:error, message} -> {:error, :failed, Ehosctl.PlatformReport.failure(message)}
    end
  end

  defp secret_written(name, entry, {username, password, held}, ref, opts) do
    platform = Keyword.get(opts, :install, EhosPlatform.Install)

    with {:ok, written} <-
           platform.write_external_secret(
             Install.platform_options(name, opts) ++
               [progress: &Ehosctl.PlatformReport.progress/1],
             entry["name"],
             username,
             password,
             held
           ) do
      # What it did, for the outcome once the install ends.
      send(self(), {ref, written})
      :ok
    end
  end

  # ehos-tools#1674: what it wrote is there at the version Kubernetes gave it, or another run
  # replaced it. Written again only while the release lists this run's entry, which then goes
  # with this run's managing role; a release that lists another's goes with the Secret as it is.
  defp still_written(name, entry, credentials, secret_version, opts) do
    platform = Keyword.get(opts, :install, EhosPlatform.Install)
    database = entry["name"]
    secret = "#{ExternalDatabases.namespace()}/#{entry["managingRoleSecret"]}"

    case platform.external_secret_held(Install.platform_options(name, opts), database) do
      {:ok, %{"metadata" => %{"resourceVersion" => ^secret_version}}} ->
        []

      {:ok, nil} ->
        [
          Output.warning(
            "The Secret #{secret} is gone since ehosctl wrote it.",
            "EHOS cannot sign in to #{database} until it is there again. Write the managing " <>
              "role into it again, as the guide to databases outside the installation says."
          )
        ]

      {:ok, held} ->
        changed(
          listed_as_sent?(name, entry, opts),
          platform,
          {name, opts},
          entry,
          credentials,
          held
        )

      {:error, message} ->
        [
          Output.warning(
            "ehosctl could not read the Secret #{secret} again after the install.",
            said(message)
          )
        ]
    end
  end

  defp listed_as_sent?(name, entry, opts) do
    {[sent], _dropped} = ExternalDatabases.read_back([entry])

    case Install.installed(name, opts) do
      {:ok, %{external_databases: listed}} -> Enum.member?(listed || [], sent)
      _unread -> false
    end
  end

  defp changed(false, _platform, _where, entry, _credentials, _held) do
    [
      Output.warning(
        "The Secret #{secret_of(entry)} changed while this run installed.",
        "The release no longer lists the entry of #{entry["name"]} this run gave, so " <>
          "ehosctl left the Secret as it is. Run ehosctl resources check #{entry["name"]} to " <>
          "see whether EHOS signs in."
      )
    ]
  end

  defp changed(true, platform, {name, opts}, entry, {username, password}, held) do
    case platform.write_external_secret(
           Install.platform_options(name, opts),
           entry["name"],
           username,
           password,
           held
         ) do
      {:ok, _written} ->
        [
          Output.warning(
            "The Secret #{secret_of(entry)} changed while this run installed.",
            "ehosctl wrote the managing role of this run into it again, so it goes with the " <>
              "entry of #{entry["name"]} in the release."
          )
        ]

      {:error, message} ->
        [
          Output.warning(
            "The Secret #{secret_of(entry)} changed while this run installed, and ehosctl " <>
              "could not write it again.",
            said(message) <>
              "\nWrite the managing role into it again, as the guide to databases outside " <>
              "the installation says."
          )
        ]
    end
  end

  defp secret_of(entry), do: "#{ExternalDatabases.namespace()}/#{entry["managingRoleSecret"]}"

  # What a failure of the platform says, with the tool's output, the password left out.
  defp said(message),
    do: message |> Ehosctl.PlatformReport.failure() |> Ehosctl.Failure.sentence()

  defp preview(entry, name, wanted) do
    secret = "#{ExternalDatabases.namespace()}/#{entry["managingRoleSecret"]}"

    Output.lines(
      [
        "ehosctl adds the database #{entry["name"]} outside the installation to #{name}, which " <>
          "runs EHOS #{wanted["version"]}:",
        Output.values(
          [
            {"Server", "#{entry["host"]}:#{entry["port"]}"},
            {"Database", entry["database"]},
            {"PostgreSQL", Integer.to_string(entry["version"])},
            {"Address ranges", Enum.join(entry["addressRanges"], ", ")},
            {"CA", certificates(entry["ca"])},
            {"Managing role", "In the Secret #{secret}"}
          ] ++
            administrator(entry["administratorRole"]) ++
            channel_binding(entry["channelBinding"], wanted["version"])
        ),
        "ehosctl writes the Secret, then installs EHOS #{wanted["version"]} again with the " <>
          "database in its list."
      ] ++ lowered(entry["channelBinding"])
    )
  end

  # Before the question, so the person answers knowing what a lower value leaves open.
  defp lowered(binding) when binding in ["prefer", "disable"],
    do: [
      "",
      Output.warning(
        "The sign-in to the database is not bound to TLS at --channel-binding #{binding}.",
        "A person on the path with a certificate from its CA can take the managing role's " <>
          "password. Give it only for a server that cannot bind the sign-in."
      )
    ]

  defp lowered(_binding), do: []

  # Shown only where the EHOS that runs binds the sign-in: an earlier one binds nothing.
  defp channel_binding(binding, version) do
    if Install.channel_binding?(version),
      do: [{"Channel binding", binding || "require"}],
      else: []
  end

  defp administrator(nil), do: []
  defp administrator(role), do: [{"Administrator role", role}]

  defp certificates(pem) do
    case length(:public_key.pem_decode(pem)) do
      1 -> "1 certificate"
      count -> "#{count} certificates"
    end
  end

  # The Secret of the managing role, and, read from a file, the warning that the cluster keeps a
  # copy and that the file is the person's (ehos-tools T-30). A value from a pipe leaves no file.
  defp added(database, name, written, secret, kept) do
    made = if written == :created, do: "made", else: "replaced"
    {values, warnings} = Output.secrets([secret])

    Output.lines(
      [
        Output.outcome(
          :done,
          "#{name} lists the database #{database} outside the installation. ehosctl #{made} " <>
            "the Secret of its managing role."
        ),
        Output.values(values)
      ] ++
        Enum.flat_map(warnings ++ kept, &["", &1]) ++
        ["", Output.next(["ehosctl resources check #{database} --installation #{name}"])]
    )
  end

  defp read_from("-"), do: nil
  defp read_from(path), do: path
end
