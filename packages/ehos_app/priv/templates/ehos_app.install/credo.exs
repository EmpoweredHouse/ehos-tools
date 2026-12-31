# Credo, as `mix precommit` runs it, and `ehosctl verify` from 0.28.0: its default checks, strict,
# and the opt-in ones that hold a rule of docs/elixir.md. Change it here; neither passes flags of
# its own.
%{
  configs: [
    %{
      name: "default",
      strict: true,
      files: %{
        included: ["lib/", "test/", "config/", "priv/repo/"],
        excluded: [~r"/_build/", ~r"/deps/"]
      },
      checks: %{
        # The order of aliases tells a reader nothing, and depends on the application's name.
        disabled: [{Credo.Check.Readability.AliasOrder, []}],
        extra: [
          {Credo.Check.Design.AliasUsage, if_nested_deeper_than: 2, if_called_more_often_than: 3},
          {Credo.Check.Readability.BlockPipe, []},
          # Not what phx.new writes, nor a function component, which declares `attr` and `slot`.
          {Credo.Check.Readability.Specs,
           files: %{
             included: ["lib/"],
             excluded: [
               ~r"/lib/[^/]+/release\.ex$",
               ~r"/lib/[^/]+_web\.ex$",
               ~r"/lib/[^/]+_web/telemetry\.ex$",
               ~r"/lib/[^/]+_web/controllers/(error_json|page_controller)\.ex$",
               ~r"/lib/[^/]+_web/components/",
               ~r"/lib/[^/]+_web/.*(components|_html)\.ex$"
             ]
           }},
          {Credo.Check.Readability.WithCustomTaggedTuple, []},
          {Credo.Check.Refactor.AppendSingleItem, []},
          {Credo.Check.Refactor.FilterReject, []},
          {Credo.Check.Refactor.NegatedIsNil, []},
          {Credo.Check.Refactor.RejectFilter, []}
        ]
      }
    }
  ]
}
