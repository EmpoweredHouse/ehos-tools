defmodule Review.Benchmark do
  @moduledoc """
  CI's check that a pull request which changes a procedure the benchmark judges states the
  benchmark's result (T-33, T-55): the `Benchmark:` line that `mix bench run` prints, in
  `packages/bench`, or, for a skill with no cases yet, a line that says so.

  The procedures are every file of the `ehos-core` plugin and of a domain plugin's
  `pre-pr-review`, until `ehos-core` holds it. The check reads that a line is there, not that it
  is true: the author ran the benchmark, and a reviewer can run it again.
  """

  @judged [~r{\Aplugins/ehos-core/}, ~r{\Aplugins/[^/]+/skills/pre-pr-review/}]

  @doc ~S"""
  Returns `:ok` when no file of `changed` is a procedure the benchmark judges, or when `body`
  holds a line, or a list item, that starts with `Benchmark:` and says something after it,
  outside a comment and a code block. Otherwise returns `{:error, message}`, naming the first
  such file and what to write.

      iex> Review.Benchmark.check("## How it was tested\n\nBenchmark: caught 3 of 3.\n",
      ...>   ["plugins/ehos-core/skills/plan/SKILL.md"])
      :ok

      iex> Review.Benchmark.check(nil, ["packages/ehosctl/lib/ehosctl.ex"])
      :ok
  """
  @spec check(String.t() | nil, [String.t()]) :: :ok | {:error, String.t()}
  def check(body, changed) do
    case Enum.find(changed, fn path -> Enum.any?(@judged, &Regex.match?(&1, path)) end) do
      nil -> :ok
      path -> stated(body || "", path)
    end
  end

  # Indented at most 3 spaces, since 4 or a tab make a code block; then something on the line
  # other than the marks `prose/1` leaves where a comment or code was: a line that holds only a
  # comment says nothing.
  defp stated(body, path) do
    if Regex.match?(~r/^ {0,3}(?:[-*+][ \t]+)?Benchmark:[^\n]*[^\s\0]/m, prose(body)),
      do: :ok,
      else:
        {:error,
         "the pull request changes #{path}, a procedure the benchmark judges, and its " <>
           "description has no `Benchmark:` line. Run `mix bench run` in packages/bench and " <>
           "copy the line it prints into \"How it was tested\". For a skill with no cases, " <>
           "write `Benchmark: no cases for <skill>; judged by the two reviews and the user.` " <>
           "(.claude/review.md, \"The pull request\"). Then edit the description: re-running " <>
           "the job reads the description it had."}
  end

  # What is not the description's text, as `EhosApp.Review` reads it for `## Review`, in one pass
  # from the left, so that whichever starts first wins: a `<!--` in code opens no comment, and a
  # fence in a comment opens no code. A fenced block is closed by a fence of the same character at
  # least as long, or by the end of the text; then an inline code span; then a comment, closed or
  # not.
  @not_text ~r/
      ^\ {0,3} (?: (`{3,}) [^`\n]* | (~{3,}) [^\n]* ) \n
        .*? (?: ^\ {0,3} (?: \1`* | \2~* ) [ \t]* $ | \z)
    | (`+) [^`\n] [^\n]*? \3
    | <!-- .*? (?: --> | \z)
  /msx

  # A mark where the text was, so that what follows it cannot begin a line.
  defp prose(body) do
    body
    |> String.replace(~r/\r\n?/, "\n")
    |> String.replace(@not_text, "\0")
  end
end
