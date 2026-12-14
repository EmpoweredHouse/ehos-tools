defmodule EhosRelease.Merged do
  @moduledoc """
  The stage `merged` of the release workflow, in a job that holds no key (eh-os D-205, "A
  release", step 4; T-34): on the commit a push to `main` brings, it finds the release pull request
  merged there, and refuses unless an administrator merged it, it changed nothing but the
  release's files, each version line of a project it moves holds that project's version, no
  fragment of its component is left, a protected tag names every pin, no other workflow names the
  App's key, and its tag does not exist yet.

  In a component that names a `tag_project` (T-38), a project's version is the one its
  `.changes/<project>/X.Y.Z.md`, added by the pull request, names: the tag project's is the
  branch's, the version lines of a project released hold its version, and the lines of a project
  not released stay as they were, also in a file that holds the lines of several projects (T-40).

  It reads the pull request from GitHub itself, and decides nothing on another job's word. Every
  check runs before any refusal is answered. `opts` names the ways out: `:git` and `:github`.
  """

  alias EhosRelease.{
    ChangieConfig,
    Config,
    Fragment,
    PinCheck,
    Pins,
    Source,
    VersionFile,
    Workflows
  }

  @typedoc "The release `merged/4` found and checked."
  @type release :: %{
          component: String.t(),
          version: String.t(),
          tag: String.t(),
          pull_request: pos_integer()
        }

  # One part of a version, without a leading zero, captured and not.
  @part "(0|[1-9][0-9]*)"
  @digits "(?:0|[1-9][0-9]*)"

  @branch ~r/\Arelease\/([a-z][a-z0-9_]*)-(\d+\.\d+\.\d+)\z/

  @doc """
  Checks the release merged at `commit` of `repository`, whose checkout at that commit is in
  `dir`.
  """
  @spec merged(Path.t(), String.t(), String.t(), keyword()) ::
          {:ok, release()} | {:error, [String.t()]}
  def merged(dir, repository, commit, opts \\ []) do
    github = Keyword.get(opts, :github, EhosRelease.GitHubImpl)
    git = Keyword.get(opts, :git, EhosRelease.GitImpl)
    source = Source.checkout(dir)

    with :ok <- commit(commit),
         {:ok, pull} <- release_pull(github, repository, commit),
         {:ok, config} <- EhosRelease.config(source),
         {:ok, component} <- one(Config.component(config, pull.component)),
         {:ok, changie_config} <- EhosRelease.changie_config(source),
         :ok <- EhosRelease.consistent(component, changie_config) do
      {fragments, fragment_refusals} =
        Fragment.read(source, changie_config, component.changie_projects)

      {pins, pin_refusals} = Pins.read(source, component.pins)
      tag = component.tag_prefix <> pull.version

      {files, file_refusals} = pull_files(github, repository, pull, changie_config)
      released = released(files, pull, component, changie_config)
      moved = Map.new(released)
      {expected, version_refusals} = expected(released, moved, pull, component)
      release = %{pull: pull, changie_config: changie_config, released: released, moved: moved}

      refusals =
        admin(github, repository, pull) ++
          file_refusals ++
          version_refusals ++
          Enum.flat_map(files, &file(&1, release, component, expected)) ++
          Enum.flat_map(files, &removed(&1, release, github, repository, commit)) ++
          versions(source, component, expected) ++
          fragment_refusals ++
          left(fragments, component) ++
          pin_refusals ++
          PinCheck.tagged(pins, opts) ++
          Workflows.key_refusals(source, repository) ++ tag_free(git, repository, tag)

      case refusals do
        [] ->
          {:ok,
           %{
             component: component.name,
             version: pull.version,
             tag: tag,
             pull_request: pull.number
           }}

        refusals ->
          {:error, refusals}
      end
    end
  end

  defp commit(commit) do
    if commit =~ ~r/\A[0-9a-f]{40}\z/,
      do: :ok,
      else: {:error, ["#{inspect(commit)} is not a full commit"]}
  end

  # The pull requests of a commit come without `merged_by`, so the one that matches is read
  # again whole, and checked again on what that answer says.
  defp release_pull(github, repository, commit) do
    with {:ok, pulls} <- github.commit_pulls(repository, commit),
         {:ok, candidate} <-
           pulls |> Enum.find_value(&release(&1, repository, commit)) |> found(commit),
         {:ok, pull} <- github.pull(repository, candidate.number),
         {:ok, release} <- pull |> release(repository, commit) |> found(commit) do
      merged_by(release, pull)
    else
      {:error, reasons} when is_list(reasons) -> {:error, reasons}
      {:error, reason} -> {:error, [reason]}
    end
  end

  defp merged_by(release, %{"merged_by" => %{"login" => login}}) when is_binary(login),
    do: {:ok, Map.put(release, :merged_by, login)}

  defp merged_by(release, _pull),
    do: {:error, ["GitHub does not say who merged pull request #{release.number}"]}

  defp release(
         %{
           "number" => number,
           "merged_at" => merged_at,
           "merge_commit_sha" => commit,
           "base" => %{"ref" => "main"},
           "head" => %{"ref" => branch, "repo" => %{"full_name" => head_repository}}
         },
         repository,
         commit
       )
       when is_binary(merged_at) and is_binary(branch) and is_binary(head_repository) do
    with true <- String.downcase(head_repository) == String.downcase(repository),
         [_, component, version] <- Regex.run(@branch, branch) do
      %{number: number, component: component, version: version}
    else
      _other -> nil
    end
  end

  defp release(_pull, _repository, _commit), do: nil

  defp found(nil, commit),
    do:
      {:error,
       [
         "#{commit} is not the merge commit of a release pull request, " <>
           "release/<component>-X.Y.Z of this repository merged into main"
       ]}

  defp found(pull, _commit), do: {:ok, pull}

  # D-205: the people the tag ruleset admits; a role that cannot be read is a refusal.
  defp admin(github, repository, pull) do
    case github.permission(repository, pull.merged_by) do
      {:ok, "admin"} ->
        []

      {:ok, role} ->
        ["#{pull.merged_by} merged pull request #{pull.number} with the role #{role}, not admin"]

      {:error, reason} ->
        ["the role of #{pull.merged_by}, who merged pull request #{pull.number}: #{reason}"]
    end
  end

  defp pull_files(github, repository, pull, changie_config) do
    case github.pull_files(repository, pull.number) do
      {:ok, files} -> {Enum.flat_map(files, &unrenamed(&1, changie_config.changes_dir)), []}
      {:error, reason} -> {[], [reason]}
    end
  end

  # GitHub finds renames itself, and lists notes that read like the fragment the release removes
  # as that fragment renamed. Under the changes directory, a rename is the removal and the addition
  # it stands for, as the open stage reads its patch; any other rename is left to be refused.
  defp unrenamed(
         %{"status" => "renamed", "filename" => name, "previous_filename" => previous} = file,
         changes_dir
       )
       when is_binary(name) and is_binary(previous) do
    if Enum.all?([name, previous], &String.starts_with?(&1, changes_dir <> "/")),
      do: [
        %{"filename" => previous, "status" => "removed", "patch" => ""},
        %{file | "status" => "added"} |> Map.delete("previous_filename")
      ],
      else: [file]
  end

  defp unrenamed(file, _changes_dir), do: [file]

  # The notes of each project the release moves, with the version it moves to (T-38): in a
  # component of one version, each of its projects at the branch's; in one with a tag project,
  # each of its projects whose notes the pull request adds, at their version.
  defp released(_files, pull, %{tag_project: nil} = component, _changie_config),
    do: Enum.map(component.changie_projects, &{&1, pull.version})

  defp released(files, _pull, component, changie_config) do
    notes = notes(changie_config)

    for %{"filename" => name, "status" => "added"} <- files,
        [_, project, version] <- [Regex.run(notes, name)],
        project in component.changie_projects,
        do: {project, version}
  end

  # The version each version line must hold, by its path and line (T-40): the branch's in a
  # component of one version; in one with a tag project, its project's, from the notes the pull
  # request adds. A line of a project the release does not move has none.
  defp expected(_released, _moved, pull, %{tag_project: nil} = component),
    do: {Map.new(component.version_files, &{{&1.path, &1.line}, pull.version}), []}

  defp expected(released, moved, pull, component) do
    twice = for {project, [_, _ | _]} <- Enum.group_by(released, &elem(&1, 0)), do: project

    refusals =
      Enum.map(
        twice,
        &"pull request #{pull.number} adds notes of #{&1} at more than one version"
      ) ++
        if moved[component.tag_project] == pull.version,
          do: [],
          else: [
            "pull request #{pull.number} adds no notes of #{component.tag_project} " <>
              "#{pull.version}, the version of its branch"
          ]

    expected =
      for %{path: path, line: line, project: project} <- component.version_files,
          Map.has_key?(moved, project),
          into: %{},
          do: {{path, line}, moved[project]}

    {expected, refusals}
  end

  defp notes(changie_config) do
    Regex.compile!(
      "\\A" <>
        Regex.escape(changie_config.changes_dir) <>
        "/([^/]+)/(#{@digits}\\.#{@digits}\\.#{@digits})\\.md\\z"
    )
  end

  # A changelog is written, a version file changed on the version lines of the projects the
  # release moves alone, and under `.changes/` the fragments of those projects removed and their
  # notes added (ehos-tools#1614).
  defp file(%{"filename" => name, "status" => status} = file, release, component, expected) do
    %{pull: pull, changie_config: changie_config} = release
    lines = for %{path: ^name, line: line} <- component.version_files, do: line

    cond do
      status not in ["added", "modified", "removed"] ->
        ["pull request #{pull.number} has #{name} #{status}, which a release never does"]

      lines != [] ->
        moved =
          for line <- lines,
              {:ok, version} <- [Map.fetch(expected, {name, line})],
              do: {line, version}

        version_file(file, name, moved, pull)

      name in component.changelogs and status != "removed" ->
        []

      String.starts_with?(name, changie_config.changes_dir <> "/") ->
        change(name, status, release)

      true ->
        ["pull request #{pull.number} changes #{name}, which is not a file of the release"]
    end
  end

  defp file(_file, %{pull: pull}, _component, _expected),
    do: ["pull request #{pull.number} lists a file without a name or a status"]

  defp change(name, status, %{pull: pull} = release) do
    if change?(name, status, release),
      do: [],
      else: [
        "pull request #{pull.number} has #{name} #{status}, which is no fragment the release " <>
          "removes or notes it adds"
      ]
  end

  defp change?(name, "added", %{changie_config: changie_config, released: released}) do
    case Regex.run(notes(changie_config), name) do
      [_, project, version] -> {project, version} in released
      nil -> false
    end
  end

  defp change?(name, "removed", release), do: fragment_of_moved?(name, release)
  defp change?(_name, _status, _release), do: false

  defp fragment_of_moved?(name, %{changie_config: changie_config, moved: moved}) do
    Path.dirname(name) == ChangieConfig.unreleased(changie_config) and
      Path.extname(name) == ".yaml" and
      Map.has_key?(moved, Fragment.project(name, changie_config))
  end

  # A removed fragment is gone from the merge commit, and its name may lie: main held it before
  # the merge, so the commit's first parent says whose it is (ehos-tools#1614).
  defp removed(%{"filename" => name, "status" => "removed"}, release, github, repository, commit) do
    if fragment_of_moved?(name, release),
      do: removed_project(github.contents(repository, name, commit <> "^1"), name, release),
      else: []
  end

  defp removed(_file, _release, _github, _repository, _commit), do: []

  defp removed_project({:ok, text}, name, release),
    do: removed_fragment(Fragment.parse(name, text), release)

  defp removed_project({:error, reason}, _name, _release), do: [reason]

  # Only a fragment whose name gives a project the release moves is read here, so a text that
  # names the same project is one the release moves.
  defp removed_fragment({:ok, %Fragment{file: file, project: project}}, %{pull: pull} = release) do
    named = Fragment.project(file, release.changie_config)

    if named == project,
      do: [],
      else: [
        "pull request #{pull.number} removes #{file}, a fragment of #{project}, and " <>
          "#{Fragment.misnamed(named)}. A release reads the project of a fragment from its " <>
          "name. Revert the release pull request. Make the fragment again with changie new, " <>
          "then start a new release."
      ]
  end

  defp removed_fragment({:error, reason}, _release), do: [reason]

  defp version_file(_file, path, [], pull),
    do: [
      "pull request #{pull.number} changes #{path}, the version file of a project it does not " <>
        "release"
    ]

  defp version_file(file, path, moved, pull), do: version_change(file, path, moved, pull)

  # The lines that hold the versions of the projects the release moves, each once, and no other:
  # a release cannot add a dependency to a `mix.exs` (T-34), nor change the line of a project it
  # leaves out (T-40). eh-os's `Chart.yaml` has two, `version` and `appVersion`; ehos_contract's
  # dashboard holds its own `@version` and its requirements on the engine and the graph.
  defp version_change(file, path, moved, pull) do
    patch = file |> Map.get("patch", "") |> to_string() |> String.split("\n")
    removed = for "-" <> text <- patch, do: text
    added = for "+" <> text <- patch, do: text
    wanted = Enum.map(moved, fn {line, version} -> String.replace(line, "{version}", version) end)

    if file["status"] == "modified" and length(removed) == length(moved) and
         Enum.sort(added) == Enum.sort(wanted),
       do: rises(path, removed, moved, pull),
       else: ["pull request #{pull.number} changes #{path} beyond its version lines"]
  end

  # Each removed line held a version below its line's new one: a release never moves a version
  # back or leaves it where it was, whatever the patch says a project's version is (T-38).
  defp rises(path, removed, moved, pull) do
    removed
    |> Enum.map(&held(&1, moved))
    |> Enum.uniq()
    |> Enum.flat_map(fn
      {nil, nil} ->
        [
          "pull request #{pull.number} removes a line of #{path} that is no version line of a " <>
            "project it releases"
        ]

      {old, version} ->
        if above?(version, old),
          do: [],
          else: [
            "pull request #{pull.number} moves #{path} from #{old} to #{version}, which is not " <>
              "above it"
          ]
    end)
  end

  # The version a removed line held, beside its line's new one; neither when no line of a
  # project the release moves reads it.
  defp held(text, moved) do
    Enum.find_value(moved, {nil, nil}, fn {line, version} ->
      if old = old_version(text, line), do: {old, version}
    end)
  end

  defp old_version(text, line) do
    case VersionFile.version(text, line) do
      {:ok, old} -> old
      {:error, _reason} -> nil
    end
  end

  # As the shell checks of the stages open and tag read it: X.Y.Z without leading zeros, compared part
  # by part, an old version with a pre-release (`-dev`) below its own X.Y.Z, and any other line
  # not above.
  defp above?(version, old) do
    with [_, a, b, c] <- Regex.run(~r/\A#{@part}\.#{@part}\.#{@part}\z/, version),
         [_, x, y, z, rest] <-
           Regex.run(~r/\A#{@part}\.#{@part}\.#{@part}([0-9A-Za-z.+-]*)\z/, old || "") do
      new = Enum.map([a, b, c], &String.to_integer/1)
      old = Enum.map([x, y, z], &String.to_integer/1)
      new > old or (new == old and String.starts_with?(rest, "-"))
    else
      _other -> false
    end
  end

  defp versions(source, component, expected) do
    component.version_files
    |> Enum.filter(&Map.has_key?(expected, {&1.path, &1.line}))
    |> Enum.flat_map(fn %{path: path, line: line} ->
      version = expected[{path, line}]

      with {:ok, contents} <- Source.read(source, path),
           {:ok, ^version} <- VersionFile.version(contents, line) do
        []
      else
        {:ok, other} -> ["#{path} holds #{other}, not #{version}"]
        :missing -> ["#{path} is missing"]
        {:error, reason} -> ["#{path}: #{reason}"]
      end
    end)
  end

  defp left([], _component), do: []

  defp left(fragments, component) do
    files = Enum.map_join(fragments, ", ", & &1.file)

    [
      "fragments of #{component.name} are left on the merge commit, merged after the release " <>
        "was opened: #{files}"
    ]
  end

  defp tag_free(git, repository, tag) do
    case git.tags(repository) do
      {:ok, %{^tag => _commit}} -> ["the tag #{tag} exists already"]
      {:ok, _tags} -> []
      {:error, reason} -> [reason]
    end
  end

  defp one({:ok, value}), do: {:ok, value}
  defp one({:error, reason}), do: {:error, [reason]}
end
