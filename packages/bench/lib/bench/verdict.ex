defmodule Bench.Verdict do
  @moduledoc """
  What the judge decided about one report: for a case `found`, whether it found the defect, with
  the words that did and why; for a control, how many findings of high or medium weight it kept.
  """

  @typedoc "A judge's decision, or why there is none."
  @type t ::
          {:found, finding :: String.t(), why :: String.t()}
          | {:missed, why :: String.t()}
          | {:findings, non_neg_integer()}
          | {:error, String.t()}

  @doc ~S"""
  Reads the judge's answer `text` for a case that `expect`s `:found` or is `:clean`: the first JSON
  object in it, since a model may wrap it in a fence.

      iex> Bench.Verdict.parse(:found, ~s(```json\n{"found": true, "finding": "x", "why": "y"}\n```))
      {:found, "x", "y"}

      iex> Bench.Verdict.parse(:clean, ~s({"findings": 2}))
      {:findings, 2}
  """
  @spec parse(:found | :clean, String.t()) :: t()
  def parse(expect, text) do
    with {:ok, object} <- object(text), do: decide(expect, object)
  end

  defp object(text) do
    with [json] <- Regex.run(~r/\{.*\}/s, text),
         {:ok, %{} = object} <- JSON.decode(json) do
      {:ok, object}
    else
      _other -> {:error, "the judge answered no JSON object"}
    end
  end

  defp decide(:found, %{"found" => true, "finding" => finding, "why" => why})
       when is_binary(finding) and is_binary(why),
       do: {:found, finding, why}

  defp decide(:found, %{"found" => false, "why" => why}) when is_binary(why), do: {:missed, why}

  defp decide(:clean, %{"findings" => count}) when is_integer(count) and count >= 0,
    do: {:findings, count}

  defp decide(_expect, _object), do: {:error, "the judge's answer has not the expected keys"}
end
