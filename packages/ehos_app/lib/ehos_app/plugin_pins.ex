defmodule EhosApp.PluginPins do
  @moduledoc """
  The plugin releases configured for applications in Claude Code and Codex.

  Each plugin's repository, commit and version are data in `priv/pins.json` (`EhosApp.Pins`,
  ehos-tools T-34); its names, its marketplace and the names an earlier version gave it are here.
  `ehos-core`, the way of working every application uses beside `ehos-app` (ehos-tools T-33),
  comes from `ehos-app`'s marketplace, at `ehos-app`'s tag and commit, with a version of its own.
  """

  @plugin "ehos-app"
  # A marketplace's file when a plugin pin names none.
  @default_marketplace ".claude-plugin/marketplace.json"

  @plugins [
             %{
               name: @plugin,
               marketplace: @plugin,
               former: %{
                 name: @plugin,
                 marketplace: "ehos-tools",
                 repo: "EmpoweredHouse/ehos-tools",
                 tag: @plugin <> "-v"
               },
               pin: EhosApp.Pins.fetch!("ehos-app plugin"),
               tag: @plugin <> "-v"
             },
             # A developer may turn ehos-core off: it holds no skill a review needs (T-33).
             %{
               name: "ehos-core",
               marketplace: @plugin,
               optional: true,
               pin: EhosApp.Pins.fetch!("ehos-core plugin"),
               tag: @plugin <> "-v",
               tagged: EhosApp.Pins.fetch!("ehos-app plugin").version
             },
             %{
               name: "ehos-contract",
               marketplace: "ehos-contract",
               former: %{
                 name: "eh-os-contract",
                 marketplace: "eh-os-contract",
                 repo: "EmpoweredHouse/eh-os-contract",
                 tag: "eh-os-contract-plugin-v"
               },
               pin: EhosApp.Pins.fetch!("ehos-contract plugin"),
               tag: "ehos-contract-plugin-v"
             }
           ]
           |> Enum.map(fn %{pin: pin} = plugin ->
             path = if pin.path == @default_marketplace, do: %{}, else: %{path: pin.path}

             # `tagged`: the version the marketplace's tag names, the plugin's own unless it
             # comes from another plugin's marketplace.
             tagged = Map.get(plugin, :tagged, pin.version)

             plugin
             |> Map.drop([:pin, :tagged])
             |> Map.merge(%{repo: pin.repository, version: pin.version, commit: pin.ref})
             |> Map.merge(path)
             |> Map.put(:ref, plugin.tag <> to_string(Version.parse!(tagged)))
           end)

  @doc """
  Returns each plugin's identity, release version, marketplace location, source commit and
  `ref`, the tag of its marketplace. Two plugins may share a marketplace, at one `ref` and commit.
  A plugin marked `optional: true` may be turned off in a project.
  """
  @spec all() :: [map()]
  def all, do: @plugins

  @doc """
  Returns the plugins grouped by marketplace, each group in `all/0`'s order and the groups in the
  order of their first plugin: `ehos-app` and `ehos-core` share one marketplace, which a project's
  settings name once.
  """
  @spec by_marketplace() :: [[map()]]
  def by_marketplace do
    for marketplace <- @plugins |> Enum.map(& &1.marketplace) |> Enum.uniq(),
        do: Enum.filter(@plugins, &(&1.marketplace == marketplace))
  end
end
