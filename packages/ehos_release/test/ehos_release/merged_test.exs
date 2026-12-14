defmodule EhosRelease.MergedTest do
  use ExUnit.Case, async: true

  import Hammox
  import EhosRelease.ReleaseRepo

  alias EhosRelease.{GitHubMock, GitMock, Merged}

  setup :verify_on_exit!

  @moduletag :tmp_dir

  @repository "EmpoweredHouse/shop"
  @tools "EmpoweredHouse/ehos-tools"
  @commit String.duplicate("c", 40)
  @parent @commit <> "^1"
  @remake " A release reads the project of a fragment from its name. Revert the release pull " <>
            "request. Make the fragment again with changie new, then start a new release."

  @files [
    %{"filename" => "packages/shop/CHANGELOG.md", "status" => "modified", "patch" => "+x"},
    %{"filename" => ".changes/shop/0.5.0.md", "status" => "added", "patch" => "+x"},
    %{"filename" => ".changes/unreleased/shop-a.yaml", "status" => "removed", "patch" => "-x"},
    %{
      "filename" => "packages/shop/mix.exs",
      "status" => "modified",
      "patch" =>
        "@@ -1,3 +1,3 @@\n defmodule Shop.MixProject do\n-  @version \"0.4.0\"\n+  @version \"0.5.0\"\n end"
    }
  ]

  setup %{tmp_dir: dir} do
    write!(dir, "0.5.0")

    stub(GitHubMock, :contents, fn @repository, ".changes/unreleased/" <> name, @parent ->
      {:ok, fragment_text(name |> String.split("-") |> hd())}
    end)

    :ok
  end

  test "passes a release an administrator merged, which changed only the release's files",
       %{tmp_dir: dir} do
    mock_pull(pull())
    mock_role("admin")
    mock_files(@files)
    mock_pins_and_tags()

    assert Merged.merged(dir, @repository, @commit, mocks()) ==
             {:ok, %{component: "shop", version: "0.5.0", tag: "v0.5.0", pull_request: 12}}
  end

  # GitHub finds renames itself: notes that read like the fragment the release removes come as
  # that fragment renamed.
  test "passes a release whose notes GitHub lists as a fragment renamed", %{tmp_dir: dir} do
    mock_pull(pull())
    mock_role("admin")

    mock_files([
      Enum.at(@files, 0),
      %{
        "filename" => ".changes/shop/0.5.0.md",
        "previous_filename" => ".changes/unreleased/shop-a.yaml",
        "status" => "renamed",
        "patch" => "-x\n+x"
      },
      Enum.at(@files, 3)
    ])

    mock_pins_and_tags()

    assert Merged.merged(dir, @repository, @commit, mocks()) ==
             {:ok, %{component: "shop", version: "0.5.0", tag: "v0.5.0", pull_request: 12}}
  end

  test "refuses a rename that leaves the changes directory or comes into it", %{tmp_dir: dir} do
    mock_pull(pull())
    mock_role("admin")

    mock_files(
      @files ++
        [
          %{
            "filename" => ".changes/unreleased/b.yaml",
            "previous_filename" => "lib/shop.ex",
            "status" => "renamed",
            "patch" => ""
          },
          %{
            "filename" => "lib/shop.ex",
            "previous_filename" => ".changes/unreleased/c.yaml",
            "status" => "renamed",
            "patch" => ""
          }
        ]
    )

    mock_pins_and_tags()

    assert Merged.merged(dir, @repository, @commit, mocks()) ==
             {:error,
              [
                "pull request 12 has .changes/unreleased/b.yaml renamed, which a release never does",
                "pull request 12 has lib/shop.ex renamed, which a release never does"
              ]}
  end

  test "refuses a release merged by anyone but an administrator, or whose role it cannot read",
       %{tmp_dir: dir} do
    mock_pull(pull())
    mock_role("write")
    mock_files(@files)
    mock_pins_and_tags()

    assert Merged.merged(dir, @repository, @commit, mocks()) ==
             {:error, ["maintainer merged pull request 12 with the role write, not admin"]}
  end

  test "refuses a commit that no release pull request of this repository merged into main",
       %{tmp_dir: dir} do
    for pull <- [
          %{pull() | "merge_commit_sha" => String.duplicate("d", 40)},
          put_in(pull(), ["head", "repo", "full_name"], "someone/fork"),
          put_in(pull(), ["head", "ref"], "feature/1-x"),
          put_in(pull(), ["base", "ref"], "feature/1-x"),
          %{pull() | "merged_at" => nil}
        ] do
      mock_pull(pull)

      assert Merged.merged(dir, @repository, @commit, mocks()) ==
               {:error,
                [
                  "#{@commit} is not the merge commit of a release pull request, " <>
                    "release/<component>-X.Y.Z of this repository merged into main"
                ]}
    end
  end

  test "refuses a change outside the release's files, a renamed file, and a version file " <>
         "changed beyond its line",
       %{tmp_dir: dir} do
    mock_pull(pull())
    mock_role("admin")

    mock_files([
      %{"filename" => "lib/shop.ex", "status" => "modified", "patch" => "+x"},
      %{"filename" => ".changes/shop/0.5.0.md", "status" => "renamed", "patch" => ""},
      %{
        "filename" => "packages/shop/mix.exs",
        "status" => "modified",
        "patch" =>
          "@@ -1,3 +1,4 @@\n-  @version \"0.4.0\"\n+  @version \"0.5.0\"\n+  {:evil, \"~> 1.0\"}"
      }
    ])

    mock_pins_and_tags()

    assert Merged.merged(dir, @repository, @commit, mocks()) ==
             {:error,
              [
                "pull request 12 changes lib/shop.ex, which is not a file of the release",
                "pull request 12 has .changes/shop/0.5.0.md renamed, which a release never does",
                "pull request 12 changes packages/shop/mix.exs beyond its version lines"
              ]}
  end

  test "passes a version file with two version lines, as eh-os's Chart.yaml, both changed",
       %{tmp_dir: dir} do
    config = JSON.decode!(File.read!(Path.join(dir, ".github/ehos-release.json")))

    chart = [
      %{"path" => "chart/Chart.yaml", "line" => "version: {version}"},
      %{"path" => "chart/Chart.yaml", "line" => ~s(appVersion: "{version}")}
    ]

    config = update_in(config, ["components", "shop", "version_files"], &(&1 ++ chart))
    write(dir, ".github/ehos-release.json", JSON.encode!(config))
    write(dir, "chart/Chart.yaml", "name: ehos\nversion: 0.5.0\nappVersion: \"0.5.0\"\n")

    patch =
      "@@ -1,3 +1,3 @@\n name: ehos\n-version: 0.4.0\n-appVersion: \"0.4.0\"\n" <>
        "+version: 0.5.0\n+appVersion: \"0.5.0\""

    mock_pull(pull())
    mock_role("admin")

    mock_files(
      @files ++ [%{"filename" => "chart/Chart.yaml", "status" => "modified", "patch" => patch}]
    )

    mock_pins_and_tags()

    assert {:ok, %{version: "0.5.0"}} = Merged.merged(dir, @repository, @commit, mocks())
  end

  # ehos-tools#1614: under the changes directory, a release removes the fragments of the projects
  # it moves and adds their notes at the versions it moves them to, and nothing else.
  test "refuses a change under the changes directory that is no fragment it removes or notes " <>
         "it adds",
       %{tmp_dir: dir} do
    changes = [
      {".changes/shop/0.4.0.md", "removed"},
      {".changes/shop/0.3.0.md", "modified"},
      {".changes/shop/0.6.0.md", "added"},
      {".changes/shop_ui/0.2.1.md", "added"},
      {".changes/unreleased/shop_ui-a.yaml", "removed"},
      {".changes/unreleased/b.yaml", "removed"},
      {".changes/unreleased/shop-c.yml", "removed"},
      {".changes/unreleased/shop-d.yaml", "modified"},
      {".changes/unreleased/shop-e.yaml", "added"},
      {".changes/unreleased/ehos-release-shop.md", "added"},
      {".changes/header.tpl.md", "modified"},
      {".changes/shop/../x.md", "added"}
    ]

    mock_pull(pull())
    mock_role("admin")

    mock_files(
      @files ++
        Enum.map(changes, fn {name, status} ->
          %{"filename" => name, "status" => status, "patch" => "+x"}
        end)
    )

    mock_pins_and_tags()

    assert Merged.merged(dir, @repository, @commit, mocks()) ==
             {:error,
              Enum.map(changes, fn {name, status} ->
                "pull request 12 has #{name} #{status}, which is no fragment the release " <>
                  "removes or notes it adds"
              end)}
  end

  test "refuses notes that GitHub lists as another project's fragment renamed", %{tmp_dir: dir} do
    mock_pull(pull())
    mock_role("admin")

    mock_files([
      Enum.at(@files, 0),
      %{
        "filename" => ".changes/shop/0.5.0.md",
        "previous_filename" => ".changes/unreleased/shop_ui-a.yaml",
        "status" => "renamed",
        "patch" => "-x\n+x"
      },
      Enum.at(@files, 3)
    ])

    mock_pins_and_tags()

    assert Merged.merged(dir, @repository, @commit, mocks()) ==
             {:error,
              [
                "pull request 12 has .changes/unreleased/shop_ui-a.yaml removed, which is no " <>
                  "fragment the release removes or notes it adds"
              ]}
  end

  # The name alone does not say whose a fragment is: main held it before the merge, so its
  # first parent says.
  test "refuses a removed fragment whose text names another project than its name gives, or " <>
         "that main did not hold as a fragment",
       %{tmp_dir: dir} do
    removed = fn name ->
      %{"filename" => ".changes/unreleased/#{name}", "status" => "removed", "patch" => "-x"}
    end

    expect(GitHubMock, :contents, 4, fn
      @repository, ".changes/unreleased/shop-a.yaml", @parent ->
        {:ok, fragment_text("shop")}

      @repository, ".changes/unreleased/shop-b.yaml", @parent ->
        {:ok, fragment_text("shop_ui")}

      @repository, ".changes/unreleased/shop-c.yaml", @parent ->
        {:ok, "- a list\n"}

      @repository, ".changes/unreleased/shop-d.yaml", @parent ->
        {:error, "GitHub's x answered 404"}
    end)

    mock_pull(pull())
    mock_role("admin")
    mock_files(@files ++ Enum.map(~w(shop-b.yaml shop-c.yaml shop-d.yaml), removed))
    mock_pins_and_tags()

    assert Merged.merged(dir, @repository, @commit, mocks()) ==
             {:error,
              [
                "pull request 12 removes .changes/unreleased/shop-b.yaml, a fragment of " <>
                  "shop_ui, and its name gives the project shop." <> @remake,
                ".changes/unreleased/shop-c.yaml is not a fragment changie can read",
                "GitHub's x answered 404"
              ]}
  end

  # The name of a fragment of shop can start with shop- and still give shop-ui, a longer key that
  # the release moves too: the refusal names the project the name gives.
  test "refuses a removed fragment whose name starts with its project and gives a longer key, " <>
         "and names that key",
       %{tmp_dir: dir} do
    changie = File.read!(Path.join(dir, ".changie.yaml"))

    write(dir, ".changie.yaml", """
    #{changie}  - label: shop-ui
        key: shop-ui
        changelog: packages/shop-ui/CHANGELOG.md
    """)

    config = dir |> Path.join(".github/ehos-release.json") |> File.read!() |> JSON.decode!()

    write(
      dir,
      ".github/ehos-release.json",
      config
      |> put_in(["components", "shop", "changie_projects"], ["shop", "shop-ui"])
      |> update_in(["components", "shop", "changelogs"], &["packages/shop-ui/CHANGELOG.md" | &1])
      |> JSON.encode!()
    )

    expect(GitHubMock, :contents, 2, fn
      @repository, ".changes/unreleased/shop-a.yaml", @parent -> {:ok, fragment_text("shop")}
      @repository, ".changes/unreleased/shop-ui-x.yaml", @parent -> {:ok, fragment_text("shop")}
    end)

    mock_pull(pull())
    mock_role("admin")

    mock_files(
      @files ++
        [
          %{
            "filename" => ".changes/unreleased/shop-ui-x.yaml",
            "status" => "removed",
            "patch" => "-x"
          }
        ]
    )

    mock_pins_and_tags()

    assert Merged.merged(dir, @repository, @commit, mocks()) ==
             {:error,
              [
                "pull request 12 removes .changes/unreleased/shop-ui-x.yaml, a fragment of " <>
                  "shop, and its name gives the project shop-ui." <> @remake
              ]}
  end

  test "refuses a release that deletes a changelog", %{tmp_dir: dir} do
    mock_pull(pull())
    mock_role("admin")

    mock_files([
      %{"filename" => "packages/shop/CHANGELOG.md", "status" => "removed", "patch" => "-x"}
    ])

    mock_pins_and_tags()

    assert Merged.merged(dir, @repository, @commit, mocks()) ==
             {:error,
              [
                "pull request 12 changes packages/shop/CHANGELOG.md, which is not a file of the " <>
                  "release"
              ]}
  end

  test "refuses a fragment left on the merge commit, a version file without the version, and " <>
         "a tag that exists",
       %{tmp_dir: dir} do
    fragment!(dir, "shop-late.yaml")
    write(dir, "packages/shop/mix.exs", "  @version \"0.4.0\"\n")
    mock_pull(pull())
    mock_role("admin")
    mock_files(@files)
    mock_pins_and_tags(%{"v0.5.0" => @commit})

    assert Merged.merged(dir, @repository, @commit, mocks()) ==
             {:error,
              [
                "packages/shop/mix.exs holds 0.4.0, not 0.5.0",
                "fragments of shop are left on the merge commit, merged after the release was " <>
                  "opened: .changes/unreleased/shop-late.yaml",
                "the tag v0.5.0 exists already"
              ]}
  end

  test "refuses a release whose whole record says no one merged it, or another merge commit",
       %{tmp_dir: dir} do
    mock_pull(pull(), pull())

    assert Merged.merged(dir, @repository, @commit, mocks()) ==
             {:error, ["GitHub does not say who merged pull request 12"]}

    mock_pull(pull(), %{pull() | "merge_commit_sha" => String.duplicate("d", 40)})

    assert Merged.merged(dir, @repository, @commit, mocks()) ==
             {:error,
              [
                "#{@commit} is not the merge commit of a release pull request, " <>
                  "release/<component>-X.Y.Z of this repository merged into main"
              ]}
  end

  test "refuses what is not a full commit before it asks GitHub", %{tmp_dir: dir} do
    assert Merged.merged(dir, @repository, "main", mocks()) ==
             {:error, [~s("main" is not a full commit)]}
  end

  describe "a component whose packages keep their own versions (T-38)" do
    setup %{tmp_dir: dir} do
      write_tagged!(dir, %{"shop" => "0.5.0", "shop_ui" => "0.2.1", "shop_api" => "0.9.0"})
      :ok
    end

    test "passes each released project at the version its added notes name, and the others " <>
           "untouched",
         %{tmp_dir: dir} do
      mock_pull(pull())
      mock_role("admin")
      mock_files(tagged_files())
      mock_pins_and_tags()

      assert Merged.merged(dir, @repository, @commit, mocks()) ==
               {:ok, %{component: "shop", version: "0.5.0", tag: "v0.5.0", pull_request: 12}}
    end

    # Both projects move here, so only the name tells the text's project is not the file's.
    test "refuses a removed fragment of one project it releases whose text names another",
         %{tmp_dir: dir} do
      expect(GitHubMock, :contents, 2, fn
        @repository, ".changes/unreleased/shop-a.yaml", @parent -> {:ok, fragment_text("shop")}
        @repository, ".changes/unreleased/shop-b.yaml", @parent -> {:ok, fragment_text("shop_ui")}
      end)

      mock_pull(pull())
      mock_role("admin")

      mock_files(
        tagged_files() ++
          [
            %{
              "filename" => ".changes/unreleased/shop-b.yaml",
              "status" => "removed",
              "patch" => "-x"
            }
          ]
      )

      mock_pins_and_tags()

      assert Merged.merged(dir, @repository, @commit, mocks()) ==
               {:error,
                [
                  "pull request 12 removes .changes/unreleased/shop-b.yaml, a fragment of " <>
                    "shop_ui, and its name gives the project shop." <> @remake
                ]}
    end

    test "refuses a changed version file of a project it does not release, and one that holds " <>
           "another version",
         %{tmp_dir: dir} do
      write(dir, "packages/shop_ui/mix.exs", "  @version \"0.2.0\"\n")
      mock_pull(pull())
      mock_role("admin")
      mock_files(tagged_files() ++ [version_file("shop_api", "0.9.0", "1.0.0")])
      mock_pins_and_tags()

      assert Merged.merged(dir, @repository, @commit, mocks()) ==
               {:error,
                [
                  "pull request 12 changes packages/shop_api/mix.exs, the version file of a " <>
                    "project it does not release",
                  "packages/shop_ui/mix.exs holds 0.2.0, not 0.2.1"
                ]}
    end

    test "refuses notes and a fragment of a project outside the component", %{tmp_dir: dir} do
      File.write!(
        Path.join(dir, ".changie.yaml"),
        File.read!(Path.join(dir, ".changie.yaml")) <>
          "  - label: other\n    key: other\n    changelog: packages/other/CHANGELOG.md\n"
      )

      mock_pull(pull())
      mock_role("admin")

      mock_files(
        tagged_files() ++
          [
            %{"filename" => ".changes/other/1.0.0.md", "status" => "added", "patch" => "+x"},
            %{
              "filename" => ".changes/unreleased/other-a.yaml",
              "status" => "removed",
              "patch" => "-x"
            }
          ]
      )

      mock_pins_and_tags()

      assert Merged.merged(dir, @repository, @commit, mocks()) ==
               {:error,
                [
                  "pull request 12 has .changes/other/1.0.0.md added, which is no fragment the " <>
                    "release removes or notes it adds",
                  "pull request 12 has .changes/unreleased/other-a.yaml removed, which is no " <>
                    "fragment the release removes or notes it adds"
                ]}
    end

    test "refuses a version file moved to a version that is not above the one it held",
         %{tmp_dir: dir} do
      write(dir, "packages/shop_ui/mix.exs", "  @version \"0.1.0\"\n")

      files =
        Enum.map(tagged_files(), fn
          %{"filename" => ".changes/shop_ui/0.2.1.md"} = file ->
            %{file | "filename" => ".changes/shop_ui/0.1.0.md"}

          %{"filename" => "packages/shop_ui/mix.exs"} ->
            version_file("shop_ui", "0.2.0", "0.1.0")

          file ->
            file
        end)

      mock_pull(pull())
      mock_role("admin")
      mock_files(files)
      mock_pins_and_tags()

      assert Merged.merged(dir, @repository, @commit, mocks()) ==
               {:error,
                [
                  "pull request 12 moves packages/shop_ui/mix.exs from 0.2.0 to 0.1.0, " <>
                    "which is not above it"
                ]}
    end

    test "refuses a version with a leading zero, which reads above the old one as numbers",
         %{tmp_dir: dir} do
      write(dir, "packages/shop_ui/mix.exs", "  @version \"0.02.1\"\n")

      files =
        Enum.map(tagged_files(), fn
          %{"filename" => "packages/shop_ui/mix.exs"} ->
            version_file("shop_ui", "0.2.0", "0.02.1")

          %{"filename" => ".changes/shop_ui/0.2.1.md"} = file ->
            %{file | "filename" => ".changes/shop_ui/0.02.1.md"}

          file ->
            file
        end)

      mock_pull(pull())
      mock_role("admin")
      mock_files(files)
      mock_pins_and_tags()

      assert Merged.merged(dir, @repository, @commit, mocks()) ==
               {:error,
                [
                  "pull request 12 has .changes/shop_ui/0.02.1.md added, which is no fragment " <>
                    "the release removes or notes it adds",
                  "pull request 12 changes packages/shop_ui/mix.exs, the version file of a " <>
                    "project it does not release"
                ]}
    end

    test "passes an old version with a pre-release below its own release", %{tmp_dir: dir} do
      files =
        Enum.map(tagged_files(), fn
          %{"filename" => "packages/shop_ui/mix.exs"} ->
            version_file("shop_ui", "0.2.1-dev", "0.2.1")

          file ->
            file
        end)

      mock_pull(pull())
      mock_role("admin")
      mock_files(files)
      mock_pins_and_tags()

      assert {:ok, %{version: "0.5.0"}} = Merged.merged(dir, @repository, @commit, mocks())
    end

    test "refuses a release without notes of the tag project at its branch's version, or " <>
           "with notes of a project at two versions",
         %{tmp_dir: dir} do
      files =
        Enum.reject(
          tagged_files(),
          &(&1["filename"] in [".changes/shop/0.5.0.md", "packages/shop/mix.exs"])
        ) ++
          [%{"filename" => ".changes/shop_ui/0.3.0.md", "status" => "added", "patch" => "+x"}]

      mock_pull(pull())
      mock_role("admin")
      mock_files(files)
      mock_pins_and_tags()

      assert Merged.merged(dir, @repository, @commit, mocks()) ==
               {:error,
                [
                  "pull request 12 adds notes of shop_ui at more than one version",
                  "pull request 12 adds no notes of shop 0.5.0, the version of its branch",
                  "pull request 12 has .changes/unreleased/shop-a.yaml removed, which is no " <>
                    "fragment the release removes or notes it adds",
                  "pull request 12 changes packages/shop_ui/mix.exs beyond its version lines",
                  "packages/shop_ui/mix.exs holds 0.2.1, not 0.3.0"
                ]}
    end
  end

  describe "a file that holds the lines of two projects (T-40)" do
    test "passes a release that moves both projects of a file, each line to its own version",
         %{tmp_dir: dir} do
      dir
      |> write_tagged!(%{"shop" => "0.5.0", "shop_ui" => "0.2.1", "shop_api" => "0.9.0"})
      |> write_requirement!("0.5.0")

      mock_pull(pull())
      mock_role("admin")
      mock_files(with_ui(tagged_files(), ui_patch([{"0.2.0", "0.2.1"}], {"0.4.0", "0.5.0"})))
      mock_pins_and_tags()

      assert Merged.merged(dir, @repository, @commit, mocks()) == {:ok, released()}
    end

    test "passes a release that raises a requirement in the file of a project it leaves out",
         %{tmp_dir: dir} do
      dir
      |> write_tagged!(%{"shop" => "0.5.0", "shop_ui" => "0.2.0", "shop_api" => "0.9.0"})
      |> write_requirement!("0.5.0")

      mock_pull(pull())
      mock_role("admin")
      mock_files(engine_only(ui_patch([], {"0.4.0", "0.5.0"})))
      mock_pins_and_tags()

      assert Merged.merged(dir, @repository, @commit, mocks()) == {:ok, released()}
    end

    test "refuses a change to the line of a project the release leaves out, in a file it changes",
         %{tmp_dir: dir} do
      dir
      |> write_tagged!(%{"shop" => "0.5.0", "shop_ui" => "0.2.0", "shop_api" => "0.9.0"})
      |> write_requirement!("0.5.0")

      mock_pull(pull())
      mock_role("admin")
      mock_files(engine_only(ui_patch([{"0.2.0", "0.2.1"}], {"0.4.0", "0.5.0"})))
      mock_pins_and_tags()

      assert Merged.merged(dir, @repository, @commit, mocks()) ==
               {:error,
                ["pull request 12 changes packages/shop_ui/mix.exs beyond its version lines"]}
    end

    test "refuses a removed line of a project the release leaves out, replaced by a moved one",
         %{tmp_dir: dir} do
      dir
      |> write_tagged!(%{"shop" => "0.5.0", "shop_ui" => "0.2.0", "shop_api" => "0.9.0"})
      |> write_requirement!("0.4.0")

      requirement = &String.replace(requirement_line(), "{version}", &1)
      mix = Path.join(dir, "packages/shop_ui/mix.exs")
      File.write!(mix, requirement.("0.4.0") <> "\n" <> requirement.("0.5.0") <> "\n")

      ui = %{
        "filename" => "packages/shop_ui/mix.exs",
        "status" => "modified",
        "patch" => "@@ -1,2 +1,2 @@\n-  @version \"0.2.0\"\n+" <> requirement.("0.5.0")
      }

      mock_pull(pull())
      mock_role("admin")
      mock_files(engine_only(ui))
      mock_pins_and_tags()

      assert Merged.merged(dir, @repository, @commit, mocks()) ==
               {:error,
                [
                  "pull request 12 removes a line of packages/shop_ui/mix.exs that is no version " <>
                    "line of a project it releases",
                  "packages/shop_ui/mix.exs: the line `#{requirement_line()}` is found 2 times, " <>
                    "not once"
                ]}
    end

    test "refuses a requirement left as it was, or moved back, when its project moves",
         %{tmp_dir: dir} do
      dir
      |> write_tagged!(%{"shop" => "0.5.0", "shop_ui" => "0.2.1", "shop_api" => "0.9.0"})
      |> write_requirement!("0.4.0")

      mock_pull(pull())
      mock_role("admin")
      mock_files(tagged_files())
      mock_pins_and_tags()

      assert Merged.merged(dir, @repository, @commit, mocks()) ==
               {:error,
                [
                  "pull request 12 changes packages/shop_ui/mix.exs beyond its version lines",
                  "packages/shop_ui/mix.exs holds 0.4.0, not 0.5.0"
                ]}

      write(
        dir,
        "packages/shop_ui/mix.exs",
        "  @version \"0.2.1\"\n" <> String.replace(requirement_line(), "{version}", "0.5.0")
      )

      mock_pull(pull())
      mock_role("admin")
      mock_files(with_ui(tagged_files(), ui_patch([{"0.2.0", "0.2.1"}], {"0.6.0", "0.5.0"})))
      mock_pins_and_tags()

      assert Merged.merged(dir, @repository, @commit, mocks()) ==
               {:error,
                [
                  "pull request 12 moves packages/shop_ui/mix.exs from 0.6.0 to 0.5.0, " <>
                    "which is not above it"
                ]}
    end
  end

  defp released, do: %{component: "shop", version: "0.5.0", tag: "v0.5.0", pull_request: 12}

  # shop_ui's `mix.exs` in the pull request: its own version lines, then its requirement's.
  defp ui_patch(own, {from, to}) do
    requirement = requirement_line()

    lines =
      Enum.flat_map(own, fn {old, new} ->
        ["-  @version \"#{old}\"", "+  @version \"#{new}\""]
      end) ++
        [
          "-" <> String.replace(requirement, "{version}", from),
          "+" <> String.replace(requirement, "{version}", to)
        ]

    %{
      "filename" => "packages/shop_ui/mix.exs",
      "status" => "modified",
      "patch" => Enum.join(["@@ -1,2 +1,2 @@" | lines], "\n")
    }
  end

  defp with_ui(files, ui),
    do: Enum.map(files, &if(&1["filename"] == ui["filename"], do: ui, else: &1))

  # A release of shop alone, which still raises shop_ui's requirement on it.
  defp engine_only(ui) do
    Enum.reject(
      tagged_files(),
      &(&1["filename"] in [
          "packages/shop_ui/CHANGELOG.md",
          ".changes/shop_ui/0.2.1.md",
          "packages/shop_ui/mix.exs"
        ])
    ) ++ [ui]
  end

  defp tagged_files do
    [
      %{"filename" => "packages/shop/CHANGELOG.md", "status" => "modified", "patch" => "+x"},
      %{"filename" => "packages/shop_ui/CHANGELOG.md", "status" => "modified", "patch" => "+x"},
      %{"filename" => ".changes/shop/0.5.0.md", "status" => "added", "patch" => "+x"},
      %{"filename" => ".changes/shop_ui/0.2.1.md", "status" => "added", "patch" => "+x"},
      %{"filename" => ".changes/unreleased/shop-a.yaml", "status" => "removed", "patch" => "-x"},
      version_file("shop", "0.4.0", "0.5.0"),
      version_file("shop_ui", "0.2.0", "0.2.1")
    ]
  end

  defp version_file(project, from, to) do
    %{
      "filename" => "packages/#{project}/mix.exs",
      "status" => "modified",
      "patch" => "@@ -1 +1 @@\n-  @version \"#{from}\"\n+  @version \"#{to}\""
    }
  end

  # As `commits/{sha}/pulls` answers: without `merged_by`, which `pulls/{n}` adds.
  defp pull do
    %{
      "number" => 12,
      "merged_at" => "2026-11-28T10:00:00Z",
      "merge_commit_sha" => @commit,
      "base" => %{"ref" => "main"},
      "head" => %{"ref" => "release/shop-0.5.0", "repo" => %{"full_name" => @repository}}
    }
  end

  defp mock_pull(pull, full \\ nil) do
    expect(GitHubMock, :commit_pulls, fn @repository, @commit -> {:ok, [pull]} end)
    full = full || Map.put(pull, "merged_by", %{"login" => "maintainer"})
    stub(GitHubMock, :pull, fn @repository, 12 -> {:ok, full} end)
  end

  defp mock_role(role),
    do: expect(GitHubMock, :permission, fn @repository, "maintainer" -> {:ok, role} end)

  defp mock_files(files),
    do: expect(GitHubMock, :pull_files, fn @repository, 12 -> {:ok, files} end)

  defp mock_pins_and_tags(own \\ %{"v0.4.0" => tagged()}) do
    expect(GitMock, :tags, 2, fn
      @tools -> {:ok, %{"ehos_platform-v0.21.0" => tagged()}}
      @repository -> {:ok, own}
    end)

    expect(GitHubMock, :rulesets, fn @tools -> {:ok, [protecting(["ehos_platform-v"])]} end)
  end

  defp fragment_text(project) do
    """
    project: #{project}
    kind: Fixed
    body: A thing
    custom:
        Breaking: "No"
        Issue: EmpoweredHouse/eh-os#7
    """
  end

  defp mocks, do: [git: GitMock, github: GitHubMock]
end
