defmodule EhosRelease.Open do
  @moduledoc """
  The stage `open` of the release workflow, in the job that holds no key (eh-os D-205, "A
  release", step 1; T-34): for one component of the checkout, it collects the fragments, checks the
  pins and the workflows, computes the version, and makes the release's change in the checkout,
  which it answers as a patch, with the pull request's description.

  The checks of the fragments, the pins, the workflows and the tags run before any refusal is
  answered, so one run names all that is wrong with them; what follows from the version chosen,
  the requirement lines and the header files, is checked after it. Nothing is changed in the
  checkout until every check has passed.

  A component that names a `tag_project` (T-38) releases each project with fragments at its own
  version, and the tag project always: at the version the input names, otherwise at its floor,
  or, when it has no fragment, a patch above its latest release, with the component's
  `tag_project_alone` sentence as its section. A release that writes a project's requirement in
  another project's file moves that project too, by the step the requirement moved, with
  the component's `requirement_raised` sentence first in its section.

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
    {alone, alone_refusals} = alone(source.dir, component, floors, changie)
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
         {:ok, version} <- one(Version.choose(tag_floors, input, highest, why)),
         {:ok, held} <- held(source, component),
         {:ok, versions} <-
           follow(source.dir, component, held, versions(component, floors, version), changie),
         texts = texts(component, alone, held, versions),
         :ok <- refused(headers(source.dir, changie_config, texts)) do
      {:ok,
       %{
         version: version,
         # Elixir's Version, which compares; the alias is EhosRelease.Version.
         floor: Enum.max(tag_floors, Elixir.Version),
         why: why,
         highest: highest,
         versions: versions,
         texts:
           Map.new(texts, fn {project, text} ->
             {project, {header(changie_config, project), text}}
           end),
         fragments: fragments
       }}
    end
  end

  # T-44: the version each requirement line holds before the release, by its path and line.
  defp held(source, component) do
    {held, refusals} =
      for %{requirement_of: _owner, path: path, line: line} <- component.version_files,
          reduce: {%{}, []} do
        {held, refusals} ->
          case version_of(source.dir, path, line) do
            {:ok, version} -> {Map.put(held, {path, line}, version), refusals}
            {:error, reason} -> {held, [reason | refusals]}
          end
      end

    with :ok <- refused(Enum.reverse(refusals)), do: {:ok, held}
  end

  defp version_of(dir, path, line) do
    with {:ok, contents} <- read(dir, path),
         {:ok, version} <- VersionFile.version(contents, line) do
      {:ok, version}
    else
      {:error, reason} -> {:error, "#{path}: #{reason}"}
    end
  end

  # T-44: a release that writes a requirement line moves the project whose file holds it, by the
  # step the requirement moved, until no line it writes is in the file of a project it leaves. The
  # tag project's version is chosen first, so a requirement that needs more of it is refused.
  defp follow(dir, component, held, versions, changie, latest \\ %{}) do
    moves = moves(component, held, versions)

    with {:ok, latest} <- latest(dir, moves, latest, versions, changie) do
      moves
      |> Enum.reject(&(latest[&1.owner] == :unreleased))
      |> Enum.map(&Map.put(&1, :needed, Version.follow(latest[&1.owner], &1.old, &1.new)))
      |> Enum.reject(&at_least?(versions[&1.owner], &1.needed))
      |> Enum.split_with(&(&1.owner == component.tag_project))
      |> next_round(dir, component, held, versions, changie, latest)
    end
  end

  # Done when no owner needs more; another round when one did, since a moved owner can raise the
  # lines that require it; refused when the tag project needs more than its chosen version.
  defp next_round({[], []}, _dir, _component, _held, versions, _changie, _latest),
    do: {:ok, versions}

  defp next_round({[], raised}, dir, component, held, versions, changie, latest),
    do: follow(dir, component, held, raise_owners(raised, versions), changie, latest)

  defp next_round({tag, _raised}, _dir, _component, _held, _versions, _changie, _latest),
    do: {:error, Enum.map(tag, &tag_needs/1)}

  # Each project whose version is below what a requirement needs takes that version; the
  # release then follows the lines that require it in turn.
  defp raise_owners(raised, versions) do
    Enum.reduce(raised, versions, fn move, acc ->
      Map.update(acc, move.owner, move.needed, &Enum.max([&1, move.needed], Elixir.Version))
    end)
  end

  # Each requirement line of a project the release moves. A line that holds the new version
  # already, edited by hand, still moves its owner, by a patch: the owner requires a project this
  # release moves, and `Merged` refuses a release that moves a project and not the owner of its
  # line.
  defp moves(component, held, versions) do
    for %{requirement_of: owner, project: project, path: path, line: line} <-
          component.version_files,
        {:ok, new} <- [Map.fetch(versions, project)],
        do: %{owner: owner, project: project, path: path, old: held[{path, line}], new: new}
  end

  # The latest release of each owner. One the release moves already, with no release yet, is
  # `:unreleased`: its fragments give its first version, and no requirement needs more of it. One
  # with neither a release nor fragments has no version to take.
  defp latest(dir, moves, known, versions, changie) do
    moves
    |> Enum.uniq_by(& &1.owner)
    |> Enum.reject(&Map.has_key?(known, &1.owner))
    |> Enum.reduce_while({:ok, known}, fn move, {:ok, acc} ->
      case {changie.latest(dir, move.owner), Map.has_key?(versions, move.owner)} do
        {{:ok, version}, _moved} -> {:cont, {:ok, Map.put(acc, move.owner, version)}}
        {:none, true} -> {:cont, {:ok, Map.put(acc, move.owner, :unreleased)}}
        {:none, false} -> {:halt, {:error, [unreleased(move)]}}
        {{:error, reason}, _moved} -> {:halt, {:error, [reason]}}
      end
    end)
  end

  defp unreleased(move) do
    "#{move.path} requires #{move.project} #{move.new}, and #{move.owner} has no release and no " <>
      "fragment to give it a version; add a fragment of #{move.owner}"
  end

  defp at_least?(nil, _needed), do: false
  defp at_least?(version, needed), do: Elixir.Version.compare(version, needed) != :lt

  defp tag_needs(move) do
    "#{move.path} requires #{move.project} #{move.new}, which needs #{move.owner} at " <>
      "#{move.needed} at least; give that version as the input"
  end

  # The sentence that comes first in a project's section: the tag project's when it has no
  # fragment (T-38), and the requirements the release raised in a project's file (T-44).
  defp texts(component, alone, held, versions) do
    required =
      component
      |> moves(held, versions)
      |> Enum.group_by(& &1.owner, &"#{&1.project} #{&1.new}")
      |> Map.new(fn {owner, required} ->
        {owner, requirement_sentence(component, required)}
      end)

    case alone do
      nil ->
        required

      _alone ->
        tag = component.tag_project
        others = Map.delete(versions, tag)

        Map.update(
          required,
          tag,
          sentence(component, others),
          &(sentence(component, others) <> "\n" <> &1)
        )
    end
  end

  defp requirement_sentence(component, required) do
    listed = required |> Enum.uniq() |> Enum.sort() |> and_list()
    String.replace(component.requirement_raised, "{required}", listed) <> "\n"
  end

  defp header(changie_config, project),
    do: Path.join(ChangieConfig.unreleased(changie_config), "ehos-release-#{project}.md")

  # The header file a section's sentence goes through must not exist yet.
  defp headers(dir, changie_config, texts) do
    for project <- texts |> Map.keys() |> Enum.sort(),
        header = header(changie_config, project),
        File.lstat(Path.join(dir, header)) != {:error, :enoent},
        do: "#{header} exists, where the release writes the section of #{project}"
  end

  defp why(_component, nil), do: "the floor its fragments give"
  defp why(component, _alone), do: "a patch above the latest release of #{component.tag_project}"

  # A component of one version lists none: its pull request names the one.
  defp listed(%{tag_project: nil}, _versions), do: []
  defp listed(_component, versions), do: Enum.sort(versions)

  # The floors the tag's version is chosen from: every project's in a component of one version,
  # the tag project's alone in one that names it (T-38).
  defp tag_floors(%{tag_project: nil}, floors, _alone), do: Map.values(floors)
  defp tag_floors(%{tag_project: tag}, %{} = floors, nil), do: [Map.fetch!(floors, tag)]
  defp tag_floors(_component, _floors, alone), do: [alone.floor]

  defp versions(%{tag_project: nil}, floors, version),
    do: Map.new(floors, fn {project, _floor} -> {project, version} end)

  defp versions(%{tag_project: tag}, floors, version), do: Map.put(floors, tag, version)

  # The tag project of a component that names one, when it has no fragment: a patch above its
  # latest release.
  defp alone(_dir, %{tag_project: nil}, _floors, _changie), do: {nil, []}

  defp alone(dir, %{tag_project: tag}, floors, changie) when not is_map_key(floors, tag) do
    case changie.latest(dir, tag) do
      {:ok, latest} -> {%{floor: Version.patch(latest)}, []}
      :none -> {nil, ["#{tag} has no release, which changie latest reads as 0.0.0"]}
      {:error, reason} -> {nil, [reason]}
    end
  end

  defp alone(_dir, _component, _floors, _changie), do: {nil, []}

  defp sentence(component, versions) do
    released =
      versions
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
    with :ok <- each(Enum.sort(plan.versions), &batch(dir, plan, &1, changie)),
         :ok <- changie.merge(dir) do
      component.version_files
      |> Enum.flat_map(&with_version(&1, component, plan.versions))
      |> each(fn {file, version} -> write_version(dir, file, version) end)
    end
    |> refused_one()
  end

  defp batch(dir, plan, {project, version}, changie) do
    case Map.fetch(plan.texts, project) do
      {:ok, {header, text}} -> changie.batch_with_text(dir, project, version, header, text)
      :error -> changie.batch(dir, project, version)
    end
  end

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
