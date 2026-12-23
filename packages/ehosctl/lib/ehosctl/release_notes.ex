defmodule Ehosctl.ReleaseNotes do
  @moduledoc """
  Releases' notes as `ehosctl changelog` and `ehosctl upgrade` print them. Apart from both, since
  `upgrade` is on the platform plane and `changelog` reaches the sign-in code (eh-os D-87).
  """

  alias Ehosctl.GitHub
  alias Ehosctl.Output

  @doc """
  Releases of `component` with their notes, as `changelog` prints them and `upgrade` before its
  question: each under a line that names its version, its date and its page, its Markdown shown
  as a terminal shows it (`Ehosctl.Markdown`), its lines indented and dim on a terminal, so that
  they are not read as ehosctl's own (`Ehosctl.Output.tool_output/2`).
  """
  @spec framed(GitHub.component(), [{GitHub.release(), {:ok, String.t()} | GitHub.error()}]) ::
          Output.text()
  def framed(component, read) do
    read
    |> Enum.map(fn {release, notes} ->
      published = if release.published_at, do: ", #{Output.date(release.published_at)}"

      [
        "The notes of #{component} #{release.version}#{published}, at #{release.url}:"
        | framed_body(notes)
      ]
    end)
    |> Enum.intersperse("\n\n")
  end

  defp framed_body({:ok, notes}) do
    case String.trim(notes) do
      "" -> [" ", Output.none()]
      notes -> ["\n", Owl.Data.tag(indented(Ehosctl.Markdown.lines(notes)), :faint)]
    end
  end

  # ehosctl's own sentence: indented under the release, not dim as the notes are.
  defp framed_body({:error, _kind, message}),
    do: [
      "\n",
      ("ehosctl cannot read the notes of this release. " <> to_string(message))
      |> String.split("\n")
      |> indented()
    ]

  # The whole is tagged once by the caller, since notes may be 2 MiB and a tag for each line
  # costs its codes each time; `Ehosctl.Output.render/2` escapes each string in it.
  defp indented(lines),
    do: lines |> Enum.map(&if(&1 == "", do: "", else: ["  ", &1])) |> Enum.intersperse("\n")
end
