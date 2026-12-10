defmodule EhosRelease.WorkflowsTest do
  use ExUnit.Case, async: true

  import EhosRelease.ReleaseRepo

  alias EhosRelease.{Source, Workflows}

  @moduletag :tmp_dir

  test "passes ehos-tools' release workflows that hold the key and its pin of ehosctl, and " <>
         "refuses any other, the stage merged and the one file of T-34 too, in any case",
       %{tmp_dir: dir} do
    write(dir, ".github/workflows/release-pull-request.yml", "secrets: RELEASE_APP_PRIVATE_KEY\n")
    write(dir, ".github/workflows/ehos-release-open.yml", "environment: release-app\n")
    write(dir, ".github/workflows/ehos-release-tag.yml", "environment: release-app\n")
    write(dir, ".github/workflows/ehosctl-pin.yml", "environment: release-app\n")
    write(dir, ".github/workflows/ehos-release-merged.yml", "environment: release-app\n")
    write(dir, ".github/workflows/ehos-release.yml", "environment: release-app\n")
    write(dir, ".github/workflows/ci.yml", "jobs: {}\n")
    write(dir, ".github/workflows/sneaky.yaml", "environment: Release-App\n")
    write(dir, ".github/workflows/copy.yml", "key: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}\n")

    only =
      "which only release-pull-request.yml, ehos-release-open.yml, ehos-release-tag.yml and " <>
        "ehosctl-pin.yml may"

    assert Workflows.key_refusals(Source.checkout(dir), "EmpoweredHouse/ehos-tools") == [
             ".github/workflows/copy.yml names the release App's key or the environment " <>
               "release-app, #{only}",
             ".github/workflows/ehos-release-merged.yml names the release App's key or the " <>
               "environment release-app, #{only}",
             ".github/workflows/ehos-release.yml names the release App's key or the environment " <>
               "release-app, #{only}",
             ".github/workflows/sneaky.yaml names the release App's key or the environment " <>
               "release-app, #{only}"
           ]
  end

  test "refuses a copy of a release stage or of the pin of ehosctl that names the key in any " <>
         "other repository",
       %{tmp_dir: dir} do
    write(dir, ".github/workflows/release-pull-request.yml", "secrets: RELEASE_APP_PRIVATE_KEY\n")
    write(dir, ".github/workflows/ehos-release-tag.yml", "environment: release-app\n")
    write(dir, ".github/workflows/ehosctl-pin.yml", "environment: release-app\n")

    assert Workflows.key_refusals(Source.checkout(dir), "EmpoweredHouse/eh-os") == [
             ".github/workflows/ehos-release-tag.yml names the release App's key or the environment " <>
               "release-app, which only release-pull-request.yml may",
             ".github/workflows/ehosctl-pin.yml names the release App's key or the environment " <>
               "release-app, which only release-pull-request.yml may"
           ]
  end
end
