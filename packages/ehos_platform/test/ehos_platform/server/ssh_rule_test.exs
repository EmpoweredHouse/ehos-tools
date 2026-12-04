defmodule EhosPlatform.Server.SshRuleTest do
  use ExUnit.Case, async: true

  alias EhosPlatform.Server.SshRule

  @list "oci_core_security_list.this"

  describe "changed/4 on AWS, GCP and OVHcloud" do
    test "allows changes to the SSH rule alone" do
      for {provider, rule} <- [
            aws: ~s(aws_vpc_security_group_ingress_rule.ssh["192.0.2.0/24"]),
            ovh: ~s(openstack_networking_secgroup_rule_v2.ssh["192.0.2.0/24"]),
            gcp: "google_compute_firewall.ssh"
          ] do
        changes = [
          change(rule, ["create"]),
          change("data.aws_ami.ubuntu", ["read"]),
          change("aws_instance.server", ["no-op"])
        ]

        assert SshRule.changed(provider, changes, [], ["192.0.2.0/24"]) == [], inspect(provider)
      end
    end

    test "names every other resource the plan changes" do
      changes = [
        change(~s(aws_vpc_security_group_ingress_rule.ssh["192.0.2.0/24"]), ["delete"]),
        change("aws_security_group.this", ["update"]),
        change(~s(aws_vpc_security_group_ingress_rule.web["443"]), ["delete", "create"])
      ]

      assert SshRule.changed(:aws, changes, ["192.0.2.0/24"], []) == [
               "aws_security_group.this",
               ~s(aws_vpc_security_group_ingress_rule.web["443"])
             ]
    end
  end

  describe "changed/4 on Oracle Cloud" do
    test "allows the SSH rules the entries remove and add" do
      before = [ssh("198.51.100.4/32"), web(443), ssh("192.0.2.0/24")]
      after_ = [ssh("192.0.2.0/24"), web(443), ssh("203.0.113.9/32")]

      assert SshRule.changed(
               :oci,
               [list_change(before, after_)],
               ["198.51.100.4/32", "192.0.2.0/24"],
               ["192.0.2.0/24", "203.0.113.9/32"]
             ) == []
    end

    test "names a rule other than an SSH rule that the plan removes or adds" do
      before = [ssh("198.51.100.4/32"), web(443)]
      after_ = [ssh("203.0.113.9/32"), web(80)]

      assert SshRule.changed(
               :oci,
               [list_change(before, after_)],
               ["198.51.100.4/32"],
               ["203.0.113.9/32"]
             ) == [
               "#{@list}: the rule that admits TCP to port 443 from 0.0.0.0/0",
               "#{@list}: the rule that admits TCP to port 80 from 0.0.0.0/0"
             ]
    end

    test "names a rule that admits port 22 with other ports, and an SSH rule of no entry" do
      wide = rule("6", "192.0.2.0/24", tcp: [20, 25])
      after_ = [wide, ssh("198.51.100.77/32"), icmp()]

      assert SshRule.changed(:oci, [list_change([icmp()], after_)], [], ["192.0.2.0/24"]) == [
               "#{@list}: the rule that admits TCP to ports 20-25 from 192.0.2.0/24",
               "#{@list}: the rule that admits TCP to port 22 from 198.51.100.77/32"
             ]
    end

    test "names another change of the security list, and a security list made again" do
      changed = %{
        "address" => @list,
        "change" => %{
          "actions" => ["update"],
          "before" => %{"ingress_security_rules" => [], "egress_security_rules" => []},
          "after" => %{
            "ingress_security_rules" => [ssh("192.0.2.0/24")],
            "egress_security_rules" => [rule("all", "0.0.0.0/0")]
          },
          "after_unknown" => %{}
        }
      }

      assert SshRule.changed(:oci, [changed], [], ["192.0.2.0/24"]) == [
               "#{@list}: egress_security_rules"
             ]

      replaced = %{list_change([], []) | "change" => %{"actions" => ["delete", "create"]}}
      assert SshRule.changed(:oci, [replaced], [], []) == [@list]
    end

    test "leaves out what OpenTofu knows only after the apply" do
      change = %{
        "address" => @list,
        "change" => %{
          "actions" => ["update"],
          "before" => %{"ingress_security_rules" => [], "time_created" => "2026-11-19"},
          "after" => %{"ingress_security_rules" => [ssh("192.0.2.0/24")], "time_created" => nil},
          "after_unknown" => %{"time_created" => true}
        }
      }

      assert SshRule.changed(:oci, [change], [], ["192.0.2.0/24"]) == []
    end

    test "names the rules of ingress when OpenTofu knows them only after the apply" do
      change = %{
        "address" => @list,
        "change" => %{
          "actions" => ["update"],
          "before" => %{"ingress_security_rules" => [ssh("192.0.2.0/24")]},
          "after" => %{},
          "after_unknown" => %{"ingress_security_rules" => true}
        }
      }

      assert SshRule.changed(:oci, [change], ["192.0.2.0/24"], ["192.0.2.0/24"]) == [
               "#{@list}: ingress_security_rules"
             ]
    end

    test "names the rules of egress when OpenTofu knows them only after the apply" do
      change = %{
        "address" => @list,
        "change" => %{
          "actions" => ["update"],
          "before" => %{"ingress_security_rules" => [], "egress_security_rules" => []},
          "after" => %{"ingress_security_rules" => [ssh("192.0.2.0/24")]},
          "after_unknown" => %{"egress_security_rules" => true}
        }
      }

      assert SshRule.changed(:oci, [change], [], ["192.0.2.0/24"]) == [
               "#{@list}: egress_security_rules"
             ]
    end
  end

  defp change(address, actions), do: %{"address" => address, "change" => %{"actions" => actions}}

  defp list_change(before, after_) do
    %{
      "address" => @list,
      "change" => %{
        "actions" => ["update"],
        "before" => %{"display_name" => "ehos-trial", "ingress_security_rules" => before},
        "after" => %{"display_name" => "ehos-trial", "ingress_security_rules" => after_},
        "after_unknown" => %{"ingress_security_rules" => Enum.map(after_, fn _rule -> %{} end)}
      }
    }
  end

  defp ssh(source), do: rule("6", source, tcp: [22, 22])
  defp web(port), do: rule("6", "0.0.0.0/0", tcp: [port, port])
  defp icmp, do: rule("1", "0.0.0.0/0", icmp: [3, 4])

  # A rule as OpenTofu's plan shows one of `ingress_security_rules`.
  defp rule(protocol, source, opts \\ []) do
    %{
      "description" => "",
      "protocol" => protocol,
      "source" => source,
      "source_type" => "CIDR_BLOCK",
      "stateless" => false,
      "tcp_options" => ranges(opts[:tcp]),
      "udp_options" => ranges(opts[:udp]),
      "icmp_options" => icmp_options(opts[:icmp])
    }
  end

  defp ranges(nil), do: []
  defp ranges([min, max]), do: [%{"min" => min, "max" => max, "source_port_range" => []}]

  defp icmp_options(nil), do: []
  defp icmp_options([type, code]), do: [%{"type" => type, "code" => code}]
end
