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
  each one of the consumer with `--all`; `drop` asks it to drop them, which cannot be undone. The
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
        drop:
          [
            name: "drop",
            about: "Ask the operator to drop a parked message. You cannot undo this.",
            args: [environment: env, consumer: consumer]
          ] ++ which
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
         true <- parked?(env["events_parked"]) || Api.unexpected(installation) do
      parked = only_parked(env["events_parked"])
      {:ok, %{text: shown(name, parked), json: %{environment: name, events_parked: parked}}}
    else
      {:ok, _body} -> Api.unexpected(installation)
      error -> error
    end
  end

  def call(action, parsed, opts) when action in [:deliver, :drop] do
    with {:ok, sequence} <- which(parsed) do
      write(action, parsed, sequence, opts)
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

  defp parked?(%{"count" => count, "messages" => messages, "lost" => lost} = parked)
       when is_integer(count) and is_list(messages) and is_list(lost),
       do: Enum.all?(messages ++ lost, &is_map/1) and is_list(parked["requested"] || [])

  defp parked?(_parked), do: false

  defp only_parked(parked) do
    %{
      "count" => parked["count"],
      "full" => parked["full"] == true,
      "unseen" => parked["unseen"] || 0,
      "messages" => Enum.map(parked["messages"], &Map.take(&1, @message_keys)),
      "lost" => Enum.map(parked["lost"], &Map.take(&1, @message_keys)),
      "requested" =>
        Enum.map(parked["requested"] || [], &Map.take(&1, ~w(id action consumer sequence)))
    }
  end

  defp shown(name, parked) do
    Output.lines(
      [
        "#{Refusal.shown(name)}: #{parked["count"]} parked messages",
        parked["full"] &&
          Output.warning(
            "The store of parked messages is full.",
            "The operator parks no more messages until a person delivers again or drops some."
          ),
        messages(parked["messages"], parked["requested"]),
        lost(parked["lost"])
      ]
      |> Enum.filter(& &1)
    )
  end

  defp messages([], _requested), do: "No parked messages of the applications that you can see."

  defp messages(messages, requested) do
    messages
    |> Enum.map(
      &%{
        "SEQUENCE" => to_string(&1["sequence"]),
        "APPLICATION" => Refusal.shown(&1["application"]),
        "EVENT" => Refusal.shown(&1["event"]),
        "CONSUMER" => Refusal.shown(&1["consumer"]),
        "ID" => Refusal.named(&1["id"]),
        "PARKED" => Output.date(&1["parked_at"]),
        "REQUESTED" => requested_cell(&1, requested)
      }
    )
    |> Output.table(~w(SEQUENCE APPLICATION EVENT CONSUMER ID PARKED REQUESTED))
  end

  defp requested_cell(message, requested) do
    case Enum.find(
           requested,
           &(&1["consumer"] == message["consumer"] and
               &1["sequence"] in [nil, message["sequence"]])
         ) do
      %{"action" => action} -> Refusal.shown(action)
      nil -> ""
    end
  end

  defp lost([]), do: nil

  defp lost(lost),
    do:
      Output.lines([
        "Lost: the stream dropped these messages before the operator could park them. " <>
          "Reset the relay of the publisher, so that it publishes its log again.",
        lost
        |> Enum.map(
          &%{
            "APPLICATION" => Refusal.shown(&1["application"]),
            "EVENT" => Refusal.shown(&1["event"]),
            "FOUND" => Output.date(&1["parked_at"])
          }
        )
        |> Output.table(~w(APPLICATION EVENT FOUND))
      ])
end
