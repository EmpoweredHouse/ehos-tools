defmodule Ehosctl.Shapes do
  @moduledoc """
  The rules a person's text from `ehosctl` keeps, read on the rendered text
  ([T-60](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0060-every-ehosctl-command-answers-in-t-28-s-shapes-a-record-in-fields-a-command-to-run-under-next-and-text-is-for-people.md)),
  for `Ehosctl.Case.assert_shaped/2`:

  - stdout's first line starts with an outcome mark (`✓ ✗ ! ·`), a table header or a field line;
  - no line starts with exactly one space;
  - `Next:` has an empty line above it, unless it is the first line;
  - no subcommand of `ehosctl` is named outside `Next:`, `What to do:`, a command on its own line
    and the backquotes `Ehosctl.Output.mentioned/2` writes;
  - every block on stderr starts with `ehosctl`, an outcome mark, `==> `, an indented line, the
    header of what another program printed, the line of the installation (T-52), the hint after
    a refused command line, a question with its default, or a question that asks for a name
    again before a removal; what a person reads before a yes or no question is a result, whose
    first block alone starts so, and so is what `@reviewed`'s commands print before the error
    that stops their question.

  `@permanent` are the commands whose text stays outside the shapes, each with its reason, and
  `@documents` the ones that print a document another wrote as JSON, whose stdout is exempt for
  good when they do, and whose stderr is still judged.

  Every other command has a run the rules judge, each subcommand of a group its own:
  `judged/1` notes each path judged, and `refute_unjudged/1` fails a run of every test that
  leaves a command without one.
  """

  # Text that is not a result in the shapes, for good.
  @permanent [
    # Optimus's help, and the version CI reads on the first line.
    ["help"],
    # A credential a script reads whole: `$(ehosctl credential shop)`.
    ["credential"],
    # Each line as its application wrote it.
    ["logs"],
    # A SQL script a person pipes to psql: `ehosctl resources prepare-sql … | psql`.
    ["resources", "prepare-sql"]
  ]

  # Commands that print what a person reads before their question (`Ehosctl.Output.before_question/1`)
  # and then meet an error that stops it: the review stays on stderr, a result before the error.
  @reviewed [
    # The promotion review, and then why nobody can approve the promotion now.
    ["approve"]
  ]

  # Commands whose answer, without --json too, is a document as another wrote it: printed whole as
  # JSON, for good, when it is one, and judged otherwise, as their outcomes are.
  @documents [
    # The rows of an application's query: a person reads its fields, a program pipes them.
    ["call"],
    # A graph document as EHOS keeps it, which a program reads as it is.
    ["graph"]
  ]

  @doc """
  The path of the command `argv` runs, by the names of `Ehosctl.CLI.optimus/0`'s subcommands:
  `["people", "invite"]` for `people invite ada@example.com --installation office`, and
  `["help"]` for help or the version, which no command prints. It reads the command line as
  `Ehosctl.CLI.main/2` does: help is the whole line, `help <command>`, or a last `--help` or `-h`
  after no `--`, and `--installation` may come before a subcommand's name.
  """
  @spec path([String.t()]) :: [String.t()]
  def path(argv) do
    {node, path} = walk(optimus(), without_installation(argv), [])
    if help?(argv) or group_help?(node, path), do: ["help"], else: path
  end

  defp help?(argv) when argv in [[], ["--help"], ["-h"], ["--version"]], do: true
  defp help?(["help" | _words]), do: true

  defp help?(argv) do
    {words, last} = Enum.split(argv, -1)
    last in [["--help"], ["-h"]] and "--" not in words
  end

  defp without_installation(["--installation", _name | words]), do: words
  defp without_installation(["--installation=" <> _name | words]), do: words
  defp without_installation([word | words]), do: [word | without_installation(words)]
  defp without_installation([]), do: []

  # Built once: each of the thousands of runs through `ehosctl/2` would build it again.
  defp optimus do
    case :persistent_term.get({__MODULE__, :optimus}, nil) do
      nil ->
        optimus = Ehosctl.CLI.optimus()
        :persistent_term.put({__MODULE__, :optimus}, optimus)
        optimus

      optimus ->
        optimus
    end
  end

  # A group of subcommands named without one prints its help, unless it is a command that runs
  # bare (`Ehosctl.CLI.main/2`).
  defp group_help?(%Optimus{subcommands: [_ | _]}, path), do: not runs_bare?(path)
  defp group_help?(_node, _path), do: false

  defp walk(%Optimus{subcommands: subcommands} = node, [word | words], path) do
    case Enum.find(subcommands || [], &(&1.name == word)) do
      nil -> {node, path}
      subcommand -> walk(subcommand, words, path ++ [word])
    end
  end

  defp walk(node, [], path), do: {node, path}

  @doc """
  The exemption from the rules of what `argv` printed on `stdout`, with its command's path
  (`path/1`): for good, under `--json`, which is for scripts, or for a path with every path under
  it; or for stdout alone, when a command printed a document another wrote as one JSON document
  (`:document`).
  """
  @spec exemption([String.t()], String.t()) :: {:permanent | :document | nil, [String.t()]}
  def exemption(argv, stdout) do
    path = path(argv)

    cond do
      "--json" in argv -> {:permanent, path}
      Enum.any?(@permanent, &List.starts_with?(path, &1)) -> {:permanent, path}
      path in @documents and document?(stdout) -> {:document, path}
      true -> {nil, path}
    end
  end

  @doc "Notes that a run of the command at `path` was judged, for `refute_unjudged/1`."
  @spec judged([String.t()]) :: :ok
  def judged(path) do
    :ets.insert(__MODULE__, {path})
    :ok
  end

  @doc """
  After a run of every test, fails it, as a failed test does, when a command that runs
  (`unjudged/1`) has no run the rules judged (`judged/1`): it could print outside the shapes,
  and no test would see it. A run under `--json` or of help is not judged. A run that names
  files, lines or tags runs part of the tests, and is not judged. `argv` are the arguments Mix
  was run with.
  """
  @spec refute_unjudged([String.t()]) :: :ok
  def refute_unjudged(argv) do
    judged = for {path} <- :ets.tab2list(__MODULE__), do: path
    unjudged = unjudged(judged)

    if unjudged != [] and whole_run?(argv) do
      IO.puts(
        :stderr,
        "\nThese commands have no run through ehosctl/2 that the shapes of T-60 judged; " <>
          "give each a test that runs it, without --json, and the run fails:\n  " <>
          Enum.map_join(unjudged, "\n  ", &Enum.join(&1, " "))
      )

      # As `mix test` fails a run: once it has finished, so `mix check` runs its other steps.
      System.at_exit(fn _status ->
        IO.puts(:stderr, "Commands with no judged run are listed above (Ehosctl.Shapes).")
        exit({:shutdown, 1})
      end)
    end

    :ok
  end

  @doc """
  The paths of the commands that run, and that none of the `judged` paths is, but for those
  exempt for good: each subcommand without subcommands of its own, whether a command declares
  it or mounts it, and a command with subcommands that runs bare. A run of one subcommand is no
  run of another in its group.
  """
  @spec unjudged([[String.t()]]) :: [[String.t()]]
  def unjudged(judged) do
    for path <- runnable(optimus(), []),
        not Enum.any?(@permanent, &List.starts_with?(path, &1)),
        path not in judged,
        do: path
  end

  defp runnable(%Optimus{subcommands: subcommands}, path) when subcommands in [nil, []],
    do: [path]

  defp runnable(%Optimus{subcommands: subcommands}, path) do
    under = Enum.flat_map(subcommands, &runnable(&1, path ++ [&1.name]))
    if runs_bare?(path), do: [path | under], else: under
  end

  # As `Ehosctl.CLI.main/2` runs a group: only a command, also one mounted under another, may run
  # bare; a group a command declares in its own spec prints its help.
  defp runs_bare?(path), do: bare?(Ehosctl.CLI.commands(), path)

  defp bare?(commands, [name | rest]) do
    case Enum.find(commands, &(Atom.to_string(&1.name()) == name)) do
      nil -> false
      command -> bare_command?(command, rest)
    end
  end

  defp bare?(_commands, []), do: false

  defp bare_command?(command, rest) do
    Code.ensure_loaded!(command)
    bare_command?(command, rest, function_exported?(command, :runs_bare?, 0))
  end

  defp bare_command?(command, [], runs_bare?), do: runs_bare? and command.runs_bare?()

  defp bare_command?(command, rest, _runs_bare?) do
    under = if function_exported?(command, :mounted, 0), do: command.mounted(), else: []
    bare?(under, rest)
  end

  @doc """
  Whether `argv`, the arguments Mix was run with, run every test: `mix check`, or `mix test`
  with no file, tag or other choice of tests, only options that change how they run.
  """
  @spec whole_run?([String.t()]) :: boolean()
  def whole_run?(["check"]), do: true
  def whole_run?(["test" | args]), do: Enum.all?(how_tests_run(args))
  def whole_run?(_argv), do: false

  defp how_tests_run(["--seed", seed | args]),
    do: [seed =~ ~r/\A\d+\z/ | how_tests_run(args)]

  defp how_tests_run([arg | args]),
    do: [arg in ~w(--warnings-as-errors --trace --cover) | how_tests_run(args)]

  defp how_tests_run([]), do: []

  # A JSON array or object, alone on stdout.
  defp document?(stdout) do
    text = String.trim(stdout)
    String.starts_with?(text, ["[", "{"]) and match?({:ok, _document}, JSON.decode(text))
  end

  @doc """
  Every rule `stdout` and `stderr` break, each as a sentence with the line that breaks it, for the
  command at `path` (`path/1`).
  """
  @spec broken(String.t(), String.t(), [String.t()]) :: [String.t()]
  def broken(stdout, stderr, path \\ []) do
    out = lines(stdout)
    err = lines(stderr)

    first_line(out) ++
      for(line <- out ++ err, line =~ ~r/\A [^ ]/, do: "a line starts with one space: #{line}") ++
      next_apart(out) ++ named(out) ++ named(err) ++ stderr_blocks(err, asked(path))
  end

  # The text a person reads: on a terminal, its colours are escapes around it.
  defp lines(text) do
    case text |> String.replace(~r/\e\[[0-9;]*m/, "") |> String.trim_trailing("\n") do
      "" -> []
      text -> String.split(text, "\n")
    end
  end

  defp first_line([]), do: []

  defp first_line([first | rest]) do
    if mark?(first) or header?(first) or field?(first) or headed?(first, rest),
      do: [],
      else: ["stdout's first line is no outcome, table or field: #{first}"]
  end

  defp mark?(line), do: line =~ ~r/\A[✓✗!·] /u
  # A table's header, as `Ehosctl.Output.table/2` writes it: the columns' names in capitals.
  defp header?(line), do: line =~ ~r/\A[A-Z][A-Z0-9 _\/()-]*\z/
  # A field of `Ehosctl.Output.fields/1`: a label at the left edge, three spaces, its value.
  defp field?(line), do: line =~ ~r/\A\S.*? {3,}\S/u
  # A group of fields under its heading.
  defp headed?(first, [second | _rest]), do: first =~ ~r/\A\S/ and field?(second)
  defp headed?(_first, []), do: false

  defp next_apart(out) do
    for {"Next:", index} <- Enum.with_index(out),
        index > 0,
        Enum.at(out, index - 1) != "",
        do: "Next: has no empty line above it"
  end

  # A command is named for a person to run under `Next:` or `What to do:`, on a line of its own
  # (`Ehosctl.Output.commands/2`), or, only referred to, between backquotes.
  defp named(lines) do
    names = Enum.map_join(optimus().subcommands, "|", &Regex.escape(&1.name))
    named = ~r/\behosctl (?:#{names})\b/

    lines
    |> outside_commands()
    |> Enum.map(&String.replace(&1, ~r/`[^`]*`/, ""))
    |> Enum.filter(&(&1 =~ named))
    |> Enum.map(&"a command is named inside a sentence: #{&1}")
  end

  defp outside_commands(lines) do
    {kept, _under} =
      Enum.reduce(lines, {[], false}, fn line, {kept, under?} ->
        cond do
          line == "Next:" or String.starts_with?(line, "What to do:") -> {kept, true}
          under? and String.starts_with?(line, "  ") -> {kept, true}
          command_line?(line) -> {kept, false}
          true -> {[line | kept], false}
        end
      end)

    Enum.reverse(kept)
  end

  # A command alone on an indented line, as `Ehosctl.Output.commands/2` writes it, after the
  # variables it sets, as `EHOSCTL_CA_FILE=ca.crt ehosctl login …`: a sentence that starts with
  # one ends with its full stop.
  defp command_line?(line),
    do: line =~ ~r/\A {2,}(?:[A-Z_][A-Z0-9_]*=\S+ )*ehosctl / and not String.ends_with?(line, ".")

  # Besides the shapes of a result and a warning, stderr holds the line of the installation a
  # command acts on (T-52), the hint after a command line ehosctl refused
  # (`Ehosctl.CLI.main/2`), and questions with their defaults, which wait at the end of the line,
  # each answered without a new line: `Port of the API [8080]: Port of the health check [8081]: `,
  # or `Invite them into the installation? [y/N] `; and a question that asks a person to type a
  # name again before ehosctl removes what it names: `Type ledger-pr-12 to remove the environment: `.
  # A yes or no question, and, for `@reviewed`'s commands, the error that stops one.
  defp asked(path) when path in @reviewed, do: ~r/\[(?:y\/N|Y\/n)\] |\Aehosctl: /
  defp asked(_path), do: ~r/\[(?:y\/N|Y\/n)\] /

  @stderr_starts ~r/\A(ehosctl\b|[✓✗!·] |==> |  |\S+ printed( nothing\.|:\z)|Installation: |See `ehosctl help\b|[^\n]*\[(?:y\/N|Y\/n)\] |Type \S+ to remove [^\n]*?: )/u

  # What a person reads to answer a question comes before it on stderr (`Output.before_question/1`),
  # as a result would on stdout, also when an error stops `@reviewed`'s question: its first block
  # starts in a shape, and the blocks after it are its own, as a result's are.
  defp stderr_blocks(err, asked) do
    blocks = err |> Enum.chunk_by(&(&1 == "")) |> Enum.reject(&(hd(&1) == ""))

    blocks
    |> Enum.split_while(&(not Enum.any?(&1, fn line -> line =~ asked end)))
    |> case do
      {_before, []} -> blocks
      {before, rest} -> Enum.take(before, 1) ++ rest
    end
    |> Enum.map(&hd/1)
    |> Enum.reject(&(&1 =~ @stderr_starts or &1 =~ ~r/\A(?:[^\[\n]*\[[^\]\n]*\]: )+\z/u))
    |> Enum.map(&"a block on stderr starts in no shape: #{&1}")
  end
end
