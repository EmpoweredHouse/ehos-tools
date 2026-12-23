defmodule Ehosctl.EnvParked do
  @moduledoc """
  `ehosctl env parked list | deliver | drop`: the messages parked in an environment, through
  EHOS's API (eh-os
  [`docs/environments-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/environments-api.md),
  "Messages an application did not take", D-216), as the console's environment page shows them.

  The server delivers a message to a durable consumer 10 times at most. If the application does
  not acknowledge it, the operator parks the message, so that the application takes the next
  ones. `list` names each parked message of the applications the person may see there, never its
  content. `deliver` asks the operator to deliver one again to that durable consumer alone, or
  each one of the consumer with `--all`; `drop` asks it to drop them, which cannot be undone, so
  it asks first unless `--yes`, and sends nothing where nobody can answer. The
  operator does a request on its next pass. Both need `ehos.application.deploy` on the
  application in the environment, and EHOS records each request.
  """

  alias Ehosctl.Api
  alias Ehosctl.Output
  alias Ehosctl.Refusal

  @doc "The declaration of `ehosctl env parked`, for `Ehosctl.Env`'s subcommands."
  @spec spec() :: keyword()
  def spec do
    env = [value_name: "ENVIRONMENT", required: true, help: "The environment, by its name."]

    consumer = [
      value_name: "CONSUMER",
      required: true,
      help: "The durable consumer that did not take the message, as `env parked list` names it."
    ]

    which = [
      options: [
        sequence: [
          long: "--sequence",
          value_name: "N",
          parser: :integer,
          help: "The number of the parked message, as `env parked list` gives it."
        ]
      ],
      flags:
        [all: [long: "--all", help: "Each parked message of the durable consumer."]] ++
          Output.json_flag()
    ]

    [
      name: "parked",
      about:
        "List the messages that an application did not take after 10 deliveries, and deliver " <>
          "them again or drop them (D-216).",
      subcommands: [
        list: [
          name: "list",
          about: "List the parked messages of the applications that you can see there.",
          args: [environment: env],
          flags: Output.json_flag()
        ],
        deliver:
          [
            name: "deliver",
            about:
              "Ask the operator to deliver a parked message again to its durable consumer alone.",
            args: [environment: env, consumer: consumer]
          ] ++ which,
        drop: [
          name: "drop",
          about: "Ask the operator to drop a parked message. You cannot undo this.",
          args: [environment: env, consumer: consumer],
          options: which[:options],
          flags:
            [
              all: [long: "--all", help: "Each parked message of the durable consumer."],
              yes: [long: "--yes", help: "Drop without a question."]
            ] ++ Output.json_flag()
        ]
      ]
    ]
  end

  @doc """
  Runs `ehosctl env parked <action>`, as `c:Ehosctl.Command.call/3` runs a command; the names are
  checked by `Ehosctl.Env`.
  """
  @spec call(atom(), Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call(:list, parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)
    path = "/api/v1/environments/" <> Api.segment(parsed.args.environment)

    with {:ok, %{"environment" => %{"name" => name} = env}} <- Api.read(installation, path, opts),
         true <- name == parsed.args.environment || Api.unexpected(installation),
         true <- readable?(env) || Api.unexpected(installation) do
      parked = env["events_parked"] && only_parked(env["events_parked"])
      {:ok, %{text: shown(name, parked), json: %{environment: name, events_parked: parked}}}
    else
      {:ok, _body} -> Api.unexpected(installation)
      error -> error
    end
  end

  def call(action, parsed, opts) when action in [:deliver, :drop] do
    with {:ok, sequence} <- which(parsed),
         :ok <- confirmed(action, parsed, sequence) do
      write(action, parsed, sequence, opts)
    end
  end

  # A drop cannot be undone, so it asks first, unless --yes; where nobody can answer, as in a job
  # or a pipe, it sends nothing.
  defp confirmed(:deliver, _parsed, _sequence), do: :ok
  defp confirmed(:drop, %{flags: %{yes: true}}, _sequence), do: :ok

  defp confirmed(:drop, parsed, sequence) do
    %{environment: env, consumer: consumer} = parsed.args

    which =
      if sequence,
        do: "message #{sequence}",
        else: "each parked message"

    question =
      "Drop #{which} of #{Refusal.shown(consumer)} in #{Refusal.shown(env)}? The application " <>
        "does not get it. You cannot undo this."

    case Ehosctl.Terminal.confirm_at_terminal(question) do
      true ->
        :ok

      false ->
        {:error, :invalid, "You did not confirm, so nothing was dropped."}

      nil ->
        {:error, :invalid,
         "Nothing was dropped: ehosctl asks before it drops a parked message, and nobody can " <>
           "answer here. Answer on a terminal, or give --yes."}
    end
  end

  # One message, or each one of the consumer, said on purpose: never each one by mistake.
  defp which(%{options: %{sequence: nil}, flags: %{all: true}}), do: {:ok, nil}

  defp which(%{options: %{sequence: sequence}, flags: %{all: false}})
       when is_integer(sequence) and sequence > 0,
       do: {:ok, sequence}

  defp which(_parsed),
    do:
      {:error, :invalid,
       "Say which messages: --sequence N for one, as `env parked list` gives it, or --all."}

  defp write(action, parsed, sequence, opts) do
    %{environment: env, consumer: consumer} = parsed.args
    body = %{action: Atom.to_string(action), consumer: consumer, sequence: sequence}

    Api.write(
      opts,
      {:post, "/api/v1/environments/#{Api.segment(env)}/parked", body},
      [
        status: 202,
        key: "request",
        valid?: &requested?(&1, body),
        only: &Map.take(&1, ~w(id action consumer sequence)),
        look: "ehosctl env parked list #{EhosPlatform.Shell.word(env)}"
      ],
      fn _request ->
        Output.lines([
          Output.outcome(:done, done(action, sequence, consumer)),
          "  The operator does it on its next pass."
        ])
      end
    )
  end

  defp requested?(%{"id" => id} = request, body),
    do:
      is_binary(id) and request["action"] == body.action and request["consumer"] == body.consumer and
        request["sequence"] == body.sequence

  defp requested?(_request, _body), do: false

  defp done(:deliver, nil, consumer),
    do: "Asked to deliver each parked message of #{Refusal.shown(consumer)} again."

  defp done(:deliver, sequence, consumer),
    do: "Asked to deliver message #{sequence} of #{Refusal.shown(consumer)} again."

  defp done(:drop, nil, consumer),
    do: "Asked to drop each parked message of #{Refusal.shown(consumer)}."

  defp done(:drop, sequence, consumer),
    do: "Asked to drop message #{sequence} of #{Refusal.shown(consumer)}."

  @message_keys ~w(sequence consumer application event engine_consumer id published_at parked_at deliveries reason)

  # `events_parked` is null when EHOS cannot read the environment's status.
  defp readable?(%{"events_parked" => nil}), do: true
  defp readable?(%{"events_parked" => parked}), do: parked?(parked)
  defp readable?(_env), do: false

  defp parked?(%{
         "count" => count,
         "full" => full,
         "unseen" => unseen,
         "messages" => messages,
         "lost" => lost,
         "requested" => requested
       })
       when is_boolean(full) and is_list(messages) and is_list(lost) and is_list(requested),
       do:
         counted?(count) and counted?(unseen) and Enum.all?(messages, &message?/1) and
           Enum.all?(lost, &lost?/1) and Enum.all?(requested, &request?/1)

  defp parked?(_parked), do: false

  defp counted?(count), do: is_integer(count) and count >= 0

  defp message?(%{"sequence" => sequence} = message) when is_integer(sequence) and sequence > 0,
    do: lost?(message)

  defp message?(_message), do: false

  # A time is text, which `Output.date/1` shows as it is when it is not one.
  defp lost?(%{} = message), do: is_nil(message["parked_at"]) or is_binary(message["parked_at"])
  defp lost?(_message), do: false

  defp request?(%{"sequence" => sequence}), do: is_nil(sequence) or is_integer(sequence)
  defp request?(request), do: is_map(request)

  defp only_parked(parked) do
    %{
      "count" => parked["count"],
      "full" => parked["full"],
      "unseen" => parked["unseen"],
      "messages" => Enum.map(parked["messages"], &Map.take(&1, @message_keys)),
      "lost" => Enum.map(parked["lost"], &Map.take(&1, @message_keys)),
      "requested" => Enum.map(parked["requested"], &Map.take(&1, ~w(id action consumer sequence)))
    }
  end

  defp shown(name, nil),
    do:
      Output.outcome(
        :warning,
        "EHOS could not read the messages parked in #{Refusal.shown(name)}.",
        "Try again later."
      )

  defp shown(name, parked) do
    Output.lines(
      [
        Output.fields([
          [
            {"Environment", Refusal.shown(name)},
            {"Parked", "#{counted(parked["count"])}, of all applications there"}
          ]
        ]),
        parked["full"] &&
          Output.warning(
            "The store of parked messages is full.",
            "The operator parks no more messages until a person delivers again or drops some."
          ),
        parked["unseen"] > 0 &&
          Output.warning(
            "The operator did not see #{counted(parked["unseen"])} in time to park them.",
            "Reset the relay of each publisher, so that it publishes its log again."
          ),
        "",
        messages(parked["messages"]),
        requested(parked["requested"]),
        lost(parked["lost"])
      ]
      |> Enum.reject(&(&1 in [false, nil]))
    )
  end

  defp messages([]),
    do: Output.outcome(:unchanged, "No parked messages of the applications that you can see.")

  defp messages(messages) do
    messages
    |> Enum.map(
      &%{
        "SEQUENCE" => Integer.to_string(&1["sequence"]),
        "APPLICATION" => Refusal.named(&1["application"]),
        "EVENT" => Refusal.named(&1["event"]),
        "CONSUMER" => Refusal.named(&1["consumer"]),
        "ID" => Refusal.named(&1["id"]),
        "PARKED" => Output.date(&1["parked_at"])
      }
    )
    |> Output.table(~w(SEQUENCE APPLICATION EVENT CONSUMER ID PARKED))
  end

  defp requested([]), do: nil

  defp requested(requested),
    do:
      Output.lines([
        "",
        "Requests that the operator has not done yet:",
        requested
        |> Enum.map(
          &%{
            "ACTION" => Refusal.named(&1["action"]),
            "CONSUMER" => Refusal.named(&1["consumer"]),
            "SEQUENCE" => sequence_cell(&1["sequence"])
          }
        )
        |> Output.table(~w(ACTION CONSUMER SEQUENCE))
      ])

  defp sequence_cell(sequence) when is_integer(sequence), do: Integer.to_string(sequence)
  defp sequence_cell(nil), do: "each one"

  defp counted(1), do: "1 message"
  defp counted(count), do: "#{count} messages"

  defp lost([]), do: nil

  defp lost(lost),
    do:
      Output.lines([
        "",
        "Lost: the stream dropped these messages before the operator could park them. " <>
          "Reset the relay of the publisher, so that it publishes its log again.",
        lost
        |> Enum.map(
          &%{
            "APPLICATION" => Refusal.named(&1["application"]),
            "EVENT" => Refusal.named(&1["event"]),
            "FOUND" => Output.date(&1["parked_at"])
          }
        )
        |> Output.table(~w(APPLICATION EVENT FOUND))
      ])
end
