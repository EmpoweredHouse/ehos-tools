defmodule EhosPlatform.InstallLease do
  @moduledoc """
  The Lease of the installation, `ehosctl-install` in `ehos-system`, that a caller holds while it
  installs EHOS's chart, so that two installs from two computers never run at once (ehos-tools
  T-58). This module reads it and writes it through the kubeconfig `ehosctl server tunnel` wrote,
  each write a compare-and-set: `create/2` is refused when one exists, and `replace/3` when another
  wrote it since the version given. Who holds it, when it expired and how it is renewed are the
  caller's.

  Options as `EhosPlatform.Install.installed/1`'s. Each request waits 10 seconds at most.
  """

  alias EhosPlatform.Install
  alias EhosPlatform.TmpDir

  @namespace "ehos-system"
  @name "ehosctl-install"
  @request_timeout "--request-timeout=10s"

  @typedoc """
  The Lease as read: its holder (`nil` when free), the time it was last renewed and for how many
  seconds, and its version, which the next write names.
  """
  @type t :: %{
          holder: String.t() | nil,
          renewed: DateTime.t() | nil,
          duration: pos_integer() | nil,
          version: String.t()
        }

  @typedoc "What a Lease is written with: its holder, or `nil` to free it, the time and seconds."
  @type spec :: %{holder: String.t() | nil, renewed: DateTime.t(), duration: pos_integer()}

  @doc "Where the Lease is: its namespace and name."
  @spec place() :: String.t()
  def place, do: "#{@namespace}/#{@name}"

  @doc "The Lease, or `nil` when there is none."
  @spec read(keyword()) :: {:ok, t() | nil} | {:error, EhosPlatform.Failure.message()}
  def read(opts) do
    with {:ok, target} <- Install.lease_target(opts),
         {:ok, output} <-
           kubectl(target, [
             "get",
             "lease",
             @name,
             "-n",
             @namespace,
             "--ignore-not-found",
             "-o",
             "json"
           ]) do
      read_answer(output)
    end
  end

  @doc """
  Makes the Lease, after `ehos-system` when the cluster has none, as on a first install. Returns
  its version, or `:conflict` when a Lease exists.
  """
  @spec create(keyword(), spec()) ::
          {:ok, String.t()} | :conflict | {:error, EhosPlatform.Failure.message()}
  def create(opts, spec) do
    with {:ok, target} <- Install.lease_target(opts),
         :ok <- namespace(target) do
      written(target, "create", manifest(spec, nil))
    end
  end

  @doc """
  Writes the Lease as `spec` says, at `version`: taken, renewed, or freed with no holder. Returns
  its new version, or `:conflict` when it changed since `version` or is gone.
  """
  @spec replace(keyword(), spec(), String.t()) ::
          {:ok, String.t()} | :conflict | {:error, EhosPlatform.Failure.message()}
  def replace(opts, spec, version) do
    with {:ok, target} <- Install.lease_target(opts),
         do: written(target, "replace", manifest(spec, version))
  end

  defp namespace(target) do
    with {:ok, output} <-
           kubectl(target, ["get", "namespace", @namespace, "--ignore-not-found", "-o", "name"]),
         do: namespace_there(target, String.contains?(output, "namespace/#{@namespace}"))
  end

  defp namespace_there(_target, true), do: :ok

  defp namespace_there(target, false),
    do: target |> run(["create", "namespace", @namespace]) |> namespace_made()

  # Another install may make it at the same moment: that it exists is what counts.
  defp namespace_made({_output, 0}), do: :ok

  defp namespace_made({output, _status} = result),
    do: if(exists?(output), do: :ok, else: failure(result))

  defp written(target, verb, manifest) do
    TmpDir.with_tmp_dir("ehos-lease", fn dir ->
      path = Path.join(dir, "lease.json")
      :ok = File.write(path, Jason.encode!(manifest), [:exclusive])

      target
      |> run([verb, "-f", path, "-o", "jsonpath={.metadata.resourceVersion}"])
      |> written_answer()
    end)
  end

  # The runner merges stderr, so a warning can come before the version, on its line too.
  defp written_answer({output, 0}) do
    case Regex.run(~r/^\d+/m, output) do
      [version] -> {:ok, version}
      nil -> {:error, "kubectl wrote the Lease #{place()} without saying its version"}
    end
  end

  defp written_answer({output, _status} = result) do
    if conflict?(output) or exists?(output) or not_found?(output),
      do: :conflict,
      else: failure(result)
  end

  defp read_answer(output) do
    case object(output) do
      nil ->
        {:ok, nil}

      %{"kind" => "Lease", "metadata" => %{"resourceVersion" => version}} = lease ->
        spec = lease["spec"] || %{}

        {:ok,
         %{
           holder: spec["holderIdentity"],
           renewed: time(spec["renewTime"]),
           duration: spec["leaseDurationSeconds"],
           version: version
         }}

      _other ->
        {:error, "kubectl gave something other than the Lease #{place()}"}
    end
  end

  # The JSON object kubectl printed, after any warning; none for a Lease that is not there, and
  # `:unread` for output that is not one, answered as something other than the Lease.
  defp object(output) do
    with [json] <- Regex.run(~r/^\{.*\}$/ms, output),
         {:ok, object} <- Jason.decode(json) do
      object
    else
      nil -> nil
      {:error, _reason} -> :unread
    end
  end

  defp time(nil), do: nil

  defp time(text) do
    case DateTime.from_iso8601(text) do
      {:ok, time, _offset} -> time
      {:error, _reason} -> nil
    end
  end

  defp manifest(spec, version) do
    metadata =
      %{"name" => @name, "namespace" => @namespace}
      |> maybe_put("resourceVersion", version)

    %{
      "apiVersion" => "coordination.k8s.io/v1",
      "kind" => "Lease",
      "metadata" => metadata,
      "spec" =>
        %{"leaseDurationSeconds" => spec.duration, "renewTime" => micro_time(spec.renewed)}
        |> maybe_put("holderIdentity", spec.holder)
    }
  end

  # Kubernetes's MicroTime has exactly six digits of a second.
  defp micro_time(time) do
    {microseconds, _precision} = time.microsecond

    second =
      time |> DateTime.truncate(:second) |> DateTime.to_iso8601() |> String.trim_trailing("Z")

    second <> "." <> String.pad_leading(Integer.to_string(microseconds), 6, "0") <> "Z"
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp kubectl(target, args) do
    case run(target, args) do
      {output, 0} -> {:ok, output}
      result -> failure(result)
    end
  end

  defp run(target, args),
    do: target.runner.run("kubectl", Install.kubectl_args(target, [@request_timeout | args]))

  defp conflict?(output), do: output =~ "(Conflict)"
  defp exists?(output), do: output =~ "(AlreadyExists)"
  defp not_found?(output), do: output =~ "(NotFound)"

  defp failure({:error, :not_found}),
    do:
      {:error,
       "`kubectl` is not installed, or not at the version EHOS pins: `ehosctl doctor` says what is missing"}

  defp failure({output, status}),
    do: {:error, EhosPlatform.Failure.exited("kubectl", status, output)}
end
