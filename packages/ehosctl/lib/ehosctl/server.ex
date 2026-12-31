defmodule Ehosctl.Server do
  @moduledoc """
  `ehosctl server up | down | status | tunnel`: makes, reaches, reads and removes the server under
  an installation, in Oracle Cloud, AWS, GCP or OVHcloud (eh-os D-77, D-83), with
  `EhosPlatform.Server` run through `Ehosctl.PlatformRunner` at the tool versions EHOS is tested
  with (T-13).

  The installation is the one `--installation` names, else `EHOSCTL_INSTALLATION`, else the
  current one, else, but for `up`, the only server on this computer, else `trial` (T-13, T-52),
  and its server's files are in `~/.ehos/<name>/`, where an earlier tool kept them too, so a server
  that tool made is read as it is. Every command but `up` refuses a name no server's state is kept
  under, naming those that have one, and `up` makes no new server under a name it was not given
  while another installation has one (`installation/3`); every command it suggests names the
  installation. The OpenTofu modules come from an EHOS release (`Ehosctl.ServerRelease`), never a
  checkout.

  `EHOS_STATE_PASSPHRASE` encrypts OpenTofu's state; the provider's credentials are where its
  own tools keep them, as `ehosctl doctor` reports. `down` says what is lost and removes nothing
  until the installation's name is typed, or `--yes` is given with `--installation` on the command
  line (ehos-tools#430); on AWS and GCP it lifts the provider's deletion protection from the
  server first.

  `invite <email>` runs EHOS's release command through the tunnel's kubeconfig, as the operator,
  with `EhosPlatform.Install.invite/1`: it invites the person, makes them the platform's
  administrator when nobody is, and prints the link that signs them in once, within 15 minutes.
  It needs no release, no passphrase and no sign-in, so it is how the first person of a new
  installation gets in, and how a person who forgot their password gets back in while the
  installation sends no mail (eh-os#441).

  `admin`, mounted here, adds, removes and lists the installation administrators of the server,
  each with an SSH key of their own (`Ehosctl.ServerAdmin`, eh-os D-199). `up` makes the person
  who makes a new server the first one, by `--administrator`, else by their user name. `up` keeps
  the key a new server takes, the provisioning key, so that `--ssh-key` chooses only the key this
  workstation logs in with; `--provisioning-key` replaces it.

  `allow`, mounted here, keeps the addresses SSH admits as named entries, and changes one of them
  alone (`Ehosctl.ServerAllow`, T-48). `up` keeps every entry; `up --ssh-from` replaces the
  entries without a name, and says that the next release removes it.

  `adopt` writes a new state for a server that exists, from the resources its module makes in the
  cloud account, on GCP and Oracle Cloud (`EhosPlatform.Server.adopt/1`, T-39): the way back to
  these commands for the company that owns an installation, when its copy of the state is old or
  lost. It takes the modules of a release as `up` does, and keeps them once it succeeds.

  `backup`, mounted here, writes an encrypted copy of EHOS's database to this computer
  (`Ehosctl.ServerBackup`, T-65).

  `handover`, mounted here on the local plane, prints what another installation administrator
  needs to take the installation over (`Ehosctl.ServerHandover`).

  `recovery-kit`, mounted here, writes the encrypted file from which the company that owns the
  installation restores it (`Ehosctl.ServerRecoveryKit`, T-64). `restore-keys` puts its keys back
  into a cluster (`Ehosctl.ServerRestoreKeys`, T-66).
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Config
  alias Ehosctl.Failure
  alias Ehosctl.FileLock
  alias Ehosctl.Output
  alias Ehosctl.RecoveryCheck
  alias Ehosctl.ServerRelease
  alias EhosPlatform.Install
  alias EhosPlatform.Report
  alias EhosPlatform.Server, as: Platform
  alias EhosPlatform.Server.Provider
  alias EhosPlatform.Shell

  @impl Ehosctl.Command
  def name, do: :server

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Make, reach, read and remove the server of an installation."

  @impl Ehosctl.Command
  def mounted,
    do: [
      Ehosctl.ServerAdmin,
      Ehosctl.ServerAllow,
      Ehosctl.ServerBackup,
      Ehosctl.ServerHandover,
      Ehosctl.ServerExport,
      Ehosctl.ServerImport,
      Ehosctl.ServerRecoveryKit,
      Ehosctl.ServerRestoreKeys
    ]

  @where [
    installation: [
      long: "--installation",
      value_name: "NAME",
      help:
        "The installation of the server. By default EHOSCTL_INSTALLATION, else the current " <>
          "installation, else the only server on this computer, else trial."
    ],
    version: [
      long: "--version",
      value_name: "V",
      help:
        "The release of EHOS whose OpenTofu modules make the server. By default the release " <>
          "that `up` used last, else the newest. Only `up` and `adopt` take another release."
    ],
    provider: [
      long: "--provider",
      value_name: "PROVIDER",
      help:
        "The cloud of the server: #{Enum.join(Provider.names(), ", ")}. `up` needs it for a new " <>
          "server. A server stays in the cloud where `up` made it."
    ],
    region: [
      long: "--region",
      value_name: "REGION",
      help: "The region on AWS, GCP and OVHcloud. On Oracle, the region of the profile."
    ],
    aws_profile: [long: "--aws-profile", value_name: "PROFILE", help: "The AWS profile."],
    gcp_project: [long: "--gcp-project", value_name: "PROJECT", help: "The GCP project."],
    os_cloud: [
      long: "--os-cloud",
      value_name: "ENTRY",
      help: "On OVHcloud, the entry in clouds.yaml of OpenStack. By default OS_CLOUD, else ovh."
    ],
    ssh_key: [
      long: "--ssh-key",
      value_name: "PATH",
      help:
        "The private key to log in with. `up` records it, and puts its .pub on a new server. " <>
          "By default the key that `up` recorded, else ~/.ssh/ehos_oci."
    ]
  ]
  # `up` does not take the only server on this computer (`installation/3`).
  @up_where Keyword.update!(
              @where,
              :installation,
              &Keyword.put(
                &1,
                :help,
                "The installation of the server. By default EHOSCTL_INSTALLATION, else the " <>
                  "current installation, else trial."
              )
            )

  @up [
    oci_profile: [
      long: "--oci-profile",
      value_name: "PROFILE",
      help:
        "On Oracle Cloud, the profile in ~/.oci/config. `up` records it. By default the " <>
          "profile that `up` recorded, else DEFAULT."
    ],
    ssh_from: [
      long: "--ssh-from",
      value_name: "CIDR",
      multiple: true,
      help:
        "An IPv4 block or address that the server admits SSH from, /16 or narrower. Repeat it " <>
          "for several. Each `up --ssh-from` replaces the blocks without a name, and keeps the " <>
          "named entries of `allow`. The next release removes it: use `allow`. The first `up` " <>
          "admits the public addresses of this machine by default."
    ],
    availability_domain: [
      long: "--availability-domain",
      value_name: "N",
      parser: :integer,
      help: "The number of the availability domain, or zone, in the region, from 0."
    ],
    ocpus: [long: "--ocpus", value_name: "N", parser: :integer, help: "On Oracle, the OCPUs."],
    memory_gb: [
      long: "--memory-gb",
      value_name: "N",
      parser: :integer,
      help: "On Oracle, the memory in GB."
    ],
    instance_type: [
      long: "--instance-type",
      value_name: "TYPE",
      help: "The EC2 instance type on AWS, the machine type on GCP, or the flavor on OVHcloud."
    ],
    administrator: [
      long: "--administrator",
      value_name: "NAME",
      help:
        "Your name as the first installation administrator of a new server. ehosctl adds you " <>
          "with the key that you log in with, after the first boot. If you do not give it, " <>
          "ehosctl uses your user name on this computer. With --provisioning-key, the public " <>
          "key of the key that you log in with and on no line of the server, ehosctl names you " <>
          "on a server that has installation administrators too."
    ],
    provisioning_key: [
      long: "--provisioning-key",
      value_name: "FILE",
      help:
        "A .pub file whose key a new server takes on its first boot. Without it, `up` keeps " <>
          "the key that it recorded. On GCP, and on Oracle Cloud from EHOS 0.34.0, a new key " <>
          "reaches the server in place. On AWS, OVHcloud and an older Oracle Cloud server, it " <>
          "makes the server again, which needs --replace."
    ]
  ]

  @impl Ehosctl.Command
  def spec do
    [
      about:
        "Make, reach, read and remove the server of an installation in Oracle Cloud, AWS, GCP " <>
          "or OVHcloud. Add and remove its installation administrators. Invite a person " <>
          "through the server, and print what to hand over to another installation " <>
          "administrator.",
      subcommands: [
        up: [
          name: "up",
          about: "Make the server, or change it to match the modules, and wait until k3s runs.",
          options: @up_where ++ @up,
          flags: [
            force: [
              long: "--force",
              help:
                "Run from a copy of the installation that another installation administrator " <>
                  "owns, or that you handed over. This copy then owns the state, and every " <>
                  "other copy is stale."
            ],
            replace: [
              long: "--replace",
              help:
                "Let the plan remove or replace the server. Without this flag, ehosctl refuses " <>
                  "such a plan."
            ],
            move_address: [
              long: "--move-address",
              help:
                "Let the plan move the server to a new public address. The console, each " <>
                  "application and each rule that admits the old address stop working until " <>
                  "you change them. Without this flag, ehosctl refuses such a plan."
            ],
            public_certificates: [
              long: "--public-certificates",
              help:
                "Open port 53 over UDP and TCP, for an installation with certificates from " <>
                  "Let's Encrypt (`ehosctl install --public-certificates`). A later up keeps it."
            ]
          ]
        ],
        tunnel: [
          name: "tunnel",
          about:
            "Open an SSH tunnel to the Kubernetes API of the server, and write its kubeconfig. " <>
              "If you are an installation administrator, the kubeconfig holds a key of your own " <>
              "and a certificate for 12 hours.",
          options:
            @where ++
              [
                administrator: [
                  long: "--administrator",
                  value_name: "NAME",
                  help:
                    "Your name as an installation administrator, as `server admin add` gave " <>
                      "it. If you do not give it, ehosctl finds you by the key that you log " <>
                      "in with."
                ],
                port: [
                  long: "--port",
                  value_name: "PORT",
                  parser: :integer,
                  help: "The local port of the tunnel. By default the first free port from 16443."
                ]
              ],
          flags: [close: [long: "--close", help: "Close the tunnel instead."]]
        ],
        status: [
          name: "status",
          about:
            "Show the address, CPUs, memory and load of the server, its first boot, its node " <>
              "and its last recovery kit. It works when EHOS is stopped.",
          options: @where
        ],
        down: [
          name: "down",
          about:
            "Remove the server and all that was made with it, after you type the name of the " <>
              "installation. You cannot get back what it removes.",
          options: @where,
          flags: [
            yes: [
              long: "--yes",
              help:
                "Do not ask for the name. ehosctl accepts it only with --installation on the " <>
                  "command line."
            ],
            force: [
              long: "--force",
              help:
                "Run from a copy of the installation that another installation administrator " <>
                  "owns, or that you handed over. This copy then owns the state, and every " <>
                  "other copy is stale."
            ]
          ]
        ],
        adopt: [
          name: "adopt",
          about:
            "Write a new state for a server that exists, from the resources of its module in " <>
              "the cloud account, on GCP and Oracle Cloud. It changes nothing in the account. " <>
              "For the company that owns the installation, when its copy of the state is old " <>
              "or lost.",
          options:
            Keyword.drop(@where, [:installation, :aws_profile, :os_cloud]) ++
              [
                installation: [
                  long: "--installation",
                  value_name: "NAME",
                  help:
                    "The installation of the server. Required: `adopt` takes no default " <>
                      "installation."
                ],
                oci_profile: [
                  long: "--oci-profile",
                  value_name: "PROFILE",
                  help:
                    "On Oracle Cloud, the profile in ~/.oci/config that reads the account. By " <>
                      "default the profile DEFAULT. `adopt` does not record it: give `up` the " <>
                      "profile that may change the server."
                ],
                ssh_from: [
                  long: "--ssh-from",
                  value_name: "CIDR",
                  multiple: true,
                  help:
                    "An IPv4 block or address that the server admits SSH from, /16 or " <>
                      "narrower. By default the blocks that its firewall admits now."
                ]
              ]
        ],
        invite: [
          name: "invite",
          about:
            "Print a link that signs a person in one time, within 15 minutes. It invites a new " <>
              "person. If the platform has no administrator, the person becomes it. The link is " <>
              "a password. The command goes through the tunnel that `ehosctl server tunnel` " <>
              "opens.",
          args: [
            email: [
              value_name: "EMAIL",
              required: true,
              help: "The email of a new person, or of a person who forgot their password."
            ]
          ],
          options: Keyword.take(@where, [:installation])
        ]
      ]
    ]
  end

  @doc """
  Runs the subcommand in `path`. `opts` may name, for tests, `:server` (the module that does the
  work, `EhosPlatform.Server` by default), `:install` (the one that invites,
  `EhosPlatform.Install`), `:home` (where installations are kept, `~/.ehos`), `:config_dir`,
  `:runner`, and `Ehosctl.GitHub`'s options.
  """
  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([:invite], parsed, opts) do
    install = Keyword.get(opts, :install, Install)

    # The address is checked before anything runs, so one EHOS would refuse is the command line's
    # error; the platform checks it again before it writes it into what EHOS evaluates.
    with {:ok, email} <- invalid(Install.email(parsed.args.email)),
         {:ok, name} <- installation(parsed.options[:installation], opts),
         {:ok, invited} <-
           platform(
             install.invite(
               email: email,
               name: name,
               home: home(opts),
               runner: Keyword.get(opts, :runner, Ehosctl.PlatformRunner),
               server_command: "ehosctl server",
               # The tunnel it says to open names this installation, as every command ehosctl
               # suggests does (ehos-tools#194).
               name_option: "--installation",
               name_in_commands: true
             )
           ) do
      {:ok, %{text: invited(invited, email, name), json: nil}}
    end
  end

  def call([subcommand], parsed, opts) do
    server = Keyword.get(opts, :server, Platform)
    options = parsed.options

    need =
      case subcommand do
        :up -> :up
        :adopt -> :adopt
        _other -> :server
      end

    with {:ok, name} <- installation(options[:installation], opts, need),
         {:ok, message} <-
           locked(subcommand, parsed, home(opts), name, fn ->
             ran(subcommand, name, server, parsed, opts)
           end) do
      {:ok, %{text: message, json: nil}}
    end
  end

  defp ran(subcommand, name, server, parsed, opts) do
    base = name |> base_opts(parsed, opts) |> default_administrator(subcommand)

    with :ok <- provider_named(subcommand, base),
         :ok <- owns_state(subcommand, base),
         :ok <- no_stale_passphrase(subcommand, base, opts),
         :ok <- state_to_remove(subcommand, base),
         :ok <- confirmed(subcommand, name, parsed, opts),
         {:ok, platform_opts, pending} <- with_source(subcommand, parsed, base, opts),
         do: run(subcommand, server, parsed, platform_opts, pending, opts)
  end

  # T-47: the commands that change the state hold the installation's lock from before their first
  # question or download to their end, so `export --hand-over` never hands over a state that one
  # of them changes after it. T-54: so does `tunnel`, which reads `installation.json` and writes it
  # back whole, and refreshes the state; a hand-over's mark written in between would be lost.
  # `tunnel --close` writes neither.
  defp locked(subcommand, _parsed, home, name, fun) when subcommand in [:up, :down, :adopt],
    do: with_lock(home, name, fun)

  defp locked(:tunnel, %{flags: %{close: true}}, _home, _name, fun), do: fun.()
  defp locked(:tunnel, _parsed, home, name, fun), do: with_lock(home, name, fun)

  defp locked(_subcommand, _parsed, _home, _name, fun), do: fun.()

  @doc """
  Runs `fun` holding the lock of the installation `name`, the file `<home>/<name>.lock`, and
  returns what it returns (T-47). `up`, `down` and `adopt` hold it for their whole run, `allow`
  and `allow --remove` too, `admin remove` while it removes an SSH entry (T-48), `tunnel` but for
  `--close` for its whole run, `import` while it puts the copy in place (T-54),
  `recovery-kit` from before it reads the keys until it has recorded them (T-64), `restore-keys`
  once age has opened the kit (T-66), and `export --hand-over` until it has marked the folder as handed over. A command that finds it
  refuses at once, and names the files to remove if no `ehosctl` runs. The lock of a command that
  stopped is broken by the next one, once its process no longer runs (`Ehosctl.FileLock`).

  The file is beside the installation's folder, not in it: an export never copies it, and it is
  there before `adopt` makes the folder and after `down`.
  """
  @spec with_lock(Path.t(), String.t(), (-> result)) ::
          result | {:error, :failed, Failure.message()}
        when result: term()
  # sobelow_skip ["Traversal.FileModule"]
  def with_lock(home, name, fun) do
    busy =
      "Another ehosctl command runs for the installation #{name}: server up, down, adopt, " <>
        "allow, admin remove, tunnel, import, recovery-kit, restore-keys or export --hand-over. When " <>
        "it has finished, run this command again."

    with :ok <- home_made(home),
         do: FileLock.with_lock(Path.join(home, name <> ".lock"), busy, fun, wait: false)
  end

  # As `EhosPlatform.Server` makes it: the folder of every installation's state, the user's alone.
  # sobelow_skip ["Traversal.FileModule"]
  defp home_made(home) do
    with :ok <- File.mkdir_p(home),
         :ok <- File.chmod(home, 0o700) do
      :ok
    else
      {:error, reason} ->
        {:error, :failed, "#{home} cannot be written: #{:file.format_error(reason)}."}
    end
  end

  @doc """
  Where the servers' files are kept: `opts[:home]`, else `~/.ehos` in the home directory
  `Ehosctl.OS` gives.
  """
  @spec home(keyword()) :: Path.t()
  def home(opts),
    do:
      opts
      |> Keyword.get_lazy(:home, fn -> Path.join(Ehosctl.OS.current().home(), ".ehos") end)
      |> Path.expand()

  @doc """
  The installation's name: `flag`, else `EHOSCTL_INSTALLATION`, else the installation the
  repository in `opts[:here]` is linked to (`Ehosctl.Here`, T-56), else the current installation,
  else, but for `:up`, the only installation with a server on this computer, else `trial` (T-13,
  T-52), for a command that needs, by `need`:

    * `:server` (the default), a server already made: its state kept under `~/.ehos/<name>/`, as
      `EhosPlatform.Server.made?/1` reads it. A name with none is refused, naming the
      installations that have one, since the server may well be under another name than the
      current installation's (ehos-tools#194): one made before `ehosctl login` named
      installations after their host is under `trial`;
    * `:up`, a name the OpenTofu module takes as well as T-07's. When the name was not given,
      but is the current installation's or the fallback `trial`, and no server is under it while
      another installation has one, it is refused too, rather than a second server made:
      `--installation` says which is meant. The only server is not taken: after `down` its folder
      stays, and a bare `up` would make again the server that `down` removed;
    * `:adopt`, a name the OpenTofu module takes, given with `--installation`: `adopt` writes the
      state of a server that this machine does not know, so no default can name it.

  A refusal for want of a server exits as `:invalid` when another installation has one, since
  naming it is the fix, and as `:failed` when this machine has none.

  `opts` may name `:home` (`~/.ehos`), `:server` (the module whose `made?/1` is asked) and
  `:config_dir`.
  """
  @spec installation(String.t() | nil, keyword(), :server | :up | :adopt) ::
          {:ok, String.t()} | {:error, Ehosctl.Output.kind(), Ehosctl.Failure.message()}
  def installation(flag, opts, need \\ :server) do
    # `Ehosctl.CLI` reads it once for a governed or platform command; a local one, such as `server
    # handover`, has it read here, since the link holds for every `server` command (T-56).
    opts = Keyword.put_new_lazy(opts, :here, fn -> Ehosctl.Here.current().here() end)
    servers = servers(opts)

    with {:ok, name, from} <- named(flag, servers, need, opts),
         {:ok, name} <- known(need, name, from, servers, opts) do
      # Once the name is settled, so a person at a terminal reads which installation, and why
      # (T-52).
      Ehosctl.InstallationLine.say(name, nil, from, Keyword.get(opts, :json?, false), here(opts))
      {:ok, name}
    end
  end

  # The name, and where it came from.
  defp named(flag, servers, need, opts) do
    env = Ehosctl.SystemEnv.current().all()
    from_env = env["EHOSCTL_INSTALLATION"]

    cond do
      flag != nil ->
        {:ok, flag, :flag}

      from_env not in [nil, ""] ->
        {:ok, from_env, :env}

      true ->
        config_dir = Keyword.get_lazy(opts, :config_dir, fn -> Config.dir(env) end)

        case Config.read(config_dir) do
          {:ok, config} ->
            unnamed(config, Config.linked(config, here(opts).project), servers, need)

          {:error, kind, message} ->
            {:error, kind,
             Failure.added(
               message,
               " You can also name the installation with --installation or EHOSCTL_INSTALLATION."
             )}
        end
    end
  end

  # With no installation named, the repository's link wins over the current installation (T-56).
  # With no installation named, linked or current, the one server on this computer is the one meant
  # (T-52), whatever its name: a copy that `server import` put here, or a server made before
  # `ehosctl login` named installations. With none or several, it is `trial`, the default name,
  # which is refused when other servers are here. `up` does not take the only server:
  # after `down` its folder stays, and a bare `up` would make again the server that `down` removed.
  # `local` is never current (eh-os D-268), also where `config.json` says it is.
  defp unnamed(_config, linked, _servers, _need) when is_binary(linked),
    do: {:ok, linked, :project}

  defp unnamed(config, nil, servers, need),
    do: unlinked(Config.current_name(config), servers, need)

  defp unlinked(nil, [only], need) when need != :up, do: {:ok, only, :only}
  defp unlinked(nil, _none_or_several, _need), do: {:ok, "trial", :default}
  defp unlinked(current, _servers, _need), do: {:ok, current, :current}

  defp here(opts), do: Keyword.fetch!(opts, :here)

  # eh-os D-268: `local` is the EHOS that `ehosctl local` runs on this computer.
  defp known(need, "local", from, _servers, _opts) when need in [:up, :adopt],
    do: {:error, :invalid, local_reserved(shown("local", from))}

  defp known(:adopt, name, from, _servers, _opts) do
    cond do
      from != :flag ->
        {:error, :invalid,
         "Name the installation with --installation. `adopt` writes the state of the server " <>
           "ehos-<installation>, which this computer does not know yet, so ehosctl does not " <>
           "take #{shown(name, from)}."}

      Platform.valid_name?(name) ->
        {:ok, name}

      true ->
        {:error, :invalid,
         "#{shown(name, from)} cannot be the name of a server: #{Platform.name_rule()}"}
    end
  end

  defp known(:up, name, from, [_ | _] = servers, _opts)
       when from in [:current, :project, :default] do
    if name in servers do
      {:ok, name}
    else
      new_one =
        if Platform.valid_name?(name),
          do: "--installation #{name} --provider PROVIDER (#{providers()}) to make a new server",
          else: "a new name to make a new server (#{Platform.name_rule()})"

      {:error, :invalid,
       "This computer has no server for the installation #{shown(name, from)}. " <>
         "#{servers_said(servers)}. `up` makes a new server only for a name that you give. Run it again with " <>
         "#{which(servers)} to change that server, or with #{new_one}."}
    end
  end

  defp known(:up, name, from, _servers, _opts) do
    if Platform.valid_name?(name),
      do: {:ok, name},
      else:
        {:error, :invalid,
         "#{shown(name, from)} cannot be the name of a server: #{Platform.name_rule()}"}
  end

  defp known(:server, name, from, servers, opts) do
    cond do
      name in servers ->
        {:ok, name}

      servers == [] ->
        # `local` is the EHOS of `ehosctl local`, which `server up` refuses (eh-os D-268).
        up =
          if Platform.valid_name?(name) and name != Ehosctl.Config.local(),
            do: name,
            else: "NAME"

        {:error, :failed,
         Failure.new(
           "This computer has no server for the installation #{shown(name, from)}, or for " <>
             "another installation in #{home(opts)}.",
           advice: "Make one, where PROVIDER is one of #{providers()}:",
           to_do: ["ehosctl server up --provider PROVIDER --installation #{up}"]
         )}

      true ->
        {:error, :invalid,
         "This computer has no server for the installation #{shown(name, from)}. " <>
           "#{servers_said(servers)}. Run the command again with #{which(servers)}."}
    end
  end

  @doc """
  Why a server cannot have the name `shown`, `local`: the name is the EHOS that `ehosctl local`
  runs on this computer (eh-os D-268). `server up`, `adopt` and `import` refuse it.
  """
  @spec local_reserved(String.t()) :: Failure.message()
  def local_reserved(shown),
    do:
      Failure.new("#{shown} cannot be the name of a server.",
        reason: "The installation local is the EHOS that `ehosctl local` runs on this computer.",
        advice: "Give the server another name with --installation."
      )

  defp servers_said([one]), do: "It has a server for the installation #{one}"

  defp servers_said(servers),
    do: "It has servers for the installations #{Enum.join(servers, ", ")}"

  defp which([one]), do: "--installation #{one}"
  defp which(_servers), do: "--installation and one of them"

  # The name as the operator should read it, with where it came from when they did not type it.
  defp shown(name, from) do
    said = Ehosctl.Refusal.shown(name)

    case from do
      :flag -> said
      :env -> "#{said} (EHOSCTL_INSTALLATION)"
      :project -> "#{said} (the link of this project)"
      :current -> "#{said} (the current installation)"
      :only -> "#{said} (the only server on this computer)"
      :default -> "#{said} (no installation is named or current)"
    end
  end

  # The installations whose server's state is kept under `home`, as `EhosPlatform.Server.made?/1`
  # says: variables kept after `up` recorded where the server is, or Oracle's from before D-83. A
  # directory of the operator's own files, or one an `up` left before it made anything, is not
  # listed (ehos-tools#345).
  defp servers(opts) do
    server = Keyword.get(opts, :server, Platform)
    home = home(opts)

    case File.ls(home) do
      {:ok, names} ->
        names
        |> Enum.filter(&(Platform.valid_name?(&1) and server.made?(home: home, name: &1)))
        |> Enum.sort()

      {:error, _reason} ->
        []
    end
  end

  defp base_opts(name, parsed, opts) do
    options = parsed.options
    home = home(opts)

    options
    |> Map.take([
      :provider,
      :region,
      :aws_profile,
      :gcp_project,
      :oci_profile,
      :os_cloud,
      :ssh_key,
      :availability_domain,
      :ocpus,
      :memory_gb,
      :instance_type,
      :port,
      :administrator,
      :provisioning_key
    ])
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Keyword.new()
    |> Keyword.merge(
      name: name,
      home: home,
      ssh_from: options[:ssh_from] || [],
      replace: parsed.flags[:replace] == true,
      move_address: parsed.flags[:move_address] == true,
      force: parsed.flags[:force] == true,
      public_certificates: parsed.flags[:public_certificates] == true,
      runner: Keyword.get(opts, :runner, Ehosctl.PlatformRunner),
      progress: &Ehosctl.PlatformReport.progress/1,
      command: "ehosctl server",
      release_option: "--version",
      name_option: "--installation",
      # A command suggested by name reaches this server whichever installation is current when
      # it runs, as one suggested after `--installation` would not otherwise (ehos-tools#194).
      name_in_commands: true
    )
    |> Keyword.put(:passphrase, passphrase(name, opts))
  end

  # eh-os D-199: the person who makes a server is its first installation administrator, by their
  # user name on this workstation unless `--administrator` names them; `EhosPlatform.Server.up/1`
  # makes a name of it, and refuses one it cannot.
  defp default_administrator(base, :up),
    do: Keyword.put(base, :default_administrator, user_name())

  defp default_administrator(base, _subcommand), do: base

  @doc """
  The user name on this workstation, `USER`, else `LOGNAME`, else `""`: the name `up` gives the
  first installation administrator, and `allow` its entry, unless one is given.
  """
  @spec user_name() :: String.t()
  def user_name do
    env = Ehosctl.SystemEnv.current().all()
    Enum.find([env["USER"], env["LOGNAME"]], "", &(&1 not in [nil, ""]))
  end

  # `down` says what is lost and asks for the installation's name before anything else, a download
  # included; one never made was refused before (`installation/3`). Only the exact name goes on, as
  # when GitHub deletes a repository: a `y` typed out of habit, or an installation mistaken for
  # the current one, removes nothing, and the command fails so a script sees it. `--yes` asks
  # nothing, and is taken only with `--installation` on the command line itself, so a script says
  # in its own words which server it removes, never through EHOSCTL_INSTALLATION, the current
  # installation or the only server (ehos-tools#430).
  defp confirmed(:down, name, parsed, opts) do
    cond do
      parsed.flags[:yes] and parsed.options[:installation] == nil ->
        # The name it came to is not put into a command to copy: it is the one --yes refuses.
        {:error, :invalid,
         "ehosctl removed nothing. --yes needs --installation on the command line, with the " <>
           "installation whose server it removes. Without it, ehosctl came to #{name}, and a " <>
           "name from EHOSCTL_INSTALLATION, the current installation or a default does not " <>
           "count."}

      parsed.flags[:yes] ->
        :ok

      typed?(Ehosctl.Terminal.current().gets(lost(name, opts) <> " "), name) ->
        :ok

      true ->
        {:error, :failed,
         Failure.new("ehosctl removed nothing.",
           reason: "You did not type the name of the installation, #{name}.",
           advice: "To remove its server, run the command again:",
           to_do: ["ehosctl server down --installation #{name}"]
         )}
    end
  end

  defp confirmed(_subcommand, _name, _parsed, _opts), do: :ok

  @doc """
  What `EhosPlatform.Server` takes to read the folder of the installation `name` alone, from the
  options in `parsed`: `platform_opts/3` without the modules of a release, so nothing is
  downloaded. For `allow --list`, and for a refusal from a copy before a download (#1391).
  """
  @spec local_opts(String.t(), Optimus.ParseResult.t(), keyword()) :: keyword()
  def local_opts(name, parsed, opts), do: base_opts(name, parsed, opts)

  @doc """
  What `EhosPlatform.Server` and `EhosPlatform.Server.Administrators` take to reach the server of
  the installation `name`, from the options in `parsed`: the passphrase, the key and the modules
  of the release that `up` kept (`Ehosctl.ServerRelease`). For a command other than `up` and
  `adopt`, such as `server admin` and `allow`. `opts` may hold the `:passphrase` already read,
  which is then not read again.
  """
  @spec platform_opts(String.t(), Optimus.ParseResult.t(), keyword()) ::
          {:ok, keyword()} | {:error, Ehosctl.Output.kind(), Ehosctl.Failure.message()}
  def platform_opts(name, parsed, opts) do
    base = base_opts(name, parsed, opts)

    with {:ok, platform_opts, _pending} <- with_source(:other, parsed, base, opts),
         do: {:ok, platform_opts}
  end

  @doc """
  The options that sign in to the cloud account of the server, for a command other than `up`
  that plans and applies with OpenTofu, such as `allow` and `admin remove` (T-48).
  """
  @spec account_options() :: keyword()
  def account_options,
    do:
      Keyword.take(@where, [:region, :aws_profile, :gcp_project]) ++
        [
          oci_profile: [
            long: "--oci-profile",
            value_name: "PROFILE",
            help:
              "On Oracle Cloud, the profile in ~/.oci/config. By default the profile that `up` " <>
                "recorded, else DEFAULT."
          ]
        ] ++ Keyword.take(@where, [:os_cloud])

  # The modules from the release (`Ehosctl.ServerRelease`), and the version of one `up` downloaded
  # and keeps only once it has succeeded, or nil.
  defp with_source(subcommand, parsed, base, opts) do
    dir = Platform.dir(base)

    cond do
      # Closing a tunnel needs no modules.
      subcommand == :tunnel and parsed.flags[:close] ->
        {:ok, base, nil}

      # Nor does one without the state's passphrase, which `EhosPlatform.Server` refuses first,
      # saying so: nothing is downloaded or kept for a command that cannot run.
      not Platform.valid_passphrase?(base[:passphrase]) ->
        {:ok, base, nil}

      true ->
        # `adopt` takes a release as the first `up` does: --version, else the newest.
        command = if subcommand in [:up, :adopt], do: :up, else: :other

        with {:ok, source, version, pending?} <-
               ServerRelease.source(dir, parsed.options[:version], command, opts) do
          base = Keyword.put(base, :source, source)
          {:ok, lift_source(base, subcommand, dir, version, pending?), pending(version, pending?)}
        end
    end
  end

  # An `up` that brings another release lifts GCP's deletion protection with the modules that
  # made the server, whose provider reads the state again if the plan is then refused
  # (ehos-tools#1444), or says it keeps a release it cannot read (ehos-tools#1467).
  defp lift_source(base, :up, dir, version, true) do
    case ServerRelease.applied(dir, version) do
      nil -> base
      applied -> Keyword.put(base, :lift_source, applied)
    end
  end

  defp lift_source(base, _subcommand, _dir, _version, _pending?), do: base

  defp pending(version, true), do: version
  defp pending(_version, false), do: nil

  @doc """
  The passphrase of the state of the installation `name`: `opts[:passphrase]`, else
  `EHOS_STATE_PASSPHRASE`, else the one `ehosctl server import` kept in the system's keychain
  (`Ehosctl.StatePassphrase`, T-45), else `nil`. A keychain that does not answer is one that
  keeps none: `EhosPlatform.Server` then says to set the variable.

  When the variable is set and the keychain keeps another passphrase for `name`, it warns on
  stderr that it uses the variable: a variable that a shell profile exports for another
  installation would otherwise leave a state that does not open, with no word why. When the
  installation's folder holds no state, the warning says instead that the keychain's passphrase
  is from a folder that was removed or moved, and how to remove it.
  """
  @spec passphrase(String.t(), keyword()) :: String.t() | nil
  def passphrase(name, opts) do
    env = Ehosctl.SystemEnv.current().all()

    Keyword.get_lazy(opts, :passphrase, fn ->
      case env["EHOS_STATE_PASSPHRASE"] do
        empty when empty in [nil, ""] -> kept_passphrase(name)
        passphrase -> tap(passphrase, &differs(name, &1, opts))
      end
    end)
  end

  defp kept_passphrase(name) do
    case Ehosctl.StatePassphrase.current().get(name) do
      {:ok, passphrase} -> passphrase
      _none -> nil
    end
  end

  # ehos-tools#1390
  defp differs(name, passphrase, opts) do
    case kept_passphrase(name) do
      kept when kept in [nil, passphrase] ->
        :ok

      _other ->
        Output.warn(
          "EHOS_STATE_PASSPHRASE differs from the state passphrase that " <>
            "#{Ehosctl.StatePassphrase.current().where()} keeps for the installation #{name}.",
          differs_advice(name, folder(Platform.dir(home: home(opts), name: name)))
        )
    end
  end

  # Only `ehosctl server import` keeps a passphrase in the keychain, and it writes a state beside
  # it, or beside one of another folder that it could not keep apart: with no file of a state in
  # the folder, the keychain's passphrase is from a folder removed after `down`, or moved aside,
  # as `adopt` asks, and unsetting the variable would make the new state with it
  # (ehos-tools#1423). A moved folder may still need it, so it is removed only then.
  defp differs_advice(name, :none),
    do:
      "The folder of the installation holds no state, so that passphrase is from a folder " <>
        "that was removed or moved. ehosctl uses EHOS_STATE_PASSPHRASE. " <> remove_stale(name)

  # A backup, a copy, or a folder that cannot be looked into, which the keychain's passphrase
  # may be the only one to open.
  defp differs_advice(_name, :leftover),
    do:
      "ehosctl finds no state that it can use in the folder of the installation. The folder " <>
        "can hold a backup of the database, a backup or a copy of a state, or files that " <>
        "ehosctl cannot read. ehosctl uses EHOS_STATE_PASSPHRASE. Keep the other passphrase " <>
        "while the folder can need it."

  defp differs_advice(_name, :state),
    do:
      "ehosctl uses EHOS_STATE_PASSPHRASE. If the state does not open, unset the variable, " <>
        "and run the command again."

  defp remove_stale(name) do
    store = Ehosctl.StatePassphrase.current()

    case remove_command(name) do
      nil ->
        "#{unused("that")}, remove it from #{store.where()}."

      remove ->
        removes_by_name(name) <> " #{unused("that")}, remove it:\n  #{remove}"
    end
  end

  # A backup that `ehosctl server backup` wrote opens with the state passphrase of its day.
  defp unused(which),
    do: "If no folder that you moved and no backup of its database uses #{which} passphrase"

  @doc """
  What to say before a command that removes the keychain's passphrase of the installation `name`.
  The command names the item and not the passphrase, so once an import has written its own there, a
  command printed earlier removes that one, which can be the only copy.
  """
  @spec removes_by_name(String.t()) :: String.t()
  def removes_by_name(name),
    do:
      "Do not run the next command after you import #{name} again: it then removes the " <>
        "passphrase of that import."

  # The command that removes the keychain's item of `name`, when a person can paste it.
  defp remove_command(name) do
    with %{remove: remove} <- Ehosctl.StatePassphrase.current().commands(name),
         true <- Output.pastable?(remove) do
      remove
    else
      _none -> nil
    end
  end

  # `up` or `adopt` with no state in the folder and no EHOS_STATE_PASSPHRASE would write the new
  # state with the passphrase of a folder that was removed or moved, which the keychain still
  # keeps (ehos-tools#1423). `adopt` always starts from a folder with no state.
  defp no_stale_passphrase(subcommand, base, opts) when subcommand in [:up, :adopt] do
    dir = Platform.dir(base)

    if kept_passphrase?(base, opts) and refused?(subcommand, dir),
      do: {:error, :failed, stale_refusal(base[:name], folder(dir))},
      else: :ok
  end

  defp no_stale_passphrase(_subcommand, _base, _opts), do: :ok

  # With no state, `tofu destroy` removes nothing and succeeds, so `down` would say that the server
  # is removed. It also writes an empty state with the passphrase it has, the keychain's too, which
  # a later `up` then takes for a new installation past `no_stale_passphrase/3` (ehos-tools#1876).
  defp state_to_remove(:down, base) do
    dir = Platform.dir(base)

    case folder(dir) do
      :state -> :ok
      held -> {:error, :failed, no_state_refusal(base[:name], dir, held)}
    end
  end

  defp state_to_remove(_subcommand, _base), do: :ok

  defp no_state_refusal(name, dir, :none) do
    Failure.new("ehosctl removed nothing.",
      reason:
        "The folder of the installation #{name}, #{dir}, holds no state. The state says what to " <>
          "remove.",
      advice:
        "If you moved the folder or its state, move it back, and run the command again. If the " <>
          "console of the provider shows nothing of this installation, " <>
          kits_first(dir) <> "remove the folder. " <> lost_state()
    )
  end

  defp no_state_refusal(name, dir, :leftover) do
    Failure.new("ehosctl removed nothing.",
      reason:
        "ehosctl finds no state that it can use in the folder of the installation #{name}, " <>
          "#{dir}. The folder can hold a backup of the database, a backup or a copy of a state, " <>
          "or files that ehosctl cannot read.",
      advice:
        "Keep the state passphrase while the folder can need it. If ehosctl cannot read the " <>
          "folder, give yourself access to it. If you moved the state, move it back. Then run " <>
          "the command again. " <> lost_state()
    )
  end

  # A folder of kits is removed with the folder of the installation.
  defp kits_first(dir) do
    kits = Path.join(dir, Ehosctl.InstallationCopy.kits_dir())

    if age_files?(kits),
      do: "move the recovery kits in #{kits} to another place, then ",
      else: ""
  end

  # `adopt` takes GCP and Oracle Cloud alone, and refuses a server that an `up` did not finish.
  # AWS and GCP refuse to remove a server that they protect.
  defp lost_state do
    "If the state is lost on GCP or Oracle Cloud, move the folder to another place, run " <>
      "`ehosctl server adopt`, and then this command. If it is lost on AWS or OVHcloud, or " <>
      "`adopt` refuses, remove the server, its network and its public address in the console of " <>
      "the provider. On AWS and GCP, turn off the deletion protection of the server first."
  end

  # The passphrase came from the keychain: neither `opts` nor the variable gave one.
  defp kept_passphrase?(base, opts) do
    variable = Ehosctl.SystemEnv.current().all()["EHOS_STATE_PASSPHRASE"]
    not Keyword.has_key?(opts, :passphrase) and variable in [nil, ""] and base[:passphrase] != nil
  end

  # Only a state that OpenTofu reads lets a new state take the keychain's passphrase. `adopt`
  # goes on to `EhosPlatform.Server` when the copy in plain text that an `adopt` that stopped
  # leaves is there, so that it names the file.
  defp refused?(:adopt, dir), do: folder(dir) != :state and not file?(dir, "adopt.tfstate")
  defp refused?(:up, dir), do: folder(dir) != :state

  # What the folder holds: OpenTofu's state, readable or not; else a file that the keychain's
  # passphrase may be the only one to open (the state as a link to nothing, its backup, or the
  # copy in plain text that an `adopt` that stopped leaves, or a backup of the database), or a
  # folder that cannot be looked into; else nothing. OpenTofu makes the state's file when it locks
  # it, so one of 0 bytes, which a killed apply leaves, is not a state.
  # sobelow_skip ["Traversal.FileModule"]
  defp folder(dir) do
    cond do
      match?({:ok, %{size: size}} when size > 0, File.stat(Path.join(dir, "terraform.tfstate"))) ->
        :state

      Enum.any?(~w(terraform.tfstate terraform.tfstate.backup adopt.tfstate), &maybe?(dir, &1)) ->
        :leftover

      backups?(dir) ->
        :leftover

      true ->
        :none
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp file?(dir, file), do: match?({:ok, _stat}, File.lstat(Path.join(dir, file)))

  # Only a file known not to be there is absent: one that cannot be looked for may be a state.
  # sobelow_skip ["Traversal.FileModule"]
  defp maybe?(dir, file), do: File.lstat(Path.join(dir, file)) != {:error, :enoent}

  defp stale_refusal(name, :leftover) do
    where = Ehosctl.StatePassphrase.current().where()

    Failure.new("ehosctl changed nothing.",
      reason:
        "#{upcase_first(where)} keeps a state passphrase for the installation #{name}, but " <>
          "ehosctl finds no state that it can use in the folder of the installation. The " <>
          "folder can hold a backup of the database, a backup or a copy of a state, or files " <>
          "that ehosctl cannot read. " <>
          "ehosctl does not make a new state with that passphrase.",
      advice:
        "Keep that passphrase while the folder can need it. If ehosctl cannot read the " <>
          "folder, give yourself access to it. Else, set EHOS_STATE_PASSPHRASE to the " <>
          "passphrase of the new state, and run the command again."
    )
  end

  defp stale_refusal(name, :none) do
    where = Ehosctl.StatePassphrase.current().where()

    reason =
      "#{upcase_first(where)} keeps a state passphrase for the installation #{name}, but the " <>
        "folder of the installation holds no state. That passphrase is from a folder that was " <>
        "removed or moved, and a new state must not use it."

    set = "Set EHOS_STATE_PASSPHRASE to a new passphrase, and run the command again."

    case remove_command(name) do
      nil ->
        Failure.new("ehosctl changed nothing.",
          reason: reason,
          advice: "#{set} #{unused("the old")}, remove it from #{where}."
        )

      remove ->
        Failure.new("ehosctl changed nothing.",
          reason: reason,
          advice: "#{set} #{removes_by_name(name)} #{unused("the old")}, remove it:",
          to_do: [remove]
        )
    end
  end

  # A release `up` downloaded is kept once `up` has applied its modules, which `up`'s success or
  # its error's mark shows, whether or not what came after the apply succeeded. A plan refused or
  # failed before the apply leaves the release kept before, also after the lift of the deletion
  # protection on GCP, which changes the state but applies nothing of the modules (ehos-tools#1435).
  # The lift runs with the modules kept, so a refused plan leaves a state that they read, or with
  # the new modules when the kept ones cannot be read (`lift_source/5`, ehos-tools#1467).
  defp run(:up, server, parsed, platform_opts, pending, _opts) do
    dir = Platform.dir(platform_opts)

    up =
      platform_opts
      |> server.up()
      |> ssh_from_notice(parsed.options[:ssh_from], platform_opts)
      |> RecoveryCheck.reminded(platform_opts[:name])

    result = platform(up)

    cond do
      is_nil(pending) -> result
      applied?(up) -> keep_applied(result, dir, platform_opts, pending)
      true -> tap(result, fn _ -> ServerRelease.discard(dir) end)
    end
  end

  # A release `adopt` downloaded is kept once the new state is written; a refusal writes none.
  defp run(:adopt, server, _parsed, platform_opts, pending, _opts) do
    dir = Platform.dir(platform_opts)
    result = platform(server.adopt(platform_opts))

    cond do
      is_nil(pending) -> result
      match?({:ok, _}, result) -> keep_applied(result, dir, platform_opts, pending, &adopt_said/1)
      true -> tap(result, fn _ -> ServerRelease.discard(dir) end)
    end
  end

  defp run(:tunnel, server, parsed, platform_opts, _pending, _opts) do
    if parsed.flags[:close],
      do: platform(server.close_tunnel(platform_opts)),
      else: platform(server.tunnel(platform_opts))
  end

  defp run(:status, server, _parsed, platform_opts, _pending, _opts),
    do: platform(server.status(platform_opts))

  defp run(:down, server, _parsed, platform_opts, _pending, opts) do
    dir = Platform.dir(platform_opts)

    platform_opts
    |> server.down()
    |> kits_warning(dir)
    |> backups_warning(dir)
    |> forget_warning(platform_opts[:name], opts)
    |> keychain_warning(platform_opts[:name], platform_opts[:passphrase])
    |> platform()
  end

  # T-48: `--ssh-from` goes over two releases. This one still takes it, and says what replaces it.
  defp ssh_from_notice({:ok, %Report{} = report}, [_ | _] = blocks, platform_opts) do
    allow =
      "ehosctl server allow --installation #{Shell.word(platform_opts[:name])} --name NAME" <>
        Enum.map_join(blocks, &" --address #{Shell.word(&1)}")

    notice =
      {"The next release of ehosctl removes --ssh-from from up.",
       "Give the blocks of each entry to allow in its place. NAME is the name of the " <>
         "installation administrator or range:\n  #{allow}"}

    {:ok, %{report | warnings: report.warnings ++ [notice]}}
  end

  defp ssh_from_notice(result, _blocks, _platform_opts), do: result

  # Whether `up` applied the modules: its success, or its error's mark.
  defp applied?({:ok, _report}), do: true
  defp applied?({:error, message}), do: EhosPlatform.Failure.applied?(message)

  # What `down` removed was the database: the copies in the folder that `down` says how to remove
  # may be all that is left of it. So it comes before the warning with the command that does.
  defp backups_warning({:ok, %Report{} = report}, dir) do
    if backups?(dir) do
      warning =
        {"If you remove the folder of the installation, you remove the backups of the database " <>
           "of EHOS in #{Path.join(dir, "backups")} with it.",
         "Move them to another place first. Keep the state passphrase, or the private key of " <>
           "--to, as long as you keep them."}

      {:ok, %{report | warnings: [warning | report.warnings]}}
    else
      {:ok, report}
    end
  end

  defp backups_warning(result, _dir), do: result

  # The kits that `ehosctl server recovery-kit` wrote are in the folder too, and can hold the only
  # copy of a key that a snapshot of OpenBao or a backup of the database needs.
  defp kits_warning({:ok, %Report{} = report}, dir) do
    kits = Path.join(dir, Ehosctl.InstallationCopy.kits_dir())

    if age_files?(kits) do
      warning =
        {"If you remove the folder of the installation, you remove the recovery kits in " <>
           "#{kits} with it.",
         "Move them to another place first. Keep a kit as long as you keep a snapshot of " <>
           "OpenBao or a backup of the database from before the next kit."}

      {:ok, %{report | warnings: [warning | report.warnings]}}
    else
      {:ok, report}
    end
  end

  defp kits_warning(result, _dir), do: result

  defp backups?(dir), do: age_files?(Path.join(dir, "backups"))

  # sobelow_skip ["Traversal.FileModule"]
  defp age_files?(dir) do
    case File.ls(dir) do
      {:ok, names} -> Enum.any?(names, &(Path.extname(&1) == ".age"))
      # As `maybe?/2`: a folder that cannot be looked into may hold one.
      {:error, reason} -> reason != :enoent
    end
  end

  # After `down`, ehosctl still knows the installation, and may keep a sign-in to it, which the
  # removal of the server's folder does not end: a warning says how to forget both, for a server
  # that is not made again (ehos-tools#1016). A later `login` adds it again for one that is.
  # `console/2` answers for an installation that `config.json` holds, and only for one.
  defp forget_warning({:ok, %Report{} = report}, name, opts) do
    if console(name, opts) do
      word = EhosPlatform.Shell.word(name)

      warning =
        {"ehosctl still knows the installation #{name}.",
         "If you do not make the server again, remove your sign-in and the installation from " <>
           "ehosctl:\n  ehosctl logout --installation #{word}\n  ehosctl installations remove #{word}"}

      {:ok, %{report | warnings: report.warnings ++ [warning]}}
    else
      {:ok, report}
    end
  end

  defp forget_warning(result, _name, _opts), do: result

  # The folder stays after `down`, and `up` reads its passphrase from the keychain, so the item
  # stays too; a warning says how to remove it with the folder. Else a later installation of the
  # same name reads it, and its state does not open (ehos-tools#1389). An item that is not the
  # passphrase `down` used can be the only one of a folder that was moved, which an import could
  # not keep apart: this does not offer to remove it. An earlier ehosctl's `down` on a folder with
  # no state wrote an empty one with such a passphrase (ehos-tools#1864), so the offer names a
  # moved folder too.
  defp keychain_warning({:ok, %Report{} = report}, name, passphrase) do
    store = Ehosctl.StatePassphrase.current()

    with {:ok, ^passphrase} <- store.get(name),
         %{remove: remove} <- store.commands(name),
         true <- Output.pastable?(remove) do
      warning =
        {"#{upcase_first(store.where())} keeps the state passphrase of the installation #{name}.",
         "ehosctl server up reads it there to make the server again. #{removes_by_name(name)} " <>
           "A folder that you moved, or a backup of its database, can need the passphrase. " <>
           "If none does, remove it when you remove the folder:\n  #{remove}"}

      {:ok, %{report | warnings: report.warnings ++ [warning]}}
    else
      _none -> {:ok, report}
    end
  end

  defp keychain_warning(result, _name, _passphrase), do: result

  defp upcase_first(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest

  # What ehosctl could not keep comes first, with the command that keeps it, and then what `up`
  # said, whether it succeeded or failed after the apply, or what `adopt` said.
  defp keep_applied(result, dir, platform_opts, version, said \\ &up_said/1) do
    case ServerRelease.keep(dir) do
      :ok ->
        result

      {:error, kind, why} ->
        {:error, kind,
         Output.lines([
           "ehosctl could not keep the modules in #{Path.join(dir, "release.next")} that made " <>
             "the server. #{why}",
           Output.what_to_do(
             [
               "ehosctl server up --installation #{platform_opts[:name]} --version " <>
                 Shell.word(version)
             ],
             "To keep them, run:"
           ),
           "",
           said.(result)
         ])}
    end
  end

  defp up_said({:ok, text}), do: ["ehosctl made the server with `up`:\n", text]

  defp up_said({:error, _kind, message}),
    do: ["ehosctl applied the modules, and then `up` failed: ", to_string(message)]

  defp adopt_said({:ok, text}),
    do: ["ehosctl wrote the state of the server with `adopt`:\n", text]

  @doc """
  What OpenTofu's state in the installation's folder `dir` is: a hash that changes when an apply
  writes it, or `nil` when there is none. `export --hand-over` compares two of them.
  """
  @spec state(Path.t()) :: binary() | nil
  # sobelow_skip ["Traversal.FileModule"]
  def state(dir) do
    case File.read(Path.join(dir, "terraform.tfstate")) do
      {:ok, bytes} -> :crypto.hash(:sha256, bytes)
      {:error, _} -> nil
    end
  end

  # eh-os D-126: an `up` for a server not made yet names its cloud, before a release is looked for
  # or downloaded: the command line's error, or a failure when the installation's record cannot be
  # read (ehos-tools#345).
  defp provider_named(subcommand, base) when subcommand in [:up, :adopt],
    do: Platform.provider_named(base)

  defp provider_named(_subcommand, _base), do: :ok

  # A copy refuses `up` and `down` (T-45). Asked here, before `down`'s question and `up`'s
  # download of a release, so the person neither types nor waits for a refusal (ehos-tools#1391).
  defp owns_state(subcommand, base) when subcommand in [:up, :down] do
    with {:error, _message} = refused <- Platform.owns_state(base, Atom.to_string(subcommand)),
         do: platform(refused)
  end

  defp owns_state(_subcommand, _base), do: :ok

  # The providers a command to copy may name, one of which replaces PROVIDER: `aws|gcp` would be a
  # pipeline in a shell.
  defp providers, do: Enum.join(Provider.names(), ", ")

  defp platform({:ok, %Report{} = report}), do: {:ok, Ehosctl.PlatformReport.text(report)}
  # What `EhosPlatform.Install.invite/1` gives, which `invited/3` words.
  defp platform({:ok, invited}), do: {:ok, invited}

  defp platform({:error, message}),
    do: {:error, :failed, Ehosctl.PlatformReport.failure(message)}

  defp invalid({:ok, value}), do: {:ok, value}
  defp invalid({:error, message}), do: {:error, :invalid, message}

  # What EHOS printed, as it printed it, the link on a line of its own so it can be copied alone.
  # The link is a password for that person's account: T-30's warning, with what to do when another
  # person saw it, is said on stderr before the link is printed.
  defp invited(%{invited: invited, link: link} = said, email, name) do
    # T-30's weight of the link, with what its keeper does; the link is new on each run.
    Output.warn(
      EhosPlatform.Secret.weight(:invitation_link),
      "Give it only to that person. Send it in a direct message to an account that you know is theirs. Do not put it in " <>
        "a channel, a ticket or a thread that others read. A new link does not end it." <>
        Output.mentioned(
          [
            " If another person possibly saw it, run ",
            {:command,
             "ehosctl people disable #{Shell.word(email)} --installation #{Shell.word(name)}"},
            "."
          ],
          " If another person possibly saw it, disable the person with " <>
            "`ehosctl people disable --installation #{Shell.word(name)}`."
        ) <>
        " This ends each link of the person. Then enable the person and run this command " <>
        "again. Nobody can disable the only administrator of the platform: that person must " <>
        "open the link at once, which uses it."
    )

    with {head, explanation} <- said[:interrupted], do: Output.warn(head, explanation)

    # eh-os D-89, as D-257 amends it: a terminal's sign-in counts only a password or a passkey
    # used for it, and the link sets neither.
    Output.lines(
      [Output.outcome(:done, invited), "", "    " <> link] ++
        if(said[:administrator], do: ["", said[:administrator]], else: []) ++
        ["", Ehosctl.Local.Invite.no_password(:person)]
    )
  end

  defp typed?(answer, name) when is_binary(answer), do: String.trim(answer) == name
  defp typed?(_no_answer, _name), do: false

  # What `down` removes, said where the decision is made, as eh-os's INSTALLING.md says it
  # ("Removing everything"), and the question. The provider and region are the ones `up`
  # recorded, and the console's address the one `ehosctl login` knows the installation at, so it
  # is plain which installation this is; either is left out when not known.
  defp lost(name, opts) do
    {where, provider} =
      case Platform.description(Platform.dir(home: home(opts), name: name), name) do
        {:ok, %{"provider" => provider} = described} ->
          title =
            case Provider.parse(provider) do
              {:ok, parsed} -> Provider.title(parsed)
              {:error, _unknown} -> provider
            end

          region = if described["region"], do: " in #{described["region"]}", else: ""
          {" on #{title}#{region}", title}

        _unknown ->
          {"", "the provider"}
      end

    serves =
      case console(name, opts) do
        nil -> ""
        url -> "The installation #{name} serves #{url}.\n"
      end

    backup =
      Output.mentioned(
        [{:command, "ehosctl server backup --installation #{Shell.word(name)}"}],
        "The command ehosctl server backup"
      )

    """
    This removes the server of the installation #{name}#{where}, permanently:
      - the server ehos-#{name} and its disk, with the database of EHOS and the database of
        each application on it;
      - its network;
      - its public address, which goes back to #{provider}, who can give it to anyone:
        remove it from each rule that admits it, such as the rule of a mail relay.
    You cannot get back what this removes. EHOS makes no backups by itself.
    #{backup} writes a copy of the database of EHOS to this
    computer. The copy does not hold the databases of the applications.
    #{serves}
    Type the name of the installation, #{name}, to remove its server:\
    """
  end

  defp console(name, opts) do
    env = Ehosctl.SystemEnv.current().all()
    config_dir = Keyword.get_lazy(opts, :config_dir, fn -> Config.dir(env) end)

    case Config.read(config_dir) do
      {:ok, %Config{installations: %{^name => %{"url" => url}}}} -> url
      _unknown -> nil
    end
  end
end
