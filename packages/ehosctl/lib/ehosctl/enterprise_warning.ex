defmodule Ehosctl.EnterpriseWarning do
  @moduledoc """
  The warning before an installation's Enterprise license ends (eh-os D-247). EHOS sends it with
  each answer to a person's credential, as the header `ehos-enterprise-ends` with the UTC day of
  the end, from 30 days before it, or `ehos-enterprise-ended` with the day it ended, for 30 days
  after it. The header carries only the day, so the line names `ehosctl license show` for the
  features.

  `seen/2` keeps the header of each answer of EHOS's API that `Ehosctl.Api` reads, for the
  command's own process, by the installation's address; `Ehosctl.Notice` takes it after the
  command and says it, at most once a day for each installation, only to a terminal, and never
  under `--json` or in CI. An answer that a command reads in another process, as a task, is not kept: the next
  command says it.
  """

  @key __MODULE__

  @typedoc "What the header said: before the end or after it, and the day, in UTC."
  @type warning :: {:ends | :ended, Date.t()}

  @doc """
  Keeps the warning of `headers`, the headers of an answer from the installation at `url`, for
  this process: the last answer that carries one wins. A header that is not a day is left out.
  """
  @spec seen(String.t(), %{optional(String.t()) => String.t()}) :: :ok
  def seen(url, headers) do
    case warning(headers) do
      nil -> :ok
      warning -> keep(url, warning)
    end
  end

  defp warning(%{"ehos-enterprise-ends" => day}), do: dated(:ends, day)
  defp warning(%{"ehos-enterprise-ended" => day}), do: dated(:ended, day)
  defp warning(_headers), do: nil

  defp dated(kind, day) do
    case Date.from_iso8601(day) do
      {:ok, date} -> {kind, date}
      {:error, _reason} -> nil
    end
  end

  defp keep(url, warning) do
    _previous = Process.put(@key, Map.put(Process.get(@key, %{}), url, warning))
    :ok
  end

  @doc """
  The warning an answer from the installation at `url` carried in this process, or `nil`; it is
  then forgotten, so a later command in the same process says only what its own answers carried.
  """
  @spec take(String.t()) :: warning() | nil
  def take(url) do
    {warning, rest} = Map.pop(Process.get(@key, %{}), url)
    _previous = Process.put(@key, rest)
    warning
  end

  @doc """
  The line of `warning` for the installation `name`: its head and its explanation, which names
  the command that lists the features.
  """
  @spec line(String.t(), warning(), String.t()) :: {String.t(), String.t()}
  def line(name, {:ends, date}, show) do
    {"The Enterprise license of #{name} ends on #{day(date)}.",
     run(show, "for the Enterprise features that then add nothing new.")}
  end

  def line(name, {:ended, date}, show) do
    {"The Enterprise license of #{name} ended on #{day(date)}.",
     run(show, "for the Enterprise features that add nothing new now.")}
  end

  # The command as a person pastes it, or the sentence without it when it cannot be printed.
  defp run(show, rest),
    do:
      Ehosctl.Output.mentioned(
        ["Run ", {:command, show}, " " <> rest],
        "Show the license of the installation for the Enterprise features."
      )

  defp day(date), do: Calendar.strftime(date, "%-d %B %Y")
end
