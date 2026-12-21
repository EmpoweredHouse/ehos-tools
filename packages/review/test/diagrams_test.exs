defmodule DiagramsTest do
  # The generator runs from the repository's root, and the current directory is the VM's: not
  # async.
  use ExUnit.Case, async: false

  test "every diagram in docs/img is current with its source, and a page links it" do
    assert {:ok, message} = Review.Diagrams.run(Path.expand("../.."), true)
    assert message =~ ~r/\A\d+ diagrams in docs\/img are up to date\z/
  end
end
