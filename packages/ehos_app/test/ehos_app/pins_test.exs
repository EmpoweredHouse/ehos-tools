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

  # A tag can move, and the release accepts a tag's name as well as a commit; the installer gives
  # an application the commit (T-11).
  test "every pin names a commit, not a tag" do
    pins =
      @root |> Path.join("packages/ehos_app/priv/pins.json") |> File.read!() |> JSON.decode!()

    assert for({name, %{"ref" => ref}} <- pins, not (ref =~ ~r/\A[0-9a-f]{40}\z/), do: name) ==
             []
  end

  test "the installer pins ehos_contract at the file's commit, as the release it requires" do
    pin = Pins.fetch!("ehos_contract")

    # The installer names this repository itself, and the release reads this one.
    assert {pin.repository, pin.path} ==
             {"EmpoweredHouse/ehos_contract", "packages/ehos_contract"}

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

  # The release accepts a commit any `ehos_design-v*` tag names, and between releases a pull
  # request may pin a later commit on main: the file's version is the release at that commit or
  # before it, never a later one. Reads this repository's tags, which CI's checkout fetches whole.
  test "ehos_design's commit is its version's tag's, or a later one" do
    pin = Pins.fetch!("ehos_design")
    tag = "refs/tags/ehos_design-v#{pin.version}^{commit}"

    {_commit, tagged} = System.cmd("git", ["rev-parse", "--verify", "--quiet", tag], cd: @root)
    assert tagged == 0, "no tag ehos_design-v#{pin.version} here (not a full git checkout?)"

    {_, later} = System.cmd("git", ["merge-base", "--is-ancestor", tag, pin.ref], cd: @root)
    assert later == 0, "#{pin.ref} is not ehos_design-v#{pin.version}'s commit or a later one"
  end

  test "ehos_bus's pin is the release ehos_app requires" do
    pin = Pins.fetch!("ehos_bus")

    assert pin.repository == "EmpoweredHouse/ehos-tools"
    assert pin.path == "packages/ehos_bus"
    assert Version.match?(pin.version, Map.fetch!(EhosApp.requires(), "ehos_bus"))
  end

  # As ehos_design's: the tag's commit, or a later one on main.
  test "ehos_bus's commit is its version's tag's, or a later one" do
    pin = Pins.fetch!("ehos_bus")
    tag = "refs/tags/ehos_bus-v#{pin.version}^{commit}"

    {_commit, tagged} = System.cmd("git", ["rev-parse", "--verify", "--quiet", tag], cd: @root)
    assert tagged == 0, "no tag ehos_bus-v#{pin.version} here (not a full git checkout?)"

    {_, later} = System.cmd("git", ["merge-base", "--is-ancestor", tag, pin.ref], cd: @root)
    assert later == 0, "#{pin.ref} is not ehos_bus-v#{pin.version}'s commit or a later one"
  end

  test "each plugin takes its repository, commit and version from the file" do
    plugins =
      for plugin <- EhosApp.PluginPins.all(), do: {plugin.repo, plugin.commit, plugin.version}

    pins =
      for name <- ["ehos-app plugin", "ehos-core plugin", "ehos-contract plugin"],
          pin = Pins.fetch!(name),
          do: {pin.repository, pin.ref, pin.version}

    assert plugins == pins
  end

  # The release checks a commit only in a repository it knows, and the marketplace file that is
  # the default is left out of the settings an application gets.
  test "each plugin's repository, and its marketplace when not the default" do
    plugins =
      for plugin <- EhosApp.PluginPins.all(), do: {plugin.name, plugin.repo, plugin[:path]}

    assert plugins == [
             {"ehos-app", "EmpoweredHouse/ehos-tools", ".claude-plugin/ehos-app.json"},
             {"ehos-core", "EmpoweredHouse/ehos-tools", ".claude-plugin/ehos-app.json"},
             {"ehos-contract", "EmpoweredHouse/ehos_contract", nil}
           ]
  end

  # ehos-core reaches an application through ehos-app's marketplace, at ehos-app's tag (T-33):
  # one commit for both, and ehos-core's own version, which Codex's check compares. The pin names
  # a release, so plugin.json may be ahead of it until the pin moves to the new tag.
  test "ehos-core comes from ehos-app's marketplace, commit and tag, at a version no later than its plugin.json" do
    app = Pins.fetch!("ehos-app plugin")
    core = Pins.fetch!("ehos-core plugin")

    assert {core.repository, core.path, core.ref} == {app.repository, app.path, app.ref}

    version =
      @root
      |> Path.join("plugins/ehos-core/.claude-plugin/plugin.json")
      |> File.read!()
      |> JSON.decode!()
      |> Map.fetch!("version")

    assert Version.compare(core.version, version) in [:lt, :eq],
           "the pin #{core.version} is ahead of plugin.json's #{version}"

    %{ref: app_ref} = Enum.find(EhosApp.PluginPins.all(), &(&1.name == "ehos-app"))
    assert Enum.find(EhosApp.PluginPins.all(), &(&1.name == "ehos-core")).ref == app_ref
  end

  test "groups the plugins by marketplace, each marketplace once" do
    groups =
      for plugins <- EhosApp.PluginPins.by_marketplace(),
          do: {hd(plugins).marketplace, Enum.map(plugins, & &1.name)}

    assert groups == [
             {"ehos-app", ["ehos-app", "ehos-core"]},
             {"ehos-contract", ["ehos-contract"]}
           ]
  end
end
