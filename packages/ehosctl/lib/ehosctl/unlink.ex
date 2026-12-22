defmodule Ehosctl.Unlink do
  @moduledoc """
  `ehosctl unlink`: removes the link of the repository of the current directory to an installation
  (T-56, `Ehosctl.Link`). Commands in the project then use the current installation again. It
  reads and writes `Ehosctl.Config` and nothing else, so it is on the local plane.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Config
  alias Ehosctl.Output

  @impl Ehosctl.Command
  def name, do: :unlink

  @impl Ehosctl.Command
  def plane, do: :local

  @impl Ehosctl.Command
  def group, do: :sign_in

  @impl Ehosctl.Command
  def summary, do: "Remove the link of this project to an installation."

  @impl Ehosctl.Command
  def spec do
    [
      about:
        "Remove the link of the project of this directory to an installation. Commands in the " <>
          "project then use the current installation. The installation and its sign-in stay.",
      flags: Output.json_flag()
    ]
  end

  @doc """
  Removes the link of the repository `Ehosctl.Here` reads from the configuration in
  `opts[:config_dir]`, through `Ehosctl.Config.update/2`. A project with no link is left as it is.
  """
  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], _parsed, opts) do
    dir = Keyword.get_lazy(opts, :config_dir, &Config.dir/0)

    with {:ok, project} <- Ehosctl.Link.project(Ehosctl.Here.current().here()),
         {:ok, config} <- Config.read(dir) do
      unlinked(Config.linked(config, project), project, dir)
    end
  end

  # With no link, nothing is written, so a directory that holds no configuration stays without one.
  defp unlinked(nil, project, _dir) do
    {:ok,
     %{
       text: text(nil, project),
       json: %{project: project, removed: nil}
     }}
  end

  defp unlinked(_linked, project, dir) do
    with {:ok, read, _written} <- Config.update(dir, &{:ok, Config.unlink(&1, project)}) do
      removed = Config.linked(read, project)

      {:ok,
       %{
         text: text(removed, project),
         json: %{project: project, removed: removed}
       }}
    end
  end

  # What the lock found: another command may have removed the link since the first read.
  defp text(nil, project),
    do:
      Output.outcome(
        :unchanged,
        "The project #{project} has no link to an installation.",
        "ehosctl changed nothing."
      )

  defp text(removed, project),
    do:
      Output.outcome(
        :done,
        "The project #{project} is no longer linked to the installation #{removed}.",
        "Commands in this project use the current installation."
      )
end
