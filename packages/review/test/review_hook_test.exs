defmodule ReviewHookTest do
  # The hook in `.claude/settings.json` that runs `mix review gate` before a Bash command. It
  # starts the gate only for a command that may open a pull request, and the gate reads the rest.
  # Here `mix` is a program of the test's own, which notes that it ran and lets the command
  # through.
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  @settings Path.expand("../../../.claude/settings.json", __DIR__)

  setup %{tmp_dir: tmp_dir} do
    project = Path.join(tmp_dir, "project")
    File.mkdir_p!(Path.join(project, "packages/review"))
    bin = Path.join(tmp_dir, "bin")
    File.mkdir_p!(bin)
    mix = Path.join(bin, "mix")
    File.write!(mix, "#!/bin/sh\ncat > /dev/null\ntouch \"$CLAUDE_PROJECT_DIR/gate-ran\"\n")
    File.chmod!(mix, 0o755)
    %{project: project, bin: bin}
  end

  test "runs the gate for a command that names gh pr create or gh pr new", context do
    for command <- ["gh pr create --fill", "cd x && gh pr new", "gh pr --draft create"] do
      assert ran_gate?(command, context), command
    end
  end

  test "runs the gate for one whose words have quotes or a backslash inside them", context do
    for command <- [
          "gh pr cre''ate --fill",
          ~s(gh pr cr"ea"te --fill),
          ~s(g"h" pr create),
          "gh pr cr\\eate --fill",
          "gh p'r' new",
          "gh pr \\new --fill",
          ~s(gh pr ""\\new --fill)
        ] do
      assert ran_gate?(command, context), command
    end
  end

  test "runs the gate for one that the shell may build from an expansion or a continued line",
       context do
    for command <- [
          "gh pr cr$()eate --fill",
          "gh pr cre`true`ate --fill",
          "gh pr $'cre\\x61te' --fill",
          "gh pr cre\\\nate --fill"
        ] do
      assert ran_gate?(command, context), command
    end
  end

  test "runs the gate for a gh api call that names pulls or createPullRequest", context do
    for command <- [
          "gh api repos/o/r/pulls -f head=fix",
          "gh api graphql -f query='mutation { createPullRequest(input: $i) { clientMutationId } }'"
        ] do
      assert ran_gate?(command, context), command
    end
  end

  test "runs the gate when a program of its filter fails", %{bin: bin} = context do
    for program <- ["sed", "tr", "grep"] do
      broken = Path.join(bin, program)
      File.write!(broken, "#!/bin/sh\nexit 3\n")
      File.chmod!(broken, 0o755)
      assert ran_gate?("git status", context), program
      File.rm!(broken)
    end
  end

  test "does not run the gate for a command that names no gh pr create", context do
    for command <- [
          "git status",
          "gh pr view 12",
          "mix test",
          # A `$` after gh's subcommand, which the gate reads as it is.
          "gh pr view $N --json title",
          "gh pr checks 12; echo $?",
          # A read of one pull request's data, which the gate would let through.
          "gh api repos/o/r/pulls/12/comments"
        ] do
      refute ran_gate?(command, context), command
    end
  end

  defp ran_gate?(command, %{project: project, bin: bin}) do
    File.rm_rf!(Path.join(project, "gate-ran"))
    input = JSON.encode!(%{"tool_name" => "Bash", "tool_input" => %{"command" => command}})
    input_file = Path.join(project, "input.json")
    File.write!(input_file, input)

    {_output, 0} =
      System.cmd("sh", ["-c", ~s(sh -c "$1" < "$2"), "sh", hook(), input_file],
        env: [
          {"CLAUDE_PROJECT_DIR", project},
          {"PATH", bin <> ":" <> System.get_env("PATH")}
        ],
        stderr_to_stdout: true
      )

    File.exists?(Path.join(project, "gate-ran"))
  end

  defp hook do
    %{
      "hooks" => %{"PreToolUse" => [%{"matcher" => "Bash", "hooks" => [%{"command" => command}]}]}
    } =
      @settings |> File.read!() |> JSON.decode!()

    command
  end
end
