defmodule Mix.Tasks.Bench do
  @shortdoc "Runs the benchmark of the way of working on a change"

  @moduledoc """
  Runs the procedure of the way of working that the cases test, before and after a change, and
  says what each side caught and what the run cost (`Bench`, T-33).

      $ mix bench plan    # what a run would review, and with which plugins; spends nothing
      $ mix bench run     # runs it with your Claude credential, and prints the Benchmark: line

  Options:

    * `--base <rev>` - the side before, whose settings and cases the run uses (`origin/main`)
    * `--head <rev>` - the side after (`HEAD`), committed: the working tree is not read
    * `--runs <n>` - the runs of each case on each side, in place of the settings'; the ceiling
      still bounds the run
    * `--case <name>` - this case in place of the sample, repeatable: to try a new case once it is
      on the base, or to look again at one

  Run it in `packages/bench`. Each run puts its worktrees and reports in a new directory under the
  system's temporary directory, so that two runs never share one, and outside every checkout, so
  that a review reads no `CLAUDE.md` of this one. The reports stay there.
  """

  use Mix.Task

  @switches [base: :string, head: :string, runs: :integer, case: :keep]

  @impl Mix.Task
  def run(args) do
    {parsed, command} = OptionParser.parse!(args, strict: @switches)
    {names, opts} = Keyword.pop_values(parsed, :case)
    opts = if names == [], do: opts, else: [{:cases, names} | opts]
    dir = Path.expand("../..")
    work = Path.join(System.tmp_dir!(), "ehos-tools-bench-" <> suffix())

    case {command, Bench.plan(dir, work, opts)} do
      {_command, {:error, message}} ->
        Mix.raise(message)

      {["plan"], {:ok, plan}} ->
        Mix.shell().info(describe(plan))

      {["run"], {:ok, plan}} ->
        # Created here, failing when it exists: no other run, nor anyone else, shares it. Only its
        # owner reads it: the reports quote the branch's code. Under a loose umask another user
        # could write in it before the chmod, such as a `reports` link to their own directory, so
        # it must still be empty after.
        File.mkdir!(work)
        File.chmod!(work, 0o700)
        if File.ls!(work) != [], do: Mix.raise("#{work} was written by someone else: run again")
        report(plan, Bench.run(plan, dir: dir))

      _other ->
        Mix.raise(
          "Usage: mix bench plan | run [--base <rev>] [--head <rev>] [--runs <n>] [--case <name>]"
        )
    end
  end

  defp suffix, do: 6 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)

  defp describe(plan) do
    sides =
      for side <- plan.sides,
          do: "  #{side.name}: #{side.commit}, #{side.skill_id}, #{Enum.join(side.plugins, " ")}"

    cases = for c <- plan.cases, do: "  #{c.name} (#{c.expect})"
    s = plan.settings

    Enum.join(
      ["Sides:"] ++
        sides ++
        ["Sample (seed #{plan.seed}), #{plan.runs} run(s) of each on each side:"] ++
        cases ++
        [
          "Model #{s.model}, judge #{s.judge_model}; at most $#{s.run_budget_usd} and " <>
            "#{s.run_timeout_minutes} min a review, $#{s.ceiling_usd} in all."
        ],
      "\n"
    )
  end

  defp report(plan, results) do
    for line <- Bench.Report.verdicts(results), do: Mix.shell().info(line)
    Mix.shell().info("Reports: #{Path.join(plan.work, "reports")}")
    Mix.shell().info(Bench.Report.line(plan, results))
  end
end
