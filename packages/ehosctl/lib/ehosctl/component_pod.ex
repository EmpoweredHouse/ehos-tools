defmodule Ehosctl.ComponentPod do
  @moduledoc """
  The pods of a component of EHOS, `openbao` or `governance`, for `ehosctl server restore-keys`
  (T-66): which ones run, a program run in one, and the restart of the component's Deployment,
  after which only a new pod is asked. A pod reads its key when it starts, so an answer of a pod
  from before the restart says nothing of the key that was put back.
  """

  alias EhosPlatform.Install

  @namespace "ehos-system"
  @timeout "--request-timeout=10s"
  # `bin/ehos eval` starts a VM. As `EhosPlatform.Install` waits for one.
  @exec_timeout 120_000

  @typedoc "A pod whose container runs: its name, its uid, and whether it is ready."
  @type t :: %{name: String.t(), uid: String.t(), ready?: boolean()}

  @doc """
  The pods of `component` whose container of that name runs, and that do not end, and the uid of
  every pod that is there.
  """
  @spec all(Install.t(), String.t()) ::
          {:ok, %{running: [t()], uids: [String.t()]}} | {:error, String.t()}
  def all(target, component) do
    labels = "app.kubernetes.io/name=ehos,app.kubernetes.io/component=#{component}"

    with {output, 0} <-
           kubectl(target, [@timeout, "get", "pods", "-n", @namespace, "-l", labels, "-o", "json"]),
         [json] <- Regex.run(~r/^\{.*\}$/ms, output),
         {:ok, %{"items" => items}} when is_list(items) <- JSON.decode(json) do
      {:ok,
       %{
         running: Enum.flat_map(items, &running(&1, component)),
         uids: Enum.map(items, & &1["metadata"]["uid"])
       }}
    else
      _unread ->
        {:error,
         "ehosctl could not list the pods of #{component}. Make sure that the tunnel is open."}
    end
  end

  defp running(%{"metadata" => %{"deletionTimestamp" => _ends}}, _component), do: []

  defp running(%{"metadata" => %{"name" => name, "uid" => uid}} = pod, component) do
    for %{"name" => ^component, "state" => %{"running" => _since}} = status <-
          pod["status"]["containerStatuses"] || [],
        do: %{name: name, uid: uid, ready?: status["ready"] == true}
  end

  defp running(_other, _component), do: []

  @doc """
  Runs `command` in the container of `component` in the pod `name`: its output and its status, or
  `{:error, :timeout}` after 2 minutes, since the installation's Lease is held meanwhile.
  """
  @spec exec(Install.t(), String.t(), String.t(), [String.t()]) ::
          {String.t(), non_neg_integer()} | {:error, :not_found | :timeout}
  def exec(target, component, name, command) do
    args = ["exec", "-n", @namespace, name, "-c", component, "--" | command]
    target.runner.run_bounded("kubectl", Install.kubectl_args(target, args), @exec_timeout)
  end

  @doc "Restarts the Deployment of `component`. It does not wait for the new pod."
  @spec restart(Install.t(), String.t()) :: :ok | {:error, String.t()}
  def restart(target, component) do
    case kubectl(target, [
           @timeout,
           "rollout",
           "restart",
           "deployment/ehos-#{component}",
           "-n",
           @namespace
         ]) do
      {_output, 0} -> :ok
      _failed -> {:error, "ehosctl could not restart ehos-#{component}."}
    end
  end

  defp kubectl(target, args), do: target.runner.run("kubectl", Install.kubectl_args(target, args))
end
