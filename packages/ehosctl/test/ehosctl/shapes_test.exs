defmodule Ehosctl.ShapesTest do
  use ExUnit.Case, async: true

  alias Ehosctl.Shapes

  test "reads a command's path as the command line runs it, --installation anywhere" do
    assert Shapes.path(~w(people list --installation staging)) == ~w(people list)
    assert Shapes.path(~w(people --installation staging list)) == ~w(people list)
    assert Shapes.path(~w(--installation=staging people list)) == ~w(people list)
    assert Shapes.path(~w(apps)) == ~w(apps)
  end

  test "reads help as the command line reads it: an option named --version is no help" do
    assert Shapes.path(~w(install --version 0.6.0)) == ~w(install)
    assert Shapes.path(~w(people list -- -h)) == ~w(people list)
    assert Shapes.path(~w(people list --help)) == ~w(help)
    assert Shapes.path(~w(help people list)) == ~w(help)
    assert Shapes.path(~w(--version)) == ~w(help)
    assert Shapes.path(~w(people)) == ~w(help)
  end

  test "judges no text under --json, and records no run of an exempt command" do
    assert Shapes.exemption(~w(whoami --json), "{}") == {:permanent, ~w(whoami)}
    assert Shapes.exemption(~w(upgrade), "") == {:until_moved, ~w(upgrade)}
    assert Shapes.exemption(~w(logout), "") == {nil, ~w(logout)}
  end

  test "judges no document call or graph prints as JSON, and judges what else they print" do
    rows = ~s([\n  {\n    "amount": 100\n  }\n]\n)

    assert Shapes.exemption(~w(call ledger ledger.entries), rows) == {:document, ~w(call)}

    assert Shapes.exemption(~w(graph office 0b9e --domain Office), ~s({"kind": "domain"}\n)) ==
             {:document, ~w(graph)}

    assert Shapes.exemption(~w(call ledger ledger.record_entry), "✓ Done: ledger.record_entry.\n") ==
             {nil, ~w(call)}

    assert Shapes.exemption(~w(call ledger ledger.entries), "[not json\n") == {nil, ~w(call)}
    assert Shapes.exemption(~w(whoami), rows) == {nil, ~w(whoami)}
  end

  test "judges stderr beside a document call prints as JSON" do
    rows = ~s([\n  {\n    "amount": 100\n  }\n]\n)
    argv = ~w(call ledger ledger.entries)

    assert Ehosctl.Case.assert_shaped(argv, {rows, ""}) == :ok

    assert_raise ExUnit.AssertionError, ~r/a block on stderr starts in no shape: Late\./, fn ->
      Ehosctl.Case.assert_shaped(argv, {rows, "Late.\n"})
    end
  end

  test "takes questions with their defaults on stderr, and no other line with brackets" do
    assert Shapes.broken("", "Port of the API [8080]: Port of the health check [8081]: ") == []

    assert Shapes.broken("", "Error [db]: failed") == [
             "a block on stderr starts in no shape: Error [db]: failed"
           ]
  end

  test "judges a run of every test, and no run that chooses some" do
    assert Enum.map(
             [
               ["check"],
               ["test"],
               ~w(test --warnings-as-errors --seed 42 --trace),
               ~w(test test/ehosctl/people_test.exs),
               ~w(test ./test/ehosctl/people_test.exs),
               ~w(test --exclude slow),
               ~w(test --only=slow),
               ~w(test --max-failures 1)
             ],
             &Shapes.whole_run?/1
           ) == [true, true, true, false, false, false, false, false]
  end
end
