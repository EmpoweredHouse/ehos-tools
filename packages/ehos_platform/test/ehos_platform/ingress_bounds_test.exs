defmodule EhosPlatform.IngressBoundsTest do
  use ExUnit.Case, async: true

  alias EhosPlatform.IngressBounds

  doctest EhosPlatform.IngressBounds

  describe "check/1" do
    test "takes an address and a range of /8 or narrower" do
      given = ["203.0.113.7", "198.51.100.0/24", "104.16.0.0/13", "10.0.0.0/8"]
      assert IngressBounds.check(given) == {:ok, given}
    end

    # A proxy or an office has fewer addresses: a wider range takes most clients out of the bounds.
    test "refuses a range wider than /8" do
      assert IngressBounds.check(["0.0.0.0/0"]) ==
               {:error,
                "0.0.0.0/0 holds more than a /8 of addresses, most clients of EHOS among them. " <>
                  "Give the addresses of the proxy or the office. Nothing was changed"}
    end

    test "refuses an IPv6 address, a name, a prefix out of range and a padded octet" do
      for wrong <- [
            "2001:db8::1",
            "proxy.example",
            "203.0.113.7/",
            "203.0.113.007",
            "10.0.0.0/-1",
            "203.0.113.0/+8",
            "203.0.113.0/ 8"
          ] do
        assert {:error, message} = IngressBounds.check([wrong])
        assert message =~ "#{inspect(wrong)} is not an IPv4 address or range"
      end
    end
  end

  describe "outside_pods/2" do
    test "refuses an address in a range of the pods, and a range around one" do
      for address <- ["10.42.0.17", "10.0.0.0/8"] do
        assert IngressBounds.outside_pods([address], ["10.42.0.0/24"]) ==
                 {:error,
                  "#{address} holds addresses of the cluster's pods (10.42.0.0/24): every pod " <>
                    "would pass the bounds of the connections to Traefik. Give the address of " <>
                    "the proxy or the office alone. Nothing was changed"}
      end
    end

    test "takes an address next to the pods' range" do
      assert IngressBounds.outside_pods(["10.42.1.0/24"], ["10.42.0.0/24"]) == :ok
    end

    # A cluster whose network plugin does not say the pods' ranges: refused, not taken unchecked.
    test "refuses any address when the cluster does not say the pods' ranges" do
      assert IngressBounds.outside_pods(["203.0.113.7"], []) ==
               {:error,
                "The cluster does not say which addresses its pods have, so EHOS cannot check " <>
                  "that 203.0.113.7 holds none of them. Nothing was changed"}

      # Nor when what it says holds no IPv4 range.
      assert IngressBounds.outside_pods(["203.0.113.7"], ["fd00:42::/56"]) ==
               IngressBounds.outside_pods(["203.0.113.7"], [])

      assert IngressBounds.outside_pods([], []) == :ok
    end
  end

  describe "routers/1" do
    test "passes the addresses by both bounds, above the routers that hold them" do
      %{"tcp" => %{"routers" => routers, "services" => services}} =
        IngressBounds.routers(["203.0.113.7", "198.51.100.0/24"])

      rule = "HostSNI(`*`) && (ClientIP(`203.0.113.7`) || ClientIP(`198.51.100.0/24`))"

      assert Map.take(routers, ["edge-uncapped", "edge-web-uncapped"]) == %{
               "edge-uncapped" => %{
                 "entryPoints" => ["edge"],
                 "rule" => rule,
                 "priority" => 100,
                 "service" => "websecure-uncapped"
               },
               "edge-web-uncapped" => %{
                 "entryPoints" => ["edge-web"],
                 "rule" => rule,
                 "priority" => 100,
                 "service" => "web-uncapped"
               }
             }

      # Traefik's default priority is a rule's length: the bounds' is 12.
      assert routers["edge"]["priority"] == nil

      assert Map.take(services, ["websecure-uncapped", "web-uncapped"]) == %{
               "websecure-uncapped" => %{
                 "loadBalancer" => %{
                   "servers" => [%{"address" => "127.0.0.1:8444"}],
                   "proxyProtocol" => %{"version" => 2}
                 }
               },
               "web-uncapped" => %{
                 "loadBalancer" => %{
                   "servers" => [%{"address" => "127.0.0.1:8001"}],
                   "proxyProtocol" => %{"version" => 2}
                 }
               }
             }
    end

    test "adds nothing for no address" do
      %{"tcp" => %{"routers" => routers}} = IngressBounds.routers([])

      assert Map.keys(routers) == ["edge", "edge-web", "mid", "mid-web"]
    end
  end
end
