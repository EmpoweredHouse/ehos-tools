defmodule Ehosctl.Output do
  @moduledoc """
  How every command answers: words for a person on stdout by default, one JSON document on
  stdout under `--json`, and errors on stderr with an exit code that names their kind.

  The exit codes are a contract with scripts, so a kind keeps its code across versions:

  | Code | Kind | Meaning |
  | --- | --- | --- |
  | 0 | | Done |
  | 1 | `:failed` | The command failed for a reason of its own, which it names |
  | 2 | `:invalid` | The command line, or a variable such as `EHOSCTL_CA_FILE`, is not one `ehosctl` accepts |
  | 3 | `:refused` | EHOS refused the request |
  | 4 | `:not_signed_in` | No installation is signed in to, or its sign-in has expired |
  | 5 | `:unreachable` | The installation did not answer, or what a command waited for may still change |
  | 130 | | Ctrl-C, or SIGINT to its process group, ended the VM at once, with no cleanup (T-70); the shell gives the code, not `ehosctl` |
  | 143 | | `ehosctl` was stopped, by SIGTERM or the end of the process that started it, and ended the programs its command started first (`Ehosctl.Stopping`); `ehosctl db tunnel` and `ehosctl db connect` ended their data session, and `ehosctl server backup` made no copy (`stopped/0`) |

  `ehosctl init` is the exception it was before: when a step fails, it exits with that step's
  own exit code.

  The words are built from a few shapes, each a function here
  ([T-28](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0028-ehosctl-says-everything-in-a-few-shared-shapes-built-as-tagged-data-and-colours-them-only-on-a-terminal-without-no-color.md),
  amended by [T-60](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0060-every-ehosctl-command-answers-in-t-28-s-shapes-a-record-in-fields-a-command-to-run-under-next-and-text-is-for-people.md)):

  - `outcome/2`: what a command did, after `✓`, `✗`, `!` or `·`; `·` also says that there is
    nothing to show, as an empty list does; `outcome/3` indents an explanation under it;
  - `values/1`: a few values under an outcome;
  - `fields/1`: a record, such as a licence or a person, in groups;
  - `table/2` and `list/1`: rows with columns, and a list of more than two items;
  - `next/1` and `next/2`: the commands to run next, or a sentence when none is left;
  - `mentioned/2`: a sentence that only refers to a command;
  - `warning/2`, and `what_to_do/2` under an error;
  - `progress/1` and `tool_output/2` on stderr; `printed/2` frames what another program prints
    as it runs.

  `lines/1` puts them together, with an empty line above `Next:` and each warning. The text is
  for a person: a script reads `--json` and the exit code. The shapes are `t:text/0`: strings and
  Owl's tags. `render/2` escapes every string first, as `shown_lines/1` does, and only then
  colours the tags, so what a server wrote can never carry a code of its own to the terminal.
  A device is coloured only when it is a terminal and `NO_COLOR` is not set; JSON never is.
  """

  @typedoc """
  The words for a person: a string, or Owl data, strings with `Owl.Data.tag/2`'s tags, as the
  shapes build them.
  """
  @type text :: Owl.Data.t()

  @typedoc """
  A result: the words for a person, the value `--json` prints, and the warnings that belong to
  it, each a head and its explanation (`warning/2`), which `result/2` prints after the words.
  """
  @type t :: %{
          required(:text) => text(),
          required(:json) => term(),
          optional(:warnings) => [warning()]
        }

  @typedoc "A warning's head, and its explanation or `nil`."
  @type warning :: {text(), text() | nil}

  @typedoc """
  How an outcome ended: done, failed, done with a warning, or nothing changed or nothing to show.
  """
  @type ending :: :done | :failed | :warning | :unchanged

  @type kind :: :failed | :invalid | :refused | :not_signed_in | :unreachable

  @typedoc """
  What a refusal of EHOS's carries beside its sentence, printed under `--json` in the error's
  object: `"code"`, and the other fields `Ehosctl.Refusal.ehos/2` keeps of EHOS's answer.
  """
  @type refusal :: %{optional(String.t()) => term()}

  alias Ehosctl.Failure
  alias Ehosctl.Refusal

  @codes [failed: 1, invalid: 2, refused: 3, not_signed_in: 4, unreachable: 5]

  @doc "The exit code of each kind of error."
  @spec codes() :: keyword(pos_integer())
  def codes, do: @codes

  @doc """
  The exit code of a command that was stopped and cleaned up first (`Ehosctl.Stop`): 143, as a
  shell gives for a program that SIGTERM ended.
  """
  @spec stopped() :: pos_integer()
  def stopped, do: 143

  @doc "The exit code of a kind of error."
  @spec code(kind()) :: pos_integer()
  def code(kind), do: Keyword.fetch!(@codes, kind)

  # The most bytes of a message `bounded/1` keeps.
  @longest_shown 65_536

  @doc """
  The `--json` flag, for the declaration of a command that can answer in JSON. A command
  without it refuses `--json` as an argument it does not take.
  """
  @spec json_flag() :: keyword()
  def json_flag, do: [json: [long: "--json", help: "Print one JSON document instead of words."]]

  @doc """
  Whether `text` can be printed to a terminal as it is.

  A control character, written by hand or by a server, could move the cursor, rewrite a line or
  set the clipboard. A format character (U+202E, the bidirectional controls) or a line or
  paragraph separator reorders or breaks what is shown around it. Text with any of them is not
  printed.

      iex> Ehosctl.Output.printable?("https://ehos.example.com")
      true

      iex> Ehosctl.Output.printable?("https://ehos.example.com\e[2J")
      false
  """
  @spec printable?(String.t()) :: boolean()
  # One rule with the one `Ehosctl.Failure.pasted/2` leaves commands out by.
  def printable?(text) when is_binary(text), do: EhosPlatform.Shell.printable?(text)

  @doc """
  A day as a person reads it, for a value that is a day and not a moment, as the day EHOS says
  an Enterprise license ends.

      iex> Ehosctl.Output.day(~D[2026-11-10])
      "10 November 2026"
  """
  @spec day(Date.t()) :: String.t()
  def day(%Date{} = date), do: Calendar.strftime(date, "%-d %B %Y")

  @doc """
  A moment as a person reads it, in UTC, the one form of a date in every table and line: a
  `DateTime`, or ISO 8601 as EHOS and `config.json` give it. A moment that is not there, `nil` or
  empty, is `none/0`. Text that is not ISO 8601 is shown as `Ehosctl.Refusal.shown/1` shows it:
  EHOS's answer, not one `ehosctl` can read.

  The lines of `ehosctl logs` keep their own time, to the nanosecond, as the application wrote
  them, and `--json` keeps EHOS's ISO 8601.

      iex> Ehosctl.Output.date(~U[2026-10-16 14:02:09Z])
      "16 October 2026, 14:02 UTC"

      iex> Ehosctl.Output.date("2026-10-16T16:02:09+02:00")
      "16 October 2026, 14:02 UTC"

      iex> Ehosctl.Output.date(nil)
      "<none>"
  """
  @spec date(DateTime.t() | String.t() | nil) :: String.t()
  def date(%DateTime{} = datetime),
    do: datetime |> DateTime.shift_zone!("Etc/UTC") |> Calendar.strftime("%-d %B %Y, %H:%M UTC")

  def date(empty) when empty in [nil, ""], do: none()

  def date(text) when is_binary(text) do
    case DateTime.from_iso8601(text) do
      {:ok, datetime, _offset} -> date(datetime)
      {:error, _reason} -> Refusal.shown(text)
    end
  end

  @doc """
  The one form of a value that is not there, in a table's cell or after a label: `<none>`, as
  kubectl says it. No name EHOS gives can be `<none>`, where one can be `none`, and an empty cell
  reads as not known. A value that is there but not known says so in words (`not known`), as one
  that has a meaning does (`never`).

      iex> Ehosctl.Output.none()
      "<none>"
  """
  @spec none() :: String.t()
  def none, do: "<none>"

  @doc """
  `rows`, maps from each of `columns` to its text, as a table without borders whose columns are
  in the order of `columns`, as kubectl prints one. It starts at the left edge, as a person's
  text does (T-60).

      iex> Ehosctl.Output.table([%{"NAME" => "shop", "STATE" => "running"}], ~w(NAME STATE))
      "NAME  STATE\\nshop  running"
  """
  @spec table([%{String.t() => String.t()}], [String.t()]) :: String.t()
  def table(rows, columns) do
    rows
    |> Owl.Table.new(
      border_style: :none,
      padding_x: 1,
      max_width: :infinity,
      sort_columns: fn a, b ->
        Enum.find_index(columns, &(&1 == a)) <= Enum.find_index(columns, &(&1 == b))
      end
    )
    |> Owl.Data.to_chardata()
    |> IO.chardata_to_string()
    |> String.split("\n")
    # Owl's padding_x pads a cell on both sides, so every line starts with one space.
    |> Enum.map_join("\n", &(&1 |> String.replace_prefix(" ", "") |> String.trim_trailing()))
  end

  @markers %{
    done: {"✓", :green},
    failed: {"✗", :red},
    warning: {"!", :yellow},
    unchanged: {"·", :faint}
  }

  @doc """
  What a command did, in one short sentence after a marker that does not need colour to be
  read: `✓` done, `✗` failed, `!` done with a warning, `·` nothing changed or nothing to show,
  such as an empty list. On a terminal the marker is green, red, yellow or dim.

      iex> Ehosctl.Output.outcome(:unchanged, "No decisions.")
      ...> |> Ehosctl.Output.render(false)
      ...> |> IO.chardata_to_string()
      "· No decisions."

      iex> Ehosctl.Output.outcome(:done, "The server ehos-office is up.")
      ...> |> Ehosctl.Output.render(false)
      ...> |> IO.chardata_to_string()
      "✓ The server ehos-office is up."
  """
  @spec outcome(ending(), text()) :: text()
  def outcome(ending, sentence) do
    {marker, colour} = Map.fetch!(@markers, ending)
    [Owl.Data.tag(marker, colour), " ", sentence]
  end

  @doc """
  An outcome, as `outcome/2` gives it, with `explanation` indented under it, as a warning's is:
  what an empty list shows and how an item gets there, or what follows from a write. An
  explanation that is `nil` or empty is left out.

      iex> Ehosctl.Output.outcome(:unchanged, "No decisions.", "A decision shows here when EHOS makes one.")
      ...> |> Ehosctl.Output.render(false)
      ...> |> IO.chardata_to_string()
      "· No decisions.\\n  A decision shows here when EHOS makes one."
  """
  @spec outcome(ending(), text(), text() | nil) :: text()
  def outcome(ending, sentence, explanation),
    do: [outcome(ending, sentence) | indented(explanation)]

  @doc """
  Values a person looks for, one on each line, under an outcome: an address, an id, a
  fingerprint, a path, an expiry. The labels are aligned, and a value of several lines keeps
  its lines under its first. On a terminal the label is dim and the value bold.

      iex> Ehosctl.Output.values([{"Address", "203.0.113.10"}, {"SSH host key", "ssh-ed25519"}])
      ...> |> Ehosctl.Output.render(false)
      ...> |> IO.chardata_to_string()
      "  Address        203.0.113.10\\n  SSH host key   ssh-ed25519"
  """
  @spec values([{String.t(), text()}]) :: text()
  def values(pairs) do
    width =
      pairs |> Enum.map(fn {label, _value} -> String.length(label) end) |> Enum.max(fn -> 0 end)

    under = String.duplicate(" ", width + 5)

    pairs
    |> Enum.map(fn {label, value} ->
      [first | rest] = value_lines(value)
      continued = Enum.map(rest, &["\n", under, Owl.Data.tag(&1, :bright)])

      [
        "  ",
        Owl.Data.tag(String.pad_trailing(label, width), :faint),
        "   ",
        Owl.Data.tag(first, :bright) | continued
      ]
    end)
    |> Enum.intersperse("\n")
  end

  @typedoc """
  A group of `fields/1`: its labels and values, after a heading when it has one.
  """
  @type field_group :: [{String.t(), text()}] | {String.t(), [{String.t(), text()}]}

  @doc """
  A record a command shows, such as a licence or a person: each label at the left edge, dim on a
  terminal, and its value plain, aligned with every other value of the record. A value of
  several lines keeps its lines under its first. An empty line separates two groups, and a group
  given as `{heading, fields}` starts with its heading, bold on a terminal. A group with no field
  is left out. For a few values under an outcome, use `values/1`.

      iex> Ehosctl.Output.fields([
      ...>   [{"Holder", "Acme"}, {"Expires", "30 October 2027"}],
      ...>   {"Limits", [{"Applications", "10"}]}
      ...> ])
      ...> |> Ehosctl.Output.render(false)
      ...> |> IO.chardata_to_string()
      "Holder         Acme\\nExpires        30 October 2027\\n\\nLimits\\nApplications   10"
  """
  @spec fields([field_group()]) :: text()
  def fields(groups) do
    groups =
      for group <- groups, {heading, [_ | _] = pairs} <- [headed(group)], do: {heading, pairs}

    width =
      groups
      |> Enum.flat_map(fn {_heading, pairs} -> pairs end)
      |> Enum.map(fn {label, _value} -> String.length(label) end)
      |> Enum.max(fn -> 0 end)

    groups
    |> Enum.map(fn {heading, pairs} ->
      [heading_line(heading) | Enum.map(pairs, &field_line(&1, width))]
      |> Enum.reject(&is_nil/1)
      |> Enum.intersperse("\n")
    end)
    |> Enum.intersperse("\n\n")
  end

  defp headed({heading, pairs}), do: {heading, pairs}
  defp headed(pairs), do: {nil, pairs}

  defp heading_line(nil), do: nil
  defp heading_line(heading), do: Owl.Data.tag(heading, :bright)

  defp field_line({label, value}, width) do
    [first | rest] = value_lines(value)
    under = String.duplicate(" ", width + 3)

    [
      Owl.Data.tag(String.pad_trailing(label, width), :faint),
      "   ",
      first | Enum.map(rest, &["\n", under, &1])
    ]
  end

  # An empty list has no line, and a value still takes one.
  defp value_lines(value) do
    case split_lines(value) do
      [] -> [""]
      lines -> lines
    end
  end

  @doc """
  What a command says about the secrets it made, kept or relied on
  ([T-30](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0030-a-command-that-makes-or-keeps-a-secret-says-where-it-is-what-a-leak-or-a-loss-does-and-who-keeps-it.md)):
  the label and place of each, for `values/1` beside the command's own, and a `warning/2` for
  each one that a person must act on now, as `EhosPlatform.Secret.warning/1` says. Never the
  value: a secret carries none.

      iex> [%EhosPlatform.Secret{kind: :kubeconfig, place: "~/.ehos/office/kubeconfig"}]
      ...> |> Ehosctl.Output.secrets()
      {[{"Kubeconfig", "~/.ehos/office/kubeconfig"}], []}
  """
  @spec secrets([EhosPlatform.Secret.t()]) :: {[{String.t(), String.t()}], [text()]}
  def secrets(secrets) do
    values = Enum.map(secrets, &{EhosPlatform.Secret.label(&1.kind), &1.place})

    warnings =
      for secret <- secrets,
          {head, explanation} <- [EhosPlatform.Secret.warning(secret)],
          do: warning(head, explanation)

    {values, warnings}
  end

  @doc """
  The secrets of a result as `--json` gives them: the kind, the place, the keeper and if the run
  is new for each, never the value.

      iex> Ehosctl.Output.secrets_json([
      ...>   %EhosPlatform.Secret{kind: :kubeconfig, place: "~/.ehos/office/kubeconfig"}
      ...> ])
      [%{"kind" => "kubeconfig", "place" => "~/.ehos/office/kubeconfig", "keeper" => "own", "new" => false}]
  """
  @spec secrets_json([EhosPlatform.Secret.t()]) :: [%{String.t() => String.t() | boolean()}]
  def secrets_json(secrets) do
    Enum.map(secrets, fn secret ->
      %{
        "kind" => Atom.to_string(secret.kind),
        "place" => secret.place,
        "keeper" => Atom.to_string(EhosPlatform.Secret.keeper(secret.kind)),
        "new" => EhosPlatform.Secret.new?(secret)
      }
    end)
  end

  @doc """
  The commands a person runs next, each on its own line, ready to copy. On a terminal each
  command is cyan. A command that is not `pastable?/1` is left out, and nothing is printed when
  none is left.

      iex> Ehosctl.Output.next(["ehosctl server tunnel --installation office"])
      ...> |> Ehosctl.Output.render(false)
      ...> |> IO.chardata_to_string()
      "Next:\\n  ehosctl server tunnel --installation office"
  """
  @spec next([String.t()]) :: text()
  def next(commands), do: commands("Next:", commands)

  @doc """
  The commands a person runs next, as `next/1` gives them, or `otherwise`, a sentence of what to
  do that is no command, under `Next:` when no command is left to paste, by the rule of
  `what_to_do/2` (`Ehosctl.Failure.pasted/2`). A sentence that ends in a colon introduces
  commands, and is left out when none follows, also when none was given; so is an empty one.

      iex> Ehosctl.Output.next(["ehosctl env remove '-x'"], "Remove it in the console.")
      ...> |> Ehosctl.Output.render(false)
      ...> |> IO.chardata_to_string()
      "Next:\\n  Remove it in the console."
  """
  @spec next([String.t()], String.t()) :: text()
  def next(commands, otherwise) when is_binary(otherwise) do
    case Failure.pasted(otherwise, commands) do
      {_otherwise, [_ | _] = pasted} -> next(pasted)
      {nil, []} -> []
      {otherwise, []} -> fallback(otherwise)
    end
  end

  # A sentence that introduces commands says nothing when none follows, whether none was given
  # or none was left.
  defp fallback(otherwise) do
    if otherwise == "" or String.ends_with?(otherwise, ":"),
      do: [],
      else: ["Next:", ["\n  ", otherwise]]
  end

  @doc """
  The commands that fix an error, to put under its first line, in the shape `next/1` has, after
  `advice`, a sentence of what to do that is no command, when there is one. Advice that ends in
  a colon introduces the commands, and is left out with them when none is left
  (`Ehosctl.Failure.pasted/2`), rather than printed with nothing after it.

      iex> Ehosctl.Output.what_to_do(["ehosctl login --installation office"])
      ...> |> Ehosctl.Output.render(false)
      ...> |> IO.chardata_to_string()
      "What to do:\\n  ehosctl login --installation office"
  """
  @spec what_to_do([String.t()], String.t() | nil) :: text()
  def what_to_do(commands, advice \\ nil) do
    case Failure.pasted(advice, commands) do
      {nil, pasted} -> commands("What to do:", pasted)
      {advice, pasted} -> ["What to do:\n  ", advice | Enum.map(pasted, &command_line/1)]
    end
  end

  @doc """
  `head`, a sentence, with the commands that follow it under it, each on its own line, as
  `next/1` gives them: a command that is not `pastable?/1` is left out, and nothing is printed
  when none is left.

      iex> Ehosctl.Output.commands("Open the tunnel:", ["ehosctl server tunnel --installation office"])
      ...> |> Ehosctl.Output.render(false)
      ...> |> IO.chardata_to_string()
      "Open the tunnel:\\n  ehosctl server tunnel --installation office"
  """
  @spec commands(text(), [String.t()]) :: text()
  def commands(head, commands) do
    case pasted(commands) do
      [] -> []
      pasted -> [head | Enum.map(pasted, &command_line/1)]
    end
  end

  defp pasted(commands), do: Enum.filter(commands, &pastable?/1)

  # `lines/1` knows `next/1` and `next/2` by this shape, under `Next:`.
  defp command_line(command), do: ["\n  ", Owl.Data.tag(command, :cyan)]

  @doc """
  Whether `command`, whose values `EhosPlatform.Shell.word/1` quoted, can be offered to paste
  (`EhosPlatform.Shell.pastable?/1`). A command that is not is left out of what ehosctl prints:

  - one with a character a terminal acts on, since `render/2` would print its line in double
    quotes, where a shell expands the `$(…)` that `word/1` kept in single quotes;
  - one whose value holds a `\\`, which fish reads inside single quotes and a POSIX shell does
    not;
  - one whose value starts with `-`, which the command would read as an option.

      iex> Ehosctl.Output.pastable?("ehosctl env remove 'x$(id)' --installation office")
      true

      iex> Ehosctl.Output.pastable?("ehosctl env remove '--yes' --installation office")
      false
  """
  @spec pastable?(String.t()) :: boolean()
  # One rule with the one `Ehosctl.Failure.pasted/2` leaves commands out by.
  def pastable?(command) when is_binary(command), do: EhosPlatform.Shell.pastable?(command)

  @typedoc """
  A sentence that names commands: ehosctl's words and values shown with
  `Ehosctl.Refusal.shown/1`, and each command as `{:command, command}`, whose values are quoted
  with `EhosPlatform.Shell.word/1`.
  """
  @type offer :: [String.t() | {:command, String.t()}]

  @doc """
  A sentence that only refers to a command, such as what closes a tunnel, what an earlier step
  ran, or what a person runs later or only if something holds. The sentence `parts` make, each
  command between backquotes, or `otherwise`, a sentence without the commands, when the sentence
  is not `printable?/1` or a command is not `pastable?/1` or holds a backquote. Each value in a
  command is quoted with `EhosPlatform.Shell.word/1`, never with `Ehosctl.Refusal.shown/1`,
  which quotes for a terminal and not for a shell. The commands are given apart from the words,
  so a backquote in a value shown in the words never moves where a command starts or ends.

  A command a person runs now goes under `next/1` instead, or a warning's or an error's commands
  ([T-60](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0060-every-ehosctl-command-answers-in-t-28-s-shapes-a-record-in-fields-a-command-to-run-under-next-and-text-is-for-people.md)).

      iex> Ehosctl.Output.mentioned(["It stays open until ", {:command, "ehosctl server tunnel --close"}, "."])
      "It stays open until `ehosctl server tunnel --close`."

      iex> Ehosctl.Output.mentioned(["It stays until ", {:command, "ehosctl env remove 'x$(id)'"}, "."])
      "It stays until `ehosctl env remove 'x$(id)'`."

      iex> Ehosctl.Output.mentioned(["It stays until ", {:command, "ehosctl env remove 'x\\e[2J'"}, "."])
      ""

      iex> Ehosctl.Output.mentioned(["It stays until ", {:command, "ehosctl env remove '-x'"}, "."], "It stays.")
      "It stays."
  """
  @spec mentioned(offer(), String.t()) :: String.t()
  def mentioned(parts, otherwise \\ ""), do: spanned(parts, otherwise)

  defp spanned(parts, otherwise) when is_list(parts) do
    sentence = Enum.map_join(parts, &written/1)
    if Enum.all?(parts, &offerable?/1) and printable?(sentence), do: sentence, else: otherwise
  end

  defp written({:command, command}), do: "`" <> command <> "`"
  defp written(words) when is_binary(words), do: words

  # A backquote in a command, though `word/1` quotes it, would read as the command's end.
  defp offerable?({:command, command}),
    do: pastable?(command) and not String.contains?(command, "`")

  defp offerable?(words) when is_binary(words), do: true

  @doc """
  A warning: `! ` and a short head line, yellow on a terminal, and its explanation, when there
  is one, indented under it. `warn/2` prints one.

      iex> Ehosctl.Output.warning("No system keychain.", "The sign-in is kept in a file.")
      ...> |> Ehosctl.Output.render(false)
      ...> |> IO.chardata_to_string()
      "! No system keychain.\\n  The sign-in is kept in a file."
  """
  @spec warning(text(), text() | nil) :: text()
  def warning(head, explanation \\ nil),
    do: [Owl.Data.tag(["! ", head], :yellow) | indented(explanation)]

  defp indented(empty) when empty in [nil, ""], do: []

  defp indented(text),
    do:
      text
      |> split_lines()
      |> Enum.map(&["\n", if(Owl.Data.length(&1) == 0, do: "", else: ["  ", &1])])

  # `text`'s lines, at Windows line ends too: `shown_lines/1` would escape the `\r` left at the
  # end of a line, since it sees one line at a time.
  defp split_lines(text),
    do: text |> map_strings(&String.replace(&1, "\r\n", "\n")) |> Owl.Data.lines()

  @doc """
  Prints `warning/2` on stderr, or nothing when `json?`: under `--json`, a warning that belongs
  to the result is its JSON's, or none. A warning that belongs to the result, rather than to a
  question asked before it, goes in its `warnings` (`t:t/0`), which `result/2` prints after it.
  It is cut at 64 KiB in all, as an error is (`bounded/1`).
  """
  @spec warn(text(), text() | nil, boolean()) :: :ok
  def warn(head, explanation \\ nil, json? \\ false)
  def warn(_head, _explanation, true), do: :ok

  def warn(head, explanation, false),
    do: IO.puts(:stderr, render(bounded_text(warning(head, explanation)), colour?(:stderr)))

  @doc """
  `warnings` as `--json` gives them, for a command that keeps them in its JSON: each a head and
  an explanation, as plain text cut at 64 KiB, which `json/1` escapes as it escapes an error.

      iex> Ehosctl.Output.warnings_json([{"Late.", nil}])
      [%{"head" => "Late.", "explanation" => nil}]
  """
  @spec warnings_json([warning()]) :: [%{String.t() => String.t() | nil}]
  def warnings_json(warnings) do
    for {head, explanation} <- warnings,
        do: %{"head" => json_text(head), "explanation" => explanation && json_text(explanation)}
  end

  # JSON takes UTF-8 alone: bytes a tool printed that are not become U+FFFD.
  defp json_text(text), do: text |> plain() |> bounded() |> String.replace_invalid()

  @doc """
  An error's `message` as `--json` gives it: its sentence (`Ehosctl.Failure.sentence/1`) as plain
  text cut at 64 KiB, with a byte that is not UTF-8 as U+FFFD, and the commands a script or an
  assistant reads under `what_to_do`, the ones printed as words: each that is not `pastable?/1`
  left out. `error/4` prints an error so, and a command that keeps several refusals in its JSON
  gives each so.

      iex> Ehosctl.Output.json_message(
      ...>   Ehosctl.Failure.new("Expired.", to_do: ["ehosctl login --installation office"]))
      {"Expired. Run `ehosctl login --installation office`.", ["ehosctl login --installation office"]}
  """
  @spec json_message(text() | Failure.t()) :: {String.t(), [String.t()]}
  def json_message(%Failure{} = failure) do
    {_advice, to_do} = Failure.pasted(failure.advice, failure.to_do)
    {json_text(Failure.sentence(failure)), to_do}
  end

  def json_message(message), do: {json_text(message), []}

  defp with_what_to_do(map, []), do: map
  defp with_what_to_do(map, to_do), do: Map.put(map, "what_to_do", to_do)

  @doc "Prints each of `warnings` with `warn/3`, or nothing when `json?`."
  @spec warnings([warning()], boolean()) :: :ok
  def warnings(warnings, json?),
    do: Enum.each(warnings, fn {head, explanation} -> warn(head, explanation, json?) end)

  @doc """
  Prints `text` on stderr, beside a command's progress, such as what another program printed
  while the command ran (`tool_output/2`), or nothing when `json?`. It is cut at 64 KiB in all,
  as an error is (`bounded/1`).
  """
  @spec aside(text(), boolean()) :: :ok
  def aside(text, json? \\ false)
  def aside(_text, true), do: :ok
  def aside(text, false), do: IO.puts(:stderr, render(bounded_text(text), colour?(:stderr)))

  @doc """
  Prints `text` on stderr, and an empty line after it, for a question that follows it there
  (`Ehosctl.Terminal.confirm_at_terminal/1`): what a person reads to answer comes whole before
  the question, set apart from it. On stdout, under Burrito, it could reach the terminal after
  the question (`Ehosctl.Terminal.can_ask?/0`). Unlike `aside/2`, it is not cut: a person
  answers from all of it.
  """
  @spec before_question(text()) :: :ok
  def before_question(text),
    do: IO.write(:stderr, [render(text, colour?(:stderr)), "\n\n"])

  @doc """
  Prints a step of a long command on stderr, after `==> `, dim on a terminal, so stdout keeps
  the result alone. The step may hold what a server printed, as cloud-init's errors do
  (ehos-tools#165): `render/2` escapes it, and it is cut at 64 KiB as an error is (`bounded/1`).
  """
  @spec progress(text()) :: :ok
  def progress(step),
    do:
      IO.puts(
        :stderr,
        render([Owl.Data.tag("==>", :faint), " ", bounded_text(step)], colour?(:stderr))
      )

  @doc """
  What another program printed, such as `tofu`, `helm` or `kubectl`, under a line that names
  it, each of its lines indented and dim on a terminal, so it is not read as ehosctl's own. What
  it printed is cut at 64 KiB (`bounded/1`), as cloud-init's status or a node's list can be any
  length.

      iex> Ehosctl.Output.tool_output("helm", "Error: timed out\\r\\n")
      ...> |> Ehosctl.Output.render(false)
      ...> |> IO.chardata_to_string()
      "helm printed:\\n  Error: timed out"

      iex> Ehosctl.Output.tool_output("tofu", "") |> Ehosctl.Output.render(false)
      ...> |> IO.chardata_to_string()
      "tofu printed nothing."
  """
  @spec tool_output(String.t(), String.t()) :: text()
  def tool_output(tool, printed) do
    case printed |> bounded() |> String.replace("\r\n", "\n") |> String.trim_trailing("\n") do
      "" ->
        [tool, " printed nothing."]

      printed ->
        lines = printed |> String.split("\n") |> Enum.map(&["\n  ", Owl.Data.tag(&1, :faint)])
        [tool, " printed:" | lines]
    end
  end

  @typedoc """
  Where `printed/2` stands in what a program prints as it runs: inside a line or at the start of
  one, and the bytes it holds back, the start of a character or of a Windows line end.
  """
  @opaque printing :: {boolean(), binary()}

  @doc "`printed/2`'s start, before a program prints anything."
  @spec printing() :: printing()
  def printing, do: {false, ""}

  @doc """
  Prints `part` of what a program prints as it runs on stderr, in `tool_output/2`'s shape, under
  the progress line that names the program: each line indented and dim on a terminal, so it is
  not read as ehosctl's own. A part that ends inside a line is printed at once, as a question
  is. Returns where it stands, for the next part and for `printed_end/1`.
  """
  @spec printed(binary(), printing()) :: printing()
  def printed(part, {inside?, held}) do
    bytes = held <> part
    hold = held_back(bytes)
    whole = binary_part(bytes, 0, byte_size(bytes) - hold)

    pieces =
      whole |> String.replace("\r\n", "\n") |> String.replace("\r", "\n") |> String.split("\n")

    [first | rest] = pieces
    text = [piece(first, inside?) | Enum.map(rest, &["\n", piece(&1, false)])]
    IO.write(:stderr, render(text, colour?(:stderr)))

    {List.last(pieces) != "" or (rest == [] and inside?),
     binary_part(bytes, byte_size(bytes) - hold, hold)}
  end

  @doc "Ends the line `printed/2` is inside, if it is, so what follows starts a line of its own."
  @spec printed_end(printing()) :: :ok
  def printed_end({false, held}) when held in ["", "\r"], do: :ok
  def printed_end({true, held}) when held in ["", "\r"], do: IO.write(:stderr, "\n")

  # The start of a character the program never finished is printed as it is, escaped.
  def printed_end({inside?, held}),
    do: IO.write(:stderr, [render(piece(held, inside?), colour?(:stderr)), "\n"])

  defp piece("", _inside?), do: []
  defp piece(text, true), do: Owl.Data.tag(text, :faint)
  defp piece(text, false), do: ["  ", Owl.Data.tag(text, :faint)]

  # The bytes at the end that may be completed by the next part: a `\r` that a `\n` may follow,
  # or the start of a character of several bytes. Escaped, either would print wrongly.
  defp held_back(bytes) do
    size = byte_size(bytes)

    if String.ends_with?(bytes, "\r"),
      do: 1,
      else: Enum.find_value(1..min(3, size)//1, 0, &started(binary_part(bytes, size - &1, &1)))
  end

  defp started(<<lead, _rest::binary>> = tail) when lead >= 0xC0,
    do: if(byte_size(tail) < bytes_of(lead), do: byte_size(tail))

  defp started(_tail), do: nil

  defp bytes_of(lead) when lead >= 0xF0, do: 4
  defp bytes_of(lead) when lead >= 0xE0, do: 3
  defp bytes_of(_lead), do: 2

  @doc """
  Items of a list, each on its own indented line after `- `, for a list that can hold more
  than two; a list of rows with columns is a `table/2`.

      iex> Ehosctl.Output.list(["office", "ledger"]) |> Ehosctl.Output.render(false)
      ...> |> IO.chardata_to_string()
      "  - office\\n  - ledger"
  """
  @spec list([text()]) :: text()
  def list(items), do: items |> Enum.map(&["  - ", &1]) |> Enum.intersperse("\n")

  @doc """
  `parts`, each on its own line, those that are `nil` or `[]` left out, as a `next/1` with no
  command left is; `""` is an empty line between two parts. A `next/1` and a `warning/2` get an
  empty line above them, unless they are the first line. Two empty lines together become one, and
  none is kept at the end.

      iex> Ehosctl.Output.lines([
      ...>   Ehosctl.Output.outcome(:done, "Signed in."),
      ...>   nil,
      ...>   Ehosctl.Output.next(["ehosctl status"])
      ...> ])
      ...> |> Ehosctl.Output.render(false)
      ...> |> IO.chardata_to_string()
      "✓ Signed in.\\n\\nNext:\\n  ehosctl status"
  """
  @spec lines([text() | nil]) :: text()
  def lines(parts) do
    parts
    |> Enum.reject(&(&1 in [nil, []]))
    |> Enum.reduce([], &kept/2)
    |> Enum.drop_while(&(&1 == ""))
    |> Enum.reverse()
    |> Enum.intersperse("\n")
  end

  # T-60: a part is told by the lists `next/1` and `warning/2` build, never by its text. A string
  # a server wrote is one leaf: it can start a part, but not make the list after `Next:`, nor a
  # tag, which only ehosctl's code makes.
  defp set_apart?(["Next:", ["\n  ", _line] | _lines]), do: true
  defp set_apart?([%Owl.Tag{data: ["! " | _head]} | _explanation]), do: true
  defp set_apart?(_part), do: false

  # Builds the lines backwards. A part set apart gets an empty line above it unless it is first
  # or one is there, and an empty line after another is dropped.
  defp kept("", ["" | _lines] = lines), do: lines
  defp kept(part, lines), do: [part | gap(set_apart?(part), lines)]

  defp gap(true, [above | _lines] = lines) when above != "", do: ["" | lines]
  defp gap(_set_apart?, lines), do: lines

  @doc """
  `text` as a terminal may print it: every string escaped as `shown_lines/1` escapes it, and
  then, when `colour?`, each tag turned into its ANSI codes, and otherwise left out. Escaping
  comes first, so the only codes in what is printed are the tags' own.

      iex> Ehosctl.Output.render(["x ", Owl.Data.tag("\\e[2J", :red)], false)
      ...> |> IO.chardata_to_string()
      ~S(x "\\u{1B}[2J")
  """
  @spec render(text(), boolean()) :: IO.chardata()
  def render(text, colour?), do: text |> map_strings(&shown_lines/1) |> paint(colour?)

  # Every string of `text`, and each character Owl data may hold as an integer, through `fun`,
  # the tags kept.
  defp map_strings(text, fun) when is_binary(text), do: fun.(text)
  defp map_strings(code, fun) when is_integer(code), do: fun.(<<code::utf8>>)
  defp map_strings(%Owl.Tag{data: data} = tag, fun), do: %{tag | data: map_strings(data, fun)}
  defp map_strings(text, fun) when is_list(text), do: Enum.map(text, &map_strings(&1, fun))

  # Owl.Data.to_chardata/1 would colour only when `:elixir, :ansi_enabled` is set, one setting
  # for stdout and stderr alike; each device is decided here instead, so the codes are written
  # explicitly. An inner tag's end puts back the tags around it.
  defp paint(text, false), do: untagged(text)
  defp paint(text, true), do: coloured(text, [])

  # Owl.Data.untag/1 keeps a tag that is inside a tag inside a list (Owl 0.13.1), which IO
  # cannot print.
  defp untagged(%Owl.Tag{data: data}), do: untagged(data)
  defp untagged(text) when is_list(text), do: Enum.map(text, &untagged/1)
  defp untagged(string), do: string

  defp coloured(%Owl.Tag{sequences: sequences, data: data}, around) do
    [
      IO.ANSI.format_fragment(sequences, true),
      coloured(data, around ++ sequences),
      IO.ANSI.reset(),
      IO.ANSI.format_fragment(around, true)
    ]
  end

  defp coloured(text, around) when is_list(text), do: Enum.map(text, &coloured(&1, around))
  defp coloured(string, _around), do: string

  # A message without its tags, as JSON prints it; bytes that are not UTF-8 are kept.
  defp plain(text), do: text |> map_strings(& &1) |> untagged() |> IO.iodata_to_binary()

  # Colour only on a terminal, and not when `NO_COLOR` holds anything (https://no-color.org).
  defp colour?(device) do
    Ehosctl.SystemEnv.current().get("NO_COLOR") in [nil, ""] and terminal?(device)
  end

  defp terminal?(:stdio), do: Ehosctl.Terminal.current().output_terminal?()
  defp terminal?(:stderr), do: Ehosctl.Terminal.current().error_terminal?()

  @doc """
  `value` as indented JSON for a person to read, with every character that would reorder or
  break the lines around it (`printable?/1`) escaped, as JSON allows inside a string.

      iex> Ehosctl.Output.pretty_json([1, nil, <<0x202E::utf8>>])
      ~S([1,null,"\\u202E"])
  """
  @spec pretty_json(term()) :: String.t()
  def pretty_json(value) do
    value
    |> :json.format(fn
      nil, _encode, _state -> "null"
      other, encode, state -> :json.format_value(other, encode, state)
    end)
    |> IO.iodata_to_binary()
    |> String.trim_trailing()
    |> escaped()
  end

  @doc """
  `value` as JSON on one line, with every character `printable?/1` refuses escaped.

      iex> Ehosctl.Output.json(%{"computer_id" => "01a1"})
      ~S({"computer_id":"01a1"})
  """
  @spec json(term()) :: String.t()
  def json(value), do: value |> JSON.encode!() |> escaped()

  # JSON escapes only what is below U+0020; a bidirectional override or a C1 control a server
  # sent would otherwise reach the terminal as it is.
  defp escaped(json), do: String.replace(json, ~r/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u, &escape/1)

  # Inside a string, the only place such a character can be, `\uXXXX`, as a surrogate pair
  # past the Basic Multilingual Plane. A line break between JSON's own tokens stays.
  defp escape("\n"), do: "\n"

  defp escape(<<code::utf8>>) when code > 0xFFFF do
    code = code - 0x10000
    escape16(0xD800 + Bitwise.bsr(code, 10)) <> escape16(0xDC00 + Bitwise.band(code, 0x3FF))
  end

  defp escape(<<code::utf8>>), do: escape16(code)

  defp escape16(code),
    do: "\\u" <> String.pad_leading(Integer.to_string(code, 16), 4, "0")

  @doc """
  Prints a result, as words or as JSON, and returns exit code 0: as words, its `warnings` follow
  on stderr, after the outcome they belong to; as JSON, they are left out. The words go through
  `render/2`, which escapes them as `shown_lines/1` does, since a command may say what a server
  wrote, as `ehosctl server status` says what the node reports (ehos-tools#165), and colours
  them only on a terminal; the JSON has every character `printable?/1` refuses escaped, as
  `pretty_json/1` has.
  """
  @spec result(t(), boolean()) :: 0
  def result(%{json: json}, true), do: tap(0, fn _ -> IO.puts(json(json)) end)

  def result(%{text: text, warnings: [_ | _] = warnings}, false) do
    result(%{text: text, json: nil}, false)
    warnings(warnings, false)
    0
  end

  def result(%{text: text}, false),
    do: tap(0, fn _ -> IO.puts(render(text, colour?(:stdio))) end)

  @doc """
  Prints an error on stderr, as words or as a JSON object, and returns its kind's exit code.

  Under `--json`, the object is `{"error": {"kind", "message"}}`, and the fields of `refusal`
  beside them: EHOS's `code`, at a count of ephemeral environments the environments that hold
  it (`Ehosctl.AtCount`), and for `enterprise_required` the feature and its state, so a script matches a refusal by its code, not its sentence. As words,
  the message already says what `refusal` holds; where it says more than the sentence, as the
  environments at the count, `refusal`'s `"message"` is the sentence `--json` prints.

  A message that says why, what to do, or that holds what another program printed, is an
  `Ehosctl.Failure`. As words, its reason is indented under what failed, what each program
  printed follows, under the name of the program (`tool_output/2`), and the advice and the
  commands follow it, under `What to do:`,
  each command on its own line, cyan on a terminal. As JSON, its `message` is what
  `Ehosctl.Failure.sentence/1` gives, what each program printed on the lines after what failed,
  and the commands that `pastable?/1` keeps are a list under `"what_to_do"`, when any is left.

  A message may carry what another program or a server said: a failing `helm`'s output holds a
  revision's description, which the cluster writes (ehos-tools#165). As words, it is printed
  through `render/2`, after `ehosctl:`, red on a terminal, or after the name alone when it
  starts with it (`ehosctl changed nothing.`); as JSON, without its tags, the encoder
  escapes it, and a byte that is not UTF-8 becomes U+FFFD. Either way it is cut at 64 KiB
  (`bounded/1`), whatever was added to it on the way, its strings counted together; as words,
  what each program printed is cut at 64 KiB of its own. The
  fields of `refusal` are bounded by what keeps them, `Ehosctl.AtCount` keeping at most 20
  environments, and the text of each by the 1 MiB an answer of EHOS's may be.
  """
  @spec error(kind(), text() | Failure.t(), boolean(), refusal()) :: pos_integer()
  def error(kind, message, json?, refusal \\ %{})

  def error(kind, message, true, refusal) do
    {message, to_do} = json_message(message)
    # A sentence the refusal carries for `--json` says it in place of the message.
    message = if is_map_key(refusal, "message"), do: json_text(refusal["message"]), else: message
    refusal = refusal |> Map.delete("message") |> with_what_to_do(to_do)
    IO.puts(:stderr, json(%{error: Map.merge(refusal, %{kind: kind, message: message})}))
    code(kind)
  end

  def error(kind, message, false, _refusal) do
    words = message |> pasted_to_do() |> failed_words() |> prefixed()
    IO.puts(:stderr, render(words, colour?(:stderr)))
    code(kind)
  end

  # A message whose first word is ehosctl's name gives the name once, as its prefix:
  # `ehosctl does not …`, not `ehosctl: ehosctl does not …`.
  defp prefixed(words) do
    case unnamed(words) do
      {:named, rest} -> [Owl.Data.tag("ehosctl", :red), " " | rest]
      :unnamed -> [Owl.Data.tag("ehosctl:", :red), " " | words]
    end
  end

  # `text` without the `ehosctl ` its first string starts with, or `:unnamed`.
  defp unnamed("ehosctl " <> rest), do: {:named, [rest]}

  defp unnamed([first | words]) do
    case unnamed(first) do
      {:named, rest} -> {:named, [rest | words]}
      :unnamed -> :unnamed
    end
  end

  defp unnamed(%Owl.Tag{data: data} = tag) do
    case unnamed(data) do
      {:named, rest} -> {:named, [%{tag | data: rest}]}
      :unnamed -> :unnamed
    end
  end

  defp unnamed(_text), do: :unnamed

  # Only what failed and why can hold what a server said, so only they are bounded, together:
  # what to do is ehosctl's own, and is never cut away. The reason comes indented under what
  # failed, what another program printed under its name after it, and what to do last.
  defp failed_words(%Failure{advice: nil, to_do: []} = failure),
    do: [why_words(failure) | printed_words(failure.tool_output)]

  defp failed_words(%Failure{} = failure),
    do: [
      why_words(failure),
      printed_words(failure.tool_output),
      "\n",
      what_to_do(failure.to_do, failure.advice)
    ]

  defp failed_words(message), do: [bounded_text(message)]

  defp why_words(%Failure{said: said, reason: nil}), do: bounded_text(said)

  defp why_words(%Failure{said: said, reason: reason}) do
    [said, reason] = bounded_text([said, reason])
    [said | indented(reason)]
  end

  # The commands `what_to_do/2` would leave out are left out first, so a failure with none left
  # and no advice of its own prints no `What to do:` and no empty line.
  defp pasted_to_do(%Failure{} = failure) do
    {advice, to_do} = Failure.pasted(failure.advice, failure.to_do)
    %{failure | advice: advice, to_do: to_do}
  end

  defp pasted_to_do(message), do: message

  defp printed_words(tool_output),
    do: for({tool, printed} <- tool_output, do: ["\n", tool_output(tool, printed)])

  @doc """
  `text` cut at 64 KiB, about 800 lines, with `…` after the cut: what a server or a program said
  can be any length, and more is not for a person to read. A manifest's refusal names 50 reasons
  of up to 256 code points each, which is kept whole. Text that is UTF-8 is cut between
  characters; bytes that are not are kept as they are, for `shown_lines/1` to escape.

      iex> Ehosctl.Output.bounded("short")
      "short"
  """
  @spec bounded(binary()) :: binary()
  def bounded(text), do: cut(text, @longest_shown)

  defp cut(text, room) when byte_size(text) > room do
    part = binary_part(text, 0, room)
    if(String.valid?(text), do: String.replace_invalid(part, ""), else: part) <> "…"
  end

  defp cut(text, _room), do: text

  # `text` cut as `bounded/1` cuts a string, its strings counted together in their order, the
  # tags kept: after the string that reaches 64 KiB, the rest is left out.
  defp bounded_text(text) do
    {text, _room} = bounding(text, @longest_shown)
    text
  end

  # Past the cut, a tag goes too: on a terminal an empty one still writes its codes.
  defp bounding(_text, :spent), do: {[], :spent}

  defp bounding(%Owl.Tag{data: data} = tag, room) do
    {data, room} = bounding(data, room)
    {%{tag | data: data}, room}
  end

  defp bounding(text, room) when is_list(text), do: Enum.map_reduce(text, room, &bounding/2)
  defp bounding(code, room) when is_integer(code), do: bounding(<<code::utf8>>, room)
  defp bounding(string, room) when byte_size(string) > room, do: {cut(string, room), :spent}
  defp bounding(string, room), do: {string, room - byte_size(string)}

  @doc """
  `text`, line by line, as a terminal may print it. A line that holds a character a terminal
  would act on, or that hides or reorders text, is printed quoted, with each such character
  escaped as `\\u{…}` and each byte that is not UTF-8 as `\\x…`; the rest of the line, however
  long, stays as it is. Those characters are the controls, the line and paragraph separators and
  the format characters, but for the zero-width joiner and non-joiner, which words in some
  scripts and emoji hold. Tabs become spaces and Windows line ends Unix ones, as a tool's output
  has them.

      iex> Ehosctl.Output.shown_lines("helm failed:\\nError: \\e[2Jboom\\tthere")
      "helm failed:\\n" <> ~S("Error: \\u{1B}[2Jboom    there")
  """
  @spec shown_lines(String.t()) :: String.t()
  def shown_lines(text) when is_binary(text) do
    text
    |> String.replace("\r\n", "\n")
    |> String.replace("\t", "    ")
    |> String.split("\n")
    |> Enum.map_join("\n", &shown_line/1)
  end

  # A character a terminal acts on, or that hides or reorders the text around it. A line with one
  # is printed in double quotes, its backslashes doubled, so that what it says is read back
  # exactly; no line ehosctl offers to paste is one (`mentioned/2`, `Ehosctl.Failure.pasted/2`),
  # since a shell would expand the `$(…)` that a command's single quotes had kept.
  @acted_on ~r/[\p{Cc}\p{Zl}\p{Zp}]|(?!\x{200C}|\x{200D})\p{Cf}/u

  defp shown_line(line) do
    if String.valid?(line) and not String.match?(line, @acted_on),
      do: line,
      else: "\"" <> escaped_line(line) <> "\""
  end

  # One pass over each valid chunk: a backslash, a quote, or a character a terminal acts on.
  @escaped ~r/\\|"|[\p{Cc}\p{Zl}\p{Zp}]|(?!\x{200C}|\x{200D})\p{Cf}/u

  defp escaped_line(line) do
    line
    |> String.chunk(:valid)
    |> Enum.map_join(&escaped_chunk/1)
  end

  defp escaped_chunk(chunk) do
    if String.valid?(chunk),
      do: Regex.replace(@escaped, chunk, &escaped_character/1),
      else: for(<<byte <- chunk>>, into: "", do: "\\x" <> hex(byte, 2))
  end

  defp escaped_character("\\"), do: "\\\\"
  defp escaped_character("\""), do: "\\\""

  defp escaped_character(character),
    do: "\\u{" <> (character |> String.to_charlist() |> hd() |> hex(1)) <> "}"

  defp hex(code, digits), do: code |> Integer.to_string(16) |> String.pad_leading(digits, "0")
end
