defmodule Ehosctl.Here do
  @moduledoc """
  The repository and the application of the directory a command runs in, as a way out, so that a
  test says where it runs without a repository of its own (T-55). `Ehosctl.CLI` reads it once for
  a command that talks to an installation: the repository's link chooses the installation, and
  the application is the default of a required `--app`.
  """

  @typedoc """
  `project`, the key of the repository the directory is in (`Ehosctl.ProjectKey`), and
  `application`, the application the manifest of the directory, or of its repository's top
  directory, names (`Ehosctl.Project.application/1`); each `nil` when there is none.
  """
  @type t :: %{project: Ehosctl.ProjectKey.t() | nil, application: String.t() | nil}

  @doc "The repository and the application of the current directory."
  @callback here() :: t()

  @doc "Nothing: a directory in no repository, of no application."
  @spec nowhere() :: t()
  def nowhere, do: %{project: nil, application: nil}

  @impl_module Application.compile_env!(:ehosctl, [__MODULE__, :impl])

  @doc "The implementation the configuration chose."
  @spec current() :: module()
  def current, do: @impl_module
end

defmodule Ehosctl.HereImpl do
  @moduledoc """
  The `Ehosctl.Here` of this process: its current directory, read with git through
  `Ehosctl.Runner`. A directory that cannot be read is nowhere.
  """

  @behaviour Ehosctl.Here

  alias Ehosctl.Project
  alias Ehosctl.ProjectKey

  @impl true
  def here do
    case File.cwd() do
      {:ok, dir} -> at(dir)
      {:error, _reason} -> Ehosctl.Here.nowhere()
    end
  end

  @doc """
  The repository and the application of `dir`: the application of `dir` itself, else of the top
  directory of its worktree.
  """
  @spec at(Path.t()) :: Ehosctl.Here.t()
  def at(dir) do
    project =
      case ProjectKey.of(dir) do
        {:ok, key} -> key
        :none -> nil
      end

    top = ProjectKey.top(dir)

    %{
      project: project,
      application: Project.application(dir) || (top && Project.application(top))
    }
  end
end
