defmodule EhosRelease.Config do
  @moduledoc """
  What a repository says about its components, read from its `.github/ehos-release.json` (T-34).

  ```json
  {
    "components": {
      "ehos_release": {
        "tag_prefix": "ehos_release-v",
        "changie_projects": ["ehos_release"],
        "changelogs": ["packages/ehos_release/CHANGELOG.md"],
        "version_files": [
          {"path": "packages/ehos_release/mix.exs", "line": "  @version \\"{version}\\""}
        ],
        "pins": [
          {"kind": "mix_lock", "path": "packages/ehos_release/mix.lock"},
          {"kind": "workflows", "path": ".github/workflows"}
        ]
      }
    }
  }
  ```

  - `tag_prefix` names the component's tags, `<prefix>X.Y.Z`; `ehosctl`'s is `v`.
  - `changie_projects` and `changelogs` are the changie projects a release batches and the
    changelogs it writes; the job that opens the pull request reads `changelogs` with `jq` to
    know which files the release may change.
  - `version_files` are the files that carry the version, each with the one whole line that holds
    it, `{version}` where the version goes. A release refuses a file where that line is not found
    exactly once.
  - `pins` are where the component pins the three repositories, each a `kind` that says how to
    read it (`EhosRelease.Pins`) and a path, which for `workflows` is a directory.

  A component of several packages that keep their own versions names `tag_project` (T-38): the
  changie project whose version names the tag, and which every release moves. Each of its
  `version_files` then names its `project`, each project has at least one, and
  `tag_project_alone` is the sentence the tag project's section says when only other projects
  changed, with `{released}` where the release lists them:

  ```json
  "tag_project": "ehos_contract",
  "tag_project_alone": "Released with {released}; nothing in the engine changed.",
  "version_files": [
    {"path": "packages/ehos_contract/mix.exs", "line": "  @version \\"{version}\\"",
     "project": "ehos_contract"}
  ]
  ```

  changie reads the sentence as a template, as it reads its own formats: `{{` in it starts one.

  A line belongs to its project, not its file (T-40): one file may hold the lines of several
  projects, so that a release raises a package's requirement on a sibling it moves. A release
  writes the lines of the projects it moves, and leaves the others as they were:

  ```json
  {"path": "packages/ehos_contract_web/mix.exs", "line": "  @version \\"{version}\\"",
   "project": "ehos_contract_web"},
  {"path": "packages/ehos_contract_web/mix.exs",
   "line": "  @ehos_contract_requirement \\"~> {version}\\"", "project": "ehos_contract"}
  ```

  A release that writes a requirement line also moves the package whose file holds it, so
  that one version of a package has one content. The line names that package in
  `requirement_of`, and the component names `requirement_raised`, the sentence the package's
  section says, with `{required}` where the release lists the projects required at their new
  versions. In a file that holds the lines of several projects, every line of a project other
  than the file's own names it:

  ```json
  "requirement_raised": "Requires {required}, which this release moved.",
  "version_files": [
    {"path": "packages/ehos_contract_web/mix.exs",
     "line": "  @ehos_contract_requirement \\"~> {version}\\"",
     "project": "ehos_contract", "requirement_of": "ehos_contract_web"}
  ]
  ```

  A component that names no `tag_project` gives all its projects and files one version. In either,
  a component names each line of a file once.

  The file is data: it is read as JSON and checked here, and never evaluated.
  """

  alias EhosRelease.Config.Component

  @path ".github/ehos-release.json"
  @pin_kinds ~w(mix_lock workflows claude_settings json)

  defstruct components: %{}

  @typedoc "A repository's components, by name."
  @type t :: %__MODULE__{components: %{String.t() => Component.t()}}

  defmodule Component do
    @moduledoc "One component of `EhosRelease.Config`, as its fields say there."

    @enforce_keys [:name, :tag_prefix, :changie_projects, :changelogs, :version_files, :pins]
    defstruct @enforce_keys ++
                [tag_project: nil, tag_project_alone: nil, requirement_raised: nil]

    @typedoc """
    A file that carries the version, and the line that holds it, with `{version}`; in a component
    with a `tag_project`, also the project whose version it carries, and for a requirement, the
    project whose file holds it.
    """
    @type version_file ::
            %{path: String.t(), line: String.t()}
            | %{path: String.t(), line: String.t(), project: String.t()}
            | %{
                path: String.t(),
                line: String.t(),
                project: String.t(),
                requirement_of: String.t()
              }

    @typedoc "Where a component pins the three repositories, and how that file is read."
    @type pin_source :: %{kind: String.t(), path: String.t()}

    @typedoc "A component."
    @type t :: %__MODULE__{
            name: String.t(),
            tag_prefix: String.t(),
            changie_projects: [String.t()],
            changelogs: [String.t()],
            version_files: [version_file()],
            pins: [pin_source()],
            tag_project: String.t() | nil,
            tag_project_alone: String.t() | nil,
            requirement_raised: String.t() | nil
          }
  end

  @doc "Where in a repository the file is."
  @spec path() :: String.t()
  def path, do: @path

  @doc """
  Reads the configuration from its JSON text.

      iex> {:ok, config} = EhosRelease.Config.parse(~s({"components": {"a": {"tag_prefix": "a-v",
      ...>   "changie_projects": ["a"], "changelogs": ["CHANGELOG.md"],
      ...>   "version_files": [{"path": "Chart.yaml", "line": "version: {version}"}],
      ...>   "pins": [{"kind": "mix_lock", "path": "mix.lock"}]}}}))
      iex> config.components["a"].tag_prefix
      "a-v"

      iex> EhosRelease.Config.parse(~s({"components": {}}))
      {:error, ".github/ehos-release.json names no component"}
  """
  @spec parse(String.t()) :: {:ok, t()} | {:error, String.t()}
  def parse(json) do
    with {:ok, %{"components" => %{} = components}} <- decode(json),
         :ok <- some(components),
         {:ok, parsed} <- components(components) do
      {:ok, %__MODULE__{components: parsed}}
    else
      {:ok, _other} -> {:error, "#{@path} has no object `components`"}
      {:error, _reason} = error -> error
    end
  end

  @doc """
  The component named `name`, or a refusal that lists the ones there are.
  """
  @spec component(t(), String.t()) :: {:ok, Component.t()} | {:error, String.t()}
  def component(%__MODULE__{components: components}, name) do
    case Map.fetch(components, name) do
      {:ok, component} ->
        {:ok, component}

      :error ->
        {:error,
         "#{inspect(name)} is not a component of #{@path}: " <>
           Enum.join(Enum.sort(Map.keys(components)), ", ")}
    end
  end

  @doc "Every place any component pins the three repositories, each once."
  @spec pin_sources(t()) :: [Component.pin_source()]
  def pin_sources(%__MODULE__{components: components}) do
    components |> Map.values() |> Enum.flat_map(& &1.pins) |> Enum.uniq() |> Enum.sort()
  end

  defp decode(json) do
    case JSON.decode(json) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, _reason} -> {:error, "#{@path} is not valid JSON"}
    end
  end

  defp some(components) when map_size(components) == 0,
    do: {:error, "#{@path} names no component"}

  defp some(_components), do: :ok

  defp components(components) do
    components
    |> Enum.sort()
    |> Enum.reduce_while({:ok, %{}}, fn {name, fields}, {:ok, acc} ->
      case component_of(name, fields) do
        {:ok, component} -> {:cont, {:ok, Map.put(acc, name, component)}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp component_of(name, %{} = fields) do
    with :ok <- check(name =~ ~r/\A[a-z][a-z0-9_]*\z/, "#{inspect(name)} is not a component name"),
         {:ok, prefix} <- prefix(name, fields["tag_prefix"]),
         {:ok, projects} <- strings(name, "changie_projects", fields["changie_projects"]),
         {:ok, changelogs} <- paths(name, "changelogs", fields["changelogs"]),
         {:ok, tag_project, alone} <- tag_project(name, fields, projects),
         {:ok, version_files} <- version_files(name, fields["version_files"], tag_project),
         :ok <- projects_versioned(name, version_files, projects, tag_project),
         {:ok, raised} <- requirement_raised(name, fields["requirement_raised"], version_files),
         {:ok, pins} <- pins(name, fields["pins"]) do
      {:ok,
       %Component{
         name: name,
         tag_prefix: prefix,
         changie_projects: projects,
         changelogs: changelogs,
         version_files: version_files,
         pins: pins,
         tag_project: tag_project,
         tag_project_alone: alone,
         requirement_raised: raised
       }}
    end
  end

  defp component_of(name, _fields), do: {:error, "#{@path}: #{name} is not an object"}

  defp prefix(name, prefix) when is_binary(prefix) do
    check(prefix =~ ~r/\A[A-Za-z0-9_.-]*\z/, "#{@path}: #{name}'s tag_prefix is not a tag prefix")
    |> ok(prefix)
  end

  defp prefix(name, _prefix), do: {:error, "#{@path}: #{name} has no tag_prefix"}

  defp strings(name, field, [_ | _] = values) do
    check(Enum.all?(values, &is_binary/1), "#{@path}: #{name}'s #{field} holds a non-string")
    |> ok(values)
  end

  defp strings(name, field, _values),
    do: {:error, "#{@path}: #{name}'s #{field} is not a list of strings"}

  defp paths(name, field, values) do
    with {:ok, values} <- strings(name, field, values) do
      check(Enum.all?(values, &relative?/1), "#{@path}: #{name}'s #{field} leaves the repository")
      |> ok(values)
    end
  end

  defp tag_project(name, %{"tag_project" => project} = fields, projects) do
    alone = fields["tag_project_alone"]

    cond do
      project not in projects ->
        {:error, "#{@path}: #{name}'s tag_project is not one of its changie_projects"}

      not (is_binary(alone) and String.trim(alone) != "") ->
        {:error, "#{@path}: #{name} names a tag_project, and no sentence in tag_project_alone"}

      true ->
        {:ok, project, alone}
    end
  end

  defp tag_project(name, %{"tag_project_alone" => _alone}, _projects),
    do: {:error, "#{@path}: #{name} has tag_project_alone without a tag_project"}

  defp tag_project(_name, _fields, _projects), do: {:ok, nil, nil}

  defp version_files(name, [_ | _] = files, tag_project) do
    all(files, fn
      %{"path" => path, "line" => line} = file when is_binary(path) and is_binary(line) ->
        with :ok <- check(relative?(path), "#{@path}: #{name}'s #{path} leaves the repository"),
             :ok <-
               check(
                 one_version?(line),
                 "#{@path}: #{name}'s line for #{path} " <> "does not hold {version} exactly once"
               ),
             {:ok, read} <-
               version_file(name, %{path: path, line: line}, file["project"], tag_project) do
          requirement_of(read, name, file["requirement_of"])
        end

      _other ->
        {:error, "#{@path}: #{name}'s version_files need a path and a line each"}
    end)
  end

  defp version_files(name, _files, _tag_project),
    do: {:error, "#{@path}: #{name} has no version_files"}

  defp version_file(_name, file, nil, nil), do: {:ok, file}

  defp version_file(_name, file, project, tag_project)
       when is_binary(project) and is_binary(tag_project),
       do: {:ok, Map.put(file, :project, project)}

  defp version_file(name, file, _project, nil),
    do: {:error, "#{@path}: #{name}'s #{file.path} names a project, and #{name} no tag_project"}

  defp version_file(name, file, _project, _tag_project),
    do: {:error, "#{@path}: #{name}'s #{file.path} names no project"}

  # T-44: the project whose file holds a line of another project's version.
  defp requirement_of(file, _name, nil), do: {:ok, file}

  defp requirement_of(%{project: project} = file, _name, owner)
       when is_binary(owner) and owner != project,
       do: {:ok, Map.put(file, :requirement_of, owner)}

  defp requirement_of(%{project: _project} = file, name, _owner),
    do:
      {:error,
       "#{@path}: #{name}'s requirement_of for #{file.path} names no project other than the " <>
         "line's own"}

  defp requirement_of(file, name, _owner),
    do:
      {:error,
       "#{@path}: #{name}'s #{file.path} names requirement_of, and #{name} no tag_project, so " <>
         "its packages share one version"}

  defp requirement_raised(name, raised, files) do
    requirements? = Enum.any?(files, &Map.has_key?(&1, :requirement_of))

    cond do
      not requirements? and is_nil(raised) ->
        {:ok, nil}

      not requirements? ->
        {:error, "#{@path}: #{name} has requirement_raised without a line naming requirement_of"}

      is_binary(raised) and String.trim(raised) != "" ->
        {:ok, raised}

      true ->
        {:error, "#{@path}: #{name} names requirement_of, and no sentence in requirement_raised"}
    end
  end

  # T-38: each project has a line that carries its version. A file may hold the lines of
  # several projects (T-40), and each line once.
  defp projects_versioned(name, files, projects, tag_project) do
    twice = files |> Enum.frequencies_by(&{&1.path, &1.line}) |> Enum.filter(&(elem(&1, 1) > 1))

    case twice do
      [] -> projects_named(name, files, projects, tag_project)
      [{{path, _line}, _count} | _] -> {:error, "#{@path}: #{name} names a line of #{path} twice"}
    end
  end

  # T-44: in a file that holds the lines of several projects, the lines of one project, its own,
  # name no `requirement_of`, and every other line names that project.
  defp owned(name, files) do
    files
    |> Enum.group_by(& &1.path)
    |> Enum.sort()
    |> Enum.find_value(:ok, fn {path, lines} ->
      own =
        for line <- lines, not Map.has_key?(line, :requirement_of), uniq: true, do: line.project

      owners = for %{requirement_of: owner} <- lines, uniq: true, do: owner

      if not one_owner?(own, owners),
        do:
          {:error,
           "#{@path}: #{name}'s #{path} holds the lines of several projects: name the project " <>
             "whose file it is in requirement_of on each line of another project"}
    end)
  end

  defp one_owner?([], []), do: true
  defp one_owner?([], [_owner]), do: true
  defp one_owner?([], _owners), do: false
  defp one_owner?([own], owners), do: owners in [[], [own]]
  defp one_owner?(_own, _owners), do: false

  defp projects_named(_name, _files, _projects, nil), do: :ok

  defp projects_named(name, files, projects, _tag_project) do
    named = files |> Enum.map(& &1.project) |> Enum.uniq()
    owners = for %{requirement_of: owner} <- files, uniq: true, do: owner

    cond do
      owners -- projects != [] ->
        {:error,
         "#{@path}: #{name}'s requirement_of names projects outside its changie_projects: " <>
           Enum.join(Enum.sort(owners -- projects), ", ")}

      named -- projects != [] ->
        {:error,
         "#{@path}: #{name}'s version_files name projects outside its changie_projects: " <>
           Enum.join(Enum.sort(named -- projects), ", ")}

      projects -- named != [] ->
        {:error,
         "#{@path}: #{name} has no version file for " <> Enum.join(projects -- named, ", ")}

      true ->
        owned(name, files)
    end
  end

  defp pins(name, pins) when is_list(pins) do
    all(pins, fn
      %{"kind" => kind, "path" => path} when kind in @pin_kinds and is_binary(path) ->
        check(relative?(path), "#{@path}: #{name}'s #{path} leaves the repository")
        |> ok(%{kind: kind, path: path})

      _other ->
        {:error,
         "#{@path}: #{name}'s pins need a kind (#{Enum.join(@pin_kinds, ", ")}) and a path each"}
    end)
  end

  defp pins(name, _pins), do: {:error, "#{@path}: #{name}'s pins is not a list"}

  defp all(values, fun) do
    values
    |> Enum.reduce_while({:ok, []}, fn value, {:ok, acc} ->
      case fun.(value) do
        {:ok, read} -> {:cont, {:ok, [read | acc]}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, read} -> {:ok, Enum.reverse(read)}
      error -> error
    end
  end

  defp one_version?(line), do: length(String.split(line, "{version}")) == 2

  defp relative?(path) do
    path != "" and Path.type(path) == :relative and ".." not in Path.split(path)
  end

  defp check(true, _message), do: :ok
  defp check(false, message), do: {:error, message}

  defp ok(:ok, value), do: {:ok, value}
  defp ok(error, _value), do: error
end
