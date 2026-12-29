defmodule Ehosctl.EiExportsTest do
  # `ehosctl ei-exports` (EmpoweredHouse/ehos_contract#808): what each application in production lets
  # out to recipients, at `/api/v1/ei-exports`.
  use Ehosctl.SignInCase

  @path "/api/v1/ei-exports"
  @exported %{
    "environment" => "production",
    "application" => "planning",
    "deployment" => "3b1f2c4d-8e9a-4b7c-9d0e-1f2a3b4c5d6e",
    "version" => "sha256:1a2b3c4d5e6f",
    "state" => "exported",
    "reasons" => [],
    "views" => [
      %{
        "name" => "orders",
        "label" => "Orders",
        "document" => false,
        "fields" => ["order_id", "due_on"]
      },
      %{"name" => "notes", "label" => nil, "document" => true, "fields" => ["text"]},
      %{"name" => "colours", "label" => "Colours", "document" => false, "fields" => []}
    ],
    "notExported" => [
      %{"name" => "drafts", "reason" => "no_table"},
      %{"name" => "salaries", "reason" => "refused"},
      %{"name" => "orders.colour", "reason" => "dropped"},
      %{"name" => "plans", "reason" => "embargoed"}
    ]
  }
  @paused %{
    @exported
    | "application" => "ledger",
      "state" => "paused",
      "reasons" => ["export document: the export document must be a JSON object"],
      "views" => [],
      "notExported" => []
  }

  setup %{provider: provider, opts: opts} do
    login!(provider, opts)
    :ok
  end

  test "prints each application with its state, what leaves, and what does not and why",
       %{provider: provider, opts: opts} do
    none = %{@paused | "application" => "stock", "state" => "none", "reasons" => []}
    later = %{none | "application" => "team", "state" => "delayed"}
    exported(provider, [@paused, @exported, none, later])

    assert ehosctl(~w(ei-exports), opts) ==
             {0,
              """
              ledger in production
              Version          sha256:1a2b3c4d5e6f
              State            EHOS refused the export document, so no view and no business description leaves
              Reasons          export document: the export document must be a JSON object

              planning in production
              Version          sha256:1a2b3c4d5e6f
              State            The views below and the business description leave to each recipient
              Leaves           orders: order_id, due_on
                               notes, also as documents: text
                               colours: <none>
              Does not leave   drafts: the view has no table
                               salaries: the check of the contracts refuses the view
                               orders.colour: EHOS does not know how the field leaves
                               plans: a reason that this ehosctl does not know, embargoed

              stock in production
              Version          sha256:1a2b3c4d5e6f
              State            The deployment has no export document, so nothing of the application leaves

              team in production
              Version          sha256:1a2b3c4d5e6f
              State            A state that this ehosctl does not know, delayed
              """, ""}
  end

  # A name with a line break would otherwise print a second application.
  test "quotes what a terminal acts on in each name, version, state and reason",
       %{provider: provider, opts: opts} do
    odd = &(&1 <> "\n\e[2J\u202E")

    exported(provider, [
      %{
        @exported
        | "environment" => odd.("production"),
          "application" => odd.("planning"),
          "version" => odd.("sha256:1a2b"),
          "state" => odd.("delayed"),
          "reasons" => [odd.("not JSON")],
          "views" => [
            %{
              "name" => odd.("orders"),
              "label" => odd.("Orders"),
              "document" => false,
              "fields" => ["order_id", odd.("due_on")]
            }
          ],
          "notExported" => [
            %{"name" => odd.("drafts"), "reason" => "no_table"},
            %{"name" => "plans", "reason" => odd.("embargoed")}
          ]
      }
    ])

    assert ehosctl(~w(ei-exports), opts) ==
             {0,
              ~S"""
              "planning\n\e[2J\u202E" in "production\n\e[2J\u202E"
              Version          "sha256:1a2b\n\e[2J\u202E"
              State            A state that this ehosctl does not know, "delayed\n\e[2J\u202E"
              Reasons          "not JSON\n\e[2J\u202E"
              Leaves           "orders\n\e[2J\u202E": order_id, "due_on\n\e[2J\u202E"
              Does not leave   "drafts\n\e[2J\u202E": the view has no table
                               plans: a reason that this ehosctl does not know, "embargoed\n\e[2J\u202E"
              """, ""}
  end

  test "prints EHOS's answer with --json, kept to the fields it reads",
       %{provider: provider, opts: opts} do
    later =
      @exported
      |> Map.update!("views", &Enum.map(&1, fn view -> Map.put(view, "later", 1) end))
      |> Map.update!("notExported", &Enum.map(&1, fn stay -> Map.put(stay, "later", 1) end))

    exported(provider, [Map.put(later, "later", 1)])
    assert {0, json, ""} = ehosctl(~w(ei-exports --json), opts)
    assert JSON.decode!(json) == %{"exports" => [@exported]}
  end

  test "says how an application gets there when there is none", %{provider: provider, opts: opts} do
    exported(provider, [])

    assert ehosctl(~w(ei-exports), opts) ==
             {0,
              """
              · No application runs in production.
                An application shows here when a person promotes it to a production environment.
              """, ""}
  end

  test "refuses an answer that is not a list of exports", %{provider: provider, opts: opts} do
    without = for field <- Map.keys(@exported), do: %{"exports" => [Map.delete(@exported, field)]}

    for answer <- [
          %{"exports" => [%{@exported | "views" => [%{"name" => "orders"}]}]},
          %{"exports" => [%{@exported | "notExported" => ["orders"]}]},
          %{"exports" => nil}
          | without
        ] do
      api(provider, "GET", @path, 200, answer)

      assert ehosctl(~w(ei-exports), opts) ==
               {1, "",
                "ehosctl: #{provider.issuer} answered with something ehosctl cannot read.\n"}
    end
  end

  test "says EHOS's refusal in its words", %{provider: provider, opts: opts} do
    message =
      "Managing the recipients of the ei role needs ehos.ei_recipient.manage. Ask an " <>
        "administrator of EHOS to do it."

    api(provider, "GET", @path, 403, %{"error" => "forbidden", "message" => message})
    assert ehosctl(~w(ei-exports), opts) == {3, "", "ehosctl: #{message}\n"}
  end

  defp exported(provider, exports), do: api(provider, "GET", @path, 200, %{"exports" => exports})
end
