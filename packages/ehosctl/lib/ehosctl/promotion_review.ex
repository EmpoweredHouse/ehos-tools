defmodule Ehosctl.PromotionReview do
  @moduledoc """
  A promotion's review, the one an approver reads before deciding, as EHOS's API gives it
  (`GET /api/v1/promotions/:id`, eh-os
  [`docs/promotions-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/promotions-api.md))
  and the console's review shows it, with the same notices and parts (eh-os
  [D-105](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0105-production-is-reached-only-by-promoting-a-candidate-and-a-promotion-is-a-record-of-its-own-approved-by-the-application-s-process-owner.md)):
  read, checked, kept to the fields `ehosctl` reads, and said. `ehosctl promotions show` prints
  it.

  Production's side (the version in force, the comparison of the code, the authority, the
  refusals and the readers) is given only to a caller who acts in that production environment,
  `there`; to anyone else it is null or empty, and said so. The keys a later EHOS added are read
  when given and said as none when not: `readers_said`, `breaks` and `breaks_held` (eh-os D-132),
  `source` and `addresses` (D-129), `mail_relay` (D-141), `compare`, `changes` and `build`
  (D-146), `callers`, `services_hosts`, `kind` and `service_callers` (D-175), `assistants`,
  `assistants_opened_earlier` and `assistants_changed` (D-214), and `ei_export` (D-260), which
  `Ehosctl.ExportReview` checks and says. `--json` keeps each as EHOS gave it, and leaves out the
  ones it did not give.

  A promotion's own record, as each of EHOS's answers gives it, is `promotion?/1`'s and
  `kept_promotion/1`'s, which the list of promotions reads too.
  """

  alias Ehosctl.Agreements
  alias Ehosctl.Api
  alias Ehosctl.Config
  alias Ehosctl.ExportReview
  alias Ehosctl.Mail
  alias Ehosctl.Output
  alias Ehosctl.Refusal
  alias Ehosctl.Review
  alias Ehosctl.Source

  require Ehosctl.Api

  @typedoc "A review, kept to the fields read."
  @type t :: %{String.t() => term()}

  # The start of an id, a digest or a commit shown, as the console shows them.
  @shown 12
  @most_reason 1024

  @promotion ~w(id state candidate_id image image_digest manifest_digest authority_digest
                in_force_digest reason break_reason four_eyes self_approved deployment_id
                decided_at inserted_at application environment candidate_environment
                requested_by decided_by)
  @flags ~w(there four_eyes self may_approve may_withdraw approvable changed candidate_active)
  @texts ~w(refusals readers_said breaks addresses mail_relay assistants_opened_earlier)
  @assistant_side ~w(exposure confirm guidance opened_by)
  @review @flags ++
            @texts ++
            ~w(promotion in_force compare changes build authority register breaks_held
               requester_can_deploy source diff described callers services_hosts kind
               service_callers assistants assistants_changed ei_export)

  @doc """
  The review of promotion `id`, in either case, checked and kept, or EHOS's refusal. An answer of
  another shape, or for another promotion, is one `ehosctl` cannot read. An id that would leave
  its place in the path (`.`, `..`), or names nothing, is refused before anything is sent.
  """
  @spec read({Config.name(), Config.installation()}, String.t(), keyword()) ::
          {:ok, t()} | Api.error()
  def read(_installation, id, _opts) when Api.is_nameless(id),
    do: {:error, :invalid, "#{Refusal.shown(id)} is not the id of a promotion."}

  def read(installation, id, opts) do
    # EHOS answers an id in lower case, whichever case it was asked in.
    id = String.downcase(id)

    with {:ok, body} <- Api.read(installation, path(id), opts) do
      if review?(body) and body["promotion"]["id"] == id,
        do: {:ok, kept(body)},
        else: Api.unexpected(installation)
    end
  end

  @doc """
  Whether EHOS takes `reason` as a reason a person gives a promotion, to refuse it or to break
  its window: 1 to 1024 characters, counted as EHOS counts them.
  """
  @spec reason?(String.t()) :: boolean()
  def reason?(reason), do: String.length(reason) in 1..@most_reason

  @doc "The most characters `reason?/1` takes, for a refusal to name."
  @spec most_reason() :: pos_integer()
  def most_reason, do: @most_reason

  @doc "The path of promotion `id` in EHOS's API, and of its decisions below it."
  @spec path(String.t()) :: String.t()
  def path(id), do: "/api/v1/promotions/" <> Api.segment(id)

  @doc """
  Whether `promotion` is a promotion as EHOS's answers give it: its id, state, image and digests,
  and every other field read of its type, or absent.
  """
  @spec promotion?(term()) :: boolean()
  def promotion?(%{"id" => id, "state" => state, "image" => image} = promotion)
      when is_binary(id) and is_binary(state) and is_binary(image) do
    Enum.all?(
      ~w(candidate_id image_digest manifest_digest authority_digest in_force_digest reason
         break_reason deployment_id decided_at inserted_at application environment
         candidate_environment requested_by decided_by),
      &nil_or_text?(promotion[&1])
    ) and Enum.all?(~w(four_eyes self_approved), &(promotion[&1] in [nil, true, false]))
  end

  def promotion?(_promotion), do: false

  @doc "`promotion`, which `promotion?/1` has checked, kept to the fields read."
  @spec kept_promotion(map()) :: map()
  def kept_promotion(promotion), do: Map.take(promotion, @promotion)

  # The review names where the promotion goes, which `approve` follows the deployment in.
  defp review?(%{"promotion" => promotion} = review) do
    promotion?(promotion) and
      Enum.all?(~w(application environment candidate_environment), &is_binary(promotion[&1])) and
      Enum.all?(@flags, &is_boolean(review[&1])) and
      Enum.all?(@texts, &texts?(Map.get(review, &1, []))) and texts_or_nil?(review) and
      parts?(review) and assistants?(review["assistants"]) and
      ExportReview.export?(review["ei_export"])
  end

  defp review?(_review), do: false

  # Flags a later EHOS added: absent from an older one, and then false.
  defp later_flags?(review),
    do:
      Enum.all?(
        ~w(breaks_held assistants_changed),
        &(Map.get(review, &1, false) in [true, false])
      )

  defp texts_or_nil?(review),
    do: Enum.all?(~w(in_force authority build), &nil_or_text?(review[&1]))

  defp parts?(review) do
    later_flags?(review) and
      review["requester_can_deploy"] in [nil, true, false] and register?(review["register"]) and
      compare?(review["compare"]) and changes?(review["changes"]) and
      callers?(review["callers"]) and services_hosts?(Map.get(review, "services_hosts", [])) and
      kind?(review) and side?(review)
  end

  defp register?(%{"needed" => needed, "held" => held}),
    do: is_boolean(needed) and is_boolean(held)

  defp register?(_register), do: false

  defp compare?(nil), do: true

  defp compare?(%{"url" => url, "missing" => missing}),
    do: nil_or_text?(url) and texts?(missing)

  defp compare?(_compare), do: false

  defp changes?(nil), do: true

  defp changes?(changes),
    do: is_list(changes) and Enum.all?(changes, &change?/1)

  defp change?(%{"commit" => commit} = change),
    do: is_binary(commit) and nil_or_text?(change["title"])

  defp change?(_change), do: false

  # eh-os D-175: what a promotion of a utility service that adds a host decides for its callers,
  # or nil for any other promotion.
  defp callers?(nil), do: true

  defp callers?(%{"adds" => adds, "named" => named, "held" => held, "changed" => changed}),
    do: texts?(adds) and texts?(named) and is_boolean(held) and is_boolean(changed)

  defp callers?(_callers), do: false

  # eh-os D-175: what the application is, and a utility service's callers there.
  defp kind?(review),
    do: nil_or_text?(review["kind"]) and service_callers?(review["service_callers"])

  # eh-os D-175: the applications that ask to call a utility service there or are agreed to, each
  # with its service agreement, and "an application you may not open" once for the others, while
  # its promotion waits; nil for an application, once decided, and from an EHOS that does not
  # give it.
  defp service_callers?(nil), do: true

  defp service_callers?(%{"named" => named, "others" => others}),
    do: is_list(named) and Enum.all?(named, &service_caller?/1) and nil_or_text?(others)

  defp service_callers?(_callers), do: false

  defp service_caller?(%{"application" => application} = caller) when is_binary(application),
    do:
      Enum.all?(~w(asks deployed agreed holds), &is_boolean(caller[&1])) and
        caller["application_side"] in ["not_needed", "waiting", "agreed"]

  defp service_caller?(_caller), do: false

  # eh-os D-214: each capability whose exposure to an AI assistant, confirmation or guidance the
  # candidate changes there, while its promotion waits; nil once decided, to someone who does not
  # act there, and from an EHOS that does not give it.
  defp assistants?(nil), do: true
  defp assistants?(changes), do: is_list(changes) and Enum.all?(changes, &assistant_change?/1)

  defp assistant_change?(%{"from" => from, "to" => to} = change),
    do:
      Enum.all?(~w(capability kind label), &is_binary(change[&1])) and assistant_side?(from) and
        assistant_side?(to)

  defp assistant_change?(_change), do: false

  defp assistant_side?(%{"exposure" => exposure} = side) when is_binary(exposure),
    do:
      side["confirm"] in [nil, true, false] and nil_or_text?(side["guidance"]) and
        nil_or_text?(side["opened_by"])

  defp assistant_side?(_side), do: false

  defp services_hosts?(services),
    do: is_list(services) and Enum.all?(services, &service_hosts?/1)

  defp service_hosts?(%{"service" => service, "hosts" => hosts}),
    do: is_binary(service) and texts?(hosts)

  defp service_hosts?(_service), do: false

  # What the authority changes is given with production's side, and both or neither.
  defp side?(%{"diff" => nil, "described" => nil}), do: true
  defp side?(review), do: Review.changes?(review)

  defp kept(review) do
    review
    |> Map.take(@review)
    |> Map.update!("promotion", &kept_promotion/1)
    |> Map.update!("register", &Map.take(&1, ~w(needed held)))
    |> keep_if("source", &Source.kept/1)
    |> keep_if("compare", &(&1 && Map.take(&1, ~w(url missing))))
    |> keep_if(
      "changes",
      &(&1 && Enum.map(&1, fn change -> Map.take(change, ~w(commit title)) end))
    )
    |> keep_if("callers", &(&1 && Map.take(&1, ~w(adds named held changed))))
    |> keep_if(
      "service_callers",
      &(&1 &&
          %{
            "named" =>
              Enum.map(
                &1["named"],
                fn caller ->
                  Map.take(caller, ~w(application asks deployed agreed holds application_side))
                end
              ),
            "others" => &1["others"]
          })
    )
    |> keep_if(
      "services_hosts",
      &Enum.map(&1, fn service -> Map.take(service, ~w(service hosts)) end)
    )
    |> keep_if(
      "assistants",
      &(&1 &&
          Enum.map(&1, fn change ->
            change
            |> Map.take(~w(capability kind label from to))
            |> Map.update!("from", fn side -> Map.take(side, @assistant_side) end)
            |> Map.update!("to", fn side -> Map.take(side, @assistant_side) end)
          end))
    )
    |> keep_side()
  end

  defp keep_if(review, key, keep) when is_map_key(review, key),
    do: Map.update!(review, key, keep)

  defp keep_if(review, _key, _keep), do: review

  # `Review` does not hold `capabilities_opened`, a reason for the right to register.
  defp keep_side(%{"diff" => nil} = review), do: review

  defp keep_side(%{"diff" => diff} = review) do
    kept = Review.kept(review)
    opened = Map.take(diff, ["capabilities_opened"])
    Map.merge(review, %{kept | "diff" => Map.merge(kept["diff"], opened)})
  end

  @doc """
  The review as a person reads it: what the approval would promote, as an outcome
  (`Ehosctl.Output.outcome/2`), then what an approver must know before deciding, three points of
  it marked as warnings (`Ehosctl.Output.warning/2`): what EHOS did not or could not check, and a
  mail server of the installation that the candidate can reach; then the record and production's
  side as fields (`Ehosctl.Output.fields/1`), and what changes for recipients there
  (`Ehosctl.ExportReview.text/3`), or that production's side is not shown.
  """
  @spec text(t()) :: Output.text()
  def text(review) do
    promotion = review["promotion"]
    to = Refusal.shown(promotion["environment"])

    [
      [heading(promotion)],
      notices(review, promotion, to),
      [fields(review, promotion, to)],
      recipients(review, promotion, to),
      unseen(review, to)
    ]
    |> Enum.reject(&(&1 == []))
    |> Enum.intersperse([""])
    |> Enum.concat()
    |> Output.lines()
  end

  @doc """
  What a person who read `review` may decide now: refuse a promotion that waits, unless EHOS
  says they may not approve it, and approve it too, unless EHOS also says nobody can.
  """
  @spec decisions(t()) :: [:approve | :refuse]
  def decisions(%{"promotion" => %{"state" => "requested"}, "may_approve" => false}), do: []
  def decisions(%{"promotion" => %{"state" => "requested"}, "approvable" => false}), do: [:refuse]
  def decisions(%{"promotion" => %{"state" => "requested"}}), do: [:approve, :refuse]
  def decisions(_review), do: []

  defp heading(promotion),
    do:
      Output.outcome(
        :unchanged,
        "Promote #{short(promotion["image_digest"] || promotion["image"])} from " <>
          "#{Refusal.shown(promotion["candidate_environment"])} to " <>
          "#{Refusal.shown(promotion["environment"])}."
      )

  # The console's notices, each a paragraph with its items as lines below it, in the console's
  # order but for three: ehosctl puts `callers` and `service_callers` after the readers a
  # promotion breaks (`breaks`), as all are about other applications, and `services_hosts`,
  # which the console does not show yet, last.
  @notices ~w(not_verified breaks callers service_callers readers_said changed
              assistants_changed export_changed refusals candidate_gone requester_cannot_deploy
              self_approval self_approved authority_unchanged not_applied register_needed
              assistants_opened_earlier grants_changed mail_relay services_hosts)a

  defp notices(review, promotion, to) do
    @notices
    |> Enum.map(&notice(&1, review, promotion, to))
    |> Enum.reject(&is_nil/1)
    |> Enum.intersperse("")
  end

  # eh-os D-175: a utility service has no contract, so EHOS checks nothing of it by name.
  defp notice(:not_verified, %{"kind" => "service"}, %{"state" => "requested"} = promotion, _to),
    do:
      Output.warning(
        "EHOS does not check what a utility service does.",
        "The candidate ran in #{Refusal.shown(promotion["candidate_environment"])}. " <>
          "#{Refusal.shown(promotion["application"])} is a utility service: a program with no " <>
          "contract. If you approve, you confirm that the candidate does what the applications " <>
          "that call it need. EHOS does not check what these applications send " <>
          "#{Refusal.shown(promotion["application"])}, or what " <>
          "#{Refusal.shown(promotion["application"])} answers."
      )

  defp notice(:not_verified, _review, %{"state" => "requested"} = promotion, _to),
    do:
      Output.warning(
        "EHOS did not check that the candidate does what it must do.",
        "The candidate ran in #{Refusal.shown(promotion["candidate_environment"])}. EHOS did " <>
          "not check that its image serves the specifications that its manifest names. If you " <>
          "approve, you confirm that the candidate does what it must do. EHOS checks what " <>
          "other applications read from it by the names and versions that they subscribe to. " <>
          "EHOS does not check the fields that they use."
      )

  defp notice(:breaks, review, promotion, _to), do: breaks(review, promotion)

  defp notice(:callers, %{"callers" => %{} = callers}, promotion, to),
    do: callers(callers, promotion, to)

  defp notice(:service_callers, %{"service_callers" => %{} = callers}, promotion, to),
    do: service_callers(callers, Refusal.shown(promotion["application"]), to)

  defp notice(:readers_said, review, _promotion, _to),
    do:
      unchecked(
        "EHOS could not check these points about the applications that read from it:",
        Map.get(review, "readers_said", [])
      )

  defp notice(:changed, %{"changed" => true}, _promotion, to),
    do:
      "The current version in #{to} changed after the request. Nobody can approve this " <>
        "promotion now. Ask for the promotion again."

  # eh-os D-214: the assistant document in force there is no longer the one the request was bound
  # to, which refuses the approval.
  defp notice(:assistants_changed, %{"assistants_changed" => true}, promotion, to),
    do:
      "What #{Refusal.shown(promotion["application"])} opens to AI assistants in #{to} changed " <>
        "after the request. Nobody can approve this promotion now. Ask for the promotion again."

  # eh-os D-260: as for the assistant document, but the review still compares with the export
  # document that the request was bound to.
  defp notice(:export_changed, %{"ei_export" => %{"changed" => true}}, promotion, to),
    do:
      "The export document of #{Refusal.shown(promotion["application"])} in #{to} changed after " <>
        "the request. The changes for recipients below compare with the document at the " <>
        "request. Nobody can approve this promotion now. Ask for the promotion again."

  defp notice(:refusals, review, _promotion, to),
    do: listed("#{to} does not accept this candidate now, for these reasons:", review["refusals"])

  defp notice(:candidate_gone, %{"candidate_active" => false}, %{"state" => "requested"}, _to),
    do:
      "The candidate is no longer active. If a person tries to approve the promotion, EHOS " <>
        "withdraws it."

  defp notice(
         :requester_cannot_deploy,
         %{"requester_can_deploy" => false},
         %{"state" => "requested"},
         to
       ),
       do:
         "The person who asked for this promotion can no longer deploy in #{to}. EHOS records " <>
           "the deployment as theirs, so nobody can approve it. Ask for the promotion again."

  defp notice(
         :self_approval,
         %{"self" => true, "four_eyes" => true},
         %{"state" => "requested"},
         _to
       ),
       do:
         "You deployed this candidate or asked for its promotion. Four eyes is on, so another " <>
           "person must approve it."

  defp notice(:self_approved, _review, %{"state" => "approved", "self_approved" => true}, _to),
    do:
      "The person who deployed the candidate or asked for its promotion approved it. No " <>
        "second person approved it, because four eyes was off on this installation."

  defp notice(:authority_unchanged, %{"authority" => "unchanged"}, %{"state" => state}, to),
    do: authority_unchanged(state, to)

  defp notice(:not_applied, _review, %{"state" => state}, to)
       when state in ["refused", "withdrawn"],
       do:
         "This promotion was #{state}, so nothing changed in #{to}. The lists below show what " <>
           "an approval would have changed."

  defp notice(
         :register_needed,
         %{"register" => %{"needed" => true, "held" => false}} = review,
         _promotion,
         to
       ),
       do:
         "#{for_the_right(right_reasons(review))}, you also need the right to register the " <>
           "application in #{to}. Ask for the role ehos.registrar there."

  # eh-os D-214: what the candidate opens to an AI assistant that only an earlier deployment there
  # hides. The list of changes, against the newest deployment, does not show it opened.
  defp notice(
         :assistants_opened_earlier,
         %{"assistants_opened_earlier" => [_ | _] = capabilities},
         _promotion,
         to
       ),
       do:
         listed(
           "This promotion opens these capabilities to AI assistants. An earlier deployment in " <>
             "#{to} hides them. If the newer deployments fail, that deployment becomes " <>
             "current again. The list of changes compares with the newest deployment only, so it does " <>
             "not show them.",
           capabilities
         )

  # Told of a promotion that waits or put its version in force, not of one that changed nothing.
  defp notice(
         :grants_changed,
         %{"described" => %{"grants_changed" => [_ | _] = changes}},
         %{"state" => state},
         to
       )
       when state in ["requested", "approved"],
       do: Enum.join([grants_changed(state, to) | Enum.flat_map(changes, &regranted/1)], "\n")

  defp notice(:mail_relay, review, promotion, _to) do
    relays = review |> Map.get("mail_relay", []) |> Enum.map(&Refusal.shown/1)

    case Mail.relay_warning(relays, Refusal.shown(promotion["application"])) do
      nil -> nil
      {head, explanation} -> Output.warning(head, explanation)
    end
  end

  defp notice(:services_hosts, %{"services_hosts" => [_ | _] = services}, promotion, _to),
    do:
      Enum.join(
        [
          "The candidate starts to call utility services that send data to hosts outside the " <>
            "installation. What #{Refusal.shown(promotion["application"])} sends them can then " <>
            "reach these hosts:"
          | Enum.map(services, fn service ->
              "  - #{Refusal.shown(service["service"])}: " <>
                Enum.map_join(service["hosts"], ", ", &Refusal.shown/1)
            end)
        ],
        "\n"
      )

  defp notice(_notice, _review, _promotion, _to), do: nil

  # Each reason EHOS has to ask the approver for the right to register: another authority (eh-os
  # D-119), a capability opened to an assistant (D-214), and what recipients start to get (D-260):
  # personal data, or a value that a pseudonym hid from them. They can already have the same
  # personal data, from the read model whose place another one takes, so this says no "more".
  defp right_reasons(review) do
    for {true, reason} <- [
          {review["authority"] == "changed", "changes the authority of the application"},
          {match?([_ | _], review["diff"]["capabilities_opened"]),
           "opens capabilities to an AI assistant"},
          {match?(%{"widens" => true}, review["ei_export"]),
           "lets out personal data or values that a pseudonym hid"}
        ],
        do: reason
  end

  # A later EHOS may ask for the right for a reason that this ehosctl does not know.
  defp for_the_right([]), do: "To approve this promotion"
  defp for_the_right([reason]), do: "This promotion #{reason}. To approve it"

  defp for_the_right(reasons) do
    {last, others} = List.pop_at(reasons, -1)
    "This promotion #{Enum.join(others, ", ")}, and #{last}. To approve it"
  end

  # eh-os D-175: the callers of a utility service whose promotion adds a host, each named or
  # "an application you may not open" once, as EHOS names them.
  defp callers(%{"named" => [], "changed" => false}, _promotion, _to), do: nil

  defp callers(callers, promotion, to) do
    service = Refusal.shown(promotion["application"])

    (agreed(callers, promotion["state"], service, to) ++
       held(callers, promotion["state"]) ++ callers_changed(callers, service))
    |> Enum.join("\n")
  end

  defp agreed(%{"named" => []}, _state, _service, _to), do: []

  defp agreed(%{"named" => named, "adds" => adds}, state, service, to),
    do:
      [
        "This promotion adds hosts outside the installation. " <> agrees(state, service, to),
        "Applications:"
        | listed_lines(named)
      ] ++ ["Hosts that each application then reaches:" | listed_lines(adds)]

  # Who can approve is said only while it waits; EHOS still says it of a decided one.
  defp held(%{"named" => [_ | _], "held" => false}, "requested"),
    do: [
      "Only a person who can approve promotions of each of these applications can approve " <>
        "this promotion."
    ]

  defp held(_callers, _state), do: []

  defp callers_changed(%{"changed" => true}, service),
    do: [
      "The hosts that this promotion adds, or the applications that call #{service}, changed " <>
        "after the request. Nobody can approve this promotion now. Ask for the promotion again."
    ]

  defp callers_changed(_callers, _service), do: []

  # eh-os D-175: each application that asks to call the service there or is agreed to, with its
  # service agreement in the words of `ehosctl services list`, as the console lists them.
  defp service_callers(%{"named" => [], "others" => nil}, service, to),
    do: "No application asks to call #{service} in #{to} now."

  defp service_callers(%{"named" => named, "others" => others}, service, to),
    do:
      Enum.join(
        [
          "These applications ask to call #{service} in #{to} now, or have a service agreement " <>
            "for it:"
          | Enum.map(
              named,
              &"  - #{Refusal.shown(&1["application"])}: #{Agreements.service_state(&1)}"
            )
        ] ++ if(others, do: ["  - " <> Refusal.shown(others)], else: []),
        "\n"
      )

  defp listed_lines(items), do: Enum.map(items, &("  - " <> Refusal.shown(&1)))

  defp agrees("requested", service, to),
    do:
      "If you approve, you also agree for each application that calls #{service} in #{to}. " <>
        "What these applications send #{service} can then reach the hosts below."

  defp agrees("approved", service, to),
    do:
      "The approval also agreed for each application that called #{service} in #{to}. What " <>
        "these applications send #{service} can reach the hosts below."

  defp agrees(_state, service, to),
    do:
      "An approval would also have agreed for each application that called #{service} in " <>
        "#{to}."

  defp breaks(%{"breaks" => [_ | _] = broken} = review, promotion) do
    held =
      if review["breaks_held"],
        do: [],
        else: [
          "Only a person who can approve promotions of each application that it breaks can " <>
            "approve this promotion."
        ]

    Enum.join(
      [
        "The requester asked to break other applications on purpose. Reason: " <>
          Refusal.shown(promotion["break_reason"] || "none given")
        | Enum.map(broken, &("  - " <> Refusal.shown(&1)))
      ] ++ held,
      "\n"
    )
  end

  defp breaks(_review, _promotion), do: nil

  defp authority_unchanged("requested", to),
    do:
      "The candidate grants the same authority as the current version. An approval changes " <>
        "no one's authority in #{to}."

  defp authority_unchanged("approved", to),
    do:
      "The candidate granted the same authority as the version that was current at the time " <>
        "of the request. The approval changed no one's authority in #{to}."

  defp authority_unchanged(_state, _to), do: nil

  defp unchecked(_heading, []), do: nil

  defp unchecked(heading, items),
    do: Output.warning(heading, Enum.map_join(items, "\n", &("- " <> Refusal.shown(&1))))

  defp grants_changed("requested", to),
    do:
      "These capabilities change their kind or who can use them. This changes what people can " <>
        "do in #{to} through a role that holds them:"

  defp grants_changed("approved", to),
    do:
      "These capabilities changed their kind or who can use them. This changed what people can " <>
        "do in #{to} through a role that holds them:"

  # As the console says it: the label and kind before and after when either changed, and the
  # principals before and after when they changed.
  defp regranted(%{"name" => name, "from" => from, "to" => to}) do
    [
      "  - #{Refusal.shown(name)}: " <> relabelled(from, to)
      | if(from["principals"] == to["principals"],
          do: [],
          else: ["      used by #{principals(from)}, then by #{principals(to)}"]
        )
    ]
  end

  defp relabelled(from, to) do
    if {from["label"], from["kind"]} == {to["label"], to["kind"]},
      do: Refusal.named(to["label"]),
      else: "#{described(from)} becomes #{described(to)}"
  end

  defp described(%{"kind" => kind} = description) when is_binary(kind),
    do: "#{Refusal.named(description["label"])} (#{Refusal.shown(kind)})"

  defp described(description), do: Refusal.named(description["label"])

  defp principals(%{"principals" => [_ | _] = principals}),
    do: Enum.map_join(principals, ", ", &Refusal.shown/1)

  defp principals(_description), do: Output.none()

  defp listed(_heading, []), do: nil

  defp listed(heading, items),
    do: Enum.join([heading | Enum.map(items, &("  - " <> Refusal.shown(&1)))], "\n")

  defp fields(review, promotion, to),
    do: Output.fields([record(review, promotion) | production(review, promotion, to)])

  defp record(review, promotion) do
    source = Source.line(review["source"])

    Enum.filter(
      [
        {"Promotion", Refusal.shown(promotion["id"])},
        {"State", Refusal.shown(promotion["state"])},
        Map.get(review, "addresses", []) != [] &&
          {"Try it", Enum.map_join(review["addresses"], ", ", &Refusal.shown/1)},
        promotion["reason"] && {"Reason", Refusal.shown(promotion["reason"])},
        {"Image", Refusal.shown(promotion["image"])},
        {"Manifest", Refusal.shown(promotion["manifest_digest"])},
        source && {"Source", source},
        is_binary(review["build"]) && {"Build", Refusal.shown(review["build"])}
      ],
      &is_tuple/1
    )
  end

  defp unseen(%{"there" => false}, to),
    do: [
      "You do not deploy, register or approve in #{to}, so EHOS does not show its side: the " <>
        "current version, what the candidate changes there, and why it would be refused."
    ]

  defp unseen(_review, _to), do: []

  defp production(%{"there" => false}, _promotion, _to), do: []

  defp production(review, promotion, to),
    do: [
      {"In #{to}",
       Enum.filter(
         [
           {"Current version", Refusal.named(review["in_force"])},
           promotion["state"] != "requested" &&
             {"Version in #{to} at the request", Refusal.named(promotion["in_force_digest"])},
           code(review["compare"]),
           commits(review["compare"], review["changes"]),
           authority(review),
           assistants(review)
         ],
         &is_tuple/1
       )}
    ]

  # eh-os D-214: what the candidate changes for an AI assistant there, in the console's words. A
  # utility service opens nothing to an assistant, so the console says nothing of it.
  defp assistants(%{"kind" => "service"}), do: nil

  defp assistants(%{"assistants" => [_ | _] = changes}),
    do:
      {"What it changes for AI assistants",
       changes |> Enum.flat_map(&assistant_change/1) |> Enum.join("\n")}

  defp assistants(%{"assistants" => []}),
    do: {"What it changes for AI assistants", "It changes nothing for AI assistants."}

  defp assistants(_review), do: nil

  defp assistant_change(%{"from" => from, "to" => to} = change) do
    [
      "- #{Refusal.shown(change["capability"])}, #{Refusal.shown(change["label"])}"
      | Enum.map(
          Enum.reject(
            [
              from["exposure"] != to["exposure"] &&
                "Exposure changes from #{Refusal.shown(from["exposure"])} to " <>
                  "#{Refusal.shown(to["exposure"])}.",
              confirm_said?(change) && confirm_said(to["confirm"]),
              opened_by_said(to["opened_by"]),
              from["guidance"] != to["guidance"] && "Guidance before: " <> guidance(from),
              from["guidance"] != to["guidance"] && "Guidance after: " <> guidance(to)
            ],
            &(&1 in [nil, false])
          ),
          &("  " <> &1)
        )
    ]
  end

  # A query sends nothing, so the person never confirms one; a hidden capability is never called.
  defp confirm_said?(%{"kind" => "query"}), do: false
  defp confirm_said?(%{"to" => %{"exposure" => "hidden"}}), do: false
  defp confirm_said?(%{"from" => from, "to" => to}), do: from["confirm"] != to["confirm"]

  defp confirm_said(true), do: "The person confirms each call before the assistant sends it."
  defp confirm_said(_false), do: "The assistant sends each call without a confirmation."

  defp opened_by_said("contract"), do: "The contract opens it."
  defp opened_by_said("domain"), do: "The domain opens it, as the default of its contracts."
  defp opened_by_said(_opened_by), do: nil

  defp guidance(%{"guidance" => nil}), do: Output.none()
  defp guidance(%{"guidance" => guidance}), do: Refusal.shown(guidance)

  # Not a field of the record: its lines start at the left edge, where a label of the application
  # fits in one row of a terminal (`Ehosctl.ExportReview`).
  defp recipients(%{"ei_export" => %{} = export}, promotion, to),
    do: [
      Owl.Data.tag("What it changes for recipients in #{to}", :bright),
      ExportReview.text(export, Refusal.shown(promotion["application"]), to)
    ]

  defp recipients(_review, _promotion, _to), do: []

  # eh-os D-146: what the candidate changes in production's code, or what is missing to compare
  # them, and the commits between as the candidate's pipeline stated them, never checked.
  defp code(nil), do: nil

  defp code(compare),
    do:
      {"Code changes",
       if(compare["url"], do: Refusal.shown(compare["url"]), else: missing(compare["missing"]))}

  defp commits(nil, _changes), do: nil
  defp commits(_compare, nil), do: nil

  defp commits(_compare, []),
    do: {"Commits stated by the pipeline", "The candidate runs the same commit as production."}

  defp commits(_compare, changes),
    do:
      {"Commits stated by the pipeline",
       Enum.map_join(changes, "\n", fn change ->
         String.trim_trailing(
           "#{change["commit"] |> String.slice(0, @shown) |> Refusal.shown()} " <>
             Refusal.shown(change["title"] || "")
         )
       end)}

  # The console's words for why EHOS gives no comparison (eh-os `PromotionsLive`).
  defp missing(["same_repository"]),
    do:
      "EHOS cannot compare the code. Production and the candidate come from different " <>
        "repositories."

  defp missing(["in_force_unknown" | candidate]) do
    "EHOS cannot compare the code. EHOS does not know which deployment production ran at the " <>
      "time of the request." <>
      if(candidate == [], do: "", else: " The candidate names no commit from the GitHub token.")
  end

  defp missing(missing) do
    parts =
      Enum.map(missing, fn
        "in_force" -> "the deployment in production"
        "candidate" -> "the candidate"
        other -> Refusal.shown(other)
      end)

    "EHOS cannot compare the code. #{String.capitalize(Enum.join(parts, " and "))} " <>
      "#{if length(parts) > 1, do: "name", else: "names"} no commit from the GitHub token."
  end

  defp authority(%{"diff" => nil}), do: nil

  # eh-os D-175: a utility service offers no capability or role; its authority is the hosts
  # outside the installation that it reaches.
  defp authority(%{"kind" => "service"} = review) do
    case Review.named(review) do
      [] -> {"What it changes", "It adds or removes no host outside the installation."}
      lines -> {"What it changes", Enum.join(lines, "\n")}
    end
  end

  defp authority(review) do
    case Review.lines(review) do
      [] ->
        {"What it changes in authority",
         "It changes the authority of no one: it grants what the current version grants."}

      lines ->
        {"What it changes in authority", Enum.join(lines, "\n")}
    end
  end

  defp short("sha256:" <> hex), do: Refusal.shown("sha256:" <> String.slice(hex, 0, @shown))
  defp short(other), do: Refusal.shown(other)

  defp texts?(list), do: is_list(list) and Enum.all?(list, &is_binary/1)
  defp nil_or_text?(value), do: is_nil(value) or is_binary(value)
end
