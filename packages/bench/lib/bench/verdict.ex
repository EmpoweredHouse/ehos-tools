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
  object in it, since a model may wrap it in a fence or write a sentence around it.

      iex> Bench.Verdict.parse(:found, ~s(```json\n{"found": true, "finding": "x", "why": "y"}\n```))
      {:found, "x", "y"}

      iex> Bench.Verdict.parse(:clean, ~s(I count {"findings": 2}. A {note}.))
      {:findings, 2}
  """
  @spec parse(:found | :clean, String.t()) :: t()
  def parse(expect, text) do
    case object(text) do
      nil -> {:error, "the judge answered no JSON object"}
      object -> decide(expect, object)
    end
  end

  # Each `{` in turn, with each later `}`, the longest first: a JSON object holds its own braces,
  # and text after it may hold others. A judge's answer is a few hundred characters.
  defp object(text) do
    starts = for [{at, 1}] <- Regex.scan(~r/\{/, text, return: :index), do: at
    ends = for [{at, 1}] <- Regex.scan(~r/\}/, text, return: :index), do: at

    Enum.find_value(starts, fn start ->
      ends
      |> Enum.filter(&(&1 > start))
      |> Enum.reverse()
      |> Enum.find_value(&decode(binary_part(text, start, &1 - start + 1)))
    end)
  end

  defp decode(json) do
    case JSON.decode(json) do
      {:ok, %{} = object} -> object
      _other -> nil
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
