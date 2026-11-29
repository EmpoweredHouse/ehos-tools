defmodule EhosApp.PluginPins do
  @moduledoc """
  The plugin releases configured for applications in Claude Code and Codex.

  Each plugin's repository, commit and version are data in `priv/pins.json` (`EhosApp.Pins`,
  ehos-tools T-34); its names, its marketplace and the names an earlier version gave it are here.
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

             plugin
             |> Map.delete(:pin)
             |> Map.merge(%{repo: pin.repository, version: pin.version, commit: pin.ref})
             |> Map.merge(path)
           end)
           |> Enum.map(&Map.put(&1, :ref, &1.tag <> to_string(Version.parse!(&1.version))))

  @doc "Returns plugin identities, release versions, marketplace locations and source commits."
  @spec all() :: [map()]
  def all, do: @plugins
end
