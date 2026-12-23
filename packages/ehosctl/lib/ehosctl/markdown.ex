defmodule Ehosctl.Markdown do
  @moduledoc """
  Markdown, such as the notes of a release, as a person reads it at a terminal
  ([T-60](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0060-every-ehosctl-command-answers-in-t-28-s-shapes-a-record-in-fields-a-command-to-run-under-next-and-text-is-for-people.md)):
  a heading bold, without its `#`; a list item after `•` or its number, with its lines under its
  first; strong text bold; a link as its text, with its address after it; code between its
  backquotes, as `Ehosctl.Output.mentioned/2` writes a command; and a code block indented. A
  table keeps its cells, a row on a line. An HTML block keeps the source inside its outer
  element, an HTML heading, rule or code block shows as its Markdown does, and an HTML comment on
  lines of its own is left out. The text is read with EarmarkParser, the parser of ex_doc, and
  each string is escaped when it is printed (`Ehosctl.Output.render/2`).
  Text that is not UTF-8, longer than 256 KiB, or that EarmarkParser cannot read in the time it
  has, is given as its lines, as written.
  """

  alias Ehosctl.Output

  @headings ~w(h1 h2 h3 h4 h5 h6)

  # EarmarkParser's time grows faster than the text: 171 KB of notes take 0.3 s and 1.4 MB 18 s,
  # 4 KB of nested brackets 13 s, and a paragraph of 1.7 MB exceeds a regular expression's limit
  # and raises. Notes come from whoever writes a release, so the parse has a size and a time.
  @max_bytes 256 * 1024

  @doc """
  The lines of `markdown`, each one a line of text without its end, and an empty string between
  two blocks, read within `within` milliseconds.

      iex> Ehosctl.Markdown.lines("### Fixed\\n\\n- `ehosctl login` keeps **the** [installation](https://example.com).")
      ...> |> Enum.map(&(&1 |> Ehosctl.Output.render(false) |> IO.chardata_to_string()))
      ["Fixed", "", "• `ehosctl login` keeps the installation (https://example.com)."]
  """
  @spec lines(String.t(), integer()) :: [Output.text()]
  def lines(markdown, within \\ 1_000)

  def lines(markdown, within) when byte_size(markdown) > @max_bytes or within <= 0,
    do: as_written(markdown)

  def lines(markdown, within) do
    if String.valid?(markdown), do: parsed(markdown, within), else: as_written(markdown)
  end

  defp parsed(markdown, within) do
    task = Task.async(fn -> read(markdown) end)

    case Task.yield(task, within) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, lines}} -> lines
      _failed_or_late -> as_written(markdown)
    end
  end

  # A release's description written in GitHub's form ends its lines with CRLF.
  defp as_written(markdown), do: String.split(markdown, ["\r\n", "\n"])

  # A document that EarmarkParser reads with errors still gives the blocks it could read. The
  # lines are made in the task too, under the same deadline, and a node of a shape this module
  # does not know falls back to the text as written rather than stopping the command.
  defp read(markdown) do
    {_status, ast, _messages} =
      EarmarkParser.as_ast(markdown, smartypants: false, gfm_tables: true)

    {:ok, blocks(ast)}
  rescue
    _exception -> :error
  end

  defp blocks(nodes) do
    nodes
    |> Enum.map(&block/1)
    |> Enum.reject(&(&1 == []))
    |> Enum.intersperse([""])
    |> Enum.concat()
  end

  # A list or a table written in HTML has its source as its children, not items or rows.
  defp block({tag, _attrs, children, %{verbatim: true}}) when tag in ~w(ul ol table),
    do:
      children
      |> Enum.flat_map(&String.split(plain(&1), "\n"))
      |> Enum.reject(&(String.trim(&1) == ""))

  defp block({tag, _attrs, children, _meta}) when tag in @headings,
    do: [Owl.Data.tag(inline(children), :bright)]

  defp block({"p", _attrs, children, _meta}), do: [inline(children)]

  defp block({"ul", _attrs, items, _meta}), do: Enum.flat_map(items, &item("• ", &1))

  defp block({"ol", attrs, items, _meta}) do
    first = attrs |> List.keyfind("start", 0, {"start", "1"}) |> elem(1) |> start()

    items
    |> Enum.with_index(first)
    |> Enum.flat_map(fn {item, number} -> item("#{number}. ", item) end)
  end

  defp block({"pre", _attrs, children, _meta}),
    do: children |> plain() |> String.split("\n") |> Enum.map(&indent(&1, "  "))

  defp block({"blockquote", _attrs, children, _meta}),
    do: children |> blocks() |> Enum.map(&["│ ", &1])

  defp block({"hr", _attrs, _children, _meta}), do: ["───"]

  defp block({"table", _attrs, children, _meta}), do: rows(children)

  defp block({:comment, _attrs, _children, _meta}), do: []

  # Any other block, an HTML block among them, keeps its text.
  defp block({_tag, _attrs, children, _meta}),
    do: children |> plain() |> String.split("\n") |> Enum.reject(&(String.trim(&1) == ""))

  defp block(text) when is_binary(text), do: [inline([text])]

  defp start(number) do
    case Integer.parse(number) do
      {number, ""} -> number
      _other -> 1
    end
  end

  # An item's own text follows its marker, and its other lines, a list in it among them, are
  # indented under that text.
  defp item(marker, {"li", _attrs, children, _meta}) do
    under = String.duplicate(" ", String.length(marker))

    case children |> Enum.chunk_by(&inline?/1) |> Enum.flat_map(&item_lines/1) do
      [] -> [String.trim_trailing(marker)]
      [first | rest] -> [[marker, first] | Enum.map(rest, &indent(&1, under))]
    end
  end

  defp item_lines([first | _rest] = nodes) do
    if inline?(first), do: [inline(nodes)], else: blocks(nodes)
  end

  defp inline?(text) when is_binary(text), do: true

  defp inline?({tag, _attrs, _children, _meta}),
    do: tag not in ~w(p ul ol pre blockquote table hr)

  defp rows(nodes) do
    Enum.flat_map(nodes, fn
      {"tr", _attrs, cells, _meta} ->
        [
          cells
          |> Enum.map(fn {_tag, _attrs, children, _meta} -> inline(children) end)
          |> joined()
        ]

      {_tag, _attrs, children, _meta} ->
        rows(children)
    end)
  end

  defp joined(cells), do: Enum.intersperse(cells, " | ")

  defp inline(nodes), do: Enum.map(nodes, &span/1)

  # A line break in the source is a space: the terminal breaks a long line itself.
  defp span(text) when is_binary(text), do: String.replace(text, ~r/[ \t]*\r?\n[ \t]*/, " ")

  defp span({"code", _attrs, children, _meta}), do: ["`", plain(children), "`"]

  defp span({tag, _attrs, children, _meta}) when tag in ~w(strong b),
    do: Owl.Data.tag(inline(children), :bright)

  defp span({"a", attrs, children, _meta}) do
    case List.keyfind(attrs, "href", 0) do
      {"href", href} ->
        if plain(children) == href, do: href, else: [inline(children), " (", href, ")"]

      nil ->
        inline(children)
    end
  end

  defp span({"img", attrs, _children, _meta}) do
    alt = attrs |> List.keyfind("alt", 0, {"alt", ""}) |> elem(1)
    src = attrs |> List.keyfind("src", 0, {"src", ""}) |> elem(1)
    Enum.reject([alt, if(src != "", do: "(#{src})")], &(&1 in [nil, ""])) |> Enum.join(" ")
  end

  defp span({"br", _attrs, _children, _meta}), do: " "

  defp span({_tag, _attrs, children, _meta}), do: inline(children)

  defp plain(nodes) when is_list(nodes), do: Enum.map_join(nodes, &plain/1)
  defp plain(text) when is_binary(text), do: text
  defp plain({_tag, _attrs, children, _meta}), do: plain(children)

  defp indent("", _by), do: ""
  defp indent(line, by), do: [by, line]
end
