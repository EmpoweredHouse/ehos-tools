defmodule EhosPlatform.Server.SshRule do
  @moduledoc """
  Reads the plan of `EhosPlatform.Server.allow/1` and names what it would change besides the SSH
  rule, which `allow` then refuses (ehos-tools T-48). `-target` reaches what the rule depends on
  too, and on Oracle Cloud the target is the security list that also holds the rules for the web
  and DNS: a plan that restores one of them, drifted in the cloud, is left to `up`.

  An SSH rule admits TCP to port 22 alone, from one block and any source port, and tracks its
  connections. On Oracle Cloud the rules a plan removes must be SSH rules of the entries before,
  and the rules it adds SSH rules of the entries after. An ingress rule is compared by what it
  admits: its protocol, its ports and source ports, its ICMP type, its source, and whether it
  tracks connections (`stateless`, false when omitted). A change of a rule's `source_type` or
  `description` alone admits nothing new, and is applied.
  """

  alias EhosPlatform.Server.Provider

  @doc """
  What the plan's `resource_changes` would change besides the SSH rule of `provider`'s module: each
  other resource by its address, and on Oracle Cloud each other rule or attribute of the security
  list. `before` and `after_` are the blocks of the entries before and after the change. `[]`: the
  plan changes the SSH rule alone.
  """
  @spec changed(Provider.t(), [map()], [String.t()], [String.t()]) :: [String.t()]
  def changed(provider, changes, before, after_) do
    rule = Provider.ssh_rule(provider)
    Enum.flat_map(changes, &refused(provider, rule, &1, {before, after_}))
  end

  defp refused(provider, rule, %{"address" => address} = change, blocks) do
    actions = get_in(change, ["change", "actions"])

    cond do
      actions in [["no-op"], ["read"]] -> []
      resource(address) != rule -> [address]
      provider != :oci -> []
      actions != ["update"] -> [address]
      true -> security_list(address, change["change"], blocks)
    end
  end

  # One instance of a resource with `count` or `for_each`, `ssh["192.0.2.0/24"]`, is the resource.
  defp resource(address), do: Regex.replace(~r/\[[^\]]*\]\z/, address, "")

  defp security_list(address, change, {before, after_}) do
    rules_before = rules(change["before"])
    rules_after = rules(change["after"])

    refused =
      Enum.reject(rules_before -- rules_after, &ssh_of?(&1, before)) ++
        Enum.reject(rules_after -- rules_before, &ssh_of?(&1, after_))

    Enum.map(other_attributes(change) ++ unknown_ingress(change), &"#{address}: #{&1}") ++
      Enum.map(refused, &"#{address}: #{described(&1)}")
  end

  # Rules OpenTofu knows only after the apply are rules nobody read.
  defp unknown_ingress(%{"after_unknown" => %{"ingress_security_rules" => true}}),
    do: ["ingress_security_rules"]

  defp unknown_ingress(_change), do: []

  defp rules(%{"ingress_security_rules" => rules}) when is_list(rules),
    do: Enum.map(rules, &rule/1)

  defp rules(_none), do: []

  # What admits a packet, without what does not, such as `source_type` and `description`.
  defp rule(rule) do
    %{
      protocol: rule["protocol"],
      source: rule["source"],
      stateless: rule["stateless"] == true,
      tcp: ports(rule["tcp_options"]),
      udp: ports(rule["udp_options"]),
      icmp: icmp(rule["icmp_options"])
    }
  end

  # The destination ports and the source ports; `nil` for any port from any source port, however
  # OpenTofu shows it.
  defp ports([options | _rest]) when is_map(options) do
    case {range(options), range(List.first(List.wrap(options["source_port_range"])))} do
      {nil, nil} -> nil
      ranges -> ranges
    end
  end

  defp ports(_any_port), do: nil

  defp range(%{"min" => min, "max" => max}) when is_integer(min) and is_integer(max),
    do: {min, max}

  defp range(_any_port), do: nil

  defp icmp([%{"type" => type} = options | _rest]), do: {type, options["code"]}
  defp icmp(_any_type), do: nil

  defp ssh_of?(
         %{protocol: "6", tcp: {{22, 22}, nil}, udp: nil, icmp: nil, stateless: false} = rule,
         blocks
       ),
       do: rule.source in blocks

  defp ssh_of?(_rule, _blocks), do: false

  # A value OpenTofu knows only after the apply is no change the plan shows, unless it is what the
  # security list sends: rules unknown until the apply are rules nobody read. The rules of ingress
  # are read apart (`unknown_ingress/1`).
  @rules ["egress_security_rules"]

  defp other_attributes(change) do
    before = Map.delete(change["before"] || %{}, "ingress_security_rules")
    after_ = Map.delete(change["after"] || %{}, "ingress_security_rules")
    unknown = change["after_unknown"] || %{}

    (Map.keys(before) ++ Map.keys(after_))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.filter(&((unknown[&1] != true or &1 in @rules) and before[&1] != after_[&1]))
  end

  defp described(rule),
    do:
      "the rule that admits #{protocol(rule)}#{ports_said(rule)} from #{rule.source}" <>
        source_ports(rule) <> if(rule.stateless, do: ", stateless", else: "")

  defp protocol(%{protocol: "6"}), do: "TCP"
  defp protocol(%{protocol: "17"}), do: "UDP"
  defp protocol(%{protocol: "1"}), do: "ICMP"
  defp protocol(%{protocol: "all"}), do: "every protocol"
  defp protocol(%{protocol: protocol}), do: "protocol #{protocol}"

  defp ports_said(%{protocol: "1", icmp: {type, code}}), do: " of type #{type}, code #{code}"
  defp ports_said(%{protocol: protocol}) when protocol not in ["6", "17"], do: ""
  defp ports_said(rule), do: rule |> transport() |> destination()

  defp source_ports(%{protocol: protocol}) when protocol not in ["6", "17"], do: ""

  defp source_ports(rule) do
    case transport(rule) do
      {_destination, {port, port}} -> ", from source port #{port}"
      {_destination, {min, max}} -> ", from source ports #{min}-#{max}"
      _any -> ""
    end
  end

  defp transport(%{tcp: nil, udp: udp}), do: udp
  defp transport(%{tcp: tcp}), do: tcp

  defp destination({{port, port}, _source}), do: " to port #{port}"
  defp destination({{min, max}, _source}), do: " to ports #{min}-#{max}"
  defp destination(_any), do: " to every port"
end
