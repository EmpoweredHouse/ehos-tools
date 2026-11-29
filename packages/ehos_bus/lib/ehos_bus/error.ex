defmodule EhosBus.Error do
  @moduledoc """
  The bus proxy refused a request with a `4xx`: a new try gets the same answer (eh-os D-210).

  - `status`: the HTTP status;
  - `reason`: the proxy's `reason`, such as `"not_approved"` or `"not_granted"`, or `nil` when
    the answer had none;
  - `message`: what happened, with the proxy's own words for a person after it.

  It holds the proxy's answer and nothing of the request: no payload.
  """

  defexception [:status, :reason, :message]

  @type t :: %__MODULE__{status: pos_integer(), reason: String.t() | nil, message: String.t()}

  @doc "The error for the proxy's answer to `path`: its status, and the `error` of its body."
  @spec new(String.t(), pos_integer(), term()) :: t()
  def new(path, status, body) do
    {reason, said} = said(body)

    answer = Enum.join(Enum.reject([status, reason], &is_nil/1), " ")
    words = if said, do: ": " <> said, else: ""

    %__MODULE__{
      status: status,
      reason: reason,
      message: "the bus proxy refused #{path} with #{answer}#{words}"
    }
  end

  @doc """
  The proxy's `reason` and `message` in an answer's body, each `nil` when the body has none.

      iex> EhosBus.Error.said(%{"error" => %{"reason" => "busy", "message" => "a poll is served"}})
      {"busy", "a poll is served"}

      iex> EhosBus.Error.said("not JSON")
      {nil, nil}
  """
  @spec said(term()) :: {String.t() | nil, String.t() | nil}
  def said(%{"error" => %{} = error}),
    do: {string(error["reason"]), string(error["message"])}

  def said(_body), do: {nil, nil}

  defp string(value) when is_binary(value), do: value
  defp string(_value), do: nil
end
