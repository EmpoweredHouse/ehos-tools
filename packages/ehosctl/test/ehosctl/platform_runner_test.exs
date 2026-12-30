defmodule Ehosctl.PlatformRunnerTest do
  use Ehosctl.Case, async: true

  alias Ehosctl.PlatformRunner
  alias EhosPlatform.Tools

  doctest Ehosctl.PlatformRunner

  @moduletag :tmp_dir

  # A fake mise runs for real, and writes down where and how it was asked.
  setup do
    stub_with(Ehosctl.RunnerMock, Ehosctl.RunnerImpl)
    :ok
  end

  # T-13: the binary of the pin, asked for from a private directory mise may not look above, with
  # untrusted configuration refused.
  test "finds the binary of a pinned tool through mise, from a directory of its own", %{
    tmp_dir: dir
  } do
    tofu = Path.join(dir, "tofu-1.13.1")
    File.write!(tofu, "")
    {mise, log} = fake_mise(dir, "echo '#{tofu}'")

    assert PlatformRunner.resolve("tofu", mise: mise) == {:ok, tofu}

    # The directory is a temporary one of its own, whose name the test cannot know: it is where
    # mise stood, and the ceiling it may not look above.
    assert [cwd, cwd, "1", "which tofu --tool aqua:opentofu/opentofu@1.13.1"] =
             log |> File.read!() |> String.trim() |> String.split("|")

    assert cwd != File.cwd!()
  end

  # ehos-tools#1421: a pin installed by its short name may be from an asdf plugin of another
  # author's, which an older mise's registry chose; the backend's binary wins over it.
  test "finds a pin by its backend first, else by its short name", %{tmp_dir: dir} do
    by_backend = Path.join(dir, "kubectl-aqua")
    by_name = Path.join(dir, "kubectl-asdf")
    File.write!(by_backend, "")
    File.write!(by_name, "")

    {mise, _log} =
      fake_mise(dir, """
      case "$4" in
        aqua:kubernetes/kubernetes/kubectl@1.37.1) echo '#{by_backend}' ;;
        kubectl@1.37.1) echo '#{by_name}' ;;
      esac
      """)

    assert PlatformRunner.resolve("kubectl", mise: mise) == {:ok, by_backend}

    {mise, log} =
      fake_mise(dir, """
      case "$4" in
        kubectl@1.37.1) echo '#{by_name}' ;;
        *) echo "mise ERROR $4 is not installed" >&2; exit 1 ;;
      esac
      """)

    assert PlatformRunner.resolve("kubectl", mise: mise) == {:ok, by_name}

    assert [_cwd, _ceiling, "1", "which kubectl --tool kubectl@1.37.1"] =
             log |> File.read!() |> String.trim() |> String.split("|")
  end

  test "names every pinned tool by a backend, so that none is missing from the table" do
    assert Enum.map([Tools.k3d(), Tools.age() | Tools.all()], &PlatformRunner.backend/1) == [
             "aqua:k3d-io/k3d@5.9.0",
             "aqua:FiloSottile/age@1.3.2",
             "aqua:opentofu/opentofu@1.13.1",
             "aqua:helm/helm@4.3.0",
             "aqua:kubernetes/kubernetes/kubectl@1.37.1"
           ]
  end

  test "a pin mise has not installed is a program not found, not another version", %{tmp_dir: dir} do
    {mise, _log} = fake_mise(dir, "echo 'mise ERROR helm@4.3.0 is not installed' >&2; exit 1")
    assert PlatformRunner.resolve("helm", mise: mise) == {:error, :not_found}

    {mise, _log} = fake_mise(dir, "echo relative/kubectl")
    assert PlatformRunner.resolve("kubectl", mise: mise) == {:error, :not_found}

    assert PlatformRunner.resolve("tofu", mise: nil) == {:error, :not_found}
  end

  test "installs a pin quietly, from a directory of its own, and gives what mise printed", %{
    tmp_dir: dir
  } do
    {mise, log} = fake_mise(dir, "true")

    assert PlatformRunner.install("aqua:FiloSottile/age@1.3.2", mise) == :ok

    assert [cwd, cwd, "1", "install --quiet aqua:FiloSottile/age@1.3.2"] =
             log |> File.read!() |> String.trim() |> String.split("|")

    assert cwd != File.cwd!()

    {mise, _log} = fake_mise(dir, "echo 'mise ERROR TUF repository load failed' >&2; exit 1")

    assert PlatformRunner.install("aqua:FiloSottile/age@1.3.2", mise) ==
             {:error, "mise ERROR TUF repository load failed\n"}
  end

  test "runs ssh, sh and gh as the system's, without asking mise" do
    for program <- ["ssh", "sh", "gh"] do
      assert PlatformRunner.resolve(program, mise: "/no/such/mise") == {:ok, program}
    end

    assert PlatformRunner.run_bounded("sh", ["-c", "echo here"], 5_000) == {"here\n", 0}
  end

  test "is the runner ehos_platform asks for" do
    assert PlatformRunner.module_info(:attributes)[:behaviour] == [EhosPlatform.CommandRunner]
  end

  # A mise that answers `which` as the real one does, and says how it was asked.
  defp fake_mise(dir, answer) do
    mise = Path.join(dir, "mise")
    log = Path.join(dir, "asked")

    File.write!(mise, """
    #!/bin/sh
    echo "$PWD|$MISE_CEILING_PATHS|$MISE_PARANOID|$*" > #{log}
    #{answer}
    """)

    File.chmod!(mise, 0o755)
    {mise, log}
  end
end
