defmodule Bench.Report do
  @moduledoc """
  What a run says: the `Benchmark:` line a pull request's description carries, and the verdict of
  each review, with the words the judge quoted, so a person can check each one.
  """

  alias Bench.{Plan, Result}

  @doc ~S"""
  The line for "How it was tested": the skill, the base the cases and settings came from, the
  sample and its seed, what each side caught of the cases it reviewed, the findings of the
  controls, the runs of each, and the run's time, tokens and cost at the API's list price, which
  `claude` reports: on a subscription, a run uses its limits and is not billed. A review that failed or was
  skipped is said, and counts as no catch.
  """
  @spec line(Plan.t(), [Result.t()]) :: String.t()
  def line(%Plan{} = plan, results) do
    cost = Bench.cost(results)

    "Benchmark: #{plan.settings.skill}, cases and settings of #{short(plan.base)}, " <>
      "sample #{length(plan.cases)} (seed #{plan.seed}), #{plan.settings.model}: " <>
      "caught #{caught(results, :before)} before, #{caught(results, :after)} after; " <>
      "control findings #{findings(results, :before)} before, #{findings(results, :after)} " <>
      "after; n=#{plan.runs}#{gaps(results)}; " <>
      "#{minutes(cost.ms)} min, #{millions(cost.tokens)} M tokens, $#{dollars(cost.usd)} at API list price."
  end

  @doc "One line for each review: its case, side and run, the verdict, and its cost."
  @spec verdicts([Result.t()]) :: [String.t()]
  def verdicts(results) do
    for r <- results do
      usd = if r.review, do: dollars(r.review.cost_usd), else: "0.00"
      "#{r.case.name} #{r.side} #{r.run}: #{verdict(r.verdict)} ($#{usd}#{refused(r.review)})"
    end
  end

  defp refused(%Bench.Outcome{refused: [_one | _more] = refused}),
    do: ", #{length(refused)} tool calls refused"

  defp refused(_outcome), do: ""

  defp caught(results, side) do
    scored = for r <- results, r.side == side, r.case.expect == :found, do: r
    "#{Enum.count(scored, &match?({:found, _finding, _why}, &1.verdict))} of #{length(scored)}"
  end

  defp findings(results, side) do
    counts = for %{side: ^side, verdict: {:findings, n}} <- results, do: n
    if counts == [], do: "none", else: Enum.join(counts, " and ")
  end

  defp gaps(results) do
    failed = Enum.count(results, &match?({:error, _message}, &1.verdict))
    skipped = Enum.count(results, &(&1.verdict == :skipped))

    [{failed, "failed"}, {skipped, "skipped at the ceiling"}]
    |> Enum.reject(fn {n, _word} -> n == 0 end)
    |> Enum.map_join("", fn {n, word} -> "; #{n} #{word}" end)
  end

  defp verdict({:found, finding, _why}), do: "found: \"#{finding}\""
  defp verdict({:missed, why}), do: "missed: #{why}"
  defp verdict({:findings, n}), do: "#{n} findings of high or medium weight"
  defp verdict({:error, message}), do: "failed: #{message}"
  defp verdict(:skipped), do: "skipped at the ceiling"

  defp minutes(ms), do: round(ms / 60_000)

  defp millions(tokens), do: :erlang.float_to_binary(tokens / 1_000_000, decimals: 1)

  defp dollars(usd), do: :erlang.float_to_binary(usd / 1, decimals: 2)

  defp short(commit), do: binary_part(commit, 0, 12)
end
