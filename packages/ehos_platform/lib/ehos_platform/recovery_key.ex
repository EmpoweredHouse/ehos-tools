defmodule EhosPlatform.RecoveryKey do
  @moduledoc """
  The keys without which nobody restores an installation, as a recovery kit holds them
  (ehos-tools T-64): OpenBao's seal key, the key before it while OpenBao's Secret has one, and
  governance's key of second factors. `read/1` reads them from the Secrets that the running EHOS
  names, the chart's or the company's own, and `record/3` records in the cluster which keys the
  last kit holds.

  The record is the Secret `ehos-recovery-kit` in `ehos-system`. It holds no key. Its fields:

    * `written-at`: when the kit was written, in UTC, as ISO 8601 (`2026-12-28T10:00:00Z`);
    * `openbao-current-sha256`, `openbao-previous-sha256` and `second-factor-sha256`: the SHA-256
      of the bytes of each key, as 64 lowercase hexadecimal digits. The bytes are the Secret's value
      once Kubernetes' own Base64 is decoded, so `base64 -d | sha256sum` of the Secret's field
      gives the same. A kit with no previous key has no `openbao-previous-sha256`.

  A key in memory shows no bytes when it is inspected, and no error here repeats what `kubectl`
  printed when that can hold one. Options as `EhosPlatform.Install.installed/1`'s.
  """

  alias EhosPlatform.Failure
  alias EhosPlatform.Install
  alias EhosPlatform.TmpDir

  @namespace "ehos-system"
  @record "ehos-recovery-kit"
  @request_timeout "--request-timeout=10s"
  # Each key is 32 bytes, or their Base64.
  @max_bytes 4096
  @names ["openbao-current", "openbao-previous", "second-factor"]
  @guide "https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md"

  @derive {Inspect, except: [:bytes]}
  @enforce_keys [:name, :bytes]
  defstruct [:name, :id, :bytes]

  @typedoc """
  A key: its name, one of `names/0`; the id by which OpenBao knows it, `nil` for the key of second
  factors and for a previous key whose id the chart is not given; and its exact bytes.
  """
  @type t :: %__MODULE__{name: String.t(), id: String.t() | nil, bytes: binary()}

  @doc """
  The names a key can have.

      iex> EhosPlatform.RecoveryKey.names()
      ["openbao-current", "openbao-previous", "second-factor"]
  """
  @spec names() :: [String.t()]
  def names, do: @names

  @doc "The most bytes that a key may have."
  @spec max_bytes() :: pos_integer()
  def max_bytes, do: @max_bytes

  @doc "Where the record of the last kit is: its namespace and name."
  @spec record_place() :: String.t()
  def record_place, do: "#{@namespace}/#{@record}"

  @doc """
  The field of the record that holds the hash of the key `name`.

      iex> EhosPlatform.RecoveryKey.record_field("openbao-current")
      "openbao-current-sha256"
  """
  @spec record_field(String.t()) :: String.t()
  def record_field(name) when name in @names, do: name <> "-sha256"

  @doc """
  The hash of `key` as the record holds it.

      iex> EhosPlatform.RecoveryKey.sha256(%EhosPlatform.RecoveryKey{name: "second-factor", bytes: "abc"})
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  """
  @spec sha256(t()) :: String.t()
  def sha256(%__MODULE__{bytes: bytes}),
    do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  @doc """
  The keys the installation's cluster holds, in the order of `names/0`, from the Secrets that the
  deployed revision of EHOS names (`EhosPlatform.Install.recovery_key_secrets/1`). It never gives
  a part of them: a Secret or a field that is missing, empty or unreadable is an error that names
  it. The previous key is there when the Secret has one, and must be there when the chart names its
  id. One with no id can be left from a change of the key that ended, or be of one that has not:
  then the id of the current key can be the previous one's.
  """
  @spec read(keyword()) :: {:ok, [t()]} | {:error, Failure.message()}
  def read(opts) do
    with {:ok, named} <- Install.recovery_key_secrets(opts),
         {:ok, target} <- Install.lease_target(opts),
         {:ok, seal} <- secret(target, named.seal, :openbao),
         {:ok, current} <- key(seal, named.seal, "current", "openbao-current", named.current_id),
         {:ok, previous} <- previous(seal, named),
         {:ok, factors} <- secret(target, named.second_factor, :second_factor),
         {:ok, second_factor} <-
           key(factors, named.second_factor, "second-factor-key", "second-factor", nil),
         do: {:ok, [current | previous] ++ [second_factor]}
  end

  # With no id, the chart gives OpenBao no previous key, and an emptied field holds none.
  defp previous(seal, %{previous_id: nil} = named) do
    if seal["previous"] in [nil, ""],
      do: {:ok, []},
      else: previous_key(seal, named)
  end

  defp previous(seal, named), do: previous_key(seal, named)

  defp previous_key(seal, named) do
    with {:ok, key} <- key(seal, named.seal, "previous", "openbao-previous", named.previous_id),
         do: {:ok, [key]}
  end

  defp key(data, secret, field, name, id) do
    with encoded when is_binary(encoded) and encoded != "" <- data[field],
         {:ok, bytes} when byte_size(bytes) <= @max_bytes <- Base.decode64(encoded) do
      {:ok, %__MODULE__{name: name, id: id, bytes: bytes}}
    else
      _no_key ->
        {:error,
         "The Secret #{@namespace}/#{secret} has no key in its field `#{field}`. EHOS reads " <>
           "#{what(name)} from there. Put the key in that field first"}
    end
  end

  defp what("openbao-current"), do: "OpenBao's key"
  defp what("openbao-previous"), do: "OpenBao's previous key"
  defp what("second-factor"), do: "the key of second factors"

  defp secret(target, name, kind) do
    args = ["get", "secret", name, "-n", @namespace, "--ignore-not-found", "-o", "json"]

    case kubectl(target, args) do
      {output, 0} -> data(output, name, kind)
      result -> failure(result)
    end
  end

  # What kubectl printed can hold the key, so no answer repeats it.
  defp data(output, name, kind) do
    with [json] <- Regex.run(~r/^\{.*\}$/ms, output),
         {:ok, %{"kind" => "Secret"} = secret} <- Jason.decode(json) do
      {:ok, secret["data"] || %{}}
    else
      nil -> {:error, missing(name, kind)}
      _other -> {:error, "kubectl gave something other than the Secret #{@namespace}/#{name}"}
    end
  end

  # While OpenBao runs, its pod's file can be the last copy of its key.
  defp missing(name, :openbao),
    do:
      "The cluster has no Secret #{@namespace}/#{name}, which holds OpenBao's key. Do not " <>
        "restart OpenBao: its pod can hold the last copy of the key. Put the Secret back " <>
        "first, as the installation guide says: #{@guide}#backing-up-and-restoring-openbao"

  defp missing(name, :second_factor),
    do:
      "The cluster has no Secret #{@namespace}/#{name}, which holds the key of second factors. " <>
        "EHOS before 0.48.0 has no such key: upgrade EHOS first. In a later EHOS, put the " <>
        "Secret back first, as the installation guide says: " <>
        "#{@guide}#back-up-the-key-of-second-factors"

  @doc """
  Records in the cluster that a kit written at `written_at` holds `keys`: the Secret that the
  moduledoc describes, in place of the record of the kit before it. For a caller that has the
  whole kit: the record says that the company can restore these keys.
  """
  @spec record([t()], DateTime.t(), keyword()) :: :ok | {:error, Failure.message()}
  def record(keys, written_at, opts) do
    with {:ok, target} <- Install.lease_target(opts),
         do:
           TmpDir.with_tmp_dir(
             "ehos-recovery-kit",
             &applied(&1, target, manifest(keys, written_at))
           )
  end

  # Hashes and a time alone: no key is in the file.
  defp applied(dir, target, manifest) do
    path = Path.join(dir, "record.json")
    :ok = File.write(path, Jason.encode!(manifest), [:exclusive])

    # Server-side, with a manager of its own: a field that this record does not have, such as the
    # hash of a previous key, goes from the one before.
    args =
      ~w(apply --server-side --force-conflicts --field-manager=ehosctl-recovery-kit -f) ++ [path]

    case kubectl(target, args) do
      {_output, 0} -> :ok
      result -> failure(result)
    end
  end

  defp manifest(keys, written_at) do
    fields =
      Map.new(keys, &{record_field(&1.name), sha256(&1)})
      |> Map.put("written-at", DateTime.to_iso8601(written_at))

    %{
      "apiVersion" => "v1",
      "kind" => "Secret",
      "type" => "Opaque",
      "metadata" => %{"name" => @record, "namespace" => @namespace},
      "data" => Map.new(fields, fn {field, value} -> {field, Base.encode64(value)} end)
    }
  end

  defp kubectl(target, args),
    do: target.runner.run("kubectl", Install.kubectl_args(target, [@request_timeout | args]))

  defp failure({:error, :not_found}),
    do:
      {:error,
       "`kubectl` is not installed, or not at the version EHOS pins: `ehosctl doctor` says what is missing"}

  # An object in what a failed kubectl printed can be the Secret itself.
  defp failure({output, status}),
    do:
      {:error,
       Failure.exited("kubectl", status, if(String.contains?(output, "{"), do: "", else: output))}
end
