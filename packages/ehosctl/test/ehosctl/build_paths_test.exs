defmodule Ehosctl.BuildPathsTest do
  use Ehosctl.Case, async: true

  # Two workflows list what goes into the binary: ci.yml's `build` filter, which decides whether a
  # pull request builds it, and changelog.yml's `ehosctl_code`, which decides whether it asks for a
  # line in ehosctl's changelog. A path added to one alone leaves a change to the binary unbuilt or
  # unrecorded, with nothing failing (ehos-tools#545). They differ by ci.yml itself, which builds
  # the binary but is not in it. YAML is read with YamlElixir, which ehos_platform brings in every
  # environment, so Mix will not take it as a test-only dependency here.
  @root Path.expand("../../../..", __DIR__)
  @ci ".github/workflows/ci.yml"

  # The one path ehosctl releases that is not in its binary: a utility service's shared pipeline,
  # released with ehosctl's tag (T-27), asks for a changelog line and builds no binary.
  @released_beside ".github/workflows/ehos-service.yml"

  test "ci.yml's build filter and changelog.yml's ehosctl_code list the same paths" do
    build = filter(@ci, "build", "build")
    ehosctl_code = filter(".github/workflows/changelog.yml", "filter", "ehosctl_code")

    assert MapSet.new(build) == MapSet.new([@ci | List.delete(ehosctl_code, @released_beside)])
    assert @released_beside in ehosctl_code
    refute @ci in ehosctl_code
  end

  # A path dependency is compiled in, and ehosctl's mix.lock does not name it, so the filter has to.
  # ehos_tunnel was missing from its first day as one, with nothing failing.
  test "ci.yml's build filter lists the code of each path dependency" do
    build = filter(@ci, "build", "build")
    packages = for {_app, opts} <- Mix.Project.config()[:deps], is_list(opts), do: opts[:path]
    packages = for "../" <> package <- packages, do: "packages/#{package}"

    assert packages != []

    for package <- packages do
      assert "#{package}/lib/**" in build
      assert "#{package}/mix.exs" in build
      assert "#{package}/priv/**" in build == File.dir?(Path.join([@root, package, "priv"]))
    end
  end

  # What goes into the binary is ehosctl's to check too, or a pull request could build a binary
  # whose tests never ran.
  test "ci.yml's ehosctl filter covers every path its build filter lists" do
    ehosctl = filter(@ci, "filter", "ehosctl")

    uncovered = Enum.reject(filter(@ci, "build", "build"), &covered?(&1, ehosctl))

    assert uncovered == []
  end

  # The list `name` in the `dorny/paths-filter` step `id` of `workflow`, whose `filters` is YAML
  # inside a YAML string. A list nested by an alias is flattened, as the action does.
  defp filter(workflow, id, name) do
    jobs = @root |> Path.join(workflow) |> YamlElixir.read_from_file!() |> Map.fetch!("jobs")

    filters =
      for {_job, %{"steps" => steps}} <- jobs,
          %{"id" => ^id, "with" => %{"filters" => filters}} <- steps,
          do: filters

    case filters do
      [filters] -> filters |> YamlElixir.read_from_string!() |> Map.fetch!(name) |> List.flatten()
      found -> flunk("#{workflow} has #{length(found)} paths-filter steps with id #{id}, not one")
    end
  end

  defp covered?(path, globs) do
    path in globs or
      Enum.any?(
        globs,
        &(String.ends_with?(&1, "/**") and
            String.starts_with?(path, String.trim_trailing(&1, "**")))
      )
  end
end
