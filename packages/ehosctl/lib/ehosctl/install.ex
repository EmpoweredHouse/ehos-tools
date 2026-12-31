defmodule Ehosctl.Install do
  @moduledoc """
  `ehosctl install`: installs EHOS, by version, on the server under an installation (eh-os D-79,
  D-92), with `EhosPlatform.Install` run through `Ehosctl.PlatformRunner` at the tool versions EHOS
  is tested with (T-13), through the kubeconfig `ehosctl server tunnel` wrote.

  The version is a release's, the newest unless `--version` names another, and its `release.json`
  names the image and the chart, each by digest (`Ehosctl.EhosRelease`): nobody copies a digest.
  What it installs is recorded in the Helm release, and read back before anything is changed:

    * nothing installed: EHOS is installed;
    * the same version, image and chart: it is installed again, which changes nothing in place;
    * another version, or an EHOS whose version cannot be read, as `mix ehos.install` leaves it:
      refused, since moving it is `ehosctl upgrade`'s (`Ehosctl.Upgrade`);
    * the same version with other digests: refused, since its release was changed.

  What runs is the Helm release's last deployed revision. A later one still pending is an
  operation running, or one that was interrupted, and nothing is changed under it; a later one
  that failed is said. The console's host is the one the running EHOS serves, unless `--host`
  names another, so installing the same version again keeps its address.

  The registry credential is `GHCR_TOKEN`, a classic token with `read:packages` alone, which
  private packages need: the cluster keeps it for the images after the first install, and Helm
  pulls the chart with it. Without it, the credential that the cluster holds stays, and what has
  none is pulled anonymously. Once EHOS runs, the installation is put in `config.json`
  under its name, with the console's address and the installation's CA, so `ehosctl login
  --installation <name>` needs no `EHOSCTL_CA_FILE` (T-13, T-14). `upgrade` installs through
  `install/4` too.

  The SMTP server EHOS sends mail through (eh-os D-36), so the console's invitations arrive by
  email, is given by `--smtp-host`, `--smtp-port`, `--smtp-username` and `--mail-from`, and its
  password by `SMTP_PASSWORD` alone, never an option; both are kept from the running EHOS, as the
  sign-in limits are, until `--no-mail` stops it (ehos-tools#298).

  Whether a promotion to production needs a second person (eh-os D-105) is `--four-eyes` or
  `--no-four-eyes`, kept from the running EHOS when neither is given, as the sign-in limits are:
  no later install or upgrade of EHOS 0.9.0 or later changes it (ehos-tools#296). When neither the
  flags nor the running EHOS say, the chart decides: a new installation of EHOS 0.14.0 or later
  runs without four eyes, one before 0.14.0 with them, and from 0.14.0 an upgrade or a reinstall
  keeps what the installation had, with four eyes on where the chart cannot tell (eh-os D-128). An
  EHOS before 0.9.0 has no promotions to approve, so a move to one drops the setting, and past it
  four eyes are on again, until EHOS 0.14.0 or later reads back what it recorded before.

  Whether EHOS runs its role `ei`, through which a recipient, a system outside the installation,
  reads what production applications export, is `--ei` or `--no-ei`, kept from the running EHOS as
  the four eyes are, with the names of the installation's own Secrets for its keys. After a change of
  it that failed, the running EHOS does not say if the role runs, so one of the flags is required.
  `--no-ei` removes nothing. The chart makes the role's pseudonym key, which the recovery kit of the
  owner holds, so the first run with the role warns of it.

  The company's domains under which a person can map a domain to an application (eh-os D-155)
  are `--allowed-domain`, given once for each, which replaces the list, or
  `--no-allowed-domains`, which empties it. With neither, the list of the running EHOS is kept, as
  the sign-in limits are, and `upgrade` keeps it too: Helm does not reuse a release's values, so a
  list not given again would be emptied. `EhosPlatform.Install` refuses a domain on the Public
  Suffix List, the console's host, and allowed domains without public certificates.

  A pod in an environment runs only images pinned by digest from the installation's image
  prefixes (eh-os D-55): EHOS's own, `ghcr.io/empoweredhouse/`, always, and those
  `--allowed-image-prefix` gives, once for each, such as the GitHub organization the company's
  applications publish to. The option replaces the list, `--no-allowed-image-prefixes` leaves
  EHOS's own alone, and with neither the list of the running EHOS is kept, as the allowed domains
  are. `--remove-allowed-image-prefix`, once for each, takes a prefix out of that list and keeps
  the others, so a list changed since the command was printed is not written back.
  `EhosPlatform.ImagePrefixes` refuses a prefix of another form than the chart's.

  EHOS limits the connections that one client address holds open, and those of all addresses
  together (eh-os D-229). `--ingress-uncapped`, given once for each, names addresses outside both
  limits, such as a proxy in front of EHOS, and replaces the list; `--no-ingress-uncapped` empties
  it. With neither, the list that Traefik's release has is kept. `EhosPlatform.Install` refuses an
  address that is not IPv4, and a range that holds the addresses of the cluster's pods.

  The installation's GitHub App, through which each person links a GitHub account by signing in
  with GitHub (eh-os D-222), is registered on GitHub by `--github-app`, under the GitHub account
  of the person who runs it or the organization `--github-app-owner` names, and kept by every
  later install or upgrade. Its client secret goes to the cluster alone, never to a file or the
  terminal; `GITHUB_APP_CLIENT_SECRET` replaces it there when GitHub gives a new one. An EHOS
  before 0.40.0 has no GitHub App, so a move to one is refused while the installation has one.

  The organization `--github-app-owner` names is given to EHOS 0.42.0 or later as the app's
  owner, and EHOS then allows its images, from `ghcr.io/<organization>/`, in every environment
  (eh-os D-237). An earlier EHOS is given no owner, and an app under a person's account adds no
  prefix of that account. When a new app of another owner replaces it, or a move to an
  earlier EHOS drops the owner, the old owner's prefix goes into the allowed image prefixes, also
  over `--no-allowed-image-prefixes`, so running applications keep their images, and the command
  that removes it is printed, also when the install fails after Helm wrote it.
  """

  # The keys whose warning is given once on each machine, also by a run that is not new for them,
  # and the name under which config.json marks each. T-36 moved OpenBao's key from the shared
  # password manager to the owner's recovery kit, so its mark has a new name: a machine marked
  # with T-30's `openbao_key` is told the new keeper once.
  @marks [
    openbao_key: :openbao_key_owner,
    second_factor_key: :second_factor_key,
    ei_pseudonym_key: :ei_pseudonym_key
  ]
  # eh-os D-222: the first EHOS with a GitHub App.
  @github_app_since "0.40.0"
  # eh-os D-237: the first EHOS whose chart reads `governance.github.app.owner`.
  @github_app_owner_since "0.42.0"

  @behaviour Ehosctl.Command

  alias Ehosctl.Config
  alias Ehosctl.EhosRelease
  alias Ehosctl.Failure
  alias Ehosctl.Output
  alias Ehosctl.Refusal
  alias EhosPlatform.ImagePrefixes
  alias EhosPlatform.Install, as: Platform
  alias EhosPlatform.Source

  @impl Ehosctl.Command
  def name, do: :install

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Install a release of EHOS on the server."

  @impl Ehosctl.Command
  def spec do
    [
      about:
        "Install a release of EHOS on the server of an installation, through the tunnel to the " <>
          "server. Needs GHCR_TOKEN only for private packages, and SMTP_PASSWORD for a user of " <>
          "an SMTP server.",
      options:
        [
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
            help: "The release of EHOS to install. By default the newest release."
          ],
          host: [
            long: "--host",
            value_name: "HOST",
            help:
              "The host of the console. By default the host that EHOS serves now, or " <>
                "ehos.<address>.sslip.io on a first install, from the address of the tunnel."
          ]
        ] ++
          sign_in_options() ++
          mail_options() ++
          switch_options() ++
          allowed_domains_options() ++
          image_prefix_options() ++ github_app_options() ++ ingress_options(),
      flags:
        four_eyes_flags() ++
          ei_flags() ++
          mail_flags() ++
          switch_flags() ++
          public_certificates_flags() ++
          allowed_domains_flags() ++
          image_prefix_flags() ++
          ingress_flags() ++
          github_app_flags() ++
          [
            yes: [
              long: "--yes",
              help:
                "Do not ask for confirmation. With --github-app, this also replaces the GitHub " <>
                  "App, and uses the app of any GitHub account when --github-app-owner names none."
            ]
          ]
    ]
  end

  @doc """
  The option that names the company's domains under which a person can map a domain to an
  application (eh-os D-155), `install`'s and `upgrade`'s.
  """
  @spec allowed_domains_options() :: keyword()
  def allowed_domains_options do
    [
      allowed_domain: [
        long: "--allowed-domain",
        value_name: "DOMAIN",
        multiple: true,
        help:
          "A domain of your company, such as client.example. A person can then map it, or a " <>
            "name under it, to an application in production. Give it once for each domain; " <>
            "the list replaces the list that EHOS has. By default EHOS keeps its list. Needs " <>
            "public certificates. Format: lowercase, as an A-label, never on the Public Suffix " <>
            "List."
      ]
    ]
  end

  @doc "The flag that empties the allowed domains (eh-os D-155), `install`'s and `upgrade`'s."
  @spec allowed_domains_flags() :: keyword()
  def allowed_domains_flags do
    [
      no_allowed_domains: [
        long: "--no-allowed-domains",
        help:
          "Remove all allowed domains. Remove each mapped domain first: EHOS refuses a route " <>
            "for a domain that is not allowed."
      ]
    ]
  end

  @doc """
  The option that names the registries a pod in an environment may pull its image from, besides
  EHOS's own (eh-os D-55), `install`'s and `upgrade`'s.
  """
  @spec image_prefix_options() :: keyword()
  def image_prefix_options do
    [
      allowed_image_prefix: [
        long: "--allowed-image-prefix",
        value_name: "PREFIX",
        multiple: true,
        help:
          "A registry and path that an application's image may come from, such as " <>
            "ghcr.io/client-org/. EHOS's own, ghcr.io/empoweredhouse/, is always allowed. Give " <>
            "it once for each prefix; the list replaces the list that EHOS has. By default EHOS " <>
            "keeps its list. Format: lowercase, a host with a dot or a port, a path, and a " <>
            "slash at the end."
      ],
      remove_allowed_image_prefix: [
        long: "--remove-allowed-image-prefix",
        value_name: "PREFIX",
        multiple: true,
        help:
          "A prefix to take out of the list that EHOS has. The other prefixes stay. Give it " <>
            "once for each prefix."
      ]
    ]
  end

  @doc "The flag that allows EHOS's own image prefix alone (eh-os D-55), `install`'s and `upgrade`'s."
  @spec image_prefix_flags() :: keyword()
  def image_prefix_flags do
    [
      no_allowed_image_prefixes: [
        long: "--no-allowed-image-prefixes",
        help:
          "Allow images from ghcr.io/empoweredhouse/ alone. An application whose image comes " <>
            "from another prefix then cannot start."
      ]
    ]
  end

  @doc """
  The image prefixes to allow besides EHOS's own (eh-os D-55): those `--allowed-image-prefix` in
  `parsed` gives, each once, `nil` for `--no-allowed-image-prefixes`, else those the running EHOS
  allows, `running`, refused when one of them is not of the form the platform takes, as one set
  by hand can be, less those `--remove-allowed-image-prefix` gives (`nil` when none is left).
  Each prefix given is checked as `EhosPlatform.ImagePrefixes.check/1` checks it, so `install`
  and `upgrade` refuse a wrong one before they read or register anything; `kept/4` checks
  that `running` holds those to remove.
  """
  @spec allowed_image_prefixes(Optimus.ParseResult.t(), [String.t()] | nil) ::
          {:ok, [String.t()] | nil} | {:error, :invalid, Ehosctl.Failure.message()}
  def allowed_image_prefixes(parsed, running) do
    given = parsed.options[:allowed_image_prefix] || []
    removed = parsed.options[:remove_allowed_image_prefix] || []

    case {given, parsed.flags[:no_allowed_image_prefixes] == true, removed} do
      # Kept only in the form the platform takes, so its refusal names the options that replace it.
      {[], false, removed} ->
        removed_from(running, removed)

      {_given, _no, [_removed | _rest]} ->
        {:error, :invalid,
         "--remove-allowed-image-prefix takes prefixes out of the list that runs, and " <>
           "--allowed-image-prefix and --no-allowed-image-prefixes replace the list. Give one " <>
           "of them."}

      {[], true, []} ->
        {:ok, nil}

      {_given, true, []} ->
        {:error, :invalid,
         "--no-allowed-image-prefixes allows EHOS's own images alone, so it takes no " <>
           "--allowed-image-prefix. Give one of them."}

      # Checked before the cluster is read or a GitHub App is registered; EhosPlatform.Install checks again.
      {given, false, []} ->
        checked_prefixes(given, EhosPlatform.ImagePrefixes.check(given))
    end
  end

  defp removed_from(running, removed) do
    with {:ok, kept} <-
           kept_prefixes(
             running,
             Enum.find(running || [], &(EhosPlatform.ImagePrefixes.check([&1]) != :ok))
           ),
         :ok <- removed_form(EhosPlatform.ImagePrefixes.check(removed)) do
      {:ok, without(kept, removed)}
    end
  end

  # ehos-tools#1664: each prefix to remove is in the list that runs. One not in it, such as EHOS's
  # own or the GitHub App owner's, which the chart adds, cannot be taken out of it.
  defp removable(parsed, running) do
    case Enum.uniq(parsed.options[:remove_allowed_image_prefix] || []) -- (running || []) do
      [] ->
        :ok

      [absent | _rest] ->
        {:error, :invalid,
         "The allowed image prefixes of the EHOS that runs do not hold #{absent}, so ehosctl " <>
           "cannot remove it. They hold: #{held(running)}. EHOS's own prefix and the prefix of " <>
           "the GitHub App's owner are not in the list. Nothing was changed."}
    end
  end

  defp held(running) when running in [nil, []], do: "none"
  defp held(running), do: Enum.join(running, ", ")

  defp removed_form(:ok), do: :ok
  defp removed_form({:error, refusal}), do: {:error, :invalid, refusal}

  defp without(kept, []), do: kept

  defp without(kept, removed) do
    case (kept || []) -- removed do
      [] -> nil
      left -> left
    end
  end

  defp checked_prefixes(given, :ok), do: {:ok, EhosPlatform.ImagePrefixes.extra(given)}
  defp checked_prefixes(_given, {:error, refusal}), do: {:error, :invalid, refusal}

  defp kept_prefixes(running, nil), do: {:ok, running}

  # Named by the commands that take the options: `resources add-database` and the database
  # list's commands keep the list too, and take neither.
  defp kept_prefixes(_running, refused),
    do:
      {:error, :invalid,
       "The EHOS that runs allows the image prefix #{inspect(refused)}, which ehosctl cannot " <>
         "keep: a prefix is a registry host and a path, in lowercase, ending in a slash. " <>
         Output.mentioned([
           "Replace the list with ",
           {:command, "ehosctl upgrade"},
           " or ",
           {:command, "ehosctl install"},
           ": give --allowed-image-prefix once for each prefix, or --no-allowed-image-prefixes."
         ]) <> " Nothing was changed."}

  @doc """
  The option that names the client addresses that Traefik holds outside its bounds of connections
  (eh-os D-229), `install`'s and `upgrade`'s.
  """
  @spec ingress_options() :: keyword()
  def ingress_options do
    [
      ingress_uncapped: [
        long: "--ingress-uncapped",
        value_name: "ADDRESS",
        multiple: true,
        help:
          "A client address that EHOS does not limit to 64 open connections, such as a proxy " <>
            "in front of EHOS or an office behind one address. Give it once for each address; " <>
            "the list replaces the list that EHOS has. By default EHOS keeps its list. " <>
            "Format: an IPv4 address, or a range such as 198.51.100.0/24."
      ]
    ]
  end

  @doc "The flag that empties the uncapped addresses (eh-os D-229), `install`'s and `upgrade`'s."
  @spec ingress_flags() :: keyword()
  def ingress_flags do
    [
      no_ingress_uncapped: [
        long: "--no-ingress-uncapped",
        help: "Limit the connections of each client address again, of the addresses listed too."
      ]
    ]
  end

  @doc """
  The client addresses to hold outside Traefik's bounds (eh-os D-229): those `--ingress-uncapped`
  in `parsed` gives, `[]` for `--no-ingress-uncapped`, else `nil`, which keeps those Traefik's
  release passes now. Each address given is checked as `EhosPlatform.IngressBounds.check/1` checks
  it, so `install` and `upgrade` refuse a wrong one before they read or register anything.
  """
  @spec ingress_uncapped(Optimus.ParseResult.t()) ::
          {:ok, [String.t()] | nil} | {:error, :invalid, Ehosctl.Failure.message()}
  def ingress_uncapped(parsed) do
    given = parsed.options[:ingress_uncapped] || []

    case {given, parsed.flags[:no_ingress_uncapped] == true} do
      {[], false} ->
        {:ok, nil}

      {[], true} ->
        {:ok, []}

      {_given, true} ->
        {:error, :invalid,
         "--no-ingress-uncapped removes all uncapped addresses, so it takes no " <>
           "--ingress-uncapped. Give one of them."}

      # Checked before the cluster is read or a GitHub App is registered; EhosPlatform.Install checks again.
      {given, false} ->
        case EhosPlatform.IngressBounds.check(given) do
          {:ok, checked} -> {:ok, checked}
          {:error, refusal} -> {:error, :invalid, refusal}
        end
    end
  end

  # eh-os D-155: the first EHOS whose chart takes `environments.domains.allowed`.
  @allowed_domains_since "0.27.0"

  @doc """
  The domains to allow on `version` (eh-os D-155): those `--allowed-domain` in `parsed` gives,
  without duplicates, `[]` for `--no-allowed-domains`, else those the running EHOS allows,
  `running`. `nil` when none of them says, which leaves the chart's empty list. An EHOS before
  #{@allowed_domains_since} has no such setting: given ones are refused, and kept ones are not
  sent.
  """
  @spec allowed_domains(Optimus.ParseResult.t(), [String.t()] | nil, String.t()) ::
          {:ok, [String.t()] | nil} | {:error, :invalid, Ehosctl.Failure.message()}
  def allowed_domains(parsed, running, version) do
    given = parsed.options[:allowed_domain] || []
    none? = parsed.flags[:no_allowed_domains] == true

    cond do
      none? and given != [] ->
        {:error, :invalid,
         "--no-allowed-domains removes all allowed domains, so it takes no --allowed-domain. " <>
           "Give one of them."}

      since?(version, @allowed_domains_since) ->
        {:ok, chosen_domains(given, none?, running)}

      given != [] or none? ->
        {:error, :invalid,
         "EHOS #{version} has no allowed domains: domains of your company start in " <>
           "#{@allowed_domains_since}. Leave out --allowed-domain and --no-allowed-domains, or " <>
           "install #{@allowed_domains_since} or later."}

      true ->
        {:ok, nil}
    end
  end

  # eh-os D-170: the first EHOS whose chart takes `dataResources.external`.
  @external_since "0.30.0"

  @doc """
  The databases outside the installation (eh-os D-170) to install `version` with, as the running
  EHOS lists them in `installed` (`t:EhosPlatform.Install.installed/0`), and whether its chart
  takes them, as `EhosPlatform.Install.server/1`'s `:external_databases` and
  `:external_under_development` take them: Helm does not reuse a release's values, so a list not
  given again would be dropped (T-29). An EHOS before #{@external_since} has no such list: a move
  to one is refused while the running EHOS lists a database, and nothing is sent otherwise.
  """
  @spec external_databases(Platform.installed(), String.t()) ::
          {:ok, keyword()} | {:error, :invalid, String.t()}
  def external_databases(installed, version) do
    listed = installed.external_databases || []

    cond do
      external_databases?(version) ->
        {:ok,
         [
           external_databases: installed.external_databases,
           external_under_development: installed.external_under_development
         ]}

      listed != [] ->
        {:error, :invalid,
         "EHOS #{version} cannot use a database outside the installation, and the EHOS that " <>
           "runs uses #{and_names(listed)}. Databases outside the installation start in " <>
           "#{@external_since}. Install #{@external_since} or later. ehosctl changed nothing."}

      true ->
        {:ok, [external_databases: nil, external_under_development: nil]}
    end
  end

  @doc """
  Whether EHOS `version` can use a database outside the installation (eh-os D-170): from
  #{@external_since} on.
  """
  @spec external_databases?(String.t()) :: boolean()
  def external_databases?(version), do: since?(version, @external_since)

  @doc "The first EHOS that can use a database outside the installation (eh-os D-170)."
  @spec external_since() :: String.t()
  def external_since, do: @external_since

  # eh-os D-240: the first EHOS whose chart takes an outside database's `channelBinding`.
  @channel_binding_since "0.43.0"

  @doc """
  Whether EHOS `version` binds the sign-in to a database outside the installation to TLS, at the
  value its entry's `channelBinding` sets (eh-os D-240): from #{@channel_binding_since} on.
  """
  @spec channel_binding?(String.t()) :: boolean()
  def channel_binding?(version), do: since?(version, @channel_binding_since)

  @doc "The first EHOS that takes an outside database's `channelBinding` (eh-os D-240)."
  @spec channel_binding_since() :: String.t()
  def channel_binding_since, do: @channel_binding_since

  @doc """
  The settings to install `version` on `name` with: those `parsed` gives over those the running
  EHOS keeps, as `installed` (`t:EhosPlatform.Install.installed/0`) reads them back, each as
  `sign_in/3`, `four_eyes/3`, `ei/4`, `mail/2`, `allowed_domains/3`, `allowed_image_prefixes/2`,
  `external_databases/2` and `ingress_uncapped/1` decide it. Helm does not reuse a release's values, so a setting not given again would be lost.
  With them, `:github_app_owner`, the owner of the app that `github_app_owner/3` gives,
  `:owner_not_given`, the organization `--github-app-owner` names when the EHOS is too early to
  take it and the allowed image prefixes do not hold its prefix either, and `:moved_image_prefix`, the prefix of the owner the chart no longer allows, which
  `:allowed_image_prefixes` gains so that running applications keep their images.
  With them, `:second_factor_key_secret`, the Secret the installation names for the key of second
  factors (eh-os D-257), and `:own_secrets`, its other own Secrets, those of the role `ei` among
  them, and the ids of OpenBao's keys
  (ehos-tools#1804), which no option changes. One that cannot be read is refused, and so is a failed
  change of OpenBao's since, and an uninstalled release whose last revision had others
  (ehos-tools#1811): EHOS or OpenBao would otherwise use another key. An installation with a
  governance database of its own is refused too (ehos-tools#1812): EHOS would otherwise start on
  the one the chart makes.
  With them, `:expected_mark`, the release's mark `installed` has, which `install/4` gives the
  platform: it installs nothing over a release another command changed since.
  `install`, `upgrade` and `resources add-database` install with them; a command with none of
  their options keeps each.
  """
  @spec kept(Optimus.ParseResult.t(), Platform.installed(), String.t(), String.t()) ::
          {:ok, keyword()} | {:error, :invalid, Failure.message()}
  def kept(parsed, installed, name, version) do
    with :ok <- seal_settled(installed),
         :ok <- removed_settled(installed),
         :ok <- chart_database(installed),
         :ok <- own_secrets_read(installed),
         {:ok, sign_in} <- sign_in(parsed, installed.sign_in, version),
         {:ok, four_eyes} <- four_eyes(parsed, installed.four_eyes, version),
         # Kept, as Helm would otherwise stop the role.
         {:ok, ei} <- ei(parsed, installed, name, version),
         {:ok, mail} <- mail(parsed, installed.mail),
         # eh-os D-155: kept, as Helm would otherwise empty the list, unless the options give
         # another (ehos-tools#902).
         {:ok, allowed_domains} <- allowed_domains(parsed, installed.allowed_domains, version),
         # eh-os D-55: kept, as Helm would otherwise leave EHOS's own prefix alone (ehos-tools#1646).
         {:ok, image_prefixes} <-
           allowed_image_prefixes(parsed, installed.allowed_image_prefixes),
         :ok <- removable(parsed, installed.allowed_image_prefixes),
         # eh-os D-170, T-29: kept, as Helm would otherwise drop the list.
         {:ok, external} <- external_databases(installed, version),
         # eh-os D-222: kept, as Helm would otherwise drop the app's client id.
         {:ok, github_app} <- github_app(parsed, installed.github_app, version),
         # eh-os D-229: nil, which the installer reads as the list Traefik's release has.
         {:ok, ingress_uncapped} <- ingress_uncapped(parsed) do
      owner = github_app_owner(parsed, installed, version)

      moved =
        moved_image_prefix(
          installed.github_app_owner,
          owner,
          image_prefixes,
          parsed.options[:remove_allowed_image_prefix] || []
        )

      prefixes = with_moved(image_prefixes, moved)

      {:ok,
       [
         sign_in: sign_in,
         four_eyes: four_eyes,
         ei: ei,
         # Said when the install fails: the role can run then.
         ei_stops: ei_stops?(ei, installed),
         mail: mail,
         allowed_domains: allowed_domains,
         allowed_image_prefixes: prefixes,
         github_app: github_app,
         # eh-os D-237: an owner of its own, for the app `registered_github_app/4` registers too.
         github_app_owner: owner,
         owner_not_given: owner_not_given(parsed, owner, prefixes),
         # eh-os D-257: kept, as the chart would otherwise make another key, and EHOS would refuse
         # every code from an app. An EHOS before it ignores the name.
         second_factor_key_secret: installed.second_factor_key_secret,
         # ehos-tools#1804: kept, as the chart would otherwise make another key, or give OpenBao
         # the id of another. With another pseudonym key, EHOS would refuse every read once the
         # role `ei` runs again. An EHOS that does not know one ignores it.
         own_secrets: installed.own_secrets,
         moved_image_prefix: moved,
         ingress_uncapped: ingress_uncapped,
         # Helm has no compare-and-set: the platform refuses to write over a release another
         # command changed since `installed` was read.
         expected_mark: installed.mark
       ] ++ external}
    end
  end

  # OpenBao may have sealed its data under the key a failed change named: the deployed revision's
  # id then names another, and OpenBao cannot open the data.
  defp seal_settled(%{failed_seal: nil}), do: :ok

  defp seal_settled(%{failed_seal: revision}),
    do:
      {:error, :invalid,
       Failure.new(
         "A change to the key of OpenBao, revision #{revision} of Helm, did not succeed. " <>
           "ehosctl changed nothing.",
         reason:
           "OpenBao can use the key of that change already. ehosctl keeps the settings of the " <>
             "last revision that Helm deployed, and OpenBao could then not open its data.",
         advice:
           "Finish the change with Helm, and keep both keys and both ids until it ends. Go back " <>
             "with helm rollback only if OpenBao did not start with the new key: its data names " <>
             "the id of the key. Do not put one key under the id of another. If that change " <>
             "set no new key, and only left out your Secret or an id by mistake, set the " <>
             "values of the last deployed revision again with Helm. Then run this command again."
       )}

  # The chart keeps OpenBao's volume and the Secret of its key after an uninstall, and refuses the
  # volume without that Secret: new keys need the data gone, not the history alone.
  defp removed_settled(%{removed: %{revision: revision, names: names}}),
    do:
      {:error, :invalid,
       Failure.new(
         "The Helm release ehos was uninstalled, and its last revision, #{revision}, used other " <>
           "Secrets or ids of keys than ehosctl would give EHOS now#{listed(names)}. ehosctl " <>
           "changed nothing.",
         reason:
           "The data of EHOS and OpenBao can still be on the server, and with other keys they " <>
             "could not read it.",
         advice:
           "To keep the data, roll back the Helm release ehos to revision #{revision}, which " <>
             "installs it again with its keys. If you do not need the data, first write down " <>
             "those Secrets and ids, because only the history of the release names them. Then " <>
             "delete the volume of OpenBao and the database of EHOS, if they are there. This " <>
             "deletes every secret value and every account, and nobody can undo it. Then " <>
             "uninstall the Helm release ehos again, without --keep-history, which removes the " <>
             "history. After one of the two, run this command again."
       )}

  defp removed_settled(_installed), do: :ok

  defp listed([]), do: ""
  defp listed(names), do: ": " <> Enum.join(names, ", ")

  # ehos-tools#1795: until ehosctl can keep a database outside the cluster.
  defp chart_database(%{own_database: []}), do: :ok

  defp chart_database(%{own_database: values}),
    do:
      {:error, :invalid,
       Failure.new(
         "The Helm release ehos sets up EHOS's database with values that ehosctl cannot keep: " <>
           "#{and_joined(values)}. ehosctl changed nothing.",
         reason:
           "Without them, EHOS would use the database and the password that its chart makes. " <>
             "That database can be new and empty.",
         advice:
           "If EHOS uses a database or a password of your own, make this change with Helm, and " <>
             "give the chart every value that the release has now. Helm can put a value that " <>
             "you leave out back to its default, such as the name of the Secret of a key. For " <>
             "another version of EHOS, give image.digest of that version, and leave out " <>
             "installed, which names the old version. If EHOS already uses the database and the password that its chart makes, remove " <>
             "these values alone with Helm, and keep every other value. Then run this command " <>
             "again. Helm moves no data from one database to another."
       )}

  defp own_secrets_read(installed) do
    second_factor =
      if installed.second_factor_key_secret == :unreadable,
        do: ["governance.secondFactorKey.existingSecret"],
        else: []

    case second_factor ++ for({value, :unreadable} <- installed.own_secrets, do: value) do
      [] ->
        :ok

      unreadable ->
        {:error, :invalid,
         "ehosctl cannot read #{and_joined(unreadable)} of the Helm release ehos exactly, and " <>
           "without the exact text EHOS would run with another key. Set the text again with " <>
           "Helm and --set-string. ehosctl changed nothing."}
    end
  end

  @doc """
  The organization to give EHOS `version` as the owner of its GitHub App (eh-os D-237), whose
  images every environment then runs: the one `--github-app-owner` in `parsed` names, with
  `--github-app`, else the one `installed` was given with its app, kept. `nil` before EHOS
  #{@github_app_owner_since}, whose chart ignores it, and for an app under a person's account,
  which GitHub may have given whoever registered an app of the same name first.
  """
  @spec github_app_owner(Optimus.ParseResult.t(), Platform.installed(), String.t()) ::
          String.t() | nil
  def github_app_owner(parsed, installed, version) do
    if since?(version, @github_app_owner_since),
      do: owner_of(parsed.flags[:github_app] == true, parsed, installed)
  end

  defp owner_of(true, parsed, _installed), do: parsed.options[:github_app_owner]
  # An owner with no app, as one set by hand with Helm can be, is not kept: its prefix moves.
  defp owner_of(false, _parsed, %{github_app: app} = installed) when is_binary(app),
    do: installed.github_app_owner

  defp owner_of(false, _parsed, _installed), do: nil

  # eh-os D-237: the old owner's images can run in an environment now, and a pod that restarts
  # needs its prefix still. EHOS's own is always allowed, one in the list is there already, and
  # one the person removes in the same command is not put back.
  defp moved_image_prefix(old, owner, prefixes, removed) do
    if is_binary(old) and not same_owner?(old, owner) and
         ImagePrefixes.owner(old) not in ([ImagePrefixes.ehos() | prefixes || []] ++ removed),
       do: ImagePrefixes.owner(old)
  end

  # The organization asked for whose images the EHOS will not allow: its chart is too early to
  # take the owner, and no prefix allows them otherwise.
  defp owner_not_given(
         %{flags: %{github_app: true}, options: %{github_app_owner: asked}},
         nil,
         prefixes
       )
       when is_binary(asked) do
    if ImagePrefixes.owner(asked) not in [ImagePrefixes.ehos() | prefixes || []], do: asked
  end

  defp owner_not_given(_parsed, _owner, _prefixes), do: nil

  defp same_owner?(old, new), do: is_binary(new) and String.downcase(old) == String.downcase(new)

  defp with_moved(prefixes, nil), do: prefixes
  defp with_moved(prefixes, moved), do: Enum.uniq((prefixes || []) ++ [moved])

  @doc """
  The option that names the organization to own the GitHub App `--github-app` registers,
  `install`'s and `upgrade`'s (eh-os D-222).
  """
  @spec github_app_options() :: keyword()
  def github_app_options do
    [
      github_app_owner: [
        long: "--github-app-owner",
        value_name: "ORG",
        help:
          "The GitHub organization that owns the GitHub App that --github-app registers. By " <>
            "default the GitHub account that you are signed in to GitHub with."
      ]
    ]
  end

  @doc "The flag that registers the installation's GitHub App, `install`'s and `upgrade`'s."
  @spec github_app_flags() :: keyword()
  def github_app_flags do
    [
      github_app: [
        long: "--github-app",
        help:
          "Register a GitHub App on GitHub for this installation, in the browser. Each person " <>
            "then links a GitHub account by signing in with GitHub. Needs EHOS " <>
            "#{@github_app_since} or later."
      ]
    ]
  end

  @doc """
  The GitHub App to install `version` with, as `EhosPlatform.Install.server/1`'s `:github_app`
  (eh-os D-222): `running`, the client id of the running EHOS's app
  (`t:EhosPlatform.Install.installed/0`), kept, with the client secret the cluster holds, or `nil`
  for none. `--github-app` is refused for an EHOS before #{@github_app_since}, and gives `nil`
  here: `registered_github_app/4` registers the new app once ehosctl's own checks have passed.
  The platform's checks come after it, so an install the platform refuses leaves the app on
  GitHub, and `install_with_app/5` says so. A move to an
  EHOS before #{@github_app_since} is refused while the installation has an app, since no one
  could link a GitHub account there.
  """
  @spec github_app(Optimus.ParseResult.t(), String.t() | :unreadable | nil, String.t()) ::
          {:ok, %{String.t() => String.t()} | nil} | {:error, :invalid, String.t()}
  def github_app(parsed, running, version),
    do:
      github_app_of(
        running,
        parsed.flags[:github_app] == true,
        parsed.options[:github_app_owner],
        version
      )

  defp github_app_of(_running, false, owner, _version) when owner != nil,
    do:
      {:error, :invalid,
       "--github-app-owner names the owner of the GitHub App that --github-app registers. Give " <>
         "--github-app with it, or leave it out. ehosctl changed nothing."}

  defp github_app_of(running, true, owner, version) do
    cond do
      owner != nil and not Ehosctl.GitHubApp.owner?(owner) ->
        {:error, :invalid,
         "--github-app-owner must be the name of a GitHub organization, and " <>
           "#{Refusal.shown(inspect(owner))} is not one. ehosctl changed nothing."}

      not since?(version, @github_app_since) ->
        {:error, :invalid,
         "EHOS #{version} has no GitHub App: --github-app needs EHOS #{@github_app_since} or " <>
           "later. Install #{@github_app_since} or later. ehosctl changed nothing."}

      # The app that runs stays until the new one is registered, so a refusal changes nothing.
      true ->
        {:ok, if(is_binary(running), do: %{"client_id" => running})}
    end
  end

  defp github_app_of(nil, false, nil, _version), do: {:ok, nil}

  defp github_app_of(:unreadable, false, nil, _version),
    do:
      {:error, :invalid,
       "EHOS on this server runs with a GitHub App setting that ehosctl did not write. " <>
         "Register a new app with ehosctl install --github-app or ehosctl upgrade " <>
         "--github-app. ehosctl changed nothing."}

  defp github_app_of(running, false, nil, version) do
    if since?(version, @github_app_since),
      do: {:ok, %{"client_id" => running}},
      else:
        {:error, :invalid,
         "EHOS on this server has a GitHub App, and EHOS #{version} cannot use it: no one " <>
           "could link a GitHub account. Install #{@github_app_since} or later. ehosctl " <>
           "changed nothing."}
  end

  @doc """
  The GitHub App `kept` (`github_app/3`) with the client secret `GITHUB_APP_CLIENT_SECRET` gives in
  `env`, which replaces the one the cluster holds, as after the secret is rotated on GitHub. The
  variable is refused with `--github-app`, whose new app has its own secret, and when there is no
  app to give it to.
  """
  @spec github_app_secret(%{String.t() => String.t()} | nil, Optimus.ParseResult.t(), map()) ::
          {:ok, %{String.t() => String.t()} | nil} | {:error, :invalid, String.t()}
  def github_app_secret(kept, parsed, env),
    do: secret_for(kept, parsed.flags[:github_app] == true, env["GITHUB_APP_CLIENT_SECRET"])

  defp secret_for(kept, _new?, secret) when secret in [nil, ""], do: {:ok, kept}

  defp secret_for(_kept, true, _secret),
    do:
      {:error, :invalid,
       "GITHUB_APP_CLIENT_SECRET is set, but --github-app registers a new GitHub App with a " <>
         "secret of its own. Unset GITHUB_APP_CLIENT_SECRET. ehosctl changed nothing."}

  defp secret_for(nil, false, _secret),
    do:
      {:error, :invalid,
       "GITHUB_APP_CLIENT_SECRET is set, but EHOS has no GitHub App to use it with. Give " <>
         "--github-app to register one, or unset GITHUB_APP_CLIENT_SECRET. ehosctl changed " <>
         "nothing."}

  defp secret_for(kept, false, secret), do: {:ok, Map.put(kept, "client_secret", secret)}

  @doc """
  The GitHub App `--github-app` registers on GitHub for the installation `name`, whose console is
  at `host` (`nil`: the one the tunnel's address gives), or `nil` without the flag. Whether it
  replaces the app the installation has is asked before, by `replacing_confirmed/3`. `opts` as
  `call/3`'s.
  """
  @spec registered_github_app(
          Optimus.ParseResult.t(),
          String.t(),
          String.t() | nil,
          keyword()
        ) ::
          {:ok, Ehosctl.GitHubApp.registered() | nil}
          | {:error, Ehosctl.Output.kind(), Failure.message()}
  def registered_github_app(%{flags: %{github_app: true}} = parsed, name, host, opts) do
    owner = parsed.options[:github_app_owner]

    with {:ok, host} <- console_host(host, name, opts),
         {:ok, app} <-
           Ehosctl.GitHubApp.current().register(%{installation: name, host: host, owner: owner}) do
      owner_confirmed(app, owner, parsed)
    end
  end

  def registered_github_app(_parsed, _name, _host, _opts), do: {:ok, nil}

  @doc """
  `:ok` unless `--github-app` would replace the app the installation has and the person does not
  confirm it, `:not_confirmed` then. Asked before the installation's Lease is taken (T-58), so a
  person who leaves the question open holds nothing.
  """
  @spec replacing_confirmed(Optimus.ParseResult.t(), Platform.installed(), String.t()) ::
          :ok | :not_confirmed
  def replacing_confirmed(%{flags: %{github_app: true}} = parsed, installed, name),
    do: replace_confirmed(installed.github_app, name, parsed)

  def replacing_confirmed(_parsed, _installed, _name), do: :ok

  @doc """
  `:ok` when the Helm release on `name` still has the mark `installed` read
  (`t:EhosPlatform.Install.mark/0`), from its history alone: a change another command made since
  would be lost under this install, as the settings it keeps were read before. It refuses before
  a command waits or changes anything; the platform checks again just before Helm writes
  (`kept/4`'s `:expected_mark`).
  """
  @spec unmoved(Platform.installed(), String.t(), keyword()) ::
          :ok | {:error, Ehosctl.Output.kind(), Failure.message()}
  def unmoved(installed, name, opts) do
    with {:ok, mark} <- mark(name, opts) do
      if mark == installed.mark,
        do: :ok,
        else: {:error, :failed, moved(name) <> " Run this command again."}
    end
  end

  defp mark(name, opts) do
    install = Keyword.get(opts, :install, Platform)
    platform(install.mark(platform_options(name, opts)))
  end

  @doc """
  `unmoved/3` after `registered_github_app/4` registered `registered`, which waits on GitHub's
  page: the release is read again, and a refusal, or a read that fails, names the app GitHub
  made, which nothing uses. `:ok` with no app registered.
  """
  @spec unmoved_after_app(
          Platform.installed(),
          String.t(),
          keyword(),
          Ehosctl.GitHubApp.registered() | nil
        ) :: :ok | {:error, Ehosctl.Output.kind(), Failure.message()}
  def unmoved_after_app(_installed, _name, _opts, nil), do: :ok

  def unmoved_after_app(installed, name, opts, app) do
    with {:ok, mark} <- mark(name, opts),
         true <- mark == installed.mark do
      :ok
    else
      false ->
        {:error, :failed, moved(name) <> delete_app(app) <> " Then run this command again."}

      {:error, kind, message} ->
        {:error, kind, Failure.added(message, delete_app(app))}
    end
  end

  defp delete_app(app),
    do:
      " Delete the GitHub App #{Refusal.shown(app["name"])} on GitHub: " <>
        "#{Refusal.shown(app["html_url"])}."

  defp moved(name),
    do:
      "The Helm release of EHOS on #{name} changed while ehosctl waited: another command " <>
        "installed or upgraded it. ehosctl wrote nothing."

  # Without --github-app-owner, the account GitHub made the app under is the person's to check:
  # another user of this computer can read the page's address and register an app of the same
  # name under their own account first.
  defp owner_confirmed(app, nil, parsed) do
    name = Refusal.shown(app["name"])
    login = Refusal.shown(app["owner"])

    case confirmed(
           "GitHub made the GitHub App #{name} under the GitHub account #{login}. Install EHOS " <>
             "with it?",
           parsed
         ) do
      :ok ->
        {:ok, app}

      :not_confirmed ->
        {:error, :refused,
         "You did not install EHOS with the GitHub App #{name} of #{login}. Delete it on " <>
           "GitHub: #{Refusal.shown(app["html_url"])}. ehosctl changed nothing."}
    end
  end

  defp owner_confirmed(app, _owner, _parsed), do: {:ok, app}

  defp replace_confirmed(running, name, parsed) when is_binary(running),
    do:
      confirmed(
        "EHOS on #{name} has a GitHub App already. The new app replaces it, and the GitHub " <>
          "accounts that people linked stay linked. The old app stays on GitHub until you " <>
          "delete it. Register a new GitHub App?",
        parsed
      )

  defp replace_confirmed(_running, _name, _parsed), do: :ok

  defp console_host(host, _name, _opts) when is_binary(host), do: {:ok, host}

  defp console_host(nil, name, opts) do
    case Platform.tunnel_address(name: name, home: Ehosctl.Server.home(opts)) do
      nil ->
        {:error, :invalid,
         "ehosctl cannot tell the host of the console of #{name}, which the GitHub App calls " <>
           "back. Give --host. ehosctl changed nothing."}

      address ->
        {:ok, Platform.sslip_host(address)}
    end
  end

  @doc """
  Installs with the GitHub App `registered` (`registered_github_app/4`), when there is one, in
  place of the one `opts` kept, and names it in the result: GitHub made it, so a failed install
  says to delete it there. `install/4` otherwise.
  """
  @spec install_with_app(
          String.t(),
          %{String.t() => String.t()},
          String.t() | nil,
          keyword(),
          Ehosctl.GitHubApp.registered() | nil
        ) :: Ehosctl.Command.result()
  def install_with_app(name, wanted, host, opts, nil), do: install(name, wanted, host, opts)

  def install_with_app(name, wanted, host, opts, registered) do
    app = Map.take(registered, ["client_id", "client_secret"])

    case install(name, wanted, host, Keyword.put(opts, :github_app, app)) do
      {:ok, done} ->
        {:ok,
         %{
           done
           | text:
               Output.lines(
                 [
                   done.text,
                   "",
                   "People link their GitHub accounts through the GitHub App " <>
                     "#{Refusal.shown(registered["name"])}: #{Refusal.shown(registered["html_url"])}"
                 ] ++
                   owner_runs(Keyword.get(opts, :github_app_owner)) ++
                   owner_not_given(Keyword.get(opts, :owner_not_given), wanted["version"])
               )
         }}

      {:error, kind, message} ->
        {:error, kind, Failure.added(message, app_left(name, registered, opts))}
    end
  end

  defp owner_runs(nil), do: []

  defp owner_runs(owner),
    do: [
      "EHOS allows the images under #{ImagePrefixes.owner(owner)} in every environment, " <>
        "because the organization #{Refusal.shown(owner)} owns the GitHub App."
    ]

  defp owner_not_given(nil, _version), do: []

  defp owner_not_given(owner, version),
    do: [
      "EHOS #{version} does not allow the images under #{ImagePrefixes.owner(owner)}. " <>
        "EHOS #{@github_app_owner_since} or later allows the images of the organization that " <>
        "owns the GitHub App." <>
        Output.mentioned(
          [
            " To allow them now, give ",
            {:command,
             "--allowed-image-prefix #{EhosPlatform.Shell.word(ImagePrefixes.owner(owner))}"},
            "."
          ],
          ""
        )
    ]

  @doc """
  What `upgrade` says before its question of the organization `kept/4` gave as `owner` not given
  (eh-os D-237): the images under its prefix that `version` will not allow.
  """
  @spec owner_not_given_row(String.t() | nil, String.t()) :: [{String.t(), String.t()}]
  def owner_not_given_row(nil, _version), do: []

  def owner_not_given_row(owner, version),
    do: [
      {"Images",
       "EHOS #{version} does not allow the images under #{ImagePrefixes.owner(owner)} of the " <>
         "organization that owns the GitHub App"}
    ]

  # What became of the app GitHub made, read again from the cluster: an install can fail after
  # Helm gave EHOS the app's client id, and the app is then the one EHOS runs with.
  defp app_left(name, registered, opts) do
    app = Refusal.shown(registered["name"])
    url = Refusal.shown(registered["html_url"])

    id = registered["client_id"]

    case installed(name, opts) do
      {:ok, %{github_app: ^id}} ->
        " EHOS runs with the new GitHub App #{app}: keep it (#{url})."

      # Helm may have applied the new client id in a revision that failed or did not end, while
      # the revision that runs still names the old one. A pending revision's `:applied` reads the
      # image of EHOS, not the client id, so it does not tell either.
      {:ok, %{last: %{status: status}}}
      when status not in ["uninstalled", "superseded", "deployed"] ->
        uncertain_app(app, url, id)

      {:ok, _installed} ->
        delete_app(app, url)

      {:error, _kind, _message} ->
        uncertain_app(app, url, id)
    end
  end

  defp delete_app(app, url),
    do:
      " GitHub made the GitHub App #{app}, and EHOS does not use it. The cluster may hold its " <>
        "client secret now, which the next install then refuses to keep for the app EHOS " <>
        "runs with: run the command again, or give GITHUB_APP_CLIENT_SECRET of that app. If you " <>
        "do not run it again with --github-app, delete the new app on GitHub: #{url}"

  defp uncertain_app(app, url, id),
    do:
      " GitHub made the GitHub App #{app} (#{url}), and ehosctl could not tell whether EHOS " <>
        "runs with it. Keep it: once the Helm release ehos has a deployed revision again, EHOS " <>
        "uses it if governance.github.app.clientId there is #{Refusal.shown(id)}."

  @doc """
  `:ok` when `question` is `nil`, or answered yes at the terminal, or `parsed` gives `--yes`;
  else `:not_confirmed`.
  """
  @spec confirmed(String.t() | nil, Optimus.ParseResult.t()) :: :ok | :not_confirmed
  def confirmed(nil, _parsed), do: :ok

  def confirmed(question, parsed) do
    if parsed.flags[:yes] == true or Ehosctl.Terminal.confirm(question),
      do: :ok,
      else: :not_confirmed
  end

  defp and_names(listed), do: listed |> Enum.map(&Refusal.shown(&1["name"])) |> and_joined()

  defp and_joined([only]), do: only
  defp and_joined(names), do: Enum.join(Enum.drop(names, -1), ", ") <> " and " <> List.last(names)

  @doc """
  Says on stderr, before a move to `version`, that it signs in to the databases outside the
  installation that the running EHOS lists without channel binding (eh-os D-240): when `version`
  takes such databases but is before #{@channel_binding_since}, and the EHOS that runs is not
  known to be before it too. It names each entry that lowers `channelBinding`, which the move
  keeps, as Helm keeps the values it is given. It refuses nothing: a rollback may be needed.
  Always `:ok`.
  """
  @spec warn_unbound(Platform.installed(), String.t()) :: :ok
  def warn_unbound(installed, version) do
    listed = installed.external_databases || []

    if listed != [] and external_databases?(version) and not channel_binding?(version) and
         not unbound_already?(installed.running),
       do:
         Ehosctl.Output.warn(
           "EHOS #{version} binds no sign-in to a database outside the installation to TLS.",
           Enum.join(
             [
               "Its Jobs, and the applications bound to #{and_names(listed)}, sign in to " <>
                 "them without channel binding. A person on the path with a certificate from " <>
                 "the CA of an entry can take the passwords of the managing role and of the " <>
                 "applications' roles."
             ] ++
               kept_bindings(listed) ++
               ["Upgrade to #{@channel_binding_since} or later as soon as you can."],
             "\n"
           )
         )

    :ok
  end

  defp unbound_already?(%{"version" => running}) when is_binary(running),
    do: external_databases?(running) and not channel_binding?(running)

  defp unbound_already?(_unknown), do: false

  defp kept_bindings(listed) do
    case Enum.filter(listed, &(&1["channelBinding"] not in [nil, "require"])) do
      [] ->
        []

      lowered ->
        values =
          Enum.map(
            lowered,
            &"#{Refusal.shown(&1["name"])} (#{Refusal.shown(&1["channelBinding"])})"
          )

        [
          "The move keeps the channelBinding of #{and_joined(values)}, and EHOS " <>
            "#{@channel_binding_since} or later applies it again."
        ]
    end
  end

  @doc """
  Says on stderr each entry of `dataResources.external` that the running EHOS lists and that the
  install leaves out, and the names of Secrets that a failed change set
  (`t:EhosPlatform.Install.installed/0`'s `:warnings`). Always `:ok`.
  """
  @spec warn_left_out(Platform.installed()) :: :ok
  def warn_left_out(installed) do
    Enum.each(Map.get(installed, :warnings, []), fn {head, explanation} ->
      Ehosctl.Output.warn(head, explanation)
    end)
  end

  defp chosen_domains([], true, _running), do: []
  defp chosen_domains([], false, running), do: running
  defp chosen_domains(given, false, _running), do: Enum.uniq(given)

  @doc """
  The option and flag that switch a server running k3s's Traefik to EHOS's (eh-os D-117,
  eh-os#823), `install`'s and `upgrade`'s: the switch reaches the server over SSH, with the key it
  was made with, and takes the console down for a few minutes, so it is done only when asked.
  """
  @spec switch_options() :: keyword()
  def switch_options do
    [
      ssh_key: [
        long: "--ssh-key",
        value_name: "PATH",
        help:
          "The private key that made the server, for --switch-traefik. By default the key that " <>
            "`ehosctl server up` recorded, else ~/.ssh/ehos_oci."
      ]
    ]
  end

  @doc "See `switch_options/0`."
  @spec switch_flags() :: keyword()
  def switch_flags do
    [
      switch_traefik: [
        long: "--switch-traefik",
        help:
          "Replace the Traefik of k3s with the Traefik of EHOS, on a server made before EHOS " <>
            "0.15.0. k3s restarts, and the console and its applications stop for a few minutes. " <>
            "Without this flag, ehosctl refuses such a server. Needs EHOS_STATE_PASSPHRASE."
      ]
    ]
  end

  @doc """
  `install`'s own flags for certificates from Let's Encrypt (eh-os D-158): `--public-certificates`,
  which an installation that has them keeps on every later install and upgrade, and
  `--skip-port-53-check` (ehos-tools#891).
  """
  @spec public_certificates_flags() :: keyword()
  def public_certificates_flags do
    [
      public_certificates: [
        long: "--public-certificates",
        help:
          "Get the certificates of the console and the applications from Let's Encrypt. Needs " <>
            "--host with a host of your company's own, and a server made with `ehosctl server " <>
            "up --public-certificates`. The first run prints the DNS records to make; run it " <>
            "again once they are made. If EHOS runs under the installation's own CA, the " <>
            "second run moves it to the host, and each person must sign in again."
      ],
      skip_port_53_check: [
        long: "--skip-port-53-check",
        help:
          "With --public-certificates, go on with a warning when acme-dns on the server does " <>
            "not answer on port 53 from this machine. For a network that answers DNS itself, " <>
            "for any address. Use it only when you know that port 53 of the server is open."
      ]
    ]
  end

  @doc "What `switch_options/0` and `switch_flags/0` gave, as `install/4` takes them."
  @spec switch(Optimus.ParseResult.t()) :: keyword()
  def switch(parsed),
    do: [switch_traefik: parsed.flags[:switch_traefik] == true, ssh_key: parsed.options[:ssh_key]]

  @doc """
  The options that name the SMTP server EHOS sends mail through (eh-os D-36), `install`'s and
  `upgrade`'s.
  """
  @spec mail_options() :: keyword()
  def mail_options do
    [
      smtp_host: [
        long: "--smtp-host",
        value_name: "HOST",
        help:
          "The SMTP server that EHOS sends mail through, such as invitations. By default the " <>
            "server that EHOS uses now, else none. TLS is always on and verified."
      ],
      smtp_port: [
        long: "--smtp-port",
        value_name: "PORT",
        help:
          "The port of the SMTP server: 587 for STARTTLS (the default), or 465 for TLS from the " <>
            "first byte."
      ],
      smtp_username: [
        long: "--smtp-username",
        value_name: "USER",
        help:
          "The user that EHOS signs in to the SMTP server as, with SMTP_PASSWORD. By default the " <>
            "user that EHOS uses now. Give \"\" for none."
      ],
      mail_from: [
        long: "--mail-from",
        value_name: "ADDRESS",
        help: "The address that EHOS sends mail from. EHOS needs it with an SMTP server."
      ]
    ]
  end

  @doc "The flags that say whether a promotion needs a second person (eh-os D-105)."
  @spec four_eyes_flags() :: keyword()
  def four_eyes_flags do
    [
      four_eyes: [
        long: "--four-eyes",
        help:
          "Turn on four eyes: a second person approves each promotion to production, not the " <>
            "person who deployed the candidate or asked. A new EHOS 0.14.0 or later starts " <>
            "without four eyes."
      ],
      no_four_eyes: [
        long: "--no-four-eyes",
        help:
          "Let the person who deployed or asked approve their own promotion. EHOS records it as " <>
            "a self-approval. For an installation of one person. Later upgrades keep it."
      ]
    ]
  end

  # eh-os D-105: the first EHOS whose chart takes `governance.promotion.fourEyes`.
  @four_eyes_since "0.9.0"
  # eh-os D-128: the first whose chart keeps what the installation runs when no value is given.
  @four_eyes_kept_since "0.14.0"

  @doc """
  Whether the chart of EHOS `version` keeps the four eyes an installation runs when it is given no
  value (eh-os D-128), rather than turning them on.
  """
  @spec four_eyes_kept?(String.t()) :: boolean()
  def four_eyes_kept?(version), do: since?(version, @four_eyes_kept_since)

  @doc """
  Whether a promotion to production needs a second person on `version` (eh-os D-105): what
  `--four-eyes` or `--no-four-eyes` in `parsed` says, else what the running EHOS was installed
  with, `running`; `nil` when neither says, which leaves it to the chart: on before EHOS 0.14.0,
  eh-os D-128 from it. An EHOS before #{@four_eyes_since} has no such setting: a flag given is
  refused, and a kept value is not sent.
  """
  @spec four_eyes(Optimus.ParseResult.t(), boolean() | nil, String.t()) ::
          {:ok, boolean() | nil} | {:error, :invalid, Ehosctl.Failure.message()}
  def four_eyes(parsed, running, version) do
    given = given_four_eyes(parsed)

    cond do
      parsed.flags[:four_eyes] && parsed.flags[:no_four_eyes] ->
        {:error, :invalid, "Give --four-eyes or --no-four-eyes, not both."}

      since?(version, @four_eyes_since) ->
        {:ok, if(given == nil, do: running, else: given)}

      given != nil ->
        {:error, :invalid,
         "EHOS #{version} has no setting for four eyes, because promotions start in " <>
           "#{@four_eyes_since}. Leave out #{four_eyes_argument(given)}, or install " <>
           "#{@four_eyes_since} or later."}

      true ->
        {:ok, nil}
    end
  end

  @doc "What `--four-eyes` or `--no-four-eyes` in `parsed` says; `nil` for neither."
  @spec given_four_eyes(Optimus.ParseResult.t()) :: boolean() | nil
  def given_four_eyes(parsed) do
    cond do
      parsed.flags[:no_four_eyes] -> false
      parsed.flags[:four_eyes] -> true
      true -> nil
    end
  end

  @doc "The flag that says `four_eyes`, as a command line names it; none for `nil`."
  @spec four_eyes_argument(boolean() | nil) :: String.t()
  def four_eyes_argument(true), do: "--four-eyes"
  def four_eyes_argument(false), do: "--no-four-eyes"
  def four_eyes_argument(nil), do: ""

  # The first EHOS whose chart takes `ei.enabled` and makes the pseudonym key. Its number is the
  # one expected: no EHOS with the role is released yet, so it is set before ehosctl's release.
  @ei_since "0.52.0"

  @doc "The flags that say whether EHOS runs its role `ei`, `install`'s and `upgrade`'s."
  @spec ei_flags() :: keyword()
  def ei_flags do
    [
      ei: [
        long: "--ei",
        help:
          "Run the role ei. A recipient, a system outside the installation, reads through it " <>
            "what production applications export. Make sure first that your data processing " <>
            "agreement covers it. To add a recipient, the installation needs an Enterprise " <>
            "license. Needs EHOS #{@ei_since} or later."
      ],
      no_ei: [
        long: "--no-ei",
        help:
          "Stop the role ei: no recipient can read. The recipients, their keys and the " <>
            "pseudonym key stay."
      ]
    ]
  end

  @doc """
  Whether EHOS `version` on `name` runs its role `ei`: what `--ei` or `--no-ei` in `parsed` says,
  else what the running EHOS was installed with, as `installed` has it; `nil` when neither says,
  which leaves it to the chart: off. With neither flag, it is refused while nobody can tell if the
  role runs, since production data leaves the installation through it: after a later revision of
  Helm with another setting, or, where the role runs, after one that nobody read. The refusal names
  what settles it. An EHOS before #{@ei_since} has no such role: a flag given is refused, and a kept
  value is not sent.
  """
  @spec ei(Optimus.ParseResult.t(), Platform.installed(), String.t(), String.t()) ::
          {:ok, boolean() | nil} | {:error, :invalid, Ehosctl.Failure.message()}
  def ei(parsed, installed, name, version) do
    given = given_ei(parsed)

    cond do
      parsed.flags[:ei] && parsed.flags[:no_ei] ->
        {:error, :invalid, "Give --ei or --no-ei, not both."}

      since?(version, @ei_since) and given == nil ->
        kept_ei(parsed, installed, name, version)

      since?(version, @ei_since) ->
        {:ok, given}

      given != nil ->
        {:error, :invalid,
         "EHOS #{version} has no role ei, which starts in #{@ei_since}. Leave out " <>
           "#{ei_argument(given)}, or install #{@ei_since} or later."}

      true ->
        {:ok, nil}
    end
  end

  defp kept_ei(parsed, installed, name, version) do
    case role_unknown(installed) do
      nil ->
        {:ok, installed.ei}

      why ->
        {advice, to_do} = settles_role(parsed, installed, name, version)

        {:error, :invalid,
         Failure.new("ehosctl cannot tell if the role ei runs. ehosctl changed nothing.",
           reason: why <> " While the role runs, production data can leave the installation.",
           advice: advice,
           to_do: to_do
         )}
    end
  end

  # Why nobody can tell if the role runs: what each revision of Helm does with it, else `nil`.
  # Where the role does not run, the warning of the unread revisions is enough: no data leaves.
  defp role_unknown(%{failed_ei: nil, ei: true, unchecked: [_ | _]} = installed),
    do:
      "The role runs in #{deployed(installed)} of Helm, the last deployed one. ehosctl could not " <>
        "read each later revision, and one of them can have stopped it."

  defp role_unknown(%{failed_ei: nil}), do: nil

  defp role_unknown(%{failed_ei: revision, running: :none}),
    do:
      "Helm has no deployed revision of EHOS. The role runs in revision #{revision}, and Helm can " <>
        "have applied that one."

  defp role_unknown(%{failed_ei: revision, ei: true} = installed),
    do:
      "The role runs in #{deployed(installed)} of Helm, the last deployed one. Revision " <>
        "#{revision} came later and stops it, and Helm can have applied that one."

  defp role_unknown(%{failed_ei: revision} = installed),
    do:
      "The role does not run in #{deployed(installed)} of Helm, the last deployed one. Revision " <>
        "#{revision} came later and runs it, and Helm can have applied that one."

  # A command without the flags, such as `resources add-database`, and an upgrade to the version
  # that runs, which installs nothing, name the command that takes them. It stops the role: a
  # person can paste it and not read the words above it.
  defp settles_role(parsed, installed, name, version) do
    command = role_command(installed, name, version)

    cond do
      not is_map_key(parsed.flags, :ei) ->
        {"Stop the role before you run this command again. To run the role, give --ei in place " <>
           "of --no-ei:", [kept_credentials(true) <> command]}

      is_map_key(parsed.options, :to) and match?(%{"version" => ^version}, installed.running) ->
        {"An upgrade to the version that runs does not change the role. Stop the role with this " <>
           "command. To run the role, give --ei in place of --no-ei:", [command]}

      true ->
        {"Give --no-ei to stop the role, or --ei to run it.", []}
    end
  end

  # A newer EHOS of a change that failed can have changed the database already, and an older one
  # can fail on that: then the command moves on to the newer one.
  defp role_command(%{failed_version: failed}, name, version) do
    on = "--installation #{EhosPlatform.Shell.word(name)}"

    if is_binary(failed) and Version.compare(failed, version) == :gt,
      do: "ehosctl upgrade #{on} --to #{EhosPlatform.Shell.word(failed)} --no-ei",
      else: "ehosctl install #{on} --version #{EhosPlatform.Shell.word(version)} --no-ei"
  end

  @doc """
  Whether the role `ei` can run now, as `installed` says: the deployed revision runs it, or a later
  one has another setting, which Helm can have applied.
  """
  @spec role_can_run?(Platform.installed()) :: boolean()
  def role_can_run?(installed), do: installed.ei == true or installed.failed_ei != nil

  # Whether an install with `ei` stops a role that can run: also one that a later revision, which
  # nobody read, can have started.
  defp ei_stops?(true, _installed), do: false
  defp ei_stops?(false, %{unchecked: [_ | _]}), do: true
  defp ei_stops?(_off, installed), do: role_can_run?(installed)

  @doc "What `--ei` or `--no-ei` in `parsed` says; `nil` for neither."
  @spec given_ei(Optimus.ParseResult.t()) :: boolean() | nil
  def given_ei(parsed) do
    cond do
      parsed.flags[:no_ei] -> false
      parsed.flags[:ei] -> true
      true -> nil
    end
  end

  @doc "The flag that says `ei`, as a command line names it; none for `nil`."
  @spec ei_argument(boolean() | nil) :: String.t()
  def ei_argument(true), do: "--ei"
  def ei_argument(false), do: "--no-ei"
  def ei_argument(nil), do: ""

  @doc "The flag that stops EHOS sending mail, `install`'s and `upgrade`'s."
  @spec mail_flags() :: keyword()
  def mail_flags do
    [
      no_mail: [
        long: "--no-mail",
        help:
          "Stop the mail of EHOS: EHOS forgets its SMTP server. The password stays in the cluster."
      ]
    ]
  end

  @doc """
  The SMTP server to install with (eh-os D-36), as `EhosPlatform.Install.server/1`'s `:mail`
  takes it: what `parsed` gives over what the running EHOS was installed with, `running`; `nil`
  for none, as `--no-mail` asks. A host needs a sender and the other way round, the port is
  1–65535 (587 unless given), and each value is one the chart and a mail header take; refused
  before anything changes.
  """
  @spec mail(Optimus.ParseResult.t(), Platform.mail() | :unreadable | nil) ::
          {:ok, Platform.mail() | nil} | {:error, :invalid, Ehosctl.Failure.message()}
  def mail(parsed, running) do
    given = given_mail(parsed)
    replaced? = Map.has_key?(given, "host") and Map.has_key?(given, "from")

    cond do
      parsed.flags[:no_mail] && given != %{} ->
        {:error, :invalid,
         "--no-mail stops the mail of EHOS, so it takes no SMTP option. Leave out " <>
           "#{given_options(given)}."}

      parsed.flags[:no_mail] ->
        {:ok, nil}

      running == :unreadable and not replaced? ->
        {:error, :invalid,
         "EHOS sends mail through settings that ehosctl did not write (governance.mail in its " <>
           "Helm release). Give --smtp-host and --mail-from to replace them, or give --no-mail. " <>
           "ehosctl changed nothing."}

      true ->
        running = if is_map(running), do: running, else: %{}
        smtp = Map.get(running, "smtp", %{})

        merged = %{
          "host" => Map.get(given, "host", smtp["host"]),
          "port" => Map.get(given, "port", smtp["port"]),
          "username" => Map.get(given, "username", smtp["username"]),
          "from" => Map.get(given, "from", running["from"])
        }

        mail_of(merged, given)
    end
  end

  defp mail_of(%{"host" => nil, "from" => nil}, given) when given == %{}, do: {:ok, nil}

  defp mail_of(%{"host" => nil}, given),
    do:
      {:error, :invalid,
       "#{given_options(given)} #{if map_size(given) == 1, do: "needs", else: "need"} " <>
         "--smtp-host, the SMTP server that EHOS sends mail through."}

  defp mail_of(%{"from" => nil}, _given),
    do:
      {:error, :invalid, "--smtp-host needs --mail-from, the address that EHOS sends mail from."}

  defp mail_of(%{"host" => host, "port" => port, "username" => username, "from" => from}, given) do
    with :ok <- check(Platform.mail_host?(host), given, "host", host, "a DNS name"),
         {:ok, port} <- port(port),
         :ok <- check(Platform.mail_address?(from), given, "from", from, "an email address"),
         :ok <-
           check(
             username in [nil, ""] or Platform.mail_username?(username),
             given,
             "username",
             username,
             "printable ASCII, without spaces"
           ) do
      smtp = %{"host" => host, "port" => port}
      smtp = if username in [nil, ""], do: smtp, else: Map.put(smtp, "username", username)
      {:ok, %{"from" => from, "smtp" => smtp}}
    end
  end

  defp port(nil), do: {:ok, 587}
  defp port(port) when is_integer(port) and port in 1..65_535, do: {:ok, port}

  defp port(port) when is_binary(port) do
    case Integer.parse(port) do
      {number, ""} when number in 1..65_535 ->
        {:ok, number}

      _other ->
        {:error, :invalid,
         "--smtp-port must be a port from 1 to 65535, and #{inspect(port)} is not. Give a " <>
           "port in that range."}
    end
  end

  # Only a given value can fail: what EHOS runs with was read through the same checks.
  defp check(true, _given, _key, _value, _rule), do: :ok

  defp check(false, _given, key, value, rule),
    do:
      {:error, :invalid,
       "#{option(key)} must be #{rule}, and #{Refusal.shown(inspect(value))} is not. Give " <>
         "#{rule}."}

  @doc """
  `:ok` unless the SMTP server `mail` authenticates as a user the password the cluster holds was
  not given for: another host or user than the running EHOS's `running`, or none running. Then
  `SMTP_PASSWORD` must give it, or EHOS would send the old server's password to the new one. A
  `SMTP_PASSWORD` with no server to give it to is refused too, unless `--no-mail` (`no_mail?`)
  says the mail is stopped, rather than dropped without a word.
  """
  @spec password_given(
          Platform.mail() | nil,
          Platform.mail() | :unreadable | nil,
          map(),
          boolean()
        ) ::
          :ok | {:error, :invalid, Ehosctl.Failure.message()}
  def password_given(mail, running, env, no_mail?) do
    user = mail && get_in(mail, ["smtp", "username"])
    password = env["SMTP_PASSWORD"]

    cond do
      mail == nil and password not in [nil, ""] and not no_mail? ->
        {:error, :invalid,
         "SMTP_PASSWORD is set, but EHOS has no SMTP server to use it with. Give --smtp-host " <>
           "and --mail-from, unset SMTP_PASSWORD, or give --no-mail. ehosctl changed nothing."}

      user in [nil, ""] or password not in [nil, ""] ->
        :ok

      held?(running, mail, user) ->
        :ok

      true ->
        {:error, :invalid,
         "The cluster holds no password for #{user} at #{mail["smtp"]["host"]}: its password, " <>
           "if any, is for #{held_for(running)}. Set SMTP_PASSWORD to the password of " <>
           "#{user}, and run the command again. ehosctl changed nothing."}
    end
  end

  @doc """
  Warns on stderr when EHOS is to send mail through an SMTP server `mail` with
  no user (eh-os D-141): a relay that admits the server by its address admits every application on
  it, which may reach the relay's host under `needs.egress` and send around its mail agreement.
  Said, not refused, as a server with too little CPU is (eh-os D-138): EHOS cannot know how the
  relay admits, and the installation administrator chooses. Always `:ok`.
  """
  @spec warn_relay(Platform.mail() | nil) :: :ok
  def warn_relay(%{"smtp" => %{"host" => host, "port" => port} = smtp})
      when not is_map_key(smtp, "username") do
    Ehosctl.Output.warn(
      "EHOS sends mail through #{Refusal.shown(host)}:#{port} with no SMTP user.",
      "If the relay admits the server by its address, it admits each application on the server. " <>
        "An application that names #{Refusal.shown(host)} under needs.egress can then send as " <>
        "anyone in the domain of the company, outside its mail agreement. If applications of " <>
        "others run here, give EHOS a user of the relay (--smtp-username, with SMTP_PASSWORD). " <>
        "Then make the relay require that user, not the address of the server."
    )

    :ok
  end

  def warn_relay(_mail), do: :ok

  # DNS names are compared without case.
  defp held?(running, mail, user),
    do:
      is_map(running) and
        String.downcase(running["smtp"]["host"]) == String.downcase(mail["smtp"]["host"]) and
        running["smtp"]["username"] == user

  defp held_for(%{"smtp" => %{"host" => host, "username" => user}}), do: "#{user} at #{host}"
  defp held_for(:unreadable), do: "settings ehosctl did not write"
  defp held_for(_running), do: "no user EHOS runs with"

  @doc "The SMTP options `parsed` gives, by the key `mail/2` merges them under."
  @spec given_mail(Optimus.ParseResult.t()) :: %{optional(String.t()) => String.t()}
  def given_mail(parsed) do
    for {key, option} <- [
          {"host", :smtp_host},
          {"port", :smtp_port},
          {"username", :smtp_username},
          {"from", :mail_from}
        ],
        value = parsed.options[option],
        into: %{},
        do: {key, value}
  end

  @doc "The SMTP options `given_mail/1` gave, as a command line names them."
  @spec mail_arguments(%{optional(String.t()) => String.t()}) :: String.t()
  def mail_arguments(given) do
    given
    |> Enum.sort()
    |> Enum.map_join(fn {key, value} -> " #{option(key)} #{EhosPlatform.Shell.word(value)}" end)
  end

  defp given_options(given),
    do: given |> Map.keys() |> Enum.sort() |> Enum.map_join(", ", &option/1)

  defp option("host"), do: "--smtp-host"
  defp option("port"), do: "--smtp-port"
  defp option("username"), do: "--smtp-username"
  defp option("from"), do: "--mail-from"

  @doc """
  The options that set how long a sign-in to an application lasts (eh-os D-113), `install`'s and
  `upgrade`'s.
  """
  @spec sign_in_options() :: keyword()
  def sign_in_options do
    [
      sign_in_absolute: [
        long: "--sign-in-absolute",
        value_name: "DURATION",
        help:
          "How long a sign-in of a person to an application lasts after the person signs in at " <>
            "EHOS. Format: hours or days, such as 12h or 30d, at most 366d. By default the value " <>
            "that EHOS uses now, else 12h."
      ],
      sign_in_idle: [
        long: "--sign-in-idle",
        value_name: "DURATION",
        help:
          "How long such a sign-in lasts when the person does not use it, at most the absolute " <>
            "limit. Format: hours or days. By default the value that EHOS uses now, else 1h."
      ]
    ]
  end

  # eh-os D-113: the first EHOS whose chart takes `governance.signIn`. An earlier one ignores it and
  # keeps 12 hours and 1 hour.
  @sign_in_since "0.10.0"

  @doc """
  The sign-in limits to install `version` with (eh-os D-113): those `parsed` gives, over those the
  running EHOS was installed with, `running`. Each is whole hours or days, `idle` at most
  `absolute` and `absolute` at most 366 days, where one left out is the chart's default (12h, 1h);
  refused before anything changes, as the chart would refuse it halfway. `nil` when neither gives
  any. An EHOS before #{@sign_in_since} has no such setting: given ones are refused, and kept ones
  are not sent, since it would ignore them.
  """
  @spec sign_in(Optimus.ParseResult.t(), map() | nil, String.t()) ::
          {:ok, %{optional(String.t()) => String.t()} | nil}
          | {:error, :invalid, Ehosctl.Failure.message()}
  def sign_in(parsed, running, version) do
    given = given_sign_in(parsed)
    limits = Map.merge(running || %{}, given)

    cond do
      sign_in_setting?(version) ->
        with :ok <- each_limit(given),
             :ok <- within(limits, given) do
          {:ok, if(limits == %{}, do: nil, else: limits)}
        end

      given != %{} ->
        {:error, :invalid,
         "EHOS #{version} has no sign-in limits to set: before #{@sign_in_since}, they are " <>
           "always 12h and 1h. Leave out --sign-in-absolute and --sign-in-idle, or install " <>
           "#{@sign_in_since} or later."}

      true ->
        {:ok, nil}
    end
  end

  @doc "The `--sign-in-*` options `parsed` gives, by the chart's key."
  @spec given_sign_in(Optimus.ParseResult.t()) :: %{optional(String.t()) => String.t()}
  def given_sign_in(parsed) do
    for {key, option} <- [{"absolute", :sign_in_absolute}, {"idle", :sign_in_idle}],
        value = parsed.options[option],
        into: %{},
        do: {key, value}
  end

  defp sign_in_setting?(version), do: since?(version, @sign_in_since)

  defp since?(version, since) do
    case Version.parse(version) do
      {:ok, parsed} -> Version.compare(parsed, Version.parse!(since)) != :lt
      :error -> false
    end
  end

  defp each_limit(given) do
    case Enum.reject(given, fn {_key, value} -> Platform.sign_in_limit?(value) end) do
      [] ->
        :ok

      [{key, value} | _rest] ->
        {:error, :invalid,
         "--sign-in-#{key} must be whole hours or days, and #{inspect(value)} is not. " <>
           "Give a value such as 12h or 30d."}
    end
  end

  # As the chart holds them (eh-os D-113), with its defaults for a value left out. A value not
  # given is named as the running EHOS's or the default, so no message blames an option left out.
  defp within(limits, given) do
    absolute = Map.get(limits, "absolute", "12h")
    idle = Map.get(limits, "idle", "1h")

    cond do
      seconds(absolute) > 366 * 86_400 ->
        {:error, :invalid,
         "#{capital(named("absolute", absolute, given, limits))} must be at most 366d. " <>
           "Give --sign-in-absolute of 366d or less."}

      seconds(idle) > seconds(absolute) ->
        {:error, :invalid,
         "#{capital(named("idle", idle, given, limits))} must be at most " <>
           "#{named("absolute", absolute, given, limits)}. Give a shorter --sign-in-idle or " <>
           "a longer --sign-in-absolute."}

      true ->
        :ok
    end
  end

  defp named(key, value, given, limits) do
    cond do
      Map.has_key?(given, key) -> "--sign-in-#{key} (#{value})"
      Map.has_key?(limits, key) -> "the #{key} limit that EHOS uses now (#{value})"
      true -> "the default #{key} limit (#{value})"
    end
  end

  defp capital(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest

  defp seconds(value) do
    {number, unit} = Integer.parse(value)
    number * if(unit == "d", do: 86_400, else: 3_600)
  end

  @doc """
  Installs. `opts` may name, for tests, `:install` (the module that does the work,
  `EhosPlatform.Install` by default), `:home` (`~/.ehos`), `:config_dir`, `:runner`, and
  `Ehosctl.GitHub`'s options.
  """
  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    with {:ok, _uncapped} <- ingress_uncapped(parsed),
         {:ok, _prefixes} <- allowed_image_prefixes(parsed, nil),
         {:ok, name} <- Ehosctl.Server.installation(parsed.options[:installation], opts),
         {:ok, installed} <- installed(name, opts),
         :ok <- settled(installed, name, opts),
         {:ok, release, described} <- EhosRelease.find(parsed.options[:version], opts),
         {:ok, wanted} <- EhosRelease.installable(release, described),
         :ok <- may_install(installed.running, wanted, name),
         :ok <- host_kept(parsed.options[:host], installed.host, name, opts, &"give #{&1}"),
         {:ok, kept} <- kept(parsed, installed, name, wanted["version"]),
         mail = kept[:mail],
         :ok <-
           password_given(
             mail,
             installed.mail,
             Ehosctl.SystemEnv.current().all(),
             parsed.flags[:no_mail] == true
           ),
         {:ok, github_app} <-
           github_app_secret(kept[:github_app], parsed, Ehosctl.SystemEnv.current().all()),
         :ok <- warn_relay(mail),
         :ok <- warn_left_out(installed),
         :ok <- confirmed(unchecked_question(installed), parsed),
         :ok <- replacing_confirmed(parsed, installed, name) do
      host = parsed.options[:host] || installed.host

      install_opts =
        opts
        |> Keyword.merge(kept)
        |> Keyword.put(:github_app, github_app)
        |> Keyword.merge(switch(parsed))
        |> Keyword.put(:public_certificates, parsed.flags[:public_certificates] == true)
        |> Keyword.put(:skip_port_53_check, parsed.flags[:skip_port_53_check] == true)

      # T-58: under the installation's Lease from before GitHub registers an app, so a run
      # refused at the Lease leaves none.
      Ehosctl.InstallLease.held(name, opts, fn lease ->
        installed_held(
          parsed,
          {installed, wanted},
          {name, host},
          {Keyword.put(opts, :lease, lease), Keyword.put(install_opts, :lease, lease)}
        )
      end)
      # T-64: after the install, which can itself make or change a key.
      |> Ehosctl.RecoveryCheck.compared(name, platform_options(name, opts))
    else
      :not_confirmed -> unchanged()
      error -> error
    end
  end

  @doc """
  What a command asks before it installs over later revisions of the release that `installed/2`
  did not read (`:unchecked`), when it asks nothing else: `warn_left_out/1` said what one of them
  can have done to OpenBao's key. `nil` when it read each.
  """
  @spec unchecked_question(Platform.installed()) :: String.t() | nil
  def unchecked_question(%{unchecked: []}), do: nil
  def unchecked_question(_installed), do: "Install EHOS all the same?"

  defp unchanged,
    do: {:ok, %{text: Output.outcome(:unchanged, "ehosctl changed nothing."), json: nil}}

  defp installed_held(parsed, {installed, wanted}, {name, host}, {opts, install_opts}) do
    # The settings it keeps were read before its questions, which another command may outrun.
    with :ok <- unmoved(installed, name, opts),
         {:ok, registered} <- registered_github_app(parsed, name, host, opts),
         :ok <- unmoved_after_app(installed, name, opts, registered),
         {:ok, done} <- install_with_app(name, wanted, host, install_opts, registered) do
      warn_failed_before(installed)
      {:ok, done}
    end
  end

  @doc """
  `:ok` unless the console's host the running EHOS serves, kept when `given` is `nil`, is
  sslip.io's name for another address than the one the installation's tunnel goes to: the
  server's address changed, as a server on Oracle's does once when it moves to a reserved address
  (eh-os D-124), and the kept host would name the old one. `remedy` turns the `--host` that would
  fix it into what the person is told to do.
  """
  @spec host_kept(String.t() | nil, String.t() | nil, String.t(), keyword(), (String.t() ->
                                                                                String.t())) ::
          :ok | {:error, :invalid, Ehosctl.Failure.message()}
  def host_kept(given, host, name, opts, remedy) do
    old = EhosPlatform.Install.sslip_address(host)

    new =
      EhosPlatform.Install.tunnel_address(name: name, home: Ehosctl.Server.home(opts))

    if given == nil and old != nil and new != nil and old != new do
      {:error, :invalid,
       "EHOS on #{name} serves its console at #{host}, which names #{old}, but the server is at " <>
         "#{new} now. To move the console and the address of each application, " <>
         "#{remedy.("--host #{EhosPlatform.Install.sslip_host(new)}")}. ehosctl changed nothing."}
    else
      :ok
    end
  end

  @doc """
  What runs on the installation `name`'s server (`t:EhosPlatform.Install.installed/0`), read
  through its kubeconfig. `opts` as `call/3`'s.
  """
  @spec installed(String.t(), keyword()) ::
          {:ok, Platform.installed()} | {:error, Ehosctl.Output.kind(), Ehosctl.Failure.message()}
  def installed(name, opts) do
    install = Keyword.get(opts, :install, Platform)
    platform(install.installed(platform_options(name, opts)))
  end

  @doc """
  What runs on the installation `name`'s server, and nothing of its settings
  (`EhosPlatform.Install.what_runs/1`), for a command that installs nothing. `opts` as
  `call/3`'s.
  """
  @spec what_runs(String.t(), keyword()) ::
          {:ok, Platform.what_runs()} | {:error, Ehosctl.Output.kind(), Ehosctl.Failure.message()}
  def what_runs(name, opts) do
    install = Keyword.get(opts, :install, Platform)
    platform(install.what_runs(platform_options(name, opts)))
  end

  @doc """
  `:ok` unless the release's last revision is one Helm is still on: `pending-install`,
  `pending-upgrade`, `pending-rollback`, `uninstalling` or `unknown`. An operation on it is
  running, or one was interrupted, and nothing is changed under it. A last revision that failed is
  said by `warn_failed_before/1`, and one that was uninstalled is installed over, as Helm does,
  unless `kept/4` refuses the keys it had; the work goes on from what runs. `opts` as `call/3`'s.

  The way out it names follows the revision's `:applied` (`EhosPlatform.Install.installed/1`):
  a pending revision whose image of EHOS a Deployment names is rolled back to itself, which ends
  the change that was started rather than undoing it on a database it may have migrated; one Helm
  did not apply, to the last deployed revision, or uninstalled when none was; and when that
  cannot be told, both are named with how to choose, the older one only where each Deployment of
  EHOS runs its image. Each command is given through `Ehosctl.Output.mentioned/2`, and in words
  when it cannot be pasted.

  A pending revision's `:seal` goes first (ehos-tools#1811): with other keys of OpenBao, the text
  names each revision that has one, and says how to end the change and give OpenBao the key that
  its data needs. It gives no command, since only OpenBao's data tells which key that is. When the
  seal could not be read, the same is said before the way out, for the case that there is one.

  Its `:ei` comes after the way out: a rollback gives the role `ei` the setting of the revision it
  goes to, and each later command keeps that. So the text says which revision runs the role, and
  how to stop it or run it.
  """
  @spec settled(Platform.installed(), String.t(), keyword()) ::
          :ok | {:error, :failed, Ehosctl.Failure.message()}
  def settled(%{last: %{status: status} = last} = installed, name, opts)
      when status not in ["failed", "uninstalled", "superseded", "deployed"] do
    kubeconfig =
      EhosPlatform.Shell.word(Path.join([Ehosctl.Server.home(opts), name, "kubeconfig"]))

    helm = "helm --kubeconfig #{kubeconfig} --kube-context ehos-#{name} -n ehos-system"
    kubectl = "kubectl --kubeconfig #{kubeconfig} --context ehos-#{name} -n ehos-system"

    {:error, :failed,
     "The last change to EHOS on #{name}, revision #{last.revision} of Helm, is " <>
       "#{described(status)} (#{described(last.description)}). An install or upgrade " <>
       "is running, or one stopped before it ended. Wait for it to end." <>
       Output.mentioned(
         [" If it stopped, ", {:command, "#{helm} history ehos"}, " shows the revisions."],
         " If it stopped, the history of the Helm release ehos shows the revisions."
       ) <>
       way_out(last, installed, helm, kubectl) <>
       role_after(last, installed) <> again(installed) <> " ehosctl changed nothing."}
  end

  def settled(_installed, _name, _opts), do: :ok

  # Whoever ran the stopped operation wrote the description (`helm --description`), and the
  # status is whatever the release's record holds: a backquote in either would read as the start
  # or end of a command ehosctl offers next to it.
  defp described(text), do: text |> String.replace("`", "'") |> Refusal.shown()

  # ehos-tools#1260: each command is given apart from the words, through `Output.mentioned/2`, so
  # a backquote in the description Helm recorded never moves where a command starts, and a
  # command that cannot be pasted is said in words.
  #
  # ehos-tools#1811: the other key may be a new one, the old one of a rollback that stopped, or the
  # chart's own after a value left out by mistake, so no revision is the right one in each case.
  # Helm takes a rollback under a pending revision, and refuses an upgrade.
  defp way_out(%{seal: %{revisions: others} = seal} = last, installed, _helm, _kubectl) do
    # The pending revision has the first key when it is not one of those with another.
    own? = last.revision in others
    named = if own?, do: others, else: [last.revision | others]
    known = Enum.map_join(named, ", ", &"revision #{&1}")
    listed = if own?, do: known <> ", " <> deployed(installed), else: known

    " These revisions of Helm have different Secrets or ids for the key of OpenBao: #{listed}." <>
      unread_seals(seal) <> key_kept(last, own?, installed)
  end

  defp way_out(%{seal: :unread} = last, installed, helm, kubectl),
    do:
      " ehosctl could not check if a change since #{deployed(installed)} set another key for " <>
        "OpenBao. If none did, do only the last step below." <>
        key_kept(last, installed.running != :none, installed) <>
        " The last step, if no change set another key:" <>
        way_out(Map.delete(last, :seal), installed, helm, kubectl)

  defp way_out(%{applied: true, revision: revision}, _installed, helm, _kubectl),
    do:
      " A Deployment of EHOS names the image of revision #{revision}." <>
        Output.mentioned(
          [" Run ", {:command, "#{helm} rollback ehos #{revision}"}, " to end it."],
          " Roll back the Helm release ehos to revision #{revision} to end it."
        ) <>
        " That rollback writes a new revision from revision #{revision} and marks it deployed."

  defp way_out(%{applied: nil, revision: revision}, installed, helm, kubectl),
    do:
      " ehosctl cannot tell if EHOS runs the image of revision #{revision}." <>
        Output.mentioned(
          [
            " ",
            {:command, "#{kubectl} get deployments -o wide"},
            " shows the images that run, and ",
            {:command, "#{helm} get values ehos --revision #{revision}"},
            " shows the digest of that image."
          ],
          " The Deployments in ehos-system show the images that run, and the values of " <>
            "revision #{revision} show the digest of that image."
        ) <> unknown(installed, revision, helm)

  defp way_out(_last, installed, helm, _kubectl) do
    {command, tail, words} = way_back(installed, helm)
    Output.mentioned([" Run ", {:command, command}, tail], " " <> capitalized(words))
  end

  defp role_after(last, installed) do
    case role_runs(last, installed) do
      nil ->
        ""

      said ->
        " #{said} A rollback gives the role the setting of the revision that it goes to. While " <>
          "the role runs, production data can leave the installation. After the rollback, " <>
          sets_role(installed)
    end
  end

  # `chart_database/1` refuses `--ei` and `--no-ei` over a database that ehosctl cannot keep.
  defp sets_role(%{own_database: [_ | _]}),
    do:
      "stop the role with Helm, or run it. The page of ehosctl install says how: ehosctl cannot " <>
        "change an installation with a database of its own, or a Secret of its own for its " <>
        "database."

  defp sets_role(_installed),
    do: "give --no-ei to ehosctl install or ehosctl upgrade to stop the role, or --ei to run it."

  # It refuses each command that comes here, so none of them can go on after the rollback.
  defp again(%{own_database: [_ | _]}), do: ""
  defp again(_installed), do: " Then run this command again."

  # Which revisions run the role, where they differ or where nobody can tell; else `nil`. An
  # uninstall, the way out where Helm applied nothing over nothing, leaves no role.
  defp role_runs(%{applied: false}, %{running: :none}), do: nil

  defp role_runs(%{ei: :unread}, %{ei: true} = installed),
    do:
      "The role ei runs in #{deployed(installed)}. ehosctl could not read each later revision, " <>
        "and one of them can have stopped it."

  defp role_runs(%{ei: :unread}, _installed),
    do: "ehosctl could not read each later revision, and one of them can run the role ei."

  defp role_runs(%{ei: other, revision: pending}, installed) when is_integer(other) do
    # The pending revision has the deployed one's setting, unless `other` is its own number.
    deployed = if installed.running == :none, do: [], else: [deployed(installed)]
    same = if pending == other, do: deployed, else: deployed ++ ["revision #{pending}"]

    case {same, installed.ei} do
      {[], _off} ->
        "The role ei runs in revision #{other}."

      {same, true} ->
        "The role ei runs in #{Enum.join(same, " and ")}, and not in revision #{other}."

      {same, _off} ->
        "The role ei runs in revision #{other}, and not in #{Enum.join(same, " or ")}."
    end
  end

  # An uninstall that stopped, or a status that Helm did not have when this was written: the way
  # out is the deployed revision, and nothing read the later ones.
  defp role_runs(last, %{ei: true} = installed) when not is_map_key(last, :ei),
    do: "The role ei runs in #{deployed(installed)}."

  defp role_runs(_last, _installed), do: nil

  # A rollback applies the manifest its revision was rendered with, and the chart renders the
  # data of its own Secret there: an older key can take the place of a newer one.
  defp key_kept(last, own?, installed),
    do:
      " OpenBao opens its data only with the key that the data is under, and the data names the " <>
        "id of that key. If more than one revision has that id, compare the keys in their " <>
        "Secrets. First copy the Secret ehos-openbao-seal, if there is one, to a Secret of " <>
        "another name: a rollback can write an older key into it." <>
        ended(last, own?, deployed(installed)) <>
        " Keep each key until OpenBao starts, and do not put one key under the id of another."

  # ehos-tools#1253: EHOS of a pending revision that may run can have migrated the database, so
  # it goes on, and its key is set after it. That is so for a rollback too: it can be one to the
  # newer EHOS, as the way out of a stopped upgrade is. Only a revision that Helm did not apply
  # changed nothing, and can go either way.
  defp ended(%{applied: false, revision: revision}, true, deployed),
    do:
      " If #{deployed} is the only one that gives OpenBao that key under that id, roll back " <>
        "the Helm release ehos to it. Else roll back to revision #{revision}." <>
        set_after(revision)

  defp ended(%{revision: revision}, _own?, _deployed),
    do:
      " Roll back the Helm release ehos to revision #{revision}, which ends the stopped change. " <>
        "Do not go back to a revision with an older EHOS than that one: it can fail on a " <>
        "database that a newer EHOS changed." <> set_after(revision)

  defp set_after(revision),
    do:
      " If the rollback took that key out of ehos-openbao-seal, put it back from the copy. If no " <>
        "Secret has that key, take it from the recovery kit, or from the manifest that Helm keeps " <>
        "of the revision that had it. If " <>
        "revision #{revision} does not give OpenBao that key under that id, then set the Secret " <>
        "and the ids of the revision that does with Helm."

  defp unread_seals(%{all_read?: true}), do: ""

  defp unread_seals(_seal),
    do:
      " ehosctl could not read each revision between them, and one of those can have another key."

  defp capitalized(words) do
    {first, rest} = String.split_at(words, 1)
    String.upcase(first) <> rest
  end

  # Where nothing was deployed, a Deployment that runs any image of EHOS stays, whichever
  # revision applied it: an uninstall would remove its database.
  defp unknown(%{running: :none}, revision, helm),
    do:
      Output.mentioned(
        [
          " If a Deployment runs an image of EHOS, run ",
          {:command, "#{helm} rollback ehos #{revision}"},
          " to end it. If none does, run ",
          {:command, "#{helm} uninstall ehos"},
          " to remove it."
        ],
        " If a Deployment runs an image of EHOS, roll back the Helm release ehos to revision " <>
          "#{revision} to end it. If none does, uninstall the Helm release ehos to remove it."
      )

  # ehos-tools#1259: an image of a revision between the two, such as a failed one, may have
  # migrated the database too, so the deployed revision is named only where its image is the
  # one that runs. Any other image, the pending one's included, is ended by the rollback to the
  # pending revision, which never goes back past the change that was asked last.
  defp unknown(installed, revision, helm) do
    {command, tail, _words} = way_back(installed, helm)

    Output.mentioned(
      [
        " If each Deployment of EHOS runs the image of #{deployed(installed)}, run ",
        {:command, command},
        tail <> " Otherwise, run ",
        {:command, "#{helm} rollback ehos #{revision}"},
        " to end it, because a Deployment may run newer EHOS."
      ],
      " If each Deployment of EHOS runs the image of #{deployed(installed)}, roll back to " <>
        "that revision to end it. Otherwise, roll back the Helm release ehos to revision " <>
        "#{revision} to end it, because a Deployment may run newer EHOS."
    )
  end

  defp deployed(%{revision: deployed}) when is_integer(deployed), do: "revision #{deployed}"
  defp deployed(_installed), do: "the last deployed revision"

  # What ends the pending revision when Helm did not apply it: the command, the words after it,
  # and the same advice in words alone.
  defp way_back(%{running: :none}, helm),
    do:
      {"#{helm} uninstall ehos", " to remove it, because nothing ran before it.",
       "uninstall the Helm release ehos to remove it, because nothing ran before it."}

  defp way_back(%{revision: deployed}, helm) when is_integer(deployed),
    do:
      {"#{helm} rollback ehos #{deployed}", ", the last deployed revision, to end it.",
       "roll back the Helm release ehos to revision #{deployed}, the last deployed one, to " <>
         "end it."}

  defp way_back(_installed, helm),
    do:
      {"#{helm} rollback ehos REVISION", ", with the last deployed revision, to end it.",
       "roll back the Helm release ehos to the last deployed revision to end it."}

  @doc """
  Warns on stderr when the last revision of the release, before this install, failed. Always
  `:ok`.
  """
  @spec warn_failed_before(Platform.installed()) :: :ok
  def warn_failed_before(%{last: %{status: "failed"} = last}),
    do:
      Ehosctl.Output.warn(
        "The last attempt, revision #{last.revision} of Helm, failed " <>
          "(#{Refusal.shown(last.description)})."
      )

  def warn_failed_before(_installed), do: :ok

  @doc """
  Installs `wanted`, a release as `Ehosctl.EhosRelease.installable/2` gives it, on the
  installation `name`'s server, on the console's host `host` (`nil`: the one the tunnel's address
  gives), then keeps the installation in `config.json` for `login`. `opts` as `call/3`'s, and
  `:sign_in`, the sign-in limits `sign_in/3` gave (eh-os D-113), or none for the chart's,
  `:four_eyes`, what `four_eyes/3` gave (eh-os D-105), or none for the chart's, `:ei`, what `ei/4`
  gave, or none for the chart's, and `:mail`, the
  SMTP server `mail/2` gave (eh-os D-36), or none to send no mail,
  `:external_databases` and `:external_under_development`, what `external_databases/2` gave, or
  none for the chart's, `:second_factor_key_secret`, the Secret `kept/4` gave for the key of second
  factors (eh-os D-257), or none for the one the chart makes, `:own_secrets`, the other Secrets
  and the ids of OpenBao's keys it gave (ehos-tools#1804), or none for the chart's, `:keep_smtp_password`, `true` to keep the SMTP password the cluster
  holds whatever `SMTP_PASSWORD` says, for a command that does not change the mail, and
  `:github_app`, the GitHub App `github_app/3` kept or one registered (eh-os D-222), or none,
  `:allowed_image_prefixes`, what `allowed_image_prefixes/2` gave (eh-os D-55), or none for
  EHOS's own alone, `:expected_mark`, what `kept/4` gave, or none to install with no check,
  `:ingress_uncapped`, what `ingress_uncapped/1` gave (eh-os D-229), or none to keep the
  list Traefik's release has, and `:github_app_owner` and `:moved_image_prefix`, what `kept/4`
  gave (eh-os D-237): the owner goes to the chart with the app, and the moved prefix is said with
  the command that removes it. `:lease` is required: the installation's Lease the command holds
  (`Ehosctl.InstallLease.held/3`, T-58), which the platform asks about before each step. A run
  that lost it after Helm says to run the same install again, which does the steps left;
  `:left_after_helm`, a sentence and its commands, adds what the command itself left then.
  """
  @spec install(String.t(), %{String.t() => String.t()}, String.t() | nil, keyword()) ::
          Ehosctl.Command.result()
  def install(name, wanted, host, opts) do
    # T-58: no command installs the chart without the installation's Lease.
    lease = Keyword.fetch!(opts, :lease)
    install = Keyword.get(opts, :install, Platform)
    env = Ehosctl.SystemEnv.current().all()

    case install.server(
           platform_options(name, opts) ++
             [
               source: %Source{chart: {:oci, wanted["chart"]}, modules: nil},
               digest: wanted["digest"],
               installed: Map.take(wanted, ["version", "image", "chart"]),
               host: host,
               sign_in: Keyword.get(opts, :sign_in),
               four_eyes: Keyword.get(opts, :four_eyes),
               mail: Keyword.get(opts, :mail),
               allowed_domains: Keyword.get(opts, :allowed_domains),
               allowed_image_prefixes: Keyword.get(opts, :allowed_image_prefixes),
               ingress_uncapped: Keyword.get(opts, :ingress_uncapped),
               external_databases: Keyword.get(opts, :external_databases),
               external_under_development: Keyword.get(opts, :external_under_development),
               second_factor_key_secret: Keyword.get(opts, :second_factor_key_secret),
               own_secrets: Keyword.get(opts, :own_secrets),
               ei: Keyword.get(opts, :ei),
               smtp_password: smtp_password(opts, env),
               github_app:
                 with_owner(
                   Keyword.get(opts, :github_app),
                   Keyword.get(opts, :github_app_owner)
                 ),
               token: env["GHCR_TOKEN"],
               username: env["GHCR_USERNAME"],
               # eh-os#823: a server running k3s's Traefik is switched over SSH first,
               # the one use of the passphrase here: read only then, so that a variable
               # for another installation warns only when it opens a state.
               # T-45: from the keychain, where `server import` kept it, when not set.
               passphrase: switch_passphrase(name, opts),
               switch_traefik: Keyword.get(opts, :switch_traefik, false),
               # eh-os D-158: an installation that has them keeps them without the flag.
               public_certificates: Keyword.get(opts, :public_certificates, false),
               skip_port_53_check: Keyword.get(opts, :skip_port_53_check, false),
               ssh_key: Keyword.get(opts, :ssh_key),
               progress: &Ehosctl.PlatformReport.progress/1,
               held: fn -> Ehosctl.InstallLease.check(lease) end
             ] ++ Keyword.take(opts, [:expected_mark, :secrets_written])
         ) do
      {:ok, report} ->
        home = Ehosctl.Server.home(opts)
        text = Ehosctl.PlatformReport.text(signed_in(report, name, home, opts))
        {:ok, %{text: with_removal(text, name, wanted["version"], opts), json: nil}}

      {:error, message} ->
        applied? = EhosPlatform.Failure.applied?(message)

        {:error, :failed,
         message
         |> Ehosctl.PlatformReport.failure()
         |> role_left(applied?, Keyword.get(opts, :ei_stops, false))
         |> Failure.added(moved_left(name, wanted["version"], opts))
         |> finished_after_helm(applied?, name, wanted, opts)}
    end
  end

  # The failure can come before Helm, during it or after it, so it does not tell if the role runs.
  defp role_left(failure, false, true),
    do:
      failure
      |> Failure.stopped()
      |> Failure.added(
        " ehosctl did not confirm that the role ei stopped. While it runs, production data can " <>
          "leave the installation."
      )

  defp role_left(failure, _applied?, _stops?), do: failure

  # ehos-tools#1700: a run that stopped after Helm left steps that the same install, run again,
  # does; `:left_after_helm` adds what the command itself left, such as a Secret to delete.
  defp finished_after_helm(failure, false, _name, _wanted, _opts), do: failure

  defp finished_after_helm(failure, true, name, wanted, opts) do
    again =
      kept_credentials(Keyword.get(opts, :keep_smtp_password, false)) <>
        "ehosctl install --installation #{EhosPlatform.Shell.word(name)} --version " <>
        EhosPlatform.Shell.word(wanted["version"])

    advice =
      "Once no other ehosctl command runs on #{name}, run the install again, which does them"

    case Keyword.get(opts, :left_after_helm) do
      nil ->
        Failure.with_to_do(failure, advice <> ":", [again])

      {then, commands} ->
        Failure.with_to_do(failure, "#{advice}, with the first command. #{then}", [
          again | commands
        ])
    end
  end

  # A command that keeps the mail, such as a change of the databases, read neither credential from
  # the shell; its install, run again, must not write one left there.
  defp kept_credentials(true), do: "env -u SMTP_PASSWORD -u GITHUB_APP_CLIENT_SECRET "
  defp kept_credentials(false), do: ""

  defp with_owner(nil, _owner), do: nil
  defp with_owner(app, nil), do: app
  defp with_owner(app, owner), do: Map.put(app, "owner", owner)

  # eh-os D-237: the prefix of an owner the chart no longer allows, moved into the operator's list.
  defp with_removal(text, name, version, opts) do
    case Keyword.get(opts, :moved_image_prefix) do
      nil -> text
      moved -> Output.lines([text, "", moved_said(moved, name, version)])
    end
  end

  # A failure after Helm wrote the moved prefix: a run again sees no change of owner and says
  # nothing of it, so it is said now, read again from the cluster (ehos-tools#1664).
  defp moved_left(name, version, opts) do
    case Keyword.get(opts, :moved_image_prefix) do
      nil -> ""
      moved -> moved_after(installed(name, opts), opts[:expected_mark], moved, name, version)
    end
  end

  # The last revision is the one the install started from: it failed before Helm wrote one.
  defp moved_after({:ok, %{last: %{revision: same}}}, %{revision: same}, _moved, _name, _version),
    do: ""

  # As `app_left/3`: a revision that failed or did not end may hold the prefix while the deployed
  # one does not, so the values read cannot tell.
  defp moved_after({:ok, %{last: %{status: status}}}, _mark, moved, name, version)
       when status not in ["uninstalled", "superseded", "deployed"],
       do: " " <> moved_uncertain(moved, name, version)

  defp moved_after({:ok, %{allowed_image_prefixes: prefixes}}, _mark, moved, name, version) do
    if moved in (prefixes || []), do: " " <> moved_said(moved, name, version), else: ""
  end

  defp moved_after({:error, _kind, _message}, _mark, moved, name, version),
    do: " " <> moved_uncertain(moved, name, version)

  defp moved_uncertain(moved, name, version),
    do:
      "ehosctl could not tell whether EHOS allows the images under #{moved} now: Helm may " <>
        "have added the prefix to the allowed image prefixes. Once the Helm release ehos has a " <>
        "deployed revision again, if its allowed image prefixes hold the prefix and no " <>
        "application uses the images, " <>
        Output.mentioned(
          ["remove the prefix with ", {:command, removal_command(moved, name, version)}, "."],
          "remove the prefix with ehosctl install --remove-allowed-image-prefix."
        )

  # It names the prefix alone, so a list changed since is not written back (ehos-tools#1664).
  defp moved_said(moved, name, version),
    do:
      "The images under #{moved} stay allowed: ehosctl added the prefix to the allowed image " <>
        "prefixes, so that applications that use them keep running." <>
        Output.mentioned(
          [
            " When no application uses them, remove the prefix with ",
            {:command, removal_command(moved, name, version)},
            "."
          ],
          " When no application uses them, remove the prefix with ehosctl install " <>
            "--remove-allowed-image-prefix."
        )

  @doc """
  The options every call of `EhosPlatform.Install` for the installation `name` takes: its name
  and home, the runner of the platform plane, and how the sentences it writes name `ehosctl`'s
  commands: `ehosctl server … --installation NAME`, unless `opts` gives `:server_command` and
  `:name_in_commands`, as `ehosctl local` does (`ehosctl local start`). `opts` as `call/3`'s.
  """
  @spec platform_options(String.t(), keyword()) :: keyword()
  def platform_options(name, opts),
    do: [
      name: name,
      home: Ehosctl.Server.home(opts),
      runner: Keyword.get(opts, :runner, Ehosctl.PlatformRunner),
      server_command: Keyword.get(opts, :server_command, "ehosctl server"),
      release_option: "--version",
      name_option: "--installation",
      name_in_commands: Keyword.get(opts, :name_in_commands, true)
    ]

  @doc """
  `:ok` when `install` may install `wanted` over what runs, `running`: nothing, or the same
  version from the same image and chart. Another version is `upgrade`'s; the same version from
  another image or chart means its release was changed after it was published.
  """
  @spec may_install(:none | :unknown | %{String.t() => String.t()}, map(), String.t()) ::
          :ok | {:error, Ehosctl.Output.kind(), Failure.message()}
  def may_install(:none, _wanted, _name), do: :ok

  def may_install(%{"version" => v} = running, %{"version" => v} = wanted, name) do
    if running["image"] == wanted["image"] and running["chart"] == wanted["chart"],
      do: :ok,
      else:
        {:error, :failed,
         "#{name} runs EHOS #{Refusal.shown(v)} as #{Refusal.shown(running["image"])}, from " <>
           "#{Refusal.shown(running["chart"])}, but its release now names #{wanted["image"]}, " <>
           "from #{wanted["chart"]}. Nobody changes a release after it is published. Find out " <>
           "who changed it before you install anything from it. ehosctl changed nothing."}
  end

  def may_install(%{"version" => running}, %{"version" => wanted}, name),
    do:
      {:error, :invalid,
       Failure.new("ehosctl changed nothing.",
         reason:
           "#{name} runs EHOS #{Refusal.shown(running)}. An install does not move it to " <>
             "#{Refusal.shown(wanted)}.",
         advice: "Upgrade it with ehosctl upgrade.",
         to_do: [
           "ehosctl upgrade --installation #{EhosPlatform.Shell.word(name)} --to " <>
             EhosPlatform.Shell.word(wanted)
         ]
       )}

  def may_install(:unknown, _wanted, name),
    do:
      {:error, :invalid,
       Failure.new("ehosctl changed nothing.",
         reason:
           "#{name} runs an EHOS whose version ehosctl cannot read from the cluster, as " <>
             "`mix ehos.install` leaves it.",
         advice: "Upgrade it to a release:",
         to_do: ["ehosctl upgrade --installation #{name}"]
       )}

  # The installation in `config.json`, for `login` (T-13, T-14): what `EhosPlatform.Install`
  # wrote beside the installation says its host and its CA. The command that signs in comes first
  # among the next commands; a failure here leaves EHOS running, and names the CA and the address
  # in that command.
  defp signed_in(report, name, home, opts) do
    dir = Path.join(home, name)
    env = Ehosctl.SystemEnv.current().all()
    config_dir = Keyword.get_lazy(opts, :config_dir, fn -> Config.dir(env) end)
    ca_file = Path.join(dir, "ca.crt")

    host = installed_host(dir)
    # HOST, the word the person replaces, is in capitals: a shell reads `<host>` as a redirection.
    url = if host, do: "https://#{host}", else: "https://HOST"

    with true <- host != nil,
         {:ok, pem} when is_binary(pem) <-
           Ehosctl.TLS.ca_file_pem(%{"EHOSCTL_CA_FILE" => ca_file}),
         {:ok, read, _written} <-
           Config.update(
             config_dir,
             &{:ok,
              &1
              |> Config.put(name, url)
              |> Config.put_ca(name, pem)
              |> warned(name, report.secrets)}
           ) do
      warn_replaced(read.installations[name], name, url)

      %{
        report
        | next: ["ehosctl login --installation #{name}" | report.next],
          secrets: told_once(report.secrets, read, name, url)
      }
    else
      _not_kept ->
        Ehosctl.Output.warn(
          "ehosctl could not keep the installation #{name} in its configuration.",
          "The first command under Next signs in with the CA and the address of the installation." <>
            if(host, do: "", else: " Put the host of the console in place of HOST.")
        )

        login =
          "EHOSCTL_CA_FILE=#{EhosPlatform.Shell.word(ca_file)} ehosctl login --installation " <>
            "#{name} #{url}"

        %{report | next: [login | report.next]}
    end
  end

  # A key is marked only when the report names it, since its warning is then given.
  defp warned(config, name, secrets) do
    for {kind, mark} <- @marks, Enum.any?(secrets, &(&1.kind == kind)), reduce: config do
      config -> Config.put_warned(config, name, mark)
    end
  end

  # A key is new for a machine whose configuration does not mark its warning given, so that an
  # installation made before the warning, or one installed from another machine, learns of it once.
  defp told_once(secrets, config, name, url) do
    Enum.map(secrets, fn secret ->
      if Keyword.has_key?(@marks, secret.kind) and not told?(config, name, url, secret.kind),
        do: %{secret | new?: true},
        else: secret
    end)
  end

  # The mark of an installation at another address is not this one's.
  defp told?(config, name, url, kind),
    do:
      Config.warned?(config, name, Keyword.fetch!(@marks, kind)) and
        config.installations[name]["url"] == url

  @doc """
  The key of second factors (eh-os D-257) of the installation `name`, and the pseudonym key where
  it runs the role `ei`, each as a secret that is new, for a command that installs nothing. It
  leaves out a key when `ehosctl` told this machine of it and no run since found it new, when
  `installed`, what `installed/2` read, has none, and when it cannot be read. It marks each
  warning given, where `config.json` holds the installation at the host that `installed` serves.
  `opts` as `call/3`'s.
  """
  @spec keys_untold(String.t(), Platform.installed(), keyword()) :: [EhosPlatform.Secret.t()]
  def keys_untold(name, installed, opts) do
    install = Keyword.get(opts, :install, Platform)
    platform = platform_options(name, opts)
    second_factor = install.second_factor_key(installed.second_factor_key_secret, platform)

    pseudonym =
      if installed.ei == true,
        do: install.ei_pseudonym_key(installed.own_secrets, platform)

    Enum.flat_map([second_factor, pseudonym], &untold(&1, name, installed, opts))
  end

  defp untold(secret, name, installed, opts) do
    config_dir =
      Keyword.get_lazy(opts, :config_dir, fn -> Config.dir(Ehosctl.SystemEnv.current().all()) end)

    url = "https://#{installed.host}"

    with %EhosPlatform.Secret{kind: kind} <- secret,
         true <- secret.new? or not told_here?(config_dir, name, url, kind) do
      # A file that cannot be written only makes the next run warn again.
      _marked = Config.update(config_dir, &{:ok, marked(&1, name, url, secret)})
      [%{secret | new?: true}]
    else
      _told_or_none -> []
    end
  end

  defp told_here?(config_dir, name, url, kind) do
    case Config.read(config_dir) do
      {:ok, config} -> told?(config, name, url, kind)
      {:error, _kind, _message} -> false
    end
  end

  defp marked(config, name, url, secret) do
    if config.installations[name]["url"] == url,
      do: warned(config, name, [secret]),
      else: config
  end

  # An installation of that name elsewhere is now this one, which the person should know: their
  # commands to it go here from now on.
  defp warn_replaced(%{"url" => old}, name, url) when old != url,
    do:
      Ehosctl.Output.warn(
        "The installation #{name} was at #{Ehosctl.Refusal.shown(old)}. It is at #{url} now."
      )

  defp warn_replaced(_before, _name, _url), do: :ok

  defp installed_host(dir) do
    with {:ok, contents} <- File.read(Path.join(dir, "install.json")),
         {:ok, %{"host" => host}} when is_binary(host) <- JSON.decode(contents),
         true <- Ehosctl.Output.printable?(host) do
      host
    else
      _unread -> nil
    end
  end

  # A password left in the shell is not sent where --no-mail stops the mail, nor by a command that
  # keeps the mail as it runs.
  defp smtp_password(opts, env) do
    if Keyword.get(opts, :mail) && not Keyword.get(opts, :keep_smtp_password, false),
      do: env["SMTP_PASSWORD"]
  end

  defp platform({:ok, result}), do: {:ok, result}

  defp platform({:error, message}),
    do: {:error, :failed, Ehosctl.PlatformReport.failure(message)}

  defp switch_passphrase(name, opts) do
    if Keyword.get(opts, :switch_traefik, false), do: Ehosctl.Server.passphrase(name, opts)
  end

  defp removal_command(moved, name, version),
    do:
      "ehosctl install --installation #{EhosPlatform.Shell.word(name)} --version " <>
        "#{EhosPlatform.Shell.word(version)} --remove-allowed-image-prefix " <>
        "#{EhosPlatform.Shell.word(moved)}"
end
