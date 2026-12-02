defmodule EhosRelease.ReleaseRepo do
  @moduledoc false

  # A caller's checkout of one component, `shop`, for the tests of the stages: its
  # configuration, changie's, a version file, a pin into ehos-tools and its workflows.

  @fixture Path.expand("../fixtures/changie", __DIR__)

  @config %{
    "components" => %{
      "shop" => %{
        "tag_prefix" => "v",
        "changie_projects" => ["shop"],
        "changelogs" => ["packages/shop/CHANGELOG.md"],
        "version_files" => [
          %{"path" => "packages/shop/mix.exs", "line" => ~s(  @version "{version}")}
        ],
        "pins" => [
          %{"kind" => "json", "path" => "packages/shop/priv/pins.json"},
          %{"kind" => "workflows", "path" => ".github/workflows"}
        ]
      }
    }
  }

  def tagged, do: String.duplicate("a", 40)

  def write!(dir, version) do
    File.cp_r!(@fixture, dir)
    write(dir, ".github/ehos-release.json", JSON.encode!(@config))

    write(
      dir,
      "packages/shop/mix.exs",
      "defmodule Shop.MixProject do\n  @version \"#{version}\"\nend\n"
    )

    write(dir, "packages/shop/CHANGELOG.md", "# Changelog\n")

    write(
      dir,
      "packages/shop/priv/pins.json",
      ~s({"ehos_platform": {"repository": "EmpoweredHouse/ehos-tools", "path": "packages/ehos_platform", "ref": "#{tagged()}"}})
    )

    write(dir, ".github/workflows/ci.yml", "jobs:\n  test:\n    runs-on: ubuntu-24.04\n")
    dir
  end

  # T-38: `shop` of three packages, each at its own version, its tag following `shop`'s.
  @projects ~w(shop shop_ui shop_api)

  def write_tagged!(dir, versions) do
    write!(dir, versions["shop"])

    changie =
      dir
      |> Path.join(".changie.yaml")
      |> File.read!()
      |> Kernel.<>("""
        - label: shop_api
          key: shop_api
          changelog: packages/shop_api/CHANGELOG.md
      """)

    write(dir, ".changie.yaml", changie)

    component =
      @config["components"]["shop"]
      |> Map.merge(%{
        "changie_projects" => @projects,
        "changelogs" => Enum.map(@projects, &"packages/#{&1}/CHANGELOG.md"),
        "tag_project" => "shop",
        "tag_project_alone" => "Released with {released}; nothing in shop changed.",
        "version_files" =>
          Enum.map(@projects, fn project ->
            %{
              "path" => "packages/#{project}/mix.exs",
              "line" => ~s(  @version "{version}"),
              "project" => project
            }
          end)
      })

    write(
      dir,
      ".github/ehos-release.json",
      JSON.encode!(%{"components" => %{"shop" => component}})
    )

    for project <- ~w(shop_ui shop_api) do
      write(dir, "packages/#{project}/mix.exs", "  @version \"#{versions[project]}\"\n")
      write(dir, "packages/#{project}/CHANGELOG.md", "# Changelog\n")
    end

    dir
  end

  # T-40, T-44: `shop_ui` requires `shop`, on a line of its own `mix.exs` that carries `shop`'s
  # version; `required_by` says whose file it is.
  @requirement ~s(  @shop_requirement "~> {version}")

  def requirement_line, do: @requirement

  def write_requirement!(dir, required), do: write_requirement!(dir, "shop_ui", "shop", required)

  def write_requirement!(dir, by, project, required) do
    line = requirement_line(project)
    config = dir |> Path.join(".github/ehos-release.json") |> File.read!() |> JSON.decode!()

    config =
      update_in(config, ["components", "shop", "version_files"], fn files ->
        files ++
          [
            %{
              "path" => "packages/#{by}/mix.exs",
              "line" => line,
              "project" => project,
              "required_by" => by
            }
          ]
      end)

    write(dir, ".github/ehos-release.json", JSON.encode!(config))

    mix = Path.join(dir, "packages/#{by}/mix.exs")
    File.write!(mix, File.read!(mix) <> String.replace(line, "{version}", required) <> "\n")
    dir
  end

  def requirement_line(project), do: ~s(  @#{project}_requirement "~> {version}")

  def fragment!(dir, name, kind \\ "Added", project \\ "shop") do
    write(dir, ".changes/unreleased/#{name}", """
    project: #{project}
    kind: #{kind}
    body: A thing
    time: 2026-11-28T10:00:00.000000+01:00
    custom:
        Breaking: "No"
        Issue: EmpoweredHouse/eh-os#7
    """)
  end

  def write(dir, path, contents) do
    path = Path.join(dir, path)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, contents)
  end

  def protecting(prefixes) do
    %{
      "target" => "tag",
      "enforcement" => "active",
      "bypass_actors" => [],
      "rules" => [%{"type" => "update"}, %{"type" => "deletion"}],
      "conditions" => %{
        "ref_name" => %{"include" => Enum.map(prefixes, &"refs/tags/#{&1}*"), "exclude" => []}
      }
    }
  end
end
