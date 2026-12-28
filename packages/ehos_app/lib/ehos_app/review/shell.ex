defmodule EhosApp.Review.Shell do
  @moduledoc """
  Reads a Bash command as the shell does, far enough to tell the text it only writes from the
  commands it runs, for `EhosApp.Review.gate/2`.

  The gate reads a command word by word and refuses any `gh pr create` in it, text in quotes or
  a heredoc included, since such text may be run. `mask/1` blanks the text that cannot be: the
  comments, and the quoted words and quoted heredocs of `cat`, `tee` or `echo` whose output goes
  to no other command, when every program in the command is one that runs no text it is given.
  A command with anything the shell expands, or that the reader cannot follow as the shell does,
  is left as it is, for the gate to read word by word as before.
  """

  # The programs whose quoted text is only written: to a file, or to the terminal. Not `printf`,
  # whose `-v` evaluates the subscript of the name it is given.
  @writers ~w(cat tee echo)
  # Programs that run no text they are given, and make no program a writer may have written. Any
  # other program in the command, such as `sh` or `python3`, may run what a writer wrote. `git`
  # and `gh` run shell text from their aliases, hooks and settings; `cp` and `mv` keep the mode of
  # a program they copy, which a later word of the command may then run.
  @inert @writers ++ ~w(cd mkdir ls rm touch)
  # The directories a program named by its path may be in.
  @system_directories ~w(/bin/ /usr/bin/)
  # Beyond this, the scan's time is not worth it: the command is read word by word.
  @max_bytes 65_536

  @doc ~S"""
  Returns `command` with the text it only writes blanked, byte for byte, so that positions in it
  are the command's: a comment, and the quoted words and the bodies of quoted heredocs
  (`<<'EOF'`, `<<"EOF"`, `<<\EOF`) of `cat`, `tee` or `echo`.

  A writer's text is blanked only when its output goes to no other command (no `|`), it runs in
  no subshell, and every program in the command runs no text it is given (`cd`, `mkdir`, `ls`,
  `rm`, `touch` and the writers, by name or in `/bin` or `/usr/bin`). A `#` starts a comment
  only where it starts a word.

  The command comes back as it is when anything in it is expanded by the shell, which may run
  text in quotes: a `$` outside single quotes, a backtick, `((`, a `[` outside quotes, or a `$`,
  a backtick or a backslash in the body of a heredoc whose delimiter is not quoted. It comes back
  as it is, too, when the reader cannot follow it: an assignment, a function's definition, a `(`
  right after a word, a heredoc delimiter other than a plain word, whole in quotes or after one
  backslash, a quote or a heredoc that does not close, or more than 64 KiB.

      iex> EhosApp.Review.Shell.mask("echo 'gh pr create' > notes.md")
      "echo                > notes.md"

      iex> EhosApp.Review.Shell.mask("echo 'gh pr create' | sh")
      "echo 'gh pr create' | sh"
  """
  @spec mask(String.t()) :: String.t()
  def mask(command) when byte_size(command) > @max_bytes, do: command

  def mask(command) do
    case scan(command) do
      {:ok, state} -> blank(command, spans(state))
      :unsure -> command
    end
  end

  defp spans(%{commands: commands, comments: comments, bodies: bodies}) do
    written =
      if Enum.all?(commands, &inert?/1) do
        bodies = Enum.group_by(bodies, &elem(&1, 0), &elem(&1, 1))

        commands
        |> Enum.filter(&writer?/1)
        |> Enum.flat_map(&(&1.quoted ++ Map.get(bodies, &1.index, [])))
      else
        []
      end

    Enum.sort(comments ++ written)
  end

  defp inert?(%{program: :none}), do: true
  defp inert?(%{program: program}), do: program_in?(program, @inert)

  defp writer?(%{piped: false, nested: false, program: program}) when is_binary(program),
    do: program_in?(program, @writers)

  defp writer?(_command), do: false

  # A program named literally, quoted in pieces or not, by its name or its path in a system
  # directory; never a copy elsewhere.
  defp program_in?(word, programs) do
    name = String.replace(word, ["'", "\"", "\\"], "")

    name in programs or
      Enum.any?(
        @system_directories,
        &(Path.dirname(name) <> "/" == &1 and Path.basename(name) in programs)
      )
  end

  defp blank(command, spans) do
    {parts, last} =
      Enum.reduce(spans, {[], 0}, fn {from, length}, {parts, at} ->
        kept = binary_part(command, at, from - at)
        blanked = command |> binary_part(from, length) |> String.replace(~r/[^\n]/, " ")
        {[parts, kept, blanked], from + length}
      end)

    IO.iodata_to_binary([parts, binary_part(command, last, byte_size(command) - last)])
  end

  # The scan: one pass over the bytes, in time that grows with the command. It collects each
  # simple command (between `;`, `&`, `|`, newlines and parentheses) with its program, its quoted
  # spans, whether its output is piped and whether it is nested in a subshell; the comments; and
  # the bodies of quoted heredocs, by the command that reads them.
  defp scan(command) do
    state = %{
      src: command,
      commands: [],
      current: new_command(0, false),
      word: nil,
      depth: 0,
      pending: [],
      comments: [],
      bodies: []
    }

    {:ok, walk(command, 0, state)}
  catch
    :unsure -> :unsure
  end

  defp walk(<<>>, at, state) do
    state = finish_word(state, at)

    if state.pending != [] or state.depth != 0, do: throw(:unsure)

    state = end_command(state)
    %{state | commands: Enum.reverse(state.commands)}
  end

  # The shell joins the two lines, so a word goes on across them.
  defp walk(<<"\\\n", rest::binary>>, at, state), do: walk(rest, at + 2, state)
  defp walk(<<"\\", _c, rest::binary>>, at, state), do: walk(rest, at + 2, start_word(state, at))
  defp walk(<<"\\">>, _at, _state), do: throw(:unsure)

  # What the shell expands: a parameter, a command substitution, arithmetic, an array's
  # subscript, a glob's bracket. Each may run text the reader would take for data.
  defp walk(<<c, _rest::binary>>, _at, _state) when c in ~c"$`[", do: throw(:unsure)
  defp walk(<<"((", _rest::binary>>, _at, _state), do: throw(:unsure)

  defp walk(<<"'", rest::binary>>, at, state) do
    case :binary.match(rest, "'") do
      :nomatch -> throw(:unsure)
      {close, 1} -> quoted(rest, at, close + 2, state)
    end
  end

  defp walk(<<"\"", rest::binary>>, at, state),
    do: quoted(rest, at, double_quoted(rest, 1) + 1, state)

  defp walk(<<"#", rest::binary>>, at, %{word: nil} = state) do
    if comment?(state.src, at),
      do: comment(rest, at, state),
      else: walk(rest, at + 1, start_word(state, at))
  end

  defp walk(<<"\n", rest::binary>>, at, state) do
    state = separate(state, at)
    {rest, at, state} = heredoc_bodies(rest, at + 1, state)
    walk(rest, at, state)
  end

  defp walk(<<"&&", rest::binary>>, at, state), do: walk(rest, at + 2, separate(state, at))
  defp walk(<<"||", rest::binary>>, at, state), do: walk(rest, at + 2, separate(state, at))

  defp walk(<<"|&", rest::binary>>, at, state),
    do: walk(rest, at + 2, state |> finish_word(at) |> pipe() |> end_command())

  defp walk(<<"|", rest::binary>>, at, state),
    do: walk(rest, at + 1, state |> finish_word(at) |> pipe() |> end_command())

  defp walk(<<"&>", rest::binary>>, at, state), do: redirect(rest, at, 2, :redirect, state)

  defp walk(<<c, rest::binary>>, at, state) when c in ~c";&",
    do: walk(rest, at + 1, separate(state, at))

  # A `(` right after a word, or before a `)`, defines a function, whose body runs later under a
  # writer's name, or assigns an array; neither is followed.
  defp walk(<<"(", _rest::binary>>, _at, %{word: word}) when word != nil, do: throw(:unsure)

  defp walk(<<"(", rest::binary>>, at, state) do
    if Regex.match?(~r/\A[ \t]*\)/, rest), do: throw(:unsure)
    walk(rest, at + 1, state |> separate(at) |> nest(1))
  end

  defp walk(<<")", rest::binary>>, at, state),
    do: walk(rest, at + 1, state |> separate(at) |> nest(-1))

  defp walk(<<"<<<", rest::binary>>, at, state), do: redirect(rest, at, 3, :redirect, state)

  defp walk(<<"<<-", rest::binary>>, at, state),
    do: redirect(rest, at, 3, {:heredoc, true}, state)

  defp walk(<<"<<", rest::binary>>, at, state),
    do: redirect(rest, at, 2, {:heredoc, false}, state)

  defp walk(<<c, rest::binary>>, at, state) when c in ~c"<>" do
    after_operator = skip_operator(rest)
    length = 1 + byte_size(rest) - byte_size(after_operator)
    redirect(after_operator, at, length, :redirect, state)
  end

  defp walk(<<c, rest::binary>>, at, state) when c in ~c" \t",
    do: walk(rest, at + 1, finish_word(state, at))

  defp walk(<<_c, rest::binary>>, at, state), do: walk(rest, at + 1, start_word(state, at))

  # A `#` starts a comment where it starts a word: first, or after a blank, a newline or an
  # operator, never right after a `)`, nor on a line the shell joins to the one before.
  defp comment?(_src, 0), do: true

  defp comment?(src, at) do
    binary_part(src, at - 1, 1) in [" ", "\t", "\n", ";", "&", "|", "("] and
      not (at >= 2 and binary_part(src, at - 2, 2) == "\\\n")
  end

  defp comment(rest, at, state) do
    length =
      case :binary.match(rest, "\n") do
        :nomatch -> byte_size(rest) + 1
        {newline, 1} -> newline + 1
      end

    state = %{state | comments: [{at, length} | state.comments]}
    walk(binary_part(rest, length - 1, byte_size(rest) - length + 1), at + length, state)
  end

  defp skip_operator(<<c, rest::binary>>) when c in ~c"<>&", do: skip_operator(rest)
  defp skip_operator(rest), do: rest

  # A quoted span, part of the word it is in, and one of its command's quoted spans.
  defp quoted(rest, at, length, state) do
    state = start_word(state, at)
    state = %{state | current: %{state.current | quoted: [{at, length} | state.current.quoted]}}
    walk(binary_part(rest, length - 1, byte_size(rest) - length + 1), at + length, state)
  end

  # The length of a double-quoted span after its opening quote, the closing one included. The
  # shell expands a `$` or a backtick in it, so the command is not read further.
  defp double_quoted(<<"\\", _c, rest::binary>>, length), do: double_quoted(rest, length + 2)
  defp double_quoted(<<"\"", _rest::binary>>, length), do: length
  defp double_quoted(<<c, _rest::binary>>, _length) when c in ~c"$`", do: throw(:unsure)
  defp double_quoted(<<_c, rest::binary>>, length), do: double_quoted(rest, length + 1)
  defp double_quoted(<<>>, _length), do: throw(:unsure)

  # `rest` is what follows the operator, `length` the operator's.
  defp redirect(rest, at, length, kind, state) do
    state = finish_word(state, at)
    walk(rest, at + length, %{state | current: %{state.current | redirect: kind}})
  end

  defp start_word(%{word: nil} = state, at), do: %{state | word: at}
  defp start_word(state, _at), do: state

  defp finish_word(%{word: nil} = state, _at), do: state

  defp finish_word(%{word: from, current: current} = state, at) do
    word = binary_part(state.src, from, at - from)
    state = %{state | word: nil}

    case current.redirect do
      {:heredoc, strip} -> heredoc(state, word, strip)
      :redirect -> %{state | current: %{current | redirect: nil}}
      nil -> %{state | current: program(current, word)}
    end
  end

  # An assignment before the program can change which program a name runs (`PATH=. cat`), so
  # the reader does not follow it.
  defp program(%{program: :none} = command, word) do
    if Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]*\+?=/, word),
      do: throw(:unsure),
      else: %{command | program: word}
  end

  defp program(command, _word), do: command

  # A heredoc's delimiter: quoted, its body is text; not quoted, the shell expands its body. The
  # reader takes a plain word, whole in quotes or after one backslash, and nothing else: in
  # `<<"'#"` the shell keeps the `'`, and a delimiter it reads otherwise would end the body
  # elsewhere.
  defp heredoc(state, word, strip) do
    delimiter =
      case Regex.run(~r/\A(?:'([\w.-]+)'|"([\w.-]+)"|\\([\w.-]+)|([\w.-]+))\z/, word) do
        nil -> throw(:unsure)
        groups -> groups |> tl() |> Enum.join()
      end

    heredoc = %{
      delimiter: delimiter,
      quoted: delimiter != word,
      strip: strip,
      index: state.current.index
    }

    %{state | pending: [heredoc | state.pending], current: %{state.current | redirect: nil}}
  end

  defp heredoc_bodies(rest, at, %{pending: pending} = state) do
    {rest, at, bodies} =
      pending
      |> Enum.reverse()
      |> Enum.reduce({rest, at, state.bodies}, fn heredoc, {rest, at, bodies} ->
        {length, after_body, skipped} = body(rest, heredoc, 0)
        bodies = add_body(bodies, heredoc, binary_part(rest, 0, length), {at, length})
        {after_body, at + length + skipped, bodies}
      end)

    {rest, at, %{state | pending: [], bodies: bodies}}
  end

  defp add_body(bodies, %{quoted: true, index: index}, _text, span), do: [{index, span} | bodies]

  # The shell joins a line that ends in `\` with the next before it looks for the delimiter, so
  # the reader gives up on a backslash too.
  defp add_body(bodies, %{quoted: false}, text, _span) do
    if String.contains?(text, ["$", "`", "\\"]), do: throw(:unsure)
    bodies
  end

  # The length of a heredoc's body, up to the line that holds its delimiter alone (after tabs,
  # for `<<-`), what follows that line, and the length of the line with its newline.
  defp body(rest, heredoc, length) do
    {line, after_line, newline} =
      case :binary.split(rest, "\n") do
        [line, after_line] -> {line, after_line, 1}
        [line] -> {line, "", 0}
      end

    candidate = if heredoc.strip, do: String.trim_leading(line, "\t"), else: line

    cond do
      candidate == heredoc.delimiter -> {length, after_line, byte_size(line) + newline}
      newline == 0 -> throw(:unsure)
      true -> body(after_line, heredoc, length + byte_size(line) + 1)
    end
  end

  defp separate(state, at), do: state |> finish_word(at) |> end_command()

  defp pipe(state), do: %{state | current: %{state.current | piped: true}}

  defp end_command(state) do
    %{
      state
      | commands: [state.current | state.commands],
        current: new_command(state.current.index + 1, state.depth > 0)
    }
  end

  defp nest(state, by) do
    depth = state.depth + by
    if depth < 0, do: throw(:unsure)
    %{state | depth: depth, current: %{state.current | nested: depth > 0}}
  end

  defp new_command(index, nested),
    do: %{
      index: index,
      program: :none,
      quoted: [],
      piped: false,
      nested: nested,
      redirect: nil
    }
end
