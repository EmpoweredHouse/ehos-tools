defmodule ReadmeTest do
  # ehos-tools#810: the README tells a project which release to depend on. A release's pull request
  # adds that version's section to CHANGELOG.md, so the newest section is the release the README
  # names, by its version and by its tag. A copy of ehos_design's
  # (packages/ehos_design/test/readme_test.exs), since sharing one would make a package depend on
  # another for its tests alone.
  use ExUnit.Case, async: true

  @package Path.expand("..", __DIR__)

  # Before the first release, the README names the version it will be, 0.1.0, which the first
  # release takes from its fragment, so that its pull request changes no line of it.
  # Whole lines, as `.github/ehos-release.json` names them: the release moves the version in
  # these two lines alone, and refuses a README where either is not found exactly once.
  test "the README's dependency names the newest release in CHANGELOG.md, by version and by tag" do
    released = newest_release() || first_release()

    readme = File.read!(Path.join(@package, "README.md"))

    assert Regex.scan(~r/^\{:ehos_bus, "~> ([^"]+)",$/m, readme, capture: :all_but_first) ==
             [[released]]

    assert Regex.scan(~r/^ ref: "<the commit ehos_bus-v(\S+) names>"\}$/m, readme,
             capture: :all_but_first
           ) == [
             [released]
           ]
  end

  defp newest_release do
    case Regex.run(~r/^## \[(\d+\.\d+\.\d+)\]/m, File.read!(Path.join(@package, "CHANGELOG.md")),
           capture: :all_but_first
         ) do
      [version] -> version
      nil -> nil
    end
  end

  defp first_release, do: "0.1.0"
end
