defmodule Review.ChangelogTest do
  use ExUnit.Case, async: true

  import Hammox

  doctest Review.Changelog

  setup :verify_on_exit!

  @platform "packages/ehos_platform/CHANGELOG.md"
  @platform_mix "packages/ehos_platform/mix.exs"

  @released """
  ## [0.12.0] - 2026-10-29

  ### Added

  - Priority classes for cert-manager.

  ## [0.11.0] - 2026-10-28

  ### Fixed

  - A refusal names its code.
  """

  describe "released_sections/3" do
    test "a change to the header alone passes" do
      assert Review.Changelog.released_sections(
               changelog("- Requests.\n"),
               changelog("- Requests, 70m and 336Mi.\n"),
               nil
             ) == :ok
    end

    test "a release adds its section above the others, as mix.exs sets its version" do
      assert Review.Changelog.released_sections(
               changelog(""),
               "# Changelog\n\n## [0.13.0] - 2026-10-30\n\n### Added\n\n- Requests.\n\n" <>
                 @released,
               "0.13.0"
             ) == :ok
    end

    test "a package's first release adds its first section" do
      assert Review.Changelog.released_sections(
               "# Changelog\n",
               "# Changelog\n\n## [0.1.0] - 2026-10-03\n\n- First.\n",
               "0.1.0"
             ) == :ok
    end

    test "the move from an Unreleased section to changie's fragments passes" do
      assert Review.Changelog.released_sections(
               "# Changelog\n\n## [Unreleased]\n\n- Requests.\n\n" <> @released,
               changelog("Written from changie's fragments.\n"),
               nil
             ) == :ok
    end

    # eh-os D-205: a pull request's line is a fragment; a section above the released ones would
    # never be released.
    test "a section above the released ones, such as Unreleased, fails" do
      assert Review.Changelog.released_sections(
               changelog(""),
               changelog("## [Unreleased]\n\n- Requests.\n"),
               nil
             ) == {:error, "line 3, `## [Unreleased]`, is a section no release made"}
    end

    test "an edit carried into a section a release made fails, naming its line and section" do
      assert Review.Changelog.released_sections(
               changelog(""),
               String.replace(changelog(""), "cert-manager.", "cert-manager, and requests."),
               nil
             ) ==
               {:error,
                "line 8, under `## [0.12.0] - 2026-10-29`, changes a released version's notes"}
    end

    test "a release that also edits an older version's section fails" do
      released = String.replace(@released, "names its code", "names its code and its fix")

      assert Review.Changelog.released_sections(
               changelog("- Requests.\n"),
               "## [0.13.0] - 2026-10-30\n\n- Requests.\n\n" <> released,
               "0.13.0"
             ) ==
               {:error,
                "line 15, under `## [0.11.0] - 2026-10-28`, changes a released version's notes"}
    end

    test "a section for a version mix.exs does not set fails" do
      assert Review.Changelog.released_sections(
               changelog("- Requests.\n"),
               "## [0.13.0] - 2026-10-30\n\n- Requests.\n\n" <> @released,
               nil
             ) ==
               {:error,
                "line 1, under `## [0.13.0] - 2026-10-30`, changes a released version's notes"}
    end

    test "removing a released section fails" do
      assert Review.Changelog.released_sections(
               changelog(""),
               String.replace(changelog(""), ~r/\n## \[0\.11\.0\].*/s, ""),
               nil
             ) ==
               {:error, "it removes released lines, the first under `## [0.11.0] - 2026-10-28`"}
    end
  end

  describe "check/4" do
    test "a release's own merge commit passes" do
      mock_first_parents("base", "merge", ["merge"])
      mock_changed_files("merge", [@platform, @platform_mix])

      mock_file(%{
        {"merge^1", @platform_mix} => mix("0.13.0-dev"),
        {"merge", @platform_mix} => mix("0.13.0"),
        {"merge^1", @platform} => changelog("- Requests.\n"),
        {"merge", @platform} => release("0.13.0")
      })

      assert check("base", "merge") == :ok
    end

    test "a push holding a release and the move to the next -dev passes, each judged alone" do
      mock_first_parents("before", "dev", ["release", "dev"])
      mock_changed_files("release", [@platform, @platform_mix])
      mock_changed_files("dev", [@platform_mix])

      mock_file(%{
        {"release^1", @platform_mix} => mix("0.13.0-dev"),
        {"release", @platform_mix} => mix("0.13.0"),
        {"release^1", @platform} => changelog("- Requests.\n"),
        {"release", @platform} => release("0.13.0"),
        {"dev^1", @platform_mix} => mix("0.13.0"),
        {"dev", @platform_mix} => mix("0.14.0-dev")
      })

      assert check("before", "dev") == :ok
    end

    test "a patch release sets a version below the -dev it replaces" do
      mock_first_parents("base", "merge", ["merge"])
      mock_changed_files("merge", [@platform, @platform_mix])

      mock_file(%{
        {"merge^1", @platform_mix} => mix("0.13.0-dev"),
        {"merge", @platform_mix} => mix("0.12.1"),
        {"merge^1", @platform} => changelog("- Requests.\n"),
        {"merge", @platform} => release("0.12.1")
      })

      assert check("base", "merge") == :ok
    end

    test "a merge that edits released sections fails, once for each changelog" do
      mock_first_parents("base", "merge", ["merge"])

      mock_changed_files("merge", [
        @platform,
        "packages/other/CHANGELOG.md",
        "packages/review/CHANGELOG.md",
        "docs/CHANGELOG.md"
      ])

      mock_file(%{
        {"merge^1", @platform} => changelog("- Requests.\n"),
        {"merge", @platform} => changelog("- Requests.\n") <> "- Requests, carried over.\n",
        {"merge", "packages/other/CHANGELOG.md"} => "## [0.1.0] - 2026-10-01\n",
        {"merge^1", "packages/review/CHANGELOG.md"} => "# Changelog\n",
        {"merge", "packages/review/CHANGELOG.md"} => "# Changelog\n\nThe check.\n"
      })

      assert check("base", "merge") ==
               {:error,
                [
                  message(
                    @platform,
                    "ehos_platform",
                    "line 16, under `## [0.11.0] - 2026-10-28`, changes a released " <>
                      "version's notes"
                  ),
                  message(
                    "packages/other/CHANGELOG.md",
                    "other",
                    "line 1, under `## [0.1.0] - 2026-10-01`, changes a released version's notes"
                  )
                ]}
    end

    test "a section for a version already released is not a release" do
      mock_first_parents("base", "merge", ["merge"])
      mock_changed_files("merge", [@platform, @platform_mix])

      mock_file(%{
        {"merge^1", @platform_mix} => mix("0.13.0-dev"),
        {"merge", @platform_mix} => mix("0.12.0"),
        {"merge^1", @platform} => changelog(""),
        {"merge", @platform} => release("0.12.0")
      })

      assert check("base", "merge") ==
               {:error,
                [
                  message(
                    @platform,
                    "ehos_platform",
                    "line 3, under `## [0.12.0] - 2026-10-30`, changes a released version's notes"
                  )
                ]}
    end

    test "a -dev version in mix.exs is not a release" do
      mock_first_parents("base", "merge", ["merge"])
      mock_changed_files("merge", [@platform, @platform_mix])

      mock_file(%{
        {"merge^1", @platform_mix} => mix("0.12.0"),
        {"merge", @platform_mix} => mix("0.13.0-dev"),
        {"merge^1", @platform} => changelog(""),
        {"merge", @platform} => release("0.13.0-dev")
      })

      assert check("base", "merge") ==
               {:error,
                [
                  message(
                    @platform,
                    "ehos_platform",
                    "line 3, under `## [0.13.0-dev] - 2026-10-30`, changes a released " <>
                      "version's notes"
                  )
                ]}
    end

    # changie writes CHANGELOG.md from these files, one released section each.
    test "a change to a released section's file in .changes fails, and the release's new one passes" do
      mock_first_parents("base", "merge", ["merge"])

      mock_changed_files("merge", [
        ".changes/ehos_platform/0.12.0.md",
        ".changes/ehos_platform/0.13.0.md",
        ".changes/unreleased/ehos_platform-01.yaml",
        @platform_mix
      ])

      mock_file(%{
        {"merge^1", ".changes/ehos_platform/0.12.0.md"} => "## [0.12.0] - 2026-10-29\n",
        {"merge", ".changes/ehos_platform/0.12.0.md"} => "## [0.12.0] - 2026-10-30\n",
        {"merge", ".changes/ehos_platform/0.13.0.md"} => "## [0.13.0] - 2026-10-31\n",
        {"merge^1", @platform_mix} => mix("0.12.0"),
        {"merge", @platform_mix} => mix("0.13.0")
      })

      assert check("base", "merge") ==
               {:error,
                [
                  message(
                    ".changes/ehos_platform/0.12.0.md",
                    "ehos_platform",
                    "it changes a released version's notes"
                  )
                ]}
    end

    test "a section a changelog had released already may move into .changes" do
      mock_first_parents("base", "merge", ["merge"])
      mock_changed_files("merge", [".changes/ehos_platform/0.12.0.md"])

      mock_file(%{
        {"merge^1", @platform} => changelog(""),
        {"merge", ".changes/ehos_platform/0.12.0.md"} => "## [0.12.0] - 2026-10-29\n"
      })

      assert check("base", "merge") == :ok
    end

    # A section changie would write into the next release's changelog, which no release made.
    test "a section added to .changes by a change that releases nothing fails" do
      mock_first_parents("base", "merge", ["merge"])
      mock_changed_files("merge", [".changes/ehosctl/0.99.0.md"])
      mock_file(%{{"merge", ".changes/ehosctl/0.99.0.md"} => "## [0.99.0] - 2026-10-31\n"})

      assert check("base", "merge") ==
               {:error,
                [
                  message(
                    ".changes/ehosctl/0.99.0.md",
                    "ehosctl",
                    "it adds a section that is no release's"
                  )
                ]}
    end

    test "a changelog a commit removes fails" do
      mock_first_parents("base", "merge", ["merge"])
      mock_changed_files("merge", [@platform])
      mock_file(%{{"merge^1", @platform} => changelog("")})

      assert check("base", "merge") ==
               {:error,
                [
                  message(
                    @platform,
                    "ehos_platform",
                    "it removes released lines, the first under `## [0.12.0] - 2026-10-29`"
                  )
                ]}
    end
  end

  # ehos-tools#1996: a release merged and not tagged is reverted, and the same version released
  # again. The revert removes notes that no tag published.
  describe "check/4 on the revert of a release no tag names" do
    @notes ".changes/ehos_platform/0.13.0.md"
    @fragment ".changes/unreleased/ehos_platform-Added-20261030.yaml"

    test "passes: the release's section and notes go, and the version goes back to the one below" do
      mock_revert(%{})
      mock_tags(["ehos_platform-v0.12.0", "v0.13.0"])

      assert check("base", "merge") == :ok
    end

    test "fails when the release's tag exists" do
      mock_revert(%{})
      mock_tags(["ehos_platform-v0.12.0", "ehos_platform-v0.13.0"])

      assert check("base", "merge") == {:error, [removed(@platform), removed(@notes)]}
    end

    test "fails when no tag was fetched, rather than read every release as untagged" do
      mock_revert(%{})
      mock_tags([])

      assert_raise RuntimeError, ~r/no tag in the repository/, fn -> check("base", "merge") end
    end

    test "fails when the version does not go back to the one of the section below" do
      for version <- ["0.13.0", "0.11.0", "0.12.1"] do
        mock_revert(%{{"merge", @platform_mix} => mix(version)})

        assert check("base", "merge") == {:error, [removed(@platform), removed(@notes)]},
               version
      end
    end

    test "fails when no fragment of the package comes back" do
      mock_revert(%{}, [@notes, @platform, @platform_mix, ".changes/unreleased/ehosctl-a.yaml"])

      assert check("base", "merge") == {:error, [removed(@platform), removed(@notes)]}
    end

    test "fails when the release's notes in .changes are kept" do
      mock_revert(%{{"merge", @notes} => "## [0.13.0] - 2026-10-30\n"})

      assert check("base", "merge") == {:error, [removed(@platform)]}
    end

    test "fails when the revert also changes an older section" do
      mock_revert(%{
        {"merge", @platform} => String.replace(changelog(""), "cert-manager.", "requests.")
      })

      mock_tags(["ehos_platform-v0.12.0"])

      assert check("base", "merge") ==
               {:error,
                [
                  message(
                    @platform,
                    "ehos_platform",
                    "line 8, under `## [0.12.0] - 2026-10-29`, changes a released version's notes"
                  )
                ]}
    end

    test "fails for a changelog no component of the release configuration names" do
      mock_revert(%{
        {"merge^1", ".github/ehos-release.json"} => config("packages/other/CHANGELOG.md")
      })

      assert check("base", "merge") == {:error, [removed(@platform), removed(@notes)]}
    end
  end

  describe "mix review.changelog" do
    test "says how to use it" do
      assert_raise Mix.Error, "Usage: mix review.changelog <from> <to>", fn ->
        Mix.Tasks.Review.Changelog.run([])
      end
    end
  end

  defp check(from, to), do: Review.Changelog.check("repo", from, to, git: Review.GitMock)

  # A changelog whose header is `header`, above the released sections.
  defp changelog(header),
    do: "# Changelog\n\n" <> header <> "\n" <> @released

  defp release(version),
    do: "# Changelog\n\n## [#{version}] - 2026-10-30\n\n- Requests.\n\n" <> @released

  defp mix(version), do: ~s(  @version "#{version}"\n)

  defp message(path, package, problem),
    do:
      "#{path}, in merge: #{problem}. A pull request's line is a fragment that " <>
        "`changie new --projects #{package}` writes in `.changes/unreleased/`, and only " <>
        "#{package}'s release writes its CHANGELOG.md. Put the released notes back as they " <>
        "were released, and add the change as a fragment."

  # The revert of ehos_platform 0.13.0, with `changes` over the files it reads.
  defp mock_revert(changes, files \\ [@notes, @platform, @platform_mix, @fragment]) do
    mock_first_parents("base", "merge", ["merge"])
    mock_changed_files("merge", files)

    %{
      {"merge^1", ".github/ehos-release.json"} => config(@platform),
      {"merge^1", @platform_mix} => mix("0.13.0"),
      {"merge", @platform_mix} => mix("0.12.0"),
      {"merge^1", @platform} => release("0.13.0"),
      {"merge", @platform} => changelog(""),
      {"merge^1", @notes} => "## [0.13.0] - 2026-10-30\n"
    }
    |> Map.merge(changes)
    |> mock_file()
  end

  defp config(changelog),
    do:
      JSON.encode!(%{
        "components" => %{
          "ehos_platform" => %{"tag_prefix" => "ehos_platform-v", "changelogs" => [changelog]}
        }
      })

  defp removed(@platform),
    do:
      message(
        @platform,
        "ehos_platform",
        "line 4, under `## [0.12.0] - 2026-10-29`, changes a released version's notes"
      )

  defp removed(@notes),
    do: message(@notes, "ehos_platform", "it changes a released version's notes")

  defp mock_tags(tags), do: stub(Review.GitMock, :tags, fn "repo" -> tags end)

  defp mock_first_parents(from, to, commits),
    do: expect(Review.GitMock, :first_parents, fn "repo", ^from, ^to -> commits end)

  defp mock_changed_files(commit, files),
    do: expect(Review.GitMock, :changed_files, fn "repo", ^commit -> files end)

  # Every file a commit holds that the test does not name is missing from it. A stub: how many
  # files a check reads is not what these tests are about.
  defp mock_file(files),
    do: stub(Review.GitMock, :file, fn "repo", commit, path -> Map.get(files, {commit, path}) end)
end
