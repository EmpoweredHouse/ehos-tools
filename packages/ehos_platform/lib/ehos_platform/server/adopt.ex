defmodule EhosPlatform.Server.Adopt do
  @moduledoc """
  Finds the resources of an installation's server in its cloud account, for
  `EhosPlatform.Server.adopt/1` (ehos-tools T-39, T-42): each resource that the provider's module makes,
  with the id that `tofu import` takes, and the module's variables as the resources hold them.

  It lists the resources with the provider's own CLI, read-only, as the person signed in to it:
  `gcloud` on GCP and `oci` on Oracle Cloud. It refuses unless it finds exactly one resource for
  each address of the module, and none of the other resources it lists on the module's network: on
  GCP the firewalls, subnets and instances there, a network interface of the server on another
  network, and each firewall policy in effect on the network but a system or hierarchical one; on
  Oracle Cloud the gateways, route tables, security lists, network security groups, subnets and
  attached instances of the VCN, in the tenancy's root compartment and each compartment under it
  that is not deleted. There it reads the reserved public IPs too, for the server's own, and
  refuses no other. Each rule of a hierarchical firewall policy, which a folder or the
  organisation of a GCP project sets, that lets traffic in or mirrors it is said in a warning. It
  does not list every kind of resource a network can hold. Each program runs through
  `EhosPlatform.CommandRunner` (T-20).
  """

  alias EhosPlatform.Failure
  alias EhosPlatform.Server.Provider

  @typedoc """
  What was found: the module's variables that the resources give, each address of the module with
  the id `tofu import` takes, in the order they are imported, and the warnings of what `adopt`
  found and did not refuse, each a title and its detail.
  """
  @type found :: %{
          vars: %{String.t() => term()},
          imports: [{String.t(), String.t()}],
          warnings: [{String.t(), String.t()}]
        }

  # The resources of each provider's module that adopt can find, by address. A module with any
  # other is refused before the account is read (T-39).
  @addresses %{
    gcp: [
      "google_compute_network.this",
      "google_compute_subnetwork.this",
      "google_compute_firewall.ssh",
      "google_compute_firewall.web",
      "google_compute_firewall.dns",
      "google_compute_address.server",
      "google_compute_instance.server"
    ],
    oci: [
      "oci_core_vcn.this",
      "oci_core_internet_gateway.this",
      "oci_core_route_table.this",
      "oci_core_security_list.this",
      "oci_core_subnet.this",
      "oci_core_instance.server",
      "oci_core_public_ip.server"
    ]
  }

  # gcloud asks nothing, since nobody would answer, checks for no update of its own, and gives up
  # on each request that Google does not answer in 20 seconds, as `ehosctl doctor` runs it.
  @gcloud_env [
    {"CLOUDSDK_CORE_DISABLE_PROMPTS", "1"},
    {"CLOUDSDK_COMPONENT_MANAGER_DISABLE_UPDATE_CHECK", "1"},
    {"CLOUDSDK_CORE_HTTP_TIMEOUT", "20"}
  ]

  # States in which Oracle still lists a resource, or an attachment, that is gone or going: a
  # detached attachment of an instance made again stays listed for a time.
  @gone ["TERMINATED", "TERMINATING", "DETACHED", "DETACHING"]

  @doc """
  The providers whose servers adopt can find: those on which eh-os D-208's way in keeps the disk.

      iex> EhosPlatform.Server.Adopt.providers()
      [:gcp, :oci]
  """
  @spec providers() :: [Provider.t()]
  def providers, do: @addresses |> Map.keys() |> Enum.sort()

  @doc """
  `:ok` on a provider whose server adopt can find (`providers/0`), else the refusal.

      iex> EhosPlatform.Server.Adopt.supported(:gcp)
      :ok

      iex> {:error, message} = EhosPlatform.Server.Adopt.supported(:aws)
      iex> message =~ "not on AWS"
      true
  """
  @spec supported(Provider.t()) :: :ok | {:error, String.t()}
  def supported(provider) do
    if provider in providers(),
      do: :ok,
      else:
        {:error,
         "`adopt` finds a server on #{Enum.map_join(providers(), " and ", &Provider.title/1)} " <>
           "only, not on #{Provider.title(provider)}: there a new SSH key makes the server " <>
           "again, without its disk. Follow \"Get in when no installation administrator is " <>
           "left\" in the installation guide of EHOS"}
  end

  @doc """
  The addresses of the provider's module that adopt finds a resource for.

      iex> EhosPlatform.Server.Adopt.addresses(:oci) |> length()
      7
  """
  @spec addresses(Provider.t()) :: [String.t()]
  def addresses(provider), do: Map.fetch!(@addresses, provider)

  @doc """
  The statements of a policy of the tenancy's root compartment that let `group` do what adopt
  does on Oracle Cloud: list the compartments, and read the network and compute resources in each.
  None of them gives a right to change a resource. The reference page of `ehosctl server adopt`
  gives the same statements, and a test of `ehosctl` holds it to them.

      iex> EhosPlatform.Server.Adopt.oci_policy("<group>")
      ["Allow group <group> to inspect compartments in tenancy",
       "Allow group <group> to read virtual-network-family in tenancy",
       "Allow group <group> to read instance-family in tenancy",
       "Allow group <group> to inspect volume-family in tenancy"]
  """
  @spec oci_policy(String.t()) :: [String.t()]
  def oci_policy(group),
    do:
      for(
        right <- [
          "inspect compartments",
          "read virtual-network-family",
          "read instance-family",
          "inspect volume-family"
        ],
        do: "Allow group #{group} to #{right} in tenancy"
      )

  @doc """
  `:ok` when the module's resources, `module_addresses`, are those adopt can find on `provider`,
  else a refusal that names each one it does not know and each one it misses.

      iex> EhosPlatform.Server.Adopt.known(:gcp, ["google_compute_network.this", "google_dns_zone.this"])
      {:error,
       "The OpenTofu module of this release does not match what `adopt` finds. It makes google_dns_zone.this, which `adopt` cannot find. It does not make google_compute_subnetwork.this, google_compute_firewall.ssh, google_compute_firewall.web, google_compute_firewall.dns, google_compute_address.server, google_compute_instance.server. Give another release with --version, or a version of ehosctl that knows this module"}
  """
  @spec known(Provider.t(), [String.t()]) :: :ok | {:error, String.t()}
  def known(provider, module_addresses) do
    known = addresses(provider)
    unknown = Enum.reject(module_addresses, &(&1 in known))
    missed = Enum.reject(known, &(&1 in module_addresses))

    if unknown == [] and missed == [],
      do: :ok,
      else:
        {:error,
         "The OpenTofu module of this release does not match what `adopt` finds." <>
           said_list(" It makes ", unknown, ", which `adopt` cannot find.") <>
           said_list(" It does not make ", missed, ".") <>
           " Give another release with --version, or a version of ehosctl that knows this module"}
  end

  defp said_list(_head, [], _tail), do: ""
  defp said_list(head, items, tail), do: head <> Enum.join(items, ", ") <> tail

  @doc """
  An imported Oracle Cloud state, as `tofu state pull` prints it, with the instance's VNIC
  recorded as the module makes it: without a public IP of its own. `{:ok, state}` is the
  corrected state, its serial one higher, for `tofu state push`; `:unchanged` says that the state
  needs no correction.

  The provider imports `create_vnic_details.0.assign_public_ip` as `"true"` whenever the VNIC
  has a public IP, the reserved one included, and the module says `false` (eh-os D-124). The next
  apply would then delete the VNIC's public IP, which is the reserved address that the domain of
  the installation points to. The state is corrected only when that public IP is the reserved
  one: an ephemeral one is still removed by the next `up`, as D-124 does for an older server.
  """
  @spec kept_address(map()) :: {:ok, map()} | :unchanged
  def kept_address(%{"resources" => resources, "serial" => serial} = state)
      when is_list(resources) and is_integer(serial) do
    reserved = attributes(resources, "oci_core_public_ip")
    instance = attributes(resources, "oci_core_instance")

    if own_ip_reserved?(reserved, instance),
      do:
        {:ok,
         %{state | "resources" => Enum.map(resources, &without_own_ip/1), "serial" => serial + 1}},
      else: :unchanged
  end

  def kept_address(_state), do: :unchanged

  # The attributes of the module's one resource of `type`, named `server`, or nil.
  defp attributes(resources, type) do
    Enum.find_value(resources, fn
      %{"mode" => "managed", "type" => ^type, "name" => "server", "instances" => [instance]} ->
        instance["attributes"]

      _other ->
        nil
    end)
  end

  defp own_ip_reserved?(
         %{"lifetime" => "RESERVED", "ip_address" => address},
         %{"public_ip" => address, "create_vnic_details" => [%{"assign_public_ip" => "true"} | _]}
       )
       when is_binary(address),
       do: true

  defp own_ip_reserved?(_reserved, _instance), do: false

  defp without_own_ip(
         %{"mode" => "managed", "type" => "oci_core_instance", "name" => "server"} = resource
       ) do
    update_in(
      resource,
      ["instances", Access.at(0), "attributes", "create_vnic_details", Access.at(0)],
      &Map.put(&1, "assign_public_ip", "false")
    )
  end

  defp without_own_ip(resource), do: resource

  @doc """
  Finds the server `ehos-<name>` on `provider`, one of `providers/0`, in the place that
  `provider_vars` names, as `EhosPlatform.Server.Provider.variables/3` gives them.

  ## Options

    * `:runner` — the `EhosPlatform.CommandRunner` that runs `gcloud` or `oci` (required).
    * `:region` — on GCP, the region the person gave, if any. The resources' own region is used
      otherwise, and one that differs from the given region is refused.
    * `:oci_config` — on Oracle Cloud, the path of the configuration file of the profile.
  """
  @spec find(:gcp | :oci, String.t(), map(), keyword()) ::
          {:ok, found()} | {:error, Failure.message()}
  def find(:gcp, name, provider_vars, opts) do
    project = provider_vars[:project]
    list = &gcloud(opts[:runner], project, &1)

    with {:ok, networks} <- list.(["compute", "networks", "list"]),
         {:ok, subnets} <- list.(["compute", "networks", "subnets", "list"]),
         {:ok, firewalls} <- list.(["compute", "firewall-rules", "list"]),
         {:ok, addresses} <- list.(["compute", "addresses", "list"]),
         {:ok, instances} <- list.(["compute", "instances", "list"]),
         {:ok, zones} <- list.(["compute", "zones", "list"]),
         {:ok, matched} <-
           gcp_matched(name, project, %{
             networks: networks,
             subnets: subnets,
             firewalls: firewalls,
             addresses: addresses,
             instances: instances
           }),
         {:ok, region} <- gcp_region(matched, zones, opts[:region]),
         {:ok, effective} <-
           gcloud(
             opts[:runner],
             project,
             [
               "compute",
               "network-firewall-policies",
               "get-effective-firewalls",
               "--network",
               "ehos-#{name}",
               "--region",
               region
             ],
             &as_object/1
           ),
         {:ok, hierarchical} <- gcp_policies(effective),
         {:ok, key} <- gcp_key(matched["google_compute_instance.server"]) do
      {:ok,
       name
       |> gcp_found(project, region, zones, matched, key)
       |> Map.put(:warnings, hierarchical_said(hierarchical))}
    end
  end

  def find(:oci, name, provider_vars, opts) do
    profile = {opts[:oci_config], provider_vars[:oci_profile], provider_vars[:region]}
    list = &oci(opts[:runner], profile, &1)
    tenancy = provider_vars[:tenancy_ocid]

    with {:ok, children} <-
           [
             "iam",
             "compartment",
             "list",
             "--compartment-id",
             tenancy,
             "--compartment-id-in-subtree",
             "true",
             "--all"
           ]
           |> list.()
           |> compartments_listed(),
         each = &in_each(list, [tenancy | active(children)], &1),
         {:ok, vcns} <- each.(["network", "vcn", "list"]),
         {:ok, vcn} <- one_vcn(name, vcns),
         in_vcn = ["--vcn-id", vcn["id"]],
         {:ok, gateways} <- each.(["network", "internet-gateway", "list" | in_vcn]),
         {:ok, tables} <- each.(["network", "route-table", "list" | in_vcn]),
         {:ok, lists} <- each.(["network", "security-list", "list" | in_vcn]),
         {:ok, subnets} <- each.(["network", "subnet", "list" | in_vcn]),
         {:ok, others} <- oci_others(each, in_vcn),
         {:ok, instances} <- each.(["compute", "instance", "list"]),
         {:ok, attachments} <- each.(["compute", "vnic-attachment", "list"]),
         {:ok, public_ips} <-
           each.([
             "network",
             "public-ip",
             "list",
             "--scope",
             "REGION",
             "--lifetime",
             "RESERVED"
           ]),
         {:ok, domains} <-
           list.(["iam", "availability-domain", "list", "--compartment-id", tenancy]),
         {:ok, matched} <-
           oci_matched(name, vcn, %{
             gateways: gateways,
             tables: tables,
             lists: lists,
             subnets: subnets,
             others: others,
             instances: instances,
             attachments: attachments,
             public_ips: public_ips
           }),
         {:ok, key} <- oci_key(matched["oci_core_instance.server"]),
         {:ok, domain} <- oci_domain(matched["oci_core_instance.server"], domains) do
      {:ok, Map.put(oci_found(matched, key, domain), :warnings, [])}
    end
  end

  # What the module never makes in its VCN, and a person could add to reach the server: a network
  # security group on its VNIC, another way in or out.
  @oci_others [
    ["network", "nsg", "list"],
    ["network", "nat-gateway", "list"],
    ["network", "service-gateway", "list"],
    ["network", "local-peering-gateway", "list"],
    ["network", "drg-attachment", "list"]
  ]

  defp oci_others(each, in_vcn) do
    Enum.reduce_while(@oci_others, {:ok, []}, fn command, {:ok, found} ->
      case each.(command ++ in_vcn) do
        {:ok, items} -> {:cont, {:ok, found ++ items}}
        refused -> {:halt, refused}
      end
    end)
  end

  # The compartments under the tenancy's root that hold resources: a person who left, with rights
  # in the tenancy, can put a resource in one, on the module's VCN.
  # A compartment being made or deleted can hold resources still: only a deleted one is left out,
  # and one whose list fails refuses the run.
  defp active(compartments),
    do: for(%{"id" => id} = compartment <- compartments, not deleted?(compartment), do: id)

  defp deleted?(compartment), do: compartment["lifecycle-state"] == "DELETED"

  # A list of Oracle's CLI in each compartment, 8 at a time: each run of the CLI takes a second or
  # more, and a tenancy can hold many compartments.
  defp in_each(list, compartments, command) do
    listed =
      compartments
      |> Task.async_stream(
        fn compartment ->
          {compartment, list.(command ++ ["--compartment-id", compartment, "--all"])}
        end,
        max_concurrency: 8,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, listed} -> listed end)

    case Enum.find(listed, &match?({_compartment, {:error, _message}}, &1)) do
      nil -> {:ok, Enum.flat_map(listed, fn {_compartment, {:ok, items}} -> items end)}
      {compartment, {:error, message}} -> {:error, in_compartment(compartment, message)}
    end
  end

  # The person may lack the right to list the compartments, or to read one. Only a failure with
  # oci's output can say so: `oci` not installed, a list it did not print, and an exit with nothing
  # printed get no policy.
  defp compartments_listed({:error, %Failure{} = failure}),
    do:
      {:error,
       Failure.added(
         failure,
         " `adopt` could not list the compartments of the tenancy." <> oci_rights()
       )}

  defp compartments_listed(listed), do: listed

  # `adopt` reads every compartment of the tenancy, so the person may lack the rights for one.
  defp in_compartment(compartment, %Failure{} = failure),
    do:
      Failure.added(
        failure,
        " It failed in the compartment #{compartment}. `adopt` reads the network and compute " <>
          "resources of every compartment of the tenancy." <> oci_rights()
      )

  defp in_compartment(compartment, message),
    do: Failure.added(message, " It failed in the compartment #{compartment}.")

  # oci says NotAuthorizedOrNotFound for a missing right and for a resource that is not there:
  # the policy is named as a condition, beside oci's own output (ehos-tools#1353).
  defp oci_rights,
    do:
      " If `oci` says that the user is not authorized, add these statements to a policy of the " <>
        "root compartment. `<group>` is a group that the user of the profile is a member of. If " <>
        "the group is in an identity domain other than `Default`, write " <>
        "`'<domain>'/'<group>'` in its place:\n" <>
        Enum.map_join(oci_policy("<group>"), "", &"  #{&1}\n") <> "Then run `adopt` again"

  defp gcp_matched(name, project, found) do
    server = "ehos-#{name}"

    # The project's own network: a shared VPC of another project can have the same name.
    on_network? = fn url ->
      is_binary(url) and String.ends_with?(url, "projects/#{project}/global/networks/#{server}")
    end

    firewall_names = Enum.map(["ssh", "web", "dns"], &"#{server}-#{&1}")

    wanted = [
      {"google_compute_network.this", server,
       Enum.filter(found.networks, &(&1["name"] == server)), :required},
      {"google_compute_subnetwork.this", server,
       Enum.filter(found.subnets, &(&1["name"] == server or on_network?.(&1["network"]))),
       :required},
      {"google_compute_firewall.ssh", "#{server}-ssh", named(found.firewalls, "#{server}-ssh"),
       :required},
      {"google_compute_firewall.web", "#{server}-web", named(found.firewalls, "#{server}-web"),
       :required},
      {"google_compute_firewall.dns", "#{server}-dns", named(found.firewalls, "#{server}-dns"),
       :optional},
      {"google_compute_address.server", server, named(found.addresses, server), :required},
      {"google_compute_instance.server", server,
       Enum.filter(
         found.instances,
         &(&1["name"] == server or
             Enum.any?(&1["networkInterfaces"] || [], fn nic -> on_network?.(nic["network"]) end))
       ), :required}
    ]

    # A firewall on the module's network that the module does not make: it admits what nobody
    # planned, and stays when `down` removes the network.
    others =
      for firewall <- found.firewalls,
          on_network?.(firewall["network"]),
          firewall["name"] not in firewall_names,
          do: gcp_said(firewall)

    # A network interface of the server on another network, a way in that the module does not make.
    interfaces =
      for instance <- named(found.instances, server),
          interface <- instance["networkInterfaces"] || [],
          not on_network?.(interface["network"]),
          do: "a network interface of #{gcp_said(instance)} on #{link_said(interface["network"])}"

    matched(wanted, others ++ interfaces, &gcp_said/1)
  end

  # It runs once the resources match, since it needs their region: a refusal before it does not
  # name a policy yet. A system policy is Google's. A hierarchical one, which a folder or the
  # organisation sets and not the project, is said with each rule that lets traffic in or mirrors
  # it. Any other policy
  # that applies to the network is refused, a type Google adds later among them: the module makes
  # none.
  @passing ["SYSTEM_GLOBAL", "SYSTEM_REGIONAL", "HIERARCHY"]

  defp gcp_policies(effective) do
    policies = effective["firewallPolicys"] || []

    case Enum.reject(policies, &(&1["type"] in @passing)) do
      [] ->
        {:ok,
         for(%{"type" => "HIERARCHY"} = policy <- policies, said <- let_in(policy), do: said)}

      refused ->
        {:error,
         Enum.join(
           [
             "ehosctl wrote nothing. These firewall policies apply to the network of the server, " <>
               "and the module makes none:"
             | Enum.map(refused, &"  - #{policy_said(&1)}")
           ],
           "\n"
         ) <>
           "\nCompare them with the audit log of the account. Remove the association of each one " <>
           "with the network, then run `adopt` again"}
    end
  end

  defp policy_said(%{"type" => "NETWORK"} = policy),
    do: "the network firewall policy #{policy_name(policy)}"

  defp policy_said(%{"type" => "NETWORK_REGIONAL"} = policy),
    do: "the regional network firewall policy #{policy_name(policy)}"

  defp policy_said(policy),
    do: "the firewall policy #{policy_name(policy)} of type #{policy["type"] || "none"}"

  defp policy_name(policy), do: to_string(policy["name"] || "without a name")

  defp let_in(policy) do
    name = policy_name(policy)

    # `allow`, and `apply_security_profile_group`, which lets traffic in once it is inspected.
    allows =
      for %{"direction" => "INGRESS", "action" => action} = rule <- policy["rules"] || [],
          action not in ["deny", "goto_next"],
          rule["disabled"] != true,
          do:
            "the policy with the id #{name}, rule #{rule["priority"]}, lets #{ports(rule)} in " <>
              "from #{sources(rule)}"

    mirrors =
      for %{"action" => "mirror"} = rule <- policy["packetMirroringRules"] || [],
          rule["disabled"] != true,
          do: "the policy with the id #{name}, rule #{rule["priority"]}, mirrors traffic"

    allows ++ mirrors
  end

  defp ports(rule) do
    case get_in(rule, ["match", "layer4Configs"]) || [] do
      [] ->
        "all traffic"

      configs ->
        Enum.map_join(configs, " and ", fn
          %{"ipProtocol" => protocol, "ports" => [_ | _] = ports} ->
            "#{protocol}:#{Enum.join(ports, ",")}"

          config ->
            to_string(config["ipProtocol"])
        end)
    end
  end

  # The address ranges, and the kind of each other source the rule names.
  @sources [
    {"srcAddressGroups", "address groups"},
    {"srcFqdns", "domain names"},
    {"srcRegionCodes", "regions"},
    {"srcThreatIntelligences", "threat lists"},
    {"srcSecureTags", "secure tags"},
    {"srcNetworks", "networks"}
  ]

  defp sources(rule) do
    match = rule["match"] || %{}

    kinds =
      for {field, kind} <- @sources, match[field] not in [nil, []], do: "the #{kind} it names"

    case Enum.join(match["srcIpRanges"] || [], ", ") do
      "" when kinds == [] -> "the sources it names"
      "" -> Enum.join(kinds, " and ")
      ranges -> Enum.join([ranges | kinds], " and ")
    end
  end

  defp hierarchical_said([]), do: []

  defp hierarchical_said(rules),
    do: [
      {"Check the rules of the hierarchical firewall policies that let traffic in to the server: " <>
         "#{Enum.join(rules, "; ")}.",
       "The folder or the organisation of the project sets these policies, not the project, so " <>
         "`adopt` does not refuse them. Their rules apply before the firewalls of the server, " <>
         "and a person who left can have added one."}
    ]

  defp named(items, name), do: Enum.filter(items, &(&1["name"] == name))

  defp gcp_said(%{"selfLink" => link}) when is_binary(link), do: link_said(link)

  defp gcp_said(%{"name" => name}), do: name

  defp link_said(link) when is_binary(link),
    do: String.replace(link, ~r{\Ahttps://[^/]+/compute/v1/}, "")

  defp link_said(_none), do: "no network"

  # Each address with the one resource found for it, or a refusal that names each address with
  # none, each one with more than one, and each resource on the network that no address takes.
  defp matched(wanted, others, said) do
    {matched, missing, more} =
      Enum.reduce(wanted, {%{}, [], others}, fn
        {address, name, [%{} = one], _need}, {matched, missing, more} ->
          if resource_name(one) == name,
            do: {Map.put(matched, address, one), missing, more},
            else: {matched, missing, more ++ [said.(one)]}

        {_address, _name, [], :optional}, acc ->
          acc

        {address, name, [], :required}, {matched, missing, more} ->
          {matched, missing ++ ["#{address} (#{name})"], more}

        {_address, _name, many, _need}, {matched, missing, more} ->
          {matched, missing, more ++ Enum.map(many, said)}
      end)

    if missing == [] and more == [],
      do: {:ok, matched},
      else: {:error, not_as_made(missing, more)}
  end

  defp resource_name(resource), do: resource["name"] || resource["display-name"]

  defp not_as_made(missing, more) do
    Enum.join(
      [
        "ehosctl wrote nothing. The cloud account does not hold the server as its module makes it."
        | said_items("The module makes these, and the account does not have them:", missing) ++
            said_items("The account has these too, and the module does not make them:", more)
      ],
      "\n"
    ) <>
      "\nCompare them with the audit log of the account. Remove or rename what nobody made " <>
      "for the installation, then run `adopt` again"
  end

  defp said_items(_head, []), do: []
  defp said_items(head, items), do: [head | Enum.map(items, &"  - #{&1}")]

  # The region of the subnet, which the address and the instance's zone must share, and which the
  # person may have given.
  defp gcp_region(matched, zones, given) do
    region = last(matched["google_compute_subnetwork.this"]["region"])
    address_region = last(matched["google_compute_address.server"]["region"])
    zone = last(matched["google_compute_instance.server"]["zone"])
    zone_region = zones |> Enum.find(%{}, &(&1["name"] == zone)) |> Map.get("region") |> last()

    cond do
      Enum.uniq([region, address_region, zone_region]) != [region] ->
        {:error,
         "ehosctl wrote nothing. The subnet, the address and the instance of the server are in " <>
           "different regions (#{region}, #{address_region || "global"}, " <>
           "#{zone_region || "zone #{zone}"}), and the module keeps them in one"}

      given not in [nil, region] ->
        {:error,
         "ehosctl wrote nothing. The server is in #{region}, not in #{given}: give " <>
           "--region #{region}, or leave it out"}

      true ->
        {:ok, region}
    end
  end

  # The key of the user `ubuntu` in the instance's metadata, as the module writes it.
  defp gcp_key(instance) do
    keys =
      for %{"key" => "ssh-keys", "value" => value} <-
            get_in(instance, ["metadata", "items"]) || [],
          "ubuntu:" <> key <- String.split(value, "\n"),
          do: String.trim(key)

    case keys do
      [key] -> {:ok, key}
      _none_or_many -> {:error, no_key("ssh-keys")}
    end
  end

  defp no_key(place),
    do:
      "ehosctl wrote nothing. The instance has no one key of the user ubuntu in its metadata " <>
        "(#{place}), where the module puts the provisioning key. Put one key there with the " <>
        "console of the provider, then run `adopt` again"

  defp gcp_found(name, project, region, zones, matched, key) do
    instance = matched["google_compute_instance.server"]
    zone = last(instance["zone"])

    zone_names =
      zones
      |> Enum.filter(&(last(&1["region"]) == region))
      |> Enum.map(& &1["name"])
      |> Enum.sort()

    server = "ehos-#{name}"
    global = "projects/#{project}/global"
    regional = "projects/#{project}/regions/#{region}"

    imports =
      [
        {"google_compute_network.this", "#{global}/networks/#{server}"},
        {"google_compute_subnetwork.this", "#{regional}/subnetworks/#{server}"},
        {"google_compute_firewall.ssh", "#{global}/firewalls/#{server}-ssh"},
        {"google_compute_firewall.web", "#{global}/firewalls/#{server}-web"},
        {"google_compute_firewall.dns[0]", "#{global}/firewalls/#{server}-dns"},
        {"google_compute_address.server", "#{regional}/addresses/#{server}"},
        {"google_compute_instance.server",
         "projects/#{project}/zones/#{zone}/instances/#{server}"}
      ]
      |> Enum.filter(fn {address, _id} ->
        Map.has_key?(matched, String.replace_suffix(address, "[0]", ""))
      end)

    %{
      vars:
        %{
          "region" => region,
          "availability_domain" => Enum.find_index(zone_names, &(&1 == zone)),
          "machine_type" => last(instance["machineType"]),
          "ssh_public_key" => key,
          "ssh_from" => matched["google_compute_firewall.ssh"]["sourceRanges"] || []
        }
        |> public_certificates(Map.has_key?(matched, "google_compute_firewall.dns")),
      imports: imports
    }
  end

  # Given only when true, as `up` gives it, so a module from before the variable is not given one
  # it does not declare.
  defp public_certificates(vars, true), do: Map.put(vars, "public_certificates", true)
  defp public_certificates(vars, false), do: vars

  defp last(url) when is_binary(url), do: url |> String.split("/") |> List.last()
  defp last(_none), do: nil

  defp one_vcn(name, vcns) do
    case Enum.filter(live(vcns), &(&1["display-name"] == "ehos-#{name}")) do
      [vcn] ->
        {:ok, vcn}

      [] ->
        {:error, not_as_made(["oci_core_vcn.this (ehos-#{name}), and everything in it"], [])}

      many ->
        {:error, not_as_made([], Enum.map(many, &oci_said/1))}
    end
  end

  defp live(items), do: Enum.reject(items, &(&1["lifecycle-state"] in @gone))

  defp oci_said(resource), do: "#{resource["display-name"]} (#{resource["id"]})"

  defp oci_matched(name, vcn, found) do
    server = "ehos-#{name}"
    # The route table and the security list that Oracle makes with each VCN: the module does not
    # manage them (T-39).
    defaults = [vcn["default-route-table-id"], vcn["default-security-list-id"]]
    in_vcn = fn items -> items |> live() |> Enum.reject(&(&1["id"] in defaults)) end
    subnet_ids = found.subnets |> live() |> Enum.map(& &1["id"])
    named = displayed(found.instances, server) |> Enum.map(& &1["id"])

    # An instance attached to the module's subnet under another name, and the server attached to
    # another subnet, a way in that the module does not make.
    attached =
      for attachment <- live(found.attachments),
          attachment["subnet-id"] in subnet_ids != attachment["instance-id"] in named,
          do: attached_said(attachment, subnet_ids)

    # The server has one VNIC on the subnet, as the module makes it.
    server_vnics =
      for attachment <- live(found.attachments),
          attachment["subnet-id"] in subnet_ids and attachment["instance-id"] in named,
          do: "a VNIC of the server on the subnet (#{attachment["id"]})"

    attached = if length(server_vnics) > 1, do: attached ++ server_vnics, else: attached

    matched(
      [
        {"oci_core_internet_gateway.this", server, in_vcn.(found.gateways), :required},
        {"oci_core_route_table.this", server, in_vcn.(found.tables), :required},
        {"oci_core_security_list.this", server, in_vcn.(found.lists), :required},
        {"oci_core_subnet.this", server, in_vcn.(found.subnets), :required},
        {"oci_core_instance.server", server, displayed(found.instances, server), :required},
        {"oci_core_public_ip.server", server, displayed(found.public_ips, server), :required}
      ],
      Enum.map(live(found.others), &oci_said/1) ++ attached,
      &oci_said/1
    )
    |> with_vcn(vcn)
  end

  defp attached_said(attachment, subnet_ids) do
    if attachment["subnet-id"] in subnet_ids,
      do: "an instance on the subnet (#{attachment["instance-id"]})",
      else: "a VNIC of the server on another subnet (#{attachment["subnet-id"]})"
  end

  defp with_vcn({:ok, matched}, vcn), do: {:ok, Map.put(matched, "oci_core_vcn.this", vcn)}
  defp with_vcn(refused, _vcn), do: refused

  defp displayed(items, name), do: items |> live() |> Enum.filter(&(&1["display-name"] == name))

  # The key in the extended metadata, which a server made with EHOS 0.34.0 or later reads (eh-os
  # D-208), else the one Oracle set when it made the instance.
  defp oci_key(instance) do
    key =
      get_in(instance, ["extended-metadata", "ehos-provisioning-key"]) ||
        get_in(instance, ["metadata", "ssh_authorized_keys"])

    case key |> to_string() |> String.split("\n", trim: true) |> Enum.map(&String.trim/1) do
      [one] when one != "" -> {:ok, one}
      _none_or_many -> {:error, no_key("ssh_authorized_keys")}
    end
  end

  # The module reads the availability domain by its index in Oracle's list.
  defp oci_domain(instance, domains) do
    case Enum.find_index(domains, &(&1["name"] == instance["availability-domain"])) do
      nil ->
        {:error,
         "ehosctl wrote nothing. The instance is in the availability domain " <>
           "#{instance["availability-domain"]}, which the tenancy does not list"}

      index ->
        {:ok, index}
    end
  end

  defp oci_found(matched, key, domain) do
    instance = matched["oci_core_instance.server"]
    rules = matched["oci_core_security_list.this"]["ingress-security-rules"] || []

    %{
      vars:
        %{
          "availability_domain" => domain,
          "ocpus" => whole(get_in(instance, ["shape-config", "ocpus"])),
          "memory_gbs" => whole(get_in(instance, ["shape-config", "memory-in-gbs"])),
          "ssh_public_key" => key,
          "ssh_from" => for(rule <- rules, admits_ssh?(rule), do: rule["source"]) |> Enum.uniq()
        }
        |> Map.reject(fn {_key, value} -> is_nil(value) end)
        |> public_certificates(Enum.any?(rules, &(port?(&1, "6", 53) or port?(&1, "17", 53)))),
      imports:
        for(
          address <- addresses(:oci),
          do: {address, matched[address]["id"]}
        )
    }
  end

  defp whole(value) when is_number(value) and trunc(value) == value, do: trunc(value)
  defp whole(_other), do: nil

  # Every rule that lets port 22 in: all protocols, or TCP with no port range or one that holds 22,
  # as a person who left could have added beside the module's own.
  defp admits_ssh?(%{"protocol" => "all"}), do: true

  defp admits_ssh?(%{"protocol" => "6"} = rule) do
    case get_in(rule, ["tcp-options", "destination-port-range"]) do
      %{"min" => min, "max" => max} -> min <= 22 and 22 <= max
      _any_port -> true
    end
  end

  defp admits_ssh?(_rule), do: false

  defp port?(rule, protocol, port) do
    options = if protocol == "6", do: "tcp-options", else: "udp-options"
    range = get_in(rule, [options, "destination-port-range"]) || %{}
    rule["protocol"] == protocol and range["min"] == port and range["max"] == port
  end

  defp gcloud(runner, project, args, as \\ &as_list/1) do
    args = args ++ ["--project", project, "--format", "json", "--quiet", "--verbosity", "error"]
    listed("gcloud", runner.run_env("gcloud", args, @gcloud_env), args, as)
  end

  # The region of the profile, as OpenTofu takes it, whatever OCI_CLI_REGION says.
  defp oci(runner, {config, profile, region}, args) do
    args =
      [
        "--config-file",
        config,
        "--profile",
        profile,
        "--region",
        region,
        "--output",
        "json" | args
      ]

    listed("oci", runner.run("oci", args), args, &as_list/1)
  end

  defp listed(program, {:error, :not_found}, _args, _as),
    do:
      {:error,
       "`#{program}` is not installed. `adopt` lists the resources of the server with it: " <>
         "install it, and sign in with it to the cloud account"}

  defp listed(program, {output, 0}, args, as) do
    case items(program, output, as) do
      {:ok, items} ->
        {:ok, items}

      # What it printed can hold the metadata of other instances of the project, startup scripts
      # among them: it is not repeated.
      :error ->
        {:error,
         "`#{program} #{Enum.join(Enum.take(args, 3), " ")}` did not print a list that " <>
           "`adopt` can read. Run it yourself to see why"}
    end
  end

  defp listed(program, {output, status}, _args, _as),
    do: {:error, Failure.exited(program, status, output)}

  # gcloud prints a JSON list, `[]` when it is empty, and Oracle's CLI an object whose `data` is the
  # list, or nothing when the list is empty. A warning on stderr can come before it, or alone: the
  # text from the first line that starts with `[` or `{` is the list; with none, the list is
  # Oracle's empty one, and gcloud printed no list. The whole text is decoded first; only a warning
  # after the list makes it look for the line that ends it.
  defp items(program, output, as) do
    lines =
      output
      |> String.split("\n")
      |> Enum.drop_while(&(not String.starts_with?(&1, ["[", "{"])))

    case {program, lines} do
      {"oci", []} -> {:ok, []}
      {_gcloud, []} -> :error
      {_program, lines} -> lines |> decoded() |> as.()
    end
  end

  defp decoded(lines) do
    case Jason.decode(Enum.join(lines, "\n")) do
      {:ok, value} -> {:ok, value}
      {:error, _error} -> up_to_the_end(lines)
    end
  end

  # The list ends at a line that is `]` or `}` alone, as gcloud and Oracle's CLI print it.
  defp up_to_the_end(lines) do
    ends = for {line, index} <- Enum.with_index(lines), line in ["]", "}"], do: index + 1

    Enum.find_value(ends, :error, fn count ->
      case Jason.decode(lines |> Enum.take(count) |> Enum.join("\n")) do
        {:ok, value} -> {:ok, value}
        {:error, _error} -> nil
      end
    end)
  end

  defp as_list({:ok, list}) when is_list(list), do: {:ok, list}
  defp as_list({:ok, %{"data" => list}}) when is_list(list), do: {:ok, list}
  defp as_list(_other), do: :error

  # What `get-effective-firewalls` prints: an object, not a list.
  defp as_object({:ok, %{} = object}), do: {:ok, object}
  defp as_object(_other), do: :error
end
