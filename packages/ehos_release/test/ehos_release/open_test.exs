defmodule EhosRelease.OpenTest do
  use ExUnit.Case, async: true

  import Hammox
  import EhosRelease.ReleaseRepo

  alias EhosRelease.{ChangieMock, GitHubMock, GitMock, Open}

  setup :verify_on_exit!

  @moduletag :tmp_dir

  @repository "EmpoweredHouse/shop"
  @tools "EmpoweredHouse/ehos-tools"

  test "prepares the release at the floor of its fragments: the patch, the description, the branch",
       %{tmp_dir: dir} do
    write!(dir, "0.4.0")
    fragment!(dir, "shop-a.yaml")
    fragment!(dir, "shop_ui-other.yaml", "Fixed", "shop_ui")

    mock_checks(dir, "0.5.0")
    mock_release(dir, "0.5.0")
    expect(GitHubMock, :issue_state, fn "EmpoweredHouse/eh-os", 7 -> {:ok, "open"} end)

    assert {:ok, release} = Open.open(dir, @repository, "shop", nil, mocks())

    assert Map.delete(release, :description) == %{
             component: "shop",
             version: "0.5.0",
             tag: "v0.5.0",
             branch: "release/shop-0.5.0",
             patch: "the patch"
           }

    assert release.description =~ "- EmpoweredHouse/eh-os#7: open, so its work is unfinished"
    assert release.description =~ "`packages/shop/CHANGELOG.md`:\n\n## [0.5.0] - 2026-11-28\n"
    assert release.description =~ "\n## Review\n"
    assert File.read!(Path.join(dir, "packages/shop/mix.exs")) =~ ~s(  @version "0.5.0"\n)
  end

  test "takes the maintainer's version above the floor, and shows an issue it cannot read as unknown",
       %{tmp_dir: dir} do
    write!(dir, "0.4.0")
    fragment!(dir, "shop-a.yaml")
    mock_checks(dir, "0.5.0")
    mock_release(dir, "1.0.0")
    expect(GitHubMock, :issue_state, fn _repository, 7 -> {:error, "answered 404"} end)

    assert {:ok, %{version: "1.0.0", description: description}} =
             Open.open(dir, @repository, "shop", "1.0.0", mocks())

    assert description =~ "- EmpoweredHouse/eh-os#7: unknown, as the workflow could not read it"
  end

  test "refuses a version below the floor, and changes nothing", %{tmp_dir: dir} do
    write!(dir, "0.4.0")
    fragment!(dir, "shop-a.yaml")
    mock_checks(dir, "0.5.0")

    assert Open.open(dir, @repository, "shop", "0.4.1", mocks()) ==
             {:error, ["the version 0.4.1 is below 0.5.0, the floor its fragments give"]}

    assert File.read!(Path.join(dir, "packages/shop/mix.exs")) =~ ~s(  @version "0.4.0"\n)
  end

  test "names every refusal at once: no fragment, an untagged pin, a workflow with the key",
       %{tmp_dir: dir} do
    write!(dir, "0.4.0")
    write(dir, ".github/workflows/leak.yml", "jobs:\n  x:\n    environment: release-app\n")

    expect(ChangieMock, :next, fn ^dir, "shop" -> :none end)
    mock_tags(%{})
    expect(GitHubMock, :rulesets, fn @tools -> {:ok, [protecting(["ehos_platform-v"])]} end)

    assert Open.open(dir, @repository, "shop", nil, mocks()) ==
             {:error,
              [
                "shop has no changelog fragment, so there is nothing to release",
                "packages/shop/priv/pins.json: ehos_platform pins #{@tools} " <>
                  "packages/ehos_platform at #{tagged()}, which no protected tag " <>
                  "ehos_platform-vX.Y.Z names",
                ".github/workflows/leak.yml names the release App's key or the environment " <>
                  "release-app, which only release-pull-request.yml may"
              ]}
  end

  test "names the version file it could not write", %{tmp_dir: dir} do
    write!(dir, "0.4.0")
    fragment!(dir, "shop-a.yaml")
    mix_exs = Path.join(dir, "packages/shop/mix.exs")
    File.chmod!(mix_exs, 0o444)
    on_exit(fn -> File.chmod(mix_exs, 0o644) end)
    mock_checks(dir, "0.5.0")

    expect(ChangieMock, :batch, fn ^dir, "shop", "0.5.0" -> :ok end)
    expect(ChangieMock, :merge, fn ^dir -> :ok end)

    assert Open.open(dir, @repository, "shop", nil, mocks()) ==
             {:error, ["packages/shop/mix.exs: it could not be written"]}
  end

  test "refuses to write through a symbolic link the checkout holds", %{tmp_dir: dir} do
    write!(dir, "0.4.0")
    fragment!(dir, "shop-a.yaml")
    outside = Path.join(dir, "../outside-#{System.unique_integer([:positive])}")
    File.mkdir_p!(outside)
    File.rename!(Path.join(dir, "packages/shop"), Path.join(outside, "shop"))
    File.ln_s!(Path.join(outside, "shop"), Path.join(dir, "packages/shop"))
    mock_checks(dir, "0.5.0")

    assert Open.open(dir, @repository, "shop", nil, mocks()) ==
             {:error,
              ["packages/shop is a symbolic link, which a release does not write through"]}
  end

  test "refuses a link at another project's changelog, which changie merge writes too",
       %{tmp_dir: dir} do
    write!(dir, "0.4.0")
    fragment!(dir, "shop-a.yaml")
    outside = Path.join(dir, "../outside-#{System.unique_integer([:positive])}")
    File.mkdir_p!(outside)
    File.write!(Path.join(outside, "script.sh"), "")
    File.mkdir_p!(Path.join(dir, "packages/shop_ui"))
    File.ln_s!(Path.join(outside, "script.sh"), Path.join(dir, "packages/shop_ui/CHANGELOG.md"))
    mock_checks(dir, "0.5.0")

    assert Open.open(dir, @repository, "shop", nil, mocks()) ==
             {:error,
              [
                "packages/shop_ui/CHANGELOG.md is a symbolic link, which a release does not " <>
                  "write through"
              ]}
  end

  test "refuses fragments anywhere but .changes/, the one directory the release may change",
       %{tmp_dir: dir} do
    write!(dir, "0.4.0")

    write(dir, ".changie.yaml", """
    changesDir: lib
    unreleasedDir: unreleased
    projects:
      - key: shop
        changelog: packages/shop/CHANGELOG.md
    """)

    assert Open.open(dir, @repository, "shop", nil, mocks()) ==
             {:error,
              [
                ~s(.changie.yaml's changesDir is "lib", not .changes, the one directory of ) <>
                  "fragments a release may change"
              ]}
  end

  test "refuses a component whose changelogs are not its changie projects'", %{tmp_dir: dir} do
    write!(dir, "0.4.0")

    write(dir, ".changie.yaml", """
    changesDir: .changes
    unreleasedDir: unreleased
    projects:
      - key: shop
        changelog: elsewhere/CHANGELOG.md
    """)

    assert Open.open(dir, @repository, "shop", nil, mocks()) ==
             {:error,
              ["shop's changelogs are not those of its changie projects: elsewhere/CHANGELOG.md"]}
  end

  test "gives every project of a component without a tag project the highest of their floors, " <>
         "and lists no versions of its own",
       %{tmp_dir: dir} do
    write!(dir, "0.4.0")

    config =
      dir
      |> Path.join(".github/ehos-release.json")
      |> File.read!()
      |> JSON.decode!()
      |> update_in(["components", "shop"], fn shop ->
        %{
          shop
          | "changie_projects" => ["shop", "shop_ui"],
            "changelogs" => ["packages/shop/CHANGELOG.md", "packages/shop_ui/CHANGELOG.md"]
        }
      end)

    write(dir, ".github/ehos-release.json", JSON.encode!(config))
    fragment!(dir, "shop-a.yaml")
    fragment!(dir, "shop_ui-b.yaml", "Added", "shop_ui")

    expect(ChangieMock, :next, 2, fn
      ^dir, "shop" -> {:ok, "0.4.1"}
      ^dir, "shop_ui" -> {:ok, "0.5.0"}
    end)

    mock_pins_and_tags()
    mock_batches(dir, [{"shop", "0.5.0"}, {"shop_ui", "0.5.0"}])
    expect(GitHubMock, :issue_state, fn _repository, 7 -> {:ok, "closed"} end)

    assert {:ok, %{version: "0.5.0", tag: "v0.5.0", description: description}} =
             Open.open(dir, @repository, "shop", nil, mocks())

    refute description =~ "at its own version"
    assert File.read!(Path.join(dir, "packages/shop/mix.exs")) =~ ~s(  @version "0.5.0"\n)
  end

  describe "a component whose packages keep their own versions, under the tag project's tag" do
    @versions %{"shop" => "0.4.0", "shop_ui" => "0.2.0", "shop_api" => "0.9.0"}

    test "releases each project with fragments at its own version, and leaves the others",
         %{tmp_dir: dir} do
      write_tagged!(dir, @versions)
      fragment!(dir, "shop-a.yaml")
      fragment!(dir, "shop_ui-b.yaml", "Fixed", "shop_ui")

      mock_floors(dir, %{"shop" => {:ok, "0.5.0"}, "shop_ui" => {:ok, "0.2.1"}})
      mock_pins_and_tags()
      mock_batches(dir, [{"shop", "0.5.0"}, {"shop_ui", "0.2.1"}])
      expect(GitHubMock, :issue_state, fn "EmpoweredHouse/eh-os", 7 -> {:ok, "closed"} end)

      assert {:ok, release} = Open.open(dir, @repository, "shop", nil, mocks())

      assert {release.version, release.tag, release.branch} ==
               {"0.5.0", "v0.5.0", "release/shop-0.5.0"}

      assert release.description =~
               "It releases each project at its own version:\n\n- `shop` 0.5.0\n- `shop_ui` 0.2.1\n"

      assert versions(dir) == %{"shop" => "0.5.0", "shop_ui" => "0.2.1", "shop_api" => "0.9.0"}
    end

    test "moves a project with no fragment whose requirement on the tag project it raises, by " <>
           "a minor marked breaking (T-40, T-44; ehos_contract#729)",
         %{tmp_dir: dir} do
      dir |> write_tagged!(@versions) |> write_requirement!("0.4.0")
      fragment!(dir, "shop-a.yaml")

      mock_floors(dir, %{"shop" => {:ok, "0.5.0"}})
      expect(ChangieMock, :latest, fn ^dir, "shop_ui" -> {:ok, "0.2.0"} end)
      mock_pins_and_tags()
      mock_batches(dir, [{"shop", "0.5.0"}, {"shop_ui", "0.3.0"}])
      expect(GitHubMock, :issue_state, fn _repository, 7 -> {:ok, "closed"} end)

      assert {:ok, %{version: "0.5.0", description: description}} =
               Open.open(dir, @repository, "shop", nil, mocks())

      assert description =~
               "It releases each project at its own version:\n\n- `shop` 0.5.0\n- `shop_ui` 0.3.0\n"

      assert File.read!(Path.join(dir, "packages/shop_ui/mix.exs")) ==
               "  @version \"0.3.0\"\n" <>
                 String.replace(requirement_line(), "{version}", "0.5.0") <> "\n"

      assert moved(dir, "shop_ui", "shop") == """
             project: "shop_ui"
             kind: "Changed"
             body: "Requires `shop` 0.5.0 instead of 0.4.0."
             custom:
               Breaking: "Yes"
               Issue: "EmpoweredHouse/eh-os#7"
             """
    end

    test "moves the project that requires a patched project by a patch, not marked breaking",
         %{tmp_dir: dir} do
      dir |> write_tagged!(@versions) |> write_requirement!("0.4.0")
      fragment!(dir, "shop-a.yaml", "Fixed")

      mock_floors(dir, %{"shop" => {:ok, "0.4.1"}})
      expect(ChangieMock, :latest, fn ^dir, "shop_ui" -> {:ok, "0.2.0"} end)
      mock_pins_and_tags()
      mock_batches(dir, [{"shop", "0.4.1"}, {"shop_ui", "0.2.1"}])
      expect(GitHubMock, :issue_state, fn _repository, 7 -> {:ok, "closed"} end)

      assert {:ok, %{version: "0.4.1"}} = Open.open(dir, @repository, "shop", nil, mocks())
      assert versions(dir) == %{"shop" => "0.4.1", "shop_ui" => "0.2.1", "shop_api" => "0.9.0"}

      assert moved(dir, "shop_ui", "shop") == """
             project: "shop_ui"
             kind: "Changed"
             body: "Requires `shop` 0.4.1 instead of 0.4.0."
             custom:
               Breaking: "No"
               Issue: "EmpoweredHouse/eh-os#7"
             """
    end

    test "raises a project's own floor when its requirement needs more than its fragments give",
         %{tmp_dir: dir} do
      dir |> write_tagged!(@versions) |> write_requirement!("0.4.0")
      fragment!(dir, "shop-a.yaml")
      fragment!(dir, "shop_ui-b.yaml", "Fixed", "shop_ui")

      mock_floors(dir, %{"shop" => {:ok, "0.5.0"}, "shop_ui" => {:ok, "0.2.1"}})
      expect(ChangieMock, :latest, fn ^dir, "shop_ui" -> {:ok, "0.2.0"} end)
      mock_pins_and_tags()
      mock_batches(dir, [{"shop", "0.5.0"}, {"shop_ui", "0.3.0"}])
      expect(GitHubMock, :issue_state, fn _repository, 7 -> {:ok, "closed"} end)

      assert {:ok, %{version: "0.5.0"}} = Open.open(dir, @repository, "shop", nil, mocks())
      assert versions(dir) == %{"shop" => "0.5.0", "shop_ui" => "0.3.0", "shop_api" => "0.9.0"}
    end

    test "moves a project that requires a project moved for its own requirement, until nothing " <>
           "more moves",
         %{tmp_dir: dir} do
      dir
      |> write_tagged!(@versions)
      |> write_requirement!("0.4.0")
      |> write_requirement!("shop_api", "shop_ui", "0.2.0")

      fragment!(dir, "shop-a.yaml")

      mock_floors(dir, %{"shop" => {:ok, "0.5.0"}})

      expect(ChangieMock, :latest, 2, fn
        ^dir, "shop_ui" -> {:ok, "0.2.0"}
        ^dir, "shop_api" -> {:ok, "0.9.0"}
      end)

      mock_pins_and_tags()
      mock_batches(dir, [{"shop", "0.5.0"}, {"shop_api", "0.10.0"}, {"shop_ui", "0.3.0"}])
      expect(GitHubMock, :issue_state, fn _repository, 7 -> {:ok, "closed"} end)

      assert {:ok, %{version: "0.5.0"}} = Open.open(dir, @repository, "shop", nil, mocks())

      assert versions(dir) == %{"shop" => "0.5.0", "shop_ui" => "0.3.0", "shop_api" => "0.10.0"}

      assert moved(dir, "shop_api", "shop_ui") == """
             project: "shop_api"
             kind: "Changed"
             body: "Requires `shop_ui` 0.3.0 instead of 0.2.0."
             custom:
               Breaking: "Yes"
               Issue: "EmpoweredHouse/eh-os#7"
             """
    end

    test "releases a project with no release yet at its floor, whatever its requirement moves",
         %{tmp_dir: dir} do
      dir |> write_tagged!(@versions) |> write_requirement!("0.4.0")
      fragment!(dir, "shop-a.yaml")
      fragment!(dir, "shop_ui-b.yaml", "Fixed", "shop_ui")

      mock_floors(dir, %{"shop" => {:ok, "0.5.0"}, "shop_ui" => {:ok, "0.2.1"}})

      expect(ChangieMock, :latest, fn ^dir, "shop_ui" -> :none end)

      mock_pins_and_tags()
      mock_batches(dir, [{"shop", "0.5.0"}, {"shop_ui", "0.2.1"}])
      expect(GitHubMock, :issue_state, fn _repository, 7 -> {:ok, "closed"} end)

      assert {:ok, %{version: "0.5.0"}} = Open.open(dir, @repository, "shop", nil, mocks())
      assert versions(dir) == %{"shop" => "0.5.0", "shop_ui" => "0.2.1", "shop_api" => "0.9.0"}

      assert moved(dir, "shop_ui", "shop") == """
             project: "shop_ui"
             kind: "Changed"
             body: "Requires `shop` 0.5.0 instead of 0.4.0."
             custom:
               Breaking: "No"
               Issue: "EmpoweredHouse/eh-os#7"
             """
    end

    test "refuses when changie cannot read the latest release of a project that must move, " <>
           "though its fragments release it",
         %{tmp_dir: dir} do
      dir |> write_tagged!(@versions) |> write_requirement!("0.4.0")
      fragment!(dir, "shop-a.yaml")
      fragment!(dir, "shop_ui-b.yaml", "Fixed", "shop_ui")

      mock_floors(dir, %{"shop" => {:ok, "0.5.0"}, "shop_ui" => {:ok, "0.2.1"}})

      expect(ChangieMock, :latest, fn ^dir, "shop_ui" ->
        {:error, "changie latest of shop_ui failed"}
      end)

      mock_pins_and_tags()

      assert Open.open(dir, @repository, "shop", nil, mocks()) ==
               {:error, ["changie latest of shop_ui failed"]}
    end

    test "refuses a requirement that holds no version X.Y.Z", %{tmp_dir: dir} do
      dir |> write_tagged!(@versions) |> write_requirement!("0.4.0.1")
      fragment!(dir, "shop-a.yaml")

      mock_floors(dir, %{"shop" => {:ok, "0.5.0"}})
      mock_pins_and_tags()

      assert Open.open(dir, @repository, "shop", nil, mocks()) ==
               {:error,
                ["packages/shop_ui/mix.exs requires shop 0.4.0.1, which is not a version X.Y.Z"]}
    end

    test "refuses a requirement above the version the release gives its project",
         %{tmp_dir: dir} do
      dir |> write_tagged!(@versions) |> write_requirement!("0.6.0")
      fragment!(dir, "shop-a.yaml")

      mock_floors(dir, %{"shop" => {:ok, "0.5.0"}})
      mock_pins_and_tags()

      assert Open.open(dir, @repository, "shop", nil, mocks()) ==
               {:error,
                [
                  "packages/shop_ui/mix.exs requires shop 0.6.0, above 0.5.0, the version the " <>
                    "release gives it"
                ]}
    end

    test "refuses a fragment of its own name the checkout holds already", %{tmp_dir: dir} do
      dir |> write_tagged!(@versions) |> write_requirement!("0.4.0")
      fragment!(dir, "shop-a.yaml")
      # Of a project outside the component, whose name the release does not read.
      fragment!(dir, "ehos-release.shop_ui.requires.shop.yaml", "Fixed", "elsewhere")

      mock_floors(dir, %{"shop" => {:ok, "0.5.0"}})
      expect(ChangieMock, :latest, fn ^dir, "shop_ui" -> {:ok, "0.2.0"} end)
      mock_pins_and_tags()

      assert Open.open(dir, @repository, "shop", nil, mocks()) ==
               {:error,
                [
                  ".changes/unreleased/ehos-release.shop_ui.requires.shop.yaml exists, where " <>
                    "the release writes why shop_ui moves"
                ]}
    end

    test "moves the tag project by a patch, with the configured sentence, when only another " <>
           "project changed",
         %{tmp_dir: dir} do
      write_tagged!(dir, @versions)
      fragment!(dir, "shop_ui-b.yaml", "Fixed", "shop_ui")

      mock_floors(dir, %{"shop_ui" => {:ok, "0.2.1"}})
      expect(ChangieMock, :latest, fn ^dir, "shop" -> {:ok, "0.4.0"} end)
      mock_pins_and_tags()

      expect(ChangieMock, :batch_alone, fn ^dir,
                                           "shop",
                                           "0.4.1",
                                           ".changes/unreleased/ehos-release-shop.md",
                                           "Released with shop_ui 0.2.1; nothing in shop changed.\n" ->
        write(dir, ".changes/shop/0.4.1.md", "## [0.4.1] - 2026-11-29\n")
        :ok
      end)

      mock_batches(dir, [{"shop_ui", "0.2.1"}])
      expect(GitHubMock, :issue_state, fn _repository, 7 -> {:ok, "closed"} end)

      assert {:ok, %{version: "0.4.1", tag: "v0.4.1"}} =
               Open.open(dir, @repository, "shop", nil, mocks())

      assert versions(dir) == %{"shop" => "0.4.1", "shop_ui" => "0.2.1", "shop_api" => "0.9.0"}
    end

    test "takes the maintainer's version for the tag project alone", %{tmp_dir: dir} do
      write_tagged!(dir, @versions)
      fragment!(dir, "shop_ui-b.yaml", "Fixed", "shop_ui")

      mock_floors(dir, %{"shop_ui" => {:ok, "0.2.1"}})
      expect(ChangieMock, :latest, fn ^dir, "shop" -> {:ok, "0.4.0"} end)
      mock_pins_and_tags()

      expect(ChangieMock, :batch_alone, fn ^dir, "shop", "0.5.0", _header, _text ->
        write(dir, ".changes/shop/0.5.0.md", "## [0.5.0] - 2026-11-29\n")
        :ok
      end)

      mock_batches(dir, [{"shop_ui", "0.2.1"}])
      expect(GitHubMock, :issue_state, fn _repository, 7 -> {:ok, "closed"} end)

      assert {:ok, %{version: "0.5.0"}} = Open.open(dir, @repository, "shop", "0.5.0", mocks())
      assert versions(dir) == %{"shop" => "0.5.0", "shop_ui" => "0.2.1", "shop_api" => "0.9.0"}
    end

    test "names the tag after the tag project's version, when another project's is higher",
         %{tmp_dir: dir} do
      write_tagged!(dir, @versions)
      fragment!(dir, "shop-a.yaml", "Fixed")
      fragment!(dir, "shop_api-b.yaml", "Added", "shop_api")

      mock_floors(dir, %{"shop" => {:ok, "0.4.1"}, "shop_api" => {:ok, "0.10.0"}})
      mock_pins_and_tags()
      mock_batches(dir, [{"shop", "0.4.1"}, {"shop_api", "0.10.0"}])
      expect(GitHubMock, :issue_state, fn _repository, 7 -> {:ok, "closed"} end)

      assert {:ok, %{version: "0.4.1", tag: "v0.4.1"}} =
               Open.open(dir, @repository, "shop", nil, mocks())

      assert versions(dir) == %{"shop" => "0.4.1", "shop_ui" => "0.2.0", "shop_api" => "0.10.0"}
    end

    test "says the tag project's floor is a patch above its latest release when it has no " <>
           "fragment",
         %{tmp_dir: dir} do
      write_tagged!(dir, @versions)
      fragment!(dir, "shop_ui-b.yaml", "Fixed", "shop_ui")

      mock_floors(dir, %{"shop_ui" => {:ok, "0.2.1"}})
      expect(ChangieMock, :latest, fn ^dir, "shop" -> {:ok, "0.4.0"} end)
      mock_pins_and_tags()

      assert Open.open(dir, @repository, "shop", "0.4.0", mocks()) ==
               {:error,
                ["the version 0.4.0 is below 0.4.1, a patch above the latest release of shop"]}
    end

    test "refuses a header file of its own name the checkout holds already", %{tmp_dir: dir} do
      write_tagged!(dir, @versions)
      fragment!(dir, "shop_ui-b.yaml", "Fixed", "shop_ui")
      write(dir, ".changes/unreleased/ehos-release-shop.md", "x")

      mock_floors(dir, %{"shop_ui" => {:ok, "0.2.1"}})
      expect(ChangieMock, :latest, fn ^dir, "shop" -> {:ok, "0.4.0"} end)
      mock_pins_and_tags()

      assert Open.open(dir, @repository, "shop", nil, mocks()) ==
               {:error,
                [
                  ".changes/unreleased/ehos-release-shop.md exists, where the release writes " <>
                    "the section of shop"
                ]}
    end
  end

  defp mock_floors(dir, floors) do
    expect(ChangieMock, :next, 3, fn ^dir, project -> Map.get(floors, project, :none) end)
  end

  defp mock_pins_and_tags do
    mock_tags(%{"ehos_platform-v0.21.0" => tagged()})
    expect(GitHubMock, :rulesets, fn @tools -> {:ok, [protecting(["ehos_platform-v"])]} end)
  end

  defp mock_batches(dir, batches) do
    for {project, version} <- batches do
      expect(ChangieMock, :batch, fn ^dir, ^project, ^version ->
        write(dir, ".changes/#{project}/#{version}.md", "## [#{version}] - 2026-11-29\n")
        :ok
      end)
    end

    expect(ChangieMock, :merge, fn ^dir -> :ok end)
    expect(GitMock, :patch, fn ^dir -> {:ok, "the patch"} end)
  end

  defp moved(dir, by, project),
    do:
      File.read!(
        Path.join(dir, ".changes/unreleased/ehos-release.#{by}.requires.#{project}.yaml")
      )

  defp versions(dir) do
    Map.new(~w(shop shop_ui shop_api), fn project ->
      [version] =
        Regex.run(
          ~r/@version "([^"]+)"/,
          File.read!(Path.join(dir, "packages/#{project}/mix.exs")),
          capture: :all_but_first
        )

      {project, version}
    end)
  end

  defp mock_checks(dir, floor) do
    expect(ChangieMock, :next, fn ^dir, "shop" -> {:ok, floor} end)
    mock_tags(%{"ehos_platform-v0.21.0" => tagged()})
    expect(GitHubMock, :rulesets, fn @tools -> {:ok, [protecting(["ehos_platform-v"])]} end)
  end

  # The tags of the pinned producer, and of the component's own repository.
  defp mock_tags(producer) do
    expect(GitMock, :tags, 2, fn
      @tools -> {:ok, producer}
      @repository -> {:ok, %{"v0.4.0" => tagged()}}
    end)
  end

  defp mock_release(dir, version) do
    expect(ChangieMock, :batch, fn ^dir, "shop", ^version ->
      File.rm!(Path.join(dir, ".changes/unreleased/shop-a.yaml"))
      write(dir, ".changes/shop/#{version}.md", "## [#{version}] - 2026-11-28\n")
      :ok
    end)

    expect(ChangieMock, :merge, fn ^dir -> :ok end)
    expect(GitMock, :patch, fn ^dir -> {:ok, "the patch"} end)
  end

  defp mocks, do: [git: GitMock, github: GitHubMock, changie: ChangieMock]
end
