defmodule Ehosctl.ServerState do
  @moduledoc """
  Whether the state passphrase opens an installation's state, as `ehosctl server export` asks
  before it puts the passphrase in a copy (T-45): a way out, since it runs OpenTofu (T-20). The
  implementation is `EhosPlatform.Server.connect/1`'s, which reads the state with `tofu output`
  and needs no cloud credential; tests mock it.
  """

  @doc """
  Returns `:ok` when the state passphrase opens the state of the installation `name` and the state
  has a server, else why not. `parsed` and `opts` are what `Ehosctl.Server.platform_opts/3` takes.
  """
  @callback check(name :: String.t(), parsed :: %Optimus.ParseResult{}, opts :: keyword()) ::
              :ok | {:error, Ehosctl.Output.kind(), Ehosctl.Failure.message()}

  @impl_module Application.compile_env!(:ehosctl, [__MODULE__, :impl])

  @doc "The implementation the configuration chose."
  @spec current() :: module()
  def current, do: @impl_module
end

defmodule Ehosctl.ServerStateImpl do
  @moduledoc "The `Ehosctl.ServerState` that reads the state with OpenTofu."

  @behaviour Ehosctl.ServerState

  @impl true
  def check(name, parsed, opts) do
    with {:ok, platform_opts} <- Ehosctl.Server.platform_opts(name, parsed, opts),
         do: connected(EhosPlatform.Server.connect(platform_opts))
  end

  defp connected({:ok, _server, _address}), do: :ok

  defp connected({:error, message}),
    do: {:error, :failed, Ehosctl.PlatformReport.failure(message)}
end
