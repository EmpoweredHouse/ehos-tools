defmodule Ehosctl.MarkdownTest do
  use ExUnit.Case, async: true

  alias Ehosctl.Markdown

  doctest Ehosctl.Markdown

  test "shows a changelog's headings, items and links as a terminal shows text" do
    notes = """
    ## ehosctl 0.75.0

    ### Added

    - **Breaking:** `ehosctl changelog` shows the notes
      of a release. (EmpoweredHouse/ehos-tools#1754)
    - See [the guide](https://example.com/guide), or https://example.com/faq.
      - A nested item.

    1. First.
    2. Second.
    """

    assert text(notes) == """
           ehosctl 0.75.0

           Added

           • Breaking: `ehosctl changelog` shows the notes of a release. (EmpoweredHouse/ehos-tools#1754)
           • See the guide (https://example.com/guide), or https://example.com/faq.
             • A nested item.

           1. First.
           2. Second.\
           """
  end

  test "puts each paragraph of a loose item under its marker, apart as at the top" do
    assert text("- First paragraph.\n\n  Second paragraph.\n- Next.") == """
           • First paragraph.

             Second paragraph.
           • Next.\
           """
  end

  test "keeps the lines of HTML inside its element, a list and a table among them" do
    notes = """
    <ul><li>Fixed</li></ul>

    <table>
    <tr><td>x</td></tr>
    </table>

    <div>
    First
    Second
    </div>
    """

    # EarmarkParser keeps the source inside the outer element.
    assert text(notes) == "<li>Fixed</li>\n\n<tr><td>x</td></tr>\n\nFirst\nSecond"
  end

  test "shows an HTML heading bold and an HTML rule as a rule, as their Markdown" do
    assert text("<h2>Fixed</h2>\n\n<hr>\n") == "Fixed\n\n───"
    assert render(hd(Markdown.lines("<h2>Fixed</h2>\n", 60_000)), true) == "\e[1mFixed\e[0m"
  end

  test "leaves out an HTML comment, such as the one that opens GitHub's generated notes" do
    notes = """
    <!-- Release notes generated using configuration in .github/release.yml -->

    - Added a flag.
    """

    assert text(notes) == "• Added a flag."
  end

  test "gives text that is not UTF-8 as its lines, for the printer to escape" do
    assert text("- a \xFF b\n## Fixed") == ~S("- a \xFF b") <> "\n## Fixed"
  end

  test "gives text that EarmarkParser reads for longer than a second as its lines" do
    notes = String.duplicate("[", 2_000) <> String.duplicate("]", 2_000)

    assert Ehosctl.Markdown.lines(notes) == [notes]
  end

  test "gives text with no time left as its lines, with CRLF line ends taken off" do
    assert Ehosctl.Markdown.lines("## Fixed\r\n- A fix.", 0) == ["## Fixed", "- A fix."]
  end

  test "gives text longer than 256 KiB as its lines, which EarmarkParser would read for seconds" do
    notes = "## Fixed\n" <> String.duplicate("x", 256 * 1024)

    assert Ehosctl.Markdown.lines(notes) == ["## Fixed", String.duplicate("x", 256 * 1024)]
  end

  test "numbers a list from its start" do
    assert text("3. Third.\n4. Fourth.") == "3. Third.\n4. Fourth."
  end

  test "indents a code block, marks a quote, rules a line, and keeps a table's cells and HTML's text" do
    notes = """
    ```
    mise install
      ehosctl --version
    ```

    > Read this first.

    ---

    | Kind | Count |
    | --- | --- |
    | Added | 2 |

    <details>Hidden</details>
    """

    assert text(notes) == """
             mise install
               ehosctl --version

           │ Read this first.

           ───

           Kind | Count
           Added | 2

           Hidden\
           """
  end

  test "makes strong text and headings bold, and keeps what a terminal would act on quoted" do
    lines = Markdown.lines("### Fixed\n\n**A line\e[2J** that clears.", 60_000)

    assert lines |> Enum.map(&render(&1, true)) == [
             "\e[1mFixed\e[0m",
             "",
             ~S|\e[1m"A line\u{1B}[2J"\e[0m that clears.|
             |> String.replace("\\e", "\e")
           ]
  end

  test "keeps a command named in the notes between backquotes, which the shapes allow" do
    text = text("- Run `ehosctl server tunnel --installation office` again.")

    assert text == "• Run `ehosctl server tunnel --installation office` again."
    assert Ehosctl.Shapes.broken("✓ Notes.\n  " <> text, "") == []
  end

  # A minute to parse, so that a loaded machine running every test at once does not reach the
  # deadline, which its own tests give.
  defp text(markdown),
    do: markdown |> Markdown.lines(60_000) |> Enum.map_join("\n", &render(&1, false))

  defp render(line, colour?),
    do: line |> Ehosctl.Output.render(colour?) |> IO.chardata_to_string()
end
