defmodule Bench.Case do
  @moduledoc """
  One case of the benchmark: a change in this repository's history that a review read, named by
  its commits, never copied (T-33, "A judge for the method").

  A case `found` names a defect that a later commit of its pull request fixed: the review is
  expected to find it, and the judge decides whether it did. A case `clean` is a control, a change
  in which nothing was found later; its findings are counted and not scored. The defect and the
  criterion are for the judge alone: the procedure under test never sees them.
  """

  @enforce_keys [
    :name,
    :pull_request,
    :skill,
    :expect,
    :base,
    :head,
    :class,
    :file,
    :defect,
    :found_when
  ]
  defstruct @enforce_keys ++ [:fix]

  @typedoc "A case, `name` being its file's name without `.yaml`."
  @type t :: %__MODULE__{
          name: String.t(),
          pull_request: pos_integer(),
          skill: String.t(),
          expect: :found | :clean,
          base: String.t(),
          head: String.t(),
          fix: String.t() | nil,
          class: String.t(),
          file: String.t(),
          defect: String.t(),
          found_when: String.t()
        }

  @doc ~S"""
  Reads the case `name` from the text of its YAML file.

  Returns `{:error, message}` naming the case and the first key that is missing or of the wrong
  kind. A commit is named in full, 40 hexadecimal characters, so that no later object can take
  its abbreviation; a case `found` names its `fix` too.

      iex> Bench.Case.parse("x", "pull_request: 1\n")
      {:error, "case x: skill must be a name"}
  """
  @spec parse(String.t(), String.t()) :: {:ok, t()} | {:error, String.t()}
  def parse(name, text) do
    with {:ok, map} <- read(name, text),
         {:ok, pull_request} <- fetch(name, map, "pull_request", &positive?/1, "a number"),
         {:ok, skill} <- fetch(name, map, "skill", &name?/1, "a name"),
         {:ok, expect} <- expect(name, map),
         {:ok, base} <- fetch(name, map, "base", &commit?/1, "a full commit"),
         {:ok, head} <- fetch(name, map, "head", &commit?/1, "a full commit"),
         {:ok, fix} <- fix(name, map, expect),
         {:ok, class} <- fetch(name, map, "class", &text?/1, "text"),
         {:ok, file} <- fetch(name, map, "file", &text?/1, "a path"),
         {:ok, defect} <- fetch(name, map, "defect", &text?/1, "text"),
         {:ok, found_when} <- fetch(name, map, "found_when", &text?/1, "text") do
      {:ok,
       %__MODULE__{
         name: name,
         pull_request: pull_request,
         skill: skill,
         expect: expect,
         base: base,
         head: head,
         fix: fix,
         class: class,
         file: file,
         defect: defect,
         found_when: found_when
       }}
    end
  end

  defp read(name, text) do
    case YamlElixir.read_from_string(text) do
      {:ok, %{} = map} -> {:ok, map}
      _other -> {:error, "case #{name} is not a YAML map"}
    end
  end

  defp expect(name, map) do
    case Map.get(map, "expect") do
      "found" -> {:ok, :found}
      "clean" -> {:ok, :clean}
      _other -> {:error, "case #{name}: expect must be found or clean"}
    end
  end

  defp fix(name, map, :found), do: fetch(name, map, "fix", &commit?/1, "a full commit")
  defp fix(_name, _map, :clean), do: {:ok, nil}

  defp fetch(name, map, key, valid?, kind) do
    value = Map.get(map, key)

    if valid?.(value),
      do: {:ok, value},
      else: {:error, "case #{name}: #{key} must be #{kind}"}
  end

  defp positive?(value), do: is_integer(value) and value > 0

  defp name?(value), do: is_binary(value) and value =~ ~r/\A[a-z0-9][a-z0-9-]*\z/

  defp commit?(value), do: is_binary(value) and value =~ ~r/\A[0-9a-f]{40}\z/

  defp text?(value), do: is_binary(value) and String.trim(value) != ""
end
