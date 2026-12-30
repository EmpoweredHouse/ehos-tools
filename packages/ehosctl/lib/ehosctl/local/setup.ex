defmodule Ehosctl.Local.Setup do
  @moduledoc """
  `ehosctl local setup`: prepares the EHOS on this computer for a first application, through
  EHOS's API, as the person who signed in to `local` (eh-os D-268). EHOS decides each change and
  records who made it, as the console does: D-57 and D-108 leave the class of a resource to a
  person, so `ehosctl local up` does not set it from inside the cluster.

  It does what `docs/INSTALLING.md` asks of a server for ephemeral environments, and no more:

    * the resource `trial`, the chart's second PostgreSQL, serves non-production environments;
    * an environment template is the installation's default: the one that is, else `sandbox`,
      made or changed to be;
    * that template gives `trial` for a PostgreSQL database.

  What is already so is kept, so a second run changes nothing. A class or a binding that another
  person chose otherwise is not changed: it is said, with how to see it. Production is not part
  of it: a person who wants to try a promotion prepares a production environment first.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Api
  alias Ehosctl.Failure
  alias Ehosctl.Output

  @resource "trial"
  @template "sandbox"
  @kind "postgres"

  @impl Ehosctl.Command
  def name, do: :setup

  @impl Ehosctl.Command
  def plane, do: :governed

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Prepare the EHOS on this computer for a first application."

  # eh-os D-268: `local` is never the current installation, and this command acts on it alone.
  @impl Ehosctl.Command
  def only_installation, do: Ehosctl.Config.local()

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Prepare the EHOS on this computer for a first application, as the person who signed " <>
          "in to it with ehosctl login https://ehos.localhost. The resource trial serves " <>
          "non-production environments, an environment template is the default, sandbox where " <>
          "none is, and it gives trial for a PostgreSQL database. An ephemeral environment " <>
          "then has a database. What is already so is kept, so you can run it again."
    ]

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], _parsed, opts) do
    with :ok <- on_this_computer(Keyword.fetch!(opts, :installation)),
         {:ok, classified} <- classified(opts),
         {:ok, template, made} <- default_template(opts),
         {:ok, bound} <- bound(template, opts) do
      {:ok, %{text: Output.lines([classified, made, bound]), json: nil}}
    end
  end

  # An installation kept as `local` at another address, before eh-os D-268, keeps its name; a
  # class is set once, so what is meant for this computer never goes there.
  defp on_this_computer({_name, %{"url" => url}}) do
    if url == Ehosctl.Config.local_url(), do: :ok, else: elsewhere(url)
  end

  defp elsewhere(url),
    do:
      {:error, :invalid,
       Failure.new(
         "The installation local is at #{Ehosctl.Refusal.shown(url)}, not on this computer.",
         reason:
           "`ehosctl local setup` prepares only the EHOS at #{Ehosctl.Config.local_url()}. " <>
             "ehosctl changed nothing.",
         advice:
           "End its sign-in and forget it, then sign in to the EHOS on this computer. To keep " <>
             "it, sign in to it again under another name first.",
         to_do: [
           "ehosctl logout --installation local",
           "ehosctl installations remove local",
           "ehosctl login #{Ehosctl.Config.local_url()}"
         ]
       )}

  # The class of `trial`: set once, by a person, and never changed (D-57).
  defp classified(opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, body} <- Api.read(installation, "/api/v1/resources/#{@resource}", opts),
         {:ok, resource} <- resource(body, installation) do
      classify(resource["serves"], opts)
    end
  end

  defp resource(%{"resource" => %{"name" => @resource} = resource}, _installation),
    do: {:ok, resource}

  defp resource(_body, installation), do: Api.unexpected(installation)

  defp classify("non_production", _opts),
    do:
      {:ok,
       Output.outcome(
         :unchanged,
         "The resource trial serves non-production environments already."
       )}

  defp classify(nil, opts) do
    with {:ok, _result} <-
           Api.write(
             opts,
             {:post, "/api/v1/resources/#{@resource}/classify", %{serves: "non_production"}},
             [
               status: 200,
               key: "resource",
               valid?: &match?(%{"name" => @resource, "serves" => "non_production"}, &1),
               only: &Map.take(&1, ["name", "serves"]),
               look: "ehosctl resources show trial"
             ],
             fn _resource -> "" end
           ),
         do:
           {:ok,
            Output.outcome(:done, "The resource trial now serves non-production environments.")}
  end

  defp classify(_production_or_other, opts),
    do:
      {:error, :invalid,
       Failure.new(
         "The resource trial serves production environments, and its class cannot change. " <>
           "ehosctl changed nothing.",
         reason:
           "An ephemeral environment has no database while no resource serves non-production " <>
             "environments.",
         advice: "See the resources and their classes:",
         to_do: [Ehosctl.Config.command("ehosctl resources list", installation(opts))]
       )}

  defp installation(opts), do: Keyword.fetch!(opts, :installation)

  # The installation's default template, else `sandbox` made the default.
  defp default_template(opts) do
    with {:ok, templates} <- templates(opts) do
      chosen(
        Enum.find(templates, &(&1["default"] == true)),
        Enum.find(templates, &(&1["name"] == @template)),
        opts
      )
    end
  end

  defp chosen(%{} = default, _sandbox, _opts),
    do:
      {:ok, default,
       Output.outcome(
         :unchanged,
         "The default environment template is #{Ehosctl.Refusal.shown(default["name"])} already."
       )}

  defp chosen(nil, %{} = _sandbox, opts), do: made_default(opts)
  defp chosen(nil, nil, opts), do: created(opts)

  defp templates(opts) do
    installation = installation(opts)

    case Api.read(installation, "/api/v1/environment-templates", opts) do
      {:ok, %{"templates" => templates}} when is_list(templates) ->
        if Enum.all?(templates, &template?/1),
          do: {:ok, templates},
          else: Api.unexpected(installation)

      {:ok, _body} ->
        Api.unexpected(installation)

      error ->
        error
    end
  end

  defp made_default(opts) do
    request = {:patch, "/api/v1/environment-templates/#{@template}", %{default: true}}

    with {:ok, %{json: %{"template" => template}}} <- template_written(request, 200, opts),
         do:
           {:ok, template,
            Output.outcome(:done, "The environment template sandbox is now the default.")}
  end

  defp created(opts) do
    request = {:post, "/api/v1/environment-templates", %{name: @template, default: true}}

    with {:ok, %{json: %{"template" => template}}} <- template_written(request, 201, opts),
         do:
           {:ok, template,
            Output.outcome(
              :done,
              "Created the environment template sandbox, the default of the installation."
            )}
  end

  defp template_written(request, status, opts),
    do:
      Api.write(
        opts,
        request,
        [
          status: status,
          key: "template",
          valid?: &(template?(&1) and &1["name"] == @template and &1["default"] == true),
          only: &Map.take(&1, ["name", "default", "bindings"]),
          look: "ehosctl env template list"
        ],
        fn _template -> "" end
      )

  # The binding of a PostgreSQL database in the template: `trial`'s is kept, another one is the
  # choice of a person, and is said, not changed.
  defp bound(template, opts) do
    case Enum.find(template["bindings"], &(&1["kind"] == @kind)) do
      %{"resource" => @resource} ->
        {:ok,
         Output.outcome(:unchanged, "#{shown(template)} gives trial for PostgreSQL already.")}

      %{"resource" => other} ->
        {:ok,
         Output.outcome(
           :warning,
           "#{shown(template)} gives #{Ehosctl.Refusal.shown(other)} for PostgreSQL, and " <>
             "ehosctl keeps it.",
           Output.commands("To give trial instead:", [
             Ehosctl.Config.command(
               "ehosctl env template bind #{EhosPlatform.Shell.word(template["name"])} trial",
               installation(opts)
             )
           ])
         )}

      nil ->
        bind(template, opts)
    end
  end

  defp bind(template, opts) do
    path =
      "/api/v1/environment-templates/" <> Api.segment(template["name"]) <> "/bindings"

    with {:ok, _result} <-
           Api.write(
             opts,
             {:post, path, %{resource: @resource}},
             [
               status: 201,
               key: "binding",
               valid?: &match?(%{"kind" => @kind, "resource" => @resource}, &1),
               only: &Map.take(&1, ["kind", "resource"]),
               look: "ehosctl env template list"
             ],
             fn _binding -> "" end
           ),
         do:
           {:ok,
            Output.outcome(
              :done,
              "#{shown(template)} now gives trial for PostgreSQL.",
              "An ephemeral environment made from it gets its database on trial."
            )}
  end

  defp shown(template),
    do: "The environment template #{Ehosctl.Refusal.shown(template["name"])}"

  defp template?(%{"name" => name, "default" => default, "bindings" => bindings})
       when is_binary(name) and is_boolean(default) and is_list(bindings),
       do: Enum.all?(bindings, &binding?/1)

  defp template?(_template), do: false

  defp binding?(%{"kind" => kind, "resource" => resource}),
    do: is_binary(kind) and is_binary(resource)

  defp binding?(_binding), do: false
end
