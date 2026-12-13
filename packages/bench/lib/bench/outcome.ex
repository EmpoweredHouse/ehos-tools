defmodule Bench.Outcome do
  @moduledoc """
  What one call of `claude -p --output-format json` answered and cost: its final text, its cost in
  US dollars at list price, its time (which `Bench` replaces with the time it measured), the tokens of every model it used, its subagents'
  included, and the tool calls its permissions refused, which show a review that could not read
  what it needed.
  """

  @enforce_keys [:text, :cost_usd, :duration_ms, :tokens, :refused, :error]
  defstruct @enforce_keys

  @typedoc "One call's answer and cost; `error` says why it gave no usable answer, or is `nil`."
  @type t :: %__MODULE__{
          text: String.t(),
          cost_usd: number(),
          duration_ms: non_neg_integer(),
          tokens: non_neg_integer(),
          refused: [String.t()],
          error: String.t() | nil
        }

  @doc ~S"""
  Reads the JSON `claude -p --output-format json` prints.

  A call that ended in an error still cost what it cost, so it is an outcome with `error` set:
  `claude` said so (`is_error`), or it printed no JSON object, which costs nothing known.

      iex> Bench.Outcome.parse(~s({"result": "OK", "total_cost_usd": 0.5, "duration_ms": 900,
      ...>   "is_error": false, "modelUsage": {"m": {"inputTokens": 2, "outputTokens": 4,
      ...>   "cacheReadInputTokens": 10, "cacheCreationInputTokens": 20}}}))
      %Bench.Outcome{text: "OK", cost_usd: 0.5, duration_ms: 900, tokens: 36, refused: [], error: nil}
  """
  @spec parse(String.t()) :: t()
  def parse(json) do
    case JSON.decode(json) do
      {:ok, %{} = answer} -> from(answer)
      _other -> failed("claude printed no JSON object")
    end
  end

  @doc "An outcome that cost nothing known, for a call that failed before it answered."
  @spec failed(String.t()) :: t()
  def failed(error),
    do: %__MODULE__{
      text: "",
      cost_usd: 0,
      duration_ms: 0,
      tokens: 0,
      refused: [],
      error: error
    }

  defp from(answer) do
    %__MODULE__{
      text: string(answer["result"]),
      cost_usd: number(answer["total_cost_usd"]),
      duration_ms: number(answer["duration_ms"]),
      tokens: tokens(answer["modelUsage"]),
      refused: refused(answer["permission_denials"]),
      error: error(answer)
    }
  end

  defp error(%{"is_error" => false}), do: nil

  defp error(answer),
    do: "claude answered an error: #{string(answer["subtype"])} #{string(answer["api_error"])}"

  defp tokens(%{} = usage) do
    for {_model, %{} = counts} <- usage,
        key <-
          ~w(inputTokens outputTokens cacheReadInputTokens cacheCreationInputTokens),
        reduce: 0,
        do: (sum -> sum + number(counts[key]))
  end

  defp tokens(_other), do: 0

  # A refused call's tool, and its command where it has one, cut short: what was refused, for a
  # person, not the whole input.
  defp refused(denials) when is_list(denials) do
    for %{} = denial <- denials do
      input = if is_map(denial["tool_input"]), do: denial["tool_input"], else: %{}

      String.slice(
        String.trim("#{string(denial["tool_name"])} #{string(input["command"])}"),
        0,
        160
      )
    end
  end

  defp refused(_other), do: []

  defp string(value) when is_binary(value), do: value
  defp string(_value), do: ""

  defp number(value) when is_number(value), do: value
  defp number(_value), do: 0
end
