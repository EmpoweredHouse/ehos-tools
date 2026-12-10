defmodule Bench.ParseTest do
  use ExUnit.Case, async: true

  doctest Bench.Settings
  doctest Bench.Case
  doctest Bench.Sample
  doctest Bench.Outcome
  doctest Bench.Verdict

  @commit String.duplicate("a", 40)

  describe "Bench.Case.parse/2" do
    test "reads a case to find" do
      assert Bench.Case.parse("x", case_yaml()) ==
               {:ok,
                %Bench.Case{
                  name: "x",
                  pull_request: 7,
                  skill: "pre-pr-review",
                  expect: :found,
                  base: @commit,
                  head: @commit,
                  fix: @commit,
                  class: "a class",
                  file: "lib/a.ex",
                  defect: "A defect.",
                  found_when: "It says so."
                }}
    end

    test "reads a control, which names no fix" do
      text = case_yaml() |> String.replace("expect: found", "expect: clean")
      text = String.replace(text, "fix: #{@commit}\n", "")
      assert {:ok, %Bench.Case{expect: :clean, fix: nil}} = Bench.Case.parse("x", text)
    end

    test "refuses a case to find with no fix" do
      text = String.replace(case_yaml(), "fix: #{@commit}\n", "")
      assert Bench.Case.parse("x", text) == {:error, "case x: fix must be a full commit"}
    end

    test "refuses an abbreviated commit" do
      text = String.replace(case_yaml(), "head: #{@commit}", "head: aaaaaaa")
      assert Bench.Case.parse("x", text) == {:error, "case x: head must be a full commit"}
    end

    test "refuses another expectation" do
      text = String.replace(case_yaml(), "expect: found", "expect: maybe")
      assert Bench.Case.parse("x", text) == {:error, "case x: expect must be found or clean"}
    end

    test "refuses what is not a map" do
      assert Bench.Case.parse("x", "- a\n") == {:error, "case x is not a YAML map"}
    end
  end

  describe "Bench.Settings.parse/1" do
    test "refuses a budget that is not a positive number" do
      text =
        File.read!(Path.expand("../../settings.yaml", __DIR__))
        |> String.replace("ceiling_usd: 40", "ceiling_usd: 0")

      assert Bench.Settings.parse(text) ==
               {:error, "settings.yaml: ceiling_usd must be a positive number"}
    end
  end

  describe "Bench.Sample.take/3" do
    test "takes the same cases for the same seed, one control among them" do
      cases =
        for n <- 1..6, do: %{name: "c#{n}", expect: if(n == 6, do: :clean, else: :found)}

      sample = Bench.Sample.take(cases, 4, 42)

      assert sample == Bench.Sample.take(Enum.reverse(cases), 4, 42)
      assert length(sample) == 4
      assert Enum.count(sample, &(&1.expect == :clean)) == 1
    end

    test "takes no control in a sample of one" do
      cases = [%{name: "a", expect: :clean}, %{name: "b", expect: :found}]
      assert Bench.Sample.take(cases, 1, 0) == [%{name: "b", expect: :found}]
    end

    test "takes what there is when the sample is larger" do
      cases = [%{name: "a", expect: :found}]
      assert Bench.Sample.take(cases, 4, 0) == cases
    end
  end

  describe "Bench.Outcome.parse/1" do
    test "keeps the cost of a call that ended in an error" do
      json = ~s({"is_error": true, "subtype": "error_max_budget_usd", "total_cost_usd": 5.1,
                 "duration_ms": 10, "result": ""})

      assert Bench.Outcome.parse(json) == %Bench.Outcome{
               text: "",
               cost_usd: 5.1,
               duration_ms: 10,
               tokens: 0,
               refused: [],
               error: "claude answered an error: error_max_budget_usd "
             }
    end

    test "lists the tool calls its permissions refused" do
      json = ~s({"is_error": false, "result": "r", "permission_denials": [
                 {"tool_name": "Bash", "tool_input": {"command": "git diff a..b | head"}},
                 {"tool_name": "Write", "tool_input": {"file_path": "/x"}}]})

      assert Bench.Outcome.parse(json).refused == ["Bash git diff a..b | head", "Write"]
    end

    test "reads output that is not JSON as a failure that cost nothing known" do
      assert Bench.Outcome.parse("Not logged in") ==
               Bench.Outcome.failed("claude printed no JSON object")
    end
  end

  describe "Bench.Verdict.parse/2" do
    test "reads a miss" do
      assert Bench.Verdict.parse(:found, ~s({"found": false, "finding": "", "why": "no"})) ==
               {:missed, "no"}
    end

    test "refuses an answer with no JSON object" do
      assert Bench.Verdict.parse(:found, "I think it found it.") ==
               {:error, "the judge answered no JSON object"}
    end

    test "refuses an answer without the keys of its kind" do
      assert Bench.Verdict.parse(:clean, ~s({"found": true})) ==
               {:error, "the judge's answer has not the expected keys"}
    end
  end

  defp case_yaml do
    """
    pull_request: 7
    skill: pre-pr-review
    expect: found
    base: #{@commit}
    head: #{@commit}
    fix: #{@commit}
    class: a class
    file: lib/a.ex
    defect: A defect.
    found_when: It says so.
    """
  end
end
