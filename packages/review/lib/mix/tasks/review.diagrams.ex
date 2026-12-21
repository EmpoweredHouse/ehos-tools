defmodule Mix.Tasks.Review.Diagrams do
  @shortdoc "Generates ehos-tools' diagrams, or checks that they are current"

  @moduledoc """
  Writes each source in `docs/diagrams/` into `docs/img/`, light and dark, with
  `ehos_diagrams` (`Review.Diagrams`).

      $ mix review.diagrams          # writes the outputs, and removes those with no source
      $ mix review.diagrams --check  # fails if an output differs from its source, a source
                                     # breaks a rule, no page links an output, or a page holds
                                     # a Mermaid block

  Run it from `packages/review`. `DiagramsTest` runs the check in this package's `mix check`,
  and the `changelog` workflow on every pull request, since a page alone can break it.
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    {opts, _args} = OptionParser.parse!(args, strict: [check: :boolean])
    Mix.Task.run("compile")

    # The repository's root: two directories above this project's mix.exs.
    root = Path.expand("../..", Path.dirname(Mix.Project.project_file()))

    case Review.Diagrams.run(root, opts[:check] == true) do
      {:ok, message} -> Mix.shell().info(message)
      {:error, message} -> Mix.raise(message)
    end
  end
end
