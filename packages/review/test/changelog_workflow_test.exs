defmodule ChangelogWorkflowTest do
  # The step of `changelog.yml` that asks a change a user can see for its fragment, run as GitHub
  # runs it (`bash -eo pipefail`) on a commit of a throwaway repository whose first parent stands
  # for the base of the merge, with the outputs of the paths filter as its environment. A release
  # of ehos_platform or ehos_tunnel covers ehosctl, which builds both by path, only when the
  # version line is all it changes of ehosctl's code (ehos-tools#1317).
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  @workflow Path.expand("../../../.github/workflows/changelog.yml", __DIR__)
  @step "A change a user can see adds a fragment for its package, or says why not"

  @mix_exs """
  defmodule EhosPlatform.MixProject do
    use Mix.Project

    @version "0.22.0"

    def project do
      [app: :ehos_platform, version: @version, elixirc_options: [warnings_as_errors: true]]
    end
  end
  """

  # What the step prints for a release that asks ehosctl for its fragment.
  @ehosctl_missing """
  ehos_app: nothing a user sees changes.
  ehos_design: nothing a user sees changes.
  ehos_diagrams: nothing a user sees changes.
  ehos_platform: a fragment has the change.
  ehos_tunnel: nothing a user sees changes.
  ehos_bus: nothing a user sees changes.
  ehos_release: nothing a user sees changes.
  ::error::This pull request changes what a user of ehosctl sees. Add a fragment with 'changie new --projects ehosctl', or say why not on a line 'No changelog (ehosctl): <why>' in the description. See CONTRIBUTING.md, 'Versions and releases'.
  """

  # What the step prints first for a change to ehos_platform's code, which asks ehosctl and
  # ehos_platform for a fragment each.
  @both_missing """
  ehos_app: nothing a user sees changes.
  ehos_design: nothing a user sees changes.
  ehos_diagrams: nothing a user sees changes.
  ehos_tunnel: nothing a user sees changes.
  ehos_bus: nothing a user sees changes.
  ehos_release: nothing a user sees changes.
  """

  # What the step prints last for that change, with no reason for either package.
  @both_errors """
  ::error::This pull request changes what a user of ehosctl sees. Add a fragment with 'changie new --projects ehosctl', or say why not on a line 'No changelog (ehosctl): <why>' in the description. See CONTRIBUTING.md, 'Versions and releases'.
  ::error::This pull request changes what a user of ehos_platform sees. Add a fragment with 'changie new --projects ehos_platform', or say why not on a line 'No changelog (ehos_platform): <why>' in the description. See CONTRIBUTING.md, 'Versions and releases'.
  """

  setup %{tmp_dir: tmp_dir} do
    repo = Path.join(tmp_dir, "repo")
    File.mkdir_p!(repo)
    git!(repo, ["init", "--quiet", "--initial-branch=main"])
    write!(repo, "packages/ehos_platform/mix.exs", @mix_exs)
    commit!(repo, "base")
    %{repo: repo}
  end

  test "a release of ehos_platform that changes its version alone covers ehosctl", %{repo: repo} do
    release!(repo, @mix_exs)

    assert run(repo) ==
             {"""
              ehosctl: a fragment has the change.
              ehos_app: nothing a user sees changes.
              ehos_design: nothing a user sees changes.
              ehos_diagrams: nothing a user sees changes.
              ehos_platform: a fragment has the change.
              ehos_tunnel: nothing a user sees changes.
              ehos_bus: nothing a user sees changes.
              ehos_release: nothing a user sees changes.
              """, 0}
  end

  describe "a release of ehos_tunnel, which ehosctl builds by path too" do
    @tunnel_mix_exs @mix_exs
                    |> String.replace("EhosPlatform", "EhosTunnel")
                    |> String.replace("ehos_platform", "ehos_tunnel")

    @tunnel_released [
      {"EHOSCTL_CODE_FILES", "packages/ehos_tunnel/mix.exs"},
      {"EHOS_PLATFORM_CODE", "false"},
      {"EHOS_TUNNEL_CODE", "true"}
    ]

    setup %{repo: repo} do
      write!(repo, "packages/ehos_tunnel/mix.exs", @tunnel_mix_exs)
      commit!(repo, "ehos_tunnel on main")
      :ok
    end

    test "covers ehosctl when it changes its version alone", %{repo: repo} do
      release!(repo, @tunnel_mix_exs, "ehos_tunnel")

      assert run(repo, @tunnel_released) ==
               {"""
                ehosctl: a fragment has the change.
                ehos_app: nothing a user sees changes.
                ehos_design: nothing a user sees changes.
                ehos_diagrams: nothing a user sees changes.
                ehos_platform: nothing a user sees changes.
                ehos_tunnel: a fragment has the change.
                ehos_bus: nothing a user sees changes.
                ehos_release: nothing a user sees changes.
                """, 0}
    end

    test "asks ehosctl for its fragment when it changes another line of its mix.exs",
         %{repo: repo} do
      changed = String.replace(@tunnel_mix_exs, "warnings_as_errors: true", "debug_info: false")
      release!(repo, changed, "ehos_tunnel")

      assert {output, 1} = run(repo, @tunnel_released)
      assert output =~ "ehos_tunnel: a fragment has the change."
      assert output =~ "::error::This pull request changes what a user of ehosctl sees."
    end
  end

  test "a release of ehos_platform that changes another line of its mix.exs asks ehosctl for its fragment",
       %{repo: repo} do
    release!(
      repo,
      String.replace(@mix_exs, "warnings_as_errors: true", "warnings_as_errors: false")
    )

    assert run(repo) == {@ehosctl_missing, 1}
  end

  test "a release of ehos_platform that keeps its old version line and adds two asks ehosctl for its fragment",
       %{repo: repo} do
    two = ~s(  @version "0.22.0"\n  @version "0.23.0"\n  @version "9.9.9"\n)

    write!(
      repo,
      "packages/ehos_platform/mix.exs",
      String.replace(@mix_exs, ~s(  @version "0.22.0"\n), two)
    )

    write!(repo, ".changes/ehos_platform/0.23.0.md", "## 0.23.0\n")
    commit!(repo, "Release ehos_platform 0.23.0")

    assert run(repo) == {@ehosctl_missing, 1}
  end

  # The version line moved below `def project`, which then reads `@version` before it is set.
  test "a release of ehos_platform that moves its version line asks ehosctl for its fragment",
       %{repo: repo} do
    moved =
      @mix_exs
      |> String.replace(~s(  @version "0.22.0"\n), "")
      |> String.replace("  end\nend\n", ~s(  end\n  @version "0.22.0"\nend\n))

    release!(repo, moved)

    assert run(repo) == {@ehosctl_missing, 1}
  end

  test "a release of ehos_platform that also changes the mode of its mix.exs asks ehosctl for its fragment",
       %{repo: repo} do
    File.chmod!(Path.join(repo, "packages/ehos_platform/mix.exs"), 0o755)
    release!(repo, @mix_exs)

    assert run(repo) == {@ehosctl_missing, 1}
  end

  test "a change of ehos_platform's version outside a release asks ehosctl for its fragment",
       %{repo: repo} do
    write!(repo, "packages/ehos_platform/mix.exs", String.replace(@mix_exs, "0.22.0", "0.23.0"))
    write!(repo, ".changes/unreleased/ehos_platform-01.yaml", "project: ehos_platform\n")
    commit!(repo, "not a release")

    assert run(repo) == {@ehosctl_missing, 1}
  end

  # Git reports a fragment a pull request renames as renamed, not added (ehos-tools#1580).
  test "a fragment the pull request renames and changes covers its package", %{repo: repo} do
    fragment = """
    project: ehos_platform
    kind: Changed
    body: |-
      The server is made with OpenTofu 1.10, which the installation code runs from its own
      checkout, and every program it starts runs through the command runner.
    """

    write!(repo, ".changes/unreleased/ehos_platform-0.22.0.yaml", fragment)
    commit!(repo, "a fragment on main")

    File.rm!(Path.join(repo, ".changes/unreleased/ehos_platform-0.22.0.yaml"))

    write!(
      repo,
      ".changes/unreleased/ehos_platform-0.23.0.yaml",
      String.replace(fragment, "1.10", "1.11")
    )

    write!(
      repo,
      "packages/ehos_platform/lib/ehos_platform.ex",
      "defmodule EhosPlatform do\nend\n"
    )

    commit!(repo, "rename the fragment")

    assert git!(repo, ["diff", "-M", "--name-status", "HEAD^1", "HEAD", "--", ".changes"]) =~
             ~r/^R\d+\t/

    assert run(repo, [{"EHOSCTL_CODE", "false"}, {"EHOSCTL_CODE_FILES", ""}]) ==
             {"""
              ehosctl: nothing a user sees changes.
              ehos_app: nothing a user sees changes.
              ehos_design: nothing a user sees changes.
              ehos_diagrams: nothing a user sees changes.
              ehos_platform: a fragment has the change.
              ehos_tunnel: nothing a user sees changes.
              ehos_bus: nothing a user sees changes.
              ehos_release: nothing a user sees changes.
              """, 0}
  end

  test "a fragment whose project is in quotes, with Windows line ends, covers its package",
       %{repo: repo} do
    write!(
      repo,
      ".changes/unreleased/ehos_platform-Changed-1.yaml",
      "project: \"ehos_platform\"\r\nkind: Changed\r\nbody: The server runs OpenTofu 1.11.\r\n"
    )

    write!(
      repo,
      "packages/ehos_platform/lib/ehos_platform.ex",
      "defmodule EhosPlatform do\nend\n"
    )

    write!(
      repo,
      ".changes/unreleased/ehos_platform-Changed-2.yaml",
      "project: 'ehos_platform'\nkind: Changed\nbody: The server runs OpenTofu 1.11.\n"
    )

    commit!(repo, "fragments as YAML allows them")

    assert run(repo, [{"EHOSCTL_CODE", "false"}, {"EHOSCTL_CODE_FILES", ""}]) ==
             {"""
              ehosctl: nothing a user sees changes.
              ehos_app: nothing a user sees changes.
              ehos_design: nothing a user sees changes.
              ehos_diagrams: nothing a user sees changes.
              ehos_platform: a fragment has the change.
              ehos_tunnel: nothing a user sees changes.
              ehos_bus: nothing a user sees changes.
              ehos_release: nothing a user sees changes.
              """, 0}
  end

  test "a fragment whose quotes around its project do not pair is refused", %{repo: repo} do
    write!(
      repo,
      ".changes/unreleased/ehos_platform-Changed-1.yaml",
      "project: \"ehos_platform'\nkind: Changed\nbody: x\n"
    )

    commit!(repo, "a fragment YAML cannot read")

    assert run(repo, [
             {"EHOSCTL_CODE", "false"},
             {"EHOSCTL_CODE_FILES", ""},
             {"EHOS_PLATFORM_CODE", "false"}
           ]) ==
             {"""
              ehosctl: nothing a user sees changes.
              ehos_app: nothing a user sees changes.
              ehos_design: nothing a user sees changes.
              ehos_diagrams: nothing a user sees changes.
              ehos_platform: nothing a user sees changes.
              ehos_tunnel: nothing a user sees changes.
              ehos_bus: nothing a user sees changes.
              ehos_release: nothing a user sees changes.
              ::error::.changes/unreleased/ehos_platform-Changed-1.yaml has no line 'project: <key>' that a release reads. Write it as 'changie new' does.
              """, 1}
  end

  # A release finds a removed fragment's project by its file name (ehos-tools#1614).
  test "a fragment whose name does not start with its project is refused, whatever the " <>
         "description says",
       %{repo: repo} do
    fragment = """
    project: ehos_platform
    kind: Changed
    body: The server is made with OpenTofu 1.11.
    """

    write!(repo, ".changes/unreleased/ehos_platform-Changed-1.yaml", fragment)
    write!(repo, ".changes/unreleased/fix-login.yaml", fragment)
    write!(repo, ".changes/unreleased/ehosctl-Changed-2.yaml", fragment)
    write!(repo, ".changes/unreleased/ehos_platform-Changed-3.yml", fragment)

    write!(
      repo,
      "packages/ehos_platform/lib/ehos_platform.ex",
      "defmodule EhosPlatform do\nend\n"
    )

    commit!(repo, "three fragments a release cannot read the project of")

    assert run(repo, [
             {"EHOSCTL_CODE", "false"},
             {"EHOSCTL_CODE_FILES", ""},
             {"BODY", "No changelog: a test"}
           ]) ==
             {"""
              ehosctl: nothing a user sees changes.
              ehos_app: nothing a user sees changes.
              ehos_design: nothing a user sees changes.
              ehos_diagrams: nothing a user sees changes.
              ehos_platform: a fragment has the change.
              ehos_tunnel: nothing a user sees changes.
              ehos_bus: nothing a user sees changes.
              ehos_release: nothing a user sees changes.
              ::error::.changes/unreleased/ehos_platform-Changed-3.yml ends in .yml, and a release removes only a fragment that ends in .yaml. Name it as 'changie new' does.
              ::error::.changes/unreleased/ehosctl-Changed-2.yaml is a fragment of ehos_platform, and its name does not start with ehos_platform-, from which a release reads its project. Name it as 'changie new' does.
              ::error::.changes/unreleased/fix-login.yaml is a fragment of ehos_platform, and its name does not start with ehos_platform-, from which a release reads its project. Name it as 'changie new' does.
              """, 1}
  end

  # Git quotes a name with a byte outside ASCII unless it writes names NUL-separated, and the
  # check then read a fragment that does not exist (ehos-tools#1623).
  test "a fragment whose name has a letter outside ASCII covers its package", %{repo: repo} do
    write!(
      repo,
      ".changes/unreleased/ehos_platform-Changed-Zürich.yaml",
      "project: ehos_platform\nkind: Changed\nbody: The server is made in Zürich.\n"
    )

    write!(
      repo,
      "packages/ehos_platform/lib/ehos_platform.ex",
      "defmodule EhosPlatform do\nend\n"
    )

    commit!(repo, "a fragment named outside ASCII")

    assert run(repo, [{"EHOSCTL_CODE", "false"}, {"EHOSCTL_CODE_FILES", ""}]) ==
             {"""
              ehosctl: nothing a user sees changes.
              ehos_app: nothing a user sees changes.
              ehos_design: nothing a user sees changes.
              ehos_diagrams: nothing a user sees changes.
              ehos_platform: a fragment has the change.
              ehos_tunnel: nothing a user sees changes.
              ehos_bus: nothing a user sees changes.
              ehos_release: nothing a user sees changes.
              """, 0}
  end

  # Read NUL-separated, a name keeps its control characters, which a release cannot read and an
  # annotation must not print as they are (ehos-tools#1623).
  test "a fragment whose name has a control character is refused, and its name is printed quoted",
       %{repo: repo} do
    write!(
      repo,
      ".changes/unreleased/ehos_platform-a\n::error::b.yaml",
      "project: ehos_platform\n"
    )

    write!(
      repo,
      "packages/ehos_platform/lib/ehos_platform.ex",
      "defmodule EhosPlatform do\nend\n"
    )

    commit!(repo, "a fragment named with a newline")

    assert run(repo, [{"EHOSCTL_CODE", "false"}, {"EHOSCTL_CODE_FILES", ""}]) ==
             {"""
              ehosctl: nothing a user sees changes.
              ehos_app: nothing a user sees changes.
              ehos_design: nothing a user sees changes.
              ehos_diagrams: nothing a user sees changes.
              ehos_platform: a fragment has the change.
              ehos_tunnel: nothing a user sees changes.
              ehos_bus: nothing a user sees changes.
              ehos_release: nothing a user sees changes.
              ::error::The name $'.changes/unreleased/ehos_platform-a\\n::error::b.yaml' has a control character, which a release cannot read. Name it as 'changie new' does.
              """, 1}
  end

  # One line `No changelog:` once passed every package the check named, so a reason for one
  # package hid a missing fragment of another (ehos-tools#1616).
  describe "a change to ehos_platform's code, which ehosctl ships" do
    setup %{repo: repo} do
      write!(
        repo,
        "packages/ehos_platform/lib/ehos_platform.ex",
        "defmodule EhosPlatform do\nend\n"
      )

      commit!(repo, "change ehos_platform")
      :ok
    end

    test "passes with a line that names both packages", %{repo: repo} do
      assert run_with(repo, "No changelog (ehosctl, ehos_platform): only a comment changes.") ==
               {@both_missing <>
                  """
                  ehosctl: the description says why it has no line.
                  ehos_platform: the description says why it has no line.
                  """, 0}
    end

    test "fails the package that a named line leaves out", %{repo: repo} do
      assert run_with(repo, "No changelog (ehos_platform): only a comment changes.") ==
               {@both_missing <>
                  """
                  ehos_platform: the description says why it has no line.
                  ::error::This pull request changes what a user of ehosctl sees. Add a fragment with 'changie new --projects ehosctl', or say why not on a line 'No changelog (ehosctl): <why>' in the description. See CONTRIBUTING.md, 'Versions and releases'.
                  """, 1}
    end

    test "fails both packages for a line that names neither", %{repo: repo} do
      assert run_with(repo, "No changelog: only a comment changes.") ==
               {@both_missing <>
                  """
                  ::error::A line 'No changelog: <why>' answers for one package alone, and this pull request changes what the users of 2 packages see: name each, as in 'No changelog (ehosctl, ehos_platform): <why>'.
                  ::error::This pull request changes what a user of ehosctl sees. Add a fragment with 'changie new --projects ehosctl', or say why not on a line 'No changelog (ehosctl): <why>' in the description. See CONTRIBUTING.md, 'Versions and releases'.
                  ::error::This pull request changes what a user of ehos_platform sees. Add a fragment with 'changie new --projects ehos_platform', or say why not on a line 'No changelog (ehos_platform): <why>' in the description. See CONTRIBUTING.md, 'Versions and releases'.
                  """, 1}
    end

    test "fails a named line in an HTML comment", %{repo: repo} do
      assert run_with(repo, "<!--\nNo changelog (ehosctl, ehos_platform): a comment.\n-->") ==
               {@both_missing <> @both_errors, 1}
    end

    # GitHub shows nothing after a comment that is never closed.
    test "fails a named line after an HTML comment that is never closed", %{repo: repo} do
      assert run_with(repo, "<!--\nNo changelog (ehosctl, ehos_platform): a comment.") ==
               {@both_missing <> @both_errors, 1}
    end

    # An example of the line in a fenced block, such as one in "How it was tested", is no reason.
    test "fails a named line in a fenced code block", %{repo: repo} do
      for fence <- ["```", "~~~"] do
        body = "#{fence}text\nNo changelog (ehosctl, ehos_platform): an example.\n#{fence}"
        assert run_with(repo, body) == {@both_missing <> @both_errors, 1}
      end
    end

    # GitHub ends a fence only on a line of its own character, at least as long, with nothing
    # after it.
    test "fails a named line in a fenced block that a shorter or a longer line does not close",
         %{repo: repo} do
      for body <- [
            "````\n```\nNo changelog (ehosctl, ehos_platform): an example.\n````",
            "```\n``` text\nNo changelog (ehosctl, ehos_platform): an example.\n```"
          ] do
        assert run_with(repo, body) == {@both_missing <> @both_errors, 1}
      end
    end

    # GitHub shows each of these reasons: a `<!--` in text is text, a fence ends what it holds,
    # and backticks with a backtick after them open inline code, not a fence.
    test "passes a named line that GitHub shows", %{repo: repo} do
      reason = "No changelog (ehosctl, ehos_platform): only a comment changes."

      for before <- ["Note the `<!--` marker.\n", "```\n<!--\n```\n", "```mix check``` passes.\n"] do
        assert run_with(repo, before <> reason) ==
                 {@both_missing <>
                    """
                    ehosctl: the description says why it has no line.
                    ehos_platform: the description says why it has no line.
                    """, 0}
      end
    end

    test "names in its error only the packages that a line with no name leaves", %{repo: repo} do
      assert run_with(
               repo,
               "No changelog (ehos_platform): only a comment changes.\nNo changelog: no."
             ) ==
               {@both_missing <>
                  """
                  ehos_platform: the description says why it has no line.
                  ::error::A line 'No changelog: <why>' answers for one package alone, and this pull request changes what the users of 2 packages see: name each, as in 'No changelog (ehosctl): <why>'.
                  ::error::This pull request changes what a user of ehosctl sees. Add a fragment with 'changie new --projects ehosctl', or say why not on a line 'No changelog (ehosctl): <why>' in the description. See CONTRIBUTING.md, 'Versions and releases'.
                  """, 1}
    end

    test "passes a line that names neither, with a fragment of the other package", %{repo: repo} do
      write!(repo, ".changes/unreleased/ehosctl-01.yaml", "project: ehosctl\n")
      commit!(repo, "a fragment of ehosctl")

      assert run_with(repo, "No changelog: only a comment changes.") ==
               {"ehosctl: a fragment has the change.\n" <>
                  @both_missing <>
                  "The description says why ehos_platform has no line in its CHANGELOG.md.\n", 0}
    end
  end

  defp run_with(repo, body) do
    run(repo, [
      {"EHOSCTL_CODE_FILES", "packages/ehos_platform/lib/ehos_platform.ex"},
      {"BODY", body}
    ])
  end

  # A release's pull request sets the version in mix.exs, given here with any other change, and
  # adds the section of its notes.
  defp release!(repo, mix_exs, package \\ "ehos_platform") do
    write!(repo, "packages/#{package}/mix.exs", String.replace(mix_exs, "0.22.0", "0.23.0"))
    write!(repo, ".changes/#{package}/0.23.0.md", "## 0.23.0\n")
    commit!(repo, "Release #{package} 0.23.0")
  end

  # What the paths filter gives the step for a change to ehos_platform's mix.exs alone, but for
  # the outputs `overrides` names.
  defp run(repo, overrides \\ []) do
    defaults = [
      {"EHOSCTL_CODE", "true"},
      {"EHOSCTL_CODE_FILES", "packages/ehos_platform/mix.exs"},
      {"EHOS_APP_CODE", "false"},
      {"EHOS_DESIGN_CODE", "false"},
      {"EHOS_DIAGRAMS_CODE", "false"},
      {"EHOS_PLATFORM_CODE", "true"},
      {"EHOS_TUNNEL_CODE", "false"},
      {"EHOS_BUS_CODE", "false"},
      {"EHOS_RELEASE_CODE", "false"},
      {"BODY", ""},
      # A non-interactive bash runs the file this names; GitHub's runner sets none.
      {"BASH_ENV", nil}
    ]

    env =
      Enum.map(defaults, fn {name, value} -> List.keyfind(overrides, name, 0, {name, value}) end)

    System.cmd("bash", ["--noprofile", "--norc", "-eo", "pipefail", "-c", script()],
      cd: repo,
      env: env,
      stderr_to_stdout: true
    )
  end

  defp script do
    YamlElixir.read_from_file!(@workflow)
    |> get_in(["jobs", "changelog", "steps"])
    |> Enum.find(&(&1["name"] == @step))
    |> Map.fetch!("run")
  end

  defp write!(repo, path, content) do
    file = Path.join(repo, path)
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, content)
  end

  defp commit!(repo, message) do
    git!(repo, ["add", "--all"])

    git!(repo, [
      "-c",
      "user.name=Test",
      "-c",
      "user.email=test@example.com",
      "commit",
      "--quiet",
      "-m",
      message
    ])
  end

  defp git!(repo, args) do
    {output, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)
    String.trim(output)
  end
end
