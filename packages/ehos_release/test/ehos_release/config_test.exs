defmodule EhosRelease.ConfigTest do
  use ExUnit.Case, async: true

  alias EhosRelease.Config
  alias EhosRelease.Config.Component

  @component %{
    "tag_prefix" => "ehos_release-v",
    "changie_projects" => ["ehos_release"],
    "changelogs" => ["packages/ehos_release/CHANGELOG.md"],
    "version_files" => [
      %{"path" => "packages/ehos_release/mix.exs", "line" => ~s(  @version "{version}")}
    ],
    "pins" => [
      %{"kind" => "mix_lock", "path" => "packages/ehos_release/mix.lock"},
      %{"kind" => "workflows", "path" => ".github/workflows"}
    ]
  }

  test "reads each component with its prefix, projects, changelogs, version files and pins" do
    assert Config.parse(json(%{"ehos_release" => @component})) ==
             {:ok,
              %Config{
                components: %{
                  "ehos_release" => %Component{
                    name: "ehos_release",
                    tag_prefix: "ehos_release-v",
                    changie_projects: ["ehos_release"],
                    changelogs: ["packages/ehos_release/CHANGELOG.md"],
                    version_files: [
                      %{path: "packages/ehos_release/mix.exs", line: ~s(  @version "{version}")}
                    ],
                    pins: [
                      %{kind: "mix_lock", path: "packages/ehos_release/mix.lock"},
                      %{kind: "workflows", path: ".github/workflows"}
                    ]
                  }
                }
              }}
  end

  test "lists every place the components pin, each once" do
    other = Map.put(@component, "pins", [%{"kind" => "workflows", "path" => ".github/workflows"}])
    {:ok, config} = Config.parse(json(%{"ehos_release" => @component, "other" => other}))

    assert Config.pin_sources(config) == [
             %{kind: "mix_lock", path: "packages/ehos_release/mix.lock"},
             %{kind: "workflows", path: ".github/workflows"}
           ]
  end

  test "names the components there are when asked for another" do
    {:ok, config} = Config.parse(json(%{"ehos_release" => @component}))

    assert Config.component(config, "ehosctl") ==
             {:error, ~s("ehosctl" is not a component of .github/ehos-release.json: ehos_release)}
  end

  test "refuses a file that leaves the repository, a line without one {version}, or an unknown kind" do
    assert refusal(%{"changelogs" => ["../CHANGELOG.md"]}) ==
             ".github/ehos-release.json: c's changelogs leaves the repository"

    assert refusal(%{"version_files" => [%{"path" => "/etc/passwd", "line" => "{version}"}]}) ==
             ".github/ehos-release.json: c's /etc/passwd leaves the repository"

    assert refusal(%{"version_files" => [%{"path" => "mix.exs", "line" => "@version"}]}) ==
             ".github/ehos-release.json: c's line for mix.exs does not hold {version} exactly once"

    assert refusal(%{"pins" => [%{"kind" => "shell", "path" => "x"}]}) ==
             ".github/ehos-release.json: c's pins need a kind " <>
               "(mix_lock, workflows, claude_settings, json) and a path each"

    assert refusal(%{"tag_prefix" => "v;rm"}) ==
             ".github/ehos-release.json: c's tag_prefix is not a tag prefix"
  end

  test "refuses what is not JSON, has no components, or a component name that is not one" do
    assert Config.parse("{") == {:error, ".github/ehos-release.json is not valid JSON"}
    assert Config.parse("[]") == {:error, ".github/ehos-release.json has no object `components`"}

    assert Config.parse(json(%{"Bad Name" => @component})) ==
             {:error, ~s("Bad Name" is not a component name)}
  end

  describe "a component whose tag follows one of its projects (T-38)" do
    @tagged Map.merge(@component, %{
              "changie_projects" => ["engine", "web"],
              "changelogs" => ["engine/CHANGELOG.md", "web/CHANGELOG.md"],
              "tag_project" => "engine",
              "tag_project_alone" => "Released with {released}.",
              "version_files" => [
                %{
                  "path" => "engine/mix.exs",
                  "line" => "@version {version}",
                  "project" => "engine"
                },
                %{"path" => "web/mix.exs", "line" => "@version {version}", "project" => "web"}
              ]
            })

    test "reads the tag project, its sentence, and each version file's project" do
      {:ok, config} = Config.parse(json(%{"c" => @tagged}))

      assert Map.take(config.components["c"], [:tag_project, :tag_project_alone, :version_files]) ==
               %{
                 tag_project: "engine",
                 tag_project_alone: "Released with {released}.",
                 version_files: [
                   %{path: "engine/mix.exs", line: "@version {version}", project: "engine"},
                   %{path: "web/mix.exs", line: "@version {version}", project: "web"}
                 ]
               }
    end

    test "refuses a tag project outside the changie projects, or without a sentence" do
      assert refusal(Map.put(@tagged, "tag_project", "graph")) ==
               ".github/ehos-release.json: c's tag_project is not one of its changie_projects"

      assert refusal(Map.delete(@tagged, "tag_project_alone")) ==
               ".github/ehos-release.json: c names a tag_project, and no sentence in " <>
                 "tag_project_alone"

      assert refusal(
               @tagged
               |> Map.delete("tag_project")
               |> Map.delete("version_files")
               |> Map.put("version_files", @component["version_files"])
             ) ==
               ".github/ehos-release.json: c has tag_project_alone without a tag_project"
    end

    test "refuses a version file without a project, one of another component, or a project " <>
           "without one" do
      [engine, web] = @tagged["version_files"]

      assert refusal(%{@tagged | "version_files" => [engine, Map.delete(web, "project")]}) ==
               ".github/ehos-release.json: c's web/mix.exs names no project"

      assert refusal(%{@tagged | "version_files" => [engine, %{web | "project" => "graph"}]}) ==
               ".github/ehos-release.json: c's version_files name projects outside its " <>
                 "changie_projects: graph"

      assert refusal(%{@tagged | "version_files" => [engine]}) ==
               ".github/ehos-release.json: c has no version file for web"

      assert refusal(Map.put(@component, "version_files", [engine])) ==
               ".github/ehos-release.json: c's engine/mix.exs names a project, and c no " <>
                 "tag_project"
    end
  end

  describe "a file that holds the lines of several projects (T-40, T-44)" do
    @requirement %{
      "path" => "web/mix.exs",
      "line" => "@engine_requirement ~> {version}",
      "project" => "engine",
      "required_by" => "web"
    }

    test "reads a file whose lines carry two projects' versions, the requirement with the " <>
           "project that requires it" do
      tagged = Map.update!(@tagged, "version_files", &(&1 ++ [@requirement]))
      {:ok, config} = Config.parse(json(%{"c" => tagged}))

      assert config.components["c"].version_files == [
               %{path: "engine/mix.exs", line: "@version {version}", project: "engine"},
               %{path: "web/mix.exs", line: "@version {version}", project: "web"},
               %{
                 path: "web/mix.exs",
                 line: "@engine_requirement ~> {version}",
                 project: "engine",
                 required_by: "web"
               }
             ]
    end

    test "refuses a file with the lines of two projects that names no project requiring one" do
      tagged =
        Map.update!(@tagged, "version_files", &(&1 ++ [Map.delete(@requirement, "required_by")]))

      assert refusal(tagged) ==
               ".github/ehos-release.json: c's web/mix.exs holds the lines of engine and web: " <>
                 "name the project that requires each line of another project, required_by"
    end

    test "refuses a requirement that names a project other than its file's, or its own project" do
      other =
        Map.update!(
          @tagged,
          "version_files",
          &(&1 ++ [%{@requirement | "required_by" => "engine"}])
        )

      assert refusal(other) ==
               ".github/ehos-release.json: c's web/mix.exs requires engine for engine, " <>
                 "which is not the project whose version line the file holds"

      outside =
        Map.update!(
          @tagged,
          "version_files",
          &(&1 ++ [%{@requirement | "required_by" => "graph"}])
        )

      assert refusal(outside) ==
               ".github/ehos-release.json: c's web/mix.exs requires engine for graph, " <>
                 "which is not the project whose version line the file holds"
    end

    test "refuses a requirement on a project outside the component, or on itself" do
      outside =
        Map.update!(@tagged, "version_files", &(&1 ++ [%{@requirement | "project" => "engin"}]))

      assert refusal(outside) ==
               ".github/ehos-release.json: c's version_files name projects outside its " <>
                 "changie_projects: engin"

      itself =
        Map.update!(@tagged, "version_files", &(&1 ++ [%{@requirement | "project" => "web"}]))

      assert refusal(itself) ==
               ".github/ehos-release.json: c's web/mix.exs has web require itself"
    end

    test "refuses a requirement of the tag project, whose version no requirement moves" do
      engine = %{
        "path" => "engine/mix.exs",
        "line" => "@web_requirement ~> {version}",
        "project" => "web",
        "required_by" => "engine"
      }

      assert refusal(Map.update!(@tagged, "version_files", &(&1 ++ [engine]))) ==
               ".github/ehos-release.json: c's engine/mix.exs requires web for the tag project " <>
                 "engine, whose version no requirement moves"
    end

    test "refuses two lines of one project's requirement on another" do
      readme = %{@requirement | "line" => "@engine ~> {version}"}

      assert refusal(Map.update!(@tagged, "version_files", &(&1 ++ [@requirement, readme]))) ==
               ".github/ehos-release.json: c names more than one line of web's requirement on " <>
                 "engine"
    end

    test "refuses required_by in a component without a tag project" do
      [file] = @component["version_files"]

      assert refusal(%{@component | "version_files" => [Map.put(file, "required_by", "c")]}) ==
               ".github/ehos-release.json: c's #{file["path"]} names required_by, and c no " <>
                 "tag_project"
    end

    test "refuses a line of a file named twice, with or without a tag project" do
      assert refusal(Map.update!(@tagged, "version_files", &(&1 ++ [@requirement, @requirement]))) ==
               ".github/ehos-release.json: c names a line of web/mix.exs twice"

      [file] = @component["version_files"]

      assert refusal(%{@component | "version_files" => [file, file]}) ==
               ".github/ehos-release.json: c names a line of #{file["path"]} twice"
    end
  end

  defp refusal(fields) do
    {:error, reason} = Config.parse(json(%{"c" => Map.merge(@component, fields)}))
    reason
  end

  defp json(components), do: JSON.encode!(%{"components" => components})
end
