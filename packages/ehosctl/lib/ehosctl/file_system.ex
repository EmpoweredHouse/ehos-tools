defmodule Ehosctl.FileSystem do
  @moduledoc """
  Renames on this computer's disk, as a way out, where a test must make one fail that no setup of
  the disk can. This is an exception to T-20, which keeps the file system a parameter.

  `ehosctl server import --force` moves the installation there aside, and puts it back with a
  rename in the same directory if the copy cannot be written. No permission refuses the second
  rename once the first worked: it fails most often when something took the name in between.
  `ehosctl server recovery-kit --force` moves the file there aside, and gives its name to the new
  one. A network disk can do such a rename and answer with an error. `Ehosctl.Case` gives every
  test the real disk.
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
