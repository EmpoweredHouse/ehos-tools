defmodule EhosRelease.Open do
  @moduledoc """
  The stage `open` of the release workflow, in the job that holds no key (eh-os D-205, "A
  release", step 1; T-34): for one component of the checkout, it collects the fragments, checks the
  pins and the workflows, computes the version, and makes the release's change in the checkout,
  which it answers as a patch, with the pull request's description.

  Every check runs before any refusal is answered, so one run names all that is wrong. Nothing is
  changed in the checkout until every check has passed.

  A component that names a `tag_project` (T-36) releases each project with fragments at its own
  version, and the tag project always: at the version the input names, otherwise at its floor,
  or, when it has no fragment, a patch above its latest release, with the component's
  `tag_project_alone` sentence as its section.

  `opts` names the ways out: `:git`, `:github` and `:changie`.
  """

  alias EhosRelease.{
    ChangieConfig,
    Config,
    Description,
    Fragment,
    PinCheck,
    Pins,
    Source,
    Version,
    VersionFile,
    Workflows
  }

  @typedoc "The release `open/5` prepared."
  @type release :: %{
          component: String.t(),
          version: String.t(),
          tag: String.t(),
          branch: String.t(),
          patch: binary(),
          description: String.t()
        }

  @doc """
  Prepares the release of `component` from the checkout in `dir` of `repository`, at the version
  `input` when it is given, otherwise at the floor its fragments give.
  """
  @spec open(Path.t(), String.t(), String.t(), String.t() | nil, keyword()) ::
          {:ok, release()} | {:error, [String.t()]}
  def open(dir, repository, component, input, opts \\ []) do
    git = Keyword.get(opts, :git, EhosRelease.GitImpl)
    changie = Keyword.get(opts, :changie, EhosRelease.ChangieImpl)
    source = Source.checkout(dir)

    with {:ok, config} <- EhosRelease.config(source),
         {:ok, component} <- one(Config.component(config, component)),
         {:ok, changie_config} <- EhosRelease.changie_config(source),
         :ok <- EhosRelease.consistent(component, changie_config),
         {:ok, plan} <- plan(source, repository, component, changie_config, input, opts),
         :ok <- apply_plan(dir, component, plan, changie),
         {:ok, patch} <- one(git.patch(dir)),
         {:ok, notes} <- notes(source, changie_config, plan) do
      issues = issues(plan.fragments, Keyword.get(opts, :github, EhosRelease.GitHubImpl))
      tag = component.tag_prefix <> plan.version

      {:ok,
       %{
         component: component.name,
         version: plan.version,
         tag: tag,
         branch: "release/#{component.name}-#{plan.version}",
         patch: patch,
         description:
           Description.write(%{
             component: component.name,
             version: plan.version,
             tag: tag,
             floor: plan.floor,
             floor_source: plan.why,
             highest: plan.highest,
             projects: listed(component, plan.versions),
             notes: notes,
             issues: issues
           })
       }}
    end
  end

  defp plan(source, repository, component, changie_config, input, opts) do
    git = Keyword.get(opts, :git, EhosRelease.GitImpl)
    changie = Keyword.get(opts, :changie, EhosRelease.ChangieImpl)

    {fragments, fragment_refusals} =
      Fragment.read(source, changie_config, component.changie_projects)

    {pins, pin_refusals} = Pins.read(source, component.pins)
    {floors, floor_refusals} = floors(source.dir, component, changie)
    {alone, alone_refusals} = alone(source.dir, component, changie_config, floors, changie)
    {highest, tag_refusals} = highest(git, repository, component.tag_prefix)

    refusals =
      links(source.dir, component, changie_config) ++
        fragment_refusals ++
        none_left(fragments, floors, component) ++
        pin_refusals ++
        PinCheck.tagged(pins, opts) ++
        Workflows.key_refusals(source, repository) ++
        floor_refusals ++ alone_refusals ++ tag_refusals

    with :ok <- refused(refusals),
         tag_floors = tag_floors(component, floors, alone),
         why = why(component, alone),
         {:ok, version} <- one(Version.choose(tag_floors, input, highest, why)) do
      {:ok,
       %{
         version: version,
         # Elixir's Version, which compares; the alias is EhosRelease.Version.
         floor: Enum.max(tag_floors, Elixir.Version),
         why: why,
         highest: highest,
         versions: versions(component, floors, version),
         alone: alone && Map.put(alone, :text, sentence(component, floors)),
         fragments: fragments
       }}
    end
  end

  defp why(_component, nil), do: "the floor its fragments give"
  defp why(component, _alone), do: "a patch above the latest release of #{component.tag_project}"

  # A component of one version lists none: its pull request names the one.
  defp listed(%{tag_project: nil}, _versions), do: []
  defp listed(_component, versions), do: Enum.sort(versions)

  # The floors the tag's version is chosen from: every project's in a component of one version,
  # the tag project's alone in one that names it (T-36).
  defp tag_floors(%{tag_project: nil}, floors, _alone), do: Map.values(floors)
  defp tag_floors(%{tag_project: tag}, %{} = floors, nil), do: [Map.fetch!(floors, tag)]
  defp tag_floors(_component, _floors, alone), do: [alone.floor]

  defp versions(%{tag_project: nil}, floors, version),
    do: Map.new(floors, fn {project, _floor} -> {project, version} end)

  defp versions(%{tag_project: tag}, floors, version), do: Map.put(floors, tag, version)

  # The tag project of a component that names one, when it has no fragment: a patch above its
  # latest release, and the header file its sentence goes through, which must not exist yet.
  defp alone(_dir, %{tag_project: nil}, _changie_config, _floors, _changie), do: {nil, []}

  defp alone(dir, %{tag_project: tag}, changie_config, floors, changie)
       when not is_map_key(floors, tag) do
    header = Path.join(ChangieConfig.unreleased(changie_config), "ehos-release-#{tag}.md")

    case {changie.latest(dir, tag), File.lstat(Path.join(dir, header))} do
      {{:ok, latest}, {:error, :enoent}} ->
        {%{floor: Version.patch(latest), header: header}, []}

      {{:ok, _latest}, _exists} ->
        {nil, ["#{header} exists, where the release writes the section of #{tag}"]}

      {{:error, reason}, _header} ->
        {nil, [reason]}
    end
  end

  defp alone(_dir, _component, _changie_config, _floors, _changie), do: {nil, []}

  defp sentence(component, floors) do
    released =
      floors
      |> Enum.sort()
      |> Enum.map(fn {project, version} -> "#{project} #{version}" end)
      |> and_list()

    String.replace(component.tag_project_alone, "{released}", released) <> "\n"
  end

  defp and_list([one]), do: one
  defp and_list(many), do: Enum.join(Enum.drop(many, -1), ", ") <> " and " <> List.last(many)

  # changie and the version files are written in the checkout, and a symbolic link the caller
  # committed on the way would send the write outside it, where no patch shows it.
  # changie merge writes every project's changelog, and batch deletes in the fragments'
  # directory, not only the component's.
  defp links(dir, component, changie_config) do
    changie_dirs =
      [ChangieConfig.unreleased(changie_config)] ++
        Enum.map(Map.keys(changie_config.projects), &Path.join(changie_config.changes_dir, &1))

    (Enum.map(component.version_files, & &1.path) ++
       Map.values(changie_config.projects) ++ changie_dirs)
    |> Enum.flat_map(&prefixes/1)
    |> Enum.uniq()
    |> Enum.filter(&match?({:ok, %File.Stat{type: :symlink}}, File.lstat(Path.join(dir, &1))))
    |> Enum.map(&"#{&1} is a symbolic link, which a release does not write through")
  end

  defp prefixes(path) do
    path |> Path.split() |> Enum.scan(&Path.join(&2, &1))
  end

  defp none_left([], _floors, component),
    do: ["#{component.name} has no changelog fragment, so there is nothing to release"]

  defp none_left(_fragments, floors, component) when map_size(floors) == 0,
    do: ["changie gives no next version of #{Enum.join(component.changie_projects, ", ")}"]

  defp none_left(_fragments, _floors, _component), do: []

  # The floor of each project that has fragments; a project with none is not released.
  defp floors(dir, component, changie) do
    component.changie_projects
    |> Enum.map(&{&1, changie.next(dir, &1)})
    |> Enum.reduce({%{}, []}, fn
      {project, {:ok, version}}, {floors, refusals} ->
        {Map.put(floors, project, version), refusals}

      {_project, :none}, acc ->
        acc

      {_project, {:error, reason}}, {floors, refusals} ->
        {floors, [reason | refusals]}
    end)
    |> then(fn {floors, refusals} -> {floors, Enum.reverse(refusals)} end)
  end

  defp highest(git, repository, prefix) do
    case git.tags(repository) do
      {:ok, tags} -> {Version.highest(Map.keys(tags), prefix), []}
      {:error, reason} -> {nil, [reason]}
    end
  end

  defp apply_plan(dir, component, plan, changie) do
    with :ok <- each(Enum.sort(plan.versions), &batch(dir, component, plan, &1, changie)),
         :ok <- changie.merge(dir) do
      component.version_files
      |> Enum.flat_map(&with_version(&1, component, plan.versions))
      |> each(fn {file, version} -> write_version(dir, file, version) end)
    end
    |> refused_one()
  end

  defp batch(dir, %{tag_project: tag}, %{alone: %{} = alone}, {tag, version}, changie),
    do: changie.batch_alone(dir, tag, version, alone.header, alone.text)

  defp batch(dir, _component, _plan, {project, version}, changie),
    do: changie.batch(dir, project, version)

  # A component of one version writes every file with it; one with a tag project writes the
  # files of the projects it releases, each with its project's version.
  defp with_version(file, %{tag_project: nil}, versions),
    do: [{file, versions |> Map.values() |> hd()}]

  defp with_version(%{project: project} = file, _component, versions) do
    case Map.fetch(versions, project) do
      {:ok, version} -> [{file, version}]
      :error -> []
    end
  end

  defp write_version(dir, %{path: path, line: line}, version) do
    file = Path.join(dir, path)

    with {:ok, contents} <- read(dir, path),
         {:ok, changed} <- VersionFile.replace(contents, line, version),
         :ok <- write(file, changed) do
      :ok
    else
      {:error, reason} -> {:error, "#{path}: #{reason}"}
    end
  end

  defp write(file, contents) do
    case File.write(file, contents) do
      :ok -> :ok
      {:error, _reason} -> {:error, "it could not be written"}
    end
  end

  # Through Source, which refuses what is not a regular file and what is larger than 1 MiB.
  defp read(dir, path) do
    case Source.read(Source.checkout(dir), path) do
      {:ok, contents} -> {:ok, contents}
      :missing -> {:error, "it is missing"}
      {:error, _reason} -> {:error, "it could not be read"}
    end
  end

  defp notes(source, changie_config, plan) do
    plan.versions
    |> Enum.sort()
    |> Enum.reduce_while({:ok, []}, fn {project, version}, {:ok, acc} ->
      path = Path.join([changie_config.changes_dir, project, "#{version}.md"])

      case Source.read(source, path) do
        {:ok, text} -> {:cont, {:ok, [{changie_config.projects[project], text} | acc]}}
        _missing -> {:halt, {:error, ["changie wrote no notes in #{path}"]}}
      end
    end)
    |> then(fn
      {:ok, notes} -> {:ok, Enum.reverse(notes)}
      error -> error
    end)
  end

  defp issues(fragments, github) do
    fragments
    |> Enum.map(& &1.issue)
    |> Enum.uniq()
    |> Enum.map(fn issue ->
      {repository, number} = Fragment.issue(issue)

      case github.issue_state(repository, number) do
        {:ok, state} -> {issue, state}
        {:error, _reason} -> {issue, :unknown}
      end
    end)
  end

  defp each(values, fun) do
    Enum.reduce_while(values, :ok, fn value, :ok ->
      case fun.(value) do
        :ok -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp refused([]), do: :ok
  defp refused(refusals), do: {:error, refusals}

  defp refused_one(:ok), do: :ok
  defp refused_one({:error, reason}), do: {:error, [reason]}

  defp one({:ok, value}), do: {:ok, value}
  defp one({:error, reason}), do: {:error, [reason]}
end
