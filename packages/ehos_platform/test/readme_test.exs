defmodule ReadmeTest do
  # ehos-tools#810: the README tells a project which release to depend on. A release's pull request
  # adds that version's section to CHANGELOG.md, so the newest section is the release the README
  # names, by its version and by its tag. A copy of ehos_design's
  # (packages/ehos_design/test/readme_test.exs), since sharing one would make a package depend on
  # another for its tests alone.
  use ExUnit.Case, async: true

  @package Path.expand("..", __DIR__)

  # Whole lines, as `.github/ehos-release.json` names them: the release moves the version in
  # these two lines alone, and refuses a README where either is not found exactly once.
  test "the README's dependency names the newest release in CHANGELOG.md, by version and by tag" do
    [released] =
      Regex.run(~r/^## \[(\d+\.\d+\.\d+)\]/m, File.read!(Path.join(@package, "CHANGELOG.md")),
        capture: :all_but_first
      )

    readme = File.read!(Path.join(@package, "README.md"))

    assert Regex.scan(~r/^\{:ehos_platform, "~> ([^"]+)",$/m, readme, capture: :all_but_first) ==
             [[released]]

    assert Regex.scan(~r/^ ref: "<the commit ehos_platform-v(\S+) names>"\}$/m, readme,
             capture: :all_but_first
           ) == [
             [released]
           ]
  end
end
