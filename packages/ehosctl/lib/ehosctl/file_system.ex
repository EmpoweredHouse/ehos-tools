defmodule Ehosctl.FileSystem do
  @moduledoc """
  Renames on this computer's disk, as a way out (T-20), where a test must make one fail that no
  setup of the disk can: `ehosctl server import --force` puts the installation it moved aside back
  by a rename in the directory it moved it from, which works whenever the move did. `Ehosctl.Case`
  gives every test the real disk.
  """

  @doc "Renames `source` to `destination`, as `File.rename/2` does."
  @callback rename(source :: Path.t(), destination :: Path.t()) :: :ok | {:error, File.posix()}

  @impl_module Application.compile_env!(:ehosctl, [__MODULE__, :impl])

  @doc "The implementation the configuration chose."
  @spec current() :: module()
  def current, do: @impl_module
end

defmodule Ehosctl.FileSystemImpl do
  @moduledoc "The `Ehosctl.FileSystem` of this computer."

  @behaviour Ehosctl.FileSystem

  @impl true
  # sobelow_skip ["Traversal.FileModule"]
  def rename(source, destination), do: File.rename(source, destination)
end
