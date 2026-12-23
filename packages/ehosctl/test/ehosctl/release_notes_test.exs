defmodule Ehosctl.ReleaseNotesTest do
  # After the tests that run at once: the deadline of 2 seconds is real, and a machine loaded with
  # every other test could reach it.
  use ExUnit.Case, async: false

  alias Ehosctl.Output
  alias Ehosctl.ReleaseNotes

  @release %{
    version: "0.7.0",
    url: "https://github.com/EmpoweredHouse/eh-os/releases/tag/v0.7.0",
    published_at: "2026-10-09T12:00:00Z"
  }

  # The time EarmarkParser takes is real.
  setup do
    Hammox.stub_with(Ehosctl.ClockMock, Ehosctl.ClockImpl)
    :ok
  end

  describe "framed/2" do
    test "dims the notes as one span at a terminal, and leaves ehosctl's own sentence plain" do
      framed =
        ReleaseNotes.framed("ehos", [
          {@release, {:ok, "## Fixed\n- A fix."}},
          {%{@release | version: "0.6.0"},
           {:error, :failed, "GitHub did not answer.\nTry again."}}
        ])

      assert framed |> Output.render(true) |> IO.chardata_to_string() ==
               "The notes of ehos 0.7.0, 9 October 2026, 12:00 UTC, at " <>
                 "https://github.com/EmpoweredHouse/eh-os/releases/tag/v0.7.0:\n" <>
                 "\e[2m  \e[1mFixed\e[0m\e[2m\n\n  • A fix.\e[0m\n\n" <>
                 "The notes of ehos 0.6.0, 9 October 2026, 12:00 UTC, at " <>
                 "https://github.com/EmpoweredHouse/eh-os/releases/tag/v0.7.0:\n" <>
                 "  ehosctl cannot read the notes of this release. GitHub did not answer.\n" <>
                 "  Try again."
    end

    test "gives the releases two seconds together to read as Markdown, and the rest as written" do
      slow = String.duplicate("[", 2_000) <> String.duplicate("]", 2_000)

      framed =
        ReleaseNotes.framed("ehos", [
          {@release, {:ok, slow}},
          {%{@release | version: "0.6.0"}, {:ok, "## Fixed\r\n- A fix."}}
        ])

      assert framed |> Output.render(false) |> IO.chardata_to_string() ==
               "The notes of ehos 0.7.0, 9 October 2026, 12:00 UTC, at " <>
                 "https://github.com/EmpoweredHouse/eh-os/releases/tag/v0.7.0:\n" <>
                 "  #{slow}\n\n" <>
                 "The notes of ehos 0.6.0, 9 October 2026, 12:00 UTC, at " <>
                 "https://github.com/EmpoweredHouse/eh-os/releases/tag/v0.7.0:\n" <>
                 "  ## Fixed\n  - A fix."
    end
  end
end
