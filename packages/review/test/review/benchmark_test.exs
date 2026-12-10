defmodule Review.BenchmarkTest do
  use ExUnit.Case, async: true

  import Hammox

  doctest Review.Benchmark

  setup :verify_on_exit!

  @line "Benchmark: pre-pr-review, cases and settings of 0123456789ab: caught 3 of 3 before."

  describe "check/2" do
    test "passes a change to a procedure whose description states the benchmark's line" do
      for path <- [
            "plugins/ehos-core/skills/retro/SKILL.md",
            "plugins/ehos-dev/skills/pre-pr-review/references/procedure.md",
            "plugins/ehos-app/skills/pre-pr-review/SKILL.md"
          ] do
        assert Review.Benchmark.check(body("- #{@line}\n"), [path]) == :ok
      end
    end

    test "passes a line whose result starts with code" do
      text = "Benchmark: `pre-pr-review` caught 1 of 1."
      assert Review.Benchmark.check(body(text), ["plugins/ehos-core/skills/plan/SKILL.md"]) == :ok
    end

    test "passes a line after a code block that holds a comment's opener" do
      text = "```html\n<!--\n```\n\n#{@line}"
      assert Review.Benchmark.check(body(text), ["plugins/ehos-core/skills/plan/SKILL.md"]) == :ok
    end

    test "passes a skill with no cases that says so" do
      line = "Benchmark: no cases for plan; judged by the two reviews and the user."
      assert Review.Benchmark.check(body(line), ["plugins/ehos-core/skills/plan/SKILL.md"]) == :ok
    end

    test "passes a change to no procedure the benchmark judges, with no line" do
      changed = [
        "plugins/ehos-dev/skills/voice/SKILL.md",
        "plugins/ehos-app/skills/pull-request/SKILL.md",
        "packages/bench/cases/1418-export-ignored-removal.yaml"
      ]

      assert Review.Benchmark.check(body("Nothing."), changed) == :ok
    end

    test "refuses a change to a procedure with no line, naming the file" do
      assert Review.Benchmark.check(body("Nothing."), [
               "README.md",
               "plugins/ehos-dev/skills/pre-pr-review/references/correctness.md"
             ]) ==
               {:error,
                refusal("plugins/ehos-dev/skills/pre-pr-review/references/correctness.md")}
    end

    test "refuses a line in a comment, a code block, or with nothing after it" do
      changed = ["plugins/ehos-core/skills/plan/SKILL.md"]

      for text <- [
            "````markdown\n```\n#{@line}\n````",
            "<!-- #{@line} -->",
            "    #{@line}",
            "\t#{@line}",
            "Benchmark: <!-- paste the result here -->",
            "<!-- #{@line}",
            "```text\n#{@line}\n```",
            "Benchmark:",
            "The Benchmark: is missing."
          ] do
        assert Review.Benchmark.check(body(text), changed) ==
                 {:error, refusal("plugins/ehos-core/skills/plan/SKILL.md")},
               text
      end
    end

    test "refuses a description that is nil for a change to a procedure" do
      assert Review.Benchmark.check(nil, ["plugins/ehos-core/agents/reader.md"]) ==
               {:error, refusal("plugins/ehos-core/agents/reader.md")}
    end
  end

  describe "Review.pull_request/2" do
    test "checks the benchmark against the files the merge commit changes against its first parent" do
      mock_env(body(@line))
      mock_changed(["plugins/ehos-core/skills/plan/SKILL.md"])

      assert Review.pull_request("repo", env: Review.EnvMock, git: Review.GitMock) == :ok
    end

    test "refuses a change to a procedure whose description has no line" do
      mock_env(body("Nothing."))
      mock_changed(["plugins/ehos-core/skills/plan/SKILL.md"])

      assert {:error, "the pull request changes plugins/ehos-core/skills/plan/SKILL.md" <> _rest} =
               Review.pull_request("repo", env: Review.EnvMock, git: Review.GitMock)
    end

    test "refuses a description with no review before it lists any file" do
      mock_env("## What\n\nA fix.\n")
      expect(Review.GitMock, :changed_files, 0, fn _dir, _commit -> [] end)

      assert {:error, "the pull request's description has no `## Review` section." <> _rest} =
               Review.pull_request("repo", env: Review.EnvMock, git: Review.GitMock)
    end
  end

  defp refusal(path),
    do:
      "the pull request changes #{path}, a procedure the benchmark judges, and its description " <>
        "has no `Benchmark:` line. Run `mix bench run` in packages/bench and copy the line it " <>
        "prints into \"How it was tested\". For a skill with no cases, write `Benchmark: no " <>
        "cases for <skill>; judged by the two reviews and the user.` (.claude/review.md, \"The " <>
        "pull request\"). Then edit the description: re-running the job reads the description " <>
        "it had."

  defp body(tested),
    do:
      "## What\n\nA change.\n\n## How it was tested\n\n#{tested}\n\n## Review\n\nNothing found.\n"

  defp mock_env(body), do: stub(Review.EnvMock, :get, fn "PULL_REQUEST_BODY" -> body end)

  defp mock_changed(files),
    do: expect(Review.GitMock, :changed_files, fn "repo", "HEAD" -> files end)
end
