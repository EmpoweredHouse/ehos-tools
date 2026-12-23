defmodule Ehosctl.Markdown do
  @moduledoc """
  Markdown, such as the notes of a release, as a person reads it at a terminal
  ([T-60](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0060-every-ehosctl-command-answers-in-t-28-s-shapes-a-record-in-fields-a-command-to-run-under-next-and-text-is-for-people.md)):
  a heading bold, without its `#`; a list item after `•` or its number, with its lines under its
  first; strong text bold; a link as its text, with its address after it; code between its
  backquotes, as `Ehosctl.Output.mentioned/2` writes a command; and a code block indented. A
  table keeps its cells, a row on a line, and HTML its text. The text is read with EarmarkParser, the parser of ex_doc, and
  each string is escaped when it is printed (`Ehosctl.Output.render/2`).
  """

  alias Ehosctl.Output

  @headings ~w(h1 h2 h3 h4 h5 h6)

  @doc """
  The lines of `markdown`, each one a line of text without its end, and an empty string between
  two blocks.

      iex> Ehosctl.Markdown.lines("### Fixed\\n\\n- `ehosctl login` keeps **the** [installation](https://example.com).")
      ...> |> Enum.map(&(&1 |> Ehosctl.Output.render(false) |> IO.chardata_to_string()))
      ["Fixed", "", "• `ehosctl login` keeps the installation (https://example.com)."]
  """
  @spec lines(String.t()) :: [Output.text()]
  def lines(markdown) do
    # A document that EarmarkParser reads with errors still gives the blocks it could read.
    {_status, ast, _messages} =
      EarmarkParser.as_ast(markdown, smartypants: false, gfm_tables: true)

    blocks(ast)
  end

  defp blocks(nodes) do
    nodes
    |> Enum.map(&block/1)
    |> Enum.reject(&(&1 == []))
    |> Enum.intersperse([""])
    |> Enum.concat()
  end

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

  # HTML, and any other block, keeps its text.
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
    if inline?(first), do: [inline(nodes)], else: Enum.flat_map(nodes, &block/1)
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
