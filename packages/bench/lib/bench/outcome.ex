defmodule Bench.Outcome do
  @moduledoc """
  What one call of `claude -p --output-format json` answered and cost: its final text, its cost in
  US dollars at list price, its time, and the tokens of every model it used, its subagents'
  included.
  """

  @enforce_keys [:text, :cost_usd, :duration_ms, :tokens, :error]
  defstruct @enforce_keys

  @typedoc "One call's answer and cost; `error` says why it gave no usable answer, or is `nil`."
  @type t :: %__MODULE__{
          text: String.t(),
          cost_usd: number(),
          duration_ms: non_neg_integer(),
          tokens: non_neg_integer(),
          error: String.t() | nil
        }

  @doc ~S"""
  Reads the JSON `claude -p --output-format json` prints.

  A call that ended in an error still cost what it cost, so it is an outcome with `error` set:
  `claude` said so (`is_error`), or it printed no JSON object, which costs nothing known.

      iex> Bench.Outcome.parse(~s({"result": "OK", "total_cost_usd": 0.5, "duration_ms": 900,
      ...>   "is_error": false, "modelUsage": {"m": {"inputTokens": 2, "outputTokens": 4,
      ...>   "cacheReadInputTokens": 10, "cacheCreationInputTokens": 20}}}))
      %Bench.Outcome{text: "OK", cost_usd: 0.5, duration_ms: 900, tokens: 36, error: nil}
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
    do: %__MODULE__{text: "", cost_usd: 0, duration_ms: 0, tokens: 0, error: error}

  defp from(answer) do
    %__MODULE__{
      text: string(answer["result"]),
      cost_usd: number(answer["total_cost_usd"]),
      duration_ms: number(answer["duration_ms"]),
      tokens: tokens(answer["modelUsage"]),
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

  defp string(value) when is_binary(value), do: value
  defp string(_value), do: ""

  defp number(value) when is_number(value), do: value
  defp number(_value), do: 0
end
