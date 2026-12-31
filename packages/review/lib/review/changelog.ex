defmodule Review.Changelog do
  @moduledoc """
  Checks that a change leaves every released version's notes as they were, unless the change is
  that package's release (ehos-tools#585).

  A pull request's changelog line is a changie fragment in `.changes/unreleased/`, and only a
  release writes a package's `CHANGELOG.md` from them (eh-os D-205, T-34). Each section of the
  file is a release's notes, published with its tag, and `.changes/<package>/X.Y.Z.md` is the
  same section, which changie writes the file from. A change that edits either describes a
  version as something it was not. So the `changelog` workflow checks what merging a pull request
  makes against the base it merges onto, and each commit a push to `main` adds against the one
  before it.

  A release's own pull request adds `## [X.Y.Z] - YYYY-MM-DD` and sets `X.Y.Z` in the package's
  `mix.exs`. When `X.Y.Z` is above every version the changelog has released, the released
  sections may gain that one section at their top, and nothing else. Above the released sections
  is the header alone: a section there, such as `## [Unreleased]`, is no release's.

  A release merged and not tagged published nothing, and its revert may remove what it added:
  the section at the top of the changelog and its `.changes/<package>/X.Y.Z.md`, with `X.Y.Z`
  in `mix.exs` set back to the version of the section below, and at least one fragment of the
  package added back, as `git revert` does. It passes only while the tag of
  `X.Y.Z`, by the tag prefix `.github/ehos-release.json` gives the changelog, does not exist.
  Any other change that means to edit released notes, a repair among them, fails: it is merged
  over the failure, with the reason in its description.
  """

  @changelog ~r{\Apackages/([^/]+)/CHANGELOG\.md\z}
  @released_file ~r{\A\.changes/([^/]+)/[^/]+\.md\z}
  @config ".github/ehos-release.json"

  @doc """
  Checks each commit on the first-parent line from `from`, exclusive, to `to`, in the git
  repository `dir` is in, against its first parent: every `packages/*/CHANGELOG.md` and
  `.changes/<package>/*.md` it changes. A pull request's merge commit is one such commit; a push
  to `main` is one for each pull request it merges, so each is judged alone.

  Returns `:ok`, or one message for each changelog whose released sections a commit changes.
  Raises when git fails, and, for a commit that reverts a release, when the checkout has no tag
  or the first parent's `.github/ehos-release.json` is not JSON. `:git` replaces
  `Review.GitImpl`, for a test.
  """
  @spec check(Path.t(), String.t(), String.t(), [{:git, module()}]) ::
          :ok | {:error, [String.t()]}
  def check(dir, from, to, opts \\ []) do
    git = Keyword.get(opts, :git, Review.GitImpl)

    dir
    |> git.first_parents(from, to)
    |> Enum.flat_map(&commit_errors(git, dir, &1))
    |> errors()
  end

  @doc ~S"""
  Returns `:ok` when the `CHANGELOG.md` `to` leaves the released sections of `from` as they
  were, or adds above them the section of `release`, the version a release sets (`nil` when the
  change releases nothing), when that version is above every one `from` has released. Otherwise
  says which released section it changes, and at which line of `to`.

      iex> from = "# Changelog\n\n## [0.1.0] - 2026-10-01\n\n- First.\n"
      iex> Review.Changelog.released_sections(from, from <> "- Second.\n", nil)
      {:error, "line 6, under `## [0.1.0] - 2026-10-01`, changes a released version's notes"}

      iex> Review.Changelog.released_sections("# Changelog\n", "# Changelog\n\n## [Unreleased]\n", nil)
      {:error, "line 3, `## [Unreleased]`, is a section no release made"}
  """
  @spec released_sections(String.t(), String.t(), String.t() | nil) :: :ok | {:error, String.t()}
  def released_sections(from, to, release), do: released_sections(from, to, release, nil)

  # `withdrawn`, the version of a release a revert takes back, is left out of `from`.
  defp released_sections(from, to, release, withdrawn) do
    {_above, old} = from |> split() |> without_release(withdrawn)
    {header, _released} = split(to)
    {above, new} = to |> split() |> without_release(newer(release, old))

    cond do
      section = Enum.find_index(header, &String.starts_with?(&1, "## ")) ->
        {:error,
         "line #{section + 1}, `#{Enum.at(header, section)}`, is a section no release made"}

      new == old ->
        :ok

      true ->
        {:error, change(old, new, above)}
    end
  end

  defp changelog_package(path) do
    case Regex.run(@changelog, path) do
      [path, package] -> [{path, package}]
      nil -> []
    end
  end

  defp commit_errors(git, dir, commit) do
    files = git.changed_files(dir, commit)
    changelogs = Enum.flat_map(files, &changelog_package/1)

    withdrawn =
      Map.new(changelogs, fn {_path, package} = changelog ->
        {package, withdrawn(git, dir, commit, changelog, files)}
      end)

    # The notes of a release taken back go with its section, which package_errors/5 checks.
    withdrawn_notes =
      for {package, version} <- withdrawn, version, do: ".changes/#{package}/#{version}.md"

    Enum.flat_map(changelogs, &package_errors(git, dir, &1, commit, withdrawn)) ++
      Enum.flat_map(files -- withdrawn_notes, &released_file_errors(git, dir, &1, commit))
  end

  # The version of the release `commit` takes back in `package`, or `nil`: the release its first
  # parent holds, at the top of the changelog, in `mix.exs` and in its `.changes` notes, no tag
  # names, and `commit` removes its section and notes, sets the version of the section below, and
  # adds back at least one fragment of the package, as `git revert` does: without them the next
  # release would have no lines for those changes. The configuration is the first parent's, so
  # the change cannot name another tag prefix.
  defp withdrawn(git, dir, commit, {path, package}, files) do
    parent = "#{commit}^1"
    version = version(git.file(dir, parent, mix(package)))
    notes = ".changes/#{package}/#{version}.md"

    with true <- is_binary(version),
         {_header, [heading | older]} <- split(git.file(dir, parent, path) || ""),
         true <- String.starts_with?(heading, "## [#{version}] - "),
         true <- below?(version(git.file(dir, commit, mix(package))), older),
         false <- (git.file(dir, commit, path) || "") =~ "\n## [#{version}]",
         true <- git.file(dir, parent, notes) != nil and git.file(dir, commit, notes) == nil,
         true <- Enum.any?(files, &fragment_added?(git, dir, parent, package, &1)),
         prefix when is_binary(prefix) <- tag_prefix(git.file(dir, parent, @config), path),
         false <- "#{prefix}#{version}" in tags!(git.tags(dir)) do
      version
    else
      _not_withdrawn -> nil
    end
  end

  defp fragment_added?(git, dir, parent, package, path),
    do:
      String.starts_with?(path, ".changes/unreleased/#{package}-") and
        String.ends_with?(path, ".yaml") and git.file(dir, parent, path) == nil

  # The version goes back to the one of the section below the release's.
  defp below?(version, older) when is_binary(version) do
    case Enum.find(older, &released_heading?/1) do
      nil -> false
      heading -> String.starts_with?(heading, "## [#{version}] - ")
    end
  end

  defp below?(nil, _older), do: false

  defp tag_prefix(nil, _changelog), do: nil

  defp tag_prefix(config, changelog) do
    config
    |> JSON.decode!()
    |> Map.get("components", %{})
    |> Map.values()
    |> Enum.find_value(&(changelog in Map.get(&1, "changelogs", []) && &1["tag_prefix"]))
  end

  # A checkout with no tag would read every release as untagged.
  defp tags!([]),
    do: raise("no tag in the repository: fetch the tags, or every release reads as untagged")

  defp tags!(tags), do: tags

  # changie writes a package's CHANGELOG.md from `.changes/<package>/X.Y.Z.md`, one released
  # section each: a release adds the one of the version it sets, and nothing changes or removes one.
  defp released_file_errors(git, dir, path, commit) do
    case Regex.run(@released_file, path) do
      [_path, package] ->
        released_file_error(git, dir, path, package, commit, git.file(dir, "#{commit}^1", path))

      nil ->
        []
    end
  end

  # A release's own section, or one its CHANGELOG.md had released already: the move of a released
  # history into changie adds those.
  defp released_file_error(git, dir, path, package, commit, nil) do
    version = Path.basename(path, ".md")

    release =
      release(git.file(dir, "#{commit}^1", mix(package)), git.file(dir, commit, mix(package)))

    changelog = git.file(dir, "#{commit}^1", "packages/#{package}/CHANGELOG.md") || ""

    if version == release or Regex.match?(~r/^## \[#{Regex.escape(version)}\] - /m, changelog),
      do: [],
      else: [
        "#{path}, in #{short(commit)}: it adds a section that is no release's. #{remedy(package)}"
      ]
  end

  defp released_file_error(git, dir, path, package, commit, before) do
    if git.file(dir, commit, path) == before,
      do: [],
      else: [
        "#{path}, in #{short(commit)}: it changes a released version's notes. #{remedy(package)}"
      ]
  end

  defp package_errors(git, dir, {path, package}, to, withdrawn) do
    withdrawn = withdrawn[package]
    from = "#{to}^1"
    release = release(git.file(dir, from, mix(package)), git.file(dir, to, mix(package)))
    from_changelog = git.file(dir, from, path) || ""
    to_changelog = git.file(dir, to, path) || ""

    case released_sections(from_changelog, to_changelog, release, withdrawn) do
      :ok -> []
      {:error, message} -> ["#{path}, in #{short(to)}: #{message}. #{remedy(package)}"]
    end
  end

  defp errors([]), do: :ok
  defp errors(messages), do: {:error, messages}

  defp remedy(package),
    do:
      "A pull request's line is a fragment that `changie new --projects #{package}` writes in " <>
        "`.changes/unreleased/`, and only #{package}'s release writes its CHANGELOG.md. Put " <>
        "the released notes back as they were released, and add the change as a fragment."

  defp short(commit), do: String.slice(commit, 0, 12)

  defp mix(package), do: "packages/#{package}/mix.exs"

  # The version the change sets in a package's `mix.exs`, when it sets one with no pre-release:
  # what a release's pull request does, and nothing else. Whether it is above the versions
  # released before is read from the changelog (`newer/2`).
  defp release(mix_before, mix_after) do
    with version when version != nil <- version(mix_after),
         true <- version != version(mix_before),
         {:ok, %Version{pre: []}} <- Version.parse(version) do
      version
    else
      _not_a_release -> nil
    end
  end

  defp version(nil), do: nil

  defp version(mix_exs) do
    case Regex.run(~r/^\s*@version "([^"]+)"/m, mix_exs) do
      [_line, version] -> version
      nil -> nil
    end
  end

  # The release, when it is above the newest version the changelog has released: a section for
  # an older or the same version is not a release's.
  defp newer(nil, _released), do: nil
  defp newer(release, []), do: release

  defp newer(release, [heading | _older]) do
    with [_heading, newest] <- Regex.run(~r/\A## \[([^\]]+)\]/, heading),
         {:ok, newest} <- Version.parse(newest),
         {:ok, version} <- Version.parse(release),
         :gt <- Version.compare(version, newest) do
      release
    else
      _not_newer -> nil
    end
  end

  # The lines from the first released version's heading on, and the ones above them.
  defp split(changelog),
    do: changelog |> String.split("\n") |> Enum.split_while(&(not released_heading?(&1)))

  defp released_heading?(line), do: String.starts_with?(line, "## [") and not unreleased?(line)

  defp unreleased?(line), do: String.starts_with?(line, "## [Unreleased]")

  # The released sections, without the one at their top when that one is the release's, and how
  # many lines of the file are above what is left.
  defp without_release({unreleased, [heading | rest] = released}, release)
       when is_binary(release) do
    if Regex.match?(~r/\A## \[#{Regex.escape(release)}\] - \d{4}-\d{2}-\d{2}\z/, heading) do
      older = Enum.drop_while(rest, &(not released_heading?(&1)))
      {length(unreleased) + length(released) - length(older), older}
    else
      {length(unreleased), released}
    end
  end

  defp without_release({unreleased, released}, _release), do: {length(unreleased), released}

  # Where the released sections first differ: a line of `new`, or, when `new` ends there, the
  # lines `old` goes on with. A non-empty list of them starts with a released heading, so a
  # section is always found.
  defp change(old, new, above) do
    index =
      old |> Enum.zip(new) |> Enum.take_while(fn {line, other} -> line == other end) |> length()

    if index < length(new),
      do:
        "line #{above + index + 1}, under `#{section(new, index)}`, changes a released " <>
          "version's notes",
      else: "it removes released lines, the first under `#{section(old, index)}`"
  end

  defp section(lines, index),
    do: lines |> Enum.take(index + 1) |> Enum.reverse() |> Enum.find(&released_heading?/1)
end
