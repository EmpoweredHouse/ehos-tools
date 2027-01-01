defmodule EhosPlatform.Install do
  @moduledoc """
  Installs EHOS into a Kubernetes cluster named by a kubeconfig context (D-79): the code that
  `mix ehos.cluster up` runs after it creates k3d, and that `ehosctl install` runs on a server.

  An installation is two steps (D-30): the prerequisite releases, then the distribution chart.

    * `prerequisites/1` installs CloudNativePG (D-30), cert-manager, trust-manager (D-59) and
      Traefik (D-117) at their pinned versions, on a cluster where k3s's bundled Traefik does not
      run;
    * `certificate_authority/1` makes the installation's own CA, whose name constraints and
      admission policy admit the console's host and the names under it alone (D-45, D-62);
    * `name_in_cluster/1` gives pods the console's host and every name under it with no
      underscore, so they reach the console and applications through the ingress without
      leaving the cluster (D-45);
    * `chart/2` installs or upgrades the chart and waits until the console's certificate is
      issued.

  The CA and the CoreDNS rule are this package's `priv/manifests/local-ca.yaml` and
  `priv/manifests/coredns-custom.yaml`, written for `ehos.localhost` and rendered with the target's
  host, which for `ehos.localhost` changes nothing, so the local cluster runs the rendering a server
  runs. The chart comes from the target's `EhosPlatform.Source`: a checkout's directory, packaged
  here, or a release's chart by digest (eh-os D-92).

  Every `helm` and `kubectl` call names the target's context, and its kubeconfig when it has one,
  so no other cluster is ever touched. Everything runs through `EhosPlatform.CommandRunner`, and
  the environment and waits go through `EhosPlatform.Env` and `EhosPlatform.Clock` (T-20).
  """

  alias EhosPlatform.AllowedDomains
  alias EhosPlatform.ClockImpl
  alias EhosPlatform.CommandRunner
  alias EhosPlatform.CommandRunnerImpl
  alias EhosPlatform.DomainRecords
  alias EhosPlatform.Env
  alias EhosPlatform.ExternalDatabases
  alias EhosPlatform.Failure
  alias EhosPlatform.ImagePrefixes
  alias EhosPlatform.IngressBounds
  alias EhosPlatform.Move
  alias EhosPlatform.PrivateFile
  alias EhosPlatform.PublicCertificates
  alias EhosPlatform.RegistryImpl
  alias EhosPlatform.Report
  alias EhosPlatform.Secret
  alias EhosPlatform.Server
  alias EhosPlatform.Source
  alias EhosPlatform.TmpDir

  @local_ca "local-ca.yaml"
  @coredns_custom "coredns-custom.yaml"
  @external_names "external-names.yaml"
  @addresses_namespace_manifest "addresses-namespace.yaml"
  # eh-os D-171: the keeper's namespace, made before the chart so that it holds the pull credential
  # before the keeper pulls EHOS's image there.
  @data_namespace_manifest "data-namespace.yaml"
  @data_namespace "ehos-data"
  # eh-os D-117: the namespaces where an `ExternalName` Service is admitted (`@external_names`).
  @external_name_namespaces ["ehos-addresses", "ehos-ingress"]
  @ingress_shim "cert-manager-ingress-shim"
  # The annotation on CoreDNS's pod template that holds the hash of the rule its pods took.
  @coredns_rule "ehos.empowered.house/coredns-rule"
  @local_host "ehos.localhost"
  # eh-os D-268: the installation on this computer, a k3d cluster that `ehosctl local` makes, and
  # the options only it takes, and that it needs.
  @local "local"
  @local_options [:localhost, :local_registry, :license_server_url]
  # What only `local` may also be given, when its caller asked the person.
  @local_choices [:unchecked, :history]
  # A server's options that `local` takes no value of, since one of its own takes their place, or
  # since its Lease, held throughout, keeps other commands out.
  @server_options [
    :host,
    :token,
    :username,
    :allowed_image_prefixes,
    :public_certificates,
    :expected_mark
  ]
  # The prefix of a registry on this computer, as k3d names the one it makes with a cluster: a
  # host under `localhost`, its port and no path, which `EhosPlatform.ImagePrefixes.check/1`
  # refuses for a server, where a registry alone would admit every image on it.
  @local_registry ~r/\A[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*\.localhost:(?<port>[1-9][0-9]{0,4})\/\z/
  @namespace "ehos-system"

  # D-30: CloudNativePG is a prerequisite release, pinned here, by the digest of its OCI chart as
  # the other two are (eh-os#220): the same chart as the HTTPS repository's 0.29.1, compared file by
  # file.
  @cnpg_version "0.29.1"
  @cnpg_chart "oci://ghcr.io/cloudnative-pg/charts/cloudnative-pg@sha256:3245fa051bb21d0dd9246272f57a2760b4234817a164a3167d2a1e7fb9f63fd9"

  # D-45: cert-manager is a prerequisite of an installation, not of the chart. Its chart is pulled
  # by the digest of v1.21.2's OCI artifact, so what installs is exactly what was checked. The
  # digests of its five images below move with it, and so does eh-os's chart's
  # `publicCertificates.addresses.solverImage`.
  @cert_manager_version "v1.21.2"
  @cert_manager_chart "oci://quay.io/jetstack/charts/cert-manager@sha256:634dce9c13b56677a2c05e2ab76c312d0be2664022d5dd05815da67e1fd5f610"
  @cert_manager_namespace "cert-manager"
  # eh-os D-155, D-158: the HTTP-01 solver's image, by the digest of v1.21.2's index, which EHOS's
  # chart holds the solver's pod to in `ehos-addresses`.
  @cert_manager_solver "sha256:699b40d622211ab7accad8a21b04c5fbaa1841ef7a12621e8de492dbe27b2503"
  # Its other images, by the digests of v1.21.2's indexes, so what runs is what was checked, not
  # what a tag names at the time (ehos-tools#805). Each is set on its own: the chart's top-level
  # `image` is the controller's alone.
  @cert_manager_controller "sha256:70f532fd9cfde0b09d55687200942399d89838bc2d5d5b45152eb799a15912b8"
  @cert_manager_webhook "sha256:a60e2dac46dbb8a7f3df95c54ce941012f54c2fe022f0ee55aaa1ab40ed957ae"
  @cert_manager_cainjector "sha256:c85268c64f2e0e76684bf5fe8906caff34b82523561c6affe0fae3546bd87562"
  @cert_manager_startupapicheck "sha256:46e75b6866359ffb5d82624f41e3ed1c70b2994982702ced547ce5edb418a8f5"

  # D-59: trust-manager copies the data CA's certificate, and EHOS's, into every environment's
  # namespace. Its trust namespace is cert-manager's, where the data CA's key is kept; it writes
  # ConfigMaps only, and installs no public trust bundle, which nothing here uses.
  @trust_manager_version "v0.25.0"
  @trust_manager_chart "oci://quay.io/jetstack/charts/trust-manager@sha256:ef4540d4c3b7eb8cd498e3420aa5171ccc7434b7fa5e3168f1218d22906dbecb"
  # Its image, by the digest of v0.25.0's index, as cert-manager's (ehos-tools#805); it moves with
  # the chart.
  @trust_manager_image "sha256:0521921c2a46d14d0417336b20bcde69215ef3164f2977cc939d53c6e5224a17"

  # eh-os D-117: Traefik is a prerequisite EHOS installs, in a namespace of its own, rather than
  # the one k3s bundles: its version is EHOS's, pinned by the digest of its OCI chart as the others
  # are. The chart's Traefik is 3.7.14; the image is 3.7.15, for the three advisories it fixes, by
  # the digest of its index.
  @traefik_version "42.0.0"
  @traefik_chart "oci://ghcr.io/traefik/helm/traefik@sha256:779f04f7aa930daddba2aacf0f4a75c8d83cac477c00996372680b61fdf423aa"
  @traefik_image "v3.7.15@sha256:0f6150202bc1fed72a7bd2107460eaa510e5b8a905f3fdb5b84f2c8619c33368"
  @ingress_namespace "ehos-ingress"
  # Each state `helm list` filters by: together they list a release in any state but `unknown`,
  # which no flag names, and `--pending` takes a pending install, upgrade or rollback. Helm 3 has
  # the same flags, so a caller that runs it lists the same releases.
  @every_release_state ~w(--deployed --failed --pending --superseded --uninstalling --uninstalled)
  # eh-os D-117: where EHOS keeps applications' addresses, which Traefik reads beside its own.
  @addresses_namespace "ehos-addresses"

  # eh-os D-143: every prerequisite's pods run as Kubernetes' own class, which the kubelet, short
  # of memory, never evicts; k3s admits it in any namespace. Traefik always did. CloudNativePG's,
  # cert-manager's and trust-manager's ran as none and requested nothing, so they went first,
  # before EHOS's own pods (`ehos-platform`, 1000000), which depend on them
  # (ehos-tools#500).
  @critical "system-cluster-critical"

  # D-62: the CA's Certificate and Secret, in cert-manager's namespace, and the ClusterIssuer that
  # signs from it.
  @ca_name "ehos-local-ca"
  @tls_secret "ehos-governance-tls"
  # eh-os D-158 (eh-os#1301): with public certificates, the console's certificate is in a Secret of
  # another name, so that a move issues it for the new host while the old host serves from the
  # first.
  @public_tls_secret "ehos-governance-public-tls"
  # D-55: the pull credential for a private registry, in EHOS's namespace.
  @pull_credential "ehos-pull-credential"
  # The Secret of OpenBao's key the chart makes when `secrets.seal.existingSecret` is empty: its
  # helper names it after OpenBao's own name, `ehos-openbao`.
  @openbao_seal "ehos-openbao-seal"
  # eh-os D-257: the Secret of the 2FA key the chart makes when
  # `governance.secondFactorKey.existingSecret` is empty.
  @second_factor_key "ehos-governance-second-factor-key"
  # ehos-tools#1804: the chart's other values that name a Secret of the installation's own, and
  # the ids of the keys in OpenBao's, which a rotation changes also in the Secret the chart makes.
  @own_secrets [
    "secrets.seal.existingSecret",
    "secrets.seal.currentKeyId",
    "secrets.seal.previousKeyId",
    "governance.signingKeys.existingSecret",
    "governance.secretKeyBase.existingSecret",
    "mcp.requestState.existingSecret",
    "telemetry.store.existingSecret"
  ]
  # ehos-tools#1812: the chart's values that take EHOS's own database, or the password of its
  # server's role there, from the installation. `server/1` writes none of them.
  @database_enabled "governance.database.cloudnativepg.enabled"
  @database_secrets [
    "governance.database.secretName",
    "governance.database.runtimeSecretName",
    "governance.database.caSecretName",
    "governance.database.cloudnativepg.runtimeRoleSecret"
  ]
  # eh-os D-36: the SMTP server's password, in EHOS's namespace, which the chart names.
  @smtp_secret "ehos-smtp"
  # eh-os D-222: the client secret of the installation's GitHub App, in EHOS's namespace, under
  # the key the chart reads it from.
  @github_app_secret "ehos-github-app"
  @github_app_key "clientSecret"
  # On either Secret while the governance plane still reads the value before it, so a run that
  # failed after writing it restarts the plane on the next.
  @restart_pending "ehos.empowered.house/restart"
  # The client id of the GitHub App whose client secret a Secret holds, so a secret written for an
  # app EHOS did not go on to use is not kept for another (eh-os D-222).
  @github_app_client_id "ehos.empowered.house/github-app-client-id"

  @enforce_keys [:context, :host, :source, :server_command]
  defstruct @enforce_keys ++
              [
                kubeconfig: nil,
                runner: CommandRunnerImpl,
                progress: &__MODULE__.quiet/1,
                clock: ClockImpl,
                ingress_uncapped: [],
                local?: false
              ]

  @typedoc """
  The cluster EHOS is installed into, the console's host there, and the client addresses Traefik
  holds outside its bounds of connections (eh-os D-229).
  """
  @type t :: %__MODULE__{
          context: String.t(),
          host: String.t(),
          source: Source.t(),
          kubeconfig: Path.t() | nil,
          runner: module(),
          progress: (Report.event() -> any()),
          clock: module(),
          server_command: String.t(),
          ingress_uncapped: [String.t()],
          local?: boolean()
        }

  @doc false
  def quiet(_event), do: :ok

  # A required option, refused by its name alone: the options can hold the token, the passphrase,
  # the SMTP password or `:registry_auth`, and the `KeyError` of `Keyword.fetch!/2` holds every
  # one of them (ehos-tools#543). This one holds the key alone, which `ehosctl` prints.
  defp required!(opts, key) do
    case Keyword.fetch(opts, key) do
      {:ok, value} -> value
      :error -> raise KeyError, key: key
    end
  end

  @doc "The console's Certificate, and its Secret, under the installation's CA."
  @spec tls_secret() :: String.t()
  def tls_secret, do: @tls_secret

  @doc "The console's Certificate, and its Secret, with public certificates (eh-os D-158)."
  @spec public_tls_secret() :: String.t()
  def public_tls_secret, do: @public_tls_secret

  @doc "The CA's name, which is also its `ClusterIssuer`'s and its Secret's."
  @spec ca_name() :: String.t()
  def ca_name, do: @ca_name

  @typedoc """
  The outcome of a command: `{:ok, report}` saying what was done, as parts, or `{:error, message}`
  saying why it was not: a sentence an operator can act on, or an `EhosPlatform.Failure` that holds
  it with what a program printed.
  """
  @type result :: {:ok, Report.t()} | {:error, Failure.message()}

  @registry "ghcr.io"
  @repository "ghcr.io/empoweredhouse/ehos"

  @doc """
  Installs, or upgrades, EHOS on an installation's server (`ehosctl install`), through the
  kubeconfig `ehosctl server tunnel` wrote in `~/.ehos/<name>` and its context `ehos-<name>`.

  The console's host is `ehos.<a-b-c-d>.sslip.io`, from the address the tunnel goes to, so no
  domain is needed: sslip.io answers every name under it with that address. The image is the
  published one, by digest, from GHCR. With `GHCR_TOKEN`, a classic token with `read:packages`
  alone, the pull credential is written from it and kept in the cluster, for EHOS's image and for
  the private images of applications. Without it, a credential the cluster already holds is kept,
  and with none there either, the images are pulled without a credential. Helm pulls a release's
  chart with the token, or without one. Without it, the chart is pulled once, and GHCR is asked for
  each image that is to be pulled without a credential (`EhosPlatform.Registry`), before anything
  changes: a package that GHCR refuses, as it does a private one, ends the install there.

  A server made before EHOS installed its own Traefik runs k3s's, and is switched, with
  `:switch_traefik` alone, since it takes the console and its applications down for a few minutes
  (eh-os D-117, [eh-os#823](https://github.com/EmpoweredHouse/eh-os/issues/823)); without it,
  nothing is changed. What could still refuse is decided first. Then, over SSH at the address the
  tunnel goes to, k3s's configuration is given a drop-in that disables its Traefik, and k3s
  restarted, which takes its Traefik, its CRDs and every Traefik route out; once the cluster says
  they are gone, EHOS's Traefik and the chart are installed as on any server. The SSH needs the
  state's passphrase and the key the server was made with, as the server's commands do.

  With public certificates (eh-os D-158), no CA is made for the console's host. Before the chart,
  acme-dns, the two Let's Encrypt account keys and the chart's two ACME issuers are made, or kept
  from an earlier run (`EhosPlatform.PublicCertificates`), and the seven DNS records the company
  makes are checked at its authoritative name servers (`EhosPlatform.DomainRecords`), once acme-dns
  answers on the server's port 53, as Let's Encrypt asks it; until it answers, the install ends
  there, and an installation that runs is warned instead. While a record
  is missing or wrong, the install ends there, with each record, what it is for and what the name
  servers answer: the company makes them, and runs the command again. Once each is right, the chart
  is installed with the ACME issuers and Let's Encrypt's roots, which `ca.crt` then holds. An
  installation that runs is upgraded whatever its records say, and warned of each that changed.
  One that runs under its own CA moves (eh-os#1301): the same two passes, then the console's
  certificate for the new host while the old host serves, and only once it is issued the switch,
  in `EhosPlatform.Move`'s order; until then nothing it serves, and no `ca.crt`, changes.
  `install.json` names the host once the chart serves it. An install under the installation's own
  CA removes what a move that was abandoned left (`EhosPlatform.Move.abandoned_removed/1`).

  Once the chart is installed, each PostgreSQL cluster whose pods do not run with the priority
  class it gives is restarted, one at a time (`restart_outdated_databases/1`): the console, or an
  instance's applications, are down until its new pod is ready.

  ## Options

    * `:digest` — the image's digest, `sha256:…`: the index CI published (required).
    * `:source` — what is installed, an `EhosPlatform.Source` (required).
    * `:name` and `:home` — the installation, as for `EhosPlatform.Server`. Default to `trial` and
      `~/.ehos`.
    * `:host` — the console's host, instead of the one the tunnel's address gives.
    * `:sign_in` — how long a sign-in to an application lasts (eh-os D-113): a map of
      `"absolute"` and `"idle"`, each in hours or days (`"30d"`), written into the chart's
      `governance.signIn`. A key left out is the chart's default; none, both are (12h and 1h).
    * `:four_eyes` — whether a promotion to production needs a second person (eh-os D-105):
      `true` or `false`, written into the chart's `governance.promotion.fourEyes`. None leaves it
      to the chart: on before EHOS 0.14.0; from it, what the running EHOS has, off for a new
      installation and on where the chart cannot tell (eh-os D-128).
    * `:mail` — the SMTP server EHOS sends mail through (eh-os D-36): a map of `"from"` and
      `"smtp"`, itself of `"host"`, `"port"` and, when it authenticates, `"username"`, written into
      the chart's `governance.mail`. None: EHOS sends no mail. TLS stays on and verified.
    * `:smtp_password` — the SMTP user's password, written into the Secret `#{@smtp_secret}` the
      chart reads it from. Without it, the one the cluster holds is kept; a `:mail` with a
      `"username"` and neither is refused before anything changes.
    * `:github_app` — the installation's GitHub App (eh-os D-222): a map of `"client_id"`,
      written into the chart's `governance.github.app.clientId`, and, for a new client secret,
      `"client_secret"`, written into the Secret `#{@github_app_secret}` under
      `#{@github_app_key}` before the chart. Without `"client_secret"`, the Secret the cluster
      holds is kept, and an installation with none is refused before anything changes. With
      `"owner"`, the GitHub organization that owns the app, written into the chart's
      `governance.github.app.owner`, whose images the chart then allows in every environment
      (eh-os D-237); refused before anything changes when it is not an organization's name. None:
      no app, as the chart's default.
    * `:installed` — what is installed, as `installed/1` reads it back: a map of `version`,
      `image` and `chart`, written into the Helm release's values (eh-os D-92). None writes none.
    * `:server_command` — required: how the operator runs the server's commands, for the sentences
      that name them. `ehosctl` gives `ehosctl server`. A call without it raises a `KeyError`.
    * `:name_option` — required, as for `EhosPlatform.Server`: the option that names the
      installation in a command those sentences suggest.
    * `:name_in_commands` — as for `EhosPlatform.Server`: whether such a command names the
      installation. Defaults to false.
    * `:release_option` — as for `EhosPlatform.Server`: the option of the server's `up` that names
      an EHOS release (`--version` for `ehosctl`). None: the sentences name the release in words.
    * `:token` — the pull credential's token. Defaults to `GHCR_TOKEN`. None keeps the credential
      the cluster holds, or installs without one, above.
    * `:registry` — the `EhosPlatform.Registry` asked, without a token, whether EHOS's images can
      be pulled. Defaults to `EhosPlatform.RegistryImpl`.
    * `:username` — the GitHub user the token belongs to. Defaults to `GHCR_USERNAME`, or the
      GitHub CLI's user.
    * `:switch_traefik` — `true` to switch a server that runs k3s's Traefik, above.
    * `:public_certificates` — `true` to install with certificates from Let's Encrypt (eh-os
      D-158), at a `:host` of the company's own on a server `up` opened port 53 on, below. An
      installation that has them keeps them whether it is given or not; one that runs under its
      own CA moves to them, and to the host, in `EhosPlatform.Move`'s order.
    * `:skip_port_53_check` — `true` goes on when acme-dns does not answer on the server's port 53
      from this machine, with a warning instead of a refusal: for a network that answers DNS
      itself (ehos-tools#891), from which the answer proves nothing. Defaults to false.
    * `:allowed_domains` — the company's domains under which a person may map an application's
      entry (eh-os D-155), written into the chart's `environments.domains.allowed`, each checked
      by `EhosPlatform.AllowedDomains.check/2`, and refused, before anything changes, on an
      installation without public certificates. None leaves it to the chart, which allows none.
    * `:allowed_image_prefixes` — the prefixes of the company's own registries a pod in an
      environment may also pull its image from (eh-os D-55), such as `ghcr.io/client-org/`, each
      checked by `EhosPlatform.ImagePrefixes.check/1` before anything changes. The chart's
      `environments.allowedImagePrefixes` is EHOS's own, `EhosPlatform.ImagePrefixes.ehos/0`,
      then these. None allows EHOS's own alone.
    * `:ingress_uncapped` — the IPv4 addresses or ranges, of /8 or narrower, outside the bounds
      of Traefik's connections (eh-os D-229), such as a proxy in front of EHOS. Refused, before
      anything changes, for an address that is not IPv4 or a range that holds a pod's address,
      and on a cluster that does not say its pods' ranges. None keeps those Traefik's release
      passes; `[]` removes them.
    * `:external_databases` and `:external_under_development` — the databases outside the
      installation (eh-os D-170, T-29) and whether the chart takes them, written into the chart's
      `dataResources.external` and `dataResources.externalUnderDevelopment`, as `installed/1`
      reads them back. None writes none, which leaves the chart's: no database, and, in EHOS
      0.30.0 and 0.31.0, the list refused.
    * `:second_factor_key_secret` — the name of the installation's own Secret that holds the
      2FA key (eh-os D-257), written into the chart's
      `governance.secondFactorKey.existingSecret`, as `installed/1` reads it back. None, or `nil`,
      leaves it to the chart, which makes a Secret of its own and keeps it. A caller that leaves
      the option out is warned through `:progress` when EHOS then reads another key from another
      Secret than before; one that gives it, `nil` included, asked for that Secret.
    * `:own_secrets` — the installation's other own Secrets and the ids of OpenBao's keys, as
      `installed/1` reads them back (`t:own_secrets/0`), each written into the chart's value of
      that name. The chart makes a Secret, or uses its own id, for each one that is not there.
      A value that is `:unreadable`, here or in `:second_factor_key_secret`, is refused before
      anything changes.
    * `:secrets_written` — a function that writes the caller's own Secrets for this install, such
      as a database's managing role, `:ok` or `{:error, message}`. It runs with the SMTP password
      and the GitHub App's secret this run was given, after the last read of `:expected_mark`
      before the cluster changes, so a refusal there leaves none written. The read just before
      `helm upgrade` comes seconds later, and a refusal there leaves them. None writes none.
    * `:expected_mark` — the release's mark (`t:mark/0`) the caller read with `installed/1` and
      chose the other options from, such as the settings it keeps. Just before `helm upgrade`
      installs the chart, after the prerequisites and, in a move, the console's certificate, the
      history is read again, and a release another command changed since is refused, so that its
      change is not written over; also before a new host is named in the cluster. What came
      before is not undone. A change that starts after the last read is not seen: Helm has no
      compare-and-set. None: no check.
    * `:held` — a function that answers `:ok` while the caller still holds the installation's
      Lease (`EhosPlatform.InstallLease`, ehos-tools T-58), or `{:error, message}` once it lost
      it. It is asked before each step that changes the cluster: the pull credential, for
      `local` the end of a change that stopped, on each run the restart of what passed its progress
      deadline, the removal of an earlier Service, the Traefik switch, the prerequisites, the installation's authority,
      the public certificates' accounts, the Secrets' write, the cluster's name, the console's
      certificate, Helm, the removal of the installation's CA, and the restarts, again before each
      PostgreSQL cluster's restart, the governance plane's restart and the removal of the
      restart's marks; in a move, also before the console's `Certificate` for the new host is
      applied and deleted.
      A refusal there names the step it came before. None: nothing is asked.
    * `:dns` and `:certificate_log` — the `EhosPlatform.Dns` and `EhosPlatform.CertificateLog`
      the company's records are checked through, `EhosPlatform.DnsImpl` and
      `EhosPlatform.CertificateLogImpl` unless given.
    * `:passphrase` and `:ssh_key` — for the switch, as for `EhosPlatform.Server`. The passphrase
      defaults to `EHOS_STATE_PASSPHRASE`, the key to the one `EhosPlatform.Server.up/1` recorded,
      else `~/.ssh/ehos_oci`.
    * `:progress`, `:runner`, `:env` and `:clock` — as for `EhosPlatform.Server`.

  ## The installation `local`

  The installation named `local` is a k3d cluster on this computer (eh-os D-268), which
  `ehosctl local` makes, with its kubeconfig in `~/.ehos/local` and its context `ehos-local`, as
  for a server. Three options are for it alone, refused for every other name, and it is refused
  without each of them:

    * `:localhost` — `true`: the console's host is `#{@local_host}`, which `:host` refuses.
    * `:local_registry` — the prefix of the cluster's own registry, such as
      `k3d-ehos-local-registry.localhost:5111/`: a host under `localhost`, its port and no path,
      which `:allowed_image_prefixes` refuses. The chart allows EHOS's own prefix and this one,
      and no other.
    * `:license_server_url` — `""`, the empty address of the license server, written into the
      chart's `governance.license.serverUrl`, so EHOS makes no call to one (eh-os D-212).

  It may also take `:unchecked`, refused for every other name, as a failed revision below says,
  and `:history`, refused for every other name too: the release's history as `what_runs/1` gave
  it under the Lease the caller holds for this run, which is then not read again. The caller
  gives none read before it held the Lease: `server/1` cannot tell one from the other.

  It also needs `:held`, since it ends a change that stopped, and `:installed`, with the version
  of the release. It takes none of `:host`, `:token`, `:username`, `:allowed_image_prefixes`,
  `:public_certificates` and `:expected_mark`: its Lease keeps other commands out. For `local`:

    * no pull credential is read, written or given to the chart, and `GHCR_TOKEN` is not read:
      EHOS's images are public, and the person's own are in the cluster's registry;
    * a last revision that Helm left `pending-install`, `pending-upgrade` or `pending-rollback`
      is ended, after the checks, the chart's pull and GHCR's answers, and before anything else
      changes, by a rollback to that same revision, not to the deployed one, whose older EHOS
      could fail on a database the newer one migrated: Helm writes a new revision from its
      manifest and marks that one deployed. Where the deployed revision's release is later than
      the pending one's and than that of each revision between, it is ended by a rollback to the
      deployed one instead, so that no older EHOS starts. Where no revision was ever deployed and no
      Deployment of EHOS is there (`installed/1`'s `:applied` is `false`), it is uninstalled
      instead, waiting until what its objects own is deleted, since no EHOS ran on its database;
      the chart keeps that database and OpenBao's volume through an uninstall.
      A pending revision whose `:seal` is not `nil` is refused: a rollback could give OpenBao a
      key that its data is not under. So is one that Helm started up to 32 minutes before,
      or at a time it does not give: a run stopped with Ctrl-C leaves its Helm running for up to
      10 minutes for each of the chart's hooks before and after the release and its wait, and its
      Lease free after 2;
    * a failed last revision is installed over, unless a revision since the deployed one gave
      OpenBao another key (`installed/1`'s `:failed_seal`), which is refused. So are revisions
      since it that were not read, `installed/1`'s `:unchecked`, unless the caller asked the
      person and gives their numbers, in that order, as `:unchecked`, which only `local` takes;
    * a release older than the last revision's, where that one is pending or failed, is refused
      before anything changes, as is one where the last revision's release cannot be told: its
      EHOS may have migrated the database. A pending revision that is uninstalled has no such
      rule, since nothing ran on its database;
    * a failure to reach the cluster says to start it with `<server_command> start`, not to open
      a tunnel: for `local`, `:server_command` names the commands of the cluster on this
      computer, such as `ehosctl local`.

  A server is left as it is: a stopped change refuses `ehosctl install`, which says how to end it.

  On each run, for a server and for `local`, each Deployment in `ehos-system` that passed its
  progress deadline is restarted before the chart is installed, also where an operator, or an
  earlier run whose restart failed, ended a stopped change: its pods may have waited for what that
  change had not yet applied, and Helm's wait would read the old deadline as a failure, where it
  waits for the new rollout.
  """
  @spec server(keyword()) :: result()
  def server(opts) do
    # Install waits, and asks for no address.
    Server.check_options!(opts, [:sleep])
    # Before anything is read or run, as `Server.check_options!/2` refuses.
    _source = required!(opts, :source)
    name = Keyword.get(opts, :name, "trial")

    cond do
      not Server.valid_name?(name) -> {:error, Server.name_rule()}
      refusal = local_refusal(name, opts) -> {:error, refusal}
      true -> install_server(name, opts)
    end
  end

  # eh-os D-268: the options of `local`, a cluster on this computer, are refused for any other
  # installation, and `local` is refused without them and with those of a server that would take
  # their place. So `ehosctl install`, which gives none of them, installs no `local`, and a server
  # never gets them. `local` holds its Lease while it runs (ehos-tools T-58), and asks for the
  # release it installs, which it compares with a change that stopped.
  defp local_refusal(@local, opts) do
    missing = Enum.find(@local_options ++ [:held, :installed], &(Keyword.get(opts, &1) == nil))
    taken = Enum.find(@server_options, &(Keyword.get(opts, &1) not in [nil, false]))
    registry = Keyword.get(opts, :local_registry)

    cond do
      missing ->
        "The installation local needs #{missing}. Nothing was changed"

      taken ->
        "The installation local takes no #{taken}: the cluster on this computer has its own " <>
          "settings, and its Lease keeps other commands out. Nothing was changed"

      Keyword.get(opts, :localhost) != true ->
        "localhost takes only true, for the console at #{@local_host}. Nothing was changed"

      not local_registry?(registry) ->
        "#{inspect(registry)} is not the prefix of a registry on this computer: a host under " <>
          "localhost, its port and a slash, with no path. Nothing was changed"

      Keyword.get(opts, :license_server_url) != "" ->
        "license_server_url takes only the empty address, \"\", for which EHOS makes no call " <>
          "to a license server. Nothing was changed"

      not match?({:ok, _version}, wanted_version(opts)) ->
        "The installation local needs installed, with the version of the release it installs. " <>
          "Nothing was changed"

      true ->
        nil
    end
  end

  defp local_refusal(_name, opts) do
    case Enum.find(@local_options ++ @local_choices, &(Keyword.get(opts, &1) != nil)) do
      nil ->
        nil

      option ->
        "#{option} is only for the installation local, the cluster on this computer. " <>
          "Nothing was changed"
    end
  end

  defp local_registry?(registry) when is_binary(registry) do
    case Regex.named_captures(@local_registry, registry) do
      %{"port" => port} -> String.to_integer(port) <= 65_535
      nil -> false
    end
  end

  defp local_registry?(_other), do: false

  defp wanted_version(opts) do
    case Keyword.get(opts, :installed) do
      %{"version" => version} when is_binary(version) -> Version.parse(version)
      _none -> :error
    end
  end

  defp install_server(name, opts) do
    dir = opts |> Keyword.get(:home, "~/.ehos") |> Env.expand(opts) |> Path.join(name)
    runner = Keyword.get(opts, :runner, CommandRunnerImpl)
    progress = Keyword.get(opts, :progress, &quiet/1)
    server_command = required!(opts, :server_command)

    # Required before anything changes, though only a sentence that names the installation reads it.
    _name_option = required!(opts, :name_option)
    tunnel = tunnel_command(opts)
    ca_file = Path.join(dir, "ca.crt")

    allowed_domains = Keyword.get(opts, :allowed_domains)

    with {:ok, digest} <- digest(Keyword.get(opts, :digest)),
         # Refused before anything changes, not when the chart is pulled after the prerequisites.
         :ok <- ehos_chart(Keyword.fetch!(opts, :source)),
         {:ok, uncapped_given} <- uncapped_given(Keyword.get(opts, :ingress_uncapped)),
         :ok <- ImagePrefixes.check(Keyword.get(opts, :allowed_image_prefixes) || []),
         :ok <- own_secrets_read(opts),
         :ok <- traefik_serves(Keyword.get(opts, :installed)),
         {:ok, kubeconfig} <- kubeconfig(dir, tunnel, local_path?(opts)),
         {:ok, host} <- console_host(opts, dir, tunnel),
         :ok <- AllowedDomains.check(allowed_domains || [], host),
         target = %__MODULE__{
           context: "ehos-#{name}",
           host: host,
           source: Keyword.get(opts, :source),
           kubeconfig: kubeconfig,
           runner: runner,
           progress: progress,
           clock: Keyword.get(opts, :clock, ClockImpl),
           server_command: server_command,
           local?: name == @local
         },
         :ok <- reachable(target, opts),
         {:ok, uncapped} <- ingress_uncapped(target, uncapped_given),
         target = %{target | ingress_uncapped: uncapped},
         # eh-os#823: what refuses is decided before k3s's Traefik is switched out, which takes
         # the console down until the chart is installed again.
         {:ok, switch} <- traefik_switch(target, dir, opts),
         {:ok, public} <- public_certificates(target, dir, opts),
         :ok <- allowed_with(allowed_domains, public),
         # ehos-tools#1700: a move that stops after Helm says what only the move run says.
         opts = Keyword.put(opts, :moved_notice, moved_notice(public, host, ca_file, opts)),
         {:ok, smtp_password} <- smtp_password(target, opts),
         {:ok, github_app} <- github_app(target, Keyword.get(opts, :github_app)),
         # eh-os D-268: decided with the rest, before anything changes.
         {:ok, stopped} <- stopped_change(name, opts),
         {:ok, installation} <- Server.description(dir, name),
         # ehos-tools T-58: each step that changes the cluster first asks whether the Lease is held.
         :ok <- held(opts, "the pull credential"),
         {:ok, registry_auth, pull_held?, pull_new?} <- credential(name, target, public, opts),
         :ok <- untold(dir, :pull_credential, pull_new?),
         # After the chart's pull and GHCR's answers, which `local`'s credential only checks.
         :ok <- end_stopped(target, stopped, opts),
         # ehos-tools#2004: whatever ended a stopped change, this run, an operator or a run whose
         # restart failed after its rollback.
         :ok <- restart_past_deadline(target, opts),
         # ehos-tools#887: before anything pulls an image, which the earlier Service can stop.
         :ok <- held(opts, "the removal of an earlier Service"),
         :ok <- PublicCertificates.earlier_service_removed(target),
         :ok <- held(opts, "the Traefik switch"),
         :ok <- switch_server(target, switch, opts),
         :ok <- held(opts, "the prerequisites"),
         :ok <- prerequisites(target),
         # eh-os D-158: with public certificates, the installation's CA is not made for the
         # console's host.
         :ok <- held(opts, "the installation's authority"),
         :ok <- own_authority(target, public),
         chart_opts =
           [
             repository: @repository,
             digest: digest,
             # With public certificates, the roots the chart gives workloads are the package's own:
             # a move writes the operator's ca.crt only when it switches (eh-os#1301).
             ca_file: if(public, do: PublicCertificates.roots(), else: ca_file),
             allowed_image_prefixes:
               ImagePrefixes.with_ehos(Keyword.get(opts, :allowed_image_prefixes)) ++
                 List.wrap(Keyword.get(opts, :local_registry)),
             license_server_url: Keyword.get(opts, :license_server_url),
             pull_credential?: pull_held?,
             own_pull_credential?: pull_held?,
             installation: installation,
             installed: Keyword.get(opts, :installed),
             sign_in: Keyword.get(opts, :sign_in),
             four_eyes: Keyword.get(opts, :four_eyes),
             mail: Keyword.get(opts, :mail),
             github_app: github_app_client_id(Keyword.get(opts, :github_app)),
             github_app_owner: github_app_owner(Keyword.get(opts, :github_app)),
             second_factor_key_secret: Keyword.get(opts, :second_factor_key_secret),
             own_secrets: Keyword.get(opts, :own_secrets),
             registry_auth: registry_auth,
             public_certificates: if(public, do: []),
             allowed_domains: allowed_domains,
             external_databases: Keyword.get(opts, :external_databases),
             external_under_development: Keyword.get(opts, :external_under_development)
           ] ++ mark_options(opts) ++ Keyword.take(opts, [:held]),
         {:ok, records} <- domain_records(target, public, chart_opts, opts),
         # What runs is recorded as soon as the chart serves the host, before a move removes
         # the installation's CA and waits for the addresses: a run stopped then leaves the
         # record naming the host that answers.
         record = fn -> recorded(dir, digest, host) end,
         # Written after the last read of the release before the cluster changes: refused later,
         # they would be left beside another command's release.
         written = fn -> held_written(target, smtp_password, github_app, opts) end,
         keys_before = keys(target),
         switched =
           switch(
             target,
             public,
             ca_file,
             with_records(chart_opts, records),
             {record, written},
             opts
           ),
         # Whatever the switch answered: Helm makes the Secrets of the keys before its wait, which
         # can fail after it.
         keys_after = keys(target),
         seal = dir |> read_untold() |> seal_change(keys_before.openbao, keys_after.openbao),
         :ok <- untold(dir, :openbao_key, seal == :new),
         :ok <- untold(dir, :openbao_key_unread, seal == :unread),
         :ok <- seal_untold(target, seal, keys_after.openbao, recovery_kit(opts)),
         second_factor =
           second_factor_change(
             keys_before.second_factor,
             keys_after.second_factor,
             second_factor_given(opts)
           ),
         :ok <- untold(dir, :second_factor_key, second_factor not in [:kept, :none]),
         :ok <- second_factor_replaced(target, second_factor, recovery_kit(opts)),
         {:ok, waiting} <- switched,
         # After what runs is recorded: a restart that fails leaves the record true, and the
         # Secret marked, so the next run restarts the plane again. The databases first, so the
         # plane restarts against a database that is up.
         :ok <- held(opts, "the restarts"),
         :ok <- restart_outdated_databases(target, Keyword.take(opts, [:held, :moved_notice])),
         :ok <-
           restart_for_secrets(
             target,
             [{@smtp_secret, smtp_password}, {@github_app_secret, github_app}],
             opts
           ),
         {:ok, untold} <- told(dir, seal, second_factor) do
      moved(target, public, ca_file)
      waiting_addresses(target, waiting)

      secrets =
        installed_secrets(
          public,
          ca_file,
          {smtp_password, github_app},
          {pull_held?, :pull_credential in untold}
        ) ++
          seal_secret(keys_after.openbao, :openbao_key in untold) ++
          second_factor_secret(second_factor, keys_after, :second_factor_key in untold)

      {:ok, %{running(host, digest, public, opts) | secrets: secrets}}
    end
  end

  # What an installation keeps that a person must know of (ehos-tools T-30): the pull credential,
  # when the cluster holds one, new when this run wrote another token, and what the cluster keeps,
  # which gives no warning.
  defp installed_secrets(public, ca_file, {smtp_password, github_app}, {pull_held?, pull_new?}) do
    pull_place = "#{@namespace}/#{@pull_credential}"

    if(pull_held?,
      do: [%Secret{kind: :pull_credential, place: pull_place, new?: pull_new?}],
      else: []
    ) ++
      if(smtp_password == :none,
        do: [],
        else: [%Secret{kind: :smtp_password, place: "#{@namespace}/#{@smtp_secret}"}]
      ) ++
      if(github_app == :none,
        do: [],
        else: [
          %Secret{kind: :github_app_client_secret, place: "#{@namespace}/#{@github_app_secret}"}
        ]
      ) ++
      authority_secrets(public) ++
      [
        %Secret{kind: :console_tls_key, place: "#{@namespace}/#{console_tls_secret(public)}"},
        %Secret{kind: :ca_certificate, place: ca_file}
      ]
  end

  defp authority_secrets(nil),
    do: [%Secret{kind: :ca_key, place: "#{@cert_manager_namespace}/#{@ca_name}"}]

  defp authority_secrets(_public),
    do:
      Enum.map(PublicCertificates.account_secrets(), fn {kind, place} ->
        %Secret{kind: kind, place: place}
      end)

  defp console_tls_secret(nil), do: @tls_secret
  defp console_tls_secret(_public), do: @public_tls_secret

  # OpenBao's key, as the chart left it: new when its Secret appeared or its keys changed, compared
  # by a hash of its uid and data, not by its resourceVersion, which a new chart's labels change.
  # Not said when it cannot be read after the chart, which installed EHOS all the same.
  defp seal_secret({name, hash}, new?) when is_binary(hash),
    do: [%Secret{kind: :openbao_key, place: "#{@namespace}/#{name}", new?: new?}]

  defp seal_secret(_unread, _new?), do: []

  # What the run did to OpenBao's key: `:unread` when it cannot be read after the chart, and
  # `:unsure` when it was not read before, or by the last run, so that nobody can tell if it is
  # new. A key that an earlier run made, and that no run reported yet, is new all the same.
  defp seal_change(_untold, _before, :unread), do: :unread
  defp seal_change(_untold, _before, {_name, nil}), do: :none
  defp seal_change(untold, :unread, _after), do: unsure(untold)

  defp seal_change(untold, {_name, hash}, {_name_after, hash}),
    do: if("openbao_key_unread" in untold, do: unsure(untold), else: :kept)

  defp seal_change(_untold, _before, _after), do: :new

  defp unsure(untold), do: if("openbao_key" in untold, do: :new, else: :unsure)

  # ehos-tools#1869: said at once, as `second_factor_replaced/3` is, since a run that fails after
  # the chart gives no report.
  defp seal_untold(target, :unread, _after, recovery_kit) do
    target.progress.(
      {:warning, "ehosctl could not read OpenBao's key, so it does not say where the key is.",
       "The Helm release ehos names the Secret of the key in secrets.seal.existingSecret. If that value is empty, the Secret is #{@namespace}/#{@openbao_seal}. " <>
         "Read that value before you copy a key by hand. #{recovery_kit} reads the key again, and writes it in the recovery kit."}
    )

    :ok
  end

  defp seal_untold(target, :unsure, {name, _hash}, recovery_kit) do
    target.progress.(
      {:warning,
       "ehosctl cannot tell if OpenBao's key in #{@namespace}/#{name} is new, because it could not read the key before.",
       "Without this key, nobody can read the secret values in OpenBao or in its snapshots. " <>
         "Make sure that your recovery kit holds it. If you are not sure, write a new recovery kit with #{recovery_kit}."}
    )

    :ok
  end

  defp seal_untold(_target, _change, _after, _recovery_kit), do: :ok

  # With the installation's name: without it, ehosctl can take another installation, whose kit
  # does not hold the key.
  defp recovery_kit(opts),
    do:
      "`ehosctl server recovery-kit --installation #{EhosPlatform.Shell.word(Keyword.get(opts, :name, "trial"))}`"

  # What the run did to the 2FA key (eh-os D-257), by a hash of the key alone: the
  # same key under another Secret's name is no change. `{:replaced, from, to}` when EHOS now reads
  # another key from another Secret, `:unread` when that cannot be told after the chart, and
  # `:none` for an EHOS that has no such key, one before 0.48.0.
  #
  # A Secret the caller asked for, `given`, replaced none: `from` is the last revision's, which
  # may have failed, and then the run puts back the key EHOS had.
  defp second_factor_change(_before, :unread, _given), do: :unread
  defp second_factor_change(_before, {_name, nil}, _given), do: :none
  defp second_factor_change({_name, hash}, {_name_after, hash}, _given), do: :kept

  defp second_factor_change({from, before}, {to, _hash}, given)
       when from != to and before != nil and to != given,
       do: {:replaced, from, to}

  defp second_factor_change(_before, _after, _given), do: :new

  # The Secret the caller asked for: `nil` in the option is the chart's own, and `:none` is a caller
  # that said nothing, which may not know that it drops a name.
  defp second_factor_given(opts) do
    case Keyword.fetch(opts, :second_factor_key_secret) do
      {:ok, name} -> name || @second_factor_key
      :error -> :none
    end
  end

  # Said at once, not in the report: a run that fails after the chart gives no report, and the
  # next one no longer sees the first Secret's name.
  defp second_factor_replaced(target, {:replaced, from, to}, recovery_kit) do
    target.progress.(
      {:warning,
       "EHOS now reads the 2FA key from #{@namespace}/#{to}, not from #{@namespace}/#{from}.",
       "The two keys are different. EHOS refuses each code from an app that a person added with the first key. " <>
         "To use the first key again, make the Helm release ehos name the first Secret, in governance.secondFactorKey.existingSecret. " <>
         "If you keep the new key, write a new recovery kit with #{recovery_kit}, and give it to the company that owns the installation."}
    )

    :ok
  end

  defp second_factor_replaced(_target, _change, _recovery_kit), do: :ok

  # A key that replaced another is not reported as one to store, since the person may go back to
  # the first: the warning above says both, and the next run reports the key as new.
  defp second_factor_secret(change, %{second_factor: {name, _hash}}, new?)
       when change in [:new, :kept],
       do: [%Secret{kind: :second_factor_key, place: "#{@namespace}/#{name}", new?: new?}]

  defp second_factor_secret(_change, _keys, _new?), do: []

  # How long kubectl waits for the API server on a read.
  @request_timeout "--request-timeout=10s"

  # ehos-tools#1850: how long Helm gets for one read of a cluster. Helm itself limits only the TLS
  # handshake, to 10 seconds, and then waits for a server that never answers. A read of the history
  # gets each revision's whole Secret, up to 1 MB for each of the 10 that Helm keeps: a minute is
  # enough for that at 1.5 Mbit/s.
  @helm_read_timeout 60_000

  # And for one download of a chart from its registry, which no cluster is part of. A chart is less
  # than 1 MB, but the registry signs Helm in and redirects it first, through a proxy at some
  # companies: 5 minutes, which is also what Helm itself waits by default for a slow operation.
  @helm_pull_timeout 300_000

  # ehos-tools T-30: a secret this run made new stays new, in `secrets-untold.json` beside the
  # installation's other files, until a run reports it, so a run that fails after the chart made
  # one of the keys, or after the pull credential was written, still warns on the next. The file
  # names kinds alone, never a value.
  @untold "secrets-untold.json"

  defp untold(_dir, _kind, false), do: :ok

  defp untold(dir, kind, true) do
    kinds = Enum.uniq(read_untold(dir) ++ [Atom.to_string(kind)])
    write_file(Path.join(dir, @untold), Jason.encode_to_iodata!(kinds))
  end

  # The kinds a run made new and no run reported yet, the file removed, since this run reports
  # them, all but OpenBao's key when it could not read it, and a 2FA key it could not
  # read, or that replaced another, which stay for the next run: that one may then warn of a 2FA key
  # that did not change.
  # sobelow_skip ["Traversal.FileModule"]
  defp told(dir, seal, second_factor) do
    kinds = read_untold(dir)

    # A file left behind only makes the next run warn again: EHOS is installed all the same.
    _removed = File.rm(Path.join(dir, @untold))
    _kept = untold(dir, :openbao_key, seal == :unread and "openbao_key" in kinds)
    _kept = untold(dir, :openbao_key_unread, seal == :unread)
    _kept = untold(dir, :second_factor_key, second_factor not in [:new, :kept, :none])
    {:ok, Enum.flat_map(kinds, &known_kind/1)}
  end

  # Whether a run left the 2FA key untold, which this call reports: the other kinds
  # stay for the next `server/1`.
  defp told_second_factor?(dir) do
    {told, left} = dir |> read_untold() |> Enum.split_with(&(&1 == "second_factor_key"))

    # As in `told/2`: a file that cannot be written only makes the next run warn again.
    if told != [], do: write_file(Path.join(dir, @untold), Jason.encode_to_iodata!(left))
    told != []
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp read_untold(dir) do
    with {:ok, contents} <- File.read(Path.join(dir, @untold)),
         {:ok, kinds} when is_list(kinds) <- Jason.decode(contents) do
      Enum.filter(kinds, &is_binary/1)
    else
      _none -> []
    end
  end

  defp known_kind("pull_credential"), do: [:pull_credential]
  defp known_kind("openbao_key"), do: [:openbao_key]
  defp known_kind("second_factor_key"), do: [:second_factor_key]
  defp known_kind(_other), do: []

  # The keys whose loss nobody can undo, each as `{name, hash}` of the Secret that holds it, the
  # hash nil when the cluster holds none, or `:unread` when kubectl or Helm could not say. A hash
  # is computed in memory and never kept. Never fails the run.
  defp keys(target) do
    values = release_values(target)

    %{
      openbao:
        key_read(
          target,
          values,
          ["secrets", "seal", "existingSecret"],
          @openbao_seal,
          &seal_hash/1
        ),
      second_factor:
        key_read(
          target,
          values,
          ["governance", "secondFactorKey", "existingSecret"],
          @second_factor_key,
          &second_factor_hash/1
        )
    }
  end

  # The Secret that the release's value at `path` names, else `default`, the one the chart makes.
  # Not `default` when the values could not be read: the installation may name another, and the
  # wrong key would then be the one to store (ehos-tools#1869).
  defp key_read(_target, :unread, _path, _default, _hash), do: :unread

  defp key_read(target, {:ok, values}, path, default, hash) do
    case secret_name(at(values, path)) do
      :unreadable -> :unread
      name -> key_secret(target, name || default, hash)
    end
  end

  defp key_secret(target, name, hash) do
    args =
      kubectl_args(target, [
        "get",
        "secret",
        name,
        "-n",
        @namespace,
        "--ignore-not-found",
        # A tunnel that stops answering after the chart would otherwise hold the report for ever.
        @request_timeout,
        "-o",
        "json"
      ])

    case target.runner.run("kubectl", args) do
      {output, 0} -> {name, output |> object_in() |> hash.()}
      _failed -> :unread
    end
  end

  defp seal_hash({:ok, %{"metadata" => %{"uid" => uid}} = secret}) when is_binary(uid) do
    data = secret |> Map.get("data") |> Kernel.||(%{}) |> Enum.sort()
    :crypto.hash(:sha256, :erlang.term_to_binary({uid, data}))
  end

  defp seal_hash(_none), do: nil

  defp second_factor_hash({:ok, %{"data" => %{"second-factor-key" => key}}}) when is_binary(key),
    do: :crypto.hash(:sha256, key)

  defp second_factor_hash(_none), do: nil

  # The values the release runs with, the chart's defaults among them; none before a release is
  # installed.
  defp release_values(target) do
    kubeconfig = if target.kubeconfig, do: ["--kubeconfig", target.kubeconfig], else: []

    args =
      ["get", "values", "ehos", "--namespace", @namespace, "--all", "-o", "json"] ++
        ["--kube-context", target.context | kubeconfig]

    case helm_read(target.runner, args) do
      {output, 0} ->
        output |> last_json() |> values_or_unread()

      {output, status} when is_integer(status) ->
        if String.contains?(output, "release: not found"), do: {:ok, %{}}, else: :unread

      _not_run ->
        :unread
    end
  end

  defp values_or_unread({:ok, values}) when is_map(values), do: {:ok, values}
  defp values_or_unread({:ok, nil}), do: {:ok, %{}}
  defp values_or_unread(_other), do: :unread

  # eh-os D-158 (eh-os#1301): an installation under its own CA moves to public certificates in
  # `EhosPlatform.Move`'s order. Any other gives pods the host, writes what the operator trusts and
  # installs the chart; one with public certificates then removes an installation's CA a move
  # that stopped after the chart left behind. Returns the addresses still without a certificate.
  # A move changes what the cluster names before the chart: refused before that, when it can be.
  # The Secrets are written after the last read before the cluster changes: in a move, after its
  # certificate.
  defp switch(target, %{moving_from: _old} = public, ca_file, chart_opts, steps, opts) do
    with :ok <- unchanged_since(target, chart_opts),
         do: switched(target, public, ca_file, chart_opts, steps, opts)
  end

  defp switch(target, public, ca_file, chart_opts, {_record, written} = steps, opts) do
    with :ok <- unchanged_since(target, chart_opts),
         :ok <- written.(),
         do: switched(target, public, ca_file, chart_opts, steps, opts)
  end

  defp switched(
         target,
         %{moving_from: old} = public,
         ca_file,
         chart_opts,
         {record, written},
         opts
       ) do
    Move.run(
      target,
      [
        render: fn -> render(target, chart_opts) end,
        # What the operator trusts, and what runs, change only once the chart serves the new
        # host.
        chart: fn ->
          with :ok <- chart(target, chart_opts),
               :ok <- trust(target, public, ca_file),
               do: record.()
        end,
        moving_from: old,
        # The certificate can take minutes: read again before the cluster names the new host.
        checked: fn ->
          with :ok <- unchanged_since(target, chart_opts), do: written.()
        end,
        held: &held(opts, &1)
      ] ++ Keyword.take(opts, [:certificate_timeout, :addresses_timeout])
    )
  end

  defp switched(target, public, ca_file, chart_opts, {record, _written}, opts) do
    with :ok <- held(opts, "the cluster's name"),
         :ok <- name_in_cluster(target),
         :ok <- trust(target, public, ca_file),
         :ok <- chart(target, chart_opts),
         :ok <- record.(),
         :ok <- if(public, do: authority_removed(target, opts), else: :ok),
         do: {:ok, []}
  end

  # After Helm, which can wait for minutes: a run that lost the Lease meanwhile leaves the CA to the
  # run that holds it.
  defp authority_removed(target, opts) do
    with :ok <- held(opts, "the removal of the installation's CA"),
         do: Move.own_authority_removed(target)
  end

  # D-79: what runs, beside the installation's other files, so the next upgrade starts from it.
  defp recorded(dir, digest, host) do
    write_file(
      Path.join(dir, "install.json"),
      Jason.encode_to_iodata!(
        %{"digest" => digest, "host" => host, "repository" => @repository},
        pretty: true
      )
    )
  end

  # Under its own CA, what a move that was abandoned left is removed once the CA is there
  # (eh-os#1301).
  defp own_authority(target, nil) do
    with :ok <- certificate_authority(target), do: Move.abandoned_removed(target)
  end

  defp own_authority(_target, _public), do: :ok

  # Under its own CA at the host it is given, it keeps its host and its issuer: nobody signs in
  # again, but what a pipeline trusts changes all the same.
  defp moved(target, %{moving_from: host}, ca_file) when host == target.host do
    target.progress.(
      {:warning, "The CA of the installation no longer signs the console.",
       "Delete EHOSCTL_CA_PEM from each repository of an application, with the commands under " <>
         "Next. Give any other pipeline #{ca_file} as EHOSCTL_CA_FILE."}
    )
  end

  defp moved(target, %{moving_from: old}, ca_file) do
    target.progress.(
      {:warning, "EHOS moved from #{old} to #{target.host}.",
       "Each person must sign in again, and links to #{old} no longer open. Set the new " <>
         "address, and delete EHOSCTL_CA_PEM, in each repository of an application, with the " <>
         "commands under Next. Give any other pipeline the new EHOSCTL_URL, and #{ca_file} as " <>
         "EHOSCTL_CA_FILE."}
    )
  end

  defp moved(_target, _public, _ca_file), do: :ok

  # What `moved/3` and the Next commands say, for a move that stopped after Helm: the run again
  # finds the move done, and says none of it.
  defp moved_notice(%{moving_from: host}, host, ca_file, opts),
    do:
      "The CA of the installation no longer signs the console: delete EHOSCTL_CA_PEM from each " <>
        "repository of an application, with `#{ca_pem()}`, and give any other pipeline " <>
        "#{ca_file} as EHOSCTL_CA_FILE. `#{listed(opts)}` lists the repositories."

  defp moved_notice(%{moving_from: old}, host, ca_file, opts),
    do:
      "EHOS moved from #{old} to #{host}: each person must sign in again. In each repository " <>
        "of an application, run `gh variable set EHOSCTL_URL --repo OWNER/REPOSITORY --body " <>
        "https://#{host}` and `#{ca_pem()}`. `#{listed(opts)}` lists the repositories. Give " <>
        "any other pipeline the new EHOSCTL_URL, and #{ca_file} as EHOSCTL_CA_FILE."

  defp moved_notice(_public, _host, _ca_file, _opts), do: nil

  defp waiting_addresses(_target, []), do: :ok

  defp waiting_addresses(target, waiting) do
    target.progress.(
      {:warning, without_certificate(waiting),
       Enum.map_join(waiting, "\n", &"- #{&1}") <>
         "\ncert-manager continues to ask for each certificate."}
    )
  end

  defp without_certificate([_address]), do: "1 address does not have a certificate yet."

  defp without_certificate(waiting),
    do: "#{length(waiting)} addresses do not have a certificate yet."

  # What runs, and the commands to run next: invite a person, and, after a move, the variables of
  # each repository of an application. A word the person replaces is in capitals, which a shell
  # reads as a word: `<email>` would be a redirection.
  defp running(host, digest, public, opts) do
    %Report{
      outcome: "EHOS is running at https://#{host}.",
      values: [{"Image", "#{@repository}@#{digest}"} | trusted(public)],
      next: [command(opts, "invite EMAIL") | repositories(public, host, opts)]
    }
  end

  defp trusted(nil),
    do: [
      {"Certificate",
       "Signed by the CA of the installation. A browser and a pipeline trust it once given the " <>
         "CA file."}
    ]

  defp trusted(_public),
    do: [
      {"Certificate",
       "From Let's Encrypt, which browsers trust. The CA file holds its roots, for " <>
         "EHOSCTL_CA_FILE in a pipeline."}
    ]

  # The CI that ehos_app generates reads two variables of its repository: the address, which a
  # new host changes, and the CA, which a move to Let's Encrypt makes stale (ehos-tools#901). Only
  # a person who signed in can list the repositories that EHOS trusts, and the installer acts
  # without one: `trusts list` is ehosctl's own command, not the server's.
  defp repositories(%{moving_from: host}, host, opts), do: [ca_pem(), listed(opts)]

  defp repositories(%{moving_from: _old}, host, opts),
    do: [
      "gh variable set EHOSCTL_URL --repo OWNER/REPOSITORY --body https://#{host}",
      ca_pem(),
      listed(opts)
    ]

  defp repositories(_public, _host, _opts), do: []

  defp ca_pem, do: "gh variable delete EHOSCTL_CA_PEM --repo OWNER/REPOSITORY"
  defp listed(opts), do: "ehosctl trusts list --app APPLICATION#{named(opts)}"

  # eh-os D-155: only the ACME account certifies a domain of the company's own, so the chart refuses
  # allowed domains without public certificates; refused here before anything changes.
  defp allowed_with(domains, nil) when domains not in [nil, []],
    do:
      {:error,
       "Allowed domains need public certificates: Let's Encrypt issues the certificate of each " <>
         "mapped domain. Install with public certificates first, or give no allowed domain. " <>
         "Nothing was changed"}

  defp allowed_with(_domains, _public), do: :ok

  # What `chart/2` needs to check the release: the mark, and what a failed read's hint names.
  defp mark_options(opts) do
    if Keyword.has_key?(opts, :expected_mark),
      do:
        Keyword.take(opts, [
          :expected_mark,
          :name,
          :server_command,
          :name_option,
          :name_in_commands
        ]),
      else: []
  end

  defp held(opts, before) do
    case Keyword.get(opts, :held) do
      nil -> :ok
      held -> still_held(held.(), before, Keyword.get(opts, :moved_notice))
    end
  end

  defp still_held(:ok, _before, _notice), do: :ok

  defp still_held({:error, message}, before, notice),
    do: {:error, stopped(message, before, notice)}

  # ehos-tools#1700: after Helm, what did not run is named, and the error is marked applied, so
  # that the caller says how to finish it: the same install again does each of these steps.
  defp stopped(message, before, notice) do
    case left_after_helm(before) do
      nil ->
        "#{message} The install stopped before #{before}; what came before it stays."

      left ->
        Failure.applied(
          "#{message} Helm installed the chart, and the install stopped before #{before}. " <>
            "These steps did not run: #{left}. What came before them stays." <>
            if(notice, do: " #{notice}", else: "")
        )
    end
  end

  defp left_after_helm("the removal of the installation's CA"),
    do:
      "the removal of the installation's CA, its issuer and the old host's admission policy, " <>
        "and #{restarts_left()}"

  defp left_after_helm("the restarts"), do: restarts_left()
  defp left_after_helm("the restart of PostgreSQL " <> _cluster), do: restarts_left()

  defp left_after_helm("the governance plane's restart"),
    do:
      "the governance plane's restart, after which it reads the Secrets this install wrote, " <>
        "and the removal of the restart's marks"

  defp left_after_helm("the removal of the restart's marks"),
    do:
      "the removal of the restart's marks, so the next install restarts the governance plane again"

  defp left_after_helm(_before_helm), do: nil

  defp restarts_left,
    do:
      "the restarts this install needs, of each PostgreSQL whose pods do not match the chart " <>
        "and of the governance plane for the Secrets this install wrote"

  defp unchanged_since(target, opts) do
    case Keyword.fetch(opts, :expected_mark) do
      {:ok, expected} -> unchanged_since(target, expected, opts)
      :error -> :ok
    end
  end

  defp unchanged_since(target, expected, opts) do
    with {:ok, revisions} <- history(target.runner, on_release(target), opts) do
      if mark_of(revisions) == expected,
        do: :ok,
        else:
          {:error,
           "Another command installed, upgraded or removed EHOS on this server after this one " <>
             "read it, so this one did not install the chart over it. What this one wrote " <>
             "before stays, such as the prerequisites, and possibly the secrets it was given. " <>
             "After a switch from k3s's Traefik, the console is down until a command installs " <>
             "the chart. Run the command again, with the same secrets: it then keeps the " <>
             "settings the other command installed"}
    end
  end

  # eh-os D-158: whether the installation has public certificates, `{:ok, %{address: …}}` with the
  # server's address, or `{:ok, nil}`. One whose console's certificate is from the console's ACME
  # issuer keeps them, whether `:public_certificates` is given or not; one that runs under the
  # installation's own CA is refused them, since moving it changes every workload's issuer. A new
  # one gets them when asked, at a host of the company's own, on a server whose port 53 is open.
  defp public_certificates(target, dir, opts) do
    asked? = Keyword.get(opts, :public_certificates) == true

    with {:ok, issuer} <- console_issuer(target),
         do: public_for(issuer, asked?, target, dir, opts)
  end

  defp public_for(issued, asked?, target, dir, opts) do
    acme = PublicCertificates.console_issuer()
    host = target.host

    cond do
      match?({^acme, ^host}, issued) ->
        with {:ok, public} <- public_host(target, dir, opts),
             do: {:ok, Map.put(public, :running?, true)}

      match?({^acme, _host}, issued) ->
        {:error,
         "EHOS runs at #{elem(issued, 1)} with public certificates. It cannot move to " <>
           "#{host} yet: give --host #{elem(issued, 1)}. Nothing was changed"}

      asked? and match?({@ca_name, _old}, issued) ->
        with {:ok, public} <- public_host(target, dir, opts),
             :ok <- Move.refused(target),
             do: {:ok, Map.put(public, :moving_from, elem(issued, 1))}

      asked? and issued != nil ->
        {:error,
         "The console's certificate is issued by #{elem(issued, 0)}, which this installer did " <>
           "not make, so it cannot move the installation to public certificates. Nothing was " <>
           "changed"}

      asked? ->
        public_host(target, dir, opts)

      true ->
        {:ok, nil}
    end
  end

  defp public_host(target, dir, opts) do
    host = target.host
    address = address_in(dir)

    cond do
      String.ends_with?(host, ".sslip.io") ->
        {:error,
         "--public-certificates needs a host of your company's own, with --host: Let's Encrypt " <>
           "does not issue certificates for #{host}. Nothing was changed"}

      DomainRecords.registered_domain?(host) ->
        {:error,
         "#{host} is a registered domain: the cluster would then send every name of your " <>
           "company to the server. Give a host under it, such as ehos.#{host}. Nothing was changed"}

      address == nil ->
        {:error,
         "The server's address is unknown, and the DNS records name it: open the tunnel first " <>
           "(#{tunnel_command(opts)}). Nothing was changed"}

      not port_53_open?(dir) ->
        {:error,
         "Port 53 of the server is closed, and Let's Encrypt asks acme-dns there for the " <>
           "console's certificate: run #{suggested(opts, "up --public-certificates")} first. " <>
           "Nothing was changed"}

      true ->
        {:ok, %{address: address, running?: false}}
    end
  end

  # The server's modules open port 53 when `up` was given `--public-certificates` (eh-os D-158),
  # which it records with the module's other variables.
  # sobelow_skip ["Traversal.FileModule"]
  defp port_53_open?(dir) do
    with {:ok, contents} <- File.read(Path.join(dir, "server.tfvars.json")),
         {:ok, %{"public_certificates" => true}} <- Jason.decode(contents) do
      true
    else
      _closed -> false
    end
  end

  # The issuer of the console's Certificate and the host it is for, or nil when there is none: a new
  # installation.
  defp console_issuer(target) do
    case certificate_kind?(target) do
      {:ok, true} -> read_console_issuer(target)
      {:ok, false} -> {:ok, nil}
      error -> error
    end
  end

  # Under the installation's CA first: a move that stopped before the chart was installed with the
  # new host still runs under it (eh-os#1301).
  defp read_console_issuer(target) do
    case read_issuer(target, @tls_secret) do
      {:ok, nil} -> read_issuer(target, @public_tls_secret)
      result -> result
    end
  end

  defp read_issuer(target, certificate) do
    args =
      kubectl_args(target, [
        "get",
        "certificates.cert-manager.io",
        certificate,
        "-n",
        @namespace,
        "--ignore-not-found",
        "--request-timeout=10s",
        "-o",
        "jsonpath={.spec.issuerRef.name} {.spec.dnsNames[0]}"
      ])

    case target.runner.run("kubectl", args) do
      {output, 0} -> {:ok, issued(output)}
      result -> failure("kubectl", result)
    end
  end

  # A new server has no cert-manager yet, and so no kind Certificate to read: told apart by its CRD,
  # an object the API server answers for. kubectl's "no resource type" would say the same of a
  # running installation whose kind is not served yet, just after a restart.
  defp certificate_kind?(target) do
    with {:ok, name} <-
           read_value(target, [
             "get",
             "crd",
             "certificates.cert-manager.io",
             "--ignore-not-found",
             "--request-timeout=10s",
             "-o",
             "name"
           ]),
         do:
           {:ok,
            name == "customresourcedefinition.apiextensions.k8s.io/certificates.cert-manager.io"}
  end

  # The runner merges stderr into the output, and kubectl can warn before the value or after it:
  # the value is the last line of a name and a host, and none is a new installation.
  defp issued(output) do
    output
    |> String.split("\n", trim: true)
    |> Enum.reverse()
    |> Enum.find_value(fn line ->
      case Regex.run(~r/\A([a-z0-9][-a-z0-9.]*)(?: ([a-z0-9][-a-z0-9.]*))?\z/, line) do
        [_, issuer, host] -> {issuer, host}
        [_, issuer] -> {issuer, nil}
        nil -> nil
      end
    end)
  end

  # What environments and `ehosctl` trust for the console: the installation's CA, or, with public
  # certificates, Let's Encrypt's roots (eh-os D-158).
  # sobelow_skip ["Traversal.FileModule"]
  defp trust(target, nil, ca_file) do
    with {:ok, pem} <- ca_pem(target), do: write_file(ca_file, pem)
  end

  defp trust(_target, _public, ca_file),
    do: write_file(ca_file, File.read!(PublicCertificates.roots()))

  # eh-os D-158: acme-dns, the two accounts and their issuers, then the company's records, checked
  # at its authoritative name servers. The chart is installed only once each is right: until then
  # the records are said, with what to change, and nothing else is.
  #
  # The records' values go to the chart, `{:ok, values}`, so the governance plane checks the same
  # records each day and the console shows them (eh-os D-162); `{:ok, nil}` without public
  # certificates. While acme-dns or an account cannot be read, the release's own are kept, since
  # the chart is installed with no `--reuse-values`.
  defp domain_records(_target, nil, _chart_opts, _opts), do: {:ok, nil}

  defp domain_records(target, public, chart_opts, opts) do
    with :ok <- held(opts, "the public certificates' accounts"),
         do: accounted(target, public, chart_opts, opts)
  end

  defp accounted(target, public, chart_opts, opts) do
    case accounts(target, public, chart_opts) do
      {:ok, challenge, accounts} ->
        values = %{
          address: public.address,
          challenge: challenge,
          console_account: accounts.console,
          addresses_account: accounts.addresses
        }

        checked_values(target, public, values, opts)

      # An installation that runs is upgraded while acme-dns or Let's Encrypt does not answer: its
      # certificates are kept until they must be renewed, which needs both again.
      {:error, message} when public.running? ->
        {said, printed} = Failure.parts(message)

        target.progress.(
          {:warning,
           "acme-dns or a Let's Encrypt account is not ready, so the DNS records were not " <>
             "checked.",
           "The console's certificate cannot be renewed until it is. acme-dns may also have no " <>
             "Service on port 53 until its step succeeds: run this command again. " <>
             "`kubectl -n ehos-acme-dns get pods,services` and `kubectl get clusterissuers` " <>
             "say why: #{said}"}
        )

        for {tool, output} <- printed, do: target.progress.({:tool_output, tool, output})

        release_records(target)

      error ->
        error
    end
  end

  defp checked_values(target, public, values, opts) do
    with :ok <- port_53_answers(target, public, opts),
         :ok <- check_records(target, public, values, opts),
         do: {:ok, values}
  end

  @port_53_retry_ms 10_000

  # ehos-tools#827: `server.tfvars.json` says what `up` was given, not what the server's modules
  # did with it. Modules before EHOS 0.27.0 have no `public_certificates` variable, which OpenTofu
  # only warns of, and keep port 53 closed: asked before anything waits for Let's Encrypt.
  # On a server just made, kube-proxy's rule for port 53 may follow acme-dns's rollout by a few
  # seconds: one more question 10 seconds later, before a refusal (ehos-tools#874). A running
  # installation is warned at once.
  defp port_53_answers(target, public, opts) do
    ask = fn ->
      DomainRecords.acme_dns_answers(target.host, public.address, Keyword.take(opts, [:dns]))
    end

    case {ask.(), public.running?} do
      {{:error, _reason}, false} ->
        target.clock.sleep(@port_53_retry_ms)
        port_53(ask.(), target, public, opts)

      {answer, _running?} ->
        port_53(answer, target, public, opts)
    end
  end

  defp port_53(:ok, _target, _public, _opts), do: :ok

  defp port_53({:error, reason}, target, %{running?: true} = public, opts) do
    target.progress.(
      {:warning,
       "acme-dns on the server, #{public.address}, does not answer on port 53 from this " <>
         "machine (#{reason}).",
       "If Let's Encrypt cannot reach it either, the console's certificate is not renewed. " <>
         "Make sure that the firewall of the server lets DNS in over UDP and TCP." <>
         port_53_local(local_network?(opts), target, public)}
    )

    :ok
  end

  defp port_53({:error, reason}, target, public, opts) do
    if Keyword.get(opts, :skip_port_53_check, false) do
      target.progress.(
        {:warning,
         "acme-dns on the server, #{public.address}, does not answer on port 53 from this " <>
           "machine (#{reason}).",
         "The install goes on, since the check is skipped. If Let's Encrypt cannot reach it " <>
           "either, the console gets no certificate." <>
           port_53_how(local_network?(opts), target, public)}
      )

      :ok
    else
      {:error,
       "acme-dns on the server, #{public.address}, does not answer on port 53 from this " <>
         "machine (#{reason}). Let's Encrypt asks acme-dns there for the console's " <>
         "certificate." <> port_53_cause(target, public, opts) <> " " <> unchanged(public)}
    end
  end

  # ehos-tools#891: a network that answers DNS itself, for any address, gives the parent zone's
  # SOA in place of acme-dns's. The server's release can still be the cause: `server.tfvars.json`
  # records the flag that modules before 0.27.0 ignored.
  defp port_53_cause(target, public, opts) do
    if local_network?(opts) do
      port_53_local(true, target, public) <>
        old_release(opts) <>
        " If port 53 of the server is open, run this command again from another network, such " <>
        "as a phone's hotspot, or with --skip-port-53-check."
    else
      old_release(opts) <> " " <> port_53_dig(target, public)
    end
  end

  defp old_release(opts) do
    " A server that an EHOS release before 0.27.0 made keeps port 53 closed, also with " <>
      "--public-certificates. Run " <>
      suggested(opts, "up --public-certificates" <> release(opts)) <>
      release_in_words(opts) <>
      ", then run this command again. A firewall that was added in " <>
      "the cloud of the server can also keep port 53 closed."
  end

  # What a warning adds: why this machine cannot tell, or how to check by hand.
  defp port_53_how(true, target, public), do: port_53_local(true, target, public)
  defp port_53_how(false, target, public), do: " " <> port_53_dig(target, public)

  defp port_53_local(false, _target, _public), do: ""

  defp port_53_local(true, target, public) do
    " The network of this machine answers DNS itself: an answer came from " <>
      "#{DomainRecords.no_dns_server()}, where no DNS server runs. So this machine cannot tell " <>
      "whether port 53 of the server is open. " <> port_53_dig(target, public)
  end

  defp local_network?(opts),
    do: DomainRecords.local_network_answers?(Keyword.take(opts, [:dns]))

  defp port_53_dig(target, public) do
    "To check by hand: `dig example.com @#{DomainRecords.no_dns_server()}` gives " <>
      "no answer on a network that does not answer DNS itself, and `dig SOA " <>
      "_acme-dns.#{target.host} @#{public.address}` gives the SOA of _acme-dns.#{target.host} " <>
      "once port 53 of the server is open."
  end

  defp release(opts) do
    case Keyword.get(opts, :release_option) do
      nil -> ""
      option -> " #{option} <0.27.0 or later>"
    end
  end

  defp release_in_words(opts) do
    if Keyword.get(opts, :release_option),
      do: "",
      else: " with the modules of EHOS 0.27.0 or later"
  end

  defp unchanged(%{moving_from: old}), do: "EHOS did not move, and still answers at #{old}"
  defp unchanged(_public), do: "EHOS is not installed yet"

  # The records' values the running release holds, or nil when it holds none. A read that failed
  # is an error: nil would install the chart without the records that the release has
  # (ehos-tools#1850).
  defp release_records(target) do
    case helm_json(target, [
           "get",
           "values",
           "ehos",
           "--namespace",
           "ehos-system",
           "--output",
           "json"
         ]) do
      {:ok, %{"publicCertificates" => %{"records" => records}}} ->
        {:ok, PublicCertificates.records(records)}

      {:error, _message} = error ->
        error

      _none ->
        {:ok, nil}
    end
  end

  defp with_records(chart_opts, nil), do: chart_opts

  defp with_records(chart_opts, values),
    do: Keyword.update!(chart_opts, :public_certificates, &Keyword.put(&1, :records, values))

  defp accounts(target, public, chart_opts) do
    with :ok <- PublicCertificates.pull_credential(target, chart_opts[:registry_auth]),
         {:ok, challenge} <- PublicCertificates.acme_dns(target),
         :ok <- PublicCertificates.account_keys(target),
         :ok <- moving_policy(target, public, chart_opts),
         {:ok, accounts} <-
           PublicCertificates.issuers(target, fn -> render(target, chart_opts) end),
         do: {:ok, challenge, accounts}
  end

  # eh-os#1301: an installation that runs has workloads, which the ACME issuers' policy keeps from
  # being issued a certificate from either account while a move waits for the records.
  defp moving_policy(target, %{moving_from: _old}, chart_opts) do
    with {:ok, rendered} <- render(target, chart_opts), do: Move.issuers(target, rendered)
  end

  defp moving_policy(_target, _public, _chart_opts), do: :ok

  # With the sentence on the network of this machine, no name server answered: the problems are
  # what that network did, not a change of the records, and each is said as it is
  # (ehos-tools#901).
  defp changed(target, problems) do
    if DomainRecords.local_network_note() in problems,
      do: for(problem <- problems, do: target.progress.({:warning, problem, nil})),
      else:
        target.progress.(
          {:warning, "The DNS records for #{target.host} changed.", Enum.join(problems, "\n")}
        )
  end

  defp check_records(target, public, values, opts) do
    records = DomainRecords.records(Map.put(values, :host, target.host))

    records
    |> DomainRecords.check(Keyword.take(opts, [:dns]))
    |> checked(target, public, records, opts)
  end

  # The logs are read on a first install alone: an upgrade would print the same certificates again.
  defp checked(:ok, target, %{running?: true}, _records, _opts) do
    target.progress.({:step, "The DNS records for #{target.host} are in place"})
    :ok
  end

  defp checked(:ok, target, _public, _records, opts) do
    target.progress.({:step, "The DNS records for #{target.host} are in place"})

    for {head, explanation} <-
          DomainRecords.warnings(target.host, Keyword.take(opts, [:certificate_log])),
        do: target.progress.({:warning, head, explanation})

    :ok
  end

  # An installation that runs is upgraded whatever the records say, and told what changed: its
  # certificates still have a third of their life when one is renewed.
  defp checked({:error, problems}, target, %{running?: true}, _records, _opts) do
    changed(target, problems)
    :ok
  end

  defp checked({:error, problems}, target, %{moving_from: old}, records, _opts) do
    {:error,
     "EHOS did not move, and still answers at #{old}. acme-dns and the two Let's Encrypt " <>
       "accounts are ready. Make these DNS records for #{target.host}, then run this command " <>
       "again:\n" <>
       DomainRecords.format(records) <>
       "\nWhat your name servers answer now:\n" <>
       Enum.map_join(problems, "\n", &("  - " <> &1))}
  end

  defp checked({:error, problems}, target, _public, records, _opts) do
    {:error,
     "EHOS is not installed yet. acme-dns and the two Let's Encrypt accounts are ready. " <>
       "Make these DNS records for #{target.host}, then run this command again:\n" <>
       DomainRecords.format(records) <>
       "\nWhat your name servers answer now:\n" <>
       Enum.map_join(problems, "\n", &("  - " <> &1))}
  end

  # eh-os D-117 (eh-os#846): the Traefik `prerequisites/1` installs reads only `ehos-ingress` and
  # `ehos-addresses`. An EHOS before this keeps its console's route and its applications' HSTS in
  # `ehos-system`, which that Traefik would not serve.
  @traefik_namespaced_since "0.17.0"

  @doc """
  `:ok` unless `installed`, what `server/1` installs, is an EHOS release before
  #{@traefik_namespaced_since}, whose console the Traefik installed here would not serve (eh-os
  D-117). What names no version, a build of a checkout, is not judged.
  """
  @spec traefik_serves(map() | nil) :: :ok | {:error, Failure.message()}
  def traefik_serves(%{"version" => version}) when is_binary(version) do
    case Version.parse(version) do
      {:ok, parsed} ->
        if Version.compare(parsed, Version.parse!(@traefik_namespaced_since)) == :lt,
          do:
            {:error,
             "EHOS #{version} keeps its console's route where the Traefik this installer " <>
               "installs no longer reads (eh-os D-117): its console would not answer. Install " <>
               "#{@traefik_namespaced_since} or later. Nothing was changed"},
          else: :ok

      :error ->
        :ok
    end
  end

  def traefik_serves(_installed), do: :ok

  # D-79: the installation's CA certificate and what it runs, `install.json`, are kept beside its
  # other files, so the next upgrade starts from them; readable by their owner alone, as every
  # file there is (ehos-tools#1015).
  defp write_file(path, contents) do
    case PrivateFile.write(path, contents) do
      :ok -> :ok
      {:error, reason} -> {:error, "#{path} cannot be written: #{:file.format_error(reason)}"}
    end
  end

  @doc """
  The image's digest when it is one, `sha256:` and 64 hex digits, as CI publishes it; checked
  before anything uses it, `mix ehos.server.check` among them, before it makes a server.
  """
  @spec digest(String.t() | nil) :: {:ok, String.t()} | {:error, Failure.message()}
  def digest(digest) when is_binary(digest) do
    if digest =~ ~r/\Asha256:[0-9a-f]{64}\z/,
      do: {:ok, digest},
      else: {:error, "--digest must be sha256: and 64 hex digits, the index CI published"}
  end

  def digest(nil),
    do:
      {:error,
       "Give --digest: the image's index, as `sha256:…`, from the summary of CI's Publish index " <>
         "job on main"}

  @typedoc """
  The SMTP server EHOS sends mail through (eh-os D-36), as the chart's `governance.mail` holds it,
  without the password: the sender, and the server's host, port and the user it authenticates as,
  when it does.
  """
  @type mail :: %{
          String.t() => String.t() | %{String.t() => String.t() | pos_integer()}
        }

  @typedoc """
  The Secrets of an installation's own that hold its keys, each by the chart's value that names it
  (ehos-tools#1804): `governance.signingKeys.existingSecret`,
  `governance.secretKeyBase.existingSecret`, `mcp.requestState.existingSecret`,
  `telemetry.store.existingSecret` and `secrets.seal.existingSecret`; and the ids of the keys in
  OpenBao's Secret, `secrets.seal.currentKeyId` and `secrets.seal.previousKeyId`. A value that was
  not given is not there, and one that cannot be told as the chart read it is `:unreadable`. It
  holds names alone, never a key. The 2FA key has a field of its own.
  """
  @type own_secrets :: %{String.t() => String.t() | :unreadable}

  @typedoc """
  What runs on an installation's server, as `installed/1` reads it from the Helm release:

    * `:running` — `:none` where no revision of EHOS was ever deployed, `:unknown` where one was by
      something that recorded nothing, such as an earlier release of the installer, or what
      `server/1` recorded: a map of `"version"`, `"image"` and `"chart"`;
    * `:digest` — the image's digest that revision runs, `sha256:…`, or `nil`;
    * `:host` — the console's host that revision serves, or `nil`;
    * `:sign_in` — the sign-in limits that revision was given (eh-os D-113), a map of `"absolute"`
      and/or `"idle"` in hours or days, or `nil` when it was given none and runs the chart's;
    * `:four_eyes` — whether that revision's promotions need a second person (eh-os D-105), as
      its `governance.promotion.fourEyes` says, however it was set; `nil` when it was given none
      and runs the chart's;
    * `:four_eyes_runs` — whether they need one as that revision's server runs, given or decided
      by the chart (eh-os D-128), from what the revision applied; `nil` when it does not say, as
      an EHOS before 0.9.0, or could not be read;
    * `:mail` — the SMTP server that revision sends mail through (eh-os D-36), as `server/1`'s
      `:mail` takes it, without the password, which stays in its Secret; `nil` when it sends none,
      and `:unreadable` when its settings are not ones `server/1` writes;
    * `:github_app` — the client id of the GitHub App that revision was given (eh-os D-222), its
      `governance.github.app.clientId`; `nil` when it has none, and `:unreadable` when it is not one
      `server/1` writes. Its client secret stays in its Secret.
    * `:github_app_owner` — the GitHub organization that owns that app (eh-os D-237), its
      `governance.github.app.owner`; `nil` when it was given none.
    * `:second_factor_key_secret` — the name of the installation's own Secret that holds the
      2FA key (eh-os D-257), its `governance.secondFactorKey.existingSecret`; `nil`
      when it was given none and runs with the Secret the chart makes, and `:unreadable` when the
      value cannot be told as the chart read it, such as a number of 2^53 or more;
    * `:own_secrets` — the installation's other own Secrets, and the ids of OpenBao's keys, that
      revision was given (`t:own_secrets/0`);
    * `:own_database` — the chart's values under `governance.database` by which that revision has
      a governance database of its own, or a Secret of its own for one: `cloudnativepg.enabled`
      turned off, and each name of a Secret it was given. They are the values' names, never what
      they hold; `[]` when it runs on the database and the Secrets the chart makes. `server/1`
      takes none of them, so an install drops them: a caller refuses first (ehos-tools#1812);
    * `:allowed_domains` — the domains that revision allows a mapping under (eh-os D-155), its
      `environments.domains.allowed`; `nil` when it was given none and runs the chart's;
    * `:allowed_image_prefixes` — the prefixes that revision allows an environment's image from
      (eh-os D-55) besides EHOS's own, from its `environments.allowedImagePrefixes`, as
      `EhosPlatform.ImagePrefixes.extra/1` reads them; `nil` when it allows EHOS's own alone;
    * `:external_databases` — the databases outside the installation that revision lists (eh-os
      D-170, T-29), its `dataResources.external`, as `EhosPlatform.ExternalDatabases.read_back/1`
      keeps them: the chart's fields alone, each of its type, and only an entry whose managing
      role is in the Secret `ehos-external-<name>`; `nil` when it lists none;
    * `:external_under_development` — its `dataResources.externalUnderDevelopment`, as the chart
      reads it: `true` for `true` or `"true"`, `false` for any other value, and `nil` when it was
      given none;
    * `:warnings` — a warning, `{head, explanation}`, for each entry of
      `dataResources.external` that `:external_databases` leaves out, and one for the names of
      Secrets that each later revision set and the one that runs does not have, for the caller
      to say; `[]` when none is, or when the last revision did not fail. A later revision that
      cannot be read is an error then, and `:unchecked` gets a warning;
    * `:unchecked` — the numbers of the later revisions that were not read when the last one
      failed, since Helm no longer lists them or more than 20 came after them; `[]` when each
      was. One can have changed OpenBao's key, so a caller asks before it installs over them;
    * `:failed_seal` — the number of the last of those later revisions that set
      `secrets.seal`'s Secret or ids to others than the running one has, or left one of them
      out, else `nil`: OpenBao may hold its data under that key, so a caller does not install
      over it;
    * `:revision` — the number of the deployed revision these were read from, which a caller
      reads again to tell that nothing deployed since; `nil` when none was;
    * `:last` — the release's last revision when it is not the one that runs: its `:revision`,
      `:status` (`failed`, `pending-upgrade`, …) and Helm's `:description` of it; else `nil`.
      A revision Helm left `pending-install`, `pending-upgrade` or `pending-rollback` also has
      `:applied`, as `installed/1` says, and `:seal`: `nil` when no revision after the deployed
      one has another Secret or id in `secrets.seal` than it, or left one out; `:unread` when one
      could not be read and no other is known to; else a map of `:revisions`, the last one with
      each other key, the newest first, and `:all_read?`. With nothing deployed, the pending
      revision's key is the one they are compared with. OpenBao's data may be under any of them.
    * `:removed` — when the last revision is `uninstalled`, its `:revision` and the `:names` it
      set, as text to show, of Secrets or ids that the settings above do not have; else `nil`. An
      install over it would give EHOS or OpenBao other keys;
    * `:mark` — the release's last revision, as `mark/1` reads it, which `server/1`'s
      `:expected_mark` takes.
  """
  @type installed :: %{
          running: :none | :unknown | %{String.t() => String.t()},
          digest: String.t() | nil,
          host: String.t() | nil,
          sign_in: %{optional(String.t()) => String.t()} | nil,
          four_eyes: boolean() | nil,
          four_eyes_runs: boolean() | nil,
          mail: mail() | :unreadable | nil,
          github_app: String.t() | :unreadable | nil,
          github_app_owner: String.t() | nil,
          second_factor_key_secret: String.t() | :unreadable | nil,
          own_secrets: own_secrets(),
          own_database: [String.t()],
          allowed_domains: [String.t()] | nil,
          allowed_image_prefixes: [String.t()] | nil,
          external_databases: [ExternalDatabases.entry()] | nil,
          external_under_development: boolean() | nil,
          warnings: [{String.t(), String.t()}],
          failed_seal: pos_integer() | nil,
          removed: %{revision: pos_integer(), names: [String.t()]} | nil,
          unchecked: [pos_integer()],
          revision: pos_integer() | nil,
          mark: mark(),
          last:
            %{
              required(:revision) => pos_integer(),
              required(:status) => String.t(),
              required(:description) => String.t(),
              optional(:applied) => boolean() | nil,
              optional(:seal) => pending_seal()
            }
            | nil
        }

  @typedoc "The revisions with another key of OpenBao under a pending one, as `t:installed/0` says."
  @type pending_seal ::
          %{revisions: [pos_integer(), ...], all_read?: boolean()} | :unread | nil

  @typedoc """
  What `what_runs/1` reads: three fields of `t:installed/0`, and `:history`, the release's
  revisions as Helm listed them, for the option `:history` of a later call in the same run.
  """
  @type what_runs :: %{
          running: :none | :unknown | %{String.t() => String.t()},
          digest: String.t() | nil,
          last: %{revision: pos_integer(), status: String.t(), description: String.t()} | nil,
          history: history()
        }

  @typedoc """
  The release's revisions, oldest first, as `what_runs/1` read them. A caller does not read them:
  it gives them back as the option `:history` of `installed/1`, `stopped_release/1` or
  `what_runs/1` in the same run, which then do not run `helm history` again. Not across a
  Lease: what was read before the caller held it is read again after.
  """
  @type history :: [
          %{
            revision: pos_integer(),
            status: String.t(),
            description: String.t(),
            updated: String.t() | nil
          }
        ]

  @typedoc """
  The release's last revision, whatever its status: its `:revision`, `:status` and Helm's
  `:updated` time, or `nil` when there is no release. Any install, upgrade, rollback or
  uninstall since makes another: Helm numbers a new revision higher, and a release made again
  after an uninstall starts at 1 again at another time.
  """
  @type mark ::
          %{revision: pos_integer(), status: String.t(), updated: String.t() | nil} | nil

  @doc """
  The release's mark (`t:mark/0`), from its history alone: `installed/1`'s `:mark`, read again
  to tell that no command changed the release since, without its values. Options as
  `installed/1`'s.
  """
  @spec mark(keyword()) :: {:ok, mark()} | {:error, Failure.message()}
  def mark(opts) do
    with {:ok, target} <- tunnel_target(opts),
         {:ok, revisions} <- history(target.runner, on_release(target), opts),
         do: {:ok, mark_of(revisions)}
  end

  # The arguments that name the release to Helm, through the installation's kubeconfig, for the
  # calls that take `--output json`.
  defp on_release(target),
    do:
      [
        "ehos",
        "--namespace",
        @namespace,
        "--kube-context",
        target.context
      ] ++
        if(target.kubeconfig, do: ["--kubeconfig", target.kubeconfig], else: []) ++
        ["--output", "json"]

  @doc """
  What runs on an installation's server (`t:installed/0`), as `server/1` recorded it in the Helm
  release's values (eh-os D-92), read through the kubeconfig `tunnel` wrote: never through EHOS's
  API, which needs a credential.

  It is read from the release's last *deployed* revision, found in its history: the last revision
  may be one that failed, or one still pending, and its values say what was asked, not what runs.
  That revision is then `:last`.

  A pending last revision is one an install, upgrade or rollback is still on, or one that stopped
  before Helm recorded its end, which may be after Helm applied some or all of its objects. Its
  `:applied` says which, from the image of EHOS each Deployment in `ehos-system` names, by
  digest: `true` when one or more name the pending revision's image, so that its EHOS may have
  started and migrated its database; `false` when no Deployment is there, or when every image of
  EHOS they name is the deployed revision's; and `nil` when that cannot be told: the two revisions
  name one image, the Deployments name no image of EHOS or one of another revision, such as a
  failed one between the two, neither revision names its `image.repository`, or the revision or
  the Deployments could not be read. An image of EHOS is one from the `image.repository` of the
  pending revision, the deployed one or a revision between the two, or one by the digest of the
  deployed revision or of a revision between. Before it gives `false` where a Deployment runs the
  deployed image, it reads the values of each revision between, and gives `nil` instead when one
  names no digest or cannot be read, when the history no longer lists one, or when more than 20
  are between.

  Options as `server/1`'s: `:name`, `:home`, `:runner`, `:server_command`, `:name_option`,
  `:name_in_commands`, and `:history`, the release's history as `what_runs/1` gave it in this
  run (`t:history/0`), which is then not read again.
  """
  @spec installed(keyword()) :: {:ok, installed()} | {:error, Failure.message()}
  def installed(opts) do
    case deployed(opts) do
      {:ok, %{values: nil, last: last} = read} ->
        last
        |> placed(read, nothing_running(nil))
        |> without_back()
        |> nothing_running()
        |> Map.put(:mark, read.mark)
        |> with_failed(read)

      {:ok, %{values: values, revision: revision, release: release, last: last} = read} ->
        recorded = recorded(values)

        recorded
        |> Map.put(:four_eyes_runs, four_eyes_runs(read.runner, release, revision))
        |> Map.put(:revision, revision)
        |> Map.put(:last, last |> placed(read, recorded) |> without_back())
        |> Map.put(:mark, read.mark)
        |> with_failed(read)

      error ->
        error
    end
  end

  @doc """
  What runs, and nothing of its settings: `installed/1`'s `:running` and `:digest`, and in `:last`
  the last revision when it is not the one that runs, without `:applied`. For a caller that
  installs nothing, such as a backup: it reads no revision after the deployed one, so it answers
  also when `installed/1` cannot read one that failed. In `:history`, the release's history
  (`t:history/0`), which a later call in the same run takes back as the option `:history`, and
  then does not read again. Options as `installed/1`'s.
  """
  @spec what_runs(keyword()) :: {:ok, what_runs()} | {:error, Failure.message()}
  def what_runs(opts) do
    with {:ok, %{values: values, last: last, revisions: revisions}} <- deployed(opts),
         do: {:ok, values |> what_ran() |> Map.merge(%{last: last, history: revisions})}
  end

  # The statuses of a revision that Helm is still on, or that stopped before Helm recorded its end.
  @pending ["pending-install", "pending-upgrade", "pending-rollback"]

  @typedoc """
  What `stopped_release/1` reads: Helm's last revision, its status, and what its values record as
  `t:installed/0`'s `:running` and `:digest` do for the deployed one.
  """
  @type stopped :: %{
          revision: pos_integer(),
          status: String.t(),
          running: :unknown | %{String.t() => String.t()},
          digest: String.t() | nil
        }

  @doc """
  The release Helm's last revision installs, where that revision is pending or failed: an install,
  upgrade or rollback that stopped, or failed, after its EHOS may have migrated the database. A
  caller that ends that change installs this release, not the deployed one, whose older EHOS could
  fail on that database (eh-os D-268). `nil` when the last revision is the deployed one, when
  there is no release, and when it is uninstalled. Options as `installed/1`'s.
  """
  @spec stopped_release(keyword()) :: {:ok, stopped() | nil} | {:error, Failure.message()}
  def stopped_release(opts) do
    with {:ok, read} <- deployed(opts), do: stopped_of(read.last, read)
  end

  @doc """
  Whether a revision, as `t:what_runs/0`'s `:last` gives it, is one whose release
  `stopped_release/1` reads: a pending or failed one. A caller asks it before that read.

      iex> EhosPlatform.Install.stopped?(%{revision: 3, status: "pending-upgrade"})
      true
      iex> EhosPlatform.Install.stopped?(%{revision: 3, status: "deployed"})
      false
      iex> EhosPlatform.Install.stopped?(nil)
      false
  """
  @spec stopped?(%{status: String.t()} | nil) :: boolean()
  def stopped?(%{status: status}), do: status in ["failed" | @pending]
  def stopped?(_none), do: false

  defp stopped_of(%{status: status, revision: revision}, read)
       when status in ["failed" | @pending] do
    with {:ok, values} <-
           values(read.runner, read.release ++ ["--output", "json"], revision, read.opts),
         do:
           {:ok,
            %{
              revision: revision,
              status: status,
              running: running(values),
              digest: recorded_digest(at(values, ["image", "digest"]))
            }}
  end

  defp stopped_of(_last, _read), do: {:ok, nil}

  defp what_ran(nil), do: %{running: :none, digest: nil}

  defp what_ran(values),
    do: %{running: running(values), digest: recorded_digest(at(values, ["image", "digest"]))}

  @doc """
  The 2FA key (eh-os D-257) the installation runs with, as a secret to report, for
  a caller that installs nothing. `name` is the installation's own Secret, `installed/1`'s
  `:second_factor_key_secret`, or `nil` for the one the chart makes.

  `nil` when the cluster holds no such key, as with an EHOS before 0.48.0, and when it could not
  be read. It is new when an earlier run of `server/1` found it new and did not report it, as one
  that failed after the chart. That is then said, so the next run no longer says it. Changes
  nothing in the cluster. Options as `installed/1`'s.
  """
  @spec second_factor_key(String.t() | nil, keyword()) :: Secret.t() | nil
  def second_factor_key(name, opts) when is_binary(name) or is_nil(name) do
    with {:ok, target} <- tunnel_target(opts),
         {name, hash} when is_binary(hash) <-
           key_secret(target, name || @second_factor_key, &second_factor_hash/1) do
      new? = told_second_factor?(Path.dirname(target.kubeconfig))
      %Secret{kind: :second_factor_key, place: "#{@namespace}/#{name}", new?: new?}
    else
      _none -> nil
    end
  end

  # The most revisions after the deployed one that are read, one `helm get values` each: Helm
  # keeps 10 by default.
  @between_read 20

  # What Kubernetes takes as the name of a Secret, and the chart as the id of OpenBao's key.
  @secret_object ~r/\A[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?\z/
  @seal_key_id ~r/\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/

  @typedoc """
  Where the keys that a recovery kit holds are, as the deployed revision names them: the Secrets of
  OpenBao's key (`:seal`) and of the 2FA key, in `ehos-system`, and the ids of the
  keys in OpenBao's, the previous one `nil` when it is not named.
  """
  @type recovery_key_secrets :: %{
          seal: String.t(),
          current_id: String.t(),
          previous_id: String.t() | nil,
          second_factor: String.t()
        }

  @doc """
  The Secrets of OpenBao's key and of the 2FA key that the chart makes. An
  installation whose `recovery_key_secrets/1` names another has one of its own.

      iex> EhosPlatform.Install.chart_key_secrets()
      %{seal: "ehos-openbao-seal", second_factor: "ehos-governance-second-factor-key"}
  """
  @spec chart_key_secrets() :: %{seal: String.t(), second_factor: String.t()}
  def chart_key_secrets, do: %{seal: @openbao_seal, second_factor: @second_factor_key}

  @doc """
  Where the running EHOS reads the keys that a recovery kit holds (`t:recovery_key_secrets/0`),
  from the values of the release's last deployed revision, the chart's defaults among them.

  It is an error when EHOS was never deployed, when a name or an id cannot be told as the chart
  read it, and when a later revision, one that failed or that has not ended, names another Secret or
  id, or can no longer be read: EHOS or OpenBao may then use the key of that one. Options as
  `installed/1`'s, and `:deadline`, the time at which Helm is stopped, of
  `c:EhosPlatform.Clock.monotonic/0` of the `:clock`. Each read of Helm also has a
  limit of its own.
  """
  @spec recovery_key_secrets(keyword()) ::
          {:ok, recovery_key_secrets()} | {:error, Failure.message()}
  def recovery_key_secrets(opts) do
    with {:ok, target} <- tunnel_target(opts),
         {:ok, revisions} <- history(target.runner, on_release(target), opts),
         do: deployed_key_secrets(target, revisions, opts)
  end

  @typedoc """
  Who reads the keys next (ehos-tools T-69): `:deployed`, the revision that runs; `:install`,
  `ehosctl install`, with no deployed revision; `{:rollback, revision}`, a rollback to that
  uninstalled revision, which names other Secrets or ids than `ehosctl install` would give; and
  `{:uninstall, revision}`, an install once that uninstall, which did not end, has.
  """
  @type key_readers :: :deployed | :install | {:rollback | :uninstall, pos_integer()}

  @doc """
  Where EHOS reads the keys of a recovery kit once it runs again, and who reads them
  (`t:key_readers/0`): as `recovery_key_secrets/1` where a revision is deployed. With none, the
  names and ids of the last revision when it is an uninstall, ended or stopped, since
  `ehosctl install` gives no others there; else the chart's own, which `ehosctl install` gives.
  A change that did not end, or that failed after an uninstall, such as a rollback, gives the
  chart's names where it has them, and is refused where it has others: what ends it reads those. Options as
  `recovery_key_secrets/1`'s.
  """
  @spec next_key_secrets(keyword()) ::
          {:ok, recovery_key_secrets(), key_readers()} | {:error, Failure.message()}
  def next_key_secrets(opts) do
    with {:ok, target} <- tunnel_target(opts),
         {:ok, revisions} <- history(target.runner, on_release(target), opts),
         do: next_key_secrets(target, revisions, opts)
  end

  defp next_key_secrets(target, revisions, opts) do
    case deployed_of(revisions) do
      nil -> removed_key_secrets(target, List.last(revisions), revisions, opts)
      _deployed -> target |> deployed_key_secrets(revisions, opts) |> read_by(:deployed)
    end
  end

  defp removed_key_secrets(target, %{status: status, revision: revision}, _revisions, opts)
       when status in ["uninstalled", "uninstalling"] do
    on_release = on_release(target) ++ ["--all"]

    with {:ok, values} <- values(target.runner, on_release, revision, opts),
         {:ok, named} <- key_secrets(values),
         do: {:ok, named, removed_readers(status, revision, named)}
  end

  # A change that did not end, or failed after an uninstall, such as a rollback: what ends it can
  # read its names, which `ehosctl install` gives only when they are the chart's.
  defp removed_key_secrets(target, %{status: status, revision: revision}, revisions, opts)
       when status not in ["uninstalled", "uninstalling"] do
    if status in @pending or
         Enum.any?(revisions, &(&1.status in ["uninstalled", "uninstalling"])),
       do: unended_key_secrets(target, status, revision, opts),
       else: first_key_secrets()
  end

  defp removed_key_secrets(_target, nil, _revisions, _opts), do: first_key_secrets()

  # No history, or a first install that did not succeed: `installed/1` starts from nothing then.
  defp first_key_secrets, do: %{} |> key_secrets() |> read_by(:install)

  defp unended_key_secrets(target, status, revision, opts) do
    on_release = on_release(target) ++ ["--all"]

    with {:ok, values} <- values(target.runner, on_release, revision, opts),
         {:ok, named} <- key_secrets(values) do
      if {:ok, named} == key_secrets(%{}),
        do: {:ok, named, :install},
        else:
          {:error,
           "The last change to EHOS, revision #{revision} of Helm, #{unended(status)}, and names " <>
             "other Secrets or ids of keys than `ehosctl install` gives. Run " <>
             "`ehosctl install#{named(opts)}`, which says what to do with that change, and run " <>
             "this command again."}
    end
  end

  defp unended("failed"), do: "failed"
  defp unended(status), do: "did not end (#{status})"

  defp removed_readers("uninstalling", revision, _named), do: {:uninstall, revision}

  defp removed_readers("uninstalled", revision, named) do
    if {:ok, named} == key_secrets(%{}), do: :install, else: {:rollback, revision}
  end

  defp read_by({:ok, named}, readers), do: {:ok, named, readers}
  defp read_by(error, _readers), do: error

  defp deployed_key_secrets(target, revisions, opts) do
    on_release = on_release(target) ++ ["--all"]

    with {:ok, deployed} <- key_revision(deployed_of(revisions)),
         {:ok, values} <- values(target.runner, on_release, deployed, opts),
         {:ok, named} <- key_secrets(values),
         {:ok, later} <- later_revisions(revisions, deployed),
         :ok <- same_key_secrets(later, named, &values(target.runner, on_release, &1, opts)),
         do: {:ok, named}
  end

  defp key_revision(nil), do: {:error, "EHOS is not installed there: Helm deployed no revision"}
  defp key_revision(%{revision: revision}), do: {:ok, revision}

  defp key_secrets(values) do
    names = values |> recorded() |> secret_names() |> with_seal_defaults()

    named = %{
      seal: matching(names["secrets.seal.existingSecret"], @secret_object),
      current_id: matching(names["secrets.seal.currentKeyId"], @seal_key_id),
      previous_id: matching(names["secrets.seal.previousKeyId"], @seal_key_id),
      second_factor:
        matching(names["governance.secondFactorKey.existingSecret"], @secret_object) ||
          @second_factor_key
    }

    if :unreadable in Map.values(named),
      do:
        {:error,
         "The names of the Secrets of OpenBao's key and of the 2FA key, or the ids " <>
           "of OpenBao's keys, cannot be read exactly from the Helm release ehos. Set " <>
           "each again as text with Helm and --set-string"},
      else: {:ok, named}
  end

  # The names go to kubectl as arguments, and the ids in the kit's manifest.
  defp matching(text, pattern) when is_binary(text),
    do: if(text =~ pattern, do: text, else: :unreadable)

  defp matching(none_or_unreadable, _pattern), do: none_or_unreadable

  # Helm drops the oldest revisions past its limit, never the deployed one.
  defp later_revisions(revisions, deployed) do
    later = for %{revision: revision} <- revisions, revision > deployed, do: revision
    count = length(later)

    if count <= @between_read and count == (List.last(later) || deployed) - deployed,
      do: {:ok, later},
      else:
        {:error,
         "Too many changes to EHOS did not succeed since Helm revision #{deployed}, and one can " <>
           "have changed a key. Back up OpenBao's key by hand, then run `ehosctl upgrade` or " <>
           "`ehosctl install` until it succeeds"}
  end

  defp same_key_secrets(later, named, read) do
    Enum.reduce_while(later, :ok, fn revision, :ok ->
      with {:ok, values} <- read.(revision),
           {:ok, ^named} <- key_secrets(values) do
        {:cont, :ok}
      else
        {:ok, _others} -> {:halt, {:error, other_key(revision)}}
        error -> {:halt, error}
      end
    end)
  end

  defp other_key(revision),
    do:
      "A change to EHOS, revision #{revision} of Helm, names another Secret or id for OpenBao's " <>
        "key or the 2FA key, and it did not succeed or has not ended. EHOS can use " <>
        "either key. Finish that change first"

  # The Helm release's last deployed revision, through the installation's kubeconfig: its
  # `:values` and `:revision`, `nil` for both when none was ever deployed, and `:last`, as
  # `installed/1` says; with the `:release` arguments that name it to Helm, its `:kubeconfig`
  # and the `:runner`.
  defp deployed(opts) do
    with {:ok, %{runner: runner, kubeconfig: kubeconfig} = target} <- tunnel_target(opts),
         release = [
           "ehos",
           "--namespace",
           @namespace,
           "--kube-context",
           target.context,
           "--kubeconfig",
           kubeconfig
         ],
         # `helm get manifest` has no `--output`: it is given only to the calls that take it.
         on_release = release ++ ["--output", "json"],
         {:ok, revisions} <- given_history(runner, on_release, opts),
         deployed = deployed_of(revisions),
         {:ok, values} <- deployed_values(deployed, runner, on_release, opts) do
      {:ok,
       %{
         values: values,
         revision: deployed && deployed.revision,
         last: last_of(revisions),
         mark: mark_of(revisions),
         revisions: revisions,
         release: release,
         kubeconfig: kubeconfig,
         runner: runner,
         target: target,
         opts: opts
       }}
    end
  end

  # How long Helm waits in `server/1`'s install and in the end of a stopped change, for each of
  # its waits: the chart's pre-upgrade hooks, the release, its post-install and post-upgrade hooks.
  # A run stopped with Ctrl-C leaves Helm running up to three times that, and its Lease runs out
  # after 2 minutes (T-58). It holds while Helm waits once in each phase: the chart's pre-upgrade
  # hooks are a NetworkPolicy and one Job, and its post-install and post-upgrade hooks one
  # EhosResource for each outside database, which Helm does not wait on as it waits on a Job.
  # A chart with more Jobs among its hooks needs more. Helm's clock stops while the computer
  # sleeps, which this does not see.
  @helm_wait_minutes 10
  @helm_runs_minutes 3 * @helm_wait_minutes + 1

  # ehos-tools#1253: a pending revision whose objects Helm applied, even in part, is ended by a
  # rollback to itself, not to the deployed one, whose EHOS would run on a database the pending
  # one may have migrated. The chart runs EHOS's image by digest only, so the digest tells
  # the two apart. `:back_to` names the deployed revision where its release is later than the
  # pending one's and than each revision's between (ehos-tools#2006).
  defp placed(%{status: status, revision: revision} = last, read, running)
       when status in @pending do
    on_release = read.release ++ ["--output", "json"]

    case values(read.runner, on_release, revision, read.opts) do
      {:ok, values} ->
        between = between(read, on_release, revision)

        Map.merge(last, %{
          applied: applied(read, values, between, running.digest),
          seal: pending_seal({revision, values}, between, running),
          back_to: back_to(read, values, between)
        })

      _unread ->
        Map.merge(last, %{applied: nil, seal: :unread})
    end
  end

  defp placed(last, _read, _running), do: last

  # `:back_to` is `local`'s alone, which ends the change itself: a server's operator chooses.
  defp without_back(nil), do: nil
  defp without_back(last), do: Map.delete(last, :back_to)

  # ehos-tools#2006: a rollback to the pending revision would start its older EHOS for a moment,
  # before the install moves on. Where the deployed release is later than the pending one and than
  # each revision between, which may have run, none of them migrated the database past what the
  # deployed EHOS knows, so a rollback to the deployed revision ends the change with no older
  # EHOS. Its key of OpenBao is the one each of them has, or `:seal` refuses first (ehos-tools#1811).
  # A revision whose release cannot be told, or one Helm no longer lists, leaves the rollback to
  # the pending revision.
  defp back_to(%{revision: deployed, values: deployed_values}, values, {:ok, between})
       when is_integer(deployed) do
    others = [values | Enum.map(between, fn {_revision, values} -> values end)]

    case {version_of(deployed_values), versions(others)} do
      {{:ok, theirs}, {:ok, versions}} ->
        if Enum.all?(versions, &(Version.compare(&1, theirs) == :lt)), do: deployed

      _untold ->
        nil
    end
  end

  defp back_to(_read, _values, _between), do: nil

  defp versions(values) do
    versions = Enum.map(values, &version_of/1)

    if Enum.all?(versions, &match?({:ok, _version}, &1)),
      do: {:ok, Enum.map(versions, fn {:ok, version} -> version end)},
      else: :error
  end

  # eh-os D-268: what `local` does with a last revision that is not the one that runs, decided
  # before anything changes. A pending one is ended by a rollback to itself (ehos-tools#1253), or
  # to the deployed one where that one's release is the latest (ehos-tools#2006), or, where
  # nothing was ever deployed and no Deployment of EHOS is there, by an uninstall, since no EHOS
  # ran on its database. Neither while revisions since the deployed one have other
  # keys of OpenBao (ehos-tools#1811): a rollback could give OpenBao a key its data is not under.
  # A pending or failed one may have migrated the database, so no older release is installed
  # over it. A server is left as it is: `ehosctl install` says how to end its stopped change.
  defp stopped_change(@local, opts) do
    # `{:ok, :none}` and a refusal are returned as `ending/5` gives them.
    with {:ok, read} <- deployed(opts),
         running = if(read.values, do: recorded(read.values), else: nothing_running(nil)),
         last = read.last && placed(read.last, read, running),
         {:ok, {_verb, _revision}} = ending <-
           ending(last, ever_deployed(read.revisions, running), read, running, opts),
         :ok <- helm_done(read.mark, opts),
         do: ending
  end

  defp stopped_change(_server, _opts), do: {:ok, :none}

  # `:none` only where no revision was ever deployed: a release uninstalled with its history and
  # installed again ran an EHOS before, whatever runs now.
  # A history Helm cut past its limit may have lost a revision that ran; a pending last one is
  # refused first by the check of OpenBao's keys, which cannot read each revision since the
  # deployed one.
  defp ever_deployed(revisions, %{running: :none}) do
    if Enum.all?(revisions, &(&1.status in ["failed" | @pending])), do: :none, else: :before
  end

  defp ever_deployed(_revisions, _running), do: :deployed

  defp ending(nil, _deployed, _read, _running, _opts), do: {:ok, :none}

  defp ending(%{status: status}, _deployed, _read, _running, _opts)
       when status in ["deployed", "superseded", "uninstalled"],
       do: {:ok, :none}

  defp ending(%{status: "failed"} = last, _deployed, read, running, opts) do
    with :ok <- failed_keys(read, running, opts),
         :ok <- not_older(last, read, opts),
         do: {:ok, :none}
  end

  defp ending(%{status: status, seal: seal} = last, _deployed, _read, _running, _opts)
       when status in @pending and not is_nil(seal),
       do:
         {:error,
          "The last change, revision #{last.revision} of Helm, which stopped before it ended, " <>
            "or a change between it and the revision that runs, may give OpenBao another key " <>
            "of OpenBao than its data is under. A rollback to end it could take the needed key " <>
            "out, so nothing chooses that key here. Nothing was changed"}

  defp ending(%{status: status, applied: false} = last, :none, _read, _running, _opts)
       when status in @pending,
       do: {:ok, {:uninstall, last.revision}}

  defp ending(%{status: status, back_to: deployed} = last, _deployed, read, _running, opts)
       when status in @pending and is_integer(deployed),
       do: with(:ok <- not_older(last, read, opts), do: {:ok, {:back, deployed}})

  defp ending(%{status: status} = last, _deployed, read, _running, opts) when status in @pending,
    do: with(:ok <- not_older(last, read, opts), do: {:ok, {:rollback, last.revision}})

  defp ending(last, _deployed, _read, _running, _opts),
    do:
      {:error,
       "The last change, revision #{last.revision} of Helm, is #{last.status}: Helm is still on " <>
         "it, or it stopped there. Nothing was changed"}

  # ehos-tools#1811: what `ehosctl install` refuses or asks for a server through `installed/1`'s
  # `:failed_seal` and `:unchecked`, `local` refuses itself. A revision since the deployed one that
  # gave OpenBao another key may hold the key its data is under. One not read is installed over
  # once the caller asked the person and gives its number in `:unchecked`: refusing it for good
  # would leave no way on after many failures, as `unchecked/1` says.
  defp failed_keys(read, running, opts) do
    with {:ok, changes} <- failed_changes(running, read),
         do: keys_kept(failed_seal(changes), unchecked(read), Keyword.get(opts, :unchecked))
  end

  defp keys_kept(nil, [], _agreed), do: :ok
  defp keys_kept(nil, unchecked, unchecked), do: :ok

  defp keys_kept(nil, unchecked, _agreed) do
    [{head, explanation}] =
      not_checked(unchecked, "Finish that change with Helm first, or agree to install over them.")

    {:error, head <> " " <> explanation <> " Nothing was changed"}
  end

  defp keys_kept(revision, _unchecked, _agreed),
    do:
      {:error,
       "Revision #{revision} of Helm, a change that failed, gives OpenBao another key than " <>
         "the last revision that Helm deployed, or than the chart's when none was. OpenBao may " <>
         "hold its data under that key, so nothing installs over it here. Finish the change " <>
         "with Helm, and keep both keys until it ends. Nothing was changed"}

  # T-58: a run stopped with Ctrl-C leaves Helm on its change for up to `@helm_runs_minutes`, and
  # the Lease free after 2 minutes. A change is ended only once that Helm has stopped too.
  defp helm_done(last, opts) do
    now = Keyword.get(opts, :clock, ClockImpl).utc_now()

    case last.updated && DateTime.from_iso8601(last.updated) do
      {:ok, updated, _offset} ->
        helm_done(last.revision, updated, until_minute(updated), now)

      _unread ->
        {:error,
         "It cannot be told when the last change, revision #{last.revision} of Helm, started, " <>
           "so the Helm that made it may still run. Nothing was changed"}
    end
  end

  defp helm_done(revision, updated, done, now) do
    if DateTime.compare(now, done) == :lt,
      do:
        {:error,
         "The last change, revision #{revision} of Helm, started at #{utc_minute(updated)}, " <>
           "and the Helm that made it may still run until #{utc_minute(done)}. Run this again " <>
           "after that. Nothing was changed"},
      else: :ok
  end

  # The first whole minute at least `@helm_runs_minutes` after `updated`, so the time said is exact.
  defp until_minute(updated) do
    done = DateTime.add(updated, @helm_runs_minutes + 1, :minute)
    %{done | second: 0, microsecond: {0, 0}}
  end

  defp utc_minute(time),
    do: time |> DateTime.shift_zone!("Etc/UTC") |> Calendar.strftime("%H:%M UTC on %-d %B %Y")

  # eh-os D-268: no older EHOS on a database that a newer one may have migrated.
  defp not_older(last, read, opts) do
    {:ok, wanted} = wanted_version(opts)
    on_release = read.release ++ ["--output", "json"]

    with {:ok, values} <- values(read.runner, on_release, last.revision, opts),
         do: not_older_than(wanted, version_of(values), last.revision)
  end

  defp not_older_than(wanted, {:ok, theirs}, revision) do
    if Version.compare(wanted, theirs) == :lt,
      do:
        {:error,
         "EHOS #{wanted} is older than #{theirs}, which revision #{revision} of Helm installs, " <>
           "and that EHOS may have changed the database. An older EHOS can fail on it. Install " <>
           "#{theirs} or a later release. Nothing was changed"},
      else: :ok
  end

  defp not_older_than(wanted, :error, revision),
    do:
      {:error,
       "It cannot be told which release revision #{revision} of Helm installs, and that EHOS " <>
         "may have changed the database, so neither that EHOS #{wanted} is not older. Nothing " <>
         "was changed"}

  defp version_of(values) do
    case at(values, ["installed", "version"]) do
      version when is_binary(version) -> Version.parse(version)
      _none -> :error
    end
  end

  defp end_stopped(_target, :none, _opts), do: :ok

  defp end_stopped(target, {verb, revision}, opts) do
    with :ok <- held(opts, "the end of the stopped change"),
         do: end_revision(target, verb, revision)
  end

  defp end_revision(target, verb, revision) do
    target.progress.({:step, ending_step(verb, revision)})
    helm(target, ending_args(verb, revision))
  end

  # ehos-tools#1981: a Deployment whose pods waited past its progress deadline for what the stopped
  # revision had not yet applied, such as a certificate's Secret, keeps the condition
  # `ProgressDeadlineExceeded` until its pods progress. They start to only once the rollback has
  # applied what they waited for, and the install's wait, which starts at once, reads the condition
  # as a failure while they start. A restart begins a new rollout, which Helm then waits for. A
  # Deployment within its deadline is left running.
  #
  # ehos-tools#2004: read on each run, for a server and for `local`, not only after this run ended
  # the change: an operator ends a server's by hand, and a restart that failed after a rollback
  # leaves no pending revision to the next run. A restart chooses no revision, database or key,
  # which is what a server leaves to its operator. A RollingUpdate Deployment keeps its old pods
  # until the new are ready; a Recreate one past its deadline, as OpenBao's is, has none serving.
  @past_deadline "ProgressDeadlineExceeded"

  defp restart_past_deadline(target, opts) do
    with {:ok, items} <-
           kubectl_items(target, [
             "get",
             "deployments",
             "-n",
             @namespace,
             @request_timeout,
             "-o",
             "json"
           ]) do
      restart_deployments(target, Enum.flat_map(items, &past_deadline/1), opts)
    end
  end

  defp past_deadline(%{
         "metadata" => %{"name" => name},
         "status" => %{"conditions" => conditions}
       })
       when is_list(conditions) do
    if Enum.any?(conditions, &(&1["type"] == "Progressing" and &1["reason"] == @past_deadline)),
      do: ["deployment/" <> name],
      else: []
  end

  defp past_deadline(_deployment), do: []

  defp restart_deployments(_target, [], _opts), do: :ok

  defp restart_deployments(target, deployments, opts) do
    with :ok <- held(opts, "the restart of what passed its progress deadline") do
      target.progress.(
        {:step,
         "Restarting what passed its progress deadline, which Helm would read as a failure: " <>
           Enum.join(deployments, ", ")}
      )

      kubectl(
        target,
        ["rollout", "restart" | deployments] ++ ["-n", @namespace, @request_timeout]
      )
    end
  end

  defp ending_step(:rollback, revision),
    do: "Ending revision #{revision} of Helm, which stopped, with a rollback to itself"

  defp ending_step(:back, revision),
    do:
      "Ending the stopped change with a rollback to revision #{revision} of Helm, the deployed " <>
        "one, whose release is later"

  defp ending_step(:uninstall, revision),
    do: "Removing revision #{revision} of Helm, which stopped before any EHOS ran"

  # A rollback, to the stopped revision or to the deployed one, writes a new revision with the
  # manifest of the revision it names, marked deployed, and does not wait; the install then waits
  # for what it asks. The uninstall waits until what the release's objects own is deleted too
  # (`--cascade foreground`), such as their pods, so the install meets nothing of the stopped one.
  # The chart keeps the governance database and OpenBao's volume through an uninstall
  # (`helm.sh/resource-policy: keep`).
  defp ending_args(verb, revision) when verb in [:rollback, :back],
    do: ["rollback", "ehos", "#{revision}", "--namespace", @namespace]

  defp ending_args(:uninstall, _revision),
    do: [
      "uninstall",
      "ehos",
      "--namespace",
      @namespace,
      "--cascade",
      "foreground",
      "--wait",
      "--timeout",
      "#{@helm_wait_minutes}m"
    ]

  # ehos-tools#1811: a rollback can give OpenBao another key than the one its data is under, and the
  # digest of EHOS does not tell it. With nothing deployed there is no key to go back to but one of
  # a revision before the pending one.
  defp pending_seal({_revision, values} = pending, between, running) do
    kept =
      if running.running == :none, do: seal_of(values), else: seal_kept(secret_names(running))

    {all_read?, revisions} =
      case between do
        {:ok, between} -> {true, [pending | between]}
        _unread -> {false, [pending]}
      end

    case {other_seals(revisions, kept), all_read?} do
      {[], true} -> nil
      {[], false} -> :unread
      {others, all_read?} -> %{revisions: others, all_read?: all_read?}
    end
  end

  # The newest revision of each seal other than `kept`; `revisions` are the newest first.
  defp other_seals(revisions, kept) do
    revisions
    |> Enum.map(fn {revision, values} -> {revision, seal_of(values)} end)
    |> Enum.reject(fn {_revision, seal} -> seal == kept end)
    |> Enum.uniq_by(fn {_revision, seal} -> seal end)
    |> Enum.map(fn {revision, _seal} -> revision end)
  end

  defp seal_of(values), do: values |> recorded() |> secret_names() |> seal_kept()

  defp seal_kept(names), do: names |> with_seal_defaults() |> seal()

  defp applied(read, values, between, deployed) do
    with pending when is_binary(pending) and pending != deployed <-
           recorded_digest(at(values, ["image", "digest"])),
         {:ok, deployments} <- deployments(read.target) do
      images = List.flatten(deployments)

      cond do
        Enum.any?(images, &by?(&1, pending)) -> true
        deployments == [] -> false
        # Only the deployed image can give `false`: without it, the revisions between say nothing.
        not Enum.any?(images, &by?(&1, deployed)) -> nil
        true -> deployed_alone(images, read, values, between, deployed)
      end
    else
      _untold -> nil
    end
  end

  # ehos-tools#1259: an image of EHOS by neither digest may be a failed revision's, between the
  # deployed one and the pending one, whose EHOS may have migrated the database too; so the
  # deployed revision is named only when it is the one image of EHOS that runs, and never when
  # no repository says which images are EHOS's. ehos-tools#1262: an image is EHOS's by the
  # repository or the digest of a revision between too.
  defp deployed_alone(images, read, values, between, deployed) do
    with {:ok, revisions} <- between,
         between = Enum.map(revisions, fn {_revision, values} -> values end),
         {:ok, digests} <- digests(between) do
      repositories = repositories([values, read.values | between])
      of_ehos = Enum.filter(images, &of_ehos?(&1, repositories, [deployed | digests]))

      if repositories != [] and of_ehos != [] and Enum.all?(of_ehos, &by?(&1, deployed)),
        do: false,
        else: nil
    else
      _untold -> nil
    end
  end

  # Each revision after the deployed one and before the pending one with its values, the newest
  # first, such as a failed upgrade, whose image may be in a repository neither of the two names. A
  # revision Helm no longer lists, past its history's limit, may run an image none names.
  defp between(read, on_release, pending) do
    after_deployed = read.revision || 0

    listed =
      Enum.filter(read.revisions, &(&1.revision > after_deployed and &1.revision < pending))

    count = length(listed)

    if count == pending - after_deployed - 1 and count <= @between_read,
      do: read_between(listed, read, on_release),
      else: :unlisted
  end

  defp read_between(listed, read, on_release) do
    Enum.reduce_while(listed, {:ok, []}, fn %{revision: revision}, {:ok, already} ->
      case values(read.runner, on_release, revision, read.opts) do
        {:ok, values} -> {:cont, {:ok, [{revision, values} | already]}}
        error -> {:halt, error}
      end
    end)
  end

  # The digest each revision between names; a revision that names none may run an image no
  # digest tells apart.
  defp digests(between) do
    digests = Enum.map(between, &recorded_digest(at(&1, ["image", "digest"])))
    if Enum.all?(digests, &is_binary/1), do: {:ok, digests}, else: :unnamed
  end

  # The repositories of EHOS's image the pending, the deployed and each revision between name: a
  # move between two registries changes it.
  defp repositories(values) do
    for %{} = values <- values,
        repository = at(values, ["image", "repository"]),
        is_binary(repository) and repository != "",
        uniq: true,
        do: repository
  end

  defp of_ehos?(image, repositories, digests),
    do:
      Enum.any?(repositories, &String.starts_with?(image, &1 <> "@")) or
        Enum.any?(digests, &by?(image, &1))

  defp by?(_image, nil), do: false
  defp by?(image, digest), do: String.ends_with?(image, "@" <> digest)

  # The images each Deployment in `ehos-system` names for its pods' containers.
  defp deployments(target) do
    args =
      kubectl_args(target, [
        "get",
        "deployments",
        "-n",
        @namespace,
        @request_timeout,
        "-o",
        "json"
      ])

    with {output, 0} <- target.runner.run("kubectl", args),
         {:ok, %{"items" => items}} when is_list(items) <- object_in(output) do
      {:ok, for(%{} = item <- items, do: images(item))}
    end
  end

  defp images(deployment) do
    pod = at(deployment, ["spec", "template", "spec"]) || %{}
    containers = List.wrap(pod["initContainers"]) ++ List.wrap(pod["containers"])
    for %{"image" => image} when is_binary(image) <- containers, do: image
  end

  defp deployed_of(revisions),
    do: revisions |> Enum.filter(&(&1.status == "deployed")) |> List.last()

  # The last revision, when it is not the one that runs, without the time `mark_of/1` keeps.
  defp last_of(revisions) do
    last = List.last(revisions)
    if last != deployed_of(revisions), do: Map.delete(last, :updated)
  end

  # The release's last revision, whatever its status, as `t:mark/0` says.
  defp mark_of([]), do: nil

  defp mark_of(revisions),
    do: revisions |> List.last() |> Map.take([:revision, :status, :updated])

  defp deployed_values(nil, _runner, _on_release, _opts), do: {:ok, nil}

  defp deployed_values(%{revision: revision}, runner, on_release, opts),
    do: values(runner, on_release, revision, opts)

  defp nothing_running(last) do
    %{
      running: :none,
      digest: nil,
      host: nil,
      sign_in: nil,
      four_eyes: nil,
      four_eyes_runs: nil,
      mail: nil,
      github_app: nil,
      github_app_owner: nil,
      second_factor_key_secret: nil,
      own_secrets: %{},
      own_database: [],
      allowed_domains: nil,
      allowed_image_prefixes: nil,
      external_databases: nil,
      external_under_development: nil,
      warnings: [],
      revision: nil,
      last: last
    }
  end

  # ehos-tools#2005: a history an earlier call of this run read, given back as `:history`.
  defp given_history(runner, on_release, opts) do
    case Keyword.get(opts, :history) do
      revisions when is_list(revisions) -> {:ok, revisions}
      nil -> history(runner, on_release, opts)
    end
  end

  # The release's revisions, oldest first; none when there is no release.
  defp history(runner, on_release, opts) do
    case helm_read(runner, ["history" | on_release], opts) do
      {output, 0} ->
        case last_json(output) do
          {:ok, revisions} when is_list(revisions) ->
            revisions(revisions, output)

          _other ->
            {:error,
             "`helm history` gave something other than the release's revisions:\n" <> output}
        end

      {output, status} = result when is_integer(status) ->
        if String.contains?(output, "release: not found"),
          do: {:ok, []},
          else: tunnel_hint(failure("helm", result), opts)

      {:error, :timeout} = result ->
        tunnel_hint(failure("helm", result), opts)

      result ->
        failure("helm", result)
    end
  end

  defp revisions(listed, output) do
    revisions =
      for %{"revision" => revision, "status" => status} = listed <- listed,
          is_integer(revision) and revision > 0 and is_binary(status) do
        description = listed["description"]

        %{
          revision: revision,
          status: status,
          description: if(is_binary(description), do: description, else: ""),
          updated: if(is_binary(listed["updated"]), do: listed["updated"])
        }
      end

    if length(revisions) == length(listed),
      do: {:ok, Enum.sort_by(revisions, & &1.revision)},
      else: {:error, "`helm history` gave a revision without its number or status:\n" <> output}
  end

  defp values(runner, on_release, revision, opts) do
    args = ["get", "values" | on_release] ++ ["--revision", "#{revision}"]

    case helm_read(runner, args, opts) do
      {output, 0} ->
        case last_json(output) do
          {:ok, values} when is_map(values) or is_nil(values) ->
            {:ok, values || %{}}

          _other ->
            # Not printed: it can hold the values, and a value can be a secret.
            {:error, "`helm get values` gave something other than the release's values"}
        end

      {_output, status} = result when is_integer(status) ->
        tunnel_hint(failure("helm", result), opts)

      {:error, :timeout} = result ->
        tunnel_hint(failure("helm", result), opts)

      result ->
        failure("helm", result)
    end
  end

  # eh-os D-128, ehos-tools#350: what the revision gave the governance plane's server, which the
  # chart decides when no value is given, from the objects it applied. Not read, it is not said:
  # what runs is still upgraded.
  defp four_eyes_runs(runner, release, revision) do
    with {output, 0} <-
           helm_read(runner, ["get", "manifest" | release] ++ ["--revision", "#{revision}"]),
         [_line, value] <-
           Regex.run(~r/- name: EHOS_PROMOTION_FOUR_EYES\n\s+value: "(true|false)"/, output) do
      value == "true"
    else
      _unsaid -> nil
    end
  end

  defp tunnel_hint({:error, message}, opts),
    do: {:error, Failure.added(message, "\n" <> reach_hint(opts))}

  # How the operator reaches the cluster again: a server through its tunnel, the installation
  # `local` once its cluster runs (eh-os D-268).
  defp reach_hint(opts) do
    if local_path?(opts),
      do: "Is the cluster on this computer running? #{suggested(opts, "start")} starts it.",
      else: "Is the tunnel open? #{tunnel_command(opts)} opens it."
  end

  # What to check where the cluster can be one without a tunnel, and no `:server_command` is given.
  defp connection_hint({:error, message}),
    do:
      {:error,
       Failure.added(
         message,
         " Make sure that the server runs and, if you connect through a tunnel, that the tunnel " <>
           "is open. Then run the command again."
       )}

  # The command that opens the tunnel, quoted, as the operator runs the server's commands
  # (`:server_command`), and naming the installation when the caller asks (`:name_in_commands`):
  # without it, the command reaches whichever installation is the operator's default.
  defp tunnel_command(opts), do: suggested(opts, "tunnel")

  # A command of the server's to suggest, quoted, built as `tunnel_command/1` says.
  defp suggested(opts, subcommand), do: "`#{command(opts, subcommand)}`"

  # The same command on a line of its own, for a report's next commands.
  defp command(opts, subcommand),
    do: "#{required!(opts, :server_command)} #{subcommand}#{named(opts)}"

  defp named(opts) do
    if Keyword.get(opts, :name_in_commands, false),
      do: " #{required!(opts, :name_option)} #{Keyword.get(opts, :name, "trial")}",
      else: ""
  end

  # helm prints its answer as one line of JSON, `null` for no values, among any warnings it gives:
  # the last line that is JSON is it.
  defp last_json(output) do
    output
    |> String.split("\n", trim: true)
    |> Enum.reverse()
    |> Enum.find_value(:error, fn line ->
      case Jason.decode(line) do
        {:ok, value} -> {:ok, value}
        {:error, _} -> nil
      end
    end)
  end

  defp recorded(values) do
    {external, warnings} = ExternalDatabases.read_back(at(values, ["dataResources", "external"]))

    %{
      running: running(values),
      digest: recorded_digest(at(values, ["image", "digest"])),
      host: recorded_host(at(values, ["governance", "host"])),
      sign_in: sign_in(values),
      four_eyes: four_eyes(values),
      mail: mail(values),
      github_app: github_app_read(at(values, ["governance", "github", "app", "clientId"])),
      github_app_owner: owner_read(at(values, ["governance", "github", "app", "owner"])),
      second_factor_key_secret:
        secret_name(at(values, ["governance", "secondFactorKey", "existingSecret"])),
      own_secrets: own_secrets(values),
      own_database: own_database(values),
      allowed_domains: allowed_domains(values),
      allowed_image_prefixes:
        ImagePrefixes.extra(at(values, ["environments", "allowedImagePrefixes"])),
      external_databases: external,
      external_under_development:
        under_development(at(values, ["dataResources", "externalUnderDevelopment"])),
      warnings: warnings
    }
  end

  # eh-os D-170: read as the chart reads it, which takes a list only when this is "true".
  defp under_development(nil), do: nil
  defp under_development(value), do: value in [true, "true"]

  defp running(%{"installed" => %{"version" => v, "image" => i, "chart" => c} = installed})
       when is_binary(v) and is_binary(i) and is_binary(c),
       do: Map.take(installed, ["version", "image", "chart"])

  defp running(_nothing), do: :unknown

  defp recorded_digest(digest) when is_binary(digest),
    do: if(digest =~ ~r/\Asha256:[0-9a-f]{64}\z/, do: digest)

  defp recorded_digest(_none), do: nil

  # `host/3` refuses `ehos.localhost`, which only `local` is given (eh-os D-268).
  defp recorded_host(@local_host), do: @local_host

  defp recorded_host(host) when is_binary(host),
    do: if(match?({:ok, _}, host(host)), do: host)

  defp recorded_host(_none), do: nil

  # eh-os D-105: read as the chart reads it, so a value set by hand with `helm --set`, as an
  # installation of one person had to before ehos-tools#296, is kept too: only `false` turns four
  # eyes off, anything else keeps them on.
  defp four_eyes(values) do
    case at(values, ["governance", "promotion", "fourEyes"]) do
      nil -> nil
      value -> value not in [false, "false"]
    end
  end

  # eh-os D-155: a list of names, as `server/1` writes it; anything else is the chart's to refuse,
  # and is not carried into the next install.
  defp allowed_domains(values) do
    case at(values, ["environments", "domains", "allowed"]) do
      [_ | _] = domains -> if Enum.all?(domains, &is_binary/1), do: domains
      _none -> nil
    end
  end

  # eh-os D-113: what `server/1` wrote, each value as the chart takes it; anything else is not
  # carried into the next install, which then runs the chart's default for it.
  defp sign_in(values) do
    case at(values, ["governance", "signIn"]) do
      %{} = given ->
        limits =
          for {key, value} <- given,
              key in ["absolute", "idle"],
              is_binary(value) and sign_in_limit?(value),
              into: %{},
              do: {key, value}

        if limits == %{}, do: nil, else: limits

      _none ->
        nil
    end
  end

  @doc """
  Whether `value` is a sign-in limit the chart takes (eh-os D-113): whole hours or days, `12h` or
  `30d`, at most four digits.
  """
  @spec sign_in_limit?(String.t()) :: boolean()
  def sign_in_limit?(value) when is_binary(value), do: value =~ ~r/\A[1-9][0-9]{0,3}[hd]\z/
  def sign_in_limit?(_value), do: false

  # eh-os D-36: what `server/1` wrote, as the chart takes it, the port the chart's 587 where none
  # was written; none where the revision sends no mail. Settings `server/1` would not have written,
  # as a hand-made `helm --set` may leave them (a sender or port it would refuse, TLS turned off,
  # the password in another Secret), are `:unreadable`, never none or a map without them: the next
  # install would otherwise turn mail off, or TLS back on, without a word.
  defp mail(values) do
    from = at(values, ["governance", "mail", "from"])
    host = at(values, ["governance", "mail", "smtp", "host"])
    port = at(values, ["governance", "mail", "smtp", "port"]) || 587
    username = at(values, ["governance", "mail", "smtp", "username"])
    tls = at(values, ["governance", "mail", "smtp", "tls"])
    secret = at(values, ["governance", "mail", "smtp", "password", "secretName"])

    with true <- host not in [nil, ""] || :none,
         # TLS turned off, or the password kept elsewhere, by hand: never undone without a word.
         true <- tls in [nil, true] and secret in [nil, "", @smtp_secret],
         true <- mail_host?(host) and mail_address?(from),
         true <- is_integer(port) and port in 1..65_535,
         true <- username in [nil, ""] or mail_username?(username) do
      smtp = %{"host" => host, "port" => port}
      smtp = if username in [nil, ""], do: smtp, else: Map.put(smtp, "username", username)
      %{"from" => from, "smtp" => smtp}
    else
      :none -> nil
      _not_written_here -> :unreadable
    end
  end

  # eh-os D-222: the client id the chart was given, empty for none. One `server/1` would not have
  # written, as a hand-made `helm --set` may leave it, is `:unreadable`, never none: the next
  # install would otherwise remove the app without a word.
  defp github_app_read(id) when id in [nil, ""], do: nil

  defp github_app_read(id) when is_binary(id),
    do: if(github_client_id?(id), do: id, else: :unreadable)

  defp github_app_read(_other), do: :unreadable

  # eh-os D-237: the chart refuses to render any other value, so a revision that deployed holds
  # an organization's name or none.
  defp owner_read(owner), do: if(github_owner?(owner), do: owner)

  # eh-os D-257: empty for the Secret the chart makes. Helm's `--set` reads a name of digits as a
  # number and `true` as a boolean, which the chart writes as text, so the revision runs with that
  # Secret; it takes 0 and false as empty. Helm reads a number as a 64-bit float, which cannot
  # keep every integer above 2^53, and the text of a float with an exponent is Go's own.
  @exact_integer 9_007_199_254_740_992

  defp secret_name(empty) when empty in [nil, "", 0, false], do: nil
  defp secret_name(true), do: "true"
  defp secret_name(name) when is_binary(name), do: name

  defp secret_name(name) when is_integer(name) and abs(name) < @exact_integer,
    do: Integer.to_string(name)

  defp secret_name(name) when is_float(name) do
    text = Float.to_string(name)
    if String.contains?(text, "e"), do: :unreadable, else: text
  end

  defp secret_name(_other), do: :unreadable

  defp own_secrets(values) do
    for path <- @own_secrets,
        value = own_secret(path, at(values, String.split(path, "."))),
        into: %{},
        do: {path, value}
  end

  # The chart writes this id as text whatever it is, so 0 and false are ids, not empty.
  defp own_secret("secrets.seal.currentKeyId", id) when id in [0, false], do: to_string(id)
  defp own_secret(_path, value), do: secret_name(value)

  defp own_database(values) do
    turned_off = if database_made?(values), do: [], else: [@database_enabled]
    turned_off ++ Enum.filter(@database_secrets, &secret_name(at(values, String.split(&1, "."))))
  end

  # As the chart's template reads it: on by default, and off for each value Go takes as empty. A
  # `null` is one too, since Helm then takes the chart's default away.
  defp database_made?(values) do
    case at(values, ["governance", "database", "cloudnativepg"]) do
      %{"enabled" => enabled} -> enabled not in [nil, false, 0, "", [], %{}]
      _not_given -> true
    end
  end

  defp with_failed(installed, read) do
    with {:ok, changes} <- failed_changes(installed, read),
         {:ok, removed} <- removed(installed, read) do
      unchecked = unchecked(read)

      {:ok,
       Map.merge(installed, %{
         warnings:
           installed.warnings ++ not_checked(unchecked) ++ Enum.flat_map(changes, &left_out/1),
         failed_seal: failed_seal(changes),
         removed: removed,
         unchecked: unchecked
       })}
    end
  end

  # The chart's own values, which a revision may also spell out: the same key as none given.
  @seal_defaults %{
    "secrets.seal.existingSecret" => @openbao_seal,
    "secrets.seal.currentKeyId" => "ehos-1"
  }

  # The Secrets the chart makes when no name is given: the same Secret as none given.
  @chart_secrets %{
    "governance.secondFactorKey.existingSecret" => @second_factor_key,
    "governance.signingKeys.existingSecret" => "ehos-governance-signing-keys",
    "governance.secretKeyBase.existingSecret" => "ehos-governance-secret-key-base",
    "telemetry.store.existingSecret" => "ehos-telemetry-store"
  }

  # ehos-tools#1805: the settings are those of the revision that runs, so a name first set in a
  # later one that failed is left out of the next install. Each since is read, whatever its
  # status: one that ehosctl wrote after it no longer has the name, and a rollback that failed
  # leaves it superseded. `unchecked/1` tells those not read. One without a name the running one
  # has loses none, but OpenBao's key is another then too. One that cannot be read may have
  # changed OpenBao's key, so nothing is said to run.
  defp failed_changes(running, %{last: %{status: "failed"}} = read) do
    on_release = read.release ++ ["--output", "json"]

    read
    |> later()
    |> Enum.reduce_while({:ok, []}, fn %{revision: revision}, {:ok, changes} ->
      case values(read.runner, on_release, revision, read.opts) do
        {:ok, values} ->
          change = change(revision, values, running)
          {:cont, {:ok, changes ++ [change]}}

        error ->
          {:halt, error}
      end
    end)
  end

  defp failed_changes(_running, _read), do: {:ok, []}

  # What the revision has that `running` does not: the names, and whether OpenBao's differ.
  defp change(revision, values, running) do
    kept = with_seal_defaults(secret_names(running))
    names = secret_names(recorded(values))

    %{
      revision: revision,
      names: Map.to_list(names) -- Map.to_list(Map.merge(@chart_secrets, kept)),
      seal?: seal(with_seal_defaults(names)) != seal(kept)
    }
  end

  # ehos-tools#1811: `helm uninstall --keep-history` leaves the last revision, whose keys the data
  # of OpenBao may still need. An older revision says nothing of what was used last.
  defp removed(running, %{last: %{status: "uninstalled", revision: revision}} = read) do
    on_release = read.release ++ ["--output", "json"]

    with {:ok, values} <- values(read.runner, on_release, revision, read.opts) do
      case change(revision, values, running) do
        %{names: [], seal?: false} -> {:ok, nil}
        %{names: names} -> {:ok, %{revision: revision, names: Enum.map(names, &named_value/1)}}
      end
    end
  end

  defp removed(_running, _read), do: {:ok, nil}

  # The newest `@between_read`, more than the 10 revisions Helm keeps by default.
  defp later(read) do
    read.revisions
    |> Enum.filter(&(&1.revision > (read.revision || 0)))
    |> Enum.take(-@between_read)
  end

  # Helm removes the oldest revisions past its history's limit, but never the deployed one. They
  # are not refused: many failed upgrades in a row are enough for it, and the only way out, a
  # rollback, is the step that could keep OpenBao from its data.
  defp unchecked(%{last: %{status: "failed", revision: last}} = read) do
    first = (read.revision || 0) + 1
    Enum.to_list(first..last//1) -- Enum.map(later(read), & &1.revision)
  end

  defp unchecked(_read), do: []

  # A server's caller asks before it installs; `local` refuses unless its caller agreed, so it
  # names that way on.
  defp not_checked(revisions, advice \\ "Finish that change with Helm first.")

  defp not_checked([], _advice), do: []

  defp not_checked(revisions, advice) do
    [
      {"ehosctl did not check #{numbered(revisions)}.",
       "Helm no longer has each of them, or there are too many to read. If a person changed the " <>
         "key of OpenBao in one, and that change did not succeed, OpenBao can use another key " <>
         "than ehosctl gives it. " <> advice}
    ]
  end

  defp numbered([revision]), do: "revision #{revision} of Helm"

  defp numbered([first | _] = revisions),
    do: "#{length(revisions)} revisions of Helm, from #{first} to #{List.last(revisions)}"

  defp with_seal_defaults(names), do: Map.merge(@seal_defaults, names)

  defp seal(names), do: Map.filter(names, fn {path, _value} -> seal?(path) end)

  defp seal?(path), do: String.starts_with?(path, "secrets.seal.")

  defp left_out(%{names: []}), do: []

  defp left_out(%{revision: revision, names: names}),
    do: [
      {"A change to EHOS, revision #{revision} of Helm, did not succeed. ehosctl does not keep " <>
         "what it set: #{Enum.map_join(names, ", ", &named_value/1)}.",
       "ehosctl takes its settings from the last revision that Helm deployed. If EHOS must use " <>
         "what that change set, set it again with Helm after this command."}
    ]

  # The last of `changes` that gave OpenBao another Secret or id, or left one out.
  defp failed_seal(changes) do
    changes
    |> Enum.filter(& &1.seal?)
    |> List.last()
    |> then(&(&1 && &1.revision))
  end

  defp secret_names(%{own_secrets: own, second_factor_key_secret: nil}), do: own

  defp secret_names(%{own_secrets: own, second_factor_key_secret: name}),
    do: Map.put(own, "governance.secondFactorKey.existingSecret", name)

  # Whoever ran Helm wrote the value: only one that can be a name or an id is shown.
  defp named_value({path, value}) do
    if is_binary(value) and value =~ ~r/\A[A-Za-z0-9_.-]{1,253}\z/,
      do: "#{path}=#{value}",
      else: "#{path}, with a value not shown"
  end

  @doc """
  Whether `value` is the name of a GitHub organization, as the chart takes it for
  `governance.github.app.owner` (eh-os D-237): letters, digits and single inner hyphens, at most
  39.

      iex> EhosPlatform.Install.github_owner?("Client-Org")
      true

      iex> EhosPlatform.Install.github_owner?("client--org")
      false
  """
  @spec github_owner?(term()) :: boolean()
  def github_owner?(value),
    do:
      is_binary(value) and String.length(value) <= 39 and
        value =~ ~r/\A[A-Za-z0-9]+(-[A-Za-z0-9]+)*\z/

  @doc """
  Whether `value` is a client id `server/1` writes for a GitHub App (eh-os D-222): GitHub's,
  such as `Iv23liAbC`, of letters, digits, dots, hyphens and underscores, at most 100.
  """
  @spec github_client_id?(term()) :: boolean()
  def github_client_id?(value),
    do: is_binary(value) and value =~ ~r/\A[A-Za-z0-9._-]{1,100}\z/

  # A DNS label: letters, digits and inner hyphens, at most 63 of them.
  @label "[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"

  @doc """
  Whether `value` is an SMTP server's host EHOS takes: a DNS name, its labels separated by single
  dots. The mailer checks the server's certificate against it.
  """
  @spec mail_host?(term()) :: boolean()
  def mail_host?(value) when is_binary(value),
    do: byte_size(value) <= 253 and value =~ ~r/\A#{@label}(?:\.#{@label})*\z/

  def mail_host?(_value), do: false

  @doc """
  Whether `value` is an address EHOS may send mail from: printable ASCII, one `@` between a local
  part and a DNS name, and no space, quote, angle bracket or comma, which would change the header.
  An address beyond ASCII would need SMTPUTF8, which EHOS's mailer does not ask for.
  """
  @spec mail_address?(term()) :: boolean()
  def mail_address?(value) when is_binary(value) do
    with true <- byte_size(value) <= 254,
         [local, domain] <- String.split(value, "@"),
         # A dot-atom: dots only between atext, never first, last or doubled.
         true <- local =~ ~r/\A[!#-'*+\-\/-9=?A-Z^-~]+(?:\.[!#-'*+\-\/-9=?A-Z^-~]+)*\z/,
         true <- byte_size(local) <= 64,
         true <- mail_host?(domain) and String.contains?(domain, ".") do
      true
    else
      _not_an_address -> false
    end
  end

  def mail_address?(_value), do: false

  @doc "Whether `value` is an SMTP user EHOS takes: printable ASCII without spaces, at most 254."
  @spec mail_username?(term()) :: boolean()
  def mail_username?(value) when is_binary(value),
    do: byte_size(value) <= 254 and value =~ ~r/\A[!-~]+\z/

  def mail_username?(_value), do: false

  # A value under `keys` of nested maps, or `nil` where any of them is something else.
  defp at(value, []), do: value
  defp at(%{} = map, [key | keys]), do: at(Map.get(map, key), keys)
  defp at(_value, _keys), do: nil

  # The release command waits for the governance database and boots EHOS's code; a tunnel that is
  # wedged would otherwise keep `kubectl exec` waiting for ever.
  @invite_timeout :timer.minutes(2)

  @typedoc """
  What EHOS printed when it invited a person (`invite/1`):

    * `:invited` — its line that says whom it invited and for how long the link signs them in;
    * `:link` — the link, which signs them in once: a password;
    * `:administrator` — its line that says the person became the platform's administrator, since
      nobody was (eh-os D-37), or `nil`;
    * `:interrupted` — when kubectl failed after EHOS printed the link, a warning that says so,
      `{head, explanation}`,
      since what EHOS printed after the link, its administrator's line among it, may be missing;
      else `nil`.
  """
  @type invited :: %{
          invited: String.t(),
          link: String.t(),
          administrator: String.t() | nil,
          interrupted: {String.t(), String.t()} | nil
        }

  @doc """
  Invites the person `:email` names on an installation's server, and returns the link EHOS
  printed, which signs them in once, within 15 minutes (eh-os D-35).

  It is EHOS's release command, `bin/ehos eval` of `Ehos.Release.invite/1`, run with `kubectl
  exec` in the governance container, through the kubeconfig `tunnel` wrote in `~/.ehos/<name>`
  and its context `ehos-<name>`. When nobody is the platform's administrator yet, EHOS makes the
  person invited it. A person who has joined is not refused, as EHOS's API and console refuse
  them: the link signs them in again, which is how one who forgot their password gets back in
  while the installation sends no mail (eh-os#441).

  The address goes into the expression EHOS evaluates, so it is checked with `email/1` and written
  as an Elixir string literal by `invite_expression/1`, never pasted into the code.

  The link is returned, and written nowhere: whoever reads it can sign in as that person.

  ## Options

    * `:email` — the person's address (required).
    * `:name`, `:home`, `:runner`, `:server_command`, `:name_option`, `:name_in_commands` — as
      for `server/1`.
  """
  @spec invite(keyword()) :: {:ok, invited()} | {:error, Failure.message()}
  def invite(opts) do
    name = Keyword.get(opts, :name, "trial")
    dir = opts |> Keyword.get(:home, "~/.ehos") |> Env.expand(opts) |> Path.join(name)
    runner = Keyword.get(opts, :runner, CommandRunnerImpl)

    with true <- Server.valid_name?(name) || {:error, Server.name_rule()},
         {:ok, expression} <- invite_expression(required!(opts, :email)),
         {:ok, kubeconfig} <- kubeconfig(dir, tunnel_command(opts)) do
      args = [
        "--kubeconfig",
        kubeconfig,
        "--context",
        "ehos-#{name}",
        "--namespace",
        @namespace,
        "exec",
        "deployment/ehos-governance",
        "--container",
        "governance",
        "--",
        "bin/ehos",
        "eval",
        expression
      ]

      "kubectl"
      |> runner.run_bounded(args, @invite_timeout)
      |> invited(opts)
    end
  end

  @doc """
  `email` when it is an address EHOS could take for a person, as eh-os's `Ehos.Accounts.Person`
  checks one: an `@` with something on each side and no other, no space, comma or semicolon, at
  most 160 characters. It refuses more than EHOS does: bytes that are not UTF-8, and a control
  or format character, a line or paragraph separator, or a space of Unicode's, such as U+00A0.
  EHOS would take those, but a terminal acts on them, or they hide or reorder the text around
  them, and an address that holds one, pasted by mistake, would be invited as another person.

  This refuses early what EHOS would refuse. What keeps an address from running as code is
  `invite_expression/1`'s string literal, which takes a quote, a backslash or `\#{` as they are.

      iex> EhosPlatform.Install.email("ada@example.com")
      {:ok, "ada@example.com"}

      iex> EhosPlatform.Install.email("ada@example.com,alan@example.com")
      {:error, ~S|"ada@example.com,alan@example.com" is not an email address EHOS takes: one @ with something on each side, and no space, comma or semicolon|}
  """
  @spec email(String.t()) :: {:ok, String.t()} | {:error, Failure.message()}
  def email(email) when is_binary(email) do
    cond do
      not printable?(email) or String.match?(email, ~r/\p{Z}/u) ->
        {:error,
         "#{inspect(email)} is not an email address EHOS takes: it holds bytes that are not " <>
           "UTF-8, a control or formatting character, or a space"}

      # EHOS's own expression, without Unicode's classes, as EHOS runs it.
      not String.match?(email, ~r/\A[^@,;\s]+@[^@,;\s]+\z/) ->
        {:error,
         "#{inspect(email)} is not an email address EHOS takes: one @ with something on each " <>
           "side, and no space, comma or semicolon"}

      # Counted in code points, as EHOS counts them.
      length(String.codepoints(email)) > 160 ->
        {:error, "The email address is longer than the 160 characters EHOS takes"}

      true ->
        {:ok, email}
    end
  end

  @doc """
  The Elixir expression EHOS evaluates to invite `email` (`invite/1`), once `email/1` has taken
  it: a call of `Ehos.Release.invite/1` whose one argument is a string literal, written by
  `inspect/2`, which escapes a quote, a backslash and `\#{`. The expression is parsed back before
  it is returned, and must be that call with that very string and nothing else.

      iex> EhosPlatform.Install.invite_expression(~S|a"b@example.com|)
      {:ok, ~S|Ehos.Release.invite("a\\"b@example.com")|}
  """
  @spec invite_expression(String.t()) :: {:ok, String.t()} | {:error, Failure.message()}
  def invite_expression(email) do
    with {:ok, email} <- email(email) do
      expression = "Ehos.Release.invite(" <> inspect(email, printable_limit: :infinity) <> ")"

      case Code.string_to_quoted(expression) do
        {:ok, {{:., _, [{:__aliases__, _, [:Ehos, :Release]}, :invite]}, _, [^email]}} ->
          {:ok, expression}

        _other ->
          {:error, "#{inspect(email)} cannot be written as an Elixir string for EHOS to take"}
      end
    end
  end

  # What `Ehos.Release.invite/1` printed, read whatever kubectl's exit status: a stream that
  # broke after EHOS printed the link still invited the person, and the link is theirs.
  defp invited({output, status}, opts) when is_integer(status) do
    email = required!(opts, :email)

    case {printed(output), status} do
      {{:ok, invited}, 0} ->
        {:ok, invited}

      {{:ok, invited}, status} ->
        {:ok,
         %{
           invited
           | interrupted:
               {"kubectl failed with exit status #{status} after EHOS printed the link.",
                "What EHOS said after the link may be missing. If nobody was the administrator " <>
                  "of the platform, this person is now."}
         }}

      {:error, 0} ->
        {:error,
         "EHOS ran the invitation of #{email} but printed no sign-in link in the form this " <>
           "version knows. What it printed is below; a link in it is a password, for that " <>
           "person alone:\n" <> output}

      {:error, status} ->
        # An exception EHOS raised, as `Ehos.Release.invite/1` raises for a person who is
        # disabled or an address it refuses: its first line says why. Anything else is said as
        # kubectl printed it, but for a sign-in link, which is a password.
        case Regex.run(~r/^\*\* (\(.+)$/m, output) do
          [_line, raised] ->
            {:error, "EHOS did not invite #{email}: #{hidden(raised)}"}

          nil ->
            tunnel_hint(failure("kubectl", {hidden(output), status}), opts)
        end
    end
  end

  defp invited({:error, :timeout}, opts),
    do:
      tunnel_hint(
        {:error,
         "kubectl did not finish within #{div(@invite_timeout, 60_000)} minutes, and no link " <>
           "reached ehosctl. EHOS may still have invited them, and made them administrator if nobody was: " <>
           "run it again for a link."},
        opts
      )

  defp invited(result, _opts), do: failure("kubectl", result)

  # EHOS's line that names the person, then the link: on a later line, not always the next, since
  # stdout and stderr come through kubectl as two streams and a log line may fall between them.
  # Then one more line when the person became administrator.
  defp printed(output) do
    lines = output |> String.replace("\r\n", "\n") |> String.split("\n")

    with [invited_line | rest] <-
           Enum.drop_while(lines, &(not String.starts_with?(&1, "Invited "))),
         true <- String.ends_with?(invited_line, ":") and printable?(invited_line),
         link when is_binary(link) <- rest |> Enum.map(&String.trim/1) |> Enum.find(&link?/1) do
      administrator =
        Enum.find(
          rest,
          &(String.starts_with?(&1, "Nobody was administrator yet:") and printable?(&1))
        )

      {:ok, %{invited: invited_line, link: link, administrator: administrator, interrupted: nil}}
    else
      _unrecognized -> :error
    end
  end

  # `text` with any sign-in link's token hidden.
  defp hidden(text), do: String.replace(text, ~r{/people/log-in/\S+}, "/people/log-in/[hidden]")

  # The length of the token EHOS writes into a sign-in link: 32 random bytes, in URL-safe Base64
  # without padding (eh-os's `Ehos.Accounts.PersonToken`).
  @token_size 43

  # The link EHOS's log-in page takes, as `Ehos.Release` writes it: an http or https URL to a
  # host, whose path is the log-in page's followed by the token.
  defp link?(link) do
    # A token cut short, as a stream broken in the middle of the line leaves it, is not one.
    printable?(link) and String.match?(link, ~r{/people/log-in/[A-Za-z0-9_-]+\z}) and
      match?(
        {:ok,
         %URI{
           scheme: scheme,
           host: host,
           path: "/people/log-in/" <> token,
           query: nil,
           fragment: nil
         }}
        when scheme in ["http", "https"] and is_binary(host) and host != "" and
               byte_size(token) >= @token_size,
        URI.new(link)
      )
  end

  # Text a terminal shows as it is: UTF-8, with no control character, which could move the cursor
  # or rewrite a line, and no format character or separator, which reorders or breaks the text.
  defp printable?(text),
    do:
      String.valid?(text) and String.printable?(text) and
        not String.match?(text, ~r/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u)

  defp kubeconfig(dir, tunnel, local? \\ false) do
    path = Path.join(dir, "kubeconfig")

    cond do
      File.exists?(path) -> {:ok, path}
      local? -> {:error, "#{path} is missing. Make the cluster on this computer first"}
      true -> {:error, "#{path} is missing. Open the tunnel first: #{tunnel}"}
    end
  end

  # eh-os D-268: `server/1` installing `local`, a cluster on this computer reached with no tunnel,
  # whose `:server_command` has `start`. Only `local` may give `:localhost`; a reader such as
  # `installed/1` keeps a server's words, whatever the name.
  defp local_path?(opts), do: Keyword.get(opts, :localhost) == true

  # eh-os D-268: `local` serves at `ehos.localhost`, which `host/1` refuses for a server.
  defp console_host(opts, dir, tunnel) do
    if Keyword.get(opts, :localhost) == true,
      do: {:ok, @local_host},
      else: host(opts, dir, tunnel)
  end

  defp host(opts, dir, tunnel) do
    case Keyword.get(opts, :host) do
      nil ->
        case address_in(dir) do
          nil ->
            {:error,
             "The server's address is unknown: open the tunnel first (#{tunnel}), " <>
               "or give --host"}

          address ->
            {:ok, sslip_host(address)}
        end

      host ->
        host(host)
    end
  end

  @doc """
  The IPv4 address the installation's tunnel last went to, as `tunnel` recorded it in
  `tunnel.json`, or `nil`. Options `:name` and `:home`, as `server/1`'s.
  """
  @spec tunnel_address(keyword()) :: String.t() | nil
  def tunnel_address(opts) do
    opts
    |> Keyword.get(:home, "~/.ehos")
    |> Env.expand(opts)
    |> Path.join(Keyword.get(opts, :name, "trial"))
    |> address_in()
  end

  # Read as `tunnel` reads its own record: a small regular file alone (eh-os#285).
  defp address_in(dir) do
    with %{"address" => address} when is_binary(address) <-
           Server.read_tunnel(Path.join(dir, "tunnel.json")),
         {:ok, _ip} <- :inet.parse_ipv4strict_address(String.to_charlist(address)) do
      address
    else
      _none -> nil
    end
  end

  @doc """
  The console's host sslip.io answers with `address`, the one a first install takes.

      iex> EhosPlatform.Install.sslip_host("92.5.3.194")
      "ehos.92-5-3-194.sslip.io"
  """
  @spec sslip_host(String.t()) :: String.t()
  def sslip_host(address), do: "ehos.#{String.replace(address, ".", "-")}.sslip.io"

  @doc """
  The address a console's host of sslip.io names, `ehos.<a-b-c-d>.sslip.io`, or `nil` for any other
  host.

      iex> EhosPlatform.Install.sslip_address("ehos.92-5-3-194.sslip.io")
      "92.5.3.194"

      iex> EhosPlatform.Install.sslip_address("ehos.example.org")
      nil
  """
  @spec sslip_address(String.t() | nil) :: String.t() | nil
  def sslip_address(host) when is_binary(host) do
    case Regex.run(~r/\Aehos\.(\d{1,3}(?:-\d{1,3}){3})\.sslip\.io\z/, host) do
      [_, dashed] -> String.replace(dashed, "-", ".")
      nil -> nil
    end
  end

  def sslip_address(_host), do: nil

  # A host written into the CA's name constraints, its admission policy's CEL and the CoreDNS
  # rule's regular expression, and into helm's `--set`: lowercase DNS labels alone, three or more,
  # so no quote, comma, brace or regular expression's character gets in, and no name as broad as a
  # public suffix.
  defp host(host) do
    label = "[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?"
    # The last label starts with a letter, so no IP address reads as a name.
    top = "[a-z]([-a-z0-9]{0,61}[a-z0-9])?"

    if String.length(host) <= 253 and host =~ ~r/\A(#{label}\.){2,}#{top}\z/,
      do: {:ok, host},
      else:
        {:error,
         "--host must be a lowercase DNS name of three labels or more, such as ehos.example.org"}
  end

  # The CPUs and memory the nodes have are read with them, on one line, for `room/3`.
  defp reachable(target, opts) do
    capacity = "{.items[*].status.capacity.cpu}/{.items[*].status.capacity.memory}"
    args = ["get", "nodes", "-o", "jsonpath=" <> capacity]

    case target.runner.run("kubectl", kubectl_args(target, args)) do
      {output, 0} ->
        room(target, opts, output)
        recent_kubernetes(target)

      {output, status} when is_integer(status) and target.local? ->
        {:error,
         "The cluster on this computer does not answer (exit status #{status}). Start it with " <>
           "#{suggested(opts, "start")}:\n" <> output}

      {output, status} when is_integer(status) ->
        {:error,
         "The cluster does not answer through the tunnel (exit status #{status}). Open it with " <>
           "#{tunnel_command(opts)}:\n" <> output}

      result ->
        failure("kubectl", result)
    end
  end

  # eh-os D-241: 130% of the most memory the reference installation was measured to use. EHOS's pods
  # request about one CPU, so an application's pods and its grants Job need a second.
  @minimum_memory_mib 4952
  @minimum_millicores 2000
  # The size a provider sells that has the minimum once the kernel kept its part.
  @enough_memory_gb 6

  @doc """
  The smallest server EHOS is meant to run on (eh-os D-241): its memory in MiB and its CPU in
  millicores, both as the node reports what it has (`status.capacity`), not what it has left to
  allocate. `server/1` warns below either, and goes on. A caller that holds what EHOS requests to
  this server reads it from here.

      iex> EhosPlatform.Install.minimum_server()
      %{memory_mib: 4952, millicores: 2000}
  """
  @spec minimum_server() :: %{memory_mib: pos_integer(), millicores: pos_integer()}
  def minimum_server,
    do: %{memory_mib: @minimum_memory_mib, millicores: @minimum_millicores}

  # eh-os D-241, eh-os#892: on one CPU, an application's grants Job, and the second copy a rollout
  # starts, are never scheduled, and its deployment waits. Said, not refused: a cluster sized
  # otherwise may still fit one small application. What the node has is compared, since the memory
  # k3s reserves for itself is part of the minimum. A size not read or not understood is not judged.
  defp room(target, opts, output) do
    {millicores, memory} = capacity(output)

    short =
      Enum.reject([short_of_cpu(millicores), short_of_memory(memory)], &is_nil/1)

    if short != [] do
      target.progress.(
        {:warning,
         "The nodes of the cluster have #{all(short, :has)}, and EHOS needs at least " <>
           "#{all(short, :needs)}.",
         Enum.map_join(short, " ", & &1.risk) <> " " <> more_room(target, opts, short)}
      )
    end

    :ok
  end

  defp more_room(%{local?: true}, _opts, short),
    do:
      "Give Docker on this computer #{all(short, :give)}. Docker Desktop sets them in its " <>
        "settings, under Resources."

  defp more_room(_target, opts, short),
    do:
      "Give the server #{all(short, :give)}. On Oracle, run " <>
        suggested(opts, "up " <> Enum.map_join(short, " ", & &1.oracle)) <> "."

  defp all(short, part), do: Enum.map_join(short, " and ", &Map.fetch!(&1, part))

  defp short_of_cpu(millicores)
       when is_integer(millicores) and millicores < @minimum_millicores do
    cpus = div(@minimum_millicores, 1000)

    %{
      has: "#{millicores}m of CPU",
      needs: "#{@minimum_millicores}m",
      risk:
        "Kubernetes may then never schedule the grants Job of an application and its rollouts.",
      give: "#{cpus} CPUs or more",
      oracle: "--ocpus #{cpus}"
    }
  end

  defp short_of_cpu(_enough_or_unknown), do: nil

  defp short_of_memory(bytes)
       when is_integer(bytes) and bytes < @minimum_memory_mib * 1_048_576 do
    %{
      has: "#{div(bytes, 1_048_576)} MiB of memory",
      needs: "#{@minimum_memory_mib} MiB",
      risk:
        "The memory may then run out during an upgrade or a deployment, and Kubernetes stops pods.",
      give: "#{@enough_memory_gb} GB of memory or more",
      oracle: "--memory-gb #{@enough_memory_gb}"
    }
  end

  defp short_of_memory(_enough_or_unknown), do: nil

  # The nodes' CPU in millicores and memory in bytes, each nil when it cannot be read.
  defp capacity(output) do
    case output |> last_line() |> String.split("/") do
      [cpu, memory] -> {millicores(cpu), memory_bytes(memory)}
      _other -> {nil, nil}
    end
  end

  defp last_line(output), do: output |> String.split("\n", trim: true) |> List.last("")

  @recent_minor 37

  # eh-os D-148, eh-os#923: on Kubernetes 1.36 and before, EHOS's isolation policy, once deleted
  # and made again on a running API server, refuses every new environment's pods until the API
  # server restarts; 1.37 fixed it. Said, not refused, as `room/3` says: a cluster ehosctl did not
  # make is its owner's to upgrade (eh-os D-79). The API server's own `/version` is read, since the
  # bug is its own: `kubectl version` adds the client's, and a warning after its JSON when the two
  # are more than a minor apart. One not read or not understood is not judged.
  defp recent_kubernetes(target) do
    args = ["get", "--raw", "/version", "--request-timeout=10s"]

    with {output, 0} <- target.runner.run("kubectl", kubectl_args(target, args)),
         {major, minor, version} when major == 1 and minor < @recent_minor <-
           server_version(output) do
      target.progress.(
        {:warning, "The cluster runs Kubernetes #{version}, older than 1.#{@recent_minor}.",
         "On it, when the isolation policy of EHOS is deleted and made again, it refuses the " <>
           "pods of each new environment until the API server restarts. Move a server that " <>
           "`#{target.server_command} up` made to 1.#{@recent_minor} by hand one time, with " <>
           "the gateway-api-crd of k3s disabled beside its Traefik. The owner of any other " <>
           "cluster upgrades it."}
      )
    end

    :ok
  end

  # `/version`'s answer is a few hundred bytes; one far larger is not judged, rather than searched.
  @version_answer_bytes 65_536

  @doc false
  # The API server's version in its `/version` answer, as `{major, minor, version}`; nil when it
  # holds none. A managed cluster's minor may end in `+`, `27+`. The version is its `gitVersion`
  # when that reads as one, since it is printed, and else `major.minor`.
  #
  # The runner merges what kubectl, and a credential plugin it runs, write to stderr into the
  # answer, before it or after, braces and JSON of their own among them. The answer is looked for
  # in each span from a line that starts with `{` to one that ends with `}`, the first start and
  # the widest span first, lazily: the object with string `major` and `minor` and a `gitVersion`
  # starting `v<digit>`, as the API server always sends.
  def server_version(output) when byte_size(output) > @version_answer_bytes, do: nil

  def server_version(output) do
    starts = for [{at, _length}] <- Regex.scan(~r/^\{/m, output, return: :index), do: at

    ends =
      for [{at, _length}] <- Regex.scan(~r/\}$/m, output, return: :index), reduce: [] do
        ends -> [at | ends]
      end

    Enum.find_value(starts, fn first ->
      Enum.find_value(ends, fn last -> last > first and version_in(output, first, last) end)
    end)
  end

  defp version_in(output, first, last) do
    with {:ok, %{"major" => major, "minor" => minor, "gitVersion" => "v" <> _ = git_version}}
         when is_binary(major) and is_binary(minor) <-
           Jason.decode(binary_part(output, first, last - first + 1)),
         true <- git_version =~ ~r/\Av[0-9]/,
         {major, ""} <- Integer.parse(major),
         {minor, rest} when rest in ["", "+"] <- Integer.parse(minor) do
      {major, minor, printable_version(git_version, "#{major}.#{minor}")}
    else
      _other -> nil
    end
  end

  defp printable_version(version, fallback) do
    if version =~ ~r/\Av[0-9A-Za-z.+-]{1,64}\z/, do: version, else: fallback
  end

  @doc false
  # The sum of Kubernetes CPU quantities, `2` or `1930m`, in millicores; nil when one is neither.
  def millicores(output) do
    case output |> last_line() |> String.split() do
      [] -> nil
      quantities -> Enum.reduce_while(quantities, 0, &add_millicores/2)
    end
  end

  defp add_millicores(quantity, sum) do
    case Integer.parse(quantity) do
      {cores, ""} -> {:cont, sum + cores * 1000}
      {millicores, "m"} -> {:cont, sum + millicores}
      _other -> {:halt, nil}
    end
  end

  @memory_units %{
    "" => 1,
    "k" => 1000,
    "M" => 1000 ** 2,
    "G" => 1000 ** 3,
    "T" => 1000 ** 4,
    "Ki" => 1024,
    "Mi" => 1024 ** 2,
    "Gi" => 1024 ** 3,
    "Ti" => 1024 ** 4
  }

  @doc false
  # The sum of Kubernetes memory quantities, such as `8024544Ki`, in bytes; nil when one is none.
  def memory_bytes(quantities) do
    case String.split(quantities) do
      [] -> nil
      quantities -> Enum.reduce_while(quantities, 0, &add_memory/2)
    end
  end

  defp add_memory(quantity, sum) do
    with {number, unit} <- Integer.parse(quantity),
         {:ok, bytes} <- Map.fetch(@memory_units, unit) do
      {:cont, sum + number * bytes}
    else
      _not_a_quantity -> {:halt, nil}
    end
  end

  # eh-os D-36: what to do with the SMTP password, decided before anything changes: write the one
  # given, so running again with a new one rotates it; or keep the Secret the cluster holds; or
  # nothing, where the server authenticates with no user. A server whose user has no password
  # anywhere is refused here, before the chart would start EHOS without it.
  defp smtp_password(target, opts) do
    password = Keyword.get(opts, :smtp_password)
    username = get_in(Keyword.get(opts, :mail) || %{}, ["smtp", "username"])

    cond do
      password not in [nil, ""] and username in [nil, ""] ->
        {:error,
         "SMTP_PASSWORD is set, but no SMTP user is: name the user the password belongs to, or " <>
           "unset SMTP_PASSWORD. Nothing was changed."}

      password not in [nil, ""] ->
        given_password(target, password)

      username in [nil, ""] ->
        {:ok, :none}

      true ->
        held_secret(target, username)
    end
  end

  # The same password again is kept: nothing rewritten, and nothing restarted for it.
  defp given_password(target, password) do
    with {:ok, held} <- held_password(target) do
      if held == Base.encode64(password) do
        target.progress.(
          {:step, "Keeping the SMTP password #{@smtp_secret}: it is the one given"}
        )

        {:ok, :keep}
      else
        {:ok, {:write, password}}
      end
    end
  end

  defp held_secret(target, username) do
    case secret(target, @smtp_secret, "the SMTP password") do
      {:ok, true} ->
        target.progress.({:step, "Keeping the SMTP password #{@smtp_secret} the cluster holds"})
        {:ok, :keep}

      {:ok, false} ->
        {:error,
         "The SMTP server is to be reached as #{username}, but no password for it is in the " <>
           "cluster: set SMTP_PASSWORD to it. Nothing was changed."}

      error ->
        error
    end
  end

  # The password the Secret holds, base64 as Kubernetes keeps it, or `nil` where there is none.
  # Compared, never printed: a failure says only that it could not be read.
  defp held_password(target) do
    jsonpath = "jsonpath={.data.password}"
    args = kubectl_args(target, ["get", "secret", @smtp_secret, "-n", @namespace, "-o", jsonpath])

    case target.runner.run("kubectl", args) do
      {output, 0} ->
        {:ok, output |> String.split("\n", trim: true) |> List.last()}

      {output, status} when is_integer(status) ->
        if output =~ ~s|(NotFound): secrets "#{@smtp_secret}" not found|,
          do: {:ok, nil},
          else:
            {:error,
             "kubectl could not read the SMTP password #{@smtp_secret} to compare it with " <>
               "SMTP_PASSWORD (exit status #{status}). Nothing was changed."}

      result ->
        failure("kubectl", result)
    end
  end

  # The Secrets this run was given, and the caller's (`:secrets_written`).
  defp held_written(target, smtp_password, github_app, opts) do
    with :ok <- held(opts, "the Secrets' write"),
         do: secrets_written(target, smtp_password, github_app, opts)
  end

  defp secrets_written(target, smtp_password, github_app, opts) do
    with :ok <- smtp_written(target, smtp_password),
         :ok <- github_app_written(target, github_app),
         do: Keyword.get(opts, :secrets_written, fn -> :ok end).()
  end

  defp smtp_written(target, {:write, password}), do: write_smtp_password(target, password)
  defp smtp_written(_target, _kept), do: :ok

  # eh-os D-36, D-222: the chart gives the governance plane the SMTP password and the GitHub App's
  # client secret as variables, read when its pod starts, and Helm sees no change in the pod's
  # template when only a Secret changed: a value written is reached by restarting the governance
  # plane, or the old one would stay in use. A Secret is marked when written and unmarked once the
  # plane restarted, so a run that failed in between restarts it on the next, the value then kept.
  # One restart serves every Secret that owes one.
  defp restart_for_secrets(target, decisions, opts) do
    with {:ok, names} <- restarts_owed(target, decisions) do
      restart_governance(target, names, opts)
    end
  end

  defp restarts_owed(_target, []), do: {:ok, []}

  defp restarts_owed(target, [{name, decision} | rest]) do
    with {:ok, owed?} <- restart_owed(target, name, decision),
         {:ok, names} <- restarts_owed(target, rest) do
      {:ok, if(owed?, do: [name | names], else: names)}
    end
  end

  defp restart_owed(_target, _name, {:write, _value}), do: {:ok, true}
  defp restart_owed(_target, _name, :none), do: {:ok, false}

  defp restart_owed(target, name, :keep) do
    jsonpath = "jsonpath={.metadata.annotations.#{String.replace(@restart_pending, ".", "\\.")}}"
    args = kubectl_args(target, ["get", "secret", name, "-n", @namespace, "-o", jsonpath])

    # A mark that cannot be read counts as owed: a restart is harmless, and a failed read must
    # not keep another Secret's value, already written, from being read.
    case target.runner.run("kubectl", args) do
      {output, 0} -> {:ok, output =~ "pending"}
      _result -> {:ok, true}
    end
  end

  defp restart_governance(_target, [], _opts), do: :ok

  # T-58: the rollout's wait can be long, and another run may have marked a Secret since: a run that
  # lost the Lease meanwhile leaves the marks to it.
  defp restart_governance(target, names, opts) do
    target.progress.(
      {:step, "Restarting the governance plane, so it reads #{restarted_for(names)}"}
    )

    deployment = "deployment/ehos-governance"

    with :ok <- held(opts, "the governance plane's restart"),
         :ok <-
           kubectl(target, ["rollout", "restart", deployment, "-n", @namespace, @request_timeout]),
         :ok <-
           kubectl(target, ["rollout", "status", deployment, "-n", @namespace, "--timeout", "10m"]),
         :ok <- held(opts, "the removal of the restart's marks") do
      unmarked(target, names)
    end
  end

  defp unmarked(_target, []), do: :ok

  defp unmarked(target, [name | rest]) do
    with :ok <-
           kubectl(target, [
             "annotate",
             "secret",
             name,
             "-n",
             @namespace,
             @restart_pending <> "-",
             @request_timeout
           ]) do
      unmarked(target, rest)
    end
  end

  defp restarted_for([@smtp_secret]), do: "the new SMTP password"
  defp restarted_for([@github_app_secret]), do: "the GitHub App's new client secret"

  defp restarted_for(_both),
    do: "the new SMTP password and the GitHub App's new client secret"

  # eh-os D-222: what to do with the GitHub App's client secret, decided before anything changes:
  # write the one given; keep the Secret the cluster holds, which an app needs; or nothing, with
  # no app. A client id with no secret anywhere is refused here, before the chart would start EHOS
  # without it.
  defp github_app(_target, nil), do: {:ok, :none}

  defp github_app(_target, %{"client_id" => id}) when not is_binary(id) or id == "",
    do: {:error, "The GitHub App needs a client id. Nothing was changed."}

  defp github_app(target, %{"client_id" => id} = app) do
    cond do
      not github_client_id?(id) ->
        {:error, "The GitHub App's client id is not one GitHub gives. Nothing was changed."}

      Map.has_key?(app, "owner") and not github_owner?(app["owner"]) ->
        {:error,
         "The owner of the GitHub App is not the name of a GitHub organization. Nothing was " <>
           "changed."}

      is_binary(app["client_secret"]) and app["client_secret"] != "" ->
        given_github_app(target, id, app["client_secret"])

      true ->
        held_github_app(target, id)
    end
  end

  defp github_app(_target, _other),
    do: {:error, "The GitHub App needs a client id. Nothing was changed."}

  # The same secret again, for the same app, is kept: nothing rewritten, and nothing restarted.
  defp given_github_app(target, id, client_secret) do
    encoded = Base.encode64(client_secret)

    case held_github_app_secret(target) do
      {:ok, {^id, ^encoded}} ->
        target.progress.(
          {:step,
           "Keeping the GitHub App's client secret #{@github_app_secret}: it is the one given"}
        )

        {:ok, :keep}

      {:ok, _other} ->
        {:ok, {:write, {id, client_secret}}}

      error ->
        error
    end
  end

  # A Secret written for another app, as by a run that registered an app and failed before the
  # chart took its client id, would pair that app's secret with this one's id. One written with
  # no client id, by hand, is kept: nothing says it is not this app's.
  defp held_github_app(target, id) do
    case held_github_app_secret(target) do
      {:ok, nil} ->
        {:error,
         "The installation's GitHub App has no client secret in the cluster: set " <>
           "GITHUB_APP_CLIENT_SECRET to it. Nothing was changed."}

      # Kubernetes keeps a Secret with an empty or missing key, and jsonpath reads it as "".
      {:ok, {_held, ""}} ->
        {:error,
         "The installation's GitHub App has no client secret in the cluster: set " <>
           "GITHUB_APP_CLIENT_SECRET to it. Nothing was changed."}

      {:ok, {held, _secret}} when held not in ["", id] ->
        {:error,
         "The cluster holds the client secret of the GitHub App #{held}, but EHOS runs with " <>
           "the GitHub App #{id}. Set GITHUB_APP_CLIENT_SECRET to the client secret of #{id}, " <>
           "or register a new app. Nothing was changed."}

      {:ok, _held} ->
        target.progress.(
          {:step,
           "Keeping the GitHub App's client secret #{@github_app_secret} the cluster holds"}
        )

        {:ok, :keep}

      error ->
        error
    end
  end

  # The client id the Secret was written for ("" when it names none) and its client secret,
  # base64 as Kubernetes keeps it, or `nil` where there is no Secret. Compared, never printed: a
  # failure says only that it could not be read.
  defp held_github_app_secret(target) do
    jsonpath =
      "jsonpath={.metadata.annotations.#{String.replace(@github_app_client_id, ".", "\\.")}}" <>
        ~s|{" "}{.data.#{@github_app_key}}|

    args =
      kubectl_args(target, ["get", "secret", @github_app_secret, "-n", @namespace, "-o", jsonpath])

    case target.runner.run("kubectl", args) do
      # A warning kubectl or a credential plugin prints is a line of its own: the answer is the
      # one line of a client id, a space and base64.
      {output, 0} ->
        line =
          output
          |> String.split("\n", trim: true)
          |> Enum.filter(&(&1 =~ ~r/\A[A-Za-z0-9._-]* [A-Za-z0-9+\/=]*\z/))
          |> List.last("")

        [id | rest] = String.split(line, " ", parts: 2)
        {:ok, {id, Enum.join(rest)}}

      {output, status} when is_integer(status) ->
        if output =~ ~s|(NotFound): secrets "#{@github_app_secret}" not found| or
             output =~ ~s|(NotFound): namespaces "#{@namespace}" not found|,
           do: {:ok, nil},
           else:
             {:error,
              "kubectl could not read the GitHub App's client secret #{@github_app_secret} " <>
                "(exit status #{status}). Nothing was changed."}

      result ->
        failure("kubectl", result)
    end
  end

  defp github_app_written(target, {:write, {id, secret}}),
    do: write_github_app_secret(target, id, secret)

  defp github_app_written(_target, _kept), do: :ok

  defp github_app_client_id(%{"client_id" => id}), do: id
  defp github_app_client_id(nil), do: nil

  defp github_app_owner(%{"owner" => owner}), do: owner
  defp github_app_owner(_none), do: nil

  # The namespaces whose CloudNativePG clusters EHOS's chart and operator make: the governance
  # plane's database, and the data instances (eh-os D-30).
  @database_namespaces [@namespace, "ehos-data"]
  @cnpg_clusters "clusters.postgresql.cnpg.io"
  @healthy "Cluster in healthy state"
  @database_poll_ms 5_000
  @database_polls 120
  # Each call has a deadline, as the other reads here do, so a tunnel that stops answering costs
  # each check 10 s at most rather than holding the run, a database perhaps down, for ever.
  @read_json [@request_timeout, "-o", "json"]

  @doc """
  Restarts each CloudNativePG cluster in `ehos-system` and `ehos-data` whose instance pods do not
  run with the priority class its spec gives, one at a time, and waits until each is healthy
  before the next.

  CloudNativePG applies a change to a cluster's `priorityClassName` only to a new pod, so a class
  the chart gives an installation made before it (eh-os D-143) stays off the running instances
  until each is restarted ([ehos-tools#680](https://github.com/EmpoweredHouse/ehos-tools/issues/680)).
  The restart is CloudNativePG's own, the annotation `kubectl.kubernetes.io/restartedAt` on the
  cluster, which makes its pods again. The pods are compared with the spec, never with a version,
  so a cluster whose pods match it is left as it is, and so is one that gives no class or is not
  healthy before its restart. A cluster of one instance is down until its new pod is ready: the
  console for the governance plane's, an instance's applications for theirs.

  Options: `:held`, as `server/1` takes it, asked before each cluster's restart, since the wait for
  the one before can be long. It runs after Helm, so a no is said as an install that stopped after
  Helm, and marked applied; `:moved_notice`, a sentence `server/1` gives for a move, is added to
  it.
  """
  @spec restart_outdated_databases(t(), keyword()) :: :ok | {:error, Failure.message()}
  def restart_outdated_databases(%__MODULE__{} = target, opts \\ []) do
    with {:ok, outdated} <- target |> outdated_databases() |> or_not_listed() do
      {healthy, unhealthy} = Enum.split_with(outdated, &(elem(&1, 3) == @healthy))
      Enum.each(unhealthy, &leave_unhealthy(target, &1))
      announce_restarts(target, healthy)
      restart_each(target, healthy, opts)
    end
  end

  defp outdated_databases(target) do
    Enum.reduce_while(@database_namespaces, {:ok, []}, fn namespace, {:ok, found} ->
      case outdated_in(target, namespace) do
        {:ok, outdated} -> {:cont, {:ok, found ++ outdated}}
        error -> {:halt, error}
      end
    end)
  end

  defp or_not_listed({:error, message}),
    do:
      {:error,
       Failure.within(
         message,
         "The PostgreSQL clusters could not be compared with their pods, so none was restarted: ",
         "\nRun the command again to restart any healthy cluster whose pods run without its " <>
           "priority class"
       )}

  defp or_not_listed(listed), do: listed

  defp outdated_in(target, namespace) do
    with {:ok, clusters} <-
           kubectl_items(target, ["get", @cnpg_clusters, "-n", namespace | @read_json]),
         {:ok, pods} <- pods_of(target, namespace, clusters) do
      by_cluster = Enum.group_by(pods, &get_in(&1, ["metadata", "labels", "cnpg.io/cluster"]))

      outdated =
        for %{"metadata" => %{"name" => name}} = cluster <- clusters,
            not on_spec?(cluster, Map.get(by_cluster, name, [])),
            do: {namespace, name, class(cluster), get_in(cluster, ["status", "phase"])}

      {:ok, outdated}
    end
  end

  # No cluster, no pods to ask for.
  defp pods_of(_target, _namespace, []), do: {:ok, []}

  defp pods_of(target, namespace, _clusters),
    do: instance_pods(target, namespace, "cnpg.io/podRole=instance")

  defp instance_pods(target, namespace, selector),
    do: kubectl_items(target, ["get", "pods", "-n", namespace, "-l", selector | @read_json])

  # Every pod has the priority class the cluster's spec gives a new one; another field CloudNativePG
  # applies only to a new pod would be compared here too. A cluster with no pod yet is
  # CloudNativePG's to make.
  # A spec that gives no class asks for none: Kubernetes gives such a pod a cluster's
  # `globalDefault` class, if one is set, so its pods would never match it.
  defp on_spec?(cluster, pods), do: on_class?(class(cluster), pods)

  defp on_class?(nil, _pods), do: true
  defp on_class?(class, pods), do: Enum.all?(pods, &(class(&1) == class))

  defp class(resource), do: get_in(resource, ["spec", "priorityClassName"])

  # A cluster that is not healthy before its restart may not come back from one, and another
  # restart on every run would only take it down again.
  defp leave_unhealthy(target, {namespace, name, class, phase}) do
    target.progress.(
      {:warning,
       "PostgreSQL #{namespace}/#{name} is not restarted, because it is not healthy " <>
         "(phase #{inspect(phase)}).",
       "Its pods run without #{class_name(class)} until it is healthy and the command runs " <>
         "again."}
    )

    :ok
  end

  defp announce_restarts(_target, []), do: :ok

  defp announce_restarts(target, outdated) do
    names =
      Enum.map_join(outdated, ", ", fn {namespace, name, _class, _phase} ->
        "#{namespace}/#{name}"
      end)

    target.progress.(
      {:warning,
       "The PostgreSQL pods of #{names} run without the priority class of their cluster.",
       "Each cluster is restarted, one at a time. A cluster of one instance is down until its " <>
         "new pod is ready, usually 1 to 3 minutes. The command checks a cluster at most " <>
         "#{@database_polls} times, #{div(@database_poll_ms, 1000)} s apart. The console stops " <>
         "while a cluster in #{@namespace} restarts. The applications of an instance in " <>
         "ehos-data stop while that instance restarts."}
    )
  end

  defp restart_each(target, outdated, opts) do
    Enum.reduce_while(outdated, :ok, fn {namespace, name, _class, _phase} = database, :ok ->
      case held_restart(
             target,
             database,
             held(opts, "the restart of PostgreSQL #{namespace}/#{name}")
           ) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp held_restart(target, database, :ok), do: restart_database(target, database)
  defp held_restart(_target, _database, refused), do: refused

  # Asked again just before its restart: a cluster healthy when the clusters were listed may not
  # be once those before it have restarted.
  defp restart_database(target, {namespace, name, class, _phase}) do
    with {:ok, cluster} <-
           target
           |> kubectl_json(["get", @cnpg_clusters, name, "-n", namespace | @read_json])
           |> or_not_restarted(namespace, name) do
      restart_healthy(target, {namespace, name, class, get_in(cluster, ["status", "phase"])})
    end
  end

  defp restart_healthy(target, {namespace, name, class, @healthy}) do
    target.progress.(
      {:step,
       "Restarting PostgreSQL #{namespace}/#{name}, so that its pods run with " <>
         "#{class_name(class)}, and waiting until it is healthy"}
    )

    restarted_at = target.clock.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    with :ok <-
           target
           |> kubectl([
             "annotate",
             @cnpg_clusters,
             name,
             "-n",
             namespace,
             "kubectl.kubernetes.io/restartedAt=#{restarted_at}",
             "--overwrite",
             @request_timeout
           ])
           |> or_not_restarted(namespace, name),
         do: database_healthy(target, namespace, name, @database_polls)
  end

  defp restart_healthy(target, database), do: leave_unhealthy(target, database)

  defp or_not_restarted(:ok, _namespace, _name), do: :ok
  defp or_not_restarted({:ok, _value} = read, _namespace, _name), do: read

  defp or_not_restarted({:error, message}, namespace, name),
    do:
      {:error,
       Failure.within(
         message,
         "kubectl did not confirm that PostgreSQL #{namespace}/#{name} was asked to restart: ",
         "\nRun the command again to restart it, once it is healthy, and the clusters after it"
       )}

  defp class_name(nil), do: "no priority class"
  defp class_name(class), do: "the priority class #{class}"

  # Right after the annotation the cluster still says it is healthy, with its old pods: it is
  # restarted once every instance pod is a new one, ready, and the cluster healthy again. A
  # cluster that cannot be asked meanwhile is asked again; the last answer is said if it never is.
  defp database_healthy(target, namespace, name, polls, last \\ nil)

  # The last answer is said in the sentence, and what kubectl printed for it after it.
  defp database_healthy(_target, namespace, name, 0, last),
    do:
      {:error,
       Failure.within(
         last || "",
         "PostgreSQL #{namespace}/#{name} was not healthy on new pods after #{@database_polls} " <>
           "checks, #{div(@database_poll_ms, 1000)} s apart, since its restart (last: ",
         "). CloudNativePG may still be restarting it: see `kubectl describe " <>
           "#{@cnpg_clusters} -n #{namespace} #{name}`. Once it is healthy, run the command " <>
           "again to restart any cluster whose pods still run without its priority class"
       )}

  defp database_healthy(target, namespace, name, polls, _last) do
    case restarted(target, namespace, name) do
      :ok ->
        target.progress.({:step, "PostgreSQL #{namespace}/#{name} is healthy again"})
        :ok

      {:waiting, still} ->
        target.clock.sleep(@database_poll_ms)
        database_healthy(target, namespace, name, polls - 1, still)
    end
  end

  defp restarted(target, namespace, name) do
    with {:ok, cluster} <-
           kubectl_json(target, ["get", @cnpg_clusters, name, "-n", namespace | @read_json]),
         {:ok, pods} <-
           instance_pods(target, namespace, "cnpg.io/cluster=#{name},cnpg.io/podRole=instance") do
      restarted(cluster, pods)
    else
      {:error, message} -> {:waiting, message}
    end
  end

  defp restarted(cluster, pods) do
    phase = get_in(cluster, ["status", "phase"])
    ready = Enum.count(pods, &ready?/1)
    instances = get_in(cluster, ["spec", "instances"]) || 1

    if phase == @healthy and ready == instances and length(pods) == instances and
         on_spec?(cluster, pods),
       do: :ok,
       else:
         {:waiting,
          "phase #{inspect(phase)}, #{ready} of #{instances} pods ready, " <>
            "#{Enum.count(pods, &on_spec?(cluster, [&1]))} of #{length(pods)} with " <>
            "#{class_name(class(cluster))}"}
  end

  defp ready?(pod),
    do:
      Enum.any?(
        get_in(pod, ["status", "conditions"]) || [],
        &(&1["type"] == "Ready" and &1["status"] == "True")
      )

  # The items of a list kubectl is asked for.
  defp kubectl_items(target, args) do
    with {:ok, json} <- kubectl_json(target, args), do: {:ok, Map.get(json, "items", [])}
  end

  # kubectl prints the JSON it is asked for from a line that starts with `{` to one that ends with
  # `}`, among any warning the runner merges in, before it or after it.
  defp kubectl_json(target, args) do
    with {:ok, output} <- kubectl_output(target, args) do
      output |> object_in() |> json_object(args, output)
    end
  end

  @doc ~S"""
  Decodes the JSON object kubectl printed, indented over many lines, from the first line that
  starts with `{` to the last that ends with `}`: the runner merges stderr, so a warning can come
  before or after it. It decodes once, whatever the size of the output.

      iex> EhosPlatform.Install.object_in("Warning: deprecated\n{\n  \"items\": []\n}\n")
      {:ok, %{"items" => []}}
  """
  @spec object_in(String.t()) :: {:ok, term()} | {:error, Jason.DecodeError.t()}
  def object_in(output) do
    output
    |> String.split("\n")
    |> Enum.drop_while(&(not String.starts_with?(&1, "{")))
    |> Enum.reverse()
    |> Enum.drop_while(&(not String.ends_with?(&1, "}")))
    |> Enum.reverse()
    |> Enum.join("\n")
    |> Jason.decode()
  end

  defp json_object({:ok, json}, _args, _output) when is_map(json), do: {:ok, json}

  defp json_object(_not_an_object, args, output),
    do: {:error, "`kubectl #{Enum.join(args, " ")}` did not answer with JSON:\n" <> output}

  defp kubectl_output(target, args) do
    case target.runner.run("kubectl", kubectl_args(target, args)) do
      {output, 0} -> {:ok, output}
      result -> failure("kubectl", result)
    end
  end

  # The token is written when given, so running again with a new one rotates it; without one, the
  # credential already in the cluster is kept, and with none there, everything is pulled without
  # one. The user and token, when given, are what Helm pulls a release's chart with too. Also
  # whether the cluster then holds a credential, and whether the token is new for the cluster,
  # which pulled with another one, or none, before (ehos-tools T-30).
  defp credential(@local, target, public, opts), do: local_credential(target, public, opts)
  defp credential(_server, target, public, opts), do: credential_from_token(target, public, opts)

  # eh-os D-268: `local` needs no token and applies none. EHOS's images are public, and the
  # person's own come from the cluster's registry, so GHCR_TOKEN is not read, no credential is
  # written or kept, and the chart is given none, whatever the cluster holds.
  defp local_credential(target, public, opts) do
    with :ok <- chart_pulls(target),
         :ok <- pulled_anonymously(uncredentialed(public, false), target, opts) do
      target.progress.(
        {:step, "Installing without a pull credential: the images of EHOS are public"}
      )

      {:ok, nil, false, false}
    end
  end

  defp credential_from_token(target, public, opts) do
    case given_token(opts) do
      nil ->
        with {:ok, held?} <- pull_credential(target),
             :ok <- chart_pulls(target),
             :ok <- pulled_anonymously(uncredentialed(public, held?), target, opts) do
          target.progress.({:step, without_token(held?)})
          {:ok, nil, held?, false}
        end

      token ->
        with {:ok, username} <- username(target, opts),
             {:ok, held} <- held_token_hash(target),
             :ok <- write_pull_credential(target, @registry, username, token),
             do: {:ok, {username, token}, true, held != token_hash(token)}
    end
  end

  defp given_token(opts) do
    token = Keyword.get_lazy(opts, :token, fn -> Env.from(opts).get("GHCR_TOKEN") end)
    if is_binary(token) and String.trim(token) != "", do: String.trim(token)
  end

  defp without_token(true),
    do: "Keeping the pull credential #{@pull_credential} the cluster holds"

  defp without_token(false),
    do:
      "Installing without a pull credential: GHCR_TOKEN is not set, and the cluster holds no " <>
        "credential"

  # A release's chart, pulled once before anything changes, as Helm pulls it later: an old login
  # Helm finds for GHCR, in its own store, in Docker's or in the system's keychain, is then met
  # before the cluster changes, and no option of Helm's leaves all of them out.
  defp chart_pulls(%__MODULE__{source: %Source{chart: {:oci, _reference}}} = target) do
    TmpDir.with_tmp_dir("ehos-cluster", fn dir ->
      with {:ok, _package} <- chart_reference(target, dir, nil), do: :ok
    end)
  end

  defp chart_pulls(_checkout), do: :ok

  # The images of EHOS that the nodes pull with no credential: none while the cluster holds one.
  defp uncredentialed(_public, true), do: []
  defp uncredentialed(nil, false), do: [@repository]
  defp uncredentialed(_public, false), do: [@repository, PublicCertificates.image_repository()]

  # Asked before anything changes: a node that cannot pull an image shows only in Helm's wait, ten
  # minutes later. No answer is no refusal, since the nodes may reach GHCR where this machine does
  # not, but it is said.
  defp pulled_anonymously([], _target, _opts), do: :ok

  defp pulled_anonymously([repository | rest], target, opts) do
    case Keyword.get(opts, :registry, RegistryImpl).anonymous_pull(repository) do
      :ok ->
        pulled_anonymously(rest, target, opts)

      {:error, reason} ->
        target.progress.(
          {:warning, "ehosctl could not check that #{repository} is public (#{reason}).",
           "The install goes on. If the package is private, the cluster cannot pull it." <>
             if(target.local?, do: "", else: " Then set GHCR_TOKEN, and run the command again.")}
        )

        pulled_anonymously(rest, target, opts)

      :refused ->
        {:error,
         "GHCR refuses to give #{repository} without a token: the package is private, or does " <>
           "not exist. " <> private_package(target.local?)}
    end
  end

  # eh-os D-268: `local` reads no GHCR_TOKEN, so it says nothing of one.
  defp private_package(true),
    do: "The installation local installs only public images. Nothing was changed"

  defp private_package(false),
    do:
      "Set GHCR_TOKEN to a classic GitHub token with read:packages alone. Then run the " <>
        "command again"

  defp username(target, opts) do
    case Keyword.get_lazy(opts, :username, fn -> Env.from(opts).get("GHCR_USERNAME") end) do
      name when is_binary(name) and name != "" ->
        {:ok, name}

      _none ->
        gh_login(target.runner)
    end
  end

  # The GitHub CLI's user. The runner merges stderr into the output, and gh may print a notice
  # after the value, such as a new release's: the login is the last line that has a login's form.
  defp gh_login(runner) do
    login =
      case runner.run("gh", ["api", "user", "--jq", ".login"]) do
        {output, 0} ->
          output
          |> String.split("\n")
          |> Enum.map(&String.trim/1)
          |> Enum.filter(&(&1 =~ ~r/\A[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})\z/))
          |> List.last()

        _no_cli ->
          nil
      end

    if login,
      do: {:ok, String.trim(login)},
      else: {:error, "Set GHCR_USERNAME to the GitHub user the token belongs to"}
  end

  @doc """
  Installs CloudNativePG, cert-manager, trust-manager and Traefik, each waited for. One already
  deployed at its pinned chart version, with the same values, is left as it is (eh-os#220):
  reinstalling it pulled its chart, applied its CRDs and ran its checks again on every run, for
  nothing. One installed or upgraded takes back, by server-side apply, the fields anyone changed by
  hand (ehos-tools#429). Then Traefik's release must hold no ClusterRole or ClusterRoleBinding, and
  the API server must refuse its service account the cluster's Secrets (eh-os D-117). Each one's
  pods run as `system-cluster-critical`, which the kubelet does not evict when the node runs short
  (eh-os D-143), and request the CPU and memory they use, so the scheduler keeps room for them
  (ehos-tools#576), with a memory limit, so that none can take the node's memory (eh-os D-241); a
  release installed without one of these differs in its values, so is upgraded to them.
  cert-manager's and trust-manager's images run by the digests of their indexes (ehos-tools#805):
  a release installed without these digests differs in its values the same way, so is upgraded.

  Before any of them, the admission policy `priv/manifests/external-names.yaml`, which admits an
  `ExternalName` Service only in `ehos-addresses` and `ehos-ingress`, since Traefik follows one
  (eh-os D-117, eh-os#828); and `ehos-addresses`, as EHOS's chart makes it, since Traefik's
  chart makes its Role there (eh-os#846).

  Refused, installing nothing, on a cluster where k3s's bundled Traefik is installed
  (`no_bundled_traefik/1`); and, installing no release, where an `ExternalName` Service made
  before the policy is outside those two namespaces, since the policy sees only what is written
  after it.
  """
  @spec prerequisites(t()) :: :ok | {:error, Failure.message()}
  def prerequisites(%__MODULE__{} = target) do
    with :ok <- no_bundled_traefik(target),
         {:ok, _rendered} <- apply_for_host(target, @external_names),
         :ok <- no_external_names_elsewhere(target),
         # eh-os#846: Traefik's Role there is made with Traefik, before EHOS's chart makes it.
         {:ok, _rendered} <- apply_for_host(target, @addresses_namespace_manifest),
         :ok <-
           Enum.reduce_while(
             prerequisite_releases(target.ingress_uncapped),
             :ok,
             &prerequisite_installed(target, &1, &2)
           ),
         do: traefik_confined(target)
  end

  defp prerequisite_installed(target, release, :ok) do
    case prerequisite(target, release) do
      :ok -> {:cont, :ok}
      error -> {:halt, error}
    end
  end

  # eh-os D-117: Traefik reads only its two namespaces. A release whose upgrade failed keeps the
  # revision before it, whose ClusterRole lets it read every Secret in the cluster, so what the
  # cluster holds is checked, not what was asked for (ehos-tools#429): its release's cluster-wide
  # objects, which name what to look at, then what the API server lets its service account do,
  # whatever binding gives it.
  @traefik_account "system:serviceaccount:#{@ingress_namespace}:traefik"
  @traefik_denied [
    {["list", "secrets", "--all-namespaces"], "list the Secrets of every namespace"},
    {["get", "secrets", "--namespace", @namespace], "read the Secrets in #{@namespace}"}
  ]

  defp traefik_confined(target) do
    with :ok <- no_cluster_rights(target),
         do: Enum.reduce_while(@traefik_denied, :ok, &denied(target, &1, &2))
  end

  defp no_cluster_rights(target) do
    args = [
      "get",
      "clusterrole,clusterrolebinding",
      "--selector",
      "app.kubernetes.io/instance=traefik-#{@ingress_namespace}",
      "--request-timeout=10s",
      "-o",
      "name"
    ]

    case target.runner.run("kubectl", kubectl_args(target, args)) do
      {output, 0} ->
        # Lines kubectl prints besides, a warning, are not objects.
        case Enum.filter(String.split(output, "\n", trim: true), &(&1 =~ ~r/\Aclusterrole/)) do
          [] ->
            :ok

          left ->
            {:error,
             "Traefik's release in #{@ingress_namespace} still has cluster-wide rights " <>
               "(#{Enum.join(left, ", ")}), with which it reads every Secret in the cluster; " <>
               "`helm history traefik -n #{@ingress_namespace}` says why its last upgrade did " <>
               "not remove them"}
        end

      result ->
        failure("kubectl", result)
    end
  end

  # `kubectl auth can-i` exits 0 for yes, and 1 for no and for every error of its own, a refused
  # impersonation, an unreachable API server or an unknown flag among them: only a line `no`, or
  # `no - <reason>`, is a no.
  defp denied(target, {question, what}, :ok) do
    args = ["auth", "can-i"] ++ question ++ ["--as=#{@traefik_account}", "--request-timeout=10s"]

    case target.runner.run("kubectl", kubectl_args(target, args)) do
      {output, 1} = result ->
        if Enum.any?(String.split(output, "\n", trim: true), &(&1 == "no" or &1 =~ ~r/\Ano - /)),
          do: {:cont, :ok},
          else: {:halt, failure("kubectl", result)}

      {_yes, 0} ->
        {:halt,
         {:error,
          "Traefik's service account #{@traefik_account} may #{what}: some binding outside its " <>
            "release gives it Secrets, the keys that sign EHOS's credentials among them " <>
            "(eh-os D-117). Remove that binding"}}

      result ->
        {:halt, failure("kubectl", result)}
    end
  end

  @doc """
  Refuses a cluster where k3s installs its bundled Traefik, the `traefik` or `traefik-crd`
  HelmChart in `kube-system` (eh-os D-117): EHOS installs its own in `#{@ingress_namespace}`, and
  the two would contend for the ports 80 and 443; and k3s, removing its Traefik's CRDs, would take
  every Traefik route with them, the console's among them. A cluster that is not k3s has no
  HelmChart at all. `server/1` switches a server instead, when told to
  ([eh-os#823](https://github.com/EmpoweredHouse/eh-os/issues/823)); a k3d cluster is made again.
  """
  @spec no_bundled_traefik(t()) :: :ok | {:error, Failure.message()}
  def no_bundled_traefik(%__MODULE__{} = target) do
    with {:ok, bundled} <- bundled_traefik(target) do
      if bundled == "",
        do: :ok,
        else:
          {:error,
           "k3s's bundled Traefik is installed in this cluster (#{helmcharts(bundled)} in " <>
             "kube-system), and EHOS installs its own in #{@ingress_namespace} (eh-os D-117). " <>
             "A cluster is made " <>
             "without it by `disable: [traefik, gateway-api-crd]` in k3s's configuration, or " <>
             "for k3d `--k3s-arg '--disable=traefik@server:*' --k3s-arg " <>
             "'--disable=gateway-api-crd@server:*'`; k3s 1.37 installs its Gateway API CRDs " <>
             "through a binding to cluster-admin, as it does its Traefik, and EHOS uses no " <>
             "Gateway API (eh-os D-148). A server made before is switched by " <>
             "installing EHOS on it with --switch-traefik (eh-os#823)"}
    end
  end

  defp helmcharts(names),
    do: if(String.contains?(names, " "), do: "HelmCharts ", else: "HelmChart ") <> names

  # eh-os#823: a server made before EHOS installed its own Traefik runs k3s's. k3s takes its
  # Traefik out, its CRDs and its `helm-traefik` bindings with it, once its configuration disables
  # it and it starts again: a drop-in under `config.yaml.d`, which adds to a `disable` list the
  # configuration may hold rather than replacing it, then a restart, not waited for here: the
  # cluster is asked until k3s has done. Every Traefik route goes with the CRDs, the console's
  # among them, until the chart is installed again. The server is reached over SSH at the address
  # its tunnel names.
  @drop_in "/etc/rancher/k3s/config.yaml.d/ehos-traefik.yaml"
  @switch_traefik "sudo -n sh -c 'set -eu; mkdir -p /etc/rancher/k3s/config.yaml.d; " <>
                    "umask 077; printf \"disable+:\\n  - traefik\\n\" " <>
                    "> /etc/rancher/k3s/config.yaml.d/ehos-traefik.yaml; " <>
                    "systemctl restart --no-block k3s'"

  # How often, and how many times, the cluster is asked whether k3s has taken its Traefik out.
  @switch_poll_ms 5_000
  @switch_polls 60

  # Whether the server must be switched, and where it is reached; refused, before anything is
  # written, unless the operator agreed to the minutes it costs (`:switch_traefik`).
  defp traefik_switch(target, dir, opts) do
    with {:ok, bundled} <- bundled_traefik(target) do
      cond do
        bundled == "" ->
          {:ok, nil}

        Keyword.get(opts, :switch_traefik) != true ->
          {:error,
           "This server runs k3s's Traefik (#{helmcharts(bundled)} in kube-system), and EHOS " <>
             "installs its own (eh-os D-117). Switching it takes the console and its " <>
             "applications down for a few minutes: run the command again with --switch-traefik " <>
             "when that suits. Nothing was changed."}

        not Server.valid_passphrase?(Server.passphrase(opts)) ->
          {:error,
           "Switching the server reaches it over SSH, as the server's commands do: set " <>
             "EHOS_STATE_PASSPHRASE to its state's passphrase. Nothing was changed."}

        true ->
          switch_address(dir)
      end
    end
  end

  defp switch_address(dir) do
    case address_in(dir) do
      nil -> {:error, "The tunnel's record names no server address: open the tunnel again"}
      address -> {:ok, address}
    end
  end

  defp switch_server(_target, nil, _opts), do: :ok

  defp switch_server(target, address, opts) do
    target.progress.(
      {:step,
       "Switching the server from k3s's Traefik to EHOS's: the console and its applications " <>
         "are down for a few minutes"}
    )

    with :ok <- remote(opts, address, @switch_traefik),
         do: bundled_traefik_gone(target, @switch_polls)
  end

  defp remote(opts, address, command) do
    server_opts =
      opts
      |> Keyword.take([:name, :home, :runner, :env, :clock, :passphrase, :ssh_key])
      |> Keyword.merge(
        command: opts[:server_command],
        name_option: opts[:name_option],
        name_in_commands: opts[:name_in_commands]
      )
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)
      |> Keyword.put(:address, address)

    case Server.remote(server_opts, command) do
      {:ok, {_output, 0}} ->
        :ok

      # The drop-in may be written though the command failed after, or SSH was lost: k3s would
      # then take its Traefik out at its next restart, whoever restarts it.
      {:ok, {output, status}} ->
        {:error,
         Failure.printed(
           "Switching the server's Traefik failed with exit status #{status}. If #{@drop_in} " <>
             "was written, k3s takes its Traefik out at its next restart: run the command again " <>
             "with --switch-traefik to finish, or remove the file over SSH.",
           "ssh",
           output
         )}

      error ->
        error
    end
  end

  # The API server answers again soon after k3s starts; k3s's helm-controller then uninstalls both
  # HelmCharts, and their CRDs are deleted. A cluster that cannot be asked meanwhile is asked
  # again; the last answer is said if it never comes.
  defp bundled_traefik_gone(target, polls, last \\ nil)

  defp bundled_traefik_gone(_target, 0, last),
    do:
      {:error,
       Failure.within(
         last || "",
         "k3s's Traefik was not gone after #{@switch_polls} checks, " <>
           "#{div(@switch_poll_ms, 1000)} s apart, since k3s was restarted without it (last: ",
         "). The console is down until it is. If the cluster does not answer, see on the " <>
           "server `sudo systemctl status k3s` and `sudo journalctl -u k3s`; #{@drop_in} is " <>
           "what disables it. Then run the command again, with --switch-traefik"
       )}

  defp bundled_traefik_gone(target, polls, _last) do
    case {bundled_traefik(target), traefik_crds(target)} do
      {{:ok, ""}, {:ok, ""}} ->
        target.progress.({:step, "k3s's Traefik is gone from the server"})
        :ok

      answers ->
        target.clock.sleep(@switch_poll_ms)
        bundled_traefik_gone(target, polls - 1, still(answers))
    end
  end

  defp still({{:ok, bundled}, {:ok, crds}}),
    do: "HelmCharts #{inspect(bundled)}, CRDs #{inspect(crds)}"

  defp still({{:error, message}, _crds}), do: message
  defp still({_bundled, {:error, message}}), do: message

  # The Traefik CRDs left, by name, on one line.
  defp traefik_crds(target),
    do:
      read_value(target, [
        "get",
        "crd",
        "--request-timeout=10s",
        "-o",
        ~S|jsonpath={range .items[?(@.spec.group=="traefik.io")]}{.metadata.name} {end}|
      ])

  # The names of k3s's Traefik's HelmCharts the cluster holds, "" for none or on a cluster that is
  # not k3s.
  defp bundled_traefik(target) do
    with {:ok, crd} <-
           read_value(target, [
             "get",
             "crd",
             "helmcharts.helm.cattle.io",
             "--ignore-not-found",
             "--request-timeout=10s",
             "-o",
             "name"
           ]),
         do: bundled_traefik(target, crd)
  end

  defp bundled_traefik(_target, ""), do: {:ok, ""}

  defp bundled_traefik(target, _crd),
    do:
      read_value(target, [
        "get",
        "helmchart",
        "traefik",
        "traefik-crd",
        "-n",
        "kube-system",
        "--ignore-not-found",
        "--request-timeout=10s",
        "-o",
        "jsonpath={.items[*].metadata.name}"
      ])

  # One line kubectl prints, the last, since the runner merges its warnings in first.
  # Asked after the policy is applied, so none is made between the answer and Traefik's install.
  defp no_external_names_elsewhere(target) do
    args = [
      "get",
      "services",
      "--all-namespaces",
      "--field-selector",
      "spec.type=ExternalName",
      "--request-timeout=10s",
      "-o",
      ~S|jsonpath={range .items[*]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}|
    ]

    case target.runner.run("kubectl", kubectl_args(target, args)) do
      {output, 0} ->
        output
        |> String.split("\n", trim: true)
        |> Enum.filter(&Regex.match?(~r{\A[a-z0-9-]+/[a-z0-9.-]+\z}, &1))
        |> Enum.reject(&(hd(String.split(&1, "/")) in @external_name_namespaces))
        |> case do
          [] ->
            :ok

          found ->
            {:error,
             "This cluster has an ExternalName Service outside ehos-addresses and " <>
               "ehos-ingress (#{Enum.join(found, ", ")}), which EHOS's Traefik would follow to " <>
               "whatever it names (eh-os#828). Remove it, or give it another type, and run " <>
               "again. No prerequisite was installed or changed"}
        end

      result ->
        failure("kubectl", result)
    end
  end

  defp read_value(target, args) do
    case target.runner.run("kubectl", kubectl_args(target, args)) do
      {output, 0} -> {:ok, output |> String.split("\n", trim: true) |> List.last("")}
      result -> failure("kubectl", result)
    end
  end

  @doc false
  # Each prerequisite as Helm knows it: its release, namespace, chart and version, and the values
  # it is installed with, which `helm get values` gives back as they are written here; Traefik's
  # with the routers that pass `uncapped` by its bounds (eh-os D-229).
  #
  # ehos-tools#576: each long-running pod requests half again the most memory it used, idle beside
  # one EHOS installation or issuing and renewing 300 certificates on k3d, rounded up to 16 MiB, and
  # about what CPU it uses between bursts, so the scheduler keeps room for it; Traefik's are set at
  # its values below. The requests come out of what an installation has for EHOS.
  #
  # eh-os D-241: each controller has a memory limit too, the largest of twice its request, 128Mi
  # above it, its peak at start, and its documented worst case; Traefik's, sized for its
  # connections, is at its values. The kubelet never evicts these pods, so without one a controller
  # that leaked could take the node's memory; past it, Kubernetes restarts that controller alone,
  # and one that passes it again on every start would stop renewing certificates or running
  # failover. None has a CPU limit, which would slow its start.
  #
  # ehos-tools#1808: the worst case is 130% of the peak at the largest installation these values
  # are sized for, rounded up to 16 MiB; the peaks below include each controller's start. EHOS caps
  # no count of applications or environments, so that size is chosen: 500 environments of an
  # application, each with a namespace that trust-manager writes to, 9 small Secrets, 2 addresses
  # with a certificate each, and 4 database roles on one CloudNativePG cluster; 1000 certificates
  # in all, beside 6 MB of Helm's release Secrets. It was measured on k3d, without limits, every 10
  # seconds through metrics-server, so a spike between two samples is not seen; in two runs:
  #
  # - With a CA issuer, on a Docker VM that two other clusters shared: the load in three steps,
  #   every certificate issued again at once, and each controller restarted. Peaks: cert-manager
  #   201 MiB (while issuing), cainjector 81, webhook 38, trust-manager 35, and CloudNativePG's
  #   operator 112 (beside the load, before the restart).
  # - With an ACME issuer (Pebble) and HTTP-01, as addresses are issued, with the same objects but
  #   no database roles, and with cert-manager alone of the controllers: 1000 orders at once,
  #   more than Let's Encrypt's rate limits let one account open in 3 hours, at most 60
  #   challenges at a time (cert-manager's default). All 1000 were issued, then
  #   cert-manager restarted, then all 1000 issued again at once. Peaks: cert-manager 219 MiB
  #   while issuing, 171 on the restart and 231 while issuing again; cainjector 79, webhook 43.
  #   An earlier ACME run, which stopped at 420 of 1000, saw cainjector at 83 on a restart.
  #
  #   cert-manager  1.3 × 231 = 300 -> 304Mi, above 240Mi: its 112Mi request + 128Mi
  #   cainjector    1.3 × 83  = 108, under 176Mi, its 48Mi request + 128Mi
  #   webhook       1.3 × 43  = 56,  under 176Mi
  #   trust-manager 1.3 × 35  = 46,  under 176Mi
  #   CloudNativePG 1.3 × 112 = 146, under 208Mi, its 80Mi request + 128Mi
  #
  # Each grows with what it keeps: cert-manager about 0.2 MiB a certificate when all are issued
  # together, so 304Mi holds about 1300 issued at once; CloudNativePG's operator about 0.2 MiB an
  # environment's roles. Not measured: more than one database cluster. The limits are not added up
  # (eh-os D-241), and the requests stay those of the reference installation, so
  # `minimum_server/0` holds.
  def prerequisite_releases(uncapped \\ []) do
    [
      %{
        title: "CloudNativePG",
        release: "cnpg",
        namespace: "cnpg-system",
        chart: @cnpg_chart,
        name: "cloudnative-pg",
        version: @cnpg_version,
        # Its operator runs EHOS's databases.
        values: %{
          "priorityClassName" => @critical,
          "resources" => %{
            "requests" => %{"cpu" => "20m", "memory" => "80Mi"},
            "limits" => %{"memory" => "208Mi"}
          }
        }
      },
      %{
        title: "cert-manager",
        release: "cert-manager",
        namespace: @cert_manager_namespace,
        chart: @cert_manager_chart,
        name: "cert-manager",
        version: @cert_manager_version,
        # D-62: a certificate's Secret belongs to its Certificate, which an Ingress's belongs to,
        # so a route removed takes its key with it, whoever removes it. Its controller, cainjector
        # and webhook, which refuses writes while it is down, all read the one global class; the
        # top-level `resources` is the controller's alone.
        #
        # eh-os D-158 (eh-os#1195): a DNS-01 record is checked through the pod's resolver alone.
        # Otherwise cert-manager asks the zone's name servers by name, and `_acme-dns.<host>`'s is
        # `<host>`, which CoreDNS's rule answers with Traefik; the rule leaves the two names it
        # checks to the server's resolver, which reads what Let's Encrypt reads.
        values: %{
          "acmesolver" => %{"image" => %{"digest" => @cert_manager_solver}},
          "crds" => %{"enabled" => true},
          "dns01RecursiveNameserversOnly" => true,
          "enableCertificateOwnerRef" => true,
          "global" => %{"priorityClassName" => @critical},
          "image" => %{"digest" => @cert_manager_controller},
          "resources" => %{
            "requests" => %{"cpu" => "20m", "memory" => "112Mi"},
            "limits" => %{"memory" => "304Mi"}
          },
          "cainjector" => %{
            "image" => %{"digest" => @cert_manager_cainjector},
            "resources" => %{
              "requests" => %{"cpu" => "10m", "memory" => "48Mi"},
              "limits" => %{"memory" => "176Mi"}
            }
          },
          "startupapicheck" => %{"image" => %{"digest" => @cert_manager_startupapicheck}},
          "webhook" => %{
            "image" => %{"digest" => @cert_manager_webhook},
            "resources" => %{
              "requests" => %{"cpu" => "10m", "memory" => "48Mi"},
              "limits" => %{"memory" => "176Mi"}
            }
          }
        }
      },
      %{
        title: "trust-manager",
        release: "trust-manager",
        namespace: @cert_manager_namespace,
        chart: @trust_manager_chart,
        name: "trust-manager",
        version: @trust_manager_version,
        values: %{
          "app" => %{"trust" => %{"namespace" => @cert_manager_namespace}},
          "secretTargets" => %{"enabled" => false},
          "defaultPackage" => %{"enabled" => false},
          "image" => %{"digest" => @trust_manager_image},
          "priorityClassName" => @critical,
          "resources" => %{
            "requests" => %{"cpu" => "10m", "memory" => "48Mi"},
            "limits" => %{"memory" => "176Mi"}
          }
        }
      },
      %{
        title: "Traefik",
        release: "traefik",
        namespace: @ingress_namespace,
        chart: @traefik_chart,
        name: "traefik",
        version: @traefik_version,
        # The chart labels its pods with the release and its namespace.
        instance: "traefik-#{@ingress_namespace}",
        # Helm installs a chart's CRDs once, and never upgrades them: Traefik's own are applied
        # from the chart pulled, before each install, so a later pin brings its own; no other
        # (Traefik Hub's), for what nothing here runs.
        crds: "traefik/crds/traefik.io_*.yaml",
        values: %{
          "image" => %{
            "registry" => "docker.io",
            "repository" => "traefik",
            "tag" => @traefik_image
          },
          # eh-os D-117: it reads only its own namespace and `ehos-addresses`, by Roles there, never
          # the cluster's secrets (eh-os#846). Namespaced, it reads no IngressClass, so none is
          # made: the addresses name Traefik by the `kubernetes.io/ingress.class` annotation. Its
          # routes stay on `web` and `websecure`, k3s's Traefik's names, now on the pod's loopback
          # behind the bounds below.
          "rbac" => %{"namespaced" => true},
          "ingressClass" => %{"enabled" => false},
          # An application's address is an Ingress in `ehos-addresses` to an `ExternalName`
          # Service naming the entry's own Service in its environment (eh-os#828). The console's
          # route, the applications' HSTS and their redirect are in `ehos-ingress`, the route to
          # an `ExternalName` naming the governance plane's Service in `ehos-system`; so is the
          # console's Ingress where TLS ends in front. A list of namespaces replaces the release's
          # own, which the CRD provider reads alone. A Traefik route names another provider's
          # object, `noop@internal` the redirect's, only from `ehos-ingress`, which keeps it so
          # should the provider read more; an address's Ingress names the HSTS middleware there.
          "providers" => %{
            "kubernetesIngress" => %{
              "publishedService" => %{"enabled" => true},
              "allowExternalNameServices" => true,
              "namespaces" => [@addresses_namespace, @ingress_namespace]
            },
            "kubernetesCRD" => %{
              "allowExternalNameServices" => true,
              "crossProviderNamespaces" => [@ingress_namespace]
            },
            "file" => %{"enabled" => true, "content" => IngressBounds.routers(uncapped)}
          },
          # EmpoweredHouse/eh-os#2470: a client reaches `edge` (443) or `edge-web` (80), whose TCP
          # router holds at most so many connections from its address and passes each, behind a
          # PROXY v2 header naming it, to a middle entrypoint on the pod's loopback. Every
          # connection reaches that one from 127.0.0.1, so its router holds at most so many of
          # them all, and passes the bytes, header included, to `websecure` or `web`. These keep
          # every route, the console's passthrough with them, and read the header from loopback
          # alone; no other entrypoint reads one, so no client names another address. The routers
          # are `EhosPlatform.IngressBounds`', from the file provider, with the target's uncapped
          # addresses. Routers that name no entrypoint stay on `websecure` and `web`.
          "ports" => IngressBounds.ports(),
          # A full HTTP/2 connection, each stream an answer the client does not read, costs Traefik
          # about 1 MiB with 8 streams, and 2 to 3.5 MiB with 32: 8 lets 280 fit its memory.
          "additionalArguments" => [
            "--entryPoints.web.http2.maxConcurrentStreams=8",
            "--entryPoints.websecure.http2.maxConcurrentStreams=8"
          ],
          # Each client's own address, which the PROXY protocol header names to the governance
          # plane, so it holds each client to its share of the console's connections; behind
          # ServiceLB, a client entering through a node with no Traefik pod is that node's.
          "service" => %{"spec" => %{"externalTrafficPolicy" => "Local"}},
          "api" => %{"dashboard" => false},
          "global" => %{"checkNewVersion" => false},
          # eh-os D-244: one line for each HTTP request it routes, in JSON on standard output, where
          # EHOS's log collector reads it, with Traefik's own fields: among them the client's
          # address, which the PROXY protocol header names, the time, the method, the host, the
          # path, the status, the router and the backend's address. No header,
          # and no query string, which often holds a credential, such as a sign-in callback's
          # `code` (Traefik 3.7.3 and later). Its own lines are JSON too, so the collector reads
          # their fields. A TCP router, such as the console's passthrough, writes no access line.
          "accessLog" => %{
            "enabled" => true,
            "format" => "json",
            "fields" => %{
              "headers" => %{"defaultMode" => "drop"},
              "queryParameters" => %{"defaultMode" => "drop"}
            }
          },
          "log" => %{"format" => "json"},
          # Every request goes through it.
          "priorityClassName" => @critical,
          # EmpoweredHouse/eh-os#2438: a memory limit, so that many connections cannot fill the
          # node's memory; past it, Kubernetes restarts Traefik. Its chart sets GOMEMLIMIT to 90%
          # of the limit, so Go collects garbage before it. The limit is about 10 times what
          # Traefik 3.7.15 used idle, 30 to 45 MiB.
          "resources" => %{
            "requests" => %{"cpu" => "100m", "memory" => "128Mi"},
            "limits" => %{"memory" => "512Mi"}
          }
        }
      }
    ]
  end

  defp uncapped_given(nil), do: {:ok, nil}
  defp uncapped_given(given), do: IngressBounds.check(given)

  # eh-os D-229: the addresses given, or those Traefik's release passes by when none are; either
  # refused, before anything changes, where they hold a pod's address.
  defp ingress_uncapped(target, given) do
    with {:ok, uncapped} <- running_or_given(target, given),
         {:ok, pods} <- pod_ranges(target, uncapped),
         :ok <- uncapped |> IngressBounds.outside_pods(pods) |> kept_refused(given),
         do: {:ok, uncapped}
  end

  # A list nobody gave this run is the installation's: the refusal says so, and the ways out.
  defp kept_refused({:error, refusal}, nil) when is_binary(refusal),
    do:
      {:error,
       "The installation passes these addresses by the bounds of the connections to Traefik, " <>
         "and they are refused now. Give a new list, or none. " <> refusal}

  defp kept_refused(result, _given), do: result

  # No release in any state (a pending one too, left by an interrupted run) is a first install,
  # with no list; a release whose values cannot be read refuses, rather than install Traefik
  # without its list. A list read back is checked as one given. Every state is named: the pinned
  # Helm 4 has no `--all`, and Helm 3 lists only deployed and failed releases without a state.
  defp running_or_given(target, nil) do
    with {:ok, listed} <-
           traefik_read(
             target,
             ["list", "--namespace", @ingress_namespace, "--filter", "^traefik$"] ++
               @every_release_state ++ ["--output", "json"]
           ),
         {:ok, values} <- traefik_values(target, listed),
         do: values |> IngressBounds.running() |> IngressBounds.check() |> kept_refused(nil)
  end

  defp running_or_given(_target, given), do: {:ok, given}

  defp traefik_values(_target, []), do: {:ok, %{}}

  defp traefik_values(target, _listed),
    do:
      traefik_read(target, [
        "get",
        "values",
        "traefik",
        "--namespace",
        @ingress_namespace,
        "--output",
        "json"
      ])

  # Not helm_json/2, which answers `:error` for no such release and for no Helm: here each refuses.
  defp traefik_read(target, args) do
    kubeconfig = if target.kubeconfig, do: ["--kubeconfig", target.kubeconfig], else: []

    with {output, 0} <-
           helm_read(target.runner, args ++ ["--kube-context", target.context | kubeconfig]),
         {:ok, read} <- last_json(output) do
      {:ok, read}
    else
      :error ->
        {:error, "Helm's answer about Traefik's release is not JSON. Nothing was changed"}

      {:error, :not_found} = result ->
        failure("helm", result)

      result ->
        connection_hint(failure("helm", result))
    end
  end

  # The ranges the cluster gives its nodes' pods; none where its network plugin does not say them.
  defp pod_ranges(_target, []), do: {:ok, []}

  defp pod_ranges(target, _uncapped) do
    with {:ok, ranges} <-
           read_value(target, [
             "get",
             "nodes",
             "--request-timeout=10s",
             "-o",
             "jsonpath={.items[*].spec.podCIDRs[*]}"
           ]),
         do: {:ok, String.split(ranges)}
  end

  defp prerequisite(target, release) do
    with {:ok, installed?} <- release_installed(target, release),
         do: prerequisite(target, release, installed?)
  end

  defp prerequisite(target, release, installed?) do
    if installed? do
      # Not installed again, but still waited for, as `helm --wait` did: after a cluster or a
      # server restarts, cert-manager's webhook answers only once its pod is ready, and the CA
      # applied next is checked by it.
      target.progress.(
        {:step, "#{release.title} is installed (chart #{release.version}); waiting for it"}
      )

      kubectl(target, [
        "wait",
        "--for=condition=Available",
        "deployment",
        "--selector",
        "app.kubernetes.io/instance=#{Map.get(release, :instance, release.release)}",
        "--namespace",
        release.namespace,
        "--timeout=5m"
      ])
    else
      target.progress.({:step, "Installing #{release.title} (chart #{release.version})"})

      case release do
        %{crds: crds} -> install_with_crds(target, release, crds)
        _none -> install_prerequisite(target, release, release.chart, [])
      end
    end
  end

  # The installer owns these releases: an upgrade takes their fields back from whoever changed them
  # by hand, `kubectl patch` or `kubectl edit`, rather than failing on the conflict and leaving the
  # revision before it running (ehos-tools#429); a release left as it is keeps what was changed.
  # Helm takes them back only by server-side apply, which a release Helm 3 installed client-side is
  # moved to.
  defp install_prerequisite(target, release, chart, args) do
    helm(
      target,
      ["upgrade", "--install", release.release, chart] ++
        ["--namespace", release.namespace, "--create-namespace"] ++
        ["--server-side=true", "--force-conflicts"] ++
        set_flags(release.values) ++ args ++ ["--wait"]
    )
  end

  # The chart is pulled by its digest, which Helm checks, its CRDs applied server-side, and the
  # chart installed from what was pulled, without them. A CRD another manager holds differently,
  # another Traefik's, is a conflict that stops the install before anything of it is changed.
  defp install_with_crds(target, release, crds) do
    TmpDir.with_tmp_dir("ehos-#{release.release}", fn dir ->
      with :ok <- pull_unpacked(target, release.chart, dir),
           {:ok, files} <- crd_files(dir, crds),
           :ok <-
             kubectl(
               target,
               ["apply", "--server-side", "--field-manager=ehos-installer"] ++
                 Enum.flat_map(files, &["-f", &1])
             ) do
        chart = dir |> Path.join(crds) |> Path.dirname() |> Path.dirname()
        install_prerequisite(target, release, chart, ["--skip-crds"])
      end
    end)
  end

  defp pull_unpacked(target, chart, dir) do
    kubeconfig = if target.kubeconfig, do: ["--kubeconfig", target.kubeconfig], else: []
    args = ["--untar", "--untardir", dir, "--kube-context", target.context | kubeconfig]

    case helm_pull(target.runner, chart, args) do
      {_output, 0} -> :ok
      result -> pull_failure(chart, result)
    end
  end

  defp crd_files(dir, crds) do
    case dir |> Path.join(crds) |> Path.wildcard() |> Enum.sort() do
      [] -> {:error, "The chart pulled has no CRDs at #{crds}"}
      files -> {:ok, files}
    end
  end

  # Deployed at the pinned version with the same values; a release that is not there, or is there
  # otherwise, is installed again. A read that failed is an error: it does not say that the release
  # is not installed (ehos-tools#1850).
  defp release_installed(target, release) do
    with {:ok, listed} <-
           helm_json(target, [
             "list",
             "--namespace",
             release.namespace,
             "--filter",
             "^#{release.release}$",
             "--output",
             "json"
           ]),
         [%{"chart" => chart, "status" => "deployed"}] <- listed,
         true <- chart == "#{release.name}-#{release.version}",
         {:ok, values} <-
           helm_json(target, [
             "get",
             "values",
             release.release,
             "--namespace",
             release.namespace,
             "--output",
             "json"
           ]) do
      {:ok, (values || %{}) == release.values}
    else
      {:error, message} -> {:error, message}
      _other -> {:ok, false}
    end
  end

  # What Helm printed, or `:error`, which the callers take for "not installed": no such release, or
  # no Helm, which the install then says. A read that failed in any other way is
  # `{:error, message}`: one stopped at its limit, one that Helm ended itself, as it does 10
  # seconds into a TLS handshake, or an answer with no JSON, which is not printed, since it can hold
  # the release's values.
  defp helm_json(target, args) do
    kubeconfig = if target.kubeconfig, do: ["--kubeconfig", target.kubeconfig], else: []

    case helm_read(target.runner, args ++ ["--kube-context", target.context | kubeconfig]) do
      {output, 0} ->
        with :error <- last_json(output),
             do:
               {:error,
                "Helm's answer about what is installed is not JSON. A program that Helm runs, " <>
                  "such as a sign-in plugin of the kubeconfig, can print text beside it"}

      {:error, :timeout} = result ->
        connection_hint(failure("helm", result))

      {output, status} = result when is_integer(status) ->
        if String.contains?(output, "release: not found"),
          do: :error,
          else: connection_hint(failure("helm", result))

      _not_run ->
        :error
    end
  end

  @doc false
  # Helm's arguments for nested values, keys sorted so the arguments do not depend on a map's
  # order: `--set` for each, a list as Helm's `{a,b}`, of names, which hold no comma; `--set-json`
  # for a list of maps, which `--set` cannot write.
  def set_flags(values, prefix \\ []) do
    values
    |> Enum.sort()
    |> Enum.flat_map(fn
      {key, nested} when is_map(nested) ->
        set_flags(nested, prefix ++ [key])

      {key, [%{} | _] = maps} ->
        ["--set-json", "#{Enum.join(prefix ++ [key], ".")}=#{Jason.encode!(maps)}"]

      {key, list} when is_list(list) ->
        ["--set", "#{Enum.join(prefix ++ [key], ".")}={#{Enum.join(list, ",")}}"]

      {key, value} ->
        ["--set", "#{Enum.join(prefix ++ [key], ".")}=#{value}"]
    end)
  end

  @doc """
  Makes the installation's CA, for the target's host, and waits until it is issued. A cluster
  made before D-62 kept its CA in `ehos-system`, behind namespaced issuers, which go.
  """
  @spec certificate_authority(t()) :: :ok | {:error, Failure.message()}
  def certificate_authority(%__MODULE__{} = target) do
    target.progress.({:step, "Creating the installation's CA for #{target.host} (#{@local_ca})"})

    before =
      case ca_certificate(target) do
        {:ok, pem} -> pem
        _none -> nil
      end

    with {:ok, _rendered} <- apply_for_host(target, @local_ca),
         :ok <- wait_for_certificate(target, @cert_manager_namespace, @ca_name),
         {:ok, issued} <- ca_pem(target),
         :ok <- if(current?(issued, target.host), do: :ok, else: renew_ca(target)),
         :ok <- await_current(target, 30) do
      if before && not current?(before, target.host) do
        target.progress.(
          {:warning,
           "The CA of the installation was issued again, so that it signs #{target.host} and " <>
             "no IP address.",
           "Its key is the same. Replace each copy of its old certificate that you trust with " <>
             "the new one."}
        )
      end

      kubectl(target, [
        "delete",
        "issuer/#{@ca_name}",
        "issuer/ehos-local-selfsigned",
        "certificate/#{@ca_name}",
        "secret/#{@ca_name}",
        "-n",
        @namespace,
        "--ignore-not-found"
      ])
    end
  end

  # cert-manager issues a CA again when its names change, not when its name constraints do: a CA
  # made before eh-os#218, or one whose host was another before `--host` moved it (eh-os D-124), is
  # renewed, as `cmctl renew` does, with the same key and name, so what it signed still verifies.
  # Its Ready condition may still say the old certificate is: what decides is the issued
  # certificate itself, read until it permits the host and excludes every IP address.
  defp renew_ca(target) do
    issuing =
      Jason.encode!(%{
        "status" => %{
          "conditions" => [
            %{
              "type" => "Issuing",
              "status" => "True",
              "reason" => "ManuallyTriggered",
              "message" => "Its name constraints permit its host alone and no IP address"
            }
          ]
        }
      })

    kubectl(target, [
      "patch",
      "certificate/#{@ca_name}",
      "-n",
      @cert_manager_namespace,
      "--subresource=status",
      "--type=merge",
      "-p",
      issuing
    ])
  end

  defp await_current(target, attempts) do
    with {:ok, pem} <- ca_pem(target) do
      cond do
        current?(pem, target.host) ->
          :ok

        attempts > 1 ->
          target.clock.sleep(2_000)
          await_current(target, attempts - 1)

        true ->
          {:error,
           "The CA #{@ca_name} was not issued again for #{target.host} within a minute: " <>
             "see `kubectl describe certificate #{@ca_name} -n #{@cert_manager_namespace}`"}
      end
    end
  end

  defp ca_pem(target) do
    case ca_certificate(target) do
      {:error, {output, status}} -> failure("kubectl", {output, status})
      result -> result
    end
  end

  @doc """
  Whether a certificate, in PEM, has name constraints that exclude every IPv4 and IPv6 address.
  """
  @spec excludes_every_ip?(String.t()) :: boolean()
  def excludes_every_ip?(pem) do
    with [{:Certificate, der, _}] <- :public_key.pem_decode(pem),
         {:OTPCertificate, tbs, _, _} <- decode_certificate(der),
         {:OTPTBSCertificate, _, _, _, _, _, _, _, _, _, extensions} <- tbs,
         {:Extension, _, _, {:NameConstraints, _permitted, excluded}} <-
           Enum.find(List.wrap(extensions), &match?({:Extension, {2, 5, 29, 30}, _, _}, &1)) do
      ranges = for {:GeneralSubtree, {:iPAddress, range}, _, _} <- List.wrap(excluded), do: range
      <<0::64>> in ranges and <<0::256>> in ranges
    else
      _none -> false
    end
  end

  # The CA as the installation needs it: for its host alone, and no IP address.
  defp current?(pem, host), do: excludes_every_ip?(pem) and permits_only?(pem, host)

  @doc """
  Whether the CA in `pem` permits names under `host` alone: the DNS names its name constraints
  permit are that one host. A CA issued before its host changed permits the old one, and signs
  nothing a client would take for the new one.
  """
  @spec permits_only?(String.t(), String.t()) :: boolean()
  def permits_only?(pem, host) do
    with [{:Certificate, der, _}] <- :public_key.pem_decode(pem),
         {:OTPCertificate, tbs, _, _} <- decode_certificate(der),
         {:OTPTBSCertificate, _, _, _, _, _, _, _, _, _, extensions} <- tbs,
         {:Extension, _, _, {:NameConstraints, permitted, _excluded}} <-
           Enum.find(List.wrap(extensions), &match?({:Extension, {2, 5, 29, 30}, _, _}, &1)) do
      names = for {:GeneralSubtree, {:dNSName, name}, _, _} <- List.wrap(permitted), do: name
      names == [String.to_charlist(host)]
    else
      _none -> false
    end
  end

  # `:public_key` raises on DER that is not a certificate.
  defp decode_certificate(der) do
    :public_key.pkix_decode_cert(der, :otp)
  rescue
    _not_a_certificate -> nil
  end

  @doc """
  Gives pods the console's host and every name under it with no underscore in a label, through a
  CoreDNS rule that sends them to the ingress (D-45); the server's resolver answers the others,
  acme-dns's among them (eh-os D-158). CoreDNS reads the rule at start, so its pods are rolled
  out to take it, once for each rule: the rule's hash is on their template, and the same rule
  changes nothing, so an upgrade keeps name lookups in the cluster up.
  """
  @spec name_in_cluster(t()) :: :ok | {:error, Failure.message()}
  # The rule is read from the repository, its path a constant.
  # sobelow_skip ["Traversal.FileModule"]
  def name_in_cluster(%__MODULE__{} = target) do
    target.progress.({:step, "Giving pods the name #{target.host} (#{@coredns_custom})"})
    coredns = ["-n", "kube-system", "deployment/coredns"]

    # Patching the hash in rolls the pods out after the rule changed, or after a run that applied
    # it and stopped before they took it, and never again while it stays the same.
    with {:ok, rule} <- apply_for_host(target, @coredns_custom),
         hash = :sha256 |> :crypto.hash(rule) |> Base.encode16(case: :lower) |> binary_part(0, 16),
         patch =
           Jason.encode!(%{
             "spec" => %{
               "template" => %{"metadata" => %{"annotations" => %{@coredns_rule => hash}}}
             }
           }),
         :ok <- kubectl(target, ["patch", "--type=merge", "-p", patch | coredns]) do
      kubectl(target, ["rollout", "status", "--timeout=2m" | coredns])
    end
  end

  # Rendered for every host, ehos.localhost included, where it changes nothing: the local
  # cluster, which CI's Cluster job brings up, then runs the rendering a server runs.
  # sobelow_skip ["Traversal.FileModule"]
  defp apply_for_host(target, file) do
    TmpDir.with_tmp_dir("ehos-install", fn dir ->
      path = Path.join(dir, file)
      rendered = file |> manifest() |> File.read!() |> for_host(target.host)
      File.write!(path, rendered)
      with :ok <- kubectl(target, ["apply", "-f", path]), do: {:ok, rendered}
    end)
  end

  @doc """
  Writes `ehos.localhost` as `host` in a manifest: in a regular expression, where its dots are
  escaped once or twice, and as a plain name.

      iex> EhosPlatform.Install.for_host("dnsDomains: [ehos.localhost]", "ehos.1-2-3-4.sslip.io")
      "dnsDomains: [ehos.1-2-3-4.sslip.io]"

      iex> EhosPlatform.Install.for_host(~S"^([^._]+\\.)*ehos\\.localhost\\.$", "ehos.example.org")
      ~S"^([^._]+\\.)*ehos\\.example\\.org\\.$"
  """
  @spec for_host(String.t(), String.t()) :: String.t()
  def for_host(contents, host) do
    contents
    |> String.replace(~S"ehos\\.localhost", String.replace(host, ".", ~S"\\."))
    |> String.replace(~S"ehos\.localhost", String.replace(host, ".", ~S"\."))
    |> String.replace(@local_host, host)
  end

  @doc """
  Hands the console's Certificate to the chart in `package`, installed with `values`, when
  cert-manager made it for an Ingress and that chart makes it itself (eh-os D-117). Before D-117
  cert-manager made it from the console's Ingress annotation, owned by that Ingress; since, the
  chart makes it under the same name, and Helm refuses to take over an object it did not make. So
  one Helm did not make is marked as the release's, and freed from the Ingress, whose removal would
  otherwise delete it. Its Secret, and the certificate in it, stay as they are, and the console
  keeps being served while the release is upgraded.

  One an earlier run handed over, freed from the Ingress, of which cert-manager's ingress-shim
  still holds fields, or Helm an update as 0.5.2 left it, is given Helm's field ownership again,
  as its apply (Helm 4 applies server-side).

  Nothing else is done when there is none, when no Ingress owns it, or when the chart being
  installed is one from before D-117, which still asks for it through the Ingress: handed over then,
  cert-manager would stop keeping it in step with the Ingress, a changed host among it. A chart from
  before D-117 installed over one after makes Helm delete it, and its Secret with it, since
  cert-manager owns a Certificate's Secret here (D-62's `enableCertificateOwnerRef`): the console
  has no certificate until cert-manager issues one again for the Ingress.
  """
  @spec adopt_console_certificate(t(), Path.t(), [String.t()]) ::
          :ok | {:error, Failure.message()}
  def adopt_console_certificate(%__MODULE__{} = target, package, values) do
    args =
      kubectl_args(target, [
        "get",
        "certificate",
        @tls_secret,
        "-n",
        @namespace,
        "--ignore-not-found",
        "-o",
        "jsonpath={.metadata.name}={.metadata.ownerReferences[*].kind}"
      ])

    # The runner merges stderr into the output, where kubectl warns first: the value is last. What
    # cert-manager made for an Ingress is owned by it; its labels are the Ingress's, Helm's among
    # them, so they cannot tell it from the chart's.
    case target.runner.run("kubectl", args) do
      {output, 0} ->
        output
        |> String.split("\n", trim: true)
        |> List.last("")
        |> adopt(target, package, values)

      result ->
        failure("kubectl", result)
    end
  end

  defp adopt(@tls_secret <> "=" <> owners, target, package, values) do
    if "Ingress" in String.split(owners),
      do: hand_over_if_the_chart_makes_it(target, package, values),
      # Handed over before, by a run that stopped before Helm took its fields over.
      else: hand_over_fields(target)
  end

  defp adopt(_none, _target, _package, _values), do: :ok

  # The chart, rendered with the values it is installed with, makes the console's Certificate.
  defp hand_over_if_the_chart_makes_it(target, package, values) do
    case target.runner.run(
           "helm",
           ["template", "ehos", package, "--namespace", @namespace] ++ values
         ) do
      {output, 0} ->
        if makes_console_certificate?(output),
          do: hand_over_console_certificate(target),
          else: :ok

      result ->
        failure("helm", result)
    end
  end

  # The rendered documents, read as YAML rather than matched as text, so their keys' order and
  # quoting do not matter.
  defp makes_console_certificate?(rendered) do
    rendered
    |> YamlElixir.read_all_from_string!()
    |> Enum.any?(fn
      %{"kind" => "Certificate", "metadata" => %{"name" => @tls_secret}} -> true
      _other -> false
    end)
  end

  defp hand_over_console_certificate(target) do
    target.progress.({:step, "Handing the console's certificate over to the chart"})

    patch = %{
      "metadata" => %{
        "ownerReferences" => nil,
        "labels" => %{"app.kubernetes.io/managed-by" => "Helm"},
        "annotations" => %{
          "meta.helm.sh/release-name" => "ehos",
          "meta.helm.sh/release-namespace" => @namespace
        }
      }
    }

    with :ok <-
           kubectl(target, [
             "patch",
             "certificate",
             @tls_secret,
             "-n",
             @namespace,
             "--type=merge",
             "-p",
             Jason.encode!(patch)
           ]),
         do: hand_over_fields(target)
  end

  # Helm 4 installs by server-side apply, as the field manager `helm`, and is refused the fields
  # cert-manager's ingress-shim set, the labels it copied from the Ingress among them. So the
  # shim's entries among the Certificate's managed fields become Helm's apply: Helm then owns what
  # it applies, and drops what the chart no longer sets. Renamed alone they would stay an update,
  # which server-side apply counts as another owner than `helm`'s apply, still in conflict. 0.5.2
  # left them so, as an update of `helm`'s, which is taken over the same way. Nothing tells that
  # one from an update Helm makes when it applies client-side, as it goes on doing for a release
  # Helm 3 installed: there each upgrade that changes the Certificate costs one more patch here.
  defp hand_over_fields(target) do
    args =
      kubectl_args(target, [
        "get",
        "certificate",
        @tls_secret,
        "-n",
        @namespace,
        "--show-managed-fields",
        "-o",
        "jsonpath={.metadata.resourceVersion} {.metadata.managedFields}"
      ])

    with {output, 0} <- target.runner.run("kubectl", args),
         [version, json] <-
           output
           |> String.split("\n", trim: true)
           |> List.last("")
           |> String.split(" ", parts: 2),
         {:ok, fields} when is_list(fields) <- Jason.decode(json) do
      if Enum.any?(fields, &(shims?(&1) or helms?(&1, "Update"))) do
        renamed = helms_apply(fields)

        kubectl(target, [
          "patch",
          "certificate",
          @tls_secret,
          "-n",
          @namespace,
          "--type=json",
          "-p",
          # Refused if cert-manager wrote it since it was read; the next run reads it again.
          Jason.encode!([
            %{"op" => "test", "path" => "/metadata/resourceVersion", "value" => version},
            %{"op" => "replace", "path" => "/metadata/managedFields", "value" => renamed}
          ])
        ])
      else
        :ok
      end
    else
      {:ok, _not_a_list} ->
        {:error, "The console's Certificate's managed fields did not read"}

      [_not_two] ->
        {:error, "The console's Certificate's managed fields did not read"}

      {:error, %Jason.DecodeError{}} ->
        {:error, "The console's Certificate's managed fields did not read"}

      result ->
        failure("kubectl", result)
    end
  end

  # The shim's entries, and Helm's beside them, become one apply of Helm's, where the first of
  # them was: the API server keeps a single entry for each manager's apply. Its API version is that
  # of Helm's apply when there is one, the version Helm applies in.
  defp helms_apply(fields) do
    taken? = &(shims?(&1) or helms?(&1, "Update") or helms?(&1, "Apply"))
    {taken, kept} = Enum.split_with(fields, taken?)
    at = Enum.find_index(fields, taken?)

    entry =
      taken
      |> Enum.find(hd(taken), &helms?(&1, "Apply"))
      |> Map.merge(%{"manager" => "helm", "operation" => "Apply"})
      |> Map.put("fieldsV1", Enum.reduce(taken, %{}, &merge_fields(&2, &1["fieldsV1"] || %{})))

    List.insert_at(kept, at, entry)
  end

  # Of the Certificate itself, not of its status.
  defp shims?(entry),
    do: entry["manager"] == @ingress_shim and entry["subresource"] in [nil, ""]

  defp helms?(entry, operation),
    do:
      entry["manager"] == "helm" and entry["operation"] == operation and
        entry["subresource"] in [nil, ""]

  # Managed fields are a tree of the fields owned; two owners' together is their union.
  defp merge_fields(one, other),
    do: Map.merge(one, other, fn _key, a, b -> merge_fields(a, b) end)

  @doc """
  Waits, for at most `timeout` (two minutes unless given, as `kubectl wait` reads it), until
  cert-manager's Certificate `name` in `namespace` is ready:
  `:ok`, or `{:error, output}` with what `kubectl wait` printed when it is not by then or kubectl
  fails.
  """
  @spec wait_for_certificate(t(), String.t(), String.t(), String.t()) ::
          :ok | {:error, Failure.message()}
  def wait_for_certificate(%__MODULE__{} = target, namespace, name, timeout \\ "2m") do
    target.progress.({:step, "Waiting for the certificate #{namespace}/#{name}"})

    kubectl(target, [
      "wait",
      "--for=condition=Ready",
      "certificate/#{name}",
      "-n",
      namespace,
      "--timeout=#{timeout}"
    ])
  end

  @doc """
  The certificate of the installation's CA, in PEM, read from the cluster. Its key is never read.
  `{:error, {output, status}}` when kubectl fails, for the caller to explain.
  """
  @spec ca_certificate(t()) ::
          {:ok, String.t()} | {:error, Failure.message()} | {:error, {String.t(), integer()}}
  def ca_certificate(%__MODULE__{} = target) do
    args =
      kubectl_args(target, [
        "get",
        "secret",
        @ca_name,
        "-n",
        @cert_manager_namespace,
        "-o",
        "jsonpath={.data.ca\\.crt}"
      ])

    # The runner merges stderr into the output, and kubectl prints its warnings before the value,
    # so the value is the last line.
    with {output, 0} <- target.runner.run("kubectl", args),
         {:ok, pem} <-
           output |> String.split("\n", trim: true) |> List.last("") |> Base.decode64(),
         true <- String.starts_with?(pem, "-----BEGIN CERTIFICATE-----") do
      {:ok, pem}
    else
      {output, status} when is_integer(status) -> {:error, {output, status}}
      {:error, :not_found} = result -> failure("kubectl", result)
      _not_a_certificate -> {:error, "The secret #{@ca_name} holds no CA certificate"}
    end
  end

  @doc """
  Whether `ehos-system` holds the pull credential: `{:ok, true}`, `{:ok, false}` when kubectl says
  it is not there or that `ehos-system` is not (ehos-tools#300), and an error when kubectl could not
  say, as when the cluster does not answer. Before, any failure read as none, and environments went
  without it (ehos-tools#174).
  """
  @spec pull_credential(t()) :: {:ok, boolean()} | {:error, Failure.message()}
  def pull_credential(%__MODULE__{} = target),
    do: secret(target, @pull_credential, "the pull credential")

  defp secret(target, name, what) do
    args = kubectl_args(target, ["get", "secret", name, "-n", @namespace, "-o", "name"])

    case target.runner.run("kubectl", args) do
      {_output, 0} ->
        {:ok, true}

      {output, status} when is_integer(status) ->
        # The Secret's NotFound, or the namespace's on a cluster EHOS was never installed in
        # (ehos-tools#300), is an answer; "the server could not find the requested resource", a
        # proxy's or another server's NotFound, is not.
        if output =~ ~s|(NotFound): secrets "#{name}" not found| or
             output =~ ~s|(NotFound): namespaces "#{@namespace}" not found|,
           do: {:ok, false},
           else:
             {:error,
              "kubectl could not say whether #{@namespace} holds #{what} #{name}:\n" <> output}

      result ->
        failure("kubectl", result)
    end
  end

  @doc """
  Whether `ehos-system` holds the pull credential, reading anything but a clean answer as none.
  Deprecated in its documentation alone, so eh-os, which calls it, still builds with warnings as
  errors against a checkout of this package until it moves to `pull_credential/1` (ehos-tools#174).
  """
  @doc deprecated: "Use pull_credential/1, which says when kubectl could not answer"
  @spec pull_credential?(t()) :: boolean()
  def pull_credential?(%__MODULE__{} = target), do: pull_credential(target) == {:ok, true}

  @doc """
  Writes the pull credential for `registry` into `namespace`, `ehos-system` unless given,
  replacing one there: a
  `kubernetes.io/dockerconfigjson` Secret, applied from a file only this user reads, which is
  removed after. The token is never an argument of a program, nor in what a failure prints.
  `namespace` is a name, or the whole Namespace to apply with the Secret.
  """
  @spec write_pull_credential(t(), String.t(), String.t(), String.t()) ::
          :ok | {:error, Failure.message()}
  @spec write_pull_credential(t(), String.t(), String.t(), String.t(), String.t() | map()) ::
          :ok | {:error, Failure.message()}
  def write_pull_credential(
        %__MODULE__{} = target,
        registry,
        username,
        token,
        namespace \\ @namespace
      )
      when is_binary(token) and token != "" do
    {name, namespace} = namespace_document(namespace)

    where =
      if name == @namespace, do: @pull_credential, else: "#{name}/#{@pull_credential}"

    target.progress.({:step, "Writing the pull credential for #{registry} (#{where})"})
    auth = Base.encode64("#{username}:#{token}")
    config = %{"auths" => %{registry => %{"username" => username, "auth" => auth}}}
    dockerconfigjson = Base.encode64(Jason.encode!(config))

    apply_secret(
      target,
      pull_secret(name, dockerconfigjson),
      [token, auth, dockerconfigjson],
      "[the token]",
      namespace
    )
  end

  @doc false
  # The `kubernetes.io/dockerconfigjson` Secret of the pull credential in `namespace`.
  @spec pull_secret(String.t(), String.t()) :: map()
  def pull_secret(namespace, dockerconfigjson),
    do: %{
      "apiVersion" => "v1",
      "kind" => "Secret",
      "type" => "kubernetes.io/dockerconfigjson",
      "metadata" => %{"name" => @pull_credential, "namespace" => namespace},
      "data" => %{".dockerconfigjson" => dockerconfigjson}
    }

  @doc """
  Writes the SMTP user's password into `ehos-system` (eh-os D-36), replacing one there: an Opaque
  Secret the chart reads under `password`, applied as the pull credential is. The password is
  never an argument of a program, nor in what a failure prints.
  """
  @spec write_smtp_password(t(), String.t()) :: :ok | {:error, Failure.message()}
  def write_smtp_password(%__MODULE__{} = target, password)
      when is_binary(password) and password != "" do
    target.progress.({:step, "Writing the SMTP password (#{@smtp_secret})"})
    encoded = Base.encode64(password)

    secret = %{
      "apiVersion" => "v1",
      "kind" => "Secret",
      "type" => "Opaque",
      "metadata" => %{
        "name" => @smtp_secret,
        "namespace" => @namespace,
        "annotations" => %{@restart_pending => "pending"}
      },
      "data" => %{"password" => encoded}
    }

    apply_secret(target, secret, [password, encoded], "[the password]")
  end

  @doc """
  Writes the client secret of the installation's GitHub App, whose client id is `client_id`, into
  `ehos-system` (eh-os D-222), replacing one there: an Opaque Secret the chart reads under
  `#{@github_app_key}`, applied as the SMTP password is, and annotated with the client id. The
  secret is never an argument of a program, nor in what a failure prints.
  """
  @spec write_github_app_secret(t(), String.t(), String.t()) :: :ok | {:error, Failure.message()}
  def write_github_app_secret(%__MODULE__{} = target, client_id, client_secret)
      when is_binary(client_id) and is_binary(client_secret) and client_secret != "" do
    target.progress.({:step, "Writing the GitHub App's client secret (#{@github_app_secret})"})
    encoded = Base.encode64(client_secret)

    secret = %{
      "apiVersion" => "v1",
      "kind" => "Secret",
      "type" => "Opaque",
      "metadata" => %{
        "name" => @github_app_secret,
        "namespace" => @namespace,
        "annotations" => %{@restart_pending => "pending", @github_app_client_id => client_id}
      },
      "data" => %{@github_app_key => encoded}
    }

    apply_secret(target, secret, [client_secret, encoded], "[the client secret]")
  end

  @doc false
  # A Secret, with its namespace in case it is not there yet, applied from a file only this user
  # reads, which is removed after; what it holds, `hidden`, is replaced in what a failure prints.
  # `EhosPlatform.PublicCertificates` writes its Secrets in cert-manager's namespace through it.
  # `namespace` is the Namespace applied with it, its name alone unless given: a server-side apply
  # takes over what an earlier client-side apply set, and removes the labels and annotations it omits.
  # sobelow_skip ["Traversal.FileModule"]
  @spec apply_secret(t(), map(), [String.t()], String.t(), map() | nil) ::
          :ok | {:error, Failure.message()}
  def apply_secret(%__MODULE__{} = target, secret, hidden, placeholder, namespace \\ nil) do
    name = secret["metadata"]["name"]
    namespace = namespace || bare_namespace(secret["metadata"]["namespace"])
    in_namespace = namespace["metadata"]["name"]

    list = %{"apiVersion" => "v1", "kind" => "List", "items" => [namespace, secret]}

    # Server-side: a client-side apply keeps the whole object, the value in it, in the
    # `last-applied-configuration` annotation, a second copy anyone who may read the Secret's
    # metadata could read.
    with_private_json(name, list, fn path ->
      case kubectl(target, ["apply", "--server-side", "--force-conflicts", "-f", path]) do
        # One written before by a client-side apply keeps that copy until it is removed.
        :ok ->
          kubectl(target, [
            "annotate",
            "secret",
            name,
            "-n",
            in_namespace,
            "kubectl.kubernetes.io/last-applied-configuration-"
          ])

        error ->
          without(error, hidden, placeholder)
      end
    end)
  end

  # `json`, written to a file only this user reads, in a directory of its own, and `fun`
  # called with the file's path; the file is removed after, also when `fun` raises.
  # sobelow_skip ["Traversal.FileModule"]
  defp with_private_json(prefix, json, fun) do
    TmpDir.with_tmp_dir(prefix, fn dir ->
      path = Path.join(dir, "secret.json")
      # Made exclusively, so nothing already at the path, a link included, is written through.
      :ok = File.write(path, Jason.encode!(json), [:exclusive])
      File.chmod!(path, 0o600)

      try do
        fun.(path)
      after
        _ = File.rm(path)
      end
    end)
  end

  @doc """
  The chart that runs on an installation's server, rendered with the values of the Helm
  release's last deployed revision and, over them, the databases outside the installation that
  `opts` gives, as `chart/2` writes them: `helm template` of the chart of the version that runs,
  pulled by its digest, given those values in a file only this user reads, removed after. It
  changes nothing, so a caller lets the chart refuse a change before anything is written (T-29).

  The release's values hold no password: a password is in a Secret the values name.

  It renders the release's own values, not those `server/1` rebuilds from its options. So a
  refusal that only the rebuilt values cause shows at the install, after anything the caller
  wrote before it, such as a managing role's Secret.

  ## Options

    * `:external_databases` and `:external_under_development` — as for `chart/2`.
    * `:token` and `:username` — what Helm pulls the chart with, as for `server/1`; without a
      token, Helm's own login, if any.
    * `:name`, `:home`, `:runner`, `:env`, `:progress`, `:server_command`, `:name_option`,
      `:name_in_commands` — as for `server/1`.
  """
  @spec render_running(keyword()) :: {:ok, String.t()} | {:error, Failure.message()}
  def render_running(opts) do
    with {:ok, %{values: values}} when is_map(values) <- deployed(opts),
         {:ok, chart} <- running_chart(values),
         {:ok, target} <- tunnel_target(opts, "", %Source{chart: {:oci, chart}, modules: "."}),
         {:ok, auth} <- render_auth(target, opts) do
      with_private_json("ehos-values", values, &render_over(target, auth, &1, opts))
    else
      {:ok, %{values: nil}} -> {:error, "No EHOS runs on the server: nothing was rendered"}
      error -> error
    end
  end

  # The release's values in `path`, and the databases outside the installation over them.
  defp render_over(target, auth, path, opts),
    do: with_external_values(opts, &rendered(target, auth, ["-f", path | &1]))

  defp rendered(target, auth, values) do
    TmpDir.with_tmp_dir("ehos-cluster", fn dir ->
      with {:ok, package} <- chart_reference(target, dir, auth),
           do: template(target, package, values)
    end)
  end

  defp running_chart(values) do
    case running(values) do
      %{"chart" => "oci://" <> _ = chart} ->
        {:ok, chart}

      _unknown ->
        {:error,
         "The EHOS that runs recorded no chart of a release, so its chart cannot be rendered. " <>
           "Install a release of EHOS first"}
    end
  end

  # A release's chart is pulled with the token when one is given; without one, with Helm's own
  # login, if any.
  defp render_auth(target, opts) do
    case given_token(opts) do
      nil -> {:ok, nil}
      token -> with {:ok, username} <- username(target, opts), do: {:ok, {username, token}}
    end
  end

  # An error whose message has each of `hidden` replaced by `placeholder`.
  defp without({:error, message}, hidden, placeholder),
    do:
      {:error,
       Failure.map_text(
         message,
         &Enum.reduce(hidden, &1, fn secret, text ->
           String.replace(text, secret, placeholder)
         end)
       )}

  defp without(result, _hidden, _placeholder), do: result

  @doc """
  Writes the managing role of the database outside the installation `name` (eh-os D-170, T-29),
  `username` and `password`, into its Secret, `ehos-external-<name>` in `ehos-data`, through the
  kubeconfig `tunnel` wrote: `EhosPlatform.ExternalDatabases.secret/4`, written to a file only
  this user reads, removed after, as `apply_secret/5` writes one.

  A new Secret is made with `kubectl create`, which refuses one already there. One already there
  is replaced, at the version read, only when the installer made it for the same database: with
  its label, its annotation for `name`, and no owner, as CloudNativePG's Secrets have. Any other
  is refused, with what holds the name, and nothing is written. Neither the password nor its
  base64 is ever an argument of a program, nor in what a failure says. Returns `:created` or
  `:replaced`, with the version Kubernetes gave what it wrote, so a caller can tell later whether
  another run replaced it since.

  Options as `installed/1`'s, and `:progress`.
  """
  @spec write_external_secret(keyword(), String.t(), String.t(), String.t()) ::
          {:ok, {:created | :replaced, String.t()}} | {:error, Failure.message()}
  def write_external_secret(opts, name, username, password)
      when is_binary(password) and password != "" do
    with {:ok, held} <- external_secret_held(opts, name),
         do: write_external_secret(opts, name, username, password, held)
  end

  @doc """
  The Secret of the managing role of the database outside the installation `name`, read for
  `write_external_secret/5`: `nil` when there is none, the Secret when the installer made it for
  `name`, without its data, and a refusal, with what holds the name, for any other.
  Options as `installed/1`'s.
  """
  @spec external_secret_held(keyword(), String.t()) ::
          {:ok, map() | nil} | {:error, Failure.message()}
  def external_secret_held(opts, name) do
    with {:ok, target} <- tunnel_target(opts),
         {:ok, held} <- held_external(target, ExternalDatabases.secret_name(name)),
         do: ours(held, name)
  end

  defp ours(nil, _name), do: {:ok, nil}

  # Its data, the old password, is left out: the write needs who holds it and its version.
  defp ours(held, name) do
    case ExternalDatabases.holder(held, name) do
      :ours -> {:ok, Map.delete(held, "data")}
      {:theirs, why} -> {:error, theirs(name, why)}
    end
  end

  @doc """
  `write_external_secret/4` over `held`, what `external_secret_held/2` read earlier: a Secret made
  or changed since is refused by Kubernetes, since a new one is made with `kubectl create` and one
  there is replaced at the version read, and nothing is written.
  """
  @spec write_external_secret(keyword(), String.t(), String.t(), String.t(), map() | nil) ::
          {:ok, {:created | :replaced, String.t()}} | {:error, Failure.message()}
  def write_external_secret(opts, name, username, password, held)
      when is_binary(password) and password != "" do
    secret = ExternalDatabases.secret_name(name)
    hidden = [password, Base.encode64(password)]

    with {:ok, target} <- tunnel_target(opts) do
      target.progress.(
        {:step, "Writing the managing role of #{name} (#{@data_namespace}/#{secret})"}
      )

      held
      |> external_written(target, name, {username, password})
      |> without(hidden, "[the password]")
    end
  end

  @doc """
  The Secret of the managing role of the database outside the installation `name`, without its
  data, or `nil` when there is none: read by `resources remove-database` before its install, for
  `delete_external_secret/3`. Options as `installed/1`'s.
  """
  @spec external_secret(keyword(), String.t()) :: {:ok, map() | nil} | {:error, Failure.message()}
  def external_secret(opts, name) do
    with {:ok, target} <- tunnel_target(opts),
         {:ok, held} <- held_external(target, ExternalDatabases.secret_name(name)),
         do: {:ok, held && Map.delete(held, "data")}
  end

  @doc """
  Deletes the Secret of the managing role of the database outside the installation `name`,
  `ehos-external-<name>` in `ehos-data`, once it left the chart's list (eh-os D-192, T-29), through
  the kubeconfig `tunnel` wrote. `held` is the Secret `external_secret/2` read before the install,
  and the delete names its uid and version as preconditions (ehos-tools T-58), so one that changed
  since, such as another command's, is kept. Only one the installer made for `name` is deleted, as
  `write_external_secret/4` replaces one: another is kept, and the answer says why. Returns
  `:deleted`, `:absent` when there is none, or `{:kept, why}`.

  Options as `installed/1`'s, `:progress`, and `:held` as `server/1` takes it, asked before the
  delete.
  """
  @spec delete_external_secret(keyword(), String.t(), map() | nil) ::
          {:ok, :deleted | :absent | {:kept, String.t()}} | {:error, Failure.message()}
  def delete_external_secret(_opts, _name, nil), do: {:ok, :absent}

  def delete_external_secret(opts, name, held) do
    case ExternalDatabases.holder(held, name) do
      :ours ->
        with :ok <- secret_held(opts, name),
             {:ok, target} <- tunnel_target(opts),
             do: external_deleted(target, name, held)

      {:theirs, why} ->
        {:ok, {:kept, why}}
    end
  end

  # The install is done by now: only the delete is left.
  defp secret_held(opts, name) do
    case Keyword.get(opts, :held, fn -> :ok end).() do
      :ok ->
        :ok

      {:error, message} ->
        {:error,
         "#{message} The Secret #{@data_namespace}/#{ExternalDatabases.secret_name(name)} was " <>
           "not deleted."}
    end
  end

  defp external_deleted(target, name, held) do
    secret = ExternalDatabases.secret_name(name)

    target.progress.(
      {:step, "Deleting the managing role of #{name} (#{@data_namespace}/#{secret})"}
    )

    options = %{
      "apiVersion" => "v1",
      "kind" => "DeleteOptions",
      "preconditions" => %{
        "uid" => get_in(held, ["metadata", "uid"]),
        "resourceVersion" => get_in(held, ["metadata", "resourceVersion"])
      }
    }

    with_private_json(secret, options, fn path ->
      "kubectl"
      |> target.runner.run(
        kubectl_args(target, [
          "delete",
          "--request-timeout=10s",
          "--raw",
          "/api/v1/namespaces/#{@data_namespace}/secrets/#{secret}",
          "-f",
          path
        ])
      )
      |> deleted_answer()
    end)
  end

  # kubectl prints the Secret it deleted, with its data: never read, never said.
  defp deleted_answer({_output, 0}), do: {:ok, :deleted}

  defp deleted_answer({output, status}) when is_integer(status) do
    cond do
      output =~ "(NotFound)" -> {:ok, :absent}
      output =~ "(Conflict)" -> {:ok, {:kept, "it changed since ehosctl read it"}}
      true -> failure("kubectl", {errors_only(output), status})
    end
  end

  defp deleted_answer(result), do: failure("kubectl", result)

  # A delete cut off after the server answered may have printed part of the Secret, data with it:
  # only kubectl's own error lines are said.
  defp errors_only(output) do
    output
    |> String.split("\n")
    |> Enum.filter(
      &String.starts_with?(&1, [
        "Error from server",
        "error:",
        "Unable to connect to the server",
        "The connection to the server"
      ])
    )
    |> Enum.join("\n")
  end

  defp external_written(nil, target, name, {username, password}) do
    manifest = ExternalDatabases.secret(name, username, password)

    with_private_json(ExternalDatabases.secret_name(name), manifest, fn path ->
      written_version(target, ["create", "-f", path], :created, name)
    end)
  end

  defp external_written(held, target, name, {username, password}) do
    secret = ExternalDatabases.secret_name(name)

    case {ExternalDatabases.holder(held, name), get_in(held, ["metadata", "resourceVersion"])} do
      {:ours, version} when is_binary(version) ->
        manifest = ExternalDatabases.secret(name, username, password, version)
        with_private_json(secret, manifest, &replaced(target, &1, name))

      {:ours, _no_version} ->
        {:error, "kubectl gave the Secret #{@data_namespace}/#{secret} without its version"}

      {{:theirs, why}, _version} ->
        {:error, theirs(name, why)}
    end
  end

  defp theirs(name, why),
    do:
      "The Secret #{@data_namespace}/#{ExternalDatabases.secret_name(name)} is there, and the " <>
        "installer did not make it for #{name}: #{why}. Nothing was written. Remove that " <>
        "Secret if nothing uses it, or give the database another name"

  defp replaced(target, path, name),
    do: written_version(target, ["replace", "-f", path], :replaced, name)

  # Only the version is printed, never the Secret, which holds the password. The runner merges
  # stderr, so a warning can come before it or after it, on its line too: the version is the
  # digits that start a line, as Kubernetes gives it.
  # T-58: asked under the Lease, the write's request ends within 10 seconds, which the server is
  # told too. That narrows the time in which it can land after the Lease expired; what keeps a late
  # write from replacing another run's is the version it names, or `create`'s refusal of one there.
  defp written_version(target, args, done, name) do
    with {:ok, output} <-
           kubectl_output(
             target,
             args ++ ["--request-timeout=10s", "-o", "jsonpath={.metadata.resourceVersion}"]
           ) do
      case Regex.run(~r/^\d+/m, output) do
        [version] ->
          {:ok, {done, version}}

        nil ->
          {:error,
           "kubectl wrote the Secret #{@data_namespace}/#{ExternalDatabases.secret_name(name)} " <>
             "without saying its version"}
      end
    end
  end

  # The Secret `name` in `ehos-data` as kubectl gives it, or nil when it is not there. Its data
  # is in the answer, which is read, never said.
  defp held_external(target, name) do
    args =
      kubectl_args(target, [
        "get",
        "secret",
        name,
        "-n",
        @data_namespace,
        "-o",
        "json",
        "--request-timeout=10s"
      ])

    "kubectl" |> target.runner.run(args) |> held_answer(name)
  end

  # kubectl prints the Secret as indented JSON, after any warning: read whole, never said, since
  # it holds the data.
  defp held_answer({output, 0}, name) do
    case object_in(output) do
      {:ok, %{"kind" => "Secret"} = held} -> {:ok, held}
      _other -> {:error, "kubectl gave something other than the Secret #{name}"}
    end
  end

  defp held_answer({output, status}, name) when is_integer(status) do
    if output =~ ~s|(NotFound): secrets "#{name}" not found|,
      do: {:ok, nil},
      else:
        {:error, "kubectl could not say whether #{@data_namespace} holds #{name}:\n" <> output}
  end

  defp held_answer(result, _name), do: failure("kubectl", result)

  @doc """
  The cluster `EhosPlatform.InstallLease` reads and writes the Lease in, through the kubeconfig
  `ehosctl server tunnel` wrote. Options as `installed/1`'s.
  """
  @spec lease_target(keyword()) :: {:ok, t()} | {:error, Failure.message()}
  def lease_target(opts), do: tunnel_target(opts)

  # The installation's cluster through the kubeconfig `tunnel` wrote, for a call that reads or
  # writes objects there, or renders `source`'s chart for its `host`. A call that renders nothing
  # gives neither.
  defp tunnel_target(opts, host \\ "", source \\ %Source{chart: {:directory, "."}, modules: "."}) do
    name = Keyword.get(opts, :name, "trial")
    dir = opts |> Keyword.get(:home, "~/.ehos") |> Env.expand(opts) |> Path.join(name)

    with true <- Server.valid_name?(name) || {:error, Server.name_rule()},
         {:ok, kubeconfig} <- kubeconfig(dir, tunnel_command(opts)) do
      {:ok,
       %__MODULE__{
         context: "ehos-#{name}",
         host: host,
         source: source,
         kubeconfig: kubeconfig,
         runner: Keyword.get(opts, :runner, CommandRunnerImpl),
         progress: Keyword.get(opts, :progress, &quiet/1),
         server_command: required!(opts, :server_command)
       }}
    end
  end

  @doc """
  Installs or upgrades the chart, packaged as a distribution is, and waits until EHOS is ready and
  the console's certificate is issued. A console Certificate cert-manager made for the console's
  Ingress is handed over to a chart that makes it itself first (`adopt_console_certificate/3`).

  ## Options

    * `:repository` and `:digest` — the image, always by digest (required).
    * `:ca_file` — the CA's certificate, which environments are given (D-59) (required).
    * `:allowed_image_prefixes` — where a pod in an environment may pull from (D-55).
    * `:pull_credential?` — whether `ehos-system` holds the pull credential, which is then given
      to environments (D-55).
    * `:own_pull_credential?` — whether EHOS's own pods pull with it too, as on a server that
      holds one; the local cluster's image comes from its own registry. Then
      `ehos-data`, where EHOS's keeper runs (eh-os D-171), is made before the chart, as the chart
      makes it, and given a copy of the credential `ehos-system` holds, which must be there
      first: without it, nothing is installed.
    * `:installation` — what the installation is, the chart's `installation` value (D-90): a map
      of `name`, `provider`, `region` and `size`, each a line of text. None says nothing.
    * `:installed` — what is installed, `version`, `image` and `chart`, the release's `installed`
      value, which nothing in the chart reads and `installed/1` reads back (eh-os D-92). None
      writes none.
    * `:public_certificates` — a keyword list for certificates from an ACME server (eh-os
      D-158), the console's and the addresses' ACME issuers then named in place of the
      installation's CA, with `EhosPlatform.PublicCertificates.chart_values/1`'s `:server`,
      `:ca_bundle` and `:records`, the DNS records' values, which the release holds no longer
      without them. The console's certificate is then waited for 10 minutes. None, or `false`: the
      installation's CA.
    * `:allowed_domains` — the chart's `environments.domains.allowed` (eh-os D-155), a list of
      domains `EhosPlatform.AllowedDomains.check/2` takes. None leaves it to the chart, which
      allows none.
    * `:license_server_url` — the chart's `governance.license.serverUrl` (eh-os D-212); `""`
      makes no call to a license server. None leaves it to the chart, EmpoweredHouse's.
    * `:second_factor_key_secret` — the chart's `governance.secondFactorKey.existingSecret`
      (eh-os D-257), the name of a Secret. None leaves it to the chart, which makes one.
    * `:own_secrets` — the names of the installation's other own Secrets, and the ids of OpenBao's
      keys (`t:own_secrets/0`), each the chart's value of that name. None leaves them to the chart.
    * `:external_databases` — the chart's `dataResources.external` (eh-os D-170), a list of
      `t:EhosPlatform.ExternalDatabases.entry/0`. None leaves it to the chart, which lists none.
    * `:external_under_development` — the chart's `dataResources.externalUnderDevelopment`, which
      a list with an entry needs in EHOS 0.30.0 and 0.31.0, for development only. A later chart
      ignores it. None leaves it to the chart.
    * `:registry_auth` — `{username, token}` for the registry a release's chart is pulled from,
      given to Helm in a registry configuration only this user reads, removed after, never on a
      command line. None leaves Helm its own login, if any.
    * `:expected_mark` — as `server/1`'s: the release's mark (`t:mark/0`) the caller read, which
      the history is checked against just before `helm upgrade`, with `:server_command` and the
      other options of `server/1` that name the tunnel in a failed read's hint. None: no check.
    * `:values_files` — paths of Helm values files, each given to Helm as `-f`, for chart values
      that no other option sets, such as the `parameters` of an instance's PostgreSQL. A value
      that this function sets wins over the same value in a file. A path must not hold a comma,
      since Helm splits `-f` at commas. None gives no file.
  """
  @spec chart(t(), keyword()) :: :ok | {:error, Failure.message()}
  def chart(%__MODULE__{} = target, opts) do
    installed =
      with_external_values(opts, &upgrade_chart(target, opts, chart_args(target, opts, &1)))

    # eh-os D-158: Let's Encrypt can take minutes for the console's DNS-01 order.
    {secret, timeout} =
      if opts[:public_certificates], do: {@public_tls_secret, "10m"}, else: {@tls_secret, "2m"}

    with :ok <- installed, do: wait_for_certificate(target, @namespace, secret, timeout)
  end

  defp upgrade_chart(target, opts, values) do
    TmpDir.with_tmp_dir("ehos-cluster", fn dir ->
      with {:ok, package} <- chart_reference(target, dir, opts[:registry_auth]),
           :ok <- held(opts, "the console's certificate"),
           :ok <- adopt_console_certificate(target, package, values),
           :ok <- data_pull_credential(target, opts[:own_pull_credential?] not in [nil, false]),
           # Helm has no compare-and-set: the history is read again just before it writes.
           :ok <- unchanged_since(target, opts),
           :ok <- held(opts, "Helm") do
        target.progress.({:step, "Installing EHOS and waiting until it is ready"})

        helm(
          target,
          [
            "upgrade",
            "--install",
            "ehos",
            package,
            "--namespace",
            @namespace,
            "--create-namespace",
            "--wait",
            "--timeout",
            "#{@helm_wait_minutes}m"
          ] ++ values
        )
        |> or_expired(opts)
      end
    end)
  end

  # A credential the cluster held before this run was tested by nothing in it, and a node does not
  # pull a public image without a credential that GHCR refuses.
  defp or_expired({:error, message} = error, opts) do
    if opts[:own_pull_credential?] && !opts[:registry_auth],
      do:
        {:error,
         Failure.added(
           message,
           "\nThe cluster pulls images with the pull credential it held before this run, " <>
             "#{@namespace}/#{@pull_credential}. If its token expired, GHCR refuses it: set " <>
             "GHCR_TOKEN to a new token, and run the command again"
         )},
      else: error
  end

  defp or_expired(result, _opts), do: result

  # eh-os D-170: the databases outside the installation go to Helm in a values file only this
  # user reads, removed after, never in an argument: each holds a CA's PEM, an RDS bundle is
  # about 160 KB, and Linux takes at most 128 KiB in one argument. `fun` gets the file's `-f`, or
  # nothing when `opts` gives neither value.
  defp with_external_values(opts, fun) do
    given =
      %{}
      |> put_given("external", Keyword.get(opts, :external_databases))
      |> put_given("externalUnderDevelopment", Keyword.get(opts, :external_under_development))

    if given == %{},
      do: fun.([]),
      else: with_private_json("ehos-external", %{"dataResources" => given}, &fun.(["-f", &1]))
  end

  defp put_given(map, _key, nil), do: map
  defp put_given(map, key, value), do: Map.put(map, key, value)

  # eh-os D-171: the keeper, in ehos-data, pulls EHOS's image as EHOS's own pods do, and a pod pulls
  # only with a Secret of its own namespace. The namespace is made as the chart makes it, which then
  # takes it over; on an upgrade it is the chart's already. It is made even when the chart lists no
  # instance, and so makes no keeper: it then stays empty but for the credential, and the chart
  # takes it over once it lists one. The namespace goes whole in the apply of the Secret: applied
  # on its own, client-side, a server-side apply of its name alone took its labels back, and Helm
  # then refused it (eh-os#1632). The installer then shares these fields with Helm: a chart that
  # drops or changes one must change data-namespace.yaml with it.
  defp data_pull_credential(_target, false), do: :ok

  defp data_pull_credential(target, true) do
    namespace = @data_namespace_manifest |> manifest() |> YamlElixir.read_from_file!()

    with :none <- copy_pull_credential(target, namespace) do
      {:error,
       "EHOS's keeper runs in #{@data_namespace} and pulls EHOS's image with the pull " <>
         "credential, and #{@namespace} holds none to copy: set GHCR_TOKEN to a classic GitHub " <>
         "token with read:packages"}
    end
  end

  @doc false
  # Copies the pull credential `ehos-system` holds into `namespace`, a name or the Namespace to
  # apply with it, as `apply_secret/5` writes a Secret; `:none` when `ehos-system` holds none.
  # `EhosPlatform.PublicCertificates` copies it into acme-dns's namespace through it.
  @spec copy_pull_credential(t(), String.t() | map()) ::
          :ok | :none | {:error, Failure.message()}
  def copy_pull_credential(%__MODULE__{} = target, namespace) do
    # Before kubectl: a namespace of another shape fails before the credential is read.
    namespace = namespace_document(namespace)

    with {:ok, encoded} <- held_pull_credential(target),
         do: copy_credential(encoded, target, namespace)
  end

  # The `.dockerconfigjson` of the pull credential `ehos-system` holds, in base64, or "". Read as
  # JSON, since a jsonpath that fails makes kubectl print the whole Secret; a failed `get` prints
  # the API server's error, not the object.
  defp held_pull_credential(target) do
    args =
      kubectl_args(target, [
        "get",
        "secret",
        @pull_credential,
        "-n",
        @namespace,
        "--ignore-not-found",
        @request_timeout,
        "-o",
        "json"
      ])

    case target.runner.run("kubectl", args) do
      {output, 0} -> {:ok, held_config(object_in(output))}
      result -> failure("kubectl", result)
    end
  end

  defp held_config({:ok, %{"data" => %{".dockerconfigjson" => encoded}}}) when is_binary(encoded),
    do: encoded

  defp held_config(_none), do: ""

  # A hash of the token in the pull credential `ehos-system` holds for the registry, computed in
  # memory and never kept, or nil when it holds none.
  defp held_token_hash(target) do
    with {:ok, encoded} <- held_pull_credential(target), do: {:ok, held_token(encoded)}
  end

  defp held_token(encoded) do
    with {:ok, json} <- Base.decode64(encoded),
         {:ok, %{"auths" => %{@registry => %{"auth" => auth}}}} when is_binary(auth) <-
           Jason.decode(json),
         {:ok, pair} <- Base.decode64(auth),
         [_username, token] <- String.split(pair, ":", parts: 2) do
      token_hash(token)
    else
      _none -> nil
    end
  end

  defp token_hash(token), do: :crypto.hash(:sha256, token)

  defp copy_credential(encoded, target, {name, namespace}) do
    case Base.decode64(encoded) do
      {:ok, json} when json != "" ->
        target.progress.({:step, "Copying the pull credential into #{name}/#{@pull_credential}"})
        hidden = [encoded, json | auths(json)]
        secret = pull_secret(name, encoded)
        apply_secret(target, secret, hidden, "[the credential]", namespace)

      _none ->
        :none
    end
  end

  defp bare_namespace(name),
    do: %{"apiVersion" => "v1", "kind" => "Namespace", "metadata" => %{"name" => name}}

  # A namespace's name, and the Namespace to apply with a Secret in it, from either.
  defp namespace_document(name) when is_binary(name), do: {name, bare_namespace(name)}
  defp namespace_document(%{} = namespace), do: {namespace["metadata"]["name"], namespace}

  # Each registry's `auth` in a `.dockerconfigjson`, and the `user:token` it encodes, longest first,
  # so that a failure that prints one field alone does not print the token.
  defp auths(json) do
    case Jason.decode(json) do
      {:ok, %{"auths" => %{} = registries}} ->
        registries
        |> Map.values()
        |> Enum.flat_map(&auth_values/1)
        # An empty token would put the placeholder between every character of the message.
        |> Enum.reject(&(&1 == ""))
        |> Enum.sort_by(&String.length/1, :desc)

      _not_a_config ->
        []
    end
  end

  defp auth_values(%{"auth" => auth}) when is_binary(auth) and auth != "" do
    case Base.decode64(auth) do
      {:ok, plain} -> [auth, plain | tl(String.split(plain, ":", parts: 2))]
      :error -> [auth]
    end
  end

  defp auth_values(_registry), do: []

  @doc """
  The chart rendered with the values `chart/2` installs it with, as `helm template` writes it:
  `EhosPlatform.PublicCertificates.issuers/2` takes the ACME issuers from it before the chart is
  installed. Options as `chart/2`'s.
  """
  @spec render(t(), keyword()) :: {:ok, String.t()} | {:error, Failure.message()}
  def render(%__MODULE__{} = target, opts) do
    with_external_values(
      opts,
      &rendered(target, opts[:registry_auth], chart_args(target, opts, &1))
    )
  end

  defp template(target, package, values) do
    case target.runner.run(
           "helm",
           ["template", "ehos", package, "--namespace", @namespace] ++ values
         ) do
      {output, 0} -> {:ok, output}
      result -> failure("helm", result)
    end
  end

  defp chart_args(target, opts, external_files) do
    repository = required!(opts, :repository)
    digest = required!(opts, :digest)
    ca_file = required!(opts, :ca_file)
    prefixes = Keyword.get(opts, :allowed_image_prefixes, [ImagePrefixes.ehos()])
    pull? = Keyword.get(opts, :pull_credential?, false)

    # D-90: what the installation is, for its page. JSON, since a size such as `4 OCPUs, 24 GB`
    # holds a comma, which `--set` would split on.
    described = described_args(Keyword.get(opts, :installation, %{}))
    # D-92: what runs, for `ehosctl upgrade` to read back through the kubeconfig.
    recorded = installed_args(Keyword.get(opts, :installed))
    # eh-os D-113: how long a sign-in to an application lasts, which the chart checks; JSON, as
    # the installation's description is.
    sign_in = sign_in_args(Keyword.get(opts, :sign_in))
    # eh-os D-105: whether a promotion to production needs a second person; none, the chart's.
    four_eyes = four_eyes_args(Keyword.get(opts, :four_eyes))
    # eh-os D-36: the SMTP server, and the Secret its password is in when it authenticates; JSON,
    # as the sign-in limits are. None: the chart's default, which sends no mail.
    mail = mail_args(Keyword.get(opts, :mail))
    # eh-os D-222: the GitHub App's client id; its secret is in `ehos-github-app`, which the
    # chart names by default. None: no app.
    github_app =
      github_app_args(Keyword.get(opts, :github_app)) ++
        owner_args(Keyword.get(opts, :github_app_owner))

    # eh-os D-257: the installation's own Secret with the 2FA key. None: the chart's.
    second_factor_key = second_factor_key_args(Keyword.get(opts, :second_factor_key_secret))
    # ehos-tools#1804: the other Secrets of the installation's own. None: the chart's.
    own_secrets = own_secrets_args(Keyword.get(opts, :own_secrets))

    # eh-os D-155: the company's domains a person may map an entry to; JSON, as a list.
    allowed = allowed_args(Keyword.get(opts, :allowed_domains))
    # eh-os D-212, D-268: the license server's address; JSON, so that an empty one stays a string.
    license = license_args(Keyword.get(opts, :license_server_url))

    own =
      if Keyword.get(opts, :own_pull_credential?, false),
        do: ["--set", "imagePullSecrets[0].name=#{@pull_credential}"],
        else: []

    public = public_args(Keyword.get(opts, :public_certificates))
    issuers = if public == [], do: {@ca_name, @ca_name}, else: acme_issuers()
    secret = if public == [], do: @tls_secret, else: @public_tls_secret

    # Helm puts `--set` over a file whatever their order; the files come first, so the command
    # reads in the order Helm applies it.
    files = values_args(Keyword.get(opts, :values_files))

    # eh-os D-170: the databases outside the installation, in a file of their own after the
    # others (`with_external_values/2`). The managing role's password is in its Secret, never here.
    files ++
      external_files ++
      chart_values(target, repository, digest, ca_file, prefixes, pull?, {secret, issuers}) ++
      described ++
      recorded ++
      sign_in ++
      four_eyes ++
      mail ++
      github_app ++ second_factor_key ++ own_secrets ++ allowed ++ license ++ own ++ public
  end

  defp license_args(url) when is_binary(url),
    do: ["--set-json", "governance.license.serverUrl=#{Jason.encode!(url)}"]

  defp license_args(nil), do: []

  # eh-os D-158: the chart's `publicCertificates`, with cert-manager's own HTTP-01 solver, so its
  # policy and cert-manager name the same digest. `public` is a keyword of
  # `EhosPlatform.PublicCertificates.chart_values/1`'s options, `:server`, `:ca_bundle` and
  # `:records`, or nil.
  defp public_args(nil), do: []
  defp public_args(false), do: []

  defp public_args(public) when is_list(public),
    do:
      PublicCertificates.chart_values(
        Keyword.put(
          public,
          :solver_image,
          "quay.io/jetstack/cert-manager-acmesolver@#{@cert_manager_solver}"
        )
      )

  defp acme_issuers,
    do: {PublicCertificates.console_issuer(), PublicCertificates.addresses_issuer()}

  defp described_args(empty) when map_size(empty) == 0, do: []

  defp described_args(installation),
    do: ["--set-json", "installation=#{Jason.encode!(installation)}"]

  defp values_args(nil), do: []
  defp values_args(files) when is_list(files), do: Enum.flat_map(files, &["-f", &1])

  defp installed_args(nil), do: []
  defp installed_args(installed), do: ["--set-json", "installed=#{Jason.encode!(installed)}"]

  defp sign_in_args(limits) when is_map(limits) and map_size(limits) > 0,
    do: ["--set-json", "governance.signIn=#{Jason.encode!(limits)}"]

  defp sign_in_args(_none), do: []

  defp four_eyes_args(given) when is_boolean(given),
    do: ["--set-json", "governance.promotion.fourEyes=#{given}"]

  defp four_eyes_args(nil), do: []

  defp allowed_args(domains) when is_list(domains),
    do: ["--set-json", "environments.domains.allowed=#{Jason.encode!(domains)}"]

  defp allowed_args(nil), do: []

  defp mail_args(%{"smtp" => %{} = smtp} = mail),
    do: [
      "--set-json",
      "governance.mail=#{Jason.encode!(%{mail | "smtp" => smtp_with_secret(smtp)})}"
    ]

  defp mail_args(_none), do: []

  defp github_app_args(id) when is_binary(id),
    do: ["--set-json", "governance.github.app.clientId=#{Jason.encode!(id)}"]

  defp github_app_args(nil), do: []

  # eh-os D-237: JSON, so that YAML reads a name of digits alone as a string, which the chart needs.
  defp owner_args(owner) when is_binary(owner),
    do: ["--set-json", "governance.github.app.owner=#{Jason.encode!(owner)}"]

  defp owner_args(nil), do: []

  # JSON, as the owner is: a Secret's name may be digits alone.
  defp second_factor_key_args(name) when is_binary(name),
    do: ["--set-json", "governance.secondFactorKey.existingSecret=#{Jason.encode!(name)}"]

  defp second_factor_key_args(nil), do: []

  defp own_secrets_read(opts) do
    names =
      secret_names(%{
        own_secrets: Keyword.get(opts, :own_secrets) || %{},
        second_factor_key_secret: Keyword.get(opts, :second_factor_key_secret)
      })

    case for {path, :unreadable} <- names, do: path do
      [] -> :ok
      paths -> {:error, "The text of #{Enum.join(paths, ", ")} is not known exactly"}
    end
  end

  # In the order of `@own_secrets`, and no other value of the chart, whatever the caller gives.
  defp own_secrets_args(nil), do: []

  defp own_secrets_args(own) when is_map(own) do
    Enum.flat_map(@own_secrets, &own_secret_args(&1, own[&1]))
  end

  defp own_secret_args(_path, nil), do: []

  defp own_secret_args(path, name) when is_binary(name),
    do: ["--set-json", "#{path}=#{Jason.encode!(name)}"]

  # A server reached with a user gets the Secret its password is in.
  defp smtp_with_secret(smtp) do
    if smtp["username"] in [nil, ""],
      do: smtp,
      else: Map.put(smtp, "password", %{"secretName" => @smtp_secret, "secretKey" => "password"})
  end

  defp chart_values(
         target,
         repository,
         digest,
         ca_file,
         prefixes,
         pull?,
         {secret, {console, addresses}}
       ) do
    [
      "--set",
      "image.repository=#{repository}",
      "--set",
      "image.digest=#{digest}",
      "--set",
      "governance.host=#{target.host}",
      # D-45: cert-manager issues the console's certificate from the installation's CA. The
      # chart's defaults for the console's URL, https on 443, are what the ingress serves.
      "--set",
      "governance.ingress.tls.secretName=#{secret}",
      "--set",
      "governance.ingress.annotations.cert-manager\\.io/cluster-issuer=#{console}",
      # D-62: every application's address gets a certificate of its own from the same CA.
      "--set",
      "environments.ingress.annotations.cert-manager\\.io/cluster-issuer=#{addresses}",
      "--set",
      "environments.ingress.tls=true",
      # eh-os D-117: an environment's pods admit Traefik from the namespace it is installed in,
      # whatever the chart's default, so an older chart, installed by this installer, does too.
      "--set",
      "environments.ingressController.namespace=#{@ingress_namespace}",
      # D-55: where a pod in an environment may pull its image from.
      "--set",
      "environments.allowedImagePrefixes={#{Enum.join(prefixes, ",")}}",
      # D-59: the installation's CA certifies the console's host, so environments are given it.
      "--set-file",
      "environments.caCertificate=#{ca_file}"
    ] ++
      if(pull?, do: ["--set", "environments.imagePullSecret=#{@pull_credential}"], else: [])
  end

  defp ehos_chart(%Source{chart: {:oci, reference}}), do: Source.ehos_chart(reference)
  defp ehos_chart(%Source{chart: {:directory, _chart}}), do: :ok

  # A release's chart is pulled by its digest, which Helm checks, into the private directory, and
  # installed from there, refused before the pull unless it is EHOS's (`Source.ehos_chart/1`); a
  # checkout's is packaged first.
  defp chart_reference(
         %__MODULE__{source: %Source{chart: {:oci, reference}}} = target,
         dir,
         auth
       ) do
    with :ok <- Source.ehos_chart(reference), do: pull(target, reference, dir, auth)
  end

  defp chart_reference(%__MODULE__{source: %Source{chart: {:directory, chart}}} = target, dir, _),
    do: package(target.runner, chart, dir)

  # The chart is in GHCR (eh-os D-92). Helm is given the token the image is pulled with, when this
  # run has one, in a registry configuration in the Docker format, only
  # this user reads, for the pull alone: it is removed as soon as the chart is here, not kept for
  # the install's ten minutes. Without one, Helm uses its own login for GHCR, if it has one, and
  # else pulls anonymously.
  # sobelow_skip ["Traversal.FileModule"]
  defp pull(target, reference, dir, auth) do
    registry = Path.join(dir, "registry.json")
    charts = Path.join(dir, "chart")

    with :ok <- File.mkdir(charts) |> or_cannot_write(charts),
         {:ok, args} <- registry_config(registry, auth) do
      target.progress.({:step, "Pulling EHOS's chart by its digest"})
      pulled = helm_pull(target.runner, reference, ["--destination", charts | args])
      File.rm(registry)

      case {pulled, Path.wildcard(Path.join(charts, "*.tgz"))} do
        {{_output, 0}, [package]} -> {:ok, package}
        {{_output, 0}, _none} -> {:error, "`helm pull` saved no single chart in #{charts}"}
        {result, _} -> refused(pull_failure(reference, result), auth, target.local?)
      end
    end
  end

  defp or_cannot_write(:ok, _path), do: :ok

  defp or_cannot_write({:error, reason}, path),
    do: {:error, "#{path} cannot be made: #{:file.format_error(reason)}"}

  defp registry_config(_path, nil), do: {:ok, []}

  defp registry_config(path, {username, token}) do
    auth = Base.encode64("#{username}:#{token}")
    config = Jason.encode!(%{"auths" => %{@registry => %{"auth" => auth}}})

    case File.open(path, [:write, :exclusive, :binary]) do
      {:ok, device} ->
        written =
          try do
            with :ok <- File.chmod(path, 0o600), do: IO.binwrite(device, config)
          after
            File.close(device)
          end

        if written == :ok,
          do: {:ok, ["--registry-config", path]},
          else: cannot_write_registry(written)

      error ->
        cannot_write_registry(error)
    end
  end

  defp cannot_write_registry({:error, reason}),
    do: {:error, "The registry configuration cannot be written: #{:file.format_error(reason)}"}

  # A chart GHCR would not give says how to give it the credential, rather than Helm's 403 alone.
  defp refused({:error, message} = error, auth, local?) do
    cond do
      not (to_string(message) =~ ~r/response status code 40[13]|: (unauthorized|denied):/i) ->
        error

      auth ->
        {:error,
         Failure.added(
           message,
           "\nGHCR refused EHOS's chart to GHCR_TOKEN: it needs read:packages, and must not " <>
             "have expired"
         )}

      # eh-os D-268: `local` pulls without a token, so only an old login can be in the way.
      local? ->
        {:error,
         Failure.added(
           message,
           "\nGHCR refused EHOS's chart without a token: the package is private, or does not " <>
             "exist, or Helm used an old login for ghcr.io. If the package is public, remove " <>
             "the old login with `helm registry logout ghcr.io` and `docker logout ghcr.io`"
         )}

      true ->
        {:error,
         Failure.added(
           message,
           "\nGHCR refused EHOS's chart without GHCR_TOKEN: the package is private, or does not " <>
             "exist, or Helm used an old login for ghcr.io. Set GHCR_TOKEN to a classic GitHub " <>
             "token with read:packages alone. If the package is public, remove the old login " <>
             "with `helm registry logout ghcr.io` and `docker logout ghcr.io`"
         )}
    end
  end

  defp package(runner, chart, dir) do
    case runner.run("helm", ["package", chart, "--destination", dir]) do
      {output, 0} ->
        case Regex.run(~r/saved it to: (\S+\.tgz)/, output, capture: :all_but_first) do
          [path] -> {:ok, path}
          nil -> {:error, "`helm package` did not say where it saved the chart:\n" <> output}
        end

      result ->
        failure("helm", result)
    end
  end

  @doc "Runs `kubectl` with `args` against the target. `:ok`, or the error with its output."
  @spec kubectl(t(), [String.t()]) :: :ok | {:error, Failure.message()}
  def kubectl(%__MODULE__{} = target, args),
    do: run(target.runner, "kubectl", kubectl_args(target, args))

  @doc "The arguments that point `kubectl` at the target, before `args`."
  @spec kubectl_args(t(), [String.t()]) :: [String.t()]
  def kubectl_args(%__MODULE__{kubeconfig: nil, context: context}, args),
    do: ["--context", context | args]

  def kubectl_args(%__MODULE__{kubeconfig: kubeconfig, context: context}, args),
    do: ["--kubeconfig", kubeconfig, "--context", context | args]

  # A read of the cluster, stopped at its limit, or at `opts[:deadline]` when that is first.
  defp helm_read(runner, args, opts \\ []),
    do: CommandRunner.run_until(runner, "helm", args, [{:at_most, @helm_read_timeout} | opts])

  defp helm_pull(runner, reference, args),
    do: runner.run_bounded("helm", ["pull", reference | args], @helm_pull_timeout)

  defp pull_failure(reference, {:error, :timeout}) do
    registry = URI.parse(reference).host

    {:error,
     "#{registry} did not send the chart #{reference} within " <>
       "#{div(@helm_pull_timeout, 60_000)} minutes, so this command stopped `helm pull`. The " <>
       "network can be slow, or #{registry} can have a problem. Make sure that this computer " <>
       "can connect to #{registry}. Then run the command again"}
  end

  defp pull_failure(_reference, result), do: failure("helm", result)

  # A change to the cluster. It has no limit here: Helm, killed in the middle of a revision, leaves
  # it pending. Helm's own `--timeout` limits its wait for the cluster, not its download of a chart.
  defp helm(target, args) do
    kubeconfig = if target.kubeconfig, do: ["--kubeconfig", target.kubeconfig], else: []
    run(target.runner, "helm", args ++ ["--kube-context", target.context | kubeconfig])
  end

  defp run(runner, program, args) do
    case runner.run(program, args) do
      {_output, 0} -> :ok
      result -> failure(program, result)
    end
  end

  defp failure(program, {:error, :not_found}),
    do:
      {:error,
       "`#{program}` is not installed, or not at the version EHOS pins: `ehosctl doctor` says what is missing (`mix ehos.doctor` in eh-os)"}

  defp failure(program, {:error, :timeout}),
    do:
      {:error,
       "`#{program}` did not get an answer from the cluster in the time that it has. The server " <>
         "can have too much load, or the connection to it can be slow or broken."}

  defp failure(program, {output, status}),
    do: {:error, Failure.exited(program, status, output)}

  @doc "The path of one of the manifests the installer applies, in this package's `priv/`."
  @spec manifest(String.t()) :: Path.t()
  def manifest(file),
    do: Path.join([Application.app_dir(:ehos_platform), "priv", "manifests", file])
end
