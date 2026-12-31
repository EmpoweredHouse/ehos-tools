defmodule EhosPlatform.Server do
  @moduledoc """
  Makes, reaches and removes the server under an installation (D-77), behind `ehosctl server`, the
  one program that runs `up` and `down` with this module. eh-os's `mix ehos.server.check` makes and
  removes a server by running a released `ehosctl`. It calls this module only to read the server's
  state and to run commands on it.

  The server is described by its provider's OpenTofu module, `deploy/tofu/<provider>` in the
  `EhosPlatform.Source` the caller gives as `:source`: Oracle Cloud, AWS or GCP (D-83,
  `EhosPlatform.Server.Provider`), and k3s is installed on it by the shared cloud-init document on
  the first boot. Every command but `close_tunnel/1` reads the module's state, and is given a
  source; without one, it raises. Each installation has a directory outside the repository,
  `~/.ehos/<name>`, readable by its owner alone, which holds:

    * `installation.json`, where `up` made the server: the provider, the account and the region
      (`EhosPlatform.Server.Provider.place/2`), written just before the first apply; on Oracle
      Cloud, a later `up` records the profile it used there too. `up` refuses
      another place, which would leave this server running where no command reaches it. An
      installation made before D-83 has none and is Oracle's, until `up` writes one with its key.
      It also holds `ssh_key`, the path of the private SSH key `up` last put on the server, never
      the key itself, from `~/` when it is under the operator's home (`portable_path/2`); every
      later command logs in with it unless given another (ehos-tools#656). An installation `up`
      has not run on since has none, and its commands log in with `~/.ssh/ehos_oci`; `up` refuses
      to put that key on a server in place of another. `secrets_told`, false from an apply that
      changes the server until an `up` reports its secrets as new (T-30), holds no value either;
    * `server.tfvars.json`, the module's variables, none of them secret: the provider's account,
      region and profile, the server's size once one was given (D-84), the public SSH key, and
      the addresses SSH is admitted from, made from `ssh_from.json`;
    * `ssh_from.json`, the entries SSH is admitted from, each with the name of whose it is or none
      (`EhosPlatform.Server.SshEntries`, T-48);
    * `terraform.tfstate`, OpenTofu's state, encrypted under the passphrase in
      `EHOS_STATE_PASSPHRASE`, which OpenTofu gets in its environment and never on a command line;
    * `known_hosts`, the server's SSH host key, recorded when `up` first reaches it;
    * `kubeconfig`, written by `tunnel`, whose context `ehos-<name>` reaches the API server through
      an SSH tunnel. Port 6443 is never open to the internet.

  Every `tofu` and `ssh` call goes through `EhosPlatform.CommandRunner`, the environment is read
  through `EhosPlatform.Env`, a wait goes through `EhosPlatform.Clock`, and this machine's public
  address is asked of `EhosPlatform.PublicAddress` (T-20).
  """

  alias EhosPlatform.ClockImpl
  alias EhosPlatform.CommandRunner
  alias EhosPlatform.CommandRunnerImpl
  alias EhosPlatform.Env
  alias EhosPlatform.Failure
  alias EhosPlatform.Install
  alias EhosPlatform.PrivateFile
  alias EhosPlatform.PublicAddressImpl
  alias EhosPlatform.RecoveryCheck
  alias EhosPlatform.Report
  alias EhosPlatform.Secret
  alias EhosPlatform.Server.Administrators
  alias EhosPlatform.Server.Adopt
  alias EhosPlatform.Server.ClientCertificate
  alias EhosPlatform.Server.Provider
  alias EhosPlatform.Server.SshEntries
  alias EhosPlatform.Server.SshRule
  alias EhosPlatform.Shell
  alias EhosPlatform.Source
  alias EhosPlatform.TmpDir

  @default_name "trial"

  # What `installation.json` holds of the installation administrator this workstation acts as.
  @administrator_keys ["administrator", "administrator_id", "administrator_key"]
  # The private key a command logs in with when it is given none and `up` recorded none.
  @default_key "~/.ssh/ehos_oci"
  @default_port 16_443
  @no_source "OpenTofu runs on a source's modules: pass :source"

  # The section of eh-os's installation guide for a company with no installation administrator
  # left, which checks its copy of the state before an `up`.
  @get_in "https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#get-in-when-no-installation-administrator-is-left"
  # How long an SSH control command (`-O check`, `-O exit`) may take (eh-os#291).
  @control_timeout 5_000
  @user "ubuntu"
  # The widest block `--ssh-from` admits. eh-os's server modules refuse a wider one too, from the
  # release with eh-os#1487 on; an earlier release's modules, which `:source` can name, do not.
  @widest_ssh_prefix 16

  @enforce_keys [
    :name,
    :provider,
    :dir,
    :passphrase,
    :ssh_key,
    :user_home,
    :runner,
    :progress,
    :command,
    :name_option
  ]

  defstruct @enforce_keys ++
              [
                :place,
                :source,
                clock: ClockImpl,
                provider_env: [],
                key_recorded: false,
                name_in_commands: false
              ]

  @typedoc "One installation's server, and how to reach it."
  @type t :: %__MODULE__{
          name: String.t(),
          provider: Provider.t() | nil,
          provider_env: [{String.t(), String.t() | nil}],
          source: Source.t() | nil,
          place: %{String.t() => String.t()} | nil,
          dir: Path.t(),
          passphrase: String.t(),
          ssh_key: Path.t(),
          user_home: Path.t(),
          key_recorded: boolean(),
          runner: module(),
          progress: (Report.event() -> any()),
          clock: module(),
          command: String.t(),
          name_option: String.t(),
          name_in_commands: boolean()
        }

  @typedoc """
  The outcome of a command: `{:ok, report}` saying what was done, as the parts of an
  `EhosPlatform.Report`, or `{:error, message}` saying why it was not: a sentence an operator can
  act on, or an `EhosPlatform.Failure` that holds it with what a program printed.
  """
  @type result :: {:ok, Report.t()} | {:error, Failure.message()}

  @doc """
  Creates the installation's server, or brings it in line with the module, and waits until its
  first boot has installed k3s. The report names the state passphrase, the encrypted state and
  the SSH key in `secrets`, new when a plan changed anything since the last `up` that reported
  them.

  An error that comes once `tofu apply` of the modules has run is an `EhosPlatform.Failure`
  marked with `EhosPlatform.Failure.applied/1`, also where it was a string before: the state may
  then hold what the modules made. An error before it is not marked, also when the lift of the
  deletion protection on GCP changed the state. The lift changes the server's protection alone,
  with the modules of `:lift_source`, so that the state it writes needs no newer provider than
  theirs. If they cannot initialise or plan it, the modules of `:source` plan it, with a warning,
  and the state may then need their provider.

  ## Options

    * `:name` — the installation. Defaults to `#{@default_name}`.
    * `:home` — where installations are kept. Defaults to `~/.ehos`. A path from `~/`, in this
      option, `:ssh_key` or `:oci_config`, is under the operator's home directory: `HOME` when it
      is an absolute path a shell would give, else the system's (`EhosPlatform.Env.home/1`).
    * `:passphrase` — encrypts OpenTofu's state. Defaults to `EHOS_STATE_PASSPHRASE`.
    * `:source` — the `EhosPlatform.Source` whose `deploy/tofu` describes the server (required).
    * `:lift_source` — the `EhosPlatform.Source` of the modules last applied to the server, or
      `:unreadable` (below), which lift the provider's deletion protection before a plan that
      replaces it. Defaults to `:source`. When `up` brings newer modules, give the older ones: a
      refusal after the lift then leaves a state that their provider reads. If they cannot
      initialise or plan the lift, as when a newer provider already wrote the state, `:source`
      plans it, with a warning. `:unreadable` says the caller keeps such modules but cannot read
      them: `:source` plans the lift, with the same warning.
    * `:ssh_key` — the private key the operator logs in with; `up` records its path in
      `installation.json`. Defaults to the key recorded there, else `~/.ssh/ehos_oci`. On a
      server not made yet, its `.pub` beside it is the provisioning key; on one made, it changes
      nothing on the server (eh-os D-199).
    * `:provisioning_key` — a public-key file whose key replaces the provisioning key, the
      `ssh_public_key` the module puts on a new server: in place on GCP, and on an Oracle Cloud
      server whose module output `provisioning_key_in_place` is true, through its metadata and a
      timer on the server (eh-os D-208); by a server made again on AWS, OVHcloud and an older
      Oracle Cloud server, which `:replace` must allow, and asks for there. Without it, `up` keeps
      the key it recorded.
    * `:administrator` — the name of the first installation administrator, made once the first
      boot is done with the key this workstation logs in with
      (`EhosPlatform.Server.Administrators.first/4`), on a server that this `up` made. With a
      `:provisioning_key` that replaces the one recorded before and is the key this workstation
      logs in with, also on a server made before that has installation administrators: the way in
      of the company that owns the installation when none of them is left (eh-os D-208). The
      report warns when the server has no installation administrator of their own, or only one.
    * `:default_administrator` — a user name on this workstation, such as `USER`, for the first
      installation administrator when `:administrator` is not given. `up` makes a name of it with
      `EhosPlatform.Server.Administrators.default_name/1`, and names that person only on a server
      that an `up` with the same name made, and that has no installation administrator of their
      own yet: `installation.json` keeps that name until the first one is named. When no name can
      be made from it, `up` refuses to make a new server without `:administrator`, before
      anything changes; on a server that only the apply shows it made again, as after `down` or
      with `:replace`, it refuses once the apply is done. Not given: `up` names nobody without
      `:administrator`.
    * `:provider` — `"oci"`, `"aws"` or `"gcp"`. Defaults to the one `up` made the server on; a
      server not made yet has none, and `up` refuses to choose one for the operator. An
      installation stays where it was made: another provider, account or region is refused, on
      every command.
    * `:oci_config`, `:oci_profile`, `:aws_profile`, `:gcp_project`, `:os_cloud` and `:region` — where the
      provider's account and region come from; see `EhosPlatform.Server.Provider.variables/3`.
    * `:ssh_from` — the IPv4 CIDR blocks SSH is admitted from, each read by `ssh_cidr/1`, in
      place of the entries without a name of `ssh_from.json`; the named entries stay admitted
      (T-48). Not given, `up` keeps the entries. With none, as on the `up` that makes the server,
      it makes one of this machine's public addresses, asked of `:public_address`: every address
      it was seen to reach the internet from, since a network can leave through more than one
      (ehos-tools#157). That entry is named for the first installation administrator,
      `:administrator` or the name made of `:default_administrator`, else each address is an entry
      without a name. An installation whose folder has no `ssh_from.json`, from before T-48, turns
      the blocks its last `up` admitted into entries without a name.
    * `:availability_domain` — which availability domain, from 0. Defaults to the one `up` used
      before, or 0.
    * `:ocpus` and `:memory_gb` on Oracle, `:instance_type` on AWS and GCP — the server's size
      (D-84); see `EhosPlatform.Server.Provider.size/3`. Each defaults to the one `up` used before,
      or the module's default. Changing it resizes the server in place, with a restart.
    * `:public_certificates` — `true` opens port 53 over UDP and TCP, for acme-dns on an
      installation with public certificates (eh-os D-158). Once given, `up` keeps it. A module
      that does not declare the variable, as one of a release before EHOS 0.27.0, would ignore it,
      and keep port 53 closed: `up` refuses it, before anything changes (ehos-tools#891).
    * `:release_option` — the option of `up` that names an EHOS release, for the sentences that
      name one (`--version` for `ehosctl`). None: they name the release in words.
    * `:replace` — let `up` remove or replace the server when the module says so. Defaults to
      false, and `up` then refuses such a plan without changing anything.
    * `:move_address` — let `up` move a server that has a public address to a new one, as the
      module of a release that reserves the address does once to a server made with an ephemeral
      one (eh-os D-124). Defaults to false, and `up` then refuses such a plan without changing
      anything, saying what stops working until the operator acts (ehos-tools#1378).
    * `:force` — let `up` and `down` run from a folder that does not own the state: a copy that
      `ehosctl server import` read, or one that `hand_over/3` marked (T-45). They take the state
      over, before anything changes. Defaults to false, and they then refuse.
    * `:command` and `:name_option` — required: how the operator runs these commands, and the
      option that names the installation, for the sentences that name them. `ehosctl` gives
      `ehosctl server` and `--installation`. A call without one raises a `KeyError`.
    * `:name_in_commands` — whether a command those sentences suggest names the installation
      with `:name_option`, so that it reaches this server whatever the operator's default is.
      Defaults to false.
    * `:progress` — called with each `t:EhosPlatform.Report.event/0` of what is happening.
      Defaults to saying nothing.
    * `:runner`, `:env`, `:clock` and `:public_address` — the `EhosPlatform.CommandRunner`,
      `EhosPlatform.Env`, `EhosPlatform.Clock` and `EhosPlatform.PublicAddress` to use. Default to
      each one's implementation for this machine.
  """
  @spec up(keyword()) :: result()
  # Every path below is built from the operator's own options and home directory (`~/.ehos`, the
  # SSH key, `~/.oci/config`), in a Mix task they run on their machine; none comes from a request.
  # sobelow_skip ["Traversal.FileModule"]
  def up(opts \\ []) do
    with {:ok, server} <- setup(opts),
         :ok <- record_kept(server.dir),
         :ok <- require_provider(server),
         :ok <- port_53_known(server, opts),
         :ok <- administrator_named(opts),
         {:ok, own} <- own_name(server, opts),
         :ok <- owns_state(server, "up", opts),
         {:ok, public_key} <- provisioning(server, opts),
         {:ok, replaced} <- replaced(server, opts, public_key),
         {:ok, provider_vars} <- Provider.variables(server.provider, opts, server.place),
         {:ok, size} <- Provider.size(server.provider, opts, recorded_vars(server)),
         {:ok, entries} <- ssh_entries(server, opts, own) do
      vars =
        server
        |> variables(provider_vars, public_key, SshEntries.blocks(entries), opts)
        |> Map.merge(size)
        |> Map.new(fn {key, value} -> {to_string(key), value} end)

      replace? = Keyword.get(opts, :replace, false)

      with :ok <- same_place(server, vars),
           {:ok, before, made_now?} <-
             apply_module(
               server,
               {vars, entries},
               {replace?, opts},
               {pending_mark(own), replaced}
             ) do
        server
        |> applied_up(before, opts, %{
          own: own,
          made_now?: made_now?,
          replaced?: replaced != false
        })
        |> applied()
      end
    end
  end

  # What `up` does once the apply of the modules is done; whatever stops it says so (`applied/1`).
  defp applied_up(server, before, opts, run) do
    with {:ok, address} <- address(server),
         :ok <- moved(server, before, address),
         :ok <- carry_host_key(server, before, address),
         :ok <- wait_for_first_boot(server, address),
         :ok <- key_taken(server, address),
         :ok <- record_key(server),
         {:ok, administrator} <-
           first_administrator(
             server,
             address,
             opts[:administrator],
             Map.put(run, :pending, pending(server))
           ),
         {:ok, changed?} <- secrets_told(server) do
      forget_previous_address(server)

      {:ok,
       %Report{
         outcome: "The server ehos-#{server.name} is up, with k3s.",
         values: [{"Address", address} | host_key_values(server, address)] ++ administrator,
         next: [command(server, "tunnel")],
         secrets: up_secrets(server, changed?, administrator != []),
         warnings: Administrators.warnings(server, address)
       }}
    end
  end

  # ehos-tools#1435: an error once the apply of the modules has started says so, so that a caller
  # tells it apart from a refusal before it, which the lift of the deletion protection alone may
  # follow, with a changed state but nothing of the modules applied.
  defp applied({:error, message}), do: {:error, Failure.applied(message)}
  defp applied(result), do: result

  # eh-os D-199: `--administrator` names the first installation administrator, once the first boot
  # is done; a name it would refuse then is refused before anything changes.
  defp administrator_named(opts) do
    case opts[:administrator] do
      nil ->
        :ok

      name ->
        if Administrators.valid_name?(name),
          do: :ok,
          else:
            {:error,
             "#{inspect(name)} cannot name an installation administrator. A name has 1 to 31 " <>
               "lowercase letters, digits and hyphens, starts with a letter, and is not shared"}
    end
  end

  # eh-os D-199: the first installation administrator of a server that `up` makes is the person
  # who runs it, by the name given, else by their user name on this workstation: their own name,
  # which `up` makes whether or not a name is given, since the mark it leaves holds it
  # (`pending_mark/1`). `:none`: no name can be made of that user name, which is refused before
  # anything changes when `up` makes a new server, and once the apply is done when that apply
  # made the server again, as after `down`.
  defp own_name(server, opts),
    do: own_named(server, opts[:administrator], opts[:default_administrator])

  defp own_named(_server, _given, user) when not is_binary(user), do: {:ok, nil}

  defp own_named(server, given, user) do
    case Administrators.default_name(user) do
      {:ok, name} -> {:ok, name}
      :error -> unnamed(server, is_binary(given) or has_key?(server))
    end
  end

  defp unnamed(_server, true), do: {:ok, :none}
  defp unnamed(server, false), do: {:error, no_default_name(server)}

  defp no_default_name(server),
    do:
      "ehosctl cannot make the name of an installation administrator from your user name on " <>
        "this computer. Give your name with #{suggested(server, "up --administrator NAME")}. " <>
        "A name has 1 to 31 lowercase letters, digits and hyphens, starts with a letter, and " <>
        "is not shared"

  # `run.pending`: the mark of an `up` that made the server and named nobody since; `run.own`:
  # this workstation's own name. A mark is honoured only for its own name, or for `true`, which a
  # caller that gives no `:default_administrator` writes, so a folder copied from another
  # person's workstation, mark included, names nobody by default and gives no name the key on
  # cloud-init's line.
  defp first_administrator(server, address, name, run) when is_binary(name),
    do: Administrators.first(server, address, name, ours(run))

  defp first_administrator(server, _address, nil, %{own: :none, made_now?: true}),
    do: {:error, no_default_name(server)}

  defp first_administrator(server, address, nil, %{own: own, pending: own}) when is_binary(own),
    do: Administrators.first_by_default(server, address, own)

  defp first_administrator(_server, _address, nil, _run), do: {:ok, []}

  defp ours(%{replaced?: true}), do: :replaced
  defp ours(%{pending: pending, own: own}), do: if(ours?(pending, own), do: :made, else: :none)

  # eh-os D-208: with no installation administrator left, the company that owns the installation
  # gets in with `--provisioning-key`, the public key of the key it logs in with, and names itself
  # with `--administrator` (`EhosPlatform.Server.Administrators.first/4`). Only a key new to the
  # server can be its alone: the one recorded before may be the key every administrator shares.
  # The mark in `installation.json` keeps it for a run again, since the apply records the key
  # before it can stop, until `record_administrator/3` names the person. The mark is written once
  # the plan is checked (`mark_replaced/2`), so that an `up` refused before the apply records none.
  defp replaced(server, opts, public_key) do
    cond do
      # A mark of a key that this `up` does not keep is stale.
      not is_binary(opts[:administrator]) ->
        with :ok <- drop_stale_mark(server, key_words(public_key)), do: {:ok, false}

      replaced?(server, opts, public_key) ->
        {:ok, {:mark, public_key}}

      true ->
        {:ok, replaced_mark(server) == key_words(public_key)}
    end
  end

  defp replaced?(server, opts, public_key) do
    is_binary(opts[:provisioning_key]) and has_key?(server) and
      key_words(public_key) != key_words(recorded_vars(server)["ssh_public_key"] || "")
  end

  defp mark_replaced(server, {:mark, public_key}), do: mark_replaced(server, public_key)
  defp mark_replaced(_server, replaced) when is_boolean(replaced), do: :ok

  defp mark_replaced(server, public_key) do
    with {:ok, %{} = place} <- recorded_place(server.dir),
         do: write_place(server, Map.put(place, "provisioning_replaced", key_words(public_key)))
  end

  defp drop_stale_mark(server, words) do
    case recorded_place(server.dir) do
      {:ok, %{"provisioning_replaced" => marked} = place} when marked != words ->
        write_place(server, Map.delete(place, "provisioning_replaced"))

      _kept_or_none ->
        :ok
    end
  end

  defp replaced_mark(server) do
    case recorded_place(server.dir) do
      {:ok, %{"provisioning_replaced" => [_type, _blob] = words}} -> words
      _none -> nil
    end
  end

  defp ours?(true, _own), do: true
  defp ours?(own, own) when is_binary(own), do: true
  defp ours?(_pending, _own), do: false

  # eh-os D-199: the provisioning key, which a new server takes on its first boot. `up` keeps the
  # one it recorded, so that another administrator's `--ssh-key` changes nothing on the server, on
  # any provider; only `:provisioning_key` replaces it. A server not made yet takes the `.pub` of
  # the key this workstation logs in with.
  defp provisioning(server, opts) do
    cond do
      is_binary(opts[:provisioning_key]) ->
        opts[:provisioning_key] |> Env.expand_home(server.user_home) |> read_key_file()

      has_key?(server) ->
        {:ok, recorded_vars(server)["ssh_public_key"]}

      true ->
        read_public_key(server)
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp read_key_file(path) do
    case File.read(path) do
      {:ok, key} -> public_key(path, String.trim(key))
      {:error, reason} -> {:error, "#{path} cannot be read: #{:file.format_error(reason)}"}
    end
  end

  # The secrets an `up` relies on, new for the operator when an apply changed the server since the
  # last `up` that reported them: its state is then another one to copy, and the passphrase and
  # key are what change it next. The place of the passphrase is the variable ehosctl reads it from.
  defp up_secrets(server, changed?, named?) do
    ssh_key = if named?, do: :ssh_key, else: ssh_key_kind(server)

    [
      %Secret{kind: :state_passphrase, place: "EHOS_STATE_PASSPHRASE", new?: changed?},
      %Secret{
        kind: :encrypted_state,
        place: Path.join(server.dir, "terraform.tfstate"),
        new?: changed?
      },
      %Secret{kind: ssh_key, place: server.ssh_key, new?: changed?}
    ]
  end

  @doc """
  Removes everything `up/1` made, closing the tunnel first, and forgets the server's host key and
  kubeconfig. On GCP it lifts the provider's deletion protection from the server first
  (`EhosPlatform.Server.Provider.lifted_before_removal?/1`). The state and the variables stay, so
  `up/1` can make the server again: the report names the encrypted state in `secrets`, and warns
  that the folder stays, with how to remove it. Same options as `up/1`.
  """
  @spec down(keyword()) :: result()
  # sobelow_skip ["Traversal.FileModule"]
  def down(opts \\ []) do
    with {:ok, server} <- setup(opts),
         :ok <- require_vars(server),
         :ok <- owns_state(server, "down", opts),
         :ok <- require_state(server) do
      _closed = close(server)

      # Taken over with `:force` once nothing is left that refuses with nothing changed: before
      # the lift of the protection applies, or after it on a provider with no lift.
      with :ok <- init(server),
           :ok <- scope_held(server),
           {:ok, lifted} <- lift_protection(server, taking_over(server, opts), nil),
           :ok <- taken_over(server, opts, lifted),
           :ok <- removing(server),
           :ok <-
             server
             |> tofu(
               ["destroy", "-input=false", "-auto-approve" | var_file(server)],
               :unprotected
             )
             |> said_unprotected(server, lifted, :down),
           :ok <- forget_administrator(server) do
        forget_files(server)

        {:ok,
         %Report{
           outcome: "The server ehos-#{server.name} and everything made with it are removed.",
           secrets: [
             %Secret{kind: :encrypted_state, place: Path.join(server.dir, "terraform.tfstate")}
           ],
           warnings: [kept_folder(server)]
         }}
      end
    end
  end

  # What `down` leaves: the folder, with the state and the variables, from which `up` makes the
  # server again; once nobody will, the operator removes it, and the copies the guide had them
  # keep (ehos-tools#1016), the recovery kit's among them (T-36).
  defp kept_folder(server) do
    {"The folder of the installation #{server.name} stays on this computer, with its encrypted state.",
     "#{suggested(server, "up")} makes the server again from it.\n" <>
       "If you do not make the server again, remove the folder:\n" <>
       "  rm -r #{Shell.word(server.dir)}\n" <>
       "Then remove the copy of the folder and the state passphrase from the password manager " <>
       "that the installation administrators share.\n" <>
       "Keep the passphrase if another installation uses it, such as one in a folder that you " <>
       "moved. Keep it also while a backup of the database of EHOS opens with it.\n" <>
       "Keep the SSH key if you use it for another server.\n" <>
       "Keep the file that `ehosctl server recovery-kit` wrote while you keep a snapshot of " <>
       "OpenBao or a copy of the governance database: it holds their keys. Keep each separate " <>
       "copy of these keys as long. The file does not hold the pseudonym key of the role ei. If " <>
       "the role ran, keep this key while you keep a copy of the governance database. Then the " <>
       "company that owns the installation removes its recovery kit.\n" <>
       "If no other installation pulls with the machine account, revoke each of its tokens. " <>
       "Remove the account, or its access to the packages. Then remove its sign-in and its " <>
       "token from the shared password manager and from the recovery kit."}
  end

  @doc """
  Admits SSH to the server of the installation in `opts` from the blocks of one entry of
  `ssh_from.json`, and changes nothing else (ehos-tools T-48): it gives the entry `:entry` the
  blocks `:addresses` (`EhosPlatform.Server.SshEntries.put/4`), plans the module with `-target`
  on its SSH rule (`EhosPlatform.Server.Provider.ssh_rule/1`), refuses a plan that would change
  anything else (`EhosPlatform.Server.SshRule.changed/4`), and applies it. The entries and the
  variables are written once the apply is done; a refusal or a failure before leaves them as they
  were.

  Only the folder that owns the state changes the entries: from a copy, or after a hand-over,
  `allow` refuses before anything runs, and names the command the owner runs, with the blocks it
  found. `:force` does not change that.

  Takes the options of `up/1` that name the installation, its folder, its modules (`:source`) and
  the provider's account, and:

    * `:entry` — the entry's name, an installation administrator's or another holder's of a range,
      such as `office-vpn`. Defaults to the name `EhosPlatform.Server.Administrators.default_name/1`
      makes of `:default_administrator`.
    * `:addresses` — the entry's IPv4 addresses or CIDR blocks, each read by `ssh_cidr/1`.
      Defaults to this machine's public addresses, asked of `:public_address`.
  """
  @spec allow(keyword()) :: result()
  def allow(opts \\ []) do
    with {:ok, server} <- setup(opts),
         :ok <- require_vars(server),
         {:ok, name} <- entry_name(server, opts),
         {:ok, blocks} <- allowed_blocks(opts),
         :ok <- owns_entries(server, allow_args(name, blocks)),
         {:ok, entries} <- kept_entries(server),
         {:ok, changed} <- SshEntries.put(entries, name, blocks, now(server)),
         :ok <- change_entries(server, {entries, changed}, "Admitting SSH from the entry #{name}") do
      {:ok,
       %Report{
         outcome: "SSH to ehos-#{server.name} is admitted from the entry #{name}.",
         values: entry_values(changed)
       }}
    end
  end

  @doc """
  Removes one entry of `ssh_from.json`, `:entry`, a name or the block of an entry without a name,
  and stops admitting SSH from its blocks, as `allow/1` changes them (ehos-tools T-48). The last
  entry is refused: SSH would be admitted from nowhere. A warning names each block of another
  entry that shares addresses with a removed one, since SSH still admits those. Takes the options
  of `allow/1`.
  """
  @spec remove_entry(keyword()) :: result()
  def remove_entry(opts) do
    with {:ok, selector} <- selector(opts[:entry]),
         {:ok, server} <- setup(opts),
         :ok <- require_vars(server),
         :ok <- owns_entries(server, "allow --remove #{Shell.word(selector)}"),
         {:ok, entries} <- kept_entries(server),
         {:ok, kept} <- SshEntries.remove(entries, selector),
         :ok <- change_entries(server, {entries, kept}, "Removing the entry #{selector}") do
      removed = SshEntries.blocks(entries) -- SshEntries.blocks(kept)

      {:ok,
       %Report{
         outcome:
           "SSH to ehos-#{server.name} is no longer admitted from #{Enum.join(removed, ", ")}.",
         values: entry_values(kept),
         warnings: removed |> SshEntries.overlapping(kept) |> Enum.map(&still_admitted/1)
       }}
    end
  end

  @doc """
  The entries of `ssh_from.json` of the installation in `opts`, and whether this folder is a copy
  that does not own the state, whose entries are as they were when it was made (ehos-tools T-48).
  An installation from before T-48 has its last `ssh_from` as entries without a name, whose time
  is not known. One that `adopt/1` made has none until its first `up/1`, though the firewall admits
  what `adopt` found. Takes the options of `allow/1`.
  """
  @spec entries(keyword()) ::
          {:ok, %{entries: [SshEntries.entry()], copy?: boolean()}} | {:error, Failure.message()}
  def entries(opts) do
    with {:ok, server} <- setup(opts),
         :ok <- require_vars(server),
         {:ok, entries} <- listed_entries(server) do
      {:ok, %{entries: entries, copy?: not_owner(server.place) != nil}}
    end
  end

  # Another entry's block that shares addresses with a removed one still admits them.
  defp still_admitted({removed, name, block}),
    do:
      {"SSH still admits addresses of #{removed}.",
       "#{holder(name)} holds #{block}, which overlaps it."}

  defp holder(nil), do: "An entry without a name"
  defp holder(name), do: "The entry #{name}"

  # A `KeyError` would print `opts`, which can hold the state's passphrase.
  defp selector(entry) when is_binary(entry), do: {:ok, entry}

  defp selector(_none),
    do: {:error, "Give the entry to remove: its name, or the block of an entry without a name"}

  defp entry_name(server, opts) do
    case {opts[:entry], opts[:default_administrator]} do
      {name, _user} when is_binary(name) ->
        named_entry(SshEntries.check_name(name), name)

      {nil, user} when is_binary(user) ->
        default_entry_name(server, user)

      {nil, nil} ->
        {:error, no_entry_name(server)}
    end
  end

  defp named_entry(:ok, name), do: {:ok, name}
  defp named_entry(refused, _name), do: refused

  defp default_entry_name(server, user) do
    case Administrators.default_name(user) do
      {:ok, name} -> {:ok, name}
      :error -> {:error, no_entry_name(server)}
    end
  end

  defp no_entry_name(server),
    do:
      "Give the name of the entry with #{suggested(server, "allow --name NAME")}: ehosctl " <>
        "cannot make one from your user name on this computer"

  defp allowed_blocks(opts) do
    case Keyword.get(opts, :addresses, []) do
      [] -> this_machine(opts, "--address")
      given -> ssh_cidrs(given, [])
    end
  end

  defp allow_args(name, blocks),
    do: "allow --name #{name}" <> Enum.map_join(blocks, &" --address #{&1}")

  # T-48: until the state is shared and locked (eh-os#251), what a copy changes in the cloud the
  # owner's next `up` undoes, so `:force` does not take the state over here.
  defp owns_entries(server, args) do
    case not_owner(server.place) do
      nil -> :ok
      :copy -> {:error, copy_refused(server, args)}
      {:handed_over, handed_over} -> {:error, handed_over_refused(server, args, handed_over)}
    end
  end

  defp copy_refused(server, args),
    do:
      "This computer holds a copy of the installation #{server.name}, and another installation " <>
        "administrator owns its state. Ask them to run #{suggested(server, args)}: their next " <>
        "up would undo a change from a copy"

  defp handed_over_refused(server, args, handed_over),
    do:
      "You handed the installation #{server.name} over#{handed_over_at(handed_over)}, and the " <>
        "person who imported it owns its state now. Ask them to run #{suggested(server, args)}: " <>
        "their next up would undo a change from here"

  # A list writes nothing: a recorded block that `up` refuses now is shown as the folder holds it.
  defp listed_entries(server) do
    case SshEntries.read(server.dir) do
      :none -> {:ok, SshEntries.unnamed(recorded_ssh_from(server), nil)}
      read -> read
    end
  end

  defp entry_values(entries),
    do: Enum.map(entries, &{&1.name || "No name", Enum.join(&1.blocks, ", ")})

  # The plan of the SSH rule alone, from the recorded variables with the new entries' `ssh_from`,
  # read before it is applied; the entries and the variables are kept once it is.
  # sobelow_skip ["Traversal.FileModule"]
  defp change_entries(server, {before, entries}, doing) do
    plan = Path.join(server.dir, "allow.tfplan")
    next = vars_path(server) <> ".next"
    vars = Map.put(recorded_vars(server), "ssh_from", SshEntries.blocks(entries))
    target = "-target=#{Provider.ssh_rule(server.provider)}"
    planning = ["plan", "-input=false", "-out=#{plan}", "-var-file=#{next}", target]

    try do
      with :ok <- write_vars(server, vars, next),
           :ok <- init(server),
           :ok <- planning(server, vars["ssh_from"]),
           :ok <- tofu(server, planning),
           {:ok, resources} <- resource_changes(server, plan),
           :ok <- only_ssh(server, resources, {before, entries}, doing),
           :ok <- run_apply(server, plan, []) do
        server |> keep_entries(entries, next) |> applied()
      end
    after
      _removed = File.rm(plan)
      _removed = File.rm(next)
    end
  end

  defp keep_entries(server, entries, next) do
    with :ok <- server.dir |> SshEntries.write(entries) |> undone_by_up(),
         do: keep_vars(server, next)
  end

  # The plan's order: the entries are written once the apply is done, so when they cannot be, the
  # entries of before stay, from which the next `up` plans. Once they are, `up` plans from them,
  # and writes the variables again.
  defp undone_by_up(:ok), do: :ok

  defp undone_by_up({:error, message}),
    do:
      {:error,
       message <>
         ". The firewall of the server has the change already: run this again, or the next up " <>
         "undoes it"}

  defp only_ssh(server, resources, {before, entries}, doing) do
    blocks_before = SshEntries.blocks(before)
    blocks_after = SshEntries.blocks(entries)

    case SshRule.changed(
           server.provider,
           resources,
           blocks_before -- blocks_after,
           blocks_after -- blocks_before
         ) do
      [] ->
        :ok

      changed ->
        {:error,
         "#{doing} would also change #{Enum.join(changed, ", ")}. Nothing was changed. Run " <>
           "#{suggested(server, "up")}, which plans the whole server, then run this again"}
    end
  end

  @doc """
  Writes a new state for a server that exists, from the resources that its provider's module
  makes, as they are in the cloud account (ehos-tools T-39), so that every other command reaches
  the server again. For the company that owns an installation, when no installation
  administrator is left and its copy of the state is old or lost (eh-os D-208).

  It changes nothing in the cloud account. It finds the resources with
  `EhosPlatform.Server.Adopt`, writes the module's variables from them and imports each into a
  new state, encrypted under the passphrase. On Oracle Cloud, it records the instance's VNIC
  without a public IP of its own when that IP is the reserved one
  (`EhosPlatform.Server.Adopt.kept_address/1`). Then it plans: a plan that makes, removes or
  replaces a resource, or that would take the reserved address from the server, is refused, and so
  is anything before it, and a refusal leaves none of the files it wrote. A plan that changes a
  resource in place is said in a warning, with the attributes it changes: the next `up/1` applies
  it. What `EhosPlatform.Server.Adopt.find/4` found and did not refuse is said in a warning too. A
  refresh, which changes only the state, then writes the module's outputs, the address among them.
  It records `installation.json` as `up/1` does, with the key of `:ssh_key` and without the Oracle
  Cloud profile, which may only read the account, and names no installation administrator: `up/1`
  with `:provisioning_key` and `:administrator` does that next, and records the profile it uses.
  The report names the passphrase and the state as new secrets.

  It writes `ssh_from.json` with no SSH entry, since a person who left can have added a block to
  what the firewall admits: until the next `up/1`, the firewall admits what `adopt` found, and
  that `up` admits this machine's addresses alone, under the first installation administrator's
  name (ehos-tools T-49). With `:ssh_from`, each block given is an entry without a name instead.

  It refuses a folder that holds a state, variables, SSH entries or `installation.json`, and a
  module that
  makes a resource it cannot find (`EhosPlatform.Server.Adopt.known/2`), before it reads the
  account.

  Same options as `up/1`, of which it reads `:name`, `:home`, `:passphrase`, `:source`,
  `:ssh_key`, `:provider` (required: `"gcp"` or `"oci"`), the provider's place, `:ssh_from` (by
  default the addresses that the SSH firewall of the server admits), `:command`, `:name_option`,
  `:name_in_commands`, `:progress` and `:runner`.
  """
  @spec adopt(keyword()) :: result()
  def adopt(opts \\ []) do
    with {:ok, server} <- setup(opts),
         :ok <- require_provider(server),
         :ok <- no_plain_state(server),
         :ok <- nothing_kept(server),
         :ok <- Adopt.supported(server.provider),
         :ok <- adoptable_module(server),
         {:ok, provider_vars} <- Provider.variables(server.provider, opts, nil),
         :ok <- finding(server),
         {:ok, found} <-
           Adopt.find(server.provider, server.name, provider_vars,
             runner: server.runner,
             region: opts[:region],
             oci_config: opts |> Keyword.get(:oci_config, "~/.oci/config") |> Env.expand(opts)
           ),
         {:ok, ssh_from} <- adopted_ssh_from(opts, found.vars["ssh_from"]) do
      vars =
        provider_vars
        |> Map.new(fn {key, value} -> {to_string(key), value} end)
        |> Map.merge(found.vars)
        |> Map.merge(%{"name" => server.name, "ssh_from" => ssh_from})

      server
      |> adopted(vars, found, {found.vars["ssh_from"], Keyword.get(opts, :ssh_from, [])})
      |> forget_unadopted(server)
    end
  end

  # The files of an installation that a refused adoption would otherwise leave, or write over.
  @adopted [
    "terraform.tfstate",
    "terraform.tfstate.backup",
    "server.tfvars.json",
    "ssh_from.json",
    "installation.json",
    "adopt.tfplan",
    "adopt.tfstate",
    "tofu"
  ]

  # An `adopt` stopped while it pushed the corrected state can leave the state in plain text.
  # Moved aside with the folder, it would be kept, and copied with the folder.
  # sobelow_skip ["Traversal.FileModule"]
  defp no_plain_state(server) do
    pulled = Path.join(server.dir, "adopt.tfstate")

    case File.lstat(pulled) do
      {:ok, _stat} ->
        {:error,
         "ehosctl wrote nothing. #{pulled} is a copy of a state in plain text, which an " <>
           "`adopt` that stopped left. Delete it, such as `rm #{Shell.word(pulled)}`, then run " <>
           "`adopt` again"}

      {:error, _reason} ->
        :ok
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp nothing_kept(server) do
    case Enum.filter(@adopted, &File.exists?(Path.join(server.dir, &1))) do
      [] ->
        :ok

      kept ->
        {:error,
         "ehosctl wrote nothing. #{server.dir} holds #{Enum.join(kept, ", ")} already, and " <>
           "`adopt` writes a new state only in a folder without them. Move the folder aside, " <>
           "such as `mv #{Shell.word(server.dir)} #{Shell.word(server.dir <> ".old")}`, then " <>
           "run `adopt` again"}
    end
  end

  defp adoptable_module(%__MODULE__{source: nil}), do: raise(ArgumentError, @no_source)

  defp adoptable_module(server) do
    provider = Provider.name(server.provider)
    Adopt.known(server.provider, Source.resources(server.source, provider))
  end

  defp finding(server),
    do:
      step(
        server,
        "Finding the resources of ehos-#{server.name} in the account on " <>
          Provider.title(server.provider)
      )

  defp step(server, said) do
    server.progress.({:step, said})
    :ok
  end

  # The addresses given, else those the server's SSH firewall admits, held to what `up` admits.
  # eh-os D-208, T-49: the blocks the firewall admits are not the company's to keep, since a person
  # who left can have added theirs. No entry: the next `up` admits the address of the company that
  # got in, under the first administrator's name. `--ssh-from` gives the entries instead.
  defp adopted_entries(_server, [], _ssh_from), do: []
  defp adopted_entries(server, _given, ssh_from), do: SshEntries.unnamed(ssh_from, now(server))

  defp adopted_ssh_from(opts, found) do
    case Keyword.get(opts, :ssh_from, []) do
      [] -> found |> ssh_cidrs([]) |> admitted_now(found)
      given -> ssh_cidrs(given, [])
    end
  end

  defp admitted_now({:ok, []}, _found),
    do:
      {:error,
       "ehosctl wrote nothing. The firewall of the server admits SSH from no address. Give the " <>
         "addresses that it should admit with --ssh-from"}

  defp admitted_now({:ok, cidrs}, _found), do: {:ok, cidrs}

  defp admitted_now({:error, message}, found),
    do:
      {:error,
       "ehosctl wrote nothing. The firewall of the server admits SSH from " <>
         "#{Enum.join(found, ", ")}, which the module refuses: " <>
         "#{String.replace_prefix(message, "--ssh-from ", "the source ")}. Give the addresses " <>
         "that it should admit with --ssh-from"}

  defp adopted(server, vars, %{imports: imports, warnings: warnings}, {admitted, given}) do
    plan = Path.join(server.dir, "adopt.tfplan")

    with {:ok, key} <-
           public_key("The key in the metadata of the instance", vars["ssh_public_key"]),
         # Before the variables, whose `ssh_from` is what the cloud admits: a run killed in between
         # leaves no folder from which `up` would keep it (eh-os D-208).
         :ok <- private_dir(server),
         :ok <- SshEntries.write(server.dir, adopted_entries(server, given, vars["ssh_from"])),
         :ok <- write_vars(server, vars, vars_path(server)),
         :ok <- init(server),
         :ok <- import_each(server, imports),
         :ok <- own_address_kept(server),
         :ok <- step(server, "Planning ehos-#{server.name} with the new state"),
         :ok <- tofu(server, ["plan", "-input=false", "-out=#{plan}" | var_file(server)]),
         {:ok, resources} <- resource_changes(server, plan),
         {:ok, updated} <- kept_as_made(resources),
         :ok <- address_left(server, Provider.address_taken(server.provider, resources)),
         # An import writes no output; a refresh writes the address that `tunnel` and `status`
         # read, and changes nothing in the account.
         :ok <-
           tofu(server, [
             "apply",
             "-input=false",
             "-auto-approve",
             "-refresh-only" | var_file(server)
           ]),
         # The profile that read the account may only read it (`Adopt.oci_policy/1`): `up` takes
         # its own, else DEFAULT.
         place = server.provider |> Provider.place(vars) |> Map.delete("oci_profile"),
         :ok <-
           write_place(
             server,
             Map.put(place, "ssh_key", portable_path(server.ssh_key, server.user_home))
           ) do
      File.rm(plan)

      {:ok,
       %Report{
         outcome:
           "A new state describes the server ehos-#{server.name}, from the " <>
             "#{length(imports)} resources of its module in the account.",
         values:
           [
             {"Imported", Enum.map_join(imports, ", ", &elem(&1, 0))},
             {"SSH admitted from", cidrs_said(admitted)}
           ] ++
             planned_from(given, vars["ssh_from"]) ++
             [
               {"Provisioning key", key_said(key)}
             ],
         # Without --ssh-from: the company that gets in admits its own address alone, since a
         # person who left can have added theirs to the addresses SSH admits now, which the
         # values show (eh-os D-208).
         next: [command(server, "up --provisioning-key PUBLIC_KEY --administrator NAME")],
         secrets: [
           %Secret{kind: :state_passphrase, place: "EHOS_STATE_PASSPHRASE", new?: true},
           %Secret{
             kind: :encrypted_state,
             place: Path.join(server.dir, "terraform.tfstate"),
             new?: true
           }
         ],
         warnings: [found_said() | warnings] ++ in_place(updated)
       }}
    end
  end

  # The addresses --ssh-from gave the plan, when it was given.
  defp planned_from([], _planned), do: []
  defp planned_from(_given, planned), do: [{"SSH planned from", cidrs_said(planned)}]

  defp cidrs_said([]), do: "no address"
  defp cidrs_said(cidrs), do: Enum.join(cidrs, ", ")

  # The key's type and comment, which say whose it is, without its base64.
  # A comment that a terminal would act on, which a person who left can write, is left out.
  defp key_said(key) do
    case String.split(key) do
      [type, _base64, comment | _rest] ->
        if Shell.printable?(comment), do: "#{type} #{comment}", else: type

      [type | _rest] ->
        type
    end
  end

  defp import_each(server, imports) do
    Enum.reduce_while(imports, :ok, fn {address, id}, :ok ->
      step(server, "Importing #{address}")

      case tofu(server, ["import", "-input=false" | var_file(server)] ++ [address, id]) do
        :ok -> {:cont, :ok}
        refused -> {:halt, refused}
      end
    end)
  end

  # On Oracle Cloud, the import records the instance's VNIC with a public IP of its own when its
  # public IP is the reserved one, and the next apply would delete that address
  # (`EhosPlatform.Server.Adopt.kept_address/1`). The state is written again as the module makes
  # the VNIC, from a file only this user can read, which is removed after.
  defp own_address_kept(%__MODULE__{provider: :oci} = server) do
    with {:ok, state} <- pulled_state(server),
         {:ok, corrected} <- Adopt.kept_address(state) do
      push_state(server, corrected)
    else
      :unchanged -> :ok
      refused -> refused
    end
  end

  defp own_address_kept(_server), do: :ok

  defp pulled_state(server) do
    with {output, 0} <- tofu_result(server, ["state", "pull"]),
         {:ok, %{} = state} <- output |> json() |> Jason.decode() do
      {:ok, state}
    else
      {_output, status} = result when is_integer(status) -> failure("tofu state pull", result)
      {:error, :not_found} = result -> failure("tofu state pull", result)
      _other -> {:error, "`tofu state pull` did not print a state"}
    end
  end

  # The pulled state is in plain text: it is written as every private file of the installation
  # is, and removed however the push ends, an exception included.
  # sobelow_skip ["Traversal.FileModule"]
  defp push_state(server, state) do
    pulled = Path.join(server.dir, "adopt.tfstate")

    try do
      with :ok <- written(pulled, PrivateFile.write(pulled, Jason.encode_to_iodata!(state))) do
        pushed(tofu_result(server, ["state", "push", pulled]))
      end
    after
      File.rm(pulled)
    end
  end

  defp written(_pulled, :ok), do: :ok

  defp written(pulled, {:error, reason}),
    do: {:error, "#{pulled} cannot be written: #{:file.format_error(reason)}"}

  defp pushed({_output, 0}), do: :ok
  defp pushed(result), do: failure("tofu state push", result)

  defp address_left(_server, []), do: :ok

  defp address_left(server, taken) do
    {:error,
     "ehosctl wrote nothing. With the new state, the next `up` would take the reserved public " <>
       "address from ehos-#{server.name}, and the provider would delete it:\n" <>
       Enum.map_join(taken, "\n", &"  - #{&1}") <>
       "\nThe server is not as the module of this release makes it. Compare the instance's " <>
       "VNIC and the reserved public IP with the module"}
  end

  # The plan with the new state keeps every resource: one it makes, removes or replaces means the
  # module and the server differ, and the next `up` would act on that. One it changes in place is
  # named with the attributes it changes.
  defp kept_as_made(resources) do
    changes =
      for %{"address" => address, "change" => %{"actions" => actions} = change} <- resources,
          do: {address, actions, change}

    case for(
           {address, actions, _change} <- changes,
           "create" in actions or "delete" in actions,
           do: "#{address} (#{Enum.join(actions, " and ")})"
         ) do
      [] ->
        {:ok,
         for({address, ["update"], change} <- changes, do: changed_attributes(address, change))}

      refused ->
        {:error,
         "ehosctl wrote nothing. With the new state, the module would change the server in a " <>
           "way that `up` does not do in place:\n" <>
           Enum.map_join(refused, "\n", &"  - #{&1}") <>
           "\nThe server is not as the module of this release makes it. Give the release that " <>
           "made the server with --version, or compare the resources with the module"}
    end
  end

  defp changed_attributes(address, %{"before" => %{} = before, "after" => %{} = after_} = change) do
    unknown = Map.get(change, "after_unknown", %{})

    case for(
           key <- Enum.sort(Map.keys(Map.merge(before, after_))),
           before[key] != after_[key] or
             (Map.has_key?(before, key) and before[key] != nil and unknown?(unknown[key])),
           do: key
         ) do
      [] -> address
      keys -> "#{address} (#{Enum.join(keys, ", ")})"
    end
  end

  defp changed_attributes(address, _change), do: address

  # What the account holds now, a person who left among those who could set it.
  defp found_said,
    do:
      {"Check the addresses that SSH admits and the provisioning key that the server has now.",
       "A person who left can have added an address or a key. Compare them with the audit log " <>
         "of the account. The next `up` admits only the address of this computer, unless you " <>
         "give --ssh-from, and the provisioning key that you give."}

  defp in_place([]), do: []

  defp in_place(updated),
    do: [
      {"The next `up` changes these resources in place: #{Enum.join(updated, "; ")}.",
       "The module sets them otherwise. Compare each one with the audit log of the account " <>
         "before you run `up`: a person who left can have changed it, such as the keys in the " <>
         "metadata of the instance."}
    ]

  # A refused adoption leaves no file of the installation: `nothing_kept/1` found none before.
  # sobelow_skip ["Traversal.FileModule"]
  defp forget_unadopted({:ok, _report} = adopted, _server), do: adopted

  defp forget_unadopted(refused, server) do
    Enum.each(@adopted, &File.rm_rf(Path.join(server.dir, &1)))
    refused
  end

  @doc """
  Opens an SSH tunnel from `127.0.0.1:<port>` on this machine to the server's API server, in the
  background, and writes the installation's `kubeconfig` with a context `ehos-<name>` pointing
  at it. A tunnel already open is kept. Same options as `up/1`, and `:port`, which defaults to the
  port this installation's open tunnel holds, else the first from #{@default_port} that no other
  installation's open tunnel holds. The report names the SSH key and the kubeconfig in `secrets`,
  the kubeconfig new when its client certificate and key differ from those in the file before, or
  there was none.

  The kubeconfig's credential depends on the installation administrator this workstation acts as
  (eh-os D-199): the person whose line on the server holds the key this workstation logs in with,
  which `tunnel` records in `installation.json`, or `:administrator`, whose line must hold it
  (`EhosPlatform.Server.Administrators.acting/3`):

    * with one, their own Ed25519 key and a certificate for their Kubernetes user, issued for 12
      hours through the CSR API (`EhosPlatform.Server.ClientCertificate`). The certificate in the
      kubeconfig is kept while the client CA signed it and it has an hour left;
    * with none, as when that key is on no person's line while the server still has the key
      that every administrator shares, or no person yet, a copy of k3s's admin file, with a
      warning that says how to get a certificate of one's own. Otherwise a key on no person's
      line is refused.

  When the server cannot list its administrators, as while k3s restarts, `tunnel` still opens the
  tunnel for a workstation that records an administrator whose certificate in the kubeconfig the
  client CA signed and has an hour left, and warns; otherwise it fails with the read's failure.
  """
  @spec tunnel(keyword()) :: result()
  def tunnel(opts \\ []) do
    with {:ok, server} <- setup(opts),
         port = Keyword.get_lazy(opts, :port, fn -> default_port(server) end),
         :ok <- administrator_named(opts),
         :ok <- require_vars(server),
         :ok <- require_state(server),
         :ok <- init(server),
         {:ok, address} <- refreshed_address(server),
         {:ok, server, warnings, kept} <- acting_or_kept(server, address, opts[:administrator]),
         :ok <- open(server, address, port),
         {:ok, written} <- write_kubeconfig(server, address, port, kept) do
      kubeconfig = kubeconfig_path(server)

      {:ok,
       %Report{
         outcome: "The tunnel to the API server of ehos-#{server.name} is open.",
         values:
           [{"Address", "127.0.0.1:#{port}"}, {"Context", context(server)}] ++ written.values,
         next: [
           "kubectl --kubeconfig #{Shell.word(kubeconfig)} --context #{context(server)} get nodes",
           command(server, "tunnel --close")
         ],
         secrets: [
           %Secret{kind: ssh_key_kind(server), place: server.ssh_key},
           %Secret{kind: written.kind, place: kubeconfig, new?: written.new?}
         ],
         warnings: written.warnings ++ warnings
       }}
    end
  end

  # The administrators the server holds decide whom this workstation acts as, and the warnings
  # about them. A server that cannot say, as while k3s restarts, still gets a tunnel, the time a
  # person needs it most, when the folder records an administrator, this workstation logs in with
  # the key it records, and the kubeconfig holds that administrator's certificate, which the client
  # CA signed and which has an hour left: `write_kubeconfig/4` writes that certificate again, and
  # issues none. Never k3s's admin file, which only a server read as keeping the shared key gives.
  defp acting_or_kept(server, address, name),
    do: server |> Administrators.read(address) |> acted(server, address, name)

  defp acted({:ok, state}, server, _address, name) do
    with {:ok, acting} <- Administrators.acting(server, state, name),
         {:ok, server} <- act_as(server, acting),
         do: {:ok, server, Administrators.listing(state).counted, nil}
  end

  defp acted({:error, message}, server, address, name),
    do: kept(server, address, administrator(server), name, message)

  defp kept(server, address, {recorded, id}, name, message) when name in [nil, recorded] do
    if own_key?(server),
      do:
        server
        |> ClientCertificate.read_cas(address)
        |> kept_for(server, {recorded, Administrators.user(recorded, id)}, message),
      else: {:error, message}
  end

  defp kept(_server, _address, _recorded, _name, message), do: {:error, message}

  # The key this workstation logs in with is the one whose line named the administrator, by its
  # fingerprint, so the report does not call another key at the same path, as the shared one,
  # theirs.
  defp own_key?(%{place: %{"administrator_key" => fingerprint}} = server)
       when is_binary(fingerprint),
       do: Administrators.fingerprint(server) == fingerprint

  defp own_key?(_server), do: false

  # A CA that cannot be read either leaves the read's own failure to say.
  defp kept_for({:ok, cas}, server, {name, user}, message) do
    {certificate, key} = server |> kubeconfig_path() |> previous_client()
    kept = %{name: name, user: user, cas: cas, certificate: certificate, key: key}

    certificate
    |> ClientCertificate.usable?(key, user, cas.client, server.clock.utc_now())
    |> kept_certificate(server, kept, message)
  end

  defp kept_for({:error, _unread}, _server, _user, message), do: {:error, message}

  # The read's hint, after its first line, is left out: the tunnel reached the server over SSH
  # after the read, so admitting this machine or giving another key would not help.
  defp kept_certificate(true, server, kept, message) do
    {said, printed} = Failure.parts(message)
    [said | _hint] = String.split(said, "\n", parts: 2)

    {:ok, server,
     [
       {"The tunnel uses the certificate of #{kept.name} (#{kept.user}) that the kubeconfig " <>
          "holds, because ehosctl could not read the installation administrators of " <>
          "ehos-#{server.name}.",
        "#{said} The certificate works until it expires, or until an installation administrator " <>
          "removes #{kept.name}. Run the command again when the cluster answers." <>
          Enum.map_join(printed, &printed_line/1)}
     ], kept}
  end

  defp kept_certificate(false, _server, _kept, message), do: {:error, message}

  # The last line a program printed, which says why it failed; what the read printed before it
  # can be the whole of authorized_keys and every binding.
  defp printed_line({program, output}) do
    last = output |> String.split("\n", trim: true) |> List.last("") |> String.slice(0, 300)
    "\n#{program}: #{String.trim(last)}"
  end

  # eh-os D-199: the line on the server that holds this workstation's key decides the installation
  # administrator it acts as, in place of what a folder records: a folder copied from another
  # workstation, as a handover does, names the giver, whose certificate this one must not get, and
  # a person removed and added again has a new id. A key on no person's line, as the key that
  # every administrator shares, acts as nobody.
  defp act_as(server, nil) do
    with :ok <- forget_administrator(server) do
      place = Map.drop(server.place || %{}, @administrator_keys)
      {:ok, %{server | place: place}}
    end
  end

  defp act_as(server, {name, id, fingerprint}) do
    with :ok <- record_administrator(server, name, id),
         # The key the server took for this administrator, in place of the one a copy names.
         :ok <- record_key(server),
         :ok <- record_fingerprint(server, fingerprint) do
      place =
        Map.merge(server.place || %{}, %{
          "administrator" => name,
          "administrator_id" => id,
          "administrator_key" => fingerprint
        })

      {:ok, %{server | place: Map.delete(place, "administrator_pending")}}
    end
  end

  # The fingerprint of the key whose line on the server named the administrator, as `acting/3`
  # matched it rather than as the key files read now, so that a tunnel opened without reading the
  # server keeps their certificate only for that key, at whatever path.
  defp record_fingerprint(server, fingerprint) do
    with {:ok, %{} = place} <- recorded_place(server.dir),
         do: write_place(server, Map.put(place, "administrator_key", fingerprint))
  end

  # The key of a workstation that acts as an installation administrator is its own; without one,
  # it is the key every administrator shared before eh-os D-199.
  defp ssh_key_kind(server), do: if(administrator(server), do: :ssh_key, else: :shared_ssh_key)

  @doc "Closes the tunnel `tunnel/1` opened. Same options as `up/1`."
  @spec close_tunnel(keyword()) :: result()
  def close_tunnel(opts \\ []) do
    with {:ok, server} <- setup(opts) do
      case close(server) do
        :ok ->
          {:ok, %Report{outcome: "The tunnel to ehos-#{server.name} is closed."}}

        :not_open ->
          {:ok, %Report{outcome: "No tunnel to ehos-#{server.name} is open.", ending: :unchanged}}

        :timeout ->
          {:error, wedged(server)}
      end
    end
  end

  # The node's resources first, each on a line of its own, and the connections Traefik refused in
  # the last hour (eh-os D-229), then a line `---`, then what the first boot says, another `---`,
  # and the nodes as JSON, which `ehosctl` prints as a short table (ehos-tools#1970); the script
  # ends 0 whatever Kubernetes did. Traefik has no metric of
  # refusals: each is a line of its log, naming the address, 127.0.0.1 for the bound of all.
  @no_answer "Kubernetes did not answer."

  @status_script "printf 'cpus %s\\n' \"$(nproc)\"; " <>
                   "awk '/^(MemTotal|MemAvailable):/ {print $1, $2}' /proc/meminfo; " <>
                   "printf 'load %s\\n' \"$(cut -d' ' -f1-3 /proc/loadavg)\"; " <>
                   "{ sudo k3s kubectl logs --request-timeout=30s -n ehos-ingress " <>
                   "-l app.kubernetes.io/name=traefik --since=1h --tail=-1 2>/dev/null || " <>
                   "echo unread; } | awk 'match($0, /max number of connections reached for " <>
                   "[0-9a-fA-F.:]+/) {n++; last=substr($0, RSTART+38, RLENGTH-38)} /^unread$/ " <>
                   "{unread=1} END {if (unread) print \"refused unread\"; " <>
                   "else print \"refused\", n+0, last}'; echo ---; " <>
                   "cloud-init status; echo ---; " <>
                   "sudo k3s kubectl get --request-timeout=30s nodes -o json 2>&1 || " <>
                   "echo '#{@no_answer}'"

  # The line before what `EhosPlatform.RecoveryCheck.script/0` prints, after the rest.
  @kit_line "--- recovery kit"

  @doc """
  The server's address, its CPUs, memory and load, the connections Traefik refused in the last
  hour, how its first boot ended, and its Kubernetes node, read over SSH. The node's resources
  come from `/proc`, before Kubernetes is asked, so they are reported when k3s or EHOS is stopped
  (D-87); a Kubernetes that does not answer is said so.

  It also gives the date of the last recovery kit, and warns when the keys that the installation
  uses are not that kit's (`EhosPlatform.RecoveryCheck`). The keys are hashed on the server, and
  only the hashes leave it. Same options as `up/1`.
  """
  @spec status(keyword()) :: result()
  def status(opts \\ []) do
    with {:ok, server} <- setup(opts),
         :ok <- require_vars(server),
         :ok <- require_state(server),
         :ok <- init(server),
         {:ok, address} <- refreshed_address(server) do
      script = "#{@status_script}; echo '#{@kit_line}'; #{RecoveryCheck.script()}"

      case ssh(server, address, [script]) do
        {output, 0} ->
          {output, kit} = kit_check(output)
          read = status_report(output, server.clock.utc_now())

          {:ok,
           %Report{
             read
             | outcome: "The server ehos-#{server.name} answered.",
               values: [{"Address", address} | read.values] ++ [RecoveryCheck.value(kit)],
               warnings: RecoveryCheck.warnings(kit, server.name)
           }}

        {output, 255} ->
          {:error, "`ssh` could not reach #{address}:\n" <> output <> ssh_hint(server, output)}

        result ->
          failure("ssh", result)
      end
    end
  end

  defp kit_check(output) do
    case String.split(output, ~r/^#{@kit_line}\n/m, parts: 2) do
      [status, kit] -> {status, RecoveryCheck.answered(kit)}
      [status] -> {status, RecoveryCheck.answered("")}
    end
  end

  @doc ~S"""
  What `status/1`'s script printed, without the recovery kit's part, at the time `now`: the
  node's resources as labelled values, the nodes as a table, and what cloud-init printed, with
  the command that printed it. The table gives each node's name, its state, its version of
  Kubernetes and its age. When Kubernetes did not answer, or printed something else than its
  nodes, what `kubectl` printed takes the table's place. Output in another form is returned
  whole, as the script's.

      iex> EhosPlatform.Server.status_report(
      ...>   "cpus 2\nMemTotal: 12249180\nMemAvailable: 10276344\nload 0.15 0.10 0.05\n" <>
      ...>     "refused 0 \n---\nstatus: done\n---\n" <>
      ...>     ~s({"items": [{"metadata": {"name": "ehos", "creationTimestamp": "2026-10-01T09:00:00Z"},) <>
      ...>     ~s("status": {"conditions": [{"type": "Ready", "status": "True"}],) <>
      ...>     ~s("nodeInfo": {"kubeletVersion": "v1.37.1+k3s1"}}}]}\n),
      ...>   ~U[2026-12-30 12:00:00Z]
      ...> )
      %EhosPlatform.Report{
        outcome: "",
        values: [
          {"CPU", "2, load 0.15 0.10 0.05 (1, 5 and 15 minutes)"},
          {"Memory", "9.8 GiB available of 11.7 GiB"},
          {"Refused connections", "none in the current log of Traefik, which can start less than 1 hour ago"}
        ],
        tables: [{"Nodes", ["NAME", "STATE", "VERSION", "AGE"], [["ehos", "Ready", "v1.37.1+k3s1", "90d"]]}],
        tool_output: [{"cloud-init status", "status: done\n"}]
      }
  """
  @spec status_report(String.t(), DateTime.t()) :: Report.t()
  def status_report(output, now) do
    case String.split(output, ~r/^---\n/m, parts: 3) do
      [head, boot, nodes] ->
        {tables, tool_output} = nodes(nodes, now)

        %Report{
          outcome: "",
          values: resources(head),
          tables: tables,
          tool_output: [{"cloud-init status", boot} | tool_output]
        }

      _other ->
        %Report{outcome: "", tool_output: [{"the status script", output}]}
    end
  end

  defp nodes(printed, now) do
    if String.ends_with?(String.trim_trailing(printed), @no_answer),
      do: {[], [{"kubectl get nodes", printed}]},
      else: node_table(Install.object_in(printed), printed, now)
  end

  defp node_table({:ok, %{"items" => items}}, _printed, now) when is_list(items) do
    rows = for %{} = node <- items, do: node_row(node, now)
    {[{"Nodes", ~w(NAME STATE VERSION AGE), rows}], []}
  end

  defp node_table(_unread, printed, _now), do: {[], [{"kubectl get nodes", printed}]}

  # A field of an unexpected shape reads as "not read", rather than stopping the command.
  defp node_row(node, now) do
    metadata = map_at(node, "metadata")
    status = map_at(node, "status")

    [
      text(metadata["name"]),
      node_state(status, map_at(node, "spec")),
      text(map_at(status, "nodeInfo")["kubeletVersion"]),
      age(metadata["creationTimestamp"], now)
    ]
  end

  defp map_at(map, key) do
    case map[key] do
      %{} = value -> value
      _other -> %{}
    end
  end

  # kubectl's own state of a node: Ready when its condition Ready holds, NotReady when it does
  # not or is unknown, Unknown when the node has none, and SchedulingDisabled after it when the
  # node is cordoned. This report adds after it each other condition that holds, as
  # DiskPressure, which kubectl leaves out.
  defp node_state(status, spec) do
    conditions =
      for %{"type" => type} = condition <- List.wrap(status["conditions"]),
          is_binary(type),
          do: {type, condition["status"]}

    ready =
      case List.keyfind(conditions, "Ready", 0) do
        {"Ready", "True"} -> "Ready"
        {"Ready", _other} -> "NotReady"
        nil -> "Unknown"
      end

    cordoned = if spec["unschedulable"] == true, do: ["SchedulingDisabled"], else: []
    held = for {type, "True"} <- conditions, type != "Ready", do: type

    Enum.join([ready | cordoned ++ held], ",")
  end

  defp age(created, now) when is_binary(created) do
    case DateTime.from_iso8601(created) do
      {:ok, created, _offset} -> human_duration(DateTime.diff(now, created))
      {:error, _reason} -> "not read"
    end
  end

  defp age(_created, _now), do: "not read"

  # kubectl's age, as `HumanDuration` in Kubernetes' apimachinery writes it: precise while it is
  # short, coarser as it grows. A creation ahead of this machine's clock reads as 0s.
  defp human_duration(seconds) when seconds < 0, do: "0s"
  defp human_duration(seconds) when seconds < 120, do: "#{seconds}s"
  defp human_duration(seconds) when seconds < 600, do: units(seconds, 60, "m", 1, "s")
  defp human_duration(seconds) when seconds < 3 * 3600, do: "#{div(seconds, 60)}m"
  defp human_duration(seconds) when seconds < 8 * 3600, do: units(seconds, 3600, "h", 60, "m")
  defp human_duration(seconds) when seconds < 48 * 3600, do: "#{div(seconds, 3600)}h"

  defp human_duration(seconds) when seconds < 8 * 86_400,
    do: units(seconds, 86_400, "d", 3600, "h")

  defp human_duration(seconds) when seconds < 2 * 365 * 86_400, do: "#{div(seconds, 86_400)}d"

  defp human_duration(seconds) when seconds < 8 * 365 * 86_400,
    do: units(div(seconds, 86_400), 365, "y", 1, "d")

  defp human_duration(seconds), do: "#{div(seconds, 365 * 86_400)}y"

  # The whole `big` units and the whole `small` units left over, the second left out when 0.
  defp units(count, big, big_unit, small, small_unit) do
    case div(rem(count, big), small) do
      0 -> "#{div(count, big)}#{big_unit}"
      rest -> "#{div(count, big)}#{big_unit}#{rest}#{small_unit}"
    end
  end

  defp text(value) when is_binary(value) and value != "", do: value
  defp text(_value), do: "not read"

  defp resources(head) do
    read =
      for line <- String.split(head, "\n", trim: true),
          [key | values] <- [String.split(line)],
          into: %{},
          do: {key, values}

    cpu =
      case {read["cpus"], read["load"]} do
        {[cpus], [_, _, _] = load} ->
          "#{cpus}, load #{Enum.join(load, " ")} (1, 5 and 15 minutes)"

        _unread ->
          "not read"
      end

    memory =
      with [total] <- read["MemTotal:"],
           [available] <- read["MemAvailable:"],
           {total, ""} <- Integer.parse(total),
           {available, ""} <- Integer.parse(available) do
        "#{gib(available)} GiB available of #{gib(total)} GiB"
      else
        _unread -> "not read"
      end

    [{"CPU", cpu}, {"Memory", memory}, {"Refused connections", refused(read["refused"])}]
  end

  # eh-os D-229: a refusal for 127.0.0.1 is the bound of all addresses together. "At least":
  # the kubelet rotates the log, and the lines before its current file are not read.
  defp refused(["0"]),
    do: "none in the current log of Traefik, which can start less than 1 hour ago"

  defp refused([count, "127.0.0.1"]),
    do: "at least #{count} in the last hour, the last when all addresses together held the most"

  defp refused([count, address]),
    do: "at least #{count} in the last hour, the last from #{address}"

  defp refused(_unread), do: "not read"

  # /proc/meminfo counts in kB, which are KiB.
  defp gib(kib), do: :erlang.float_to_binary(kib / 1_048_576, decimals: 1)

  @doc """
  Runs `command`, a shell line, on the server over SSH as `status/1` does, and returns what it
  printed and its exit status, 255 when SSH itself failed. For `mix ehos.server.check`, which
  restarts the server and waits for it to answer again (eh-os#259). `command` runs in the server's
  shell: callers pass fixed commands, never a value from elsewhere. Same options as `up/1`, and
  `:address`, the server's address when the caller knows it, which spares reading OpenTofu's
  state on every call of a poll.
  """
  @spec remote(keyword(), String.t()) ::
          {:ok, CommandRunner.result()} | {:error, Failure.message()}
  def remote(opts, command) do
    with {:ok, server} <- setup(opts),
         :ok <- require_vars(server),
         {:ok, address} <- known_address(server, opts[:address]) do
      case ssh(server, address, [command]) do
        {output, status} when is_integer(status) -> {:ok, {output, status}}
        result -> failure("ssh", result)
      end
    end
  end

  defp known_address(server, nil), do: with(:ok <- init(server), do: address(server))
  defp known_address(_server, address), do: {:ok, address}

  @doc """
  The installation's server and its address from the state, for a command that works over SSH
  alone, as `EhosPlatform.Server.Administrators` does (eh-os D-199). It runs `tofu init` and
  `tofu output`, which read the state with its passphrase and need no cloud credential, so it
  reads the address the last apply saw rather than asking the provider. Same options as `up/1`.
  """
  @spec connect(keyword()) :: {:ok, t(), String.t()} | {:error, Failure.message()}
  def connect(opts) do
    with {:ok, server} <- setup(opts),
         :ok <- require_vars(server),
         :ok <- init(server),
         {:ok, address} <- address(server),
         do: {:ok, server, address}
  end

  @doc """
  Runs `command`, a fixed shell line, on the server at `address` over SSH, and returns what it
  printed and its exit status, 255 when SSH itself failed. A value from elsewhere never goes in
  `command`: it goes in `:input`, which the remote command reads on its standard input.

  ## Options

    * `:input` — what the command reads on its standard input. It goes through a file readable by
      this user alone, which is removed after the command. None: SSH's own standard input.
    * `:fresh` — `true` opens a connection of its own, never one an SSH control master in the
      operator's `~/.ssh/config` holds, so that the server asks for the key again.
  """
  @spec on_server(t(), String.t(), String.t(), keyword()) ::
          CommandRunner.result() | {:error, :not_found}
  def on_server(server, address, command, opts \\ []) do
    fresh = if opts[:fresh], do: ["-o", "ControlMaster=no", "-o", "ControlPath=none"], else: []
    args = ssh_options(server) ++ fresh ++ ["#{@user}@#{address}", command]

    case opts[:input] do
      nil ->
        server.runner.run("ssh", args)

      input ->
        TmpDir.with_tmp_dir("ehos-ssh", fn dir ->
          path = Path.join(dir, "input")
          File.write!(path, input)
          server.runner.run("sh", ["-c", ~S(exec ssh "$@" <"$0"), path | args])
        end)
    end
  end

  @doc """
  The public key every new server takes on its first boot, the provisioning key (eh-os D-199):
  `ssh_public_key` in the variables `up` recorded, or `nil` before the first `up`.
  """
  @spec provisioning_key(t()) :: String.t() | nil
  def provisioning_key(server) do
    case recorded_vars(server) do
      %{"ssh_public_key" => key} when is_binary(key) -> key
      _none -> nil
    end
  end

  @doc """
  Records in `installation.json` the installation administrator this workstation acts as, their
  `name` and `id` (eh-os D-199), beside `ssh_key`.
  """
  @spec record_administrator(t(), String.t(), String.t()) :: :ok | {:error, Failure.message()}
  def record_administrator(server, name, id) do
    with {:ok, %{} = place} <- recorded_place(server.dir) do
      place
      |> Map.merge(%{"administrator" => name, "administrator_id" => id})
      |> Map.drop(["administrator_pending", "provisioning_replaced"])
      |> then(&write_place(server, &1))
    end
  end

  @doc """
  The installation administrator this workstation acts as, `{name, id}` from `installation.json`,
  or `nil` when it records none.
  """
  @spec administrator(t()) :: {String.t(), String.t()} | nil
  def administrator(server) do
    case server.place do
      %{"administrator" => name, "administrator_id" => id}
      when is_binary(name) and is_binary(id) ->
        {name, id}

      _none ->
        nil
    end
  end

  @doc """
  Whether `name` may name an installation: 2 to 16 lowercase letters, digits and hyphens,
  starting with a letter, as the OpenTofu module's variable requires.
  """
  @spec valid_name?(term()) :: boolean()
  def valid_name?(name), do: is_binary(name) and name =~ ~r/\A[a-z][a-z0-9-]{0,14}[a-z0-9]\z/

  @doc """
  Whether `passphrase` may encrypt an installation's state: at least 16 characters.

      iex> EhosPlatform.Server.valid_passphrase?("correct horse battery")
      true

      iex> EhosPlatform.Server.valid_passphrase?(nil)
      false
  """
  @spec valid_passphrase?(term()) :: boolean()
  def valid_passphrase?(passphrase), do: is_binary(passphrase) and String.length(passphrase) >= 16

  @doc "Says what `valid_name?/1` requires."
  @spec name_rule() :: String.t()
  def name_rule, do: "The installation's name is 2 to 16 lowercase letters, digits and hyphens"

  @doc """
  The installation's directory, `<home>/<name>`, from the options of `up/1`. A `:home` under `~`,
  as the default `~/.ehos` is, is under the operator's home directory (`EhosPlatform.Env.home/1`).

      iex> EhosPlatform.Server.dir(home: "/srv/ehos", name: "check")
      "/srv/ehos/check"
  """
  @spec dir(keyword()) :: Path.t()
  def dir(opts) do
    opts
    |> Keyword.get(:home, "~/.ehos")
    |> Env.expand(opts)
    |> Path.join(Keyword.get(opts, :name, @default_name))
  end

  @doc """
  Whether `up/1` would make the server in a cloud the operator named: `:ok` for an installation that
  records its provider, or when `:provider` names one, and `up/1`'s refusal otherwise (eh-os D-126),
  as `{:error, kind, message}`. The kind is `:invalid` for what the command line can change (the
  name, no provider, another provider than the recorded one) and `:failed` for an installation's
  record that cannot be read (ehos-tools#345). Reads only the installation's files, so a caller can
  refuse before it downloads anything. Takes `:name`, `:home` and `:provider`, as `up/1` does.
  """
  @spec provider_named(keyword()) :: :ok | {:error, :invalid | :failed, String.t()}
  def provider_named(opts) do
    name = Keyword.get(opts, :name, @default_name)
    dir = dir(opts)

    with {:name, true} <- {:name, valid_name?(name)},
         {:place, {:ok, place}} <- {:place, recorded_place(dir)},
         {:place, :ok} <- {:place, record_kept(dir)},
         {:ok, provider} <- provider(place, dir, name, opts),
         :ok <- require_provider(%{provider: provider, name: name}) do
      :ok
    else
      {:name, false} -> {:error, :invalid, name_rule()}
      {:place, {:error, message}} -> {:error, :failed, message}
      {:error, message} -> {:error, :invalid, message}
    end
  end

  @doc """
  What the installation in `dir` is, for the chart's `installation` value (D-90): `name`, and what
  `up` recorded of it, its `provider` and `region` from `installation.json` and its `size` from
  the variables, in the provider's own terms (D-84). A size `up` was not given is the module's
  default, which is not recorded and is left out; the nodes' capacity shows it.
  """
  @spec description(Path.t(), String.t()) ::
          {:ok, %{String.t() => String.t()}} | {:error, Failure.message()}
  def description(dir, name) do
    with {:ok, place} <- recorded_place(dir) do
      vars = recorded_vars(%{dir: dir})

      described =
        case place do
          %{"provider" => provider} ->
            %{"provider" => provider, "region" => place["region"], "size" => size(provider, vars)}

          nil ->
            %{}
        end

      {:ok,
       described
       |> Map.put("name", name)
       |> Map.reject(fn {_key, value} -> value in [nil, ""] end)}
    end
  end

  defp size("oci", vars) do
    [{vars["ocpus"], "OCPUs"}, {vars["memory_gbs"], "GB"}]
    |> Enum.reject(fn {amount, _unit} -> is_nil(amount) end)
    |> Enum.map_join(", ", fn {amount, unit} -> "#{amount} #{unit}" end)
  end

  defp size("aws", vars), do: vars["instance_type"]
  defp size("gcp", vars), do: vars["machine_type"]
  defp size("ovh", vars), do: vars["flavor_name"]
  defp size(_provider, _vars), do: nil

  @doc """
  The private key a command logs in with when it is given none and `up` recorded none.

      iex> EhosPlatform.Server.default_key()
      "~/.ssh/ehos_oci"
  """
  @spec default_key() :: String.t()
  def default_key, do: @default_key

  @doc """
  Whether `up/1` made the installation, so `down/1` has something to remove: its variables were
  kept, which `up/1` does only after it recorded where the server is, or it is an Oracle one made
  before D-83, with its variables and a state. Variables alone, as an older `up` that stopped before
  anything was made left them, are not an installation (ehos-tools#345). A record that cannot be
  read counts as one, so the command that reads it says why. Same options as `up/1`.
  """
  @spec made?(keyword()) :: boolean()
  # The installation's directory is the operator's own, under `~/.ehos`.
  # sobelow_skip ["Traversal.FileModule"]
  def made?(opts) do
    dir = dir(opts)

    # One whose record was lost still is, so its commands say to restore the record.
    File.exists?(vars_path(%{dir: dir})) and
      (recorded_place(dir) != {:ok, nil} or record_kept(dir) != :ok)
  end

  defp setup(opts) do
    check_options!(opts)
    name = Keyword.get(opts, :name, @default_name)

    passphrase = passphrase(opts)

    cond do
      not valid_name?(name) ->
        {:error, name_rule()}

      not valid_passphrase?(passphrase) ->
        {:error,
         "Set EHOS_STATE_PASSPHRASE to the passphrase of this installation's state, at least 16 " <>
           "characters. It encrypts OpenTofu's state (D-77); keep it where you keep passwords"}

      true ->
        dir = dir(opts)
        user_home = Env.home(opts)

        with :ok <- given_key(opts[:ssh_key]),
             {:ok, place} <- recorded_place(dir),
             {:ok, provider} <- provider(place, dir, name, opts),
             :ok <- same_options(place, name, opts) do
          {:ok,
           %__MODULE__{
             name: name,
             provider: provider,
             # What OpenTofu's environment takes out or is handed, from the same options the
             # module's variables come from, so the credentials checked are the ones it uses.
             provider_env: if(provider, do: Provider.env(provider, opts), else: []),
             place: place,
             dir: dir,
             passphrase: passphrase,
             ssh_key:
               Env.expand_home(
                 opts[:ssh_key] || recorded_key(place) || @default_key,
                 user_home
               ),
             user_home: user_home,
             # Taken from the record, not given: a key that is not here was made elsewhere.
             key_recorded: opts[:ssh_key] == nil and recorded_key(place) != nil,
             source: Keyword.get(opts, :source),
             runner: Keyword.get(opts, :runner, CommandRunnerImpl),
             progress: Keyword.get(opts, :progress, fn _event -> :ok end),
             clock: Keyword.get(opts, :clock, ClockImpl),
             command: required!(opts, :command),
             name_option: required!(opts, :name_option),
             name_in_commands: Keyword.get(opts, :name_in_commands, false)
           }}
        end
    end
  end

  # `up` records the key it is given, and every command reads it back by `key_kept/2`'s rule.
  defp given_key(key) when is_binary(key) do
    if Shell.printable?(key),
      do: :ok,
      else:
        {:error,
         "The path --ssh-key gives holds a control or format character, or is not UTF-8. Give " <>
           "the path of the private key as a terminal shows it"}
  end

  defp given_key(_none), do: :ok

  # Options that took a function until T-20 made each a module. A caller that still gives one
  # would have it ignored, and wait for real or ask the network from its tests, so it is refused
  # by name.
  @replaced [
    sleep: ":clock, a module that implements EhosPlatform.Clock",
    detect_address: ":public_address, a module that implements EhosPlatform.PublicAddress"
  ]

  @doc false
  # Raises `ArgumentError`, before anything runs, when `opts` gives one of the options `replaced`
  # names, saying what replaced it, or an `:env` that is not a module (`EhosPlatform.Env.from/1`),
  # so a bad `:env` read only on some paths fails on all of them.
  @spec check_options!(keyword(), [atom()]) :: :ok
  def check_options!(opts, replaced \\ Keyword.keys(@replaced)) do
    case Enum.find(replaced, &Keyword.has_key?(opts, &1)) do
      nil ->
        _env = Env.from(opts)
        :ok

      key ->
        raise ArgumentError,
              "#{inspect(key)} is no longer taken; give #{Keyword.fetch!(@replaced, key)}"
    end
  end

  @doc """
  The passphrase of the installation's state: `opts[:passphrase]`, else `EHOS_STATE_PASSPHRASE`
  from `opts[:env]`'s `EhosPlatform.Env`. `nil` when neither is set; `valid_passphrase?/1` says
  whether it will do.
  """
  @spec passphrase(keyword()) :: String.t() | nil
  def passphrase(opts) do
    Keyword.get_lazy(opts, :passphrase, fn ->
      Env.from(opts).get("EHOS_STATE_PASSPHRASE")
    end)
  end

  # Where `up` made the server, or, for an installation made before D-83, Oracle with its
  # variables: none of those has an installation.json, and every one has a tenancy and a state. A
  # first `up` that failed before anything was made left variables but no state, and binds
  # nothing. A file that cannot be read is refused rather than guessed at, since a wrong provider
  # would run another module against this state.
  # sobelow_skip ["Traversal.FileModule"]
  defp recorded_place(dir) do
    path = Path.join(dir, "installation.json")

    case File.read(path) do
      {:ok, contents} ->
        case Jason.decode(contents) do
          {:ok, %{"provider" => provider} = place} when is_binary(provider) ->
            key_kept(place, path)

          _other ->
            {:error, "#{path} cannot be read as an installation's place; restore it"}
        end

      {:error, :enoent} ->
        with true <- File.exists?(Path.join(dir, "terraform.tfstate")),
             {:ok, contents} <- File.read(Path.join(dir, "server.tfvars.json")),
             {:ok, %{"tenancy_ocid" => _} = vars} <- Jason.decode(contents) do
          {:ok, Provider.place(:oci, vars)}
        else
          _none -> {:ok, nil}
        end

      {:error, reason} ->
        {:error, "#{path} cannot be read: #{:file.format_error(reason)}"}
    end
  end

  # A recorded key is a path as `up` writes it, absolute or from `~/`, without `..`, and with
  # nothing a terminal acts on, since SSH is given it and messages show it: anything else was not
  # written by `up`.
  defp key_kept(%{"ssh_key" => key} = place, path) do
    if is_binary(key) and key_path?(key),
      do: {:ok, place},
      else: {:error, "#{path} holds an ssh_key that is not a path; restore it"}
  end

  defp key_kept(place, _path), do: {:ok, place}

  defp key_path?(key) do
    Shell.printable?(key) and (String.starts_with?(key, "/") or String.starts_with?(key, "~/")) and
      ".." not in Path.split(key)
  end

  # An installation stays on the provider it was made on; one not made yet takes the one asked, and
  # has none when none was asked: no cloud is chosen for the operator.
  defp provider(place, dir, name, opts), do: provider(place, dir, name, opts[:provider], opts)

  defp provider(nil, _dir, _name, nil, _opts), do: {:ok, nil}
  defp provider(nil, _dir, _name, asked, _opts), do: Provider.parse(asked)

  defp provider(%{"provider" => recorded}, _dir, _name, asked, _opts)
       when asked in [nil, recorded],
       do: Provider.parse(recorded)

  defp provider(%{"provider" => recorded}, dir, name, asked, opts) do
    name_option = required!(opts, :name_option)
    down = suggested(Keyword.put(opts, :name, name), "down")

    with {:ok, _asked} <- Provider.parse(asked) do
      {:error,
       "ehos-#{name} is on #{recorded}, not #{asked}. Choose another #{name_option} for a " <>
         "server on #{asked}; once #{down} has removed this one, #{dir} can be deleted"}
    end
  end

  # A region or project given on any command is held to the recorded one: `down` or `status`
  # with another would otherwise read as if it were this installation's.
  defp same_options(nil, _name, _opts), do: :ok

  defp same_options(place, name, opts) do
    given = %{"region" => opts[:region], "project" => opts[:gcp_project]}

    case for(
           {key, value} <- given,
           value != nil,
           Map.has_key?(place, key),
           place[key] != value,
           do: "#{key} #{place[key]} → #{value}"
         ) do
      [] -> :ok
      moved -> {:error, moved_message(name, moved, required!(opts, :name_option))}
    end
  end

  # Another account or region than the recorded one is another server (`Provider.identity/1`).
  defp same_place(server, vars) do
    case Provider.moved(server.provider, server.place, vars) do
      [] -> :ok
      moved -> {:error, moved_message(server.name, moved, server.name_option)}
    end
  end

  defp moved_message(name, moved, name_option) do
    "ehos-#{name} was made in another place than this asks (#{Enum.join(moved, ", ")}): that " <>
      "would make a second server and leave the first running where no command reaches it. " <>
      "Nothing was changed. Give the options it was made with (on Oracle, the profile in " <>
      "~/.oci/config it was made with), or choose another #{name_option}"
  end

  # A command the operator can run next, quoted, as they run these commands (`:command`), and
  # naming the installation when the caller asks (`:name_in_commands`): without it, the command
  # reaches whichever installation is the operator's default when they run it.
  defp suggested(opts, args) when is_list(opts), do: suggested(naming(opts), args)

  defp suggested(server, args), do: "`#{command(server, args)}`"

  # A required option, refused by its name alone: `opts` can hold the state's passphrase, and the
  # `KeyError` of `Keyword.fetch!/2` holds every option (ehos-tools#543).
  defp required!(opts, key) do
    case Keyword.fetch(opts, key) do
      {:ok, value} -> value
      :error -> raise KeyError, key: key
    end
  end

  # How a sentence names a command of this installation, from `opts`, as `setup/1` reads it.
  defp naming(opts),
    do: %{
      command: required!(opts, :command),
      name_option: required!(opts, :name_option),
      name_in_commands: Keyword.get(opts, :name_in_commands, false),
      name: Keyword.get(opts, :name, @default_name)
    }

  # The same command, not quoted, for a report's `next`.
  defp command(server, args) do
    named = if server.name_in_commands, do: " #{server.name_option} #{server.name}", else: ""
    "#{server.command} #{args}#{named}"
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp read_public_key(server) do
    public = server.ssh_key <> ".pub"

    # An empty one is missing: `ssh-keygen -y` that failed leaves the file its redirect made.
    case File.read(public) do
      {:ok, key} ->
        case String.trim(key) do
          "" -> missing_key(server, "is empty")
          key -> public_key(public, key)
        end

      {:error, :enoent} ->
        missing_key(server, "is missing")

      {:error, reason} ->
        {:error, "#{public} cannot be read: #{:file.format_error(reason)}"}
    end
  end

  # What the provider puts on the server must be a key OpenSSH reads, `<type> <base64> [comment]`,
  # so that a stray file is not what the next login depends on.
  defp public_key(public, key) do
    if key =~ ~r/\A[a-z0-9@.-]+[ \t]+[A-Za-z0-9+\/]+={0,2}([ \t]+[^\n]*)?\z/i,
      do: {:ok, key},
      else:
        {:error,
         "#{public} does not hold an SSH public key: a type and a key in base64, such as " <>
           "`ssh-ed25519 AAAAC3Nza…`"}
  end

  # A private key alone has its public key written from it; `-t` would offer to replace it. The
  # file is written only once `ssh-keygen` succeeded, so a mistyped passphrase leaves no empty
  # one behind, and with `>|`, which a shell under `noclobber` still lets replace an empty one
  # (ehos-tools#571).
  defp missing_key(server, why) do
    key = Shell.word(server.ssh_key)

    remedy =
      if File.regular?(server.ssh_key),
        do:
          "Write it from the private key with " <>
            "`pub=$(ssh-keygen -y -f #{key}) && printf '%s\\n' \"$pub\" >| " <>
            "#{Shell.word(server.ssh_key <> ".pub")}`",
        else: make_key(server)

    {:error, "#{server.ssh_key}.pub #{why}. " <> remedy}
  end

  # A key `up` recorded and this machine lacks is on the server already: a new one would replace it.
  defp make_key(%{key_recorded: true} = server) do
    "The key #{server.ssh_key} that `up` recorded is not on this machine, and a new one would " <>
      "replace the server's: give the private key that `up` put on the server with `--ssh-key`"
  end

  # So is a key on a server made before `up` recorded keys, when the default is what is missing.
  defp make_key(server) do
    if server.ssh_key == Env.expand_home(@default_key, server.user_home) and has_key?(server),
      do:
        "The server has a key that `up` put on it before, and a new one would replace it: " <>
          "give the private key that `up` put on the server with `--ssh-key`",
      else: "Make the key with `ssh-keygen -t ed25519 -f #{Shell.word(server.ssh_key)}`"
  end

  # Whether `up` made the server with a public key: a state, and the key in its variables. A first
  # `up` that stopped before anything was made left variables but no state.
  # sobelow_skip ["Traversal.FileModule"]
  defp has_key?(server) do
    File.exists?(Path.join(server.dir, "terraform.tfstate")) and
      is_binary(recorded_vars(server)["ssh_public_key"])
  end

  # T-48: SSH is admitted from the entries of `ssh_from.json`, which every `up` keeps. An
  # installation from before them turns the `ssh_from` it recorded into entries without a name. The
  # `up` that finds no entry makes the first installation administrator's of this machine's
  # addresses, and `--ssh-from` replaces the entries without a name alone, so that a script that
  # gives it to each `up` admits what it gives, as before.
  defp ssh_entries(server, opts, own) do
    given = Keyword.get(opts, :ssh_from, [])

    with {:ok, entries} <- kept_entries(server, given) do
      entries_for_up(server, entries, given, {opts, own})
    end
  end

  defp kept_entries(server, given \\ []) do
    case SshEntries.read(server.dir) do
      :none -> recorded_entries(server, given, now(server))
      read -> read
    end
  end

  # The entries without a name of an installation from before T-48, which `--ssh-from` replaces
  # whole. Its last `up` may have taken a block `ssh_from.json` refuses, before eh-os#1487.
  defp recorded_entries(_server, [_ | _] = _given, _at), do: {:ok, []}

  defp recorded_entries(server, [], at) do
    blocks = recorded_ssh_from(server)

    case Enum.find_value(blocks, &refused_block/1) do
      nil ->
        {:ok, SshEntries.unnamed(blocks, at)}

      {block, reason} ->
        {:error,
         "SSH is admitted from #{block}, which up does not take now: #{reason}. Give the " <>
           "blocks that SSH admits with #{suggested(server, "up --ssh-from BLOCK")}"}
    end
  end

  defp refused_block(block) do
    case SshEntries.check_block(block) do
      :ok -> nil
      {:error, reason} -> {block, reason}
    end
  end

  defp recorded_ssh_from(server) do
    case previous(server, "ssh_from", []) do
      blocks when is_list(blocks) -> blocks |> Enum.filter(&is_binary/1) |> Enum.uniq()
      _other -> []
    end
  end

  defp entries_for_up(server, [], [], {opts, own}) do
    with {:ok, blocks} <- this_machine(opts, "--ssh-from"),
         do: {:ok, SshEntries.first(first_name(opts[:administrator], own), blocks, now(server))}
  end

  defp entries_for_up(_server, entries, [], _named), do: {:ok, entries}

  defp entries_for_up(server, entries, given, _named) do
    with {:ok, blocks} <- ssh_cidrs(given, []),
         do: {:ok, SshEntries.replace_unnamed(entries, blocks, now(server))}
  end

  defp this_machine(opts, option) do
    opts
    |> Keyword.get(:public_address, PublicAddressImpl)
    |> detect_addresses()
    |> detected(option)
  end

  # The name `up` gives the first installation administrator: `:administrator`, else this
  # workstation's own (`own_name/2`). Without one, each address is an entry without a name.
  defp first_name(given, _own) when is_binary(given), do: given
  defp first_name(nil, own) when is_binary(own), do: own
  defp first_name(_given, _own), do: nil

  # An entry's time, to the second, as `ssh_from.json` writes it.
  defp now(server), do: DateTime.truncate(server.clock.utc_now(), :second)

  defp detected({:ok, addresses}, _option), do: {:ok, Enum.map(addresses, &(&1 <> "/32"))}

  defp detected({:error, reason}, option),
    do: {:error, "This machine's public address is unknown (#{reason}); give it with #{option}"}

  # The same block given twice, as `192.0.2.1` and `192.0.2.1/32`, is admitted once, rather than
  # left to each module to collapse.
  defp ssh_cidrs([], cidrs), do: {:ok, cidrs |> Enum.reverse() |> Enum.uniq()}

  defp ssh_cidrs([value | rest], cidrs) do
    with {:ok, cidr} <- ssh_cidr(value), do: ssh_cidrs(rest, [cidr | cidrs])
  end

  @doc """
  Reads one `--ssh-from` value as the IPv4 CIDR block the provider's firewall admits SSH from, so a
  value every cloud would refuse is refused before OpenTofu plans anything (eh-os#260).

  A bare address is that address alone, `/32`. The block is refused when it is not IPv4 (no module
  gives the server an IPv6 address), when it is the whole internet (`/0`), when it is wider than
  `/16`, 65,536 addresses, and when it is not written as its network address, which AWS's provider
  refuses: `192.0.2.1/24` may mean the block or the address, so the refusal names both rather than
  guessing. A prefix length is written as a plain number: `/024` and `/+24` are refused.

  This check holds the floor for `up/1`. eh-os's server modules refuse a block wider than `/16`
  only from the release with eh-os#1487 on, so a module of an earlier release, which `:source` can
  name, does not.

      iex> EhosPlatform.Server.ssh_cidr("192.0.2.1")
      {:ok, "192.0.2.1/32"}

      iex> EhosPlatform.Server.ssh_cidr("192.0.2.0/24")
      {:ok, "192.0.2.0/24"}

      iex> {:error, message} = EhosPlatform.Server.ssh_cidr("192.0.2.1/24")
      iex> message =~ "192.0.2.0/24" and message =~ "192.0.2.1/32"
      true
  """
  @spec ssh_cidr(String.t()) :: {:ok, String.t()} | {:error, Failure.message()}
  def ssh_cidr(value) do
    {address, prefix} =
      case String.split(value, "/") do
        [address] -> {address, "32"}
        [address, prefix] -> {address, prefix}
        _more -> {value, nil}
      end

    with {:ok, ip} <- ipv4(value, address),
         {:ok, bits} <- prefix_length(value, prefix) do
      network = network_address(ip, bits)
      cidr = "#{:inet.ntoa(network)}/#{bits}"

      if network == ip do
        {:ok, cidr}
      else
        {:error,
         "--ssh-from #{value} has host bits set; give the block as #{cidr}, " <>
           "or the address alone as #{:inet.ntoa(ip)}/32"}
      end
    end
  end

  defp ipv4(value, address) do
    charlist = String.to_charlist(address)

    case {:inet.parse_ipv4strict_address(charlist), :inet.parse_ipv6strict_address(charlist)} do
      {{:ok, ip}, _ipv6} ->
        {:ok, ip}

      {_not_ipv4, {:ok, _ip}} ->
        {:error,
         "--ssh-from #{value} is IPv6; the server is reached over IPv4 alone, " <>
           "so give the IPv4 address SSH comes from"}

      _neither ->
        {:error,
         "--ssh-from #{value} is not an IPv4 address or CIDR block, " <>
           "such as 192.0.2.4 or 192.0.2.0/24"}
    end
  end

  defp prefix_length(value, prefix) do
    case prefix && Integer.parse(prefix) do
      {0, ""} ->
        {:error,
         "--ssh-from #{value} admits the whole internet; give the addresses SSH comes from"}

      {bits, ""} when bits in 1..32 ->
        written_prefix(value, prefix, bits)

      _other ->
        {:error,
         "--ssh-from #{value} is not an IPv4 address or CIDR block, " <>
           "such as 192.0.2.4 or 192.0.2.0/24"}
    end
  end

  # SSH is the one way to administer the server, so a block wider than a company's own network is
  # refused: `/1` would admit half of the internet (eh-os#1487).
  defp written_prefix(value, prefix, bits) do
    cond do
      prefix != Integer.to_string(bits) ->
        {:error, "--ssh-from #{value} writes its prefix length as #{prefix}; write it as #{bits}"}

      bits < @widest_ssh_prefix ->
        {:error,
         "--ssh-from #{value} is wider than /#{@widest_ssh_prefix}, 65,536 addresses; give the " <>
           "block your network leaves through, /#{@widest_ssh_prefix} or narrower"}

      true ->
        {:ok, bits}
    end
  end

  defp network_address({a, b, c, d}, bits) do
    <<address::32>> = <<a, b, c, d>>
    host = Bitwise.bsl(1, 32 - bits) - 1
    <<a, b, c, d>> = <<Bitwise.band(address, Bitwise.bnot(host))::32>>
    {a, b, c, d}
  end

  # Services that answer with the caller's IPv4 address and nothing else, run by different
  # companies, so one that is down or slow leaves the others.
  @address_services [
    "https://checkip.amazonaws.com",
    "https://api.ipify.org",
    "https://ipv4.icanhazip.com"
  ]

  # How many times each service is asked, each on a connection of its own.
  @address_asks 2

  @doc false
  # The addresses the server may see SSH come from, so only they are admitted. A network can
  # leave for the internet through more than one address, by connection or by destination
  # (ehos-tools#157), so each of several services is asked more than once, of `public_address`,
  # and every address seen is admitted, in the order first seen; an error only when no service
  # gave one, naming each one's. An ask that takes longer than `timeout_ms` is that service's
  # error, so a service that trickles its answer cannot hold `up`.
  @spec detect_addresses(module(), timeout()) ::
          {:ok, [String.t(), ...]} | {:error, Failure.message()}
  def detect_addresses(public_address, timeout_ms \\ 20_000) do
    asks = for service <- @address_services, _ask <- 1..@address_asks, do: service

    # All at once, so `timeout_ms` bounds the whole detection, whatever the machine's cores.
    answers =
      asks
      |> Task.async_stream(&{&1, ask(public_address, &1)},
        max_concurrency: length(asks),
        timeout: timeout_ms,
        on_timeout: :kill_task,
        zip_input_on_exit: true,
        ordered: true
      )
      |> Enum.map(fn
        {:ok, answer} -> answer
        {:exit, {service, :timeout}} -> {service, {:error, "it did not answer in time"}}
        # A task killed from outside its ask, by a process linked to it, which `ask/2` cannot
        # catch: that service's failure too, its reason left out.
        {:exit, {service, _reason}} -> {service, {:error, "its ask failed"}}
      end)

    case for({_service, {:ok, address}} <- answers, uniq: true, do: address) do
      [] ->
        reasons =
          for {service, {:error, reason}} <- answers, uniq: true do
            "#{URI.parse(service).host}: #{reason}"
          end

        {:error, Enum.join(reasons, "; ")}

      addresses ->
        {:ok, addresses}
    end
  end

  # An ask that crashed is that service's failure, as one that returned an error is, caught in
  # its task, so that it neither stops the caller nor, through the task's link, kills one that
  # does not trap exits (ehos-tools#544). What it raised is left out: it can hold any term.
  defp ask(public_address, service) do
    public_address.ask(service)
  catch
    _kind, _reason -> {:error, "its ask failed"}
  end

  defp variables(server, provider_vars, public_key, ssh_from, opts) do
    Map.merge(provider_vars, %{
      name: server.name,
      # On AWS and GCP, which of the region's zones, in the provider's order.
      availability_domain:
        Keyword.get_lazy(opts, :availability_domain, fn ->
          previous(server, "availability_domain", 0)
        end),
      ssh_public_key: public_key,
      ssh_from: ssh_from
    })
    |> Map.merge(public_certificates(server, opts))
  end

  # ehos-tools#891: OpenTofu only warns of a variable its module does not declare, so a module from
  # before EHOS 0.27.0 would be given `public_certificates`, keep port 53 closed, and `up` would succeed.
  defp port_53_known(server, opts) do
    cond do
      public_certificates(server, opts) == %{} ->
        :ok

      server.source == nil ->
        raise ArgumentError, @no_source

      Source.declares_variable?(
        server.source,
        Provider.name(server.provider),
        "public_certificates"
      ) ->
        :ok

      true ->
        {:error,
         "ehos-#{server.name} is not changed. Its OpenTofu modules cannot open port 53, which " <>
           "public certificates need: they come from an EHOS release before 0.27.0. " <>
           port_53_release(server, opts)}
    end
  end

  defp port_53_release(server, opts) do
    case Keyword.get(opts, :release_option) do
      nil ->
        "Run #{suggested(server, "up --public-certificates")} with the modules of EHOS 0.27.0 " <>
          "or later"

      option ->
        "Run #{suggested(server, "up --public-certificates #{option} <0.27.0 or later>")}"
    end
  end

  # eh-os D-158: given only when true, so a module from before the variable is not given one it
  # does not declare. Kept once given, as the availability domain is.
  defp public_certificates(server, opts) do
    if Keyword.get(opts, :public_certificates) == true or
         previous(server, "public_certificates", false) == true,
       do: %{public_certificates: true},
       else: %{}
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp write_vars(server, vars, path) do
    with :ok <- private_dir(server),
         do:
           path
           |> PrivateFile.write(Jason.encode_to_iodata!(vars, pretty: true))
           |> dir_written(server)
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp private_dir(server) do
    with :ok <- server.dir |> File.mkdir_p() |> dir_written(server),
         do: server.dir |> File.chmod(0o700) |> dir_written(server)
  end

  defp dir_written(:ok, _server), do: :ok

  defp dir_written({:error, reason}, server),
    do: {:error, "#{server.dir} cannot be written: #{:file.format_error(reason)}"}

  # A variable `up` wrote before, so running it again without the option keeps it: a different
  # availability domain is a different server.
  defp previous(server, key, default), do: Map.get(recorded_vars(server), key, default)

  # The variables the last `up` wrote, or none.
  # sobelow_skip ["Traversal.FileModule"]
  defp recorded_vars(server) do
    with {:ok, contents} <- File.read(vars_path(server)),
         {:ok, %{} = vars} <- Jason.decode(contents) do
      vars
    else
      _none -> %{}
    end
  end

  # D-84: a server that exists is resized in place, which every provider does by stopping and
  # starting it; its disk and its address stay. Said from the plan's own values: a plan that
  # replaces the server has been refused without `--replace` already, and one that makes it anew
  # resizes nothing.
  defp announce_resize(_server, []), do: :ok

  defp announce_resize(server, resized) do
    server.progress.(
      {:step,
       "Resizing ehos-#{server.name} (#{Enum.join(resized, ", ")}): the provider stops and " <>
         "starts it, and its disk and address stay"}
    )

    :ok
  end

  # With no state, a destroy and a refresh change nothing, succeed, and write an empty state with
  # the passphrase they were given, which a later `up` takes for a new installation: `down` would
  # say that a server which still runs is removed (ehos-tools#1876). OpenTofu makes the file empty
  # when it locks it, so a first apply that was killed leaves one of 0 bytes.
  # sobelow_skip ["Traversal.FileModule"]
  defp require_state(server) do
    case File.stat(Path.join(server.dir, "terraform.tfstate")) do
      {:ok, %File.Stat{size: size}} when size > 0 ->
        :ok

      _none ->
        {:error,
         "OpenTofu finds no state of the installation #{server.name} in #{server.dir}, so " <>
           "nothing was changed. If you moved the folder or its state, move it back, and run " <>
           "the command again"}
    end
  end

  defp require_vars(server) do
    # Variables with no recorded provider are an older `up`'s that stopped before anything was made,
    # or files edited by hand: no cloud is assumed for them.
    # A command to copy names one provider: `aws|gcp` would be a pipeline in a shell.
    make =
      if server.place,
        do: suggested(server, "up"),
        else:
          suggested(server, "up --provider PROVIDER") <>
            ", PROVIDER one of #{Enum.join(Provider.names(), ", ")}"

    # A recorded place, not a provider named on this command: variables without one were never
    # made into a server, whatever --provider says (ehos-tools#345).
    cond do
      server.place != nil and File.exists?(vars_path(server)) ->
        :ok

      record_kept(server.dir) != :ok ->
        record_kept(server.dir)

      true ->
        {:error, "No installation #{server.name} in #{server.dir}. Make it with #{make}"}
    end
  end

  # Variables and a state with no record: `installation.json` was lost, not never written, since
  # `up` writes it before any apply. No command takes the place from its own options then: `up`
  # would plan in another account or region than the server's, and make one there beside it.
  # sobelow_skip ["Traversal.FileModule"]
  defp record_kept(dir) do
    if File.exists?(vars_path(%{dir: dir})) and File.exists?(Path.join(dir, "terraform.tfstate")) and
         recorded_place(dir) == {:ok, nil},
       do:
         {:error,
          "#{Path.join(dir, "installation.json")} is missing, though #{dir} holds a state: " <>
            "restore it from where it was kept, since it says which provider, account and " <>
            "region the server is in. Running `up` without it could make a server in another " <>
            "place than the first's"},
       else: :ok
  end

  @doc """
  Whether `command`, `"up"` or `"down"`, may run from the folder of the installation in `opts`:
  `:ok`, or the refusal `up/1` and `down/1` give in a folder that does not own the state (T-45),
  unless `:force` is given. A caller asks it before work of its own that would be lost to the
  refusal, such as a question or a download (ehos-tools#1391). A folder whose record cannot be
  read is left for `up/1` and `down/1` to refuse, which say why. Takes the options of `up/1`.
  """
  @spec owns_state(keyword(), String.t()) :: :ok | {:error, Failure.message()}
  def owns_state(opts, command) do
    case recorded_place(dir(opts)) do
      {:ok, place} ->
        opts |> naming() |> Map.put(:place, place) |> owns_state(command, opts)

      {:error, _message} ->
        :ok
    end
  end

  # T-45: a copy that `server import` read, and the giver's folder after a hand-over, do not own
  # the state. Another installation administrator's `up` and `down` change it after them, so one
  # from here would plan from a stale state. `:force` lets the command go on, and `take_over/2`
  # removes the marks before the command changes anything.
  defp owns_state(server, args, opts) do
    case {not_owner(server.place), Keyword.get(opts, :force, false)} do
      {nil, _force} -> :ok
      {_mark, true} -> :ok
      {mark, false} -> {:error, not_owner_message(server, args, mark)}
    end
  end

  defp not_owner(%{"handed_over" => %{} = handed_over}), do: {:handed_over, handed_over}
  defp not_owner(%{"owner" => false}), do: :copy
  defp not_owner(_place), do: nil

  defp taking_over(server, opts), do: fn -> take_over(server, opts) end

  # A lift that applied took the state over before it; a write again could only fail after it.
  defp taken_over(_server, _opts, lifted) when lifted in [true, :fallen_back], do: :ok
  defp taken_over(server, opts, false = _lifted), do: take_over(server, opts)

  defp take_over(server, opts) do
    if not_owner(server.place) != nil and Keyword.get(opts, :force, false),
      do: drop_marks(server),
      else: :ok
  end

  defp drop_marks(server) do
    case recorded_place(server.dir) do
      {:ok, %{} = place} -> write_place(server, Map.drop(place, ["owner", "handed_over"]))
      _none -> :ok
    end
  end

  defp not_owner_message(server, args, :copy),
    do:
      "This computer holds a copy of the installation #{server.name}, and another installation " <>
        "administrator owns its state. Ask them to run #{suggested(server, args)}: from a " <>
        "copy, it plans from a state that misses their changes. If they handed the installation over to you, " <>
        "or no owner is left, run #{suggested(server, args <> " --force")}: this copy then owns " <>
        "the state, and every other copy of it is stale"

  defp not_owner_message(server, args, {:handed_over, handed_over}),
    do:
      "You handed the installation #{server.name} over#{handed_over_at(handed_over)}, and the " <>
        "person who imported it owns its state now. Ask them to run #{suggested(server, args)}: " <>
        "from here, it plans from a state that misses their changes. If they hand it back, import their " <>
        "export. If no owner is left, run #{suggested(server, args <> " --force")}: this folder " <>
        "then owns the state, and every other copy of it is stale"

  defp handed_over_at(%{"at" => at}) when is_binary(at), do: " at #{at}"
  defp handed_over_at(_handed_over), do: ""

  @doc """
  Marks the folder of the installation in `opts` as handed over to another installation
  administrator, `to` the fingerprints of their keys, at `at` (T-45). From then on `up/1` and
  `down/1` refuse here unless `:force` is given: the person who imports the copy owns the state.
  Every other key of `installation.json` stays.
  """
  @spec hand_over(keyword(), [String.t()], DateTime.t()) :: :ok | {:error, Failure.message()}
  # sobelow_skip ["Traversal.FileModule"]
  def hand_over(opts, to, at) do
    server = %{dir: dir(opts)}

    case recorded_place(server.dir) do
      {:ok, %{} = place} ->
        place
        |> Map.delete("owner")
        |> Map.put("handed_over", %{"at" => DateTime.to_iso8601(at), "to" => to})
        |> then(&write_place(server, &1))

      {:ok, nil} ->
        {:error, "No installation in #{server.dir} to hand over"}

      error ->
        error
    end
  end

  defp require_provider(%{provider: nil} = server) do
    {:error,
     "Name the cloud to make ehos-#{server.name} in with --provider " <>
       "#{Enum.join(Provider.names(), ", ")}; EHOS does not choose one for you. The server " <>
       "stays there: every later command reads it from the installation"}
  end

  defp require_provider(_server), do: :ok

  defp init(server) do
    with :ok <- make_plugin_cache(server) do
      init_module(server)
    end
  end

  # Shared by every installation, so the provider is downloaded once; OpenTofu checks what it
  # takes from here against the lock file's hashes. Two commands must not run at once: OpenTofu's
  # cache is not safe for concurrent `init`, and neither are a tunnel's socket and record.
  # sobelow_skip ["Traversal.FileModule"]
  defp make_plugin_cache(server) do
    home = Path.dirname(server.dir)

    with :ok <- File.mkdir_p(plugin_cache(server)),
         :ok <- File.chmod(home, 0o700) do
      :ok
    else
      {:error, reason} -> {:error, "#{home} cannot be written: #{:file.format_error(reason)}"}
    end
  end

  defp init_module(server) do
    tofu(server, [
      "init",
      "-input=false",
      "-reconfigure",
      "-lockfile=readonly",
      "-backend-config=path=#{Path.join(server.dir, "terraform.tfstate")}"
    ])
  end

  # The plan is read before it is applied. Changing a firewall rule or the admitted addresses is
  # what running `up` again is for; replacing or removing the server loses everything on it, and
  # Ampere capacity to make another may not be there, so that takes `replace`.
  #
  # The variables are planned from a file beside the installation's own, which replaces it only
  # once the apply is reached: whatever stops `up` before, a failure, a refusal, an exception or an
  # interrupt, leaves the recorded variables as they were, so the next `up` without options plans
  # what the server already is, its size included. The SSH entries the variables' `ssh_from` is made
  # from are written with them (T-48), so a stopped `up` leaves both as they were.
  # sobelow_skip ["Traversal.FileModule"]
  defp apply_module(server, {vars, entries}, {replace?, opts}, {mark, replaced}) do
    plan = Path.join(server.dir, "up.tfplan")
    next = vars_path(server) <> ".next"

    try do
      allowed = [replace: replace?, move_address: Keyword.get(opts, :move_address, false)]
      prepare = fn -> prepare_apply(server, vars, allowed, plan, next) end

      # Taken over with `:force` once the plan has passed every check that refuses with nothing
      # changed: before the lift of the protection applies, or after it when there is none.
      with {:ok, planned} <- prepare.(),
           {:ok, lifted} <-
             unprotected(server, planned.deleted, taking_over(server, opts), opts[:lift_source]),
           :ok <- taken_over(server, opts, lifted) do
        with {:ok, planned} <- if(lifted, do: prepare.(), else: {:ok, planned}),
             :ok <- applying(server, planned),
             :ok <- announce_resize(server, planned.resized),
             before = previous_address(server) || planned.before,
             :ok <- keep_previous_address(server, before),
             :ok <- record_new_server_key(server, planned),
             :ok <- secrets_untold(server, planned.changed?),
             :ok <- first_pending(server, made_fresh?(server, planned), mark),
             :ok <- mark_replaced(server, replaced),
             :ok <- keep_entries_and_vars(server, entries, next),
             :ok <- run_apply(server, plan, planned.deleted),
             :ok <- applied(made(server, planned.created?, mark)) do
          {:ok, before, planned.created?}
        end
        |> said_unprotected(server, lifted, :up)
      end
    after
      _removed = File.rm(plan)
      _removed = File.rm(next)
    end
  end

  # A plan `--replace` allowed to remove the server is applied only once the provider's deletion
  # protection is lifted from it, which changes the state the plan was made on: once lifted, it is
  # made again, and whatever stops `up` after the lift says the server is unprotected.
  defp unprotected(server, removed, before_lift, source) do
    # A provider that lifts nothing runs no lift with other modules.
    source = if Provider.lifted_before_removal?(server.provider), do: source

    if Provider.instance(server.provider) in removed,
      do: server |> lift_protection(before_lift, source) |> initialised_again(server, source),
      else: {:ok, false}
  end

  # A lift with other modules initialised them in the folder's one data directory. After a lift
  # the plan is made again, which initialises the new modules; with nothing lifted the plan made
  # before is applied, so the new modules are initialised again here (ehos-tools#1444).
  defp initialised_again({:ok, false}, %{source: source}, source), do: {:ok, false}
  defp initialised_again({:ok, false}, _server, nil), do: {:ok, false}

  defp initialised_again({:ok, false}, server, _other),
    do: with(:ok <- init(server), do: {:ok, false})

  defp initialised_again(result, _server, _source), do: result

  # ehos-tools#430: on GCP the module asks Compute Engine to refuse deleting the server, from its
  # console, gcloud or a `tofu destroy` run by hand alike, so `down` and `up --replace` lift that
  # protection before they remove it (`Provider.lifted_before_removal?/1`; on AWS the module's
  # `force_destroy` has the provider lift it). The lift is an apply on the server alone, planned
  # from the variables it was made with and `deletion_protection` false, and read before it runs:
  #
  #   * a server with no protection on in the state, as one made before the variable, one that is
  #     not there, or one whose protection was lifted already, has none to lift;
  #   * otherwise the plan may change that attribute of the server and nothing else, so the lift
  #     never removes, replaces or updates anything on the way. A plan that would is refused, and
  #     the operator lifts the protection in the provider's console, after which none is left.
  #
  # `{:ok, true}` when it applied a lift, which a later failure then names, and `{:ok, :fallen_back}`
  # when the modules of `server` applied it in place of `source`'s.
  # sobelow_skip ["Traversal.FileModule"]
  defp lift_protection(server, before_lift, source) do
    instance = Provider.instance(server.provider)
    attribute = Provider.protection_attribute(server.provider)
    plan = Path.join(server.dir, "unprotect.tfplan")

    planning = [
      "plan",
      "-input=false",
      "-out=#{plan}",
      "-target=#{instance}" | var_file(server)
    ]

    if Provider.lifted_before_removal?(server.provider) do
      try do
        with {:ok, server} <- lift_planned_with(server, planning, source),
             {:ok, resources} <- resource_changes(server, plan) do
          case lift_planned(resources, instance, attribute) do
            :none ->
              {:ok, false}

            :lift ->
              server.progress.(
                {:step,
                 "Lifting #{Provider.title(server.provider)}'s deletion protection from " <>
                   "ehos-#{server.name}"}
              )

              with :ok <- before_lift.(),
                   :ok <-
                     tofu(server, ["apply", "-input=false", "-auto-approve", plan], :unprotected),
                   do: {:ok, lifted_by(server, source)}

            {:more, changed} ->
              {:error,
               "Lifting the deletion protection from ehos-#{server.name} would also change " <>
                 "#{Enum.join(changed, ", ")}. Nothing was changed. Turn off #{attribute} on " <>
                 "the instance ehos-#{server.name} in #{Provider.title(server.provider)}'s " <>
                 "console, then run this again"}
          end
        end
      after
        _removed = File.rm(plan)
      end
    else
      {:ok, false}
    end
  end

  # ehos-tools#1444: the lift runs with the modules last applied, initialised for it, when `up`
  # brings others: the state it writes then needs no newer provider than theirs, which a refusal
  # after the lift leaves in use. The plan made again after the lift initialises the new ones.
  defp lifting(_server, :unreadable), do: {:error, "Their release cannot be read."}
  defp lifting(server, nil), do: {:ok, server}
  defp lifting(%{source: source} = server, source), do: {:ok, server}

  defp lifting(server, source) do
    server = %{server | source: source}
    with :ok <- init(server), do: {:ok, server}
  end

  # Whether `source`'s modules applied the lift, or `server`'s in their place.
  defp lifted_by(%{source: source}, source), do: true
  defp lifted_by(_server, nil), do: true
  defp lifted_by(_server, _source), do: :fallen_back

  # The lift's plan, with the server it ran with. ehos-tools#1460: a run stopped after the apply
  # and before its release was kept leaves a state the new modules' provider wrote, which the
  # modules last applied may not read. When they cannot initialise or plan, the new modules plan
  # the lift, and the operator is told why.
  defp lift_planned_with(server, planning, source) do
    server
    |> lift_plan(planning, source)
    |> fallen_back(server, planning, source)
  end

  defp lift_plan(server, planning, source) do
    with {:ok, server} <- lifting(server, source),
         :ok <- tofu(server, planning, :unprotected),
         do: {:ok, server}
  end

  defp fallen_back({:ok, _lifting} = planned, _server, _planning, _source), do: planned
  defp fallen_back(error, _server, _planning, nil), do: error
  defp fallen_back(error, %{source: source}, _planning, source), do: error

  defp fallen_back({:error, message}, server, planning, _source) do
    {said, printed} = Failure.parts(message)

    server.progress.(
      {:warning,
       "The modules last applied to ehos-#{server.name} cannot initialise or plan the lift " <>
         "of its deletion protection.",
       "The modules that `up` applies plan the lift instead. The modules last applied may " <>
         "not read the state after the lift. #{said}"}
    )

    Enum.each(printed, fn {tool, output} -> server.progress.({:tool_output, tool, output}) end)

    with :ok <- init(server),
         :ok <- tofu(server, planning, :unprotected),
         do: {:ok, server}
  end

  # What a lift's plan does: nothing to lift, the lift alone, or more, named. The server's change is
  # its current object's: a deposed one, which this module never leaves, is not it. The lift alone
  # turns the attribute from true to false, and changes nothing else the plan knows, nor anything
  # it does not know yet, which OpenTofu leaves out of `after` and marks in `after_unknown`.
  defp lift_planned(resources, instance, attribute) do
    {changes, others} =
      Enum.split_with(resources, &(&1["address"] == instance and not Map.has_key?(&1, "deposed")))

    change = the_change(changes)

    more =
      for %{"address" => address, "change" => %{"actions" => actions}} <- others,
          actions not in [["no-op"], ["read"]],
          do: address

    lift? = lift_alone?(change, attribute)

    cond do
      dig(change, ["before", attribute]) != true -> :none
      lift? and more == [] -> :lift
      lift? -> {:more, more}
      true -> {:more, [instance | more]}
    end
  end

  defp the_change([%{"change" => change}]), do: change
  defp the_change(_none_or_many), do: %{}

  defp lift_alone?(change, attribute) do
    change["actions"] == ["update"] and dig(change, ["after", attribute]) == false and
      unchanged_but(change["before"], change["after"], attribute) and
      not unknown?(Map.delete(change["after_unknown"] || %{}, attribute))
  end

  # Whether every attribute the plan knows after it is the one before it, but `attribute`.
  defp unchanged_but(%{} = before, %{} = after_, attribute) do
    before
    |> Map.delete(attribute)
    |> Enum.all?(fn {key, value} -> not Map.has_key?(after_, key) or after_[key] == value end)
  end

  defp unchanged_but(_before, _after, _attribute), do: false

  # Whether `after_unknown` marks any value as not known until the apply.
  defp unknown?(true), do: true
  defp unknown?(%{} = map), do: map |> Map.values() |> Enum.any?(&unknown?/1)
  defp unknown?(list) when is_list(list), do: Enum.any?(list, &unknown?/1)
  defp unknown?(_known), do: false

  # A failure after the protection was lifted says so, and what to run next: `down` again to finish
  # removing the server, `up` to keep it, which turns the protection back on, or the same `up`
  # again after a lift that fell back to the new modules.
  defp said_unprotected(result, server, lifted, next)

  defp said_unprotected({:error, message}, server, :fallen_back, :up),
    do: said_unprotected({:error, message}, server, true, :up_again)

  defp said_unprotected({:error, message}, server, true, next) do
    {:error,
     Failure.added(
       message,
       "\nThe deletion protection is lifted from ehos-#{server.name}; " <>
         lifted_next(server, next, message)
     )}
  end

  defp said_unprotected(result, _server, _lifted, _next), do: result

  defp lifted_next(server, :down, _message),
    do:
      "run #{suggested(server, "down")} again to finish removing it, or " <>
        "#{suggested(server, "up")} to keep it, which turns the protection back on"

  defp lifted_next(server, :up, _message),
    do: "#{suggested(server, "up")} turns it back on for a server still there"

  # ehos-tools#1460: after a lift that fell back to the new modules, a caller keeps the modules
  # last applied unless the apply ran, and they may not read the state that lift wrote, so the
  # same `up` runs again, which replaces the server.
  defp lifted_next(server, :up_again, message) do
    if Failure.applied?(message),
      do: lifted_next(server, :up, message),
      else:
        "run #{suggested(server, "up")} again, with the same options, which replaces " <>
          "ehos-#{server.name} and turns the protection back on"
  end

  defp resource_changes(server, plan) do
    case tofu_result(server, ["show", "-json", plan]) do
      {output, 0} ->
        case output |> json() |> Jason.decode() do
          {:ok, %{} = planned} -> {:ok, Map.get(planned, "resource_changes", [])}
          _other -> {:error, "`tofu show -json` did not print a plan"}
        end

      result ->
        failure("tofu show", result)
    end
  end

  # The variables written, the module initialised, the plan made and read, and the place recorded:
  # what `changes/2` read of the plan, the addresses it removes, which `replace?` must allow,
  # among them.
  defp prepare_apply(server, vars, allowed, plan, next) do
    replace? = Keyword.fetch!(allowed, :replace)

    # `--replace` makes the server again even when nothing about it changed, which is how a
    # changed cloud-init document or a newer image reaches it.
    replacing =
      if replace?, do: ["-replace=#{Provider.instance(server.provider)}"], else: []

    planning = ["plan", "-input=false", "-out=#{plan}", "-var-file=#{next}" | replacing]

    with :ok <- write_vars(server, vars, next),
         :ok <- init(server),
         :ok <- planning(server, vars["ssh_from"]),
         :ok <- tofu(server, planning),
         {:ok, planned} <- planned(server, plan),
         :ok <- allow_removal(server, planned.deleted, replace?),
         :ok <- address_kept(server, planned.taken),
         :ok <- allow_move(server, planned, Keyword.fetch!(allowed, :move_address)),
         :ok <- own_key_on_new_server(server, vars, planned),
         :ok <- key_in_place(server, vars, planned),
         :ok <- record_place(server, vars) do
      {:ok, planned}
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  # The entries and the variables change together: when the variables cannot be written, the
  # entries of before are put back, so the next `up` does not apply entries this one never did.
  # sobelow_skip ["Traversal.FileModule"]
  defp keep_entries_and_vars(server, entries, next) do
    path = SshEntries.path(server.dir)
    previous = File.read(path)

    with :ok <- SshEntries.write(server.dir, entries),
         do: server |> keep_vars(next) |> entries_restored(server, path, previous)
  end

  defp entries_restored(:ok, _server, _path, _previous), do: :ok

  defp entries_restored(failed, server, path, {:ok, previous}),
    do: path |> PrivateFile.write(previous) |> rolled_back(failed, server, path)

  # sobelow_skip ["Traversal.FileModule"]
  defp entries_restored(failed, server, path, {:error, _none}),
    do: path |> File.rm() |> rolled_back(failed, server, path)

  # The error of the variables stays what failed; entries that could not be put back would be
  # applied by the next `up`, so it says so, and how to see and change them.
  defp rolled_back(:ok, failed, _server, _path), do: failed

  defp rolled_back({:error, _reason}, {:error, message}, server, path),
    do:
      {:error,
       Failure.added(
         message,
         " #{path} still holds the entries of this up, and the next up applies them. Run " <>
           "#{suggested(server, "allow --list")} to see them, and allow or allow --remove " <>
           "to change one."
       )}

  defp keep_vars(server, next) do
    case File.rename(next, vars_path(server)) do
      :ok ->
        :ok

      {:error, reason} ->
        {:error, "#{vars_path(server)} cannot be written: #{:file.format_error(reason)}"}
    end
  end

  defp removing(server) do
    server.progress.({:step, "Removing the server ehos-#{server.name} and its network"})
    :ok
  end

  defp planning(server, ssh_from) do
    server.progress.(
      {:step,
       "Planning the server ehos-#{server.name}, SSH admitted from #{Enum.join(ssh_from, ", ")}"}
    )

    :ok
  end

  # What the apply does to the server, as the plan says, never what `up` recorded: a place is
  # recorded before the apply, and kept by an apply that failed and by `down` (eh-os#1836). Said
  # once, of the plan that is applied: after the lift of the protection, never before it.
  defp applying(server, planned) do
    instance = Provider.instance(server.provider)

    said =
      cond do
        planned.created? and instance in planned.deleted ->
          "Making the server ehos-#{server.name} again; this takes a few minutes"

        planned.created? ->
          "Making the server ehos-#{server.name}; this takes a few minutes"

        planned.changed? ->
          "Updating the server ehos-#{server.name}"

        true ->
          nil
      end

    if said, do: server.progress.({:step, said})
    :ok
  end

  defp run_apply(server, plan, removed) do
    case tofu_result(server, ["apply", "-input=false", "-auto-approve", plan]) do
      # A server made again answers with another host key and another CA, perhaps at the same
      # address: what was recorded about the old one is forgotten once it is gone, and kept when
      # the apply failed and it is still there.
      # The account is pinned after every apply, a failed one included: one that failed partway
      # may have made billable resources already, and a profile that later names another account
      # must not make a second set there.
      # Once `tofu apply` ran, whatever stops `up` says so (`applied/1`); a `tofu` that could not
      # start applied nothing.
      {_output, 0} ->
        server |> pin_applied(removed) |> applied()

      {output, status} when is_binary(output) ->
        failed =
          Failure.printed(
            "`tofu apply` failed with exit status #{status}." <>
              Provider.capacity_hint(server.provider, output),
            "tofu apply",
            errors(output)
          )

        case pin(server) do
          :ok ->
            {:error, Failure.applied(failed)}

          {:error, message} ->
            {:error,
             failed
             |> Failure.joined("\nThe account it was applied in is not recorded: ", message)
             |> Failure.applied()}
        end

      result ->
        failure("tofu apply", result)
    end
  end

  defp pin_applied(server, removed),
    do: with(:ok <- pin(server), do: forget_removed(server, removed))

  defp forget_removed(server, removed) do
    if Provider.instance(server.provider) in removed, do: forget(server), else: :ok
  end

  # eh-os D-199: a server made again, or removed, has none of the old one's administrators, so this
  # workstation no longer acts as one; the `up` that makes it names the first one again, by
  # `--administrator` or by default.

  # sobelow_skip ["Traversal.FileModule"]
  defp forget_administrator(server) do
    case recorded_place(server.dir) do
      {:ok, %{"administrator" => _} = place} ->
        write_place(server, Map.drop(place, @administrator_keys))

      _none ->
        :ok
    end
  end

  # Written once, before anything is made, so a failed apply that made part of the server still
  # names where it is; and only then, so a first `up` that failed earlier binds the name to
  # nothing. Only keeping the variables comes after it, a rename in the same directory, which
  # fails only when that directory is broken.
  defp record_place(%__MODULE__{place: nil} = server, vars),
    do: write_place(server, Provider.place(server.provider, vars))

  # On Oracle Cloud, the profile `up` used is recorded too, since `adopt` records none: the profile
  # that read the account may only read it.
  # Read again, as every other write of the place during `up` is: `up` may have changed the file
  # since it started, and another command may have too.
  defp record_place(%__MODULE__{provider: :oci} = server, %{"oci_profile" => used})
       when is_binary(used) do
    case recorded_place(server.dir) do
      {:ok, %{"oci_profile" => ^used}} -> :ok
      {:ok, %{} = place} -> write_place(server, Map.put(place, "oci_profile", used))
      {:ok, nil} -> :ok
      {:error, _message} = refused -> refused
    end
  end

  defp record_place(_server, _vars), do: :ok

  # eh-os D-199: `up`, in this run or one after it stopped, names the first administrator with the
  # key on cloud-init's line only on a server this workstation's apply made, which
  # `installation.json` marks (`pending_mark/1`); naming the first administrator takes the mark
  # away. A plan that makes a server where
  # none is marks it before the apply, since one that fails part way may have made it already; one
  # that replaces a server marks it only once the apply succeeded, since one that fails can leave
  # the old server, whose key can be the shared one.
  defp made_fresh?(server, planned),
    do: planned.created? and Provider.instance(server.provider) not in planned.deleted

  # After an apply that made the server, anew or again: the mark, and none of the old server's
  # administrators, whom the new one does not have, whatever path made it again.
  defp made(_server, false, _mark), do: :ok

  defp made(server, true, mark) do
    with :ok <- first_pending(server, true, mark), do: forget_administrator(server)
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp first_pending(server, true, mark) do
    with {:ok, %{} = place} <- recorded_place(server.dir),
         do: write_place(server, Map.put(place, "administrator_pending", mark))
  end

  defp first_pending(_server, false, _mark), do: :ok

  # The mark: the own name of the person whose `up` made the server, from their user name, else
  # `true`.
  defp pending_mark(default) when is_binary(default), do: default
  defp pending_mark(_none), do: true

  defp pending(server) do
    case recorded_place(server.dir) do
      {:ok, %{"administrator_pending" => mark}} when mark == true or is_binary(mark) -> mark
      _none -> nil
    end
  end

  # ehos-tools T-30: an apply that changes the server makes its secrets new for the operator. The
  # mark, which holds no value, is kept in `installation.json` before the apply, so an `up` that
  # stops after it, as at a first boot that times out, still reports them as new on the next.
  # sobelow_skip ["Traversal.FileModule"]
  defp secrets_untold(server, true) do
    with {:ok, %{} = place} <- recorded_place(server.dir),
         do: write_place(server, Map.put(place, "secrets_told", false))
  end

  defp secrets_untold(_server, false), do: :ok

  # Whether an apply changed the server since its secrets were last reported, and the mark taken
  # away, since this `up` reports them.
  # sobelow_skip ["Traversal.FileModule"]
  defp secrets_told(server) do
    case recorded_place(server.dir) do
      {:ok, %{"secrets_told" => false} = place} ->
        with :ok <- write_place(server, Map.delete(place, "secrets_told")), do: {:ok, true}

      _told ->
        {:ok, false}
    end
  end

  # A server that the plan makes, anew or again, takes the key's .pub on its first boot (checked by
  # `own_key_on_new_server/3`), and a failed apply may have made part of it: the key is recorded
  # before. On a server the plan keeps, the key changes nothing there, and is recorded only once SSH
  # took it, so a key the server refuses never replaces one it takes.
  defp record_new_server_key(server, planned) do
    if has_key?(server) and not planned.created?, do: :ok, else: record_key(server)
  end

  # The private key this workstation logs in with, so later commands log in with it
  # (ehos-tools#656). It changes nothing on the server: the provisioning key is the variables'
  # (eh-os D-199). Recorded before the variables are kept, which stays the last step before the
  # apply. An Oracle installation made before D-83 has no `installation.json`: it gets one, with
  # the place its variables give, which every command reads as they did.
  # sobelow_skip ["Traversal.FileModule"]
  defp record_key(server) do
    recorded = portable_path(server.ssh_key, server.user_home)

    case recorded_place(server.dir) do
      {:ok, %{"ssh_key" => ^recorded}} -> :ok
      {:ok, %{} = place} -> write_place(server, Map.put(place, "ssh_key", recorded))
      _no_place -> :ok
    end
  end

  # A key that is not the one recorded, as `installation.json` holds it now, is recorded only once a
  # login of its own with it succeeds: the first boot's SSH can go through a control master that
  # the operator's ~/.ssh/config keeps, opened with another key. The login still offers the
  # identity files that config names for the host, as every command here does, so it shows that
  # this workstation can log in, not that the server took this one key.
  # sobelow_skip ["Traversal.FileModule"]
  # How many times `up` tries to reach the server over SSH after the apply, and how long apart.
  @first_boot_attempts 30
  @first_boot_interval 10_000

  defp key_taken(server, address) do
    recorded = portable_path(server.ssh_key, server.user_home)

    case recorded_place(server.dir) do
      {:ok, %{"ssh_key" => key}} when key != recorded ->
        fresh_login(server, address)

      # An installation that records no key logged in with the default one before.
      {:ok, %{} = place} when not is_map_key(place, "ssh_key") ->
        if has_key?(server) and
             recorded != portable_path(default_key_path(server), server.user_home),
           do: fresh_login(server, address),
           else: :ok

      _same_or_none ->
        :ok
    end
  end

  defp default_key_path(server), do: Env.expand_home(@default_key, server.user_home)

  # On Oracle Cloud, a timer on the server adds a new key from the metadata within 2 minutes
  # (eh-os D-208): a login that the key's absence refuses is tried again, as the first boot's is,
  # since the wait before can have gone through a connection made with another key.
  defp fresh_login(server, address, attempts \\ @first_boot_attempts) do
    case on_server(server, address, "true", fresh: true) do
      {_output, 0} ->
        :ok

      {output, 255} when is_binary(output) and attempts > 1 ->
        refused_login(server, address, output, attempts)

      {output, 255} when is_binary(output) ->
        {:error, Failure.printed(not_logged_in(server, output), "ssh", output)}

      result ->
        failure("ssh", result)
    end
  end

  defp refused_login(server, address, output, attempts) do
    if output =~ "Permission denied (publickey" do
      server.clock.sleep(@first_boot_interval)
      fresh_login(server, address, attempts - 1)
    else
      {:error, Failure.printed(not_logged_in(server, output), "ssh", output)}
    end
  end

  defp not_logged_in(server, output) do
    if output =~ "Permission denied (publickey",
      do:
        "The server is up, but it refused #{server.ssh_key} on a new login, so ehosctl kept " <>
          "the key it recorded before. " <> give_key() <> ".",
      else:
        "The server is up, but ehosctl could not log in to it again with #{server.ssh_key}, so " <>
          "it kept the key it recorded before. Run this command again."
  end

  # The key `up` recorded, which `key_kept/2` checked is a path.
  defp recorded_key(%{"ssh_key" => key}), do: key
  defp recorded_key(_place), do: nil

  @doc """
  `path` as `installation.json` records it: from `~/` when it is under `home`, so that a copy of
  the record names the key on another operator's machine too, and as given otherwise, as when
  `home` is `/` or `path` itself.

      iex> EhosPlatform.Server.portable_path("/home/ada/.ssh/ehos_acme", "/home/ada")
      "~/.ssh/ehos_acme"

      iex> EhosPlatform.Server.portable_path("/home/adam/.ssh/ehos_acme", "/home/ada")
      "/home/adam/.ssh/ehos_acme"
  """
  @spec portable_path(Path.t(), Path.t()) :: Path.t()
  def portable_path(path, "/"), do: path

  def portable_path(path, home) do
    case Path.relative_to(path, home) do
      relative when relative in [path, "."] -> path
      relative -> "~/" <> relative
    end
  end

  # After an apply, what the module says about where the server is that the variables could not:
  # on AWS the account's ID, which the provider is pinned to from then on (D-83).
  # sobelow_skip ["Traversal.FileModule"]
  defp pin(server) do
    with {output, key} <- Provider.pinned_output(server.provider),
         {:ok, contents} <- File.read(installation_path(server)),
         {:ok, %{} = place} <- Jason.decode(contents),
         false <- Map.has_key?(place, key),
         {:ok, value} <- output_value(server, output) do
      write_place(server, Map.put(place, key, value))
    else
      # An error of this module, a sentence or what tofu printed; a file not there, or not JSON,
      # leaves nothing to pin.
      {:error, message} when is_binary(message) or is_struct(message, Failure) ->
        {:error, message}

      _nothing_to_pin ->
        :ok
    end
  end

  defp output_value(server, name) do
    case tofu_result(server, ["output", "-json"]) do
      {output, 0} ->
        case output |> json() |> Jason.decode() do
          {:ok, %{^name => %{"value" => value}}} when is_binary(value) and value != "" ->
            {:ok, value}

          _other ->
            {:error,
             "The module did not say its #{name}; run #{suggested(server, "up")} again to " <>
               "record it"}
        end

      result ->
        failure("tofu output", result)
    end
  end

  # Whole, so a write cut short leaves the old place, never half of one, and readable by this
  # user alone, as every file of the installation is (ehos-tools#1028).
  defp write_place(server, place) do
    path = installation_path(server)

    case PrivateFile.write(path, Jason.encode_to_iodata!(place)) do
      :ok -> :ok
      {:error, reason} -> {:error, "#{path} cannot be written: #{:file.format_error(reason)}"}
    end
  end

  # The addresses the plan deletes, a replacement's included, the server's size it changes in
  # place, each as "attribute before → after", and the server's public address in the plan's prior
  # state. OpenTofu writes an output's new value there when the plan knows it already, so it is the
  # old address only when the new one is not known until the apply, as when a reserved address is
  # made (eh-os D-124); a change the plan knows is not seen.
  defp planned(server, plan) do
    case tofu_result(server, ["show", "-json", plan]) do
      {output, 0} -> output |> json() |> Jason.decode() |> changes(server.provider)
      result -> failure("tofu show", result)
    end
  end

  defp changes({:ok, %{} = plan}, provider) do
    before =
      case dig(plan, ["prior_state", "values", "outputs", "public_ip", "value"]) do
        address when is_binary(address) -> address
        _none -> nil
      end

    resources =
      for %{"address" => address, "change" => %{"actions" => actions} = change} <-
            Map.get(plan, "resource_changes", []),
          do: {address, actions, change}

    instance = Provider.instance(provider)

    {:ok,
     %{
       deleted: for({address, actions, _change} <- resources, "delete" in actions, do: address),
       # What would take the reserved public address from the server, which the provider would
       # then delete.
       taken: Provider.address_taken(provider, Map.get(plan, "resource_changes", [])),
       # Whether the move is the one from an Oracle server's ephemeral address (eh-os D-124).
       ephemeral_dropped?:
         Provider.ephemeral_dropped?(provider, Map.get(plan, "resource_changes", [])),
       # Whether the apply makes the server, anew or again, as after it was removed by hand.
       created?:
         Enum.any?(resources, fn {address, actions, _change} ->
           address == instance and "create" in actions
         end),
       # Whether the apply changes anything, which makes the secrets of the server matter
       # again (ehos-tools T-30).
       changed?:
         Enum.any?(resources, fn {_address, actions, _change} ->
           actions not in [["no-op"], ["read"]]
         end),
       # A value the plan does not know yet, or one it does not hold, is nil, which each binding
       # below filters out.
       resized:
         for(
           {^instance, ["update"], change} <- resources,
           path <- Provider.size_attributes(provider),
           old = dig(change["before"], path),
           new = dig(change["after"], path),
           old != new,
           do: "#{List.last(path)} #{shown(old)} → #{shown(new)}"
         ),
       # eh-os D-208: false on an Oracle Cloud server that a new provisioning key reaches only
       # when it is made again; nil where the module has no such output.
       in_place: dig(plan, ["planned_values", "outputs", "provisioning_key_in_place", "value"]),
       before: before,
       # eh-os D-124: the address the server leaves, when the plan gives a server that had one
       # another (`address_moves?/3`). A first `up` had none.
       moved: if(before && address_moves?(plan, resources, provider), do: before)
     }}
  end

  defp changes(_other, _provider), do: {:error, "`tofu show -json` did not print a plan"}

  # The plan makes the address that outlives the server, or makes again a server whose address is
  # ephemeral, which an Oracle module before EHOS 0.34.0 gave it.
  defp address_moves?(plan, resources, provider),
    do:
      address_made?(resources, Provider.public_address(provider)) or
        Provider.ephemeral_replaced?(provider, Map.get(plan, "resource_changes", []))

  defp address_made?(resources, address),
    do:
      Enum.any?(resources, fn {at, actions, _change} -> at == address and "create" in actions end)

  defp shown(value) when is_binary(value) or is_number(value), do: to_string(value)
  defp shown(value), do: inspect(value)

  # A value among a resource's attributes, by a path of keys and list indices, or nil.
  defp dig(value, []), do: value
  defp dig(%{} = map, [key | path]) when is_binary(key), do: dig(Map.get(map, key), path)

  defp dig(list, [index | path]) when is_list(list) and is_integer(index),
    do: dig(Enum.at(list, index), path)

  defp dig(_value, _path), do: nil

  # eh-os D-199: a server made, anew or again, takes the provisioning key on its first boot. When
  # that is not the key this workstation logs in with, which can be the key of a person who left,
  # nobody here could reach the new server, and that person could: refused before anything
  # changes, as when the key's .pub cannot be read to compare.
  # sobelow_skip ["Traversal.FileModule"]
  defp own_key_on_new_server(_server, _vars, %{created?: false}), do: :ok

  defp own_key_on_new_server(server, vars, planned) do
    case File.read(server.ssh_key <> ".pub") do
      {:ok, public} ->
        if key_words(public) == key_words(vars["ssh_public_key"] || ""),
          do: :ok,
          else: not_own_key(server, planned)

      {:error, _reason} ->
        {:error,
         "ehosctl changed nothing. The plan makes ehos-#{server.name}, and ehosctl cannot read " <>
           "#{server.ssh_key}.pub to check that the new server takes the key that you log in " <>
           "with. Write it from the private key with " <>
           "`pub=$(ssh-keygen -y -f #{Shell.word(server.ssh_key)}) && printf '%s\\n' \"$pub\" >| " <>
           "#{Shell.word(server.ssh_key <> ".pub")}`, then run this command again"}
    end
  end

  # eh-os D-208: on Oracle Cloud, a server made before the module put the provisioning key in its
  # metadata has no timer to add a new key, and the module no longer makes it again for one: the
  # apply would change nothing that logs in, and `up` would wait for SSH in vain.
  defp key_in_place(server, vars, %{created?: false, in_place: false}) do
    if key_words(vars["ssh_public_key"] || "") ==
         key_words(recorded_vars(server)["ssh_public_key"] || ""),
       do: :ok,
       else:
         {:error,
          "ehosctl changed nothing. ehos-#{server.name} was made before Oracle Cloud servers " <>
            "took a new provisioning key in place, so the new key would never reach it. Make " <>
            "the server again with the new key with " <>
            "#{suggested(server, "up --provisioning-key FILE --replace")}: everything on " <>
            "the server is lost. Or keep the provisioning key that ehosctl recorded."}
  end

  defp key_in_place(_server, _vars, _planned), do: :ok

  # `--replace` only where the plan replaces the server: one that only makes a server gone missing
  # needs none, and would replace it if it came back.
  defp not_own_key(server, planned) do
    replace = if Provider.instance(server.provider) in planned.deleted, do: "--replace ", else: ""

    {:error,
     "ehosctl changed nothing. The plan makes ehos-#{server.name}, and the new server would take " <>
       "the provisioning key, not #{server.ssh_key}.pub, which you log in with. Give your own " <>
       "key to the new server with " <>
       suggested(
         server,
         "up #{replace}--provisioning-key #{Shell.word(server.ssh_key <> ".pub")}"
       )}
  end

  defp address_kept(_server, []), do: :ok

  # The domain of the installation points to the reserved address, and a deleted one does not
  # come back. A state that an older `adopt` wrote is one cause (ehos-tools#1359).
  defp address_kept(server, taken) do
    {:error,
     "Applying this would take the reserved public address from ehos-#{server.name}, and the " <>
       "provider would delete it. Nothing was changed. The plan changes " <>
       "#{Enum.join(taken, ", ")}. A state that an older `adopt` wrote is one cause: move " <>
       "#{server.dir} aside, then run #{suggested(server, "adopt --provider oci")} again"}
  end

  defp allow_move(_server, %{moved: nil}, _move?), do: :ok
  defp allow_move(_server, _planned, true), do: :ok

  # eh-os D-124: said after the apply too (`moved/3`), but by then the old address is released,
  # and the console and every application stop answering at once. Asked for before, as a removal
  # is, so the operator chooses the time (ehos-tools#1378).
  defp allow_move(server, %{moved: moved} = planned, false) do
    {:error,
     "ehosctl changed nothing. Applying this moves ehos-#{server.name} from #{moved} to a new " <>
       "address. #{Provider.title(server.provider)} releases " <>
       "#{moved} and can give it to someone else. Until you act, these stop working:\n" <>
       "  - the console and each application: a host of sslip.io names #{moved}, so install " <>
       "EHOS again with --host and the new address; a host of your own needs its DNS record " <>
       "changed;\n" <>
       "  - each rule that admits #{moved}, such as a mail relay's rule, and each pipeline " <>
       "that names the console.\n" <>
       "Choose a time, then run #{suggested(server, "up")} again, with the same options and " <>
       "--move-address. ehosctl says the new address when the apply is done" <>
       kept_by_older_modules(server, planned)}
  end

  # Oracle's module before EHOS 0.34.0 gives the server an ephemeral address, which an apply that
  # keeps the instance keeps: when the plan drops that address from a server it keeps, the modules
  # last applied serve a change that cannot wait. Any other move (a server made again, an address
  # every release reserves) happens with those modules too.
  defp kept_by_older_modules(server, %{ephemeral_dropped?: true}),
    do:
      ". If a change cannot wait, such as the addresses that SSH admits, run " <>
        "#{suggested(server, "up")} with the modules last applied to the server, from a " <>
        "release before EHOS 0.34.0: they keep its address"

  defp kept_by_older_modules(_server, _planned), do: ""

  defp allow_removal(_server, [], _replace?), do: :ok
  defp allow_removal(_server, _removed, true), do: :ok

  # A copy of the state older than the last `up` also plans removals (eh-os#1967,
  # ehos-tools#1264), so the refusal names that cause before it offers --replace. --replace
  # always makes the server again (`-replace=` of the instance), whatever the plan removes, so the
  # refusal says what that loses.
  defp allow_removal(server, removed, false) do
    {:error,
     "Applying this would remove or replace #{Enum.join(removed, ", ")}. Nothing was changed. " <>
       "Check the resources that this message names before you choose. A copy of the state " <>
       "older than the last up is one cause: then do not use --replace. Get a copy made after " <>
       "the last up from the installation administrator who owns the state. If no installation " <>
       "administrator is left, follow #{@get_in}. If the removal is meant, run " <>
       "#{suggested(server, "up")} again with --replace. --replace also makes the server again, " <>
       "with a new disk, without the databases on the old one; a different " <>
       "--availability-domain than before is a different server"}
  end

  # The state's address is what the last apply saw. One interrupted while the server was being
  # made can keep the address the server had then, which the provider may since have given to
  # someone else's machine, so the state is refreshed from the provider first.
  defp refreshed_address(server) do
    with :ok <- scope_held(server),
         :ok <-
           tofu(server, [
             "apply",
             "-refresh-only",
             # The instance and what it depends on, not the rest: its address is all this needs.
             "-target=#{Provider.instance(server.provider)}",
             "-input=false",
             "-auto-approve" | var_file(server)
           ]),
         do: address(server)
  end

  # eh-os D-127: on OVHcloud the credentials are a clouds.yaml entry, whose project the provider
  # takes whatever the module says, and a destroy or a targeted refresh reads no data source. One
  # whose credentials scope another project would find nothing of the installation there, empty the
  # state and report success, the server running on unseen. So before either, a plan, which
  # changes and keeps nothing, reads the scope, and the module's postcondition refuses any project
  # but the recorded one. A plain plan: in a refresh-only one, OpenTofu reports a failed condition
  # as a warning and succeeds.
  defp scope_held(%__MODULE__{provider: :ovh} = server) do
    case tofu_result(server, ["plan", "-input=false" | var_file(server)]) do
      {_output, 0} ->
        :ok

      {output, _status} when is_binary(output) ->
        # The entry is the recorded variables', which only `up` rewrites: `--os-cloud` on this
        # command would not reach the plan.
        {:error,
         "OpenTofu's plan before this command failed, so nothing was changed. If it says the " <>
           "credentials scope another project than the one ehos-#{server.name} was made in, " <>
           "name the clouds.yaml entry for that project with " <>
           suggested(server, "up --os-cloud ENTRY") <>
           ", which records it, then run this " <>
           "command again:\n" <> errors(output)}

      result ->
        failure("tofu plan", result)
    end
  end

  defp scope_held(_server), do: :ok

  defp address(server) do
    case tofu_result(server, ["output", "-json"]) do
      {output, 0} ->
        case output |> json() |> Jason.decode() do
          {:ok, %{"public_ip" => %{"value" => address}}} when is_binary(address) -> {:ok, address}
          _other -> {:error, "The state has no server. Make it with #{suggested(server, "up")}"}
        end

      {output, status} when is_binary(output) ->
        {:error, Failure.exited("tofu output", status, errors(output))}

      result ->
        failure("tofu output", result)
    end
  end

  # cloud-init's `status --wait` returns once the first boot is done: 0 when every step passed.
  # SSH refuses until the server's sshd starts, which is retried; 255 is ssh's own failure.
  # `waited` is when the wait began and how many whole minutes of it were said, or `nil` before
  # the first try that SSH refused.
  defp wait_for_first_boot(server, address, attempts \\ @first_boot_attempts, waited \\ nil) do
    case ssh(server, address, ["cloud-init status --wait >/dev/null; cloud-init status --long"]) do
      {output, 0} ->
        if output =~ "status: done",
          do: :ok,
          else: {:error, "The server's first boot did not finish cleanly:\n" <> output}

      # cloud-init 23.4 and later exit 2 when the boot finished with recoverable errors, such as a
      # deprecated key; what k3s needs ran.
      {output, 2} ->
        if output =~ "status: done" do
          server.progress.(
            {:warning, "The first boot of ehos-#{server.name} finished with recoverable errors.",
             nil}
          )

          server.progress.({:tool_output, "cloud-init status --long", output})
          :ok
        else
          {:error, "The server's first boot did not finish cleanly:\n" <> output}
        end

      {output, 255} when is_binary(output) ->
        not_answering(server, address, attempts, output, waited)

      {output, status} when is_binary(output) ->
        {:error,
         "The server's first boot failed (exit status #{status}). Its log is " <>
           "/var/log/cloud-init-output.log on the server:\n" <> output}

      result ->
        failure("ssh", result)
    end
  end

  defp not_answering(server, address, attempts, output, waited) do
    cond do
      # A host key known for this address, and another one answering: never retried (D-124).
      output =~ "Host key verification failed" ->
        {:error,
         "The server at #{address} answered SSH with another host key than the one " <>
           "recorded for ehos-#{server.name}. The module was applied, but nothing was run " <>
           "on the server. Compare the keys with #{Provider.console(server.provider)} " <>
           "before trusting it:\n" <> output}

      attempts > 1 ->
        waited = say_waiting(server, waited)
        server.clock.sleep(@first_boot_interval)
        wait_for_first_boot(server, address, attempts - 1, waited)

      true ->
        {:error,
         "The server at #{address} never answered SSH:\n" <> output <> boot_hint(server, output)}
    end
  end

  # A sign of life while SSH does not answer: when the wait begins, and then once for each whole
  # minute of it, by the clock, so that a try which takes its own time counts too.
  defp say_waiting(server, nil) do
    text = String.trim("Waiting for the server to answer SSH. " <> admitted(server))
    server.progress.({:waiting, text, 0})
    %{text: text, began: server.clock.utc_now(), minutes: 0}
  end

  defp say_waiting(server, waited) do
    elapsed = DateTime.diff(server.clock.utc_now(), waited.began, :millisecond)
    minutes = div(elapsed, 60_000)

    if minutes > waited.minutes do
      server.progress.({:waiting, waited.text, elapsed})
      %{waited | minutes: minutes}
    else
      waited
    end
  end

  # The tunnel is kept when it already goes where it should; one to another address or port, or
  # a control socket left by a master that is gone, is cleared first, since `ssh -M` beside a
  # stale socket would open a forward nothing can close.
  # sobelow_skip ["Traversal.FileModule"]
  defp open(server, address, port) do
    target = %{"address" => address, "port" => port}

    case control(server, address, "check") do
      :ok ->
        if tunnel_target(server) == target, do: :ok, else: reopen(server, target)

      :not_open ->
        start_tunnel(server, target)

      # A master that does not answer may still hold the port: clearing its socket would leave a
      # forward nothing can close, so the operator stops it (eh-os#291).
      :timeout ->
        {:error, wedged(server)}
    end
  end

  defp reopen(server, target) do
    case close(server) do
      :timeout -> {:error, wedged(server)}
      _closed -> start_tunnel(server, target)
    end
  end

  # `pkill -f` matches the pattern anywhere in a command line, so it is the arguments only the
  # master is started with, `master_args/1`, as `start_tunnel/2` gives them: not the
  # `ssh -S <socket> -O check` that may hang beside it, nor anything else that names the path
  # (ehos-tools#571). `--` keeps a pattern that starts with `-` from reading as pkill's option.
  defp wedged(server) do
    socket = socket_path(server)
    master = server |> master_args() |> Enum.map_join(" ", &Shell.pattern/1)

    "The tunnel's ssh master does not answer on #{socket} within #{div(@control_timeout, 1000)} " <>
      "seconds. Stop it (`pkill -f -- #{Shell.word(master)}`), then run this again"
  end

  # What makes an ssh the tunnel's master, one after another on its command line.
  defp master_args(server),
    do: ["-M", "-S", socket_path(server), "-o", "ExitOnForwardFailure=yes"]

  # sobelow_skip ["Traversal.FileModule"]
  defp start_tunnel(server, %{"address" => address, "port" => port} = target) do
    server.progress.({:step, "Opening the tunnel to #{address}"})
    # `-O exit` returns before the old master unlinks its socket; `ssh -M` beside a socket that
    # exists opens a forward without one, which nothing could close.
    _removed = File.rm(socket_path(server))

    args =
      ssh_options(server) ++
        [
          "-f",
          "-N"
        ] ++
        master_args(server) ++
        [
          "-L",
          "127.0.0.1:#{port}:127.0.0.1:6443",
          "#{@user}@#{address}"
        ]

    # `ssh -f` goes to the background once the forward is up, keeping the output it was given; a
    # pipe would then never close and the call would never return. So its output goes to a file
    # in the installation, read back when it fails.
    log = Path.join(server.dir, "tunnel.log")
    script = ~S(exec ssh "$@" </dev/null >"$0" 2>&1)

    case server.runner.run("sh", ["-c", script, log | args]) do
      {_output, 0} ->
        case PrivateFile.write(tunnel_path(server), Jason.encode!(target)) do
          :ok ->
            :ok

          {:error, reason} ->
            {:error,
             "The tunnel is open, but #{tunnel_path(server)} cannot be written: " <>
               "#{:file.format_error(reason)}. Close it with #{suggested(server, "tunnel --close")}"}
        end

      {_output, status} when is_integer(status) ->
        output = read_log(log)

        {:error,
         Failure.printed(
           "`ssh` could not open the tunnel (exit status #{status})." <> ssh_hint(server, output),
           "ssh",
           output
         )}

      result ->
        failure("sh", result)
    end
  end

  # The port this installation's open tunnel holds, or the first from 16443 that no other
  # installation's open tunnel holds: two installations' tunnels on one port would fail, the second
  # with `ExitOnForwardFailure` (eh-os#253). Another installation's record counts only while its
  # control socket answers: a master that died without `tunnel --close`, in a reboot or a sleep,
  # leaves its record behind and holds nothing (eh-os#285). So does this installation's own: a port
  # it held before a reboot may be another's open tunnel's now.
  # sobelow_skip ["Traversal.FileModule"]
  defp default_port(server) do
    case tunnel_target(server) do
      %{"port" => port} when port in 1..65_535//1 ->
        if open?(server, socket_path(server)), do: port, else: free_port(server)

      _none ->
        free_port(server)
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp free_port(server) do
    home = Path.dirname(server.dir)

    # Installations only: a name `up` takes holds no `%` or `~`, which ssh would expand in `-S`.
    others =
      case File.ls(home) do
        {:ok, names} -> Enum.filter(names -- [server.name], &valid_name?/1)
        {:error, _reason} -> []
      end

    taken =
      for name <- others,
          dir = Path.join(home, name),
          %{"port" => port} <- [read_tunnel(Path.join(dir, "tunnel.json"))],
          open?(server, Path.join(dir, "tunnel.sock")),
          into: MapSet.new(),
          do: port

    Enum.find(@default_port..65_535//1, @default_port, &(&1 not in taken))
  end

  # Whether an ssh master answers on `socket`; none is asked where there is no socket. The host is
  # a placeholder, as for `-O exit`: the socket names the master, and nothing read from another
  # installation's record reaches ssh's command line.
  # sobelow_skip ["Traversal.FileModule"]
  # One that does not answer in time counts as open: its port is not taken for another tunnel.
  defp open?(server, socket),
    do:
      File.exists?(socket) and
        control_socket(server, socket, "server", "check") in [:ok, :timeout]

  defp tunnel_target(server), do: read_tunnel(tunnel_path(server))

  @doc """
  The record of a tunnel at `path`, `tunnel.json`, as a map, or `nil` when it is missing, is not a
  small regular file, or is not a JSON object.
  """
  @spec read_tunnel(Path.t()) :: map() | nil

  @record_limit 4096

  # A tunnel's record: a small regular file, never a FIFO or a link to a device, which would
  # block or never end. `lstat` refuses those before the file is opened, since opening a FIFO
  # blocks; the open file is then checked again, by its handle, to be the regular file `lstat`
  # saw, and read at most to the limit, so a file swapped in between is neither read without end
  # nor taken for the record. Erlang opens neither without blocking on a FIFO nor without
  # following a link (no `O_NONBLOCK` or `O_NOFOLLOW`), so a FIFO swapped in between the two can
  # still block the open itself; the directory is the operator's own, mode 0700 (eh-os#285).
  # sobelow_skip ["Traversal.FileModule"]
  def read_tunnel(path) do
    with {:ok, %File.Stat{type: :regular, size: size} = seen} when size <= @record_limit <-
           File.lstat(path),
         {:ok, contents} <- read_record(path, seen),
         {:ok, %{} = target} <- Jason.decode(contents) do
      target
    else
      _none -> nil
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp read_record(path, seen) do
    with {:ok, file} <- :file.open(path, [:read, :binary, :raw]) do
      try do
        with {:ok, info} <- :file.read_file_info(file, time: :posix),
             %File.Stat{type: :regular, inode: inode, major_device: device}
             when inode == seen.inode and device == seen.major_device <-
               File.Stat.from_record(info),
             {:ok, contents} when byte_size(contents) <= @record_limit <-
               :file.read(file, @record_limit + 1) do
          {:ok, contents}
        else
          _other -> :error
        end
      after
        :file.close(file)
      end
    end
  end

  # eh-os D-124: a server whose address changed, as one made with an ephemeral address does once
  # when it moves to a reserved one. What outside the installation admitted the old address, and
  # the console's host that names it, must be told.
  # Said as soon as the apply is done, before the server is reached: a run that fails after it
  # still says it, and the next run sees no change of address to say again.
  defp moved(server, before, address) when is_binary(before) and before != address do
    server.progress.(
      {:warning, "The address of ehos-#{server.name} changed from #{before} to #{address}.",
       moved_note(server, address)}
    )

    :ok
  end

  defp moved(_server, _before, _address), do: :ok

  defp moved_note(server, address),
    do:
      "#{Provider.title(server.provider)} can give the old address to someone else. Remove " <>
        "the old address now from each rule that admits it, such as a mail relay's rule. Stop " <>
        "the pipelines that still name it. Give the new address to each rule and pipeline " <>
        "that needs it.\n" <>
        "A console's host of sslip.io names the old address too: install EHOS again with " <>
        "--host #{EhosPlatform.Install.sslip_host(address)}, which every application's address " <>
        "follows. A host of your own needs its DNS record changed instead."

  # D-124: a server moved to another address in place is the same server, with the same host key.
  # Its keys are recorded for the new address too before it is reached, so `accept-new` refuses a
  # different key there, as it would at the old one. A server made again was forgotten already.
  # sobelow_skip ["Traversal.FileModule"]
  defp carry_host_key(server, before, address) when is_binary(before) and before != address do
    path = Path.join(server.dir, "known_hosts")

    case File.read(path) do
      {:ok, contents} -> carry_host_key_in(path, contents, before, address)
      {:error, :enoent} -> :ok
      {:error, reason} -> {:error, "#{path} cannot be read: #{:file.format_error(reason)}"}
    end
  end

  defp carry_host_key(_server, _before, _address), do: :ok

  defp carry_host_key_in(path, contents, before, address) do
    lines = String.split(contents, "\n", trim: true)
    known? = Enum.any?(lines, &(&1 |> host_field() |> Enum.member?(address)))

    carried =
      for line <- lines,
          before in host_field(line),
          [_hosts, rest] <- [String.split(line, " ", parts: 2)],
          do: address <> " " <> rest

    # A file whose last line has no newline, as one edited by hand may, is given one first.
    separator = if contents == "" or String.ends_with?(contents, "\n"), do: "", else: "\n"

    if known? or carried == [],
      do: :ok,
      else: append_host_keys(path, separator <> Enum.map_join(carried, &(&1 <> "\n")))
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp append_host_keys(path, keys) do
    case File.write(path, keys, [:append]) do
      :ok -> :ok
      {:error, reason} -> {:error, "#{path} cannot be written: #{:file.format_error(reason)}"}
    end
  end

  defp host_field(line), do: line |> String.split(" ", parts: 2) |> hd() |> String.split(",")

  # The host key was trusted on first contact. Its fingerprint, as `ssh-keygen -l` prints it, can
  # be compared with the ones cloud-init writes to the instance's console output, which no one
  # between this machine and the server can change.
  defp host_key_values(server, address) do
    case host_key_fingerprints(Path.join(server.dir, "known_hosts"), address) do
      [] ->
        []

      fingerprints ->
        [
          {"SSH host key",
           Enum.join(fingerprints, "\n") <>
             "\nTrusted on first contact. Compare it with #{Provider.console(server.provider)}."}
        ]
    end
  end

  @doc """
  The SHA-256 fingerprints of `address`'s keys in a `known_hosts` file, as `ssh-keygen -l` prints
  them, or none when the file is missing or names other hosts only.
  """
  @spec host_key_fingerprints(Path.t(), String.t()) :: [String.t()]
  # sobelow_skip ["Traversal.FileModule"]
  def host_key_fingerprints(path, address) do
    case File.read(path) do
      {:ok, contents} ->
        for line <- String.split(contents, "\n", trim: true),
            [hosts, type, key | _] <- [String.split(line, " ")],
            address in String.split(hosts, ","),
            {:ok, blob} <- [Base.decode64(key)] do
          "#{type} SHA256:" <> Base.encode64(:crypto.hash(:sha256, blob), padding: false)
        end

      {:error, _reason} ->
        []
    end
  end

  @doc """
  What to do when `ssh` to the server failed after printing `output`, on a line of its own: the
  key's hint when the server refused the key, which shows that the address is admitted; else the
  blocks SSH admits, and how to admit this machine's addresses.
  """
  @spec ssh_hint(t(), String.t()) :: String.t()
  def ssh_hint(server, output) do
    if output =~ "Permission denied (publickey",
      do: key_hint(server),
      else: address_hint(server)
  end

  # In `up`, the key refused is the one it just put on the server: giving it again changes nothing.
  defp boot_hint(server, output) do
    if output =~ "Permission denied (publickey",
      do:
        "\nThe server refused the key #{server.ssh_key} that `up` put on it. " <>
          not_written(
            server.provider,
            "what the first boot said in " <> Provider.console(server.provider)
          ),
      else: address_hint(server)
  end

  # GCP refuses the keys in an instance's metadata when OS Login is enforced, as an organisation
  # policy can do.
  defp not_written(:gcp, log),
    do:
      "An organisation policy that enforces OS Login refuses every key that `up` puts on a " <>
        "server; else cloud-init did not write it. Read #{log}"

  defp not_written(_provider, log), do: "Cloud-init may not have written it: read #{log}"

  # A recorded key this machine lacks, as from a copy of the installation, is not refused: it was
  # never offered.
  # sobelow_skip ["Traversal.FileModule"]
  defp key_hint(server) do
    if server.key_recorded and not File.regular?(server.ssh_key),
      do: "\nThe key #{server.ssh_key} that `up` recorded is not on this machine. " <> give_key(),
      else: refused_hint(server)
  end

  defp refused_hint(server) do
    differs = if other_key?(server), do: ": #{other_key()}", else: ""
    "\nThe server refused the SSH key #{server.ssh_key}#{differs}. " <> give_key()
  end

  defp give_key,
    do:
      "Give the private key that the server takes, your own or the provisioning key, with " <>
        "`--ssh-key`"

  defp other_key,
    do:
      "its .pub is not the provisioning key, so the server takes it only when an installation " <>
        "administrator added it with `admin add`"

  # Whether the key's `.pub` is another key than the one the last `up` wrote into the variables,
  # by type and key, whatever their comments; false when either is not known.
  # sobelow_skip ["Traversal.FileModule"]
  defp other_key?(server) do
    with %{"ssh_public_key" => recorded} when is_binary(recorded) <- recorded_vars(server),
         {:ok, public} <- File.read(server.ssh_key <> ".pub") do
      key_words(public) != key_words(recorded)
    else
      _unknown -> false
    end
  end

  defp key_words(public_key), do: public_key |> String.split() |> Enum.take(2)

  # SSH is admitted from the addresses `up` wrote, by default the one this machine had then. A
  # connection that changes its public address, as many home and mobile ones do, is then dropped
  # by the cloud's firewall without an answer.
  # ehos-tools#157: the addresses admitted are said, since a machine whose network leaves through
  # another one waits for SSH with nothing else to tell it why.
  defp address_hint(server) do
    "\n" <>
      admitted(server) <>
      "If this machine's public address changed since SSH admitted it, run " <>
      "#{suggested(server, "allow")}. It admits the current addresses of this machine for your " <>
      "name, and changes nothing else. A network can also reach the internet through more than " <>
      "one address, and SSH may leave through one that was not seen: give each of them to " <>
      "`allow` with `--address`, as `<address>/32`, or the range your provider assigns from, " <>
      "/16 or narrower"
  end

  defp admitted(server) do
    case previous(server, "ssh_from", []) do
      [_ | _] = blocks -> "SSH is admitted from #{Enum.join(blocks, ", ")} only. "
      _none -> ""
    end
  end

  # The runner gives a program's errors with its output, and OpenTofu warns on stderr. `-json`
  # prints one object, which starts a line with `{` and ends a line with `}`: the first such
  # stretch that decodes is it, so a warning beside it, braces and all, is left out. When none
  # decodes, the caller refuses rather than guesses.
  defp json(output) do
    lines = output |> String.split("\n") |> Enum.drop_while(&(not String.starts_with?(&1, "{")))

    1..max(length(lines), 1)//1
    |> Stream.map(&(lines |> Enum.take(&1) |> Enum.join("\n")))
    |> Enum.find(output, &match?({:ok, %{}}, Jason.decode(&1)))
  end

  # OpenTofu prints the whole plan before an error; the error and what follows it is what says
  # what went wrong.
  defp errors(output) do
    case :binary.match(output, "Error:") do
      {start, _length} -> binary_part(output, start, byte_size(output) - start)
      :nomatch -> output
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp read_log(path) do
    case File.read(path) do
      {:ok, contents} -> contents
      {:error, _reason} -> ""
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp close(server) do
    closed = File.exists?(socket_path(server)) and control(server, "server", "exit")

    # A master that does not answer may still hold the port its record names: the record stays,
    # so no other tunnel takes that port meanwhile.
    case closed do
      :ok ->
        _removed = File.rm(tunnel_path(server))
        :ok

      :timeout ->
        :timeout

      _not_open ->
        _removed = File.rm(tunnel_path(server))
        :not_open
    end
  end

  # What the installation knows about a server that is going: the tunnel to it, its host key and
  # its kubeconfig.
  defp forget(server) do
    _closed = close(server)
    forget_files(server)
  end

  # D-124: the address the server had before an apply, kept until the server is reached at the one
  # it has after. A run that stops in between, once the state holds the new address, would leave
  # the next run's plan no change to see: it reads this instead, so the note and the host key's
  # carry are not lost. An older one is never overwritten by a later run's.
  @previous_address "previous_address"

  # A write that was killed before its rename leaves its file beside the one it replaces, the
  # kubeconfig's with the cluster's administrator key (ehos-tools#1023): those go too.
  # sobelow_skip ["Traversal.FileModule"]
  defp forget_files(server) do
    Enum.each(
      ["known_hosts", "kubeconfig", @previous_address],
      &File.rm(Path.join(server.dir, &1))
    )

    PrivateFile.remove_leftovers(server.dir)
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp previous_address(server) do
    with {:ok, %File.Stat{type: :regular, size: size}} when size <= 64 <-
           File.lstat(Path.join(server.dir, @previous_address)),
         {:ok, contents} <- File.read(Path.join(server.dir, @previous_address)),
         address = String.trim(contents),
         {:ok, _ip} <- :inet.parse_ipv4strict_address(String.to_charlist(address)) do
      address
    else
      _none -> nil
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp keep_previous_address(server, address) when is_binary(address) do
    case PrivateFile.write(Path.join(server.dir, @previous_address), address <> "\n") do
      :ok ->
        :ok

      {:error, reason} ->
        {:error, "#{@previous_address} cannot be written: #{:file.format_error(reason)}"}
    end
  end

  defp keep_previous_address(_server, _address), do: :ok

  # sobelow_skip ["Traversal.FileModule"]
  defp forget_previous_address(server), do: File.rm(Path.join(server.dir, @previous_address))

  defp control(server, address, command),
    do: control_socket(server, socket_path(server), address, command)

  # eh-os#291: a master that is wedged, or a socket that accepts and never answers, would block `-O`
  # for ever, and `ConnectTimeout` does not cover the multiplexing handshake: the command is
  # bounded. `-F none`, since the socket names the master and the operator's `~/.ssh/config`, a
  # `Match exec` in it for one, has nothing to add to a control command.
  defp control_socket(server, socket, address, command) do
    args = ["-F", "none", "-S", socket, "-O", command, "#{@user}@#{address}"]

    case server.runner.run_bounded("ssh", args, @control_timeout) do
      {_output, 0} -> :ok
      {:error, :timeout} -> :timeout
      _not_open -> :not_open
    end
  end

  # The kubeconfig k3s writes holds the cluster's CA and an admin client key. It is read over SSH
  # and written readable by this user alone from its first byte, replacing the file before rather
  # than writing into it (ehos-tools#1023); it is never printed, so a failure says what went wrong
  # without its contents. `{:ok, new?}`: whether its credential differs from the one in the file
  # before, which another server, not another port, gives (ehos-tools T-30).
  defp write_kubeconfig(server, address, port, nil) do
    case administrator(server) do
      nil -> copy_k3s_kubeconfig(server, address, port)
      {name, id} -> own_kubeconfig(server, address, port, Administrators.user(name, id))
    end
  end

  defp write_kubeconfig(server, _address, port, kept),
    do: write_own(server, port, kept.user, kept.cas, kept, false)

  # eh-os D-199: the installation administrator's own key and certificate. The certificate in the
  # kubeconfig is kept while it is theirs, the client CA signed it and it has an hour left; else a
  # new one is issued through the CSR API. k3s's admin file stays on the server.
  defp own_kubeconfig(server, address, port, user) do
    path = kubeconfig_path(server)
    {certificate, key} = previous_client(path)

    with {:ok, cas} <- ClientCertificate.read_cas(server, address),
         {:ok, client, new?} <- client(server, address, user, {certificate, key}, cas.client),
         do: write_own(server, port, user, cas, client, new?)
  end

  defp write_own(server, port, user, cas, client, new?) do
    config =
      ClientCertificate.kubeconfig(
        context(server),
        port,
        cas.server,
        client.certificate,
        client.key
      )

    with :ok <- write_config(kubeconfig_path(server), config) do
      {:ok,
       %{
         kind: :kubeconfig,
         new?: new?,
         values: [{"Certificate", certificate_said(user, client.certificate)}],
         warnings: []
       }}
    end
  end

  defp client(server, address, user, {certificate, key}, client_ca) do
    if ClientCertificate.usable?(certificate, key, user, client_ca, server.clock.utc_now()) do
      {:ok, %{certificate: certificate, key: key}, false}
    else
      with {:ok, issued} <- ClientCertificate.issue(server, address, user),
           do: {:ok, issued, true}
    end
  end

  defp certificate_said(user, certificate) do
    case ClientCertificate.expires(certificate) do
      nil -> user
      expires -> "#{user}, until #{Calendar.strftime(expires, "%Y-%m-%d %H:%M UTC")}"
    end
  end

  # The client certificate and key in the kubeconfig before, as PEM, or nils.
  # sobelow_skip ["Traversal.FileModule"]
  defp previous_client(path) do
    with {:ok, contents} <- File.read(path),
         {:ok, %{"users" => [%{"user" => %{} = user} | _]}} <- Jason.decode(contents),
         %{"client-certificate-data" => certificate, "client-key-data" => key}
         when is_binary(certificate) and is_binary(key) <- user,
         {:ok, certificate} <- Base.decode64(certificate),
         {:ok, key} <- Base.decode64(key) do
      {certificate, key}
    else
      _none -> {nil, nil}
    end
  end

  defp write_config(path, config) do
    case PrivateFile.write(path, Jason.encode_to_iodata!(config, pretty: true)) do
      :ok -> :ok
      {:error, reason} -> {:error, "#{path} cannot be written: #{:file.format_error(reason)}"}
    end
  end

  # A workstation that records no installation administrator, as on an installation not moved
  # to eh-os D-199 yet, copies k3s's admin file as before, and is told how to move.
  defp copy_k3s_kubeconfig(server, address, port) do
    before = server |> kubeconfig_path() |> previous_credential()

    with {:ok, contents} <- read_remote_kubeconfig(server, address),
         {:ok, config} <- rewrite_kubeconfig(contents, context(server), port),
         :ok <- write_config(kubeconfig_path(server), config) do
      {:ok,
       %{
         kind: :k3s_kubeconfig,
         new?: before == nil or before != credential_hash(config),
         values: [],
         warnings: [
           {"The kubeconfig holds the certificate of k3s that each installation administrator shares.",
            "To get a certificate of your own, ask an installation administrator to add you " <>
              "with `admin add`. Then run #{suggested(server, "tunnel --ssh-key PRIVATE_KEY")} " <>
              "with the private key of the key that you gave."}
         ]
       }}
    end
  end

  defp read_remote_kubeconfig(server, address) do
    case ssh(server, address, ["sudo cat /etc/rancher/k3s/k3s.yaml 2>/dev/null"]) do
      {contents, 0} ->
        {:ok, contents}

      {_contents, status} when is_integer(status) ->
        {:error, "The server's kubeconfig could not be read over SSH (exit status #{status})"}

      result ->
        failure("ssh", result)
    end
  end

  @doc """
  Turns the kubeconfig k3s writes, whose cluster, user and context are all `default` and whose
  server is `https://127.0.0.1:6443`, into one whose names are `context` and whose server is the
  tunnel's local `port`. k3s's certificate names 127.0.0.1, so TLS is verified as it is on the
  server.
  """
  @spec rewrite_kubeconfig(String.t(), String.t(), pos_integer()) ::
          {:ok, map()} | {:error, Failure.message()}
  def rewrite_kubeconfig(contents, context, port) do
    with {:ok, %{"clusters" => [cluster], "users" => [user]} = config} <-
           YamlElixir.read_from_string(contents),
         %{"cluster" => %{} = cluster_data} <- cluster,
         %{"user" => %{} = user_data} <- user do
      {:ok,
       %{
         config
         | "clusters" => [
             %{
               "name" => context,
               "cluster" => Map.put(cluster_data, "server", "https://127.0.0.1:#{port}")
             }
           ],
           "users" => [%{"name" => context, "user" => user_data}]
       }
       |> Map.put("contexts", [
         %{"name" => context, "context" => %{"cluster" => context, "user" => context}}
       ])
       |> Map.put("current-context", context)}
    else
      _other ->
        {:error, "The server's kubeconfig is not one cluster and one user, as k3s writes it"}
    end
  end

  # The hash of the credential in the kubeconfig this module wrote before, or nil when there is
  # none it can read.
  # sobelow_skip ["Traversal.FileModule"]
  defp previous_credential(path) do
    with {:ok, contents} <- File.read(path),
         {:ok, %{} = config} <- Jason.decode(contents) do
      credential_hash(config)
    else
      _none -> nil
    end
  end

  # A hash of a kubeconfig's client certificate and key, computed in memory and never kept, or
  # nil when it holds none.
  defp credential_hash(%{"users" => [%{"user" => %{} = user} | _]}) do
    with cert when is_binary(cert) <- user["client-certificate-data"],
         key when is_binary(key) <- user["client-key-data"] do
      :crypto.hash(:sha256, [cert, 0, key])
    else
      _missing -> nil
    end
  end

  defp credential_hash(_config), do: nil

  defp ssh(server, address, command) do
    server.runner.run("ssh", ssh_options(server) ++ ["#{@user}@#{address}" | command])
  end

  # The host key is recorded on first contact in the installation's own known_hosts, which `down`
  # removes, so a server made again is met as new and a different key at a known address is
  # refused.
  defp ssh_options(server) do
    [
      "-i",
      server.ssh_key,
      "-o",
      "IdentitiesOnly=yes",
      "-o",
      "UserKnownHostsFile=#{Path.join(server.dir, "known_hosts")}",
      "-o",
      "StrictHostKeyChecking=accept-new",
      "-o",
      "BatchMode=yes",
      "-o",
      "ConnectTimeout=10",
      # A session that goes silent, as when this machine's address changes during
      # `cloud-init status --wait`, ends after a minute instead of never.
      "-o",
      "ServerAliveInterval=15",
      "-o",
      "ServerAliveCountMax=4",
      "-o",
      "LogLevel=ERROR",
      # Plain host names, so the fingerprint `up` prints can be found; Debian and Ubuntu hash them
      # by default.
      "-o",
      "HashKnownHosts=no"
    ]
  end

  # `protection` is `:unprotected` for the commands that lift the provider's deletion protection
  # and remove the server; every other runs with the module's own, whatever the operator's shell
  # sets.
  defp tofu(server, args, protection \\ :protected) do
    case tofu_result(server, args, protection) do
      {_output, 0} -> :ok
      result -> failure("tofu #{subcommand(args)}", result)
    end
  end

  # The subcommand of OpenTofu that `args` run, the first word that is no option, as a failure
  # names it.
  defp subcommand(args), do: Enum.find(args, "", &(not String.starts_with?(&1, "-")))

  # sobelow_skip ["Traversal.FileModule"]
  defp tofu_result(server, args, protection \\ :protected) do
    result = run_tofu(server, args, protection)
    # OpenTofu writes the state, and its backup, readable by others; the directory is not, and the
    # state is encrypted, but the files are kept as private as everything else here.
    Enum.each(Path.wildcard(Path.join(server.dir, "terraform.tfstate*")), &File.chmod(&1, 0o600))
    result
  end

  defp run_tofu(server, args, protection) do
    env = [
      {"TF_VAR_state_passphrase", server.passphrase},
      {"TF_VAR_deletion_protection", if(protection == :unprotected, do: "false")},
      {"TF_DATA_DIR", Path.join(server.dir, "tofu")},
      {"TF_PLUGIN_CACHE_DIR", plugin_cache(server)},
      {"TF_IN_AUTOMATION", "1"}
      | cli_args() ++ server.provider_env
    ]

    case server.source do
      %Source{} = source ->
        module = Source.module(source, Provider.name(server.provider))
        server.runner.run_env("tofu", ["-chdir=#{module}" | args] ++ ["-no-color"], env)

      nil ->
        raise ArgumentError, @no_source
    end
  end

  # Arguments an operator's shell would add to every OpenTofu command, a `-var` among them, which
  # would beat the installation's variables file.
  defp cli_args do
    for command <- ["", "_init", "_plan", "_apply", "_destroy", "_output", "_show", "_import"],
        do: {"TF_CLI_ARGS" <> command, nil}
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp plugin_cache(server), do: Path.join(Path.dirname(server.dir), "plugin-cache")

  defp var_file(server), do: ["-var-file=#{vars_path(server)}"]
  defp vars_path(server), do: Path.join(server.dir, "server.tfvars.json")
  defp installation_path(server), do: Path.join(server.dir, "installation.json")
  defp kubeconfig_path(server), do: Path.join(server.dir, "kubeconfig")

  defp tunnel_path(server), do: Path.join(server.dir, "tunnel.json")
  defp socket_path(server), do: Path.join(server.dir, "tunnel.sock")
  defp context(server), do: "ehos-#{server.name}"

  # A program that is not there is named alone, without the subcommand a failure names.
  defp failure(command, {:error, :not_found}),
    do:
      {:error,
       "`#{command |> String.split(" ") |> hd()}` is not installed, or not at the version EHOS pins: `ehosctl doctor` says what is missing (`mix ehos.doctor` in eh-os)"}

  defp failure(program, {output, status}),
    do: {:error, Failure.exited(program, status, output)}
end
