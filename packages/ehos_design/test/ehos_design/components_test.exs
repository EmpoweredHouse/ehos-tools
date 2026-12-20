defmodule EhosDesign.ComponentsTest do
  # eh-os D-86: the components render the roles and states of the WAI-ARIA combobox patterns, on
  # the classes of the stylesheet copied from the design system's source. A rendered component is
  # asserted on the elements and attributes each test is about, as a generated file is on its
  # lines (CONTRIBUTING.md, "Tests").
  use ExUnit.Case, async: true

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]
  import EhosDesign.Components

  @stylesheet Path.expand("../../priv/css/components/listbox.css", __DIR__)
  @outcome_stylesheet Path.expand("../../priv/css/components/outcome.css", __DIR__)
  @layer Path.expand("../../priv/css/ehos_design.css", __DIR__)

  @roles [
    {"Appunite equipment",
     [
       %{value: "manager", title: "Equipment manager", subtitle: "Hands out equipment"},
       %{value: "viewer", title: "Equipment viewer"}
     ]},
    {"Platform", [%{value: "operator", title: "Operator", disabled: true}]}
  ]

  @people [
    %{value: "p1", title: "Anna Kowalska", subtitle: "anna@example.com"},
    %{value: "p2", title: "Annette Berg"}
  ]

  describe "picker/1" do
    test "is a button with the combobox role, which controls a listbox labelled as it is" do
      html = picker_with(%{})

      assert attribute(html, "#role", "phx-hook") == ["EhosDesign.Components.Listbox"]
      assert attribute(html, "#role", "data-kind") == ["picker"]
      assert attribute(html, "button#role-control", "role") == ["combobox"]
      assert attribute(html, "#role-control", "type") == ["button"]
      assert attribute(html, "#role-control", "aria-haspopup") == ["listbox"]
      assert attribute(html, "#role-control", "aria-expanded") == ["false"]
      assert attribute(html, "#role-control", "aria-controls") == ["role-listbox"]
      assert attribute(html, "#role-control", "aria-labelledby") == ["role-label role-control"]
      assert attribute(html, "#role-listbox", "role") == ["listbox"]
      assert attribute(html, "#role-listbox", "aria-labelledby") == ["role-label"]
      assert attribute(html, "#role-listbox", "hidden") == [""]
      assert text(html, "#role-label") == "Role"
    end

    test "groups its options under labelled groups, each option with an id the hook can name" do
      html = picker_with(%{})

      assert attribute(html, "[role=group]", "aria-labelledby") == [
               "role-group-0",
               "role-group-1"
             ]

      assert text(html, "#role-group-0") == "Appunite equipment"

      assert attribute(html, "[role=option]", "id") ==
               ["role-option-0-0", "role-option-0-1", "role-option-1-0"]

      assert attribute(html, "[role=option]", "data-value") == ["manager", "viewer", "operator"]
      assert text(html, "#role-option-0-0 .eh-option-subtitle") == "Hands out equipment"
      assert attribute(html, "#role-option-0-1 .eh-option-subtitle", "class") == []
      assert attribute(html, "#role-option-1-0", "aria-disabled") == ["true"]
      assert attribute(html, "#role-option-0-0", "aria-disabled") == []
    end

    test "takes options without groups" do
      html = picker_with(%{options: [%{value: "a", title: "A"}, %{value: "b", title: "B"}]})

      assert attribute(html, "[role=group]", "role") == []
      assert attribute(html, "[role=option]", "id") == ["role-option-0-0", "role-option-0-1"]
    end

    test "shows the placeholder and sends nothing while nothing is chosen" do
      html = picker_with(%{})

      assert text(html, "#role-control .eh-picker-placeholder") == "Choose"
      assert attribute(html, "[role=option]", "aria-selected") == ["false", "false", "false"]
      assert attribute(html, "input#role-value", "name") == ["binding[role]"]
      assert attribute(html, "#role-value", "type") == ["hidden"]
      assert attribute(html, "#role-value", "value") == []
    end

    test "shows the chosen option in the button, marks it selected and sends its value" do
      html = picker_with(%{value: "manager"})

      assert text(html, "#role-control .eh-picker-value") == "Equipment manager"
      assert text(html, "#role-control .eh-picker-detail") == "Hands out equipment"
      assert attribute(html, "[role=option]", "aria-selected") == ["true", "false", "false"]
      assert attribute(html, "#role-value", "value") == ["manager"]
    end

    test "sends nothing for a value it does not offer, and shows nothing chosen" do
      html = picker_with(%{value: "gone"})

      assert text(html, "#role-control .eh-picker-placeholder") == "Choose"
      assert attribute(html, "#role-value", "value") == []
    end

    test "takes its id, name and value from a form field" do
      form = Phoenix.Component.to_form(%{"role" => "viewer"}, as: :binding)
      assigns = %{form: form, options: @roles}

      html =
        render(~H"""
        <.picker field={@form[:role]} label="Role" options={@options} />
        """)

      assert attribute(html, "#binding_role-value", "name") == ["binding[role]"]
      assert attribute(html, "#binding_role-value", "value") == ["viewer"]
      assert text(html, "#binding_role-control .eh-picker-value") == "Equipment viewer"
    end

    test "says what is wrong with the choice, and points the control at it" do
      assigns = %{options: @roles}

      html =
        render(~H"""
        <.picker id="role" name="r" label="Role" options={@options} errors={["can't be blank"]} />
        """)

      assert text(html, "#role-errors") == "can't be blank"
      assert attribute(html, "#role-control", "aria-invalid") == ["true"]
      assert attribute(html, "#role-control", "aria-describedby") == ["role-errors"]
      assert attribute(picker_with(%{}), "#role-control", "aria-invalid") == []
    end

    test "refuses to render without a field, or an id and a name" do
      assigns = %{options: @roles}

      assert_raise ArgumentError,
                   "a picker or a combobox needs either `field`, or both `id` and `name`",
                   fn ->
                     rendered_to_string(~H"""
                     <.picker label="Role" options={@options} />
                     """)
                   end
    end
  end

  describe "combobox/1" do
    test "is a text field with the combobox role and list autocomplete, sent as the search" do
      html = combobox_with(%{options: @people})

      assert attribute(html, "#person", "data-kind") == ["combobox"]
      assert attribute(html, "input#person-control", "role") == ["combobox"]
      assert attribute(html, "#person-control", "type") == ["text"]
      assert attribute(html, "#person-control", "aria-autocomplete") == ["list"]
      assert attribute(html, "#person-control", "aria-expanded") == ["false"]
      assert attribute(html, "#person-control", "aria-controls") == ["person-listbox"]
      assert attribute(html, "#person-control", "autocomplete") == ["off"]
      assert attribute(html, "#person-control", "name") == ["people[employee]"]
      assert attribute(html, "#person-control", "value") == ["ann"]
      assert attribute(html, "#person-control", "phx-debounce") == ["300"]
      assert attribute(html, "label#person-label", "for") == ["person-control"]
      assert attribute(html, "#person-listbox [role=option]", "data-value") == ["p1", "p2"]
    end

    test "sends the chosen option's value in a hidden input of its own" do
      html = combobox_with(%{options: @people, value: "p2"})

      assert attribute(html, "input#person-value", "type") == ["hidden"]
      assert attribute(html, "#person-value", "name") == ["f[employee]"]
      assert attribute(html, "#person-value", "value") == ["p2"]
      assert attribute(html, "[role=option]", "aria-selected") == ["false", "true"]
    end

    test "says why its list is empty, in the error colour when the search failed" do
      html = combobox_with(%{message: "EHOS cannot be reached.", kind: :error})

      assert attribute(html, "#person-listbox [role=option]", "id") == []
      assert attribute(html, "#person-message", "data-popup") == ["message"]
      assert attribute(html, "#person-message", "hidden") == [""]
      assert attribute(html, "#person-message .eh-listbox-message", "role") == ["status"]
      assert attribute(html, "#person-message .eh-listbox-message", "data-kind") == ["error"]
      assert text(html, "#person-message") == "EHOS cannot be reached."
    end

    test "shows no message beside options" do
      html = combobox_with(%{options: @people, message: "No one found."})

      assert attribute(html, "#person-message", "id") == []
    end
  end

  test "every class the listbox's controls render is one the design system's stylesheet defines" do
    defined =
      ~r/\.(eh-[a-z-]+)/
      |> Regex.scan(File.read!(@stylesheet), capture: :all_but_first)
      |> List.flatten()
      |> MapSet.new()

    assigns = %{roles: @roles, people: @people}

    html =
      rendered_to_string(~H"""
      <.picker id="role" name="r" label="Role" options={@roles} value="manager" />
      <.picker id="none" name="n" label="None" options={@roles} />
      <.combobox id="p" name="p" query_name="q" label="Person" options={@people} />
      <.combobox id="m" name="m" query_name="q" label="Person" options={[]} message="None" />
      """)

    used =
      ~r/class="([^"]*)"/
      |> Regex.scan(html, capture: :all_but_first)
      |> List.flatten()
      |> Enum.flat_map(&String.split/1)
      |> Enum.filter(&String.starts_with?(&1, "eh-"))
      |> Enum.uniq()
      |> Enum.sort()

    assert used == [
             "eh-combobox",
             "eh-listbox",
             "eh-listbox-anchor",
             "eh-listbox-group",
             "eh-listbox-group-label",
             "eh-listbox-message",
             "eh-option",
             "eh-option-subtitle",
             "eh-option-title",
             "eh-picker",
             "eh-picker-detail",
             "eh-picker-placeholder",
             "eh-picker-value"
           ]

    assert Enum.reject(used, &(&1 in defined)) == []
  end

  describe "outcome/1" do
    test "says how something ended, in the classes its stylesheet styles" do
      assigns = %{}

      html =
        render(~H"""
        <.outcome id="done" title="Link used" hint="You can close this tab.">
          You are signed in.
        </.outcome>
        """)

      assert attribute(html, "#done", "class") == ["eh-outcome"]
      assert attribute(html, "#done", "role") == ["status"]
      assert attribute(html, "#done", "data-kind") == []
      assert attribute(html, "#done .eh-outcome-mark", "aria-hidden") == ["true"]
      assert text(html, "#done .eh-outcome-title") == "Link used"
      assert text(html, "#done .eh-outcome-text") == "You are signed in."
      assert text(html, "#done .eh-outcome-hint") == "You can close this tab."

      css = File.read!(@outcome_stylesheet)

      for class <- ~w(eh-outcome eh-outcome-mark eh-outcome-title eh-outcome-text eh-outcome-hint) do
        assert css =~ "." <> class, class
      end
    end

    test "marks a failure, and has no hint unless given one" do
      assigns = %{}

      html =
        render(~H"""
        <.outcome id="failed" kind={:error} title="Not this sign-in">Close this tab.</.outcome>
        """)

      assert attribute(html, "#failed", "data-kind") == ["error"]
      assert File.read!(@outcome_stylesheet) =~ ~s(.eh-outcome[data-kind="error"])
      assert attribute(html, "#failed .eh-outcome-hint", "class") == []
    end
  end

  describe "badge/1" do
    test "labels a state in the classes the layer styles, with a dot only when live" do
      assigns = %{}

      html =
        render(~H"""
        <.badge id="live" variant={:live}>Open</.badge>
        <.badge id="meta">Version 1.1</.badge>
        <.badge id="failed" variant={:error}>Archived</.badge>
        """)

      assert attribute(html, "#live", "class") == ["eh-badge eh-badge-live"]
      assert attribute(html, "#live .eh-badge-dot", "aria-hidden") == ["true"]
      assert text(html, "#live") == "Open"
      assert attribute(html, "#meta", "class") == ["eh-badge eh-badge-neutral"]
      assert attribute(html, "#failed", "class") == ["eh-badge eh-badge-error"]
      assert attribute(html, "#meta .eh-badge-dot, #failed .eh-badge-dot", "class") == []

      css = File.read!(@layer)

      for class <- ~w(eh-badge eh-badge-live eh-badge-neutral eh-badge-error eh-badge-dot) do
        assert css =~ ~r/\.#{class}[\s,{]/, class
      end
    end

    test "takes the inline class inside a line of text, and only there" do
      assigns = %{}

      html =
        render(~H"""
        <.badge id="in-line" variant={:live} inline>Ready</.badge>
        <.badge id="alone" variant={:live}>Ready</.badge>
        """)

      assert attribute(html, "#in-line", "class") == ["eh-badge eh-badge-live eh-badge-inline"]
      assert attribute(html, "#alone", "class") == ["eh-badge eh-badge-live"]
    end

    test "keeps the classes a host adds, beside its own" do
      assigns = %{}

      html =
        render(~H"""
        <.badge id="spaced" variant={:live} class="ml-2">Open</.badge>
        """)

      assert attribute(html, "#spaced", "class") == ["eh-badge eh-badge-live ml-2"]
    end
  end

  describe "object_header/1" do
    test "draws the path above the title, and the actions beside it" do
      html = header_with(%{switcher: nil})

      assert text(html, "#object-path a[href='/stores']") == "Stores"
      assert text(html, "#object-header h1") == "North"
      assert count(html, "#object-header #close-store") == 1
      assert count(html, "#object-switcher") == 0
    end

    test "makes the title a menu of its siblings, in sections, with a row to the full list" do
      switcher = %{
        sections: [
          {"Open", [%{id: "harbour", label: "Harbour", to: "/h", state: "Open", variant: :live}]},
          {"Closed",
           [%{id: "airport", label: "Airport", to: "/a", state: "Failed", variant: :error}]}
        ],
        current: "airport",
        all: {"All branches", "/branches"}
      }

      html = header_with(%{switcher: switcher})

      assert attribute(html, "#object-switcher [data-section]", "data-section") ==
               ["Open", "Closed"]

      assert text(html, "#object-switcher-airport .eh-badge-error") == "Failed"
      assert count(html, "#object-switcher-airport[aria-current=page]") == 1
      assert count(html, "#object-switcher-harbour[aria-current]") == 0
      assert count(html, "#object-switcher-harbour .eh-badge-live.eh-badge-inline") == 1
      assert text(html, "#object-switcher-all[href='/branches']") == "All branches"
    end

    test "keeps its menu open while the page updates" do
      html = header_with(%{switcher: %{sections: [], current: nil}})

      [mounted] = attribute(html, "#object-switcher", "phx-mounted")

      assert Jason.decode!(mounted) == [["ignore_attrs", %{"attrs" => ["open"]}]]
    end
  end

  describe "level_header/1" do
    test "draws a link back, the level's name as a heading, and its actions" do
      html = level_with(%{switcher: nil})

      assert text(html, "#level-back[href='/stores/north/branches']") == "← All branches"
      assert text(html, "#level-header h2") == "Harbour"
      assert count(html, "#level-header #close-branch") == 1
      assert count(html, "#level-switcher") == 0
    end

    test "makes the level's name a menu of its siblings" do
      switcher = %{
        sections: [{"Open", [%{id: "harbour", label: "Harbour", to: "/h", state: "Open"}]}],
        current: "harbour",
        all: {"All branches", "/stores/north/branches"}
      }

      html = level_with(%{switcher: switcher})

      assert count(html, "#level-header h2 #level-switcher") == 1
      assert count(html, "#level-switcher-harbour[aria-current=page]") == 1
      assert text(html, "#level-switcher-all") == "All branches"

      [click_away] = attribute(html, "#level-switcher", "phx-click-away")
      assert click_away =~ "#level-switcher"
    end

    test "patches back to a page of the same LiveView, and navigates to another's" do
      assigns = %{}

      patched =
        render(~H"""
        <.level_header title="Harbour" back={{"All branches", "/b"}} patch />
        """)

      assert attribute(patched, "#level-back", "data-phx-link") == ["patch"]

      assert attribute(level_with(%{switcher: nil}), "#level-back", "data-phx-link") == [
               "redirect"
             ]
    end

    test "gives its menu ids of its own, so the object's header can have a menu too" do
      assigns = %{
        switcher: %{
          sections: [{"Open", [%{id: "north", label: "North", to: "/n"}]}],
          current: nil
        }
      }

      html =
        render(~H"""
        <.object_header title="North" switcher={@switcher} />
        <.level_header title="Harbour" back={{"All branches", "/b"}} switcher={@switcher} />
        """)

      assert count(html, "#object-switcher") == 1
      assert count(html, "#level-switcher") == 1
      assert count(html, "#object-switcher-north") == 1
      assert count(html, "#level-switcher-north") == 1
    end
  end

  describe "object_tabs/1" do
    test "draws one row of tabs and marks the one open" do
      html = tabs_with(%{active: "staff", class: nil})

      assert attribute(html, "#object-tabs a", "id") == ["object-tab-orders", "object-tab-staff"]
      assert count(html, "#object-tab-staff[aria-current=page]") == 1
      assert count(html, "#object-tab-orders[aria-current]") == 0
    end

    test "patches to a tab that sets patch, and navigates to the others" do
      html = tabs_with(%{active: "orders", class: nil})

      assert attribute(html, "#object-tab-orders", "data-phx-link") == ["redirect"]
      assert attribute(html, "#object-tab-staff", "data-phx-link") == ["patch"]
    end

    test "keeps the classes a host adds, beside its own" do
      [class] = attribute(tabs_with(%{active: nil, class: "-mx-6 px-6"}), "#object-tabs", "class")

      assert String.ends_with?(class, " -mx-6 px-6")
    end
  end

  describe "table_card/1" do
    test "has a head with the title, its sentence and its actions, and the table under it" do
      html = card_with(%{})

      assert text(html, "#orders .eh-card-head .eh-card-head-text h2#orders-title") == "Orders"
      assert attribute(html, "#orders", "aria-labelledby") == ["orders-title"]
      assert text(html, "#orders-explained") == "The orders of this store."
      assert count(html, "#orders .eh-card-head-actions #new-order") == 1
      assert count(html, "#orders #orders-table") == 1
      assert count(html, "#orders-empty") == 0
      assert count(html, "#orders-foot") == 0
    end

    test "says why it is empty in place of the table" do
      html = card_with(%{count: 0})

      assert text(html, "#orders-empty") == "No orders yet."
      assert count(html, "#orders-table") == 0
    end

    test "has a search only past 8 rows, and only when it names an event" do
      assert count(card_with(%{count: 8, search: "search"}), "#orders-search") == 0
      assert count(card_with(%{count: 9}), "#orders-search") == 0

      html = card_with(%{count: 9, search: "search"})

      assert count(html, "#orders-search[phx-change=search][phx-submit=search]") == 1
      assert attribute(html, "#orders-search input", "name") == ["query"]
      assert attribute(html, "#orders-search input", "aria-label") == ["Search orders"]
    end

    test "puts its search in the head, beside the actions and not in the sentence" do
      html = card_with(%{count: 9, search: "search"})

      assert count(html, "#orders .eh-card-head > #orders-search + .eh-card-head-actions") == 1
      assert count(html, "#orders .eh-card-head-text #orders-search") == 0
    end

    test "keeps 20rem of its sentence in a narrow card, so wide actions go under it" do
      [class] = attribute(card_with(%{}), "#orders .eh-card-head-text", "class")

      assert "@max-4xl:min-w-[min(100%,20rem)]" in String.split(class)
    end

    test "reads a nil query as an empty one, with no search at 8 rows or fewer" do
      assert count(card_with(%{count: 2, search: "search", query: nil}), "#orders-search") == 0
    end

    test "keeps its search while a query narrows the list to 8 rows or fewer" do
      html = card_with(%{count: 2, search: "search", query: "paid"})

      assert attribute(html, "#orders-search input", "value") == ["paid"]
    end

    test "puts its notice and its form under the head, and its foot under the table" do
      html = card_with(%{count: 12, extras?: true})

      assert text(html, "#orders > div > #orders-notice") == "Paused."
      assert count(html, "#orders > div > #new-order-form") == 1
      assert text(html, "#orders-foot a") == "Show all (12)"
    end

    test "every card-head class it renders is one the layer defines" do
      css = File.read!(@layer)

      for class <- ~w(eh-card-head eh-card-head-text eh-card-head-actions) do
        assert css =~ ~r/\.#{class}[\s,{]/, class
      end
    end
  end

  defp picker_with(assigns) do
    assigns = Map.merge(%{options: @roles, value: nil}, assigns)

    render(~H"""
    <.picker id="role" name="binding[role]" label="Role" options={@options} value={@value} />
    """)
  end

  defp combobox_with(assigns) do
    assigns = Map.merge(%{options: [], value: nil, message: nil, kind: :info}, assigns)

    render(~H"""
    <.combobox
      id="person"
      name="f[employee]"
      query_name="people[employee]"
      label="Person"
      query="ann"
      options={@options}
      value={@value}
      message={@message}
      message_kind={@kind}
    />
    """)
  end

  defp header_with(assigns) do
    render(~H"""
    <.object_header title="North" path={[{"Stores", "/stores"}]} switcher={@switcher}>
      <:actions><button id="close-store">Close the store</button></:actions>
    </.object_header>
    """)
  end

  defp level_with(assigns) do
    render(~H"""
    <.level_header
      title="Harbour"
      back={{"All branches", "/stores/north/branches"}}
      switcher={@switcher}
    >
      <:actions><button id="close-branch">Close the branch</button></:actions>
    </.level_header>
    """)
  end

  defp tabs_with(assigns) do
    render(~H"""
    <.object_tabs
      tabs={[
        %{id: "orders", label: "Orders", to: "/stores/north/orders"},
        %{id: "staff", label: "Staff", to: "/stores/north/staff", patch: true}
      ]}
      active={@active}
      class={@class}
    />
    """)
  end

  defp card_with(assigns) do
    assigns = Map.merge(%{count: 1, search: nil, query: "", extras?: false}, assigns)

    render(~H"""
    <.table_card id="orders" title="Orders" count={@count} search={@search} query={@query}>
      <:description>The orders of this store.</:description>
      <:actions><button id="new-order">New order</button></:actions>
      <:notice :if={@extras?}>
        <p id="orders-notice">Paused.</p>
      </:notice>
      <:form :if={@extras?}>
        <form id="new-order-form"></form>
      </:form>
      <:empty>No orders yet.</:empty>
      <:foot :if={@extras?}><a href="/orders">Show all ({@count})</a></:foot>
      <table id="orders-table"></table>
    </.table_card>
    """)
  end

  defp render(template), do: template |> rendered_to_string() |> LazyHTML.from_fragment()

  defp attribute(html, selector, name),
    do: html |> LazyHTML.query(selector) |> LazyHTML.attribute(name)

  defp text(html, selector),
    do: html |> LazyHTML.query(selector) |> LazyHTML.text() |> String.trim()

  defp count(html, selector), do: html |> LazyHTML.query(selector) |> Enum.count()
end
