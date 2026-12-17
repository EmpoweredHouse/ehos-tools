defmodule Ehosctl.ClusterLease do
  @moduledoc """
  The installation's Lease in the cluster (T-58), as a way out (T-20): read, made and replaced
  through `EhosPlatform.InstallLease`, with the platform's options. A test mocks it;
  `Ehosctl.Case` gives every other test a Lease that is always free.
  """

  @doc "The Lease, or `nil` when there is none."
  @callback read(platform :: keyword()) ::
              {:ok, EhosPlatform.InstallLease.t() | nil}
              | {:error, EhosPlatform.Failure.message()}

  @doc "Makes the Lease: its version, or `:conflict` when one exists."
  @callback create(platform :: keyword(), EhosPlatform.InstallLease.spec()) ::
              {:ok, String.t()} | :conflict | {:error, EhosPlatform.Failure.message()}

  @doc "Writes the Lease at `version`: its new version, or `:conflict` when it changed since."
  @callback replace(
              platform :: keyword(),
              EhosPlatform.InstallLease.spec(),
              version :: String.t()
            ) ::
              {:ok, String.t()} | :conflict | {:error, EhosPlatform.Failure.message()}

  @impl_module Application.compile_env!(:ehosctl, [__MODULE__, :impl])

  @doc "The implementation the configuration chose."
  @spec current() :: module()
  def current, do: @impl_module
end

defmodule Ehosctl.ClusterLeaseImpl do
  @moduledoc "The `Ehosctl.ClusterLease` of the cluster, through `EhosPlatform.InstallLease`."

  @behaviour Ehosctl.ClusterLease

  @impl true
  defdelegate read(platform), to: EhosPlatform.InstallLease

  @impl true
  defdelegate create(platform, spec), to: EhosPlatform.InstallLease

  @impl true
  defdelegate replace(platform, spec, version), to: EhosPlatform.InstallLease
end
