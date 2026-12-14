defmodule EhosRelease.Fragment do
  @moduledoc """
  One changelog fragment, as `changie new` writes it (eh-os D-205, "The changelog"): its project,
  its kind, its text, whether it breaks what the version before offered, and the issue its work
  belongs to, which must be an issue of eh-os, ehos-tools or ehos_contract (T-34).
  """

  alias EhosRelease.{ChangieConfig, Source}

  @enforce_keys [:file, :project, :kind, :body, :breaking, :issue]
  defstruct @enforce_keys

  @typedoc "A fragment."
  @type t :: %__MODULE__{
          file: String.t(),
          project: String.t(),
          kind: String.t(),
          body: String.t(),
          breaking: boolean(),
          issue: String.t()
        }

  @kinds ~w(Added Changed Deprecated Removed Fixed Security)
  @issue ~r/\AEmpoweredHouse\/(?:eh-os|ehos-tools|ehos_contract)#[1-9][0-9]*\z/

  @doc """
  The fragments of `projects` not released yet, and a refusal for each file in the directory of
  fragments that is not one, whatever its project, for each fragment of `projects`, or named for
  one of them, whose file name gives another project, and for each fragment of `projects` that
  ends in `.yml`. Fragments of other projects are left out.
  """
  @spec read(Source.t(), ChangieConfig.t(), [String.t()]) :: {[t()], [String.t()]}
  def read(%Source{} = source, %ChangieConfig{} = config, projects) do
    case Source.list(source, ChangieConfig.unreleased(config), [".yaml", ".yml"]) do
      {:ok, files} ->
        results = Enum.map(files, &fragment_file(source, &1, config, projects))

        {for({:ok, fragment} <- results, fragment.project in projects, do: fragment),
         for({:error, reason} <- results, do: reason)}

      {:error, reason} ->
        {[], [reason]}
    end
  end

  @doc """
  Reads the fragment `file` from its YAML `text`.
  """
  @spec parse(String.t(), String.t()) :: {:ok, t()} | {:error, String.t()}
  def parse(file, text) do
    case YamlElixir.read_from_string(text) do
      {:ok, %{} = fields} -> fragment(file, fields)
      _other -> {:error, "#{file} is not a fragment changie can read"}
    end
  end

  @doc """
  The project the name of the fragment `file` gives, as `changie new` names it: the longest
  project key of `config` that the name starts with, before a hyphen, or `nil`. A release reads a
  removed fragment's project from its name, since the file is gone from its commit.

      iex> config = %EhosRelease.ChangieConfig{changes_dir: ".changes",
      ...>   unreleased_dir: "unreleased", projects: %{"shop" => "a", "shop-ui" => "b"}}
      iex> EhosRelease.Fragment.project(".changes/unreleased/shop-ui-Fixed-1.yaml", config)
      "shop-ui"
      iex> EhosRelease.Fragment.project(".changes/unreleased/shopping-Fixed-1.yaml", config)
      nil
  """
  @spec project(String.t(), ChangieConfig.t()) :: String.t() | nil
  def project(file, %ChangieConfig{projects: projects}) do
    name = Path.basename(file)

    projects
    |> Map.keys()
    |> Enum.filter(&String.starts_with?(name, &1 <> "-"))
    |> Enum.max_by(&String.length/1, fn -> nil end)
  end

  @doc """
  The issue a fragment names, as its repository and number.

      iex> EhosRelease.Fragment.issue("EmpoweredHouse/eh-os#1914")
      {"EmpoweredHouse/eh-os", 1914}
  """
  @spec issue(String.t()) :: {String.t(), pos_integer()}
  def issue(issue) do
    [repository, number] = String.split(issue, "#")
    {repository, String.to_integer(number)}
  end

  defp read_file(source, file) do
    case Source.read(source, file) do
      {:ok, text} -> parse(file, text)
      _other -> {:error, "#{file} is not a fragment changie can read"}
    end
  end

  defp fragment_file(source, file, config, projects) do
    source |> read_file(file) |> named(config, projects) |> extension(projects)
  end

  # The stages of a release accept the removal of a fragment that ends in .yaml alone
  # (ehos-tools#1614), so a .yml fragment of a project released would never leave the directory.
  # Another project's is left to its own release.
  defp extension({:ok, %__MODULE__{file: file, project: project}} = result, projects) do
    if Path.extname(file) == ".yml" and project in projects,
      do:
        {:error, "#{file} ends in .yml, and a release removes only a fragment that ends in .yaml"},
      else: result
  end

  defp extension(error, _projects), do: error

  defp named({:ok, %__MODULE__{file: file, project: project} = fragment}, config, projects) do
    named = project(file, config)

    if named != project and (project in projects or named in projects),
      do: {:error, "#{file} is a fragment of #{project}, and #{misnamed(named)}"},
      else: {:ok, fragment}
  end

  defp named(error, _config, _projects), do: error

  @doc """
  The end of a refusal for a fragment whose name gives `named`, from `project/2`, and whose text
  names another project: the project the name gives, since a name can start with the text's
  project and give a longer key, and what to do.

      iex> EhosRelease.Fragment.misnamed("shop-ui")
      "its name gives the project shop-ui. Make it again with changie new."
      iex> EhosRelease.Fragment.misnamed(nil)
      "its name gives no project. Make it again with changie new."
  """
  @spec misnamed(String.t() | nil) :: String.t()
  def misnamed(named), do: "its name gives #{given(named)}. Make it again with changie new."

  defp given(nil), do: "no project"
  defp given(named), do: "the project #{named}"

  defp fragment(file, %{"project" => project, "kind" => kind, "body" => body} = fields)
       when is_binary(project) and is_binary(kind) and is_binary(body) do
    custom = Map.get(fields, "custom") || %{}

    cond do
      kind not in @kinds ->
        {:error, "#{file}: #{inspect(kind)} is not one of #{Enum.join(@kinds, ", ")}"}

      custom["Breaking"] not in ["Yes", "No"] ->
        {:error, "#{file}: Breaking is not Yes or No"}

      not (is_binary(custom["Issue"]) and custom["Issue"] =~ @issue) ->
        {:error,
         "#{file}: Issue is not an issue of eh-os, ehos-tools or ehos_contract, owner/repo#n"}

      true ->
        {:ok,
         %__MODULE__{
           file: file,
           project: project,
           kind: kind,
           body: body,
           breaking: custom["Breaking"] == "Yes",
           issue: custom["Issue"]
         }}
    end
  end

  defp fragment(file, _fields), do: {:error, "#{file} has no project, kind or body"}
end
