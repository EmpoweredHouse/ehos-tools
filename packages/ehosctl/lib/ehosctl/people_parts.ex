defmodule Ehosctl.PeopleParts do
  @moduledoc """
  The two parts of a people agreement, for the commands that give one and those that show one
  (`Ehosctl.Agreements`, `Ehosctl.TemplateEntries`, `ehosctl deploy --preview`): whose people an
  application lists, and whether it may check what they may do in it (eh-os
  [D-259](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0259-an-application-lists-the-whole-company-or-only-the-people-with-a-role-in-it-there-and-asks-what-they-may-do-each-as-far-as-a-people-manager-agrees.md)).

  EHOS's API writes them as `"list"`, `"company"` or `"application"`, and `"capabilities"`,
  `"check"` or null.
  """

  alias Ehosctl.Api
  alias Ehosctl.Refusal

  @fields ~w(list capabilities)

  # The route EHOS answers since it knows the parts, which the check it agrees to is asked at.
  @route "/api/v1/people/capability-checks"

  @doc "The options `--list` and `--capabilities`, for the declaration of a command that agrees."
  @spec options() :: keyword()
  def options do
    [
      list: [
        long: "--list",
        value_name: "LIST",
        help:
          "Whose people the application can list. application: only the people with a role in " <>
            "it. company: everyone in the company. Without it, an agreement that exists keeps its " <>
            "list, and a new one is for everyone in the company. In an environment where the " <>
            "deployment names its list in ehos.yaml, EHOS refuses a new one without it."
      ],
      capabilities: [
        long: "--capabilities",
        value_name: "CHECK",
        help:
          "check: the application can also check which of its capabilities people hold. Give it " <>
            "together with --list. Without it, the agreement that --list gives has no check."
      ]
    ]
  end

  @doc """
  The body of a request to agree, from the options a person gave: only the parts they named, and
  nil when they named none, which EHOS reads as an agreement that names no part.

      iex> Ehosctl.PeopleParts.body(%{list: "application", capabilities: nil})
      %{"list" => "application"}

      iex> Ehosctl.PeopleParts.body(%{list: nil, capabilities: nil})
      nil
  """
  @spec body(%{:list => term(), :capabilities => term(), optional(atom()) => term()}) ::
          map() | nil
  def body(%{list: list, capabilities: capabilities}) do
    named =
      for {key, value} <- [{"list", list}, {"capabilities", capabilities}],
          value,
          do: {key, value}

    if named == [], do: nil, else: Map.new(named)
  end

  @doc """
  Whether `body` may be sent: `:ok` when it names no part, or when the installation's EHOS knows
  the parts. An EHOS that does not reads no body here, and would agree to everyone in the company
  for a person who named less, so it is sent nothing and the person is told to have it upgraded.
  """
  @spec sendable(map() | nil, keyword()) :: :ok | Api.error()
  def sendable(nil, _opts), do: :ok

  def sendable(%{}, opts) do
    {_name, installation} = named = Keyword.fetch!(opts, :installation)

    case Api.describe(named, opts) do
      {:ok, :predates} ->
        unknown(installation, "an EHOS older than this ehosctl")

      {:ok, %{"routes" => routes} = described} ->
        if Api.route?(routes, "POST", @route),
          do: :ok,
          else: unknown(installation, "EHOS #{Api.running(described)}")

      error ->
        error
    end
  end

  defp unknown(installation, running),
    do:
      {:error, :failed,
       "#{Refusal.shown(installation["url"])} runs #{running}, which does not know --list and " <>
         "--capabilities: it would agree to everyone in the company. ehosctl sent no agreement. " <>
         "The operator upgrades EHOS to have them."}

  @doc "Whether `value` holds both parts, each as EHOS's API writes it."
  @spec parts?(term()) :: boolean()
  def parts?(%{"list" => list, "capabilities" => capabilities}),
    do: list in ["company", "application"] and capabilities in ["check", nil]

  def parts?(_value), do: false

  @doc "Whether `value` holds neither part, as an EHOS that does not know them answers."
  @spec none?(map()) :: boolean()
  def none?(value), do: not Enum.any?(@fields, &is_map_key(value, &1))

  @doc """
  Whether `answer` is an agreement to what `body` named: the parts it named and no other, or, when
  it named none, any parts, or none from an EHOS that does not know them.
  """
  @spec answers?(map(), map() | nil) :: boolean()
  def answers?(answer, nil), do: parts?(answer) or none?(answer)

  def answers?(answer, %{} = body),
    do:
      parts?(answer) and answer["list"] == body["list"] and
        answer["capabilities"] == body["capabilities"]

  @doc "The parts of `value` alone, nil for nil."
  @spec only(map() | nil) :: map() | nil
  def only(nil), do: nil
  def only(%{} = value), do: Map.take(value, @fields)

  @doc """
  What the parts let an application do, in the words of the console, after "can" or "asks to".

      iex> Ehosctl.PeopleParts.said(%{"list" => "application", "capabilities" => "check"})
      "list only the people with a role in it, and check which of its capabilities people hold"
  """
  @spec said(map()) :: String.t()
  def said(%{"list" => list, "capabilities" => nil}), do: "list " <> listed(list)

  def said(%{"list" => list, "capabilities" => "check"}),
    do: "list #{listed(list)}, and check which of its capabilities people hold"

  @doc """
  The parts in few words, for a cell of a table.

      iex> Ehosctl.PeopleParts.cell(%{"list" => "company", "capabilities" => "check"})
      "everyone in the company, with the check"
  """
  @spec cell(map()) :: String.t()
  def cell(%{"list" => list, "capabilities" => nil}), do: listed(list)
  def cell(%{"list" => list, "capabilities" => "check"}), do: listed(list) <> ", with the check"

  defp listed("company"), do: "everyone in the company"
  defp listed("application"), do: "only the people with a role in it"

  @doc """
  What a person who agrees to the shorter list tells the developers of the application, or nil: a
  request that names no list is for everyone, so EHOS refuses it under such an agreement.
  """
  @spec named_only(map()) :: String.t() | nil
  def named_only(%{"list" => "application"}),
    do: "EHOS gives this list only to a request that names it."

  def named_only(_parts), do: nil
end
