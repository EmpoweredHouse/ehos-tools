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

  test "judges no text under --json, nor a command exempt for good" do
    assert Shapes.exemption(~w(whoami --json), "{}") == {:permanent, ~w(whoami)}
    assert Shapes.exemption(~w(logs ledger), "") == {:permanent, ~w(logs)}
    assert Shapes.exemption(~w(logout), "") == {nil, ~w(logout)}
  end

  test "finds no command without a judged run when each has one, nor one exempt for good" do
    every = Shapes.unjudged([])

    assert Shapes.unjudged(every) == []
    assert ~w(people invite) in every
    assert ~w(server admin key) in every
    assert ~w(apps) in every
    refute ~w(people) in every
    refute ~w(logs) in every
    refute ~w(resources prepare-sql) in every
  end

  test "takes a judged run of a subcommand as no run of another in its group, nor of its group" do
    every = Shapes.unjudged([])

    assert Shapes.unjudged((every -- [~w(people invite)]) ++ [~w(people list)]) ==
             [~w(people invite)]

    assert Shapes.unjudged((every -- [~w(apps)]) ++ [~w(apps review)]) == [~w(apps)]
    assert Shapes.unjudged((every -- [~w(apps review)]) ++ [~w(apps)]) == [~w(apps review)]
    assert Shapes.unjudged(every -- [~w(server admin key)]) == [~w(server admin key)]
  end

  test "checks the judged runs only after a run of every test" do
    assert Shapes.whole_run?(~w(check))
    assert Shapes.whole_run?(~w(test --warnings-as-errors --seed 0))
    refute Shapes.whole_run?(~w(test test/ehosctl/shapes_test.exs))
    refute Shapes.whole_run?(~w(test --only slow))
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

  test "takes questions with their defaults on stderr, a yes or a no too, and no other line with brackets" do
    assert Shapes.broken("", "Port of the API [8080]: Port of the health check [8081]: ") == []
    assert Shapes.broken("", "Invite them into the installation? [y/N] ") == []

    assert Shapes.broken("", "Error [db]: failed") == [
             "a block on stderr starts in no shape: Error [db]: failed"
           ]
  end

  test "takes what a person reads before a yes or no question, or before the error that stops " <>
         "approve's, as a result, its first block judged" do
    review =
      "· Promote sha256:a1 from try to production.\n\nPromotion   4c7a\n\nIn production\nVersion   none\n\n"

    assert Shapes.broken("", review <> "Approve promotion 4c7a? [y/N] ") == []

    assert Shapes.broken("", "Promotion   4c7a\n\nApprove promotion 4c7a? [y/N] ") == [
             "a block on stderr starts in no shape: Promotion   4c7a"
           ]

    assert Shapes.broken("", review <> "ehosctl: Nobody can approve it now.\n", ["approve"]) == []

    assert Shapes.broken("", review <> "ehosctl: failed.\n", ["deploy"]) == [
             "a block on stderr starts in no shape: Promotion   4c7a",
             "a block on stderr starts in no shape: In production"
           ]

    assert Shapes.broken("", review) == [
             "a block on stderr starts in no shape: Promotion   4c7a",
             "a block on stderr starts in no shape: In production"
           ]
  end
end
