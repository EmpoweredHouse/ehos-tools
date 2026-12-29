defmodule Ehosctl.FakeLease do
  @moduledoc """
  The installation's Lease as the cluster keeps it (T-58), for a test where two runs meet: a
  version each write moves, a `create` refused while one exists, and a `replace` refused at a
  stale version. `stub/0` makes it the answers of `Ehosctl.ClusterLeaseMock`.
  """

  @doc "Stubs `Ehosctl.ClusterLeaseMock` with a Lease that starts absent; returns where it is kept."
  @spec stub() :: pid()
  def stub do
    {:ok, agent} = Agent.start_link(fn -> nil end)

    Hammox.stub(Ehosctl.ClusterLeaseMock, :read, fn _platform ->
      {:ok, Agent.get(agent, & &1)}
    end)

    Hammox.stub(Ehosctl.ClusterLeaseMock, :create, fn _platform, spec ->
      Agent.get_and_update(agent, &created(&1, spec))
    end)

    Hammox.stub(Ehosctl.ClusterLeaseMock, :replace, fn _platform, spec, version ->
      Agent.get_and_update(agent, &replaced(&1, spec, version))
    end)

    agent
  end

  @doc "The Lease as it is now, or `nil`."
  @spec lease(pid()) :: EhosPlatform.InstallLease.t() | nil
  def lease(agent), do: Agent.get(agent, & &1)

  @doc "Gives the Lease to `holder`, as another run that found it expired does."
  @spec taken(pid(), String.t()) :: :ok
  def taken(agent, holder) do
    Agent.update(agent, fn lease ->
      {{:ok, _version}, next} = replaced(lease, %{lease | holder: holder}, lease.version)
      next
    end)
  end

  defp created(nil, spec), do: {{:ok, "1"}, written(spec, "1")}
  defp created(held, _spec), do: {:conflict, held}

  defp replaced(%{version: version}, spec, version) do
    next = Integer.to_string(String.to_integer(version) + 1)
    {{:ok, next}, written(spec, next)}
  end

  defp replaced(held, _spec, _version), do: {:conflict, held}

  defp written(spec, version),
    do: %{holder: spec.holder, renewed: spec.renewed, duration: spec.duration, version: version}
end
