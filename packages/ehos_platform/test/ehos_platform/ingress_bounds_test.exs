defmodule EhosPlatform.IngressBoundsTest do
  use ExUnit.Case, async: true

  alias EhosPlatform.IngressBounds

  doctest EhosPlatform.IngressBounds

  describe "check/1" do
    test "takes an address, a range and the whole space" do
      assert IngressBounds.check(["203.0.113.7", "198.51.100.0/24", "0.0.0.0/0"]) ==
               {:ok, ["203.0.113.7", "198.51.100.0/24", "0.0.0.0/0"]}
    end

    test "refuses an IPv6 address, a name, a prefix out of range and a padded octet" do
      for wrong <- [
            "2001:db8::1",
            "proxy.example",
            "203.0.113.7/",
            "203.0.113.007",
            "10.0.0.0/-1"
          ] do
        assert {:error, message} = IngressBounds.check([wrong])
        assert message =~ "#{inspect(wrong)} is not an IPv4 address or range"
      end
    end
  end

  describe "outside_pods/2" do
    test "refuses an address in a range of the pods, and a range around one" do
      assert {:error, _} = IngressBounds.outside_pods(["10.42.0.17"], ["10.42.0.0/24"])
      assert {:error, _} = IngressBounds.outside_pods(["0.0.0.0/0"], ["10.42.0.0/24"])
    end

    test "takes an address next to the pods' range" do
      assert IngressBounds.outside_pods(["10.42.1.0/24"], ["10.42.0.0/24"]) == :ok
    end
  end

  describe "routers/1" do
    test "passes the addresses by both bounds, above the routers that hold them" do
      %{"tcp" => %{"routers" => routers}} = IngressBounds.routers(["203.0.113.7"])

      assert routers["edge-uncapped"]["priority"] > String.length(routers["edge"]["rule"])
      assert routers["edge-web-uncapped"]["service"] == "web-uncapped"
    end

    test "adds nothing for no address" do
      %{"tcp" => %{"routers" => routers}} = IngressBounds.routers([])

      assert Map.keys(routers) == ["edge", "edge-web", "mid", "mid-web"]
    end
  end
end
