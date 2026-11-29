defmodule EhosApp.PinsTest do
  # ehos_release refuses a release of ehos_app whose pins no protected tag names, and it reads them
  # as data only: every commit the installer gives an application must be in a file
  # `.github/ehos-release.json` names for ehos_app (T-34). `EhosApp.EhosContractReleaseTest`
  # holds each commit to its tag, with the network.
  use ExUnit.Case, async: true

  alias EhosApp.Pins

  @root Path.expand("../../../..", __DIR__)

  test "the pin file is one ehos_app's release reads" do
    %{"components" => %{"ehos_app" => %{"pins" => sources}}} =
      @root |> Path.join(".github/ehos-release.json") |> File.read!() |> JSON.decode!()

    assert %{"kind" => "json", "path" => "packages/ehos_app/priv/pins.json"} in sources
  end

  test "the installer pins ehos_contract at the file's commit, as the release it requires" do
    pin = Pins.fetch!("ehos_contract")

    assert Mix.Tasks.EhosApp.Install.ehos_contract_release() == %{
             tag: "v" <> pin.version,
             commit: pin.ref
           }

    assert Version.match?(pin.version, Map.fetch!(EhosApp.requires(), "ehos_contract"))
  end

  test "ehos_design's pin is the release ehos_app requires" do
    pin = Pins.fetch!("ehos_design")

    assert pin.repository == "EmpoweredHouse/ehos-tools"
    assert pin.path == "packages/ehos_design"
    assert Version.match?(pin.version, Map.fetch!(EhosApp.requires(), "ehos_design"))
  end

  test "each plugin takes its repository, commit and version from the file" do
    plugins =
      for plugin <- EhosApp.PluginPins.all(), do: {plugin.repo, plugin.commit, plugin.version}

    pins =
      for name <- ["ehos-app plugin", "ehos-contract plugin"],
          pin = Pins.fetch!(name),
          do: {pin.repository, pin.ref, pin.version}

    assert plugins == pins
  end
end
