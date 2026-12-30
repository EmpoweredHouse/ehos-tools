defmodule Ehosctl.PlatformReport do
  @moduledoc """
  Gives what `ehos_platform` says the shapes of
  [T-28](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0028-ehosctl-says-everything-in-a-few-shared-shapes-built-as-tagged-data-and-colours-them-only-on-a-terminal-without-no-color.md):
  an `EhosPlatform.Report` becomes an outcome, its values, its tables, what another program
  printed and the next commands, and each `t:EhosPlatform.Report.event/0` of a long command a
  line on stderr.
  """

  alias Ehosctl.Output
  alias EhosPlatform.Report

  @minute 60_000

  @doc """
  `report` as a command's text: the outcome, its values under it with the place of each secret,
  a warning for each secret a person must act on now and each of the report's own warnings,
  each table under its heading, what another program printed, and the commands to run next,
  each part after an empty line.

      iex> %EhosPlatform.Report{
      ...>   outcome: "The server ehos-office is up, with k3s.",
      ...>   values: [{"Address", "203.0.113.10"}],
      ...>   next: ["ehosctl server tunnel --installation office"]
      ...> }
      ...> |> Ehosctl.PlatformReport.text()
      ...> |> Ehosctl.Output.render(false)
      ...> |> IO.chardata_to_string()
      "✓ The server ehos-office is up, with k3s.\\n  Address   203.0.113.10\\n\\nNext:\\n  ehosctl server tunnel --installation office"
  """
  @spec text(Report.t()) :: Output.text()
  def text(%Report{} = report) do
    {secret_values, secret_warnings} = Output.secrets(report.secrets)
    values = report.values ++ secret_values

    warnings =
      secret_warnings ++
        Enum.map(report.warnings, fn {head, explanation} -> Output.warning(head, explanation) end)

    Output.lines(
      [
        Output.outcome(report.ending, report.outcome),
        if(values != [], do: Output.values(values))
      ] ++
        Enum.flat_map(warnings, &["", &1]) ++
        Enum.flat_map(report.tables, &["", table(&1)]) ++
        Enum.flat_map(report.tool_output, fn {tool, printed} ->
          ["", Output.tool_output(tool, printed)]
        end) ++
        if(report.next != [], do: ["", Output.next(report.next)], else: [])
    )
  end

  @doc """
  Prints `event` on stderr: a step and a wait as progress, a warning in its own shape, and what
  another program printed under its name. A wait is said when it begins, and then with how
  long it has lasted, as often as `ehos_platform` says it: once a minute.
  """
  @spec progress(Report.event()) :: :ok
  def progress({:step, text}), do: Output.progress(text)
  def progress({:waiting, text, 0}), do: Output.progress(text)

  def progress({:waiting, _text, elapsed}),
    do: Output.progress("The wait has lasted #{minutes(div(elapsed, @minute))}")

  def progress({:warning, head, explanation}), do: Output.warn(head, explanation)
  def progress({:tool_output, tool, printed}), do: Output.aside(Output.tool_output(tool, printed))

  @doc """
  An error of `ehos_platform` as an error of `ehosctl`: a sentence stays a sentence, and what
  another program printed stays apart, so that `Ehosctl.Output.error/4` shows it under the name
  of the program.

      iex> EhosPlatform.Failure.new("`helm` failed with exit status 1.", "helm", "Error: timeout")
      ...> |> Ehosctl.PlatformReport.failure()
      %Ehosctl.Failure{said: "`helm` failed with exit status 1.",
        tool_output: [{"helm", "Error: timeout"}]}
  """
  @spec failure(EhosPlatform.Failure.message()) :: Ehosctl.Failure.message()
  def failure(message) when is_binary(message), do: message

  def failure(%EhosPlatform.Failure{said: said, tool_output: tool_output}),
    do: Ehosctl.Failure.new(said, tool_output: tool_output)

  # A heading as `Ehosctl.Output.fields/1` gives one, bold on a terminal, and the table under it
  # at the left edge (T-60).
  defp table({heading, _columns, []}), do: [Owl.Data.tag(heading, :bright), "\n", Output.none()]

  defp table({heading, columns, rows}) do
    table = rows |> Enum.map(&(columns |> Enum.zip(&1) |> Map.new())) |> Output.table(columns)
    [Owl.Data.tag(heading, :bright), "\n", table]
  end

  defp minutes(1), do: "1 minute"
  defp minutes(count), do: "#{count} minutes"
end
