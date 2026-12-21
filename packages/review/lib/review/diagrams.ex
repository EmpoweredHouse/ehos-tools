defmodule Review.Diagrams do
  @moduledoc """
  ehos-tools' own diagrams: the sources in `docs/diagrams/`, written by `ehos_diagrams` into
  `docs/img/` in the colours and fonts of `ehos_design`, light and dark (eh-os D-107, T-21).

  ehos-tools has no Mix project at its root, and the generator reads sources only under the
  current directory, so this module is the host: it runs `EhosDiagrams.Generator` from the
  repository's root, with the `ehos_design` of `packages/ehos_design`, so a change to the design
  system shows in the diagrams in the pull request that makes it.
  """

  alias EhosDiagrams.Generator

  @doc """
  What `EhosDiagrams.Generator.run/3` reads: the directories, the vocabulary, the pages that must
  link every output and the documents that may hold no Mermaid block, relative to the root.
  """
  @spec config() :: Generator.config()
  def config,
    do: [
      sources: "docs/diagrams",
      out: "docs/img",
      vocabulary: vocabulary(),
      pages: ["README.md", "docs/**/*.md"],
      documents: ["README.md", "docs/**/*.md"],
      record: "eh-os D-107",
      generator: "mix review.diagrams"
    ]

  @doc """
  The words a diagram here may show. ehosctl and ehos_app have no words of their own and use
  eh-os's, whose glossary is in eh-os (`ehos-dev:voice`, "The words"): these are the ones the
  diagrams use, a word added with the diagram that first needs it.
  """
  @spec vocabulary() :: EhosDiagrams.vocabulary()
  def vocabulary,
    do: %{
      words: ["application", "application template"],
      alone: [{"template", ["application template", "environment template"]}],
      concepts: %{},
      badges: []
    }

  @doc """
  Writes the diagrams of the repository at `root`, or with `check?` only checks them:
  `EhosDiagrams.Generator.run/3`'s answer.
  """
  @spec run(Path.t(), boolean()) :: {:ok, String.t()} | {:error, String.t()}
  def run(root, check?) do
    File.cd!(root, fn ->
      Generator.run(config(), check?, EhosDiagrams.design("packages/ehos_design/priv"))
    end)
  end
end
