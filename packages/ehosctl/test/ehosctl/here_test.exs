defmodule Ehosctl.HereTest do
  use Ehosctl.Case, async: true

  alias Ehosctl.HereImpl

  @moduletag :tmp_dir

  # Reads a repository of its own with the real git: what git answers is what is tested.
  setup do
    stub_with(Ehosctl.RunnerMock, Ehosctl.RunnerImpl)
    :ok
  end

  test "is the repository's key, and the application of the directory or of its top",
       %{tmp_dir: tmp_dir} do
    dir = Path.join(tmp_dir, "shop")
    File.mkdir_p!(Path.join(dir, "lib/shop"))
    git!(dir, ["init", "-q", "-b", "main"])
    git!(dir, ["remote", "add", "origin", "https://github.com/acme/shop.git"])

    assert HereImpl.at(dir) == %{project: "github.com/acme/shop", application: nil}

    File.mkdir_p!(Path.join(dir, "_build"))
    File.write!(Path.join(dir, "_build/ehos.manifest.json"), ~s({"application":"shop"}))

    assert HereImpl.at(dir) == %{project: "github.com/acme/shop", application: "shop"}

    assert HereImpl.at(Path.join(dir, "lib/shop")) ==
             %{project: "github.com/acme/shop", application: "shop"}
  end

  test "is the application of the Mix project the directory is in, not of another above it",
       %{tmp_dir: tmp_dir} do
    dir = Path.join(tmp_dir, "shop")
    billing = Path.join(dir, "services/billing")
    File.mkdir_p!(Path.join(billing, "lib"))
    File.mkdir_p!(Path.join(dir, "_build"))
    git!(dir, ["init", "-q", "-b", "main"])
    File.write!(Path.join(dir, "mix.exs"), "")
    File.write!(Path.join(dir, "_build/ehos.manifest.json"), ~s({"application":"shop"}))
    File.write!(Path.join(billing, "mix.exs"), "")

    assert HereImpl.at(billing).application == nil
    assert HereImpl.at(Path.join(billing, "lib")).application == nil
    assert HereImpl.at(Path.join(dir, "services")).application == "shop"

    File.mkdir_p!(Path.join(billing, "_build"))
    File.write!(Path.join(billing, "_build/ehos.manifest.json"), ~s({"application":"billing"}))

    assert HereImpl.at(Path.join(billing, "lib")).application == "billing"
  end

  test "reads no Mix project outside the top git gives", %{tmp_dir: tmp_dir} do
    dir = Path.join(tmp_dir, "outside/shop")
    File.mkdir_p!(dir)
    File.mkdir_p!(Path.join(tmp_dir, "outside/_build"))
    File.write!(Path.join(tmp_dir, "outside/mix.exs"), "")

    File.write!(
      Path.join(tmp_dir, "outside/_build/ehos.manifest.json"),
      ~s({"application":"other"})
    )

    stub(Ehosctl.RunnerMock, :run, fn "git", ["-C", ^dir | args], [] ->
      case args do
        ["remote" | _] -> {"https://github.com/acme/shop\n", 0}
        ["rev-parse", "--show-toplevel"] -> {"/srv/shop\n", 0}
      end
    end)

    assert HereImpl.at(dir) == %{project: "github.com/acme/shop", application: nil}
  end

  test "is nowhere outside a repository" do
    # A directory outside this checkout, which the test's own tmp_dir is in.
    dir = Path.join(System.tmp_dir!(), "ehosctl-here-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    assert HereImpl.at(dir) == Ehosctl.Here.nowhere()
  end

  defp git!(dir, args) do
    env = [{"GIT_CEILING_DIRECTORIES", Path.dirname(dir)}]
    {out, 0} = System.cmd("git", ["-C", dir | args], env: env, stderr_to_stdout: true)
    String.trim(out)
  end
end
