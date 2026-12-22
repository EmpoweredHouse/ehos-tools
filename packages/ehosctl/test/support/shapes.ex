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
    a refused command line, or a question with its default.

  The commands that break a rule today are `@exempt`, by their path, until a change moves them
  onto the shapes; `@permanent` are the ones whose text stays outside the shapes, each with its
  reason.
  """

  # The commands that break a rule today, by their path: each later phase of ehos-tools#1754
  # takes off the ones it moves, and the list ends empty. A command on it that breaks no rule in
  # a run of every test fails the run (`refute_stale/1`).
  @exempt [
    ~w(approve),
    ~w(apps),
    ~w(apps history),
    ~w(apps review),
    ~w(apps show),
    ~w(apps sign-in agree),
    ~w(apps sign-in list),
    ~w(apps sign-in withdraw),
    ~w(assistant-clients),
    ~w(assistant-clients add),
    ~w(assistant-clients remove),
    ~w(assistants),
    ~w(assistants end),
    ~w(audit),
    ~w(builds list),
    ~w(builds openapi),
    ~w(builds register),
    ~w(call),
    ~w(changelog),
    ~w(db connect),
    ~w(db end),
    ~w(db sessions),
    ~w(db trust-ca),
    ~w(db tunnel),
    ~w(doctor),
    ~w(domains),
    ~w(domains map),
    ~w(domains remove),
    ~w(domains show),
    ~w(env bind),
    ~w(env parked list),
    ~w(env quota show),
    ~w(env remove),
    ~w(env show),
    ~w(env start-without-data),
    ~w(env template bind),
    ~w(env template create),
    ~w(env template people agree),
    ~w(env template people show),
    ~w(env template people withdraw),
    ~w(env template remove),
    ~w(env template role-entry list),
    ~w(env template role-entry remove),
    ~w(env template role-entry set),
    ~w(env template service-entry agree),
    ~w(env template service-entry list),
    ~w(env template service-entry remove),
    ~w(env template service-entry set),
    ~w(env template service-entry withdraw),
    ~w(env template show),
    ~w(env template unbind),
    ~w(env template update),
    ~w(env unbind),
    ~w(github link),
    ~w(github list),
    ~w(github remove),
    ~w(graph),
    ~w(init),
    ~w(install),
    ~w(installations list),
    ~w(installations remove),
    ~w(installations use),
    ~w(landscape),
    ~w(license install),
    ~w(license refresh),
    ~w(license register),
    ~w(license report),
    ~w(license request-enterprise),
    ~w(license show),
    ~w(link),
    ~w(login),
    ~w(mail agree),
    ~w(mail agreements),
    ~w(mail withdraw),
    ~w(people agree),
    ~w(people agreements),
    ~w(people disable),
    ~w(people github list),
    ~w(people github remove),
    ~w(people invite),
    ~w(people list),
    ~w(people mailbox-code),
    ~w(people rename),
    ~w(people resend-invitation),
    ~w(people reset-password),
    ~w(people show),
    ~w(people sign-out),
    ~w(people withdraw),
    ~w(promote),
    ~w(promotions),
    ~w(promotions show),
    ~w(refuse),
    ~w(resources add-database),
    ~w(resources classify),
    ~w(resources mark-gone),
    ~w(resources prepare-sql),
    ~w(resources remove-database),
    ~w(resources show),
    ~w(role-bindings list),
    ~w(role-bindings roles),
    ~w(role-bindings unbind),
    ~w(roles),
    ~w(secrets delete),
    ~w(secrets list),
    ~w(secrets rotate),
    ~w(secrets set),
    ~w(server export),
    ~w(server handover),
    ~w(server import),
    ~w(server tunnel),
    ~w(server up),
    ~w(services agree),
    ~w(services agree-hosts),
    ~w(services list),
    ~w(services withdraw),
    ~w(services withdraw-hosts),
    ~w(status),
    ~w(status domain),
    ~w(terminals),
    ~w(terminals sign-out),
    ~w(trusts add),
    ~w(trusts list),
    ~w(trusts remove),
    ~w(unlink),
    ~w(upgrade),
    ~w(versions),
    ~w(whoami)
  ]

  # Text that is not a result in the shapes, for good.
  @permanent [
    # Optimus's help, and the version CI reads on the first line.
    ["help"],
    # A credential a script reads whole: `$(ehosctl credential shop)`.
    ["credential"],
    # Each line as its application wrote it.
    ["logs"]
  ]

  @doc """
  Notes that the exempt command at `path` broke a rule of the shapes in one run, or broke none,
  for `refute_stale/1`.
  """
  @spec seen([String.t()], boolean()) :: :ok
  def seen(path, broke?) do
    :ets.insert(__MODULE__, {path, broke?})
    :ok
  end

  @doc """
  After a run of every test, fails it, as a failed test does, when a command `@exempt` lists
  ran and broke no rule: its phase moved it, and it comes off the list, so the list never
  outlives its commands. A run that names files, lines or tags sees part of a command's tests,
  and is not judged. `argv` are the arguments Mix was run with.
  """
  @spec refute_stale([String.t()]) :: :ok
  def refute_stale(argv) do
    stale =
      for path <- @exempt,
          seen = :ets.lookup(__MODULE__, path),
          seen != [],
          not Enum.any?(seen, fn {_path, broke?} -> broke? end),
          do: Enum.join(path, " ")

    if stale != [] and whole_run?(argv) do
      IO.puts(
        :stderr,
        "\nThese commands are exempt from the shapes of T-60 and broke none of their rules; " <>
          "take them off the list in test/support/shapes.ex, and the run fails:\n  " <>
          Enum.join(stale, "\n  ")
      )

      # As `mix test` fails a run: once it has finished, so `mix check` runs its other steps.
      System.at_exit(fn _status ->
        IO.puts(:stderr, "Exempt commands that broke no rule are listed above (Ehosctl.Shapes).")
        exit({:shutdown, 1})
      end)
    end

    :ok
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
  defp group_help?(%Optimus{subcommands: [_ | _]}, [name]) do
    command = Enum.find(Ehosctl.CLI.commands(), &(Atom.to_string(&1.name()) == name))
    Code.ensure_loaded!(command)
    not (function_exported?(command, :runs_bare?, 0) and command.runs_bare?())
  end

  defp group_help?(%Optimus{subcommands: [_ | _]}, _path), do: true
  defp group_help?(_node, _path), do: false

  defp walk(%Optimus{subcommands: subcommands} = node, [word | words], path) do
    case Enum.find(subcommands || [], &(&1.name == word)) do
      nil -> {node, path}
      subcommand -> walk(subcommand, words, path ++ [word])
    end
  end

  defp walk(node, [], path), do: {node, path}

  @doc """
  The exemption from the rules of what `argv` printed, with its command's path (`path/1`): for
  good, under `--json`, which is for scripts, or for a path with every path under it; or until a
  change moves the command, by its path itself.
  """
  @spec exemption([String.t()]) :: {:permanent | :until_moved | nil, [String.t()]}
  def exemption(argv) do
    path = path(argv)

    cond do
      "--json" in argv -> {:permanent, path}
      Enum.any?(@permanent, &List.starts_with?(path, &1)) -> {:permanent, path}
      path in @exempt -> {:until_moved, path}
      true -> {nil, path}
    end
  end

  @doc """
  Every rule `stdout` and `stderr` break, each as a sentence with the line that breaks it.
  """
  @spec broken(String.t(), String.t()) :: [String.t()]
  def broken(stdout, stderr) do
    out = lines(stdout)
    err = lines(stderr)

    first_line(out) ++
      for(line <- out ++ err, line =~ ~r/\A [^ ]/, do: "a line starts with one space: #{line}") ++
      next_apart(out) ++ named(out) ++ named(err) ++ stderr_blocks(err)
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

  # A command alone on an indented line, as `Ehosctl.Output.commands/2` writes it: a sentence
  # that starts with one ends with its full stop.
  defp command_line?(line), do: line =~ ~r/\A {2,}ehosctl / and not String.ends_with?(line, ".")

  # Besides the shapes of a result and a warning, stderr holds the line of the installation a
  # command acts on (T-52), the hint after a command line ehosctl refused
  # (`Ehosctl.CLI.main/2`), and questions with their defaults, which wait at the end of the line,
  # each answered without a new line: `Port of the API [8080]: Port of the health check [8081]: `.
  @stderr_starts ~r/\A(ehosctl\b|[✓✗!·] |==> |  |\S+ printed( nothing\.|:\z)|Installation: |See `ehosctl help\b)/u

  defp stderr_blocks(err) do
    err
    |> Enum.chunk_by(&(&1 == ""))
    |> Enum.reject(&(hd(&1) == ""))
    |> Enum.map(&hd/1)
    |> Enum.reject(&(&1 =~ @stderr_starts or &1 =~ ~r/\A(?:[^\[\n]*\[[^\]\n]*\]: )+\z/u))
    |> Enum.map(&"a block on stderr starts in no shape: #{&1}")
  end
end
