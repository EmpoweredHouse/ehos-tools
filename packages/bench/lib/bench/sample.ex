defmodule Bench.Sample do
  @moduledoc """
  The cases a run takes: `size` of them, one control among them when there is one and the size
  leaves room for a case beside it.

  The order is a hash of the seed and each case's name, so the same seed takes the same cases on
  any machine, and a reviewer who runs the benchmark again sees what the author saw.
  """

  @doc """
  Takes `size` cases for the seed: one control, when there is one and `size` is 2 or more, and
  the rest from the cases `found`. Fewer when there are fewer.

      iex> cases = for {name, expect} <- [a: :found, b: :found, c: :clean], do: %{name: name, expect: expect}
      iex> Bench.Sample.take(cases, 2, 7) |> Enum.map(& &1.expect) |> Enum.sort()
      [:clean, :found]
  """
  @spec take([%{name: term(), expect: :found | :clean}], pos_integer(), non_neg_integer()) ::
          [map()]
  def take(cases, size, seed) do
    {controls, found} = cases |> shuffle(seed) |> Enum.split_with(&(&1.expect == :clean))
    controls = if size >= 2, do: Enum.take(controls, 1), else: []
    Enum.take(found, size - length(controls)) ++ controls
  end

  @doc """
  The seed of a run on the base commit `commit`: its first 8 hexadecimal digits, as a number, so
  the same base takes the same sample.

      iex> Bench.Sample.seed("0000002a" <> String.duplicate("0", 32))
      42
  """
  @spec seed(String.t()) :: non_neg_integer()
  def seed(commit), do: commit |> binary_part(0, 8) |> String.to_integer(16)

  defp shuffle(cases, seed), do: Enum.sort_by(cases, &:erlang.phash2({seed, &1.name}))
end
