defmodule Bench.Settings do
  @moduledoc """
  What a run of the benchmark may use, read from `settings.yaml` on the base branch: the procedure
  and the plugins it is looked for in, the model that reviews and the one that judges, the size of
  the sample, and the budget of a review and of the whole run (T-33, "A judge for the method").
  """

  @enforce_keys [
    :skill,
    :plugins,
    :model,
    :judge_model,
    :sample,
    :runs,
    :run_budget_usd,
    :run_timeout_minutes,
    :ceiling_usd
  ]
  defstruct @enforce_keys

  @typedoc "The settings of a run."
  @type t :: %__MODULE__{
          skill: String.t(),
          plugins: [String.t()],
          model: String.t(),
          judge_model: String.t(),
          sample: pos_integer(),
          runs: pos_integer(),
          run_budget_usd: number(),
          run_timeout_minutes: pos_integer(),
          ceiling_usd: number()
        }

  @doc ~S"""
  Reads the settings from the text of `settings.yaml`.

  Returns `{:error, message}` naming the first key that is missing or of the wrong kind, or when
  the text is not a YAML map.

      iex> Bench.Settings.parse("skill: pre-pr-review\n")
      {:error, "settings.yaml: plugins must be a list of plugin names"}
  """
  @spec parse(String.t()) :: {:ok, t()} | {:error, String.t()}
  def parse(text) do
    with {:ok, %{} = map} <- read(text),
         {:ok, skill} <- fetch(map, "skill", &name?/1, "a name"),
         {:ok, plugins} <- fetch(map, "plugins", &names?/1, "a list of plugin names"),
         {:ok, model} <- fetch(map, "model", &name?/1, "a model id"),
         {:ok, judge_model} <- fetch(map, "judge_model", &name?/1, "a model id"),
         {:ok, sample} <- fetch(map, "sample", &positive_integer?/1, "a positive integer"),
         {:ok, runs} <- fetch(map, "runs", &positive_integer?/1, "a positive integer"),
         {:ok, run_budget_usd} <- fetch(map, "run_budget_usd", &positive?/1, "a positive number"),
         {:ok, run_timeout_minutes} <-
           fetch(map, "run_timeout_minutes", &positive_integer?/1, "a positive integer"),
         {:ok, ceiling_usd} <- fetch(map, "ceiling_usd", &positive?/1, "a positive number") do
      {:ok,
       %__MODULE__{
         skill: skill,
         plugins: plugins,
         model: model,
         judge_model: judge_model,
         sample: sample,
         runs: runs,
         run_budget_usd: run_budget_usd,
         run_timeout_minutes: run_timeout_minutes,
         ceiling_usd: ceiling_usd
       }}
    end
  end

  defp read(text) do
    case YamlElixir.read_from_string(text) do
      {:ok, %{} = map} -> {:ok, map}
      _other -> {:error, "settings.yaml is not a YAML map"}
    end
  end

  defp fetch(map, key, valid?, kind) do
    value = Map.get(map, key)

    if valid?.(value),
      do: {:ok, value},
      else: {:error, "settings.yaml: #{key} must be #{kind}"}
  end

  defp name?(value), do: is_binary(value) and value =~ ~r/\A[a-z0-9][a-z0-9.-]*\z/

  defp names?(value), do: is_list(value) and value != [] and Enum.all?(value, &name?/1)

  defp positive_integer?(value), do: is_integer(value) and value > 0

  defp positive?(value), do: is_number(value) and value > 0
end
