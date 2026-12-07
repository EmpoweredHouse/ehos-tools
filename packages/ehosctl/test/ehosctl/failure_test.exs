defmodule Ehosctl.FailureTest do
  use Ehosctl.Case, async: true

  alias Ehosctl.Failure

  describe "sentence/1" do
    test "leaves out a command that a shell would expand once printed, and advice that introduced it" do
      command = "ehosctl env remove 'x$(id)'\\''\e'"

      assert Failure.sentence(Failure.new("It failed.", to_do: [command])) == "It failed."

      assert Failure.sentence(
               Failure.new("It failed.", advice: "To keep them, run:", to_do: [command])
             ) == "It failed."

      assert Failure.sentence(
               Failure.new("It failed.", advice: "Open the console.", to_do: [command])
             ) == "It failed. Open the console."
    end

    test "leaves out a command that holds a backquote, which would end its span, and keeps the rest" do
      quoted = "ehosctl env show 'a`b'"
      plain = "ehosctl env show c"

      assert Failure.sentence(Failure.new("It failed.", advice: "Run:", to_do: [quoted])) ==
               "It failed."

      assert Failure.sentence(Failure.new("It failed.", advice: "Open it.", to_do: [quoted])) ==
               "It failed. Open it."

      assert Failure.sentence(Failure.new("It failed.", advice: "Run:", to_do: [quoted, plain])) ==
               "It failed. Run: `#{plain}`."
    end
  end
end
