defmodule EhosDesign.ComponentsBrowserTest do
  # eh-os D-86: the keyboard, in a browser, on a page whose form keeps its state on the server
  # (`EhosDesign.Browser.FormLive`). Needs Playwright and its browser
  # (`mix browser.setup`), and runs when included: `mix test --include browser_test`, as `mix check` does.
  use PhoenixTest.Playwright.Case, async: true

  @moduletag :browser_test

  describe "the picker" do
    test "opens on ↓, moves past a disabled option, stops at the ends, and chooses with Enter",
         %{conn: conn} do
      conn
      |> connected()
      |> closed("role")
      |> press("#role-control", "ArrowDown")
      |> open("role")
      |> active("role-control", "role-option-0-0")
      # The auditor, second, cannot be chosen.
      |> press("#role-control", "ArrowDown")
      |> active("role-control", "role-option-0-2")
      |> press("#role-control", "ArrowDown")
      |> active("role-control", "role-option-1-0")
      |> press("#role-control", "ArrowDown")
      |> active("role-control", "role-option-1-0")
      |> press("#role-control", "Home")
      |> active("role-control", "role-option-0-0")
      |> press("#role-control", "End")
      |> active("role-control", "role-option-1-0")
      |> press("#role-control", "Enter")
      |> closed("role")
      |> state("role", "operator")
      |> assert_has("#role-control .eh-picker-value", text: "Operator", exact: true)
      |> refute_has("#role-control[aria-activedescendant]")
    end

    test "opens on the chosen option, and Escape closes it without changing the choice",
         %{conn: conn} do
      conn
      |> connected()
      |> press("#role-control", "End")
      |> press("#role-control", "Enter")
      |> state("role", "operator")
      |> press("#role-control", "ArrowDown")
      |> assert_has("#role-option-1-0[aria-selected='true']")
      |> active("role-control", "role-option-1-0")
      |> press("#role-control", "ArrowUp")
      |> active("role-control", "role-option-0-2")
      |> press("#role-control", "Escape")
      |> closed("role")
      |> state("role", "operator")
      |> press("#role-control", "Enter")
      |> open("role")
      |> press("#role-control", "Tab")
      |> closed("role")
    end

    test "opens and chooses with the pointer, and closes on a click above it", %{conn: conn} do
      conn
      |> connected()
      |> click("#role-control")
      |> open("role")
      |> click("#role-option-0-2")
      |> closed("role")
      |> state("role", "viewer")
      |> click("#role-control")
      |> open("role")
      # A press on a group's label keeps the focus, and the keys, on the control.
      |> active("role-control", "role-option-0-2")
      |> click("#role-group-0")
      |> open("role")
      |> press("#role-control", "ArrowDown")
      |> active("role-control", "role-option-1-0")
      |> click("#title")
      |> closed("role")
    end
  end

  describe "the combobox" do
    test "lists what was found, moves with the arrows, and chooses with Enter without submitting",
         %{conn: conn} do
      conn
      |> connected()
      |> type("#person-control", "ann")
      |> assert_has("#person-listbox:not([hidden]) [role=option]", count: 2)
      |> assert_has("#person-control[aria-expanded='true']")
      |> refute_has("#person-control[aria-activedescendant]")
      |> press("#person-control", "ArrowDown")
      |> active("person-control", "person-option-0-0")
      |> press("#person-control", "ArrowDown")
      |> active("person-control", "person-option-0-1")
      |> press("#person-control", "Enter")
      |> closed("person")
      |> state("person", "p2")
      |> value("#person-control", "Annette Berg")
      |> press("#person-control", "Enter")
      |> state("submitted", "0")
      |> click("#submit")
      |> state("submitted", "1")
    end

    test "drops the choice when typed into again, and clears with a second Escape",
         %{conn: conn} do
      conn
      |> connected()
      |> type("#person-control", "bru")
      |> assert_has("#person-listbox [role=option]", count: 1)
      |> press("#person-control", "ArrowDown")
      |> press("#person-control", "Enter")
      |> state("person", "p3")
      |> type("#person-control", "n")
      |> refute_has("#state[data-person]")
      |> press("#person-control", "Escape")
      |> closed("person")
      |> press("#person-control", "Escape")
      |> value("#person-control", "")
      # Once the server has answered the cleared search with everyone, the list is still closed.
      |> eventually("document.querySelectorAll('#person-listbox [role=option]').length", 3)
      |> refute_has("#state[data-person]")
      |> closed("person")
    end

    test "says why its list is empty", %{conn: conn} do
      conn
      |> connected()
      |> type("#person-control", "zz")
      |> assert_has("#person-message:not([hidden]) [role=status]",
        text: "No one's name begins with that.",
        exact: true
      )
      # The control is expanded only over its listbox, which a message alone is not.
      |> assert_has("#person-control[aria-expanded='false']")
    end
  end

  describe "the badge and the card's head" do
    test "a badge in a line of text is 18px high, centred on the capitals, 8px from the text",
         %{conn: conn} do
      conn = text_page(conn)

      for size <- [13, 14] do
        measure(conn, "inline", size, fn badge ->
          assert badge["height"] == 18, "at #{size}px: #{inspect(badge)}"
          assert_in_delta badge["middle"], badge["caps"], 0.75, "at #{size}px: #{inspect(badge)}"
          assert_in_delta badge["before"], 8, 0.5, "at #{size}px: #{inspect(badge)}"
          assert_in_delta badge["after"], 8, 0.5, "at #{size}px: #{inspect(badge)}"
        end)
      end

      evaluate(
        conn,
        "document.getElementById('alone').getBoundingClientRect().height",
        &assert(&1 == 22, "a badge alone is #{&1}px high")
      )
    end

    test "a card's head keeps its actions beside its title while its sentence wraps",
         %{conn: conn} do
      conn
      |> text_page()
      |> evaluate(
        """
        (() => {
          const box = (id) => document.getElementById(id).getBoundingClientRect();
          const head = box("head"), text = box("head-text"), title = box("head-title"),
            sentence = box("head-sentence"), actions = box("head-actions");
          const line = parseFloat(getComputedStyle(document.getElementById("head-sentence")).lineHeight);
          return {
            sentenceLines: Math.round(sentence.height / line),
            gap: actions.left - text.right,
            right: head.right - actions.right,
            actionsMiddle: (actions.top + actions.bottom) / 2,
            titleTop: title.top,
            titleBottom: title.bottom,
            actionsHeight: actions.height,
            buttonHeight: document.querySelector("#head-actions button").getBoundingClientRect().height,
            titleBaseline: document.querySelector("#head-title .baseline").getBoundingClientRect().bottom,
            buttonBaseline: document.querySelector("#head-actions .baseline").getBoundingClientRect().bottom
          };
        })()
        """,
        fn head ->
          assert is_integer(head["sentenceLines"]) and head["sentenceLines"] > 1, inspect(head)
          assert head["gap"] == 24, inspect(head)
          assert head["right"] == 16, inspect(head)
          # Beside the title: the middle of the buttons is on the title's line, not lower.
          assert head["actionsMiddle"] > head["titleTop"], inspect(head)
          assert head["actionsMiddle"] < head["titleBottom"], inspect(head)
          assert head["actionsHeight"] == head["buttonHeight"], inspect(head)
          # The title and the buttons' labels stand on one line.
          assert_in_delta head["titleBaseline"], head["buttonBaseline"], 0.5, inspect(head)
        end
      )
    end
  end

  # The page of badges, once the layer's two fonts have loaded: a capital's height and a space's
  # width are the font's. `document.fonts.status` is "loaded" before a load starts, too.
  defp text_page(conn) do
    conn
    |> visit("/text")
    |> assert_has("#head")
    |> eventually(
      ~s|document.fonts.check("13px 'Albert Sans'") && document.fonts.check("10px 'JetBrains Mono'")|,
      true
    )
  end

  # The badge `id-size`, measured against the line around it: its height, its middle and the
  # middle of the text's capitals (from the top of the page), and its distance from the text on
  # each side. A capital's height is the font's, as the browser measures an H in it.
  defp measure(conn, id, size, fun) do
    evaluate(
      conn,
      """
      (() => {
        const el = (name) => document.getElementById(`${name}-#{size}`);
        const badge = el("#{id}").getBoundingClientRect();
        const before = el("before").getBoundingClientRect();
        const after = el("after").getBoundingClientRect();
        const baseline = el("baseline").getBoundingClientRect().bottom;
        const style = getComputedStyle(el("line"));
        const context = document.createElement("canvas").getContext("2d");
        context.font = `${style.fontWeight} ${style.fontSize} ${style.fontFamily}`;
        const cap = context.measureText("H").actualBoundingBoxAscent;
        return {
          height: badge.height,
          middle: (badge.top + badge.bottom) / 2,
          caps: baseline - cap / 2,
          before: badge.left - before.right,
          after: after.left - badge.right
        };
      })()
      """,
      fun
    )

    conn
  end

  # The hook mounts once LiveView has connected; a key pressed before then reaches no hook.
  defp connected(conn), do: conn |> visit("/") |> assert_has("[data-phx-main].phx-connected")

  defp state(conn, name, value), do: assert_has(conn, "#state[data-#{name}='#{value}']")

  defp active(conn, control, option),
    do:
      assert_has(
        conn,
        "##{control}[aria-activedescendant='#{option}'] ~ [role=listbox] ##{option}[data-active]"
      )

  defp open(conn, id),
    do: assert_has(conn, "##{id}-control[aria-expanded='true'] ~ ##{id}-listbox:not([hidden])")

  defp value(conn, selector, expected) do
    evaluate(conn, "document.querySelector(#{inspect(selector)}).value", &assert(&1 == expected))
  end

  # Waits until `expression`, evaluated in the page, is `expected`: for what the server renders
  # into a list that is hidden, which `assert_has` never finds.
  defp eventually(conn, expression, expected, tries \\ 50) do
    evaluate(conn, expression, fn
      ^expected ->
        :ok

      other when tries == 0 ->
        flunk("#{expression} is #{inspect(other)}, not #{inspect(expected)}")

      _other ->
        Process.sleep(100)
        eventually(conn, expression, expected, tries - 1)
    end)

    conn
  end

  # A closed list is hidden, and what is hidden is what `assert_has` never finds.
  defp closed(conn, id) do
    conn
    |> assert_has("##{id}-control[aria-expanded='false']")
    |> refute_has("##{id}-listbox:not([hidden])")
  end
end
