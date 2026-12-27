defmodule Ehosctl.EiExports do
  @moduledoc """
  `ehosctl ei-exports`: what each application that runs in a production environment lets out to the
  recipients of EHOS's role `ei`, through EHOS's API (eh-os
  [`docs/installation-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/installation-api.md),
  "What applications let out"), as the console's tab Empowered Intelligence shows it. The call needs
  `ehos.ei_recipient.manage` at the whole platform, and its refusal is printed in EHOS's words.

  Each application is printed with the state of its export document, the views that leave with the
  names of their fields, and what does not leave with the reason. A state or a reason that this
  `ehosctl` does not know, as a later EHOS may give, is said as EHOS gives it, so that the text
  neither passes over it nor takes it for another. `--json` prints EHOS's answer, kept to the
  fields read, with the label of each view.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Api
  alias Ehosctl.Output
  alias Ehosctl.Refusal

  @path "/api/v1/ei-exports"
  @fields ~w(environment application deployment version state reasons views notExported)
  @texts ~w(environment application deployment version state)

  @impl Ehosctl.Command
  def name, do: :"ei-exports"

  @impl Ehosctl.Command
  def plane, do: :governed

  @impl Ehosctl.Command
  def group, do: :access

  @impl Ehosctl.Command
  def summary, do: "List what applications in production export to recipients."

  @impl Ehosctl.Command
  def spec do
    [
      about:
        "List what each application in production lets out to the recipients of the role ei: the " <>
          "views that leave, and what does not leave with the reason. Each recipient reads all " <>
          "of these views.",
      flags: Output.json_flag()
    ]
  end

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], _parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, %{"exports" => exports}} when is_list(exports) <-
           Api.read(installation, @path, opts),
         true <- Enum.all?(exports, &export?/1) || Api.unexpected(installation) do
      exports = Enum.map(exports, &only/1)
      {:ok, %{text: text(exports), json: %{exports: exports}}}
    else
      {:ok, _body} -> Api.unexpected(installation)
      error -> error
    end
  end

  # What an export is (eh-os `docs/installation-api.md`); fields a later EHOS adds are dropped.
  defp export?(%{"reasons" => reasons, "views" => views, "notExported" => stays} = export)
       when is_list(views) and is_list(stays),
       do:
         Enum.all?(@texts, &is_binary(export[&1])) and texts?(reasons) and
           Enum.all?(views, &view?/1) and Enum.all?(stays, &stay?/1)

  defp export?(_export), do: false

  defp view?(%{"name" => name, "document" => document, "fields" => fields} = view),
    do:
      is_binary(name) and is_boolean(document) and texts?(fields) and
        (is_nil(view["label"]) or is_binary(view["label"]))

  defp view?(_view), do: false

  defp stay?(%{"name" => name, "reason" => reason}), do: is_binary(name) and is_binary(reason)
  defp stay?(_stay), do: false

  defp texts?(texts), do: is_list(texts) and Enum.all?(texts, &is_binary/1)

  defp only(export) do
    export
    |> Map.take(@fields)
    |> Map.update!("views", &taken(&1, ~w(name label document fields)))
    |> Map.update!("notExported", &taken(&1, ~w(name reason)))
  end

  defp taken(maps, fields), do: Enum.map(maps, &Map.take(&1, fields))

  defp text([]),
    do:
      Output.outcome(
        :unchanged,
        "No application runs in production.",
        "An application shows here when a person promotes it to a production environment."
      )

  defp text(exports),
    do:
      Output.lines([
        exports |> Enum.map(&group/1) |> Output.fields(),
        "",
        "Each recipient also reads the description of the business of each application."
      ])

  defp group(export),
    do:
      {"#{Refusal.shown(export["application"])} in #{Refusal.shown(export["environment"])}",
       [
         {"Version", Refusal.shown(export["version"])},
         {"State", state(export["state"], export["views"])}
       ] ++
         listed("Reasons", Enum.map(export["reasons"], &Refusal.shown/1)) ++
         listed("Leaves", Enum.map(export["views"], &view/1)) ++
         listed("Does not leave", Enum.map(export["notExported"], &stay/1))}

  defp listed(_label, []), do: []
  defp listed(label, lines), do: [{label, Enum.join(lines, "\n")}]

  defp state("exported", []), do: "The export document lets no view leave"
  defp state("exported", _views), do: "Its views leave to each recipient"
  defp state("paused", _views), do: "EHOS refused the export document, so no view leaves"
  defp state("none", _views), do: "The deployment has no export document, so no view leaves"

  defp state(later, _views),
    do: "A state that this ehosctl does not know, #{Refusal.shown(later)}"

  defp view(view) do
    also = if view["document"], do: ", also as documents", else: ""

    "#{Refusal.shown(view["name"])}#{also}: #{fields(view["fields"])}"
  end

  # Each field of a view can be one that EHOS leaves out.
  defp fields([]), do: Output.none()
  defp fields(fields), do: Enum.map_join(fields, ", ", &Refusal.shown/1)

  defp stay(%{"name" => name, "reason" => reason}), do: "#{Refusal.shown(name)}: #{why(reason)}"

  defp why("blocked"), do: "the contract blocks the view"
  defp why("no_table"), do: "the view has no table"
  defp why("refused"), do: "the check of the contracts refuses the view"
  defp why("dropped"), do: "EHOS does not know how the field leaves"
  defp why(later), do: "a reason that this ehosctl does not know, #{Refusal.shown(later)}"
end
