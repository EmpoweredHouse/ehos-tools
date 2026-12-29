defmodule Ehosctl.ExportReview do
  @moduledoc """
  What a promotion changes in the views that leave the installation, as EHOS compares production's
  export document at the request with the candidate's (eh-os D-260): `ei_export` in the promotion's
  review, which `Ehosctl.PromotionReview` reads and prints.

  A view is a read model that the contract lets a recipient, a system outside the installation,
  read from production. A value of it leaves as it is (`plain`) or as a pseudonym (`pseudonym`), and
  EHOS says whose pseudonym it is on each side. An identifier that was a pseudonym for recipients
  and now leaves as it is, is an `exit` from `pseudonym`. Recipients can have the pseudonym from
  another place (`elsewhere`), so that the value itself starts to leave. EHOS lists only what
  changes, and every value of a view that starts or stops. When another read model takes the place
  of a view under the same name, it lists the old view, which stops, and the new one, which starts.
  When another value takes the place of a value in a view that keeps its read model, it lists the
  old value and the new one in the same way.

  It marks personal data, free text, and an identifier when the contract does not say what it names,
  and each value for which the approver needs the right to register the application (`widens`). A
  side whose document EHOS refused (`paused`), or that has none (`none`), lets no view leave. The
  business description of the application leaves only while a view does, and `description` says so
  of each side: the approver of the first view lets it leave too. A state, a change or a way out
  that this `ehosctl` does not know, as a later EHOS may give, is said as EHOS gives it, so that
  the text neither passes over it nor takes it for another.
  """

  alias Ehosctl.Output
  alias Ehosctl.Refusal

  # What this ehosctl knows of eh-os D-260.
  @states ~w(exported paused none)
  @value_changes ~w(starts stops exit personal)
  @exits ~w(plain pseudonym)
  @ehos_person "ehos.person"

  # As many columns of a terminal as are shown of a label: with what stands before and after it, it
  # fits in a row of 80.
  @label_columns 60
  # Blank characters, some of which Unicode counts as letters or symbols, each with the marks on it.
  @blanks ~r/(?:[\p{Z}\x{115F}\x{1160}\x{2800}\x{3164}\x{FFA0}\x{1D159}]\p{M}*)+/u

  @untyped_id "The contract does not say what this identifier names."
  @marked " EHOS marks only what the contracts say of a value."

  @doc """
  Whether `state` is what EHOS says of the export document of a build or of a side of a promotion:
  its state, and why EHOS refused it.

      iex> Ehosctl.ExportReview.state?(%{"state" => "exported", "reasons" => []})
      true

      iex> Ehosctl.ExportReview.state?(%{"state" => "paused"})
      false
  """
  @spec state?(term()) :: boolean()
  def state?(%{"state" => state, "reasons" => reasons}), do: is_binary(state) and texts?(reasons)
  def state?(_state), do: false

  @doc """
  Whether `export` is a review's `ei_export`: nil once the promotion is decided, for a utility
  service, to someone who does not act in production, and from an EHOS that does not give it.
  """
  @spec export?(term()) :: boolean()
  def export?(nil), do: true

  def export?(%{"from" => from, "to" => to, "views" => views} = export),
    do:
      (is_nil(from) or state?(from)) and state?(to) and sides?(export["description"]) and
        is_boolean(export["changed"]) and is_boolean(export["widens"]) and is_list(views) and
        Enum.all?(views, &view?/1)

  def export?(_export), do: false

  defp sides?(%{"from" => from, "to" => to}), do: is_boolean(from) and is_boolean(to)
  defp sides?(_sides), do: false

  defp view?(%{"document" => document, "fields" => values} = view),
    do:
      Enum.all?(~w(view contract read_model change), &is_binary(view[&1])) and
        text_or_nil?(view["label"]) and sides?(document) and is_list(values) and
        Enum.all?(values, &value?/1)

  defp view?(_view), do: false

  defp value?(%{"from" => from, "to" => to, "pseudonym" => %{"from" => was, "to" => is}} = value),
    do:
      is_binary(value["field"]) and texts?(value["path"]) and is_binary(value["change"]) and
        Enum.all?([value["label"], from, to, was, is], &text_or_nil?/1) and
        Enum.all?(~w(elsewhere personal free_text untyped_id widens), &is_boolean(value[&1]))

  defp value?(_value), do: false

  @doc """
  A reason of EHOS for its refusal of an export document, as a line shows it. It quotes the
  document, so each run of blanks in it is one space: a long run could put the rest of the reason
  at the start of a row, where it reads as a line of `ehosctl`. `Ehosctl.Refusal.shown/1` then shows
  it, and a long reason takes more than one row of a terminal.

      iex> Ehosctl.ExportReview.reason("found property 'note      - orders: no longer leaves.'")
      "found property 'note - orders: no longer leaves.'"
  """
  @spec reason(String.t()) :: String.t()
  def reason(reason), do: reason |> one_space() |> Refusal.shown()

  @doc """
  What `export`, which `export?/1` has checked, says to an approver, for `app` and its production
  environment `to` as shown: whether the business description starts or stops leaving; whether a
  view changes; each view that does, with each of its values that does, however many they are; why
  no view leaves with the candidate, when none does; and for which values the approver needs the
  right to register.

      iex> exported = %{"state" => "exported", "reasons" => []}
      iex> Ehosctl.ExportReview.text(
      ...>   %{
      ...>     "from" => exported,
      ...>     "to" => exported,
      ...>     "description" => %{"from" => true, "to" => true},
      ...>     "views" => []
      ...>   },
      ...>   "ledger",
      ...>   "production"
      ...> )
      "EHOS found no value that starts to leave the installation, that no longer leaves it, or that leaves in another way."
  """
  @spec text(map(), String.t(), String.t()) :: String.t()
  def text(export, app, to),
    do: Enum.join(description(export["description"], app, to) ++ views(export, app, to), "\n")

  # The review does not show the description itself, so the approver must read here that it is not
  # about the first view alone.
  defp description(%{"from" => false, "to" => true}, app, to),
    do: [
      "The business description of #{app} starts to leave the installation from #{to}. It is " <>
        "about the whole application. Recipients can also read each earlier change of it that " <>
        "EHOS recorded."
    ]

  defp description(%{"from" => true, "to" => false}, app, to),
    do: ["The business description of #{app} no longer leaves the installation from #{to}."]

  defp description(_same, _app, _to), do: []

  defp views(%{"views" => [], "to" => %{"state" => state} = candidate} = export, app, to)
       when state in ~w(paused none),
       do: [no_view(export["changed"], app, to) | refused(candidate)] ++ later_states(export, to)

  defp views(%{"views" => []} = export, _app, to),
    do: [
      "EHOS found no value that starts to leave the installation, that no longer leaves it, or " <>
        "that leaves in another way."
      | later_states(export, to)
    ]

  defp views(%{"views" => views} = export, app, to),
    do:
      production(export["from"], export["changed"], app, to) ++
        each_view(views) ++
        people(views) ++
        candidate(export["to"], app, to) ++ later_states(export, to) ++ widening(views, to)

  # EHOS compares with production's document at the request. Once that one changed (`changed`), what
  # leaves production now is not in the review, so `no_view/3` and `production/4` speak of the
  # request. The lines on each view compare with it too, as the review's notice of the change says
  # above them (`Ehosctl.PromotionReview`).
  defp no_view(true, app, to),
    do:
      "With this version, no view of #{app} leaves the installation from #{to}. At the request, " <>
        "none left either."

  defp no_view(false, app, to),
    do: "No view of #{app} leaves the installation from #{to}, with or without this version."

  # Each view of the candidate then reads as one that starts to leave, though a recipient may have
  # read it before EHOS refused the document.
  defp production(%{"state" => "paused"}, true, app, to),
    do: [
      "At the request, no view of #{app} left the installation from #{to}, because EHOS refused " <>
        "the export document of the deployment there."
    ]

  defp production(%{"state" => "paused"}, false, app, to),
    do: [
      "No view of #{app} leaves the installation from #{to} now, because EHOS refused the " <>
        "export document of the deployment there."
    ]

  defp production(_from, _changed, _app, _to), do: []

  defp candidate(%{"state" => "paused"} = candidate, app, to),
    do: [
      "With this version, no view of #{app} leaves the installation from #{to}."
      | refused(candidate)
    ]

  defp candidate(%{"state" => "none"}, app, to),
    do: [
      "With this version, no view of #{app} leaves the installation from #{to}, because the " <>
        "candidate has no export document."
    ]

  defp candidate(_exported, _app, _to), do: []

  defp refused(%{"state" => "paused", "reasons" => reasons}),
    do: [
      "EHOS refused the export document of the candidate. Recipients will see that its export is " <>
        "paused, but not these reasons:"
      | listed(reasons)
    ]

  defp refused(_none), do: []

  # What such a state lets leave is not known here.
  defp later_states(export, to) do
    for {side, whose} <- [{"from", "the deployment in #{to}"}, {"to", "the candidate"}],
        %{"state" => state, "reasons" => reasons} when state not in @states <- [export[side]],
        line <- [
          "EHOS gives the export document of #{whose} a state that this ehosctl does not know: " <>
            "#{Refusal.shown(state)}."
          | listed(reasons)
        ],
        do: line
  end

  defp listed(reasons), do: Enum.map(reasons, &("- " <> reason(&1)))

  defp each_view([
         %{"change" => "stops", "view" => name} = old,
         %{"change" => "starts", "view" => name} = new
         | views
       ]),
       do:
         old_view(old, ["Another read model takes its place, under the same name."], [model(old)]) ++
           view(new, ["It is another read model than before, under the same name."], [model(new)]) ++
           each_view(views)

  defp each_view([%{"change" => "stops"} = view | views]),
    do: old_view(view, [], []) ++ each_view(views)

  defp each_view([view | views]), do: view(view, [], []) ++ each_view(views)
  defp each_view([]), do: []

  # Two views of one name, told apart by what each is in the code.
  defp model(view),
    do:
      "  In the code, this view is the read model #{Refusal.shown(view["read_model"])} of the " <>
        "contract #{Refusal.shown(view["contract"])}."

  # A view that stops, also one whose place another read model takes, for the approver to compare
  # with the new one that comes after it. The same value can leave from the new one, so the line of a
  # value says how it left, and not that it no longer leaves. Of the marks, it has the one for
  # personal data: once the contract takes that mark away, the new view does not show it.
  defp old_view(%{"document" => %{"from" => documents}, "fields" => values} = view, place, model) do
    named_first("- ", [view["view"]], [left("stops") | place], view["label"]) ++
      model ++
      if(documents, do: ["  Recipients used to read it as documents too."], else: []) ++
      Enum.flat_map(values, &old_value(&1, []))
  end

  defp old_value(value, place) do
    said =
      ["it used to leave #{how(value, "from")}." | place] ++
        unknown([value["from"]]) ++ personal(value) ++ later_changes(value["change"])

    named_first("  - ", [value["field"] | value["path"]], said, value["label"])
  end

  defp view(%{"change" => change, "fields" => fields} = view, place, model) do
    values = placed(fields)

    named_first("- ", [view["view"]], [left(change) | place], view["label"]) ++
      model ++
      Enum.map(documents(change, view["document"]) ++ unmarked(values), &("  " <> &1)) ++
      Enum.flat_map(values, &value(change, &1))
  end

  # The marks are the contracts' alone, so a value that starts to leave as it is with none needs a
  # look too, and a short line of it does not say so.
  defp unmarked(values) do
    case Enum.count(values, &unmarked?/1) do
      0 -> []
      1 -> ["1 value starts to leave as it is, with no mark." <> @marked]
      count -> ["#{count} values start to leave as they are, with no mark." <> @marked]
    end
  end

  defp unmarked?({%{"change" => "starts", "to" => "plain"} = value, nil}), do: marks(value) == []
  defp unmarked?(_value), do: false

  # Each value, and whether it is one whose place another takes (`:old`) or the one that takes it
  # (`:new`). EHOS gives the two next to each other, as it gives two such views. The new one is an
  # `exit` where it was a pseudonym for recipients in another place.
  defp placed([
         %{"change" => "stops", "field" => field, "path" => path} = old,
         %{"change" => change, "field" => field, "path" => path} = new
         | values
       ])
       when change in ~w(starts exit),
       do: [{old, :old}, {new, :new} | placed(values)]

  defp placed([value | values]), do: [{value, nil} | placed(values)]
  defp placed([]), do: []

  defp left("starts"), do: "starts to leave the installation."
  defp left("stops"), do: "no longer leaves the installation."
  defp left("changes"), do: "already leaves the installation."
  defp left(later), do: later_change(later)

  defp later_change(change),
    do: "EHOS gives a change of it that this ehosctl does not know: #{Refusal.shown(change)}."

  # A value that starts to leave goes into the documents too, so a view that already is read as
  # documents says it as well.
  defp documents(_change, %{"from" => from, "to" => true}),
    do: [
      "Recipients #{if from, do: "also read", else: "will also read"} it as documents: each row " <>
        "with a title and the labels of its fields."
    ]

  defp documents(_change, %{"from" => true, "to" => false}),
    do: ["Recipients will no longer read it as documents."]

  defp documents(_change, _neither), do: []

  # Both values of one name can leave the same way, so the line of each says that they are two.
  defp value(_view_change, {value, :old}),
    do: old_value(value, ["Another value takes its place, under the same name."])

  defp value(view_change, {value, place}) do
    said =
      [leaves(view_change, value) | another(place)] ++
        revealed(value) ++
        unknown(Enum.uniq([value["to"], value["from"]])) ++
        marks(value) ++ later_changes(value["change"])

    named_first("  - ", [value["field"] | value["path"]], said, value["label"])
  end

  defp another(:new), do: ["It is another value than before, under the same name."]
  defp another(nil), do: []

  # EHOS says that recipients have the pseudonym from another place, but not from which one.
  defp revealed(%{"from" => "pseudonym", "to" => "plain"} = value) do
    known =
      if value["elsewhere"],
        do: "From another view, field or deployment, recipients know it",
        else: "Until now, recipients knew it"

    [
      "#{known} #{how(value, "from")}. If you approve, a recipient can see " <>
        "#{seen(value["pseudonym"]["from"])}."
    ]
  end

  defp revealed(_value), do: []

  # The pseudonym of a person of EHOS is in the rows of each other application too.
  defp seen(@ehos_person), do: "who the person is, also in what other applications let out"
  defp seen(_whose), do: "whom or what it names"

  # Said once, since it is about what the other applications let out too.
  defp people(views) do
    if Enum.any?(views, fn %{"fields" => values} -> Enum.any?(values, &person?/1) end),
      do: [
        "The pseudonym of a person who signs in through EHOS is the same in every application. So " <>
          "a recipient can join what the applications let out about that person."
      ],
      else: []
  end

  defp person?(%{"to" => "plain", "pseudonym" => %{"from" => @ehos_person}}), do: true
  defp person?(%{"pseudonym" => %{"to" => whose}}), do: whose == @ehos_person

  defp unknown(exits) do
    for exit <- exits,
        exit not in [nil | @exits],
        do: "This ehosctl does not know what #{Refusal.shown(exit)} means."
  end

  defp later_changes(change) when change in @value_changes, do: []
  defp later_changes(change), do: [later_change(change)]

  # Every value of a view that starts to leave does, so its line says only how. `revealed/1` says of
  # a value that was a pseudonym how recipients knew it.
  defp leaves("starts", %{"from" => nil} = value), do: how(value, "to") <> "."

  defp leaves("starts", %{"from" => "pseudonym", "to" => "plain"} = value),
    do: how(value, "to") <> "."

  defp leaves(_view_change, %{"elsewhere" => true} = value),
    do: "starts to leave #{how(value, "to")}."

  defp leaves(_view_change, %{"from" => "pseudonym", "to" => "plain"} = value),
    do: "leaves #{how(value, "to")}."

  defp leaves(_view_change, %{"to" => nil} = value),
    do: "no longer leaves. It used to leave #{how(value, "from")}."

  defp leaves(_view_change, %{"from" => nil} = value), do: "starts to leave #{how(value, "to")}."

  defp leaves(_view_change, %{"from" => same, "to" => same} = value),
    do: "still leaves #{how(value, "to")}."

  defp leaves(_view_change, value),
    do: "leaves #{how(value, "to")}, no longer #{how(value, "from")}."

  # How `value` leaves on `side`, and whose pseudonym it is there. `untyped_id/1` says so of an
  # identifier that the contract does not explain.
  defp how(value, side), do: way(value[side], value["pseudonym"][side])

  defp way("plain", _whose), do: "as it is"
  defp way("pseudonym", whose) when whose in [nil, "untyped:id"], do: "as a pseudonym"
  defp way("pseudonym", @ehos_person), do: "as a pseudonym of a person who signs in through EHOS"
  defp way("pseudonym", whose), do: "as a pseudonym of #{Refusal.shown(whose)}"
  defp way(later, _whose), do: "as " <> Refusal.shown(later)

  # What an approver must know of a value that leaves. A pseudonym hides the names in free text
  # and what an identifier names. A way out that this ehosctl does not know may hide neither.
  defp marks(%{"to" => nil}), do: []
  defp marks(%{"to" => "pseudonym"} = value), do: personal(value) ++ untyped_id(value)
  defp marks(value), do: personal(value) ++ free_text(value) ++ untyped_id(value)

  defp free_text(%{"free_text" => false}), do: []
  defp free_text(%{"to" => "plain"}), do: ["Free text: names inside it leave as they are."]
  defp free_text(_later), do: ["Free text: names inside it can leave."]

  # `how/2` prints such a pseudonym as nobody's, so this says it also where EHOS does not mark it.
  defp untyped_id(%{"to" => "pseudonym", "pseudonym" => %{"to" => "untyped:id"}}),
    do: [@untyped_id]

  defp untyped_id(%{"untyped_id" => false}), do: []
  defp untyped_id(%{"to" => "pseudonym"}), do: [@untyped_id]
  defp untyped_id(_value), do: [@untyped_id <> " Make sure that it names no person."]

  defp personal(%{"change" => "personal", "personal" => true}),
    do: ["The contract now marks it as personal data."]

  defp personal(%{"change" => "personal"}),
    do: ["The contract no longer marks it as personal data."]

  defp personal(%{"personal" => true}), do: ["Personal data."]
  defp personal(_value), do: []

  # EHOS alone holds the rule for which values need the right, and marks them. Not each of them is
  # personal data: a value that was a pseudonym and leaves as it is may have no other mark. So
  # this only names them, and the line of each value says what changes in it. Another authority, or a
  # capability opened to an assistant, can be a reason beside them.
  defp widening(views, to) do
    widening =
      for %{"fields" => values} = view <- views,
          %{"widens" => true} = value <- values,
          do: "- " <> named([view["view"], value["field"] | value["path"]])

    if widening == [],
      do: [],
      else: [
        "The person who approves this promotion must also hold ehos.application.register in " <>
          "#{to}. Each of these values is a reason:"
        | widening
      ]
  end

  # What the review says comes right after the name, and the label below it, on a line of its own. A
  # label is any text of the application: before those words, one such as "Status: as a pseudonym."
  # would read as them. EHOS holds a name to letters, digits and underscores.
  defp named_first(mark, names, said, label),
    do: [
      mark <> Enum.join(["#{named(names)}:" | said], " ")
      | labelled(label, String.duplicate(" ", String.length(mark)))
    ]

  defp named(names), do: names |> Enum.join(".") |> Refusal.shown()

  defp labelled(nil, _indent), do: []
  defp labelled(label, indent), do: [indent <> ~s(Label: "#{cut(label)}".)]

  # A label that crosses the end of a row could put its words at the start of the next one, where
  # they read as a line of the review. So a label takes at most a part of a row, each character
  # counted as it is printed. Each takes a column or more, so no more of them are read than one that
  # does not fit.
  defp cut(label) do
    characters =
      label
      |> one_space()
      |> String.codepoints()
      |> Enum.take(@label_columns + 1)
      |> Enum.map(&printed/1)

    if columns(characters) <= @label_columns,
      do: Enum.join(characters),
      else: characters |> fitting(@label_columns - columns("…")) |> Enum.join() |> Kernel.<>("…")
  end

  defp one_space(text), do: String.replace(text, @blanks, " ")

  defp fitting([character | more], room) do
    room = room - columns(character)
    if room < 0, do: [], else: [character | fitting(more, room)]
  end

  # As `inspect/1` prints it, so that a quotation mark does not end the label. It leaves some
  # characters that a terminal must not get, such as a tag: `Output.render/2` would then escape the
  # whole line.
  defp printed(character) do
    escaped = inspect(character, binaries: :as_strings)

    if Output.printable?(escaped),
      do: binary_part(escaped, 1, byte_size(escaped) - 2),
      else: "\\u{#{character |> String.to_charlist() |> hd() |> Integer.to_string(16)}}"
  end

  # A terminal gives 2 columns to a character of East Asia and to a picture.
  defp columns(characters) when is_list(characters),
    do: characters |> Enum.map(&columns/1) |> Enum.sum()

  defp columns(<<code::utf8>>) when code in 0x1100..0x11FF or code >= 0x2300, do: 2
  defp columns(text), do: String.length(text)

  defp texts?(list), do: is_list(list) and Enum.all?(list, &is_binary/1)
  defp text_or_nil?(value), do: is_nil(value) or is_binary(value)
end
