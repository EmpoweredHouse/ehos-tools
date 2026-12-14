defmodule EhosRelease.FragmentTest do
  use ExUnit.Case, async: true

  import EhosRelease.ReleaseRepo

  alias EhosRelease.{ChangieConfig, Fragment, Source}

  @moduletag :tmp_dir

  @remake " A release reads the project of a fragment from its name. Make the fragment again " <>
            "with changie new."

  @config %ChangieConfig{
    changes_dir: ".changes",
    unreleased_dir: "unreleased",
    projects: Map.new(~w(shop shop_ui shop_api shop-ui), &{&1, "packages/#{&1}/CHANGELOG.md"})
  }

  test "reads the fragments of the projects asked for, and leaves the others out", %{tmp_dir: dir} do
    fragment!(dir, "shop-a.yaml")
    fragment!(dir, "shop_ui-b.yaml", "Fixed", "shop_ui")

    assert Fragment.read(Source.checkout(dir), @config, ["shop"]) ==
             {[
                %Fragment{
                  file: ".changes/unreleased/shop-a.yaml",
                  project: "shop",
                  kind: "Added",
                  body: "A thing",
                  breaking: false,
                  issue: "EmpoweredHouse/eh-os#7"
                }
              ], []}
  end

  test "refuses a kind outside Keep a Changelog's, an issue of another repository, a Breaking " <>
         "that is not Yes or No, and a file that is no fragment, whatever its project",
       %{tmp_dir: dir} do
    write(dir, ".changes/unreleased/a.yaml", fragment("Improved", "No", "EmpoweredHouse/eh-os#1"))
    write(dir, ".changes/unreleased/b.yaml", fragment("Added", "No", "someone/else#1"))
    write(dir, ".changes/unreleased/c.yaml", fragment("Added", "Maybe", "EmpoweredHouse/eh-os#1"))
    write(dir, ".changes/unreleased/d.yaml", "- a list\n")

    assert Fragment.read(Source.checkout(dir), @config, ["other"]) ==
             {[],
              [
                ~s(.changes/unreleased/a.yaml: "Improved" is not one of Added, Changed, ) <>
                  "Deprecated, Removed, Fixed, Security",
                ".changes/unreleased/b.yaml: Issue is not an issue of eh-os, ehos-tools or " <>
                  "ehos_contract, owner/repo#n",
                ".changes/unreleased/c.yaml: Breaking is not Yes or No",
                ".changes/unreleased/d.yaml is not a fragment changie can read"
              ]}
  end

  # A release finds a fragment's project by its file name (ehos-tools#1614), so a fragment of a
  # project it releases, or one whose name says so, must be named for its project.
  test "refuses a fragment of a project asked for whose name does not start with its project, " <>
         "and leaves out another project's",
       %{tmp_dir: dir} do
    fragment!(dir, "a.yaml")
    fragment!(dir, "shop_ui-b.yaml", "Fixed", "shop")
    fragment!(dir, "shop-c.yaml", "Fixed", "shop_api")
    fragment!(dir, "d.yaml", "Fixed", "shop_api")

    assert Fragment.read(Source.checkout(dir), @config, ["shop"]) ==
             {[],
              [
                ".changes/unreleased/a.yaml is a fragment of shop, and its name gives no " <>
                  "project." <> @remake,
                ".changes/unreleased/shop-c.yaml is a fragment of shop_api, and its name gives " <>
                  "the project shop." <> @remake,
                ".changes/unreleased/shop_ui-b.yaml is a fragment of shop, and its name gives " <>
                  "the project shop_ui." <> @remake
              ]}
  end

  # The stages of a release accept the removal of a fragment that ends in .yaml alone. Another
  # project's fragment is left out, since a release of this component is not the one to stop.
  test "refuses a fragment of a project asked for, or named for one, that ends in .yml, and " <>
         "leaves out another project's",
       %{tmp_dir: dir} do
    fragment!(dir, "shop-a.yml")
    fragment!(dir, "shop-c.yml", "Fixed", "shop_api")
    fragment!(dir, "shop_api-b.yml", "Fixed", "shop_api")

    assert Fragment.read(Source.checkout(dir), @config, ["shop"]) ==
             {[],
              [
                ".changes/unreleased/shop-a.yml ends in .yml, and a release removes only a " <>
                  "fragment that ends in .yaml",
                ".changes/unreleased/shop-c.yml is a fragment of shop_api, and its name gives " <>
                  "the project shop." <> @remake
              ]}
  end

  test "reads a fragment's project from its name by the longest key it starts with",
       %{tmp_dir: dir} do
    fragment!(dir, "shop-ui-a.yaml", "Fixed", "shop-ui")

    assert Fragment.read(Source.checkout(dir), @config, ["shop"]) == {[], []}

    assert Fragment.read(Source.checkout(dir), @config, ["shop-ui"]) ==
             {[
                %Fragment{
                  file: ".changes/unreleased/shop-ui-a.yaml",
                  project: "shop-ui",
                  kind: "Fixed",
                  body: "A thing",
                  breaking: false,
                  issue: "EmpoweredHouse/eh-os#7"
                }
              ], []}

    assert Fragment.project(".changes/unreleased/shop-ui-a.yaml", @config) == "shop-ui"
    assert Fragment.project(".changes/unreleased/shop_ui-a.yaml", @config) == "shop_ui"
    assert Fragment.project(".changes/unreleased/shopping-a.yaml", @config) == nil
  end

  # The name of a fragment of shop can start with shop- and still give shop-ui, the longer key.
  test "refuses a fragment whose name gives a longer key than its project, and names that key",
       %{tmp_dir: dir} do
    fragment!(dir, "shop-ui-x.yaml", "Fixed", "shop")

    assert Fragment.read(Source.checkout(dir), @config, ["shop"]) ==
             {[],
              [
                ".changes/unreleased/shop-ui-x.yaml is a fragment of shop, and its name gives " <>
                  "the project shop-ui." <> @remake
              ]}
  end

  defp fragment(kind, breaking, issue) do
    """
    project: shop
    kind: #{kind}
    body: x
    custom:
        Breaking: "#{breaking}"
        Issue: #{issue}
    """
  end
end
