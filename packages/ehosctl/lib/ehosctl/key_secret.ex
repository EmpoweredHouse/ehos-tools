defmodule Ehosctl.KeySecret do
  @moduledoc """
  The Secrets of `ehos-system` that hold a key of the installation, for `ehosctl server
  restore-keys` (T-66): read, made, changed, and kept under another name before a key is replaced.

  A key goes to `kubectl` through `Ehosctl.NamedPipe` alone, never in an argument or a file. No
  error repeats what `kubectl` printed, since that can hold the key: it gives the reason that
  Kubernetes named, such as `Forbidden`. A change names the version of the Secret that was read,
  and a new Secret is made with `create`, so that neither replaces what another person wrote
  meanwhile.
  """

  alias Ehosctl.NamedPipe
  alias EhosPlatform.Install

  @namespace "ehos-system"
  @timeout "--request-timeout=10s"
  @manager "--field-manager=ehosctl-restore-keys"

  # What Helm looks for to take an object as its release's, and the chart's own labels.
  @owned %{
    "labels" => %{
      "app.kubernetes.io/managed-by" => "Helm",
      "app.kubernetes.io/name" => "ehos",
      "app.kubernetes.io/instance" => "ehos",
      "app.kubernetes.io/part-of" => "ehos"
    },
    "annotations" => %{
      "meta.helm.sh/release-name" => "ehos",
      "meta.helm.sh/release-namespace" => @namespace,
      "helm.sh/resource-policy" => "keep"
    }
  }

  @derive {Inspect, except: [:data]}
  @enforce_keys [:name, :version, :data]
  defstruct [:name, :version, :data]

  @typedoc "A Secret as read: its name, its `resourceVersion`, and the bytes of each field."
  @type t :: %__MODULE__{name: String.t(), version: String.t(), data: fields()}

  @typedoc "The bytes of each field of a Secret."
  @type fields :: %{String.t() => binary()}

  @doc "A Secret's place as a person reads it: `ehos-system/<name>`."
  @spec place(String.t()) :: String.t()
  def place(name), do: "#{@namespace}/#{name}"

  @doc "The Secret `name`, or `nil` when the cluster has none."
  @spec read(Install.t(), String.t()) :: {:ok, t() | nil} | {:error, String.t()}
  def read(target, name) do
    args = ["get", "secret", name, "-n", @namespace, "--ignore-not-found", "-o", "json"]

    case kubectl(target, args) do
      {output, 0} -> found(output, name)
      result -> {:error, "ehosctl could not read the Secret #{place(name)}#{why(result)}."}
    end
  end

  # kubectl can print a warning before the Secret, and prints nothing for one that is not there.
  defp found(output, name) do
    with [json] <- Regex.run(~r/^\{.*\}$/ms, output),
         {:ok, %{"kind" => "Secret", "metadata" => %{"resourceVersion" => version}} = secret} <-
           JSON.decode(json),
         {:ok, data} <- decoded(secret["data"] || %{}) do
      {:ok, %__MODULE__{name: name, version: version, data: data}}
    else
      nil -> {:ok, nil}
      _other -> {:error, "kubectl gave something other than the Secret #{place(name)}."}
    end
  end

  defp decoded(data) do
    decoded = Map.new(data, fn {field, value} -> {field, Base.decode64(value)} end)

    if Enum.any?(decoded, &match?({_field, :error}, &1)),
      do: :error,
      else: {:ok, Map.new(decoded, fn {field, {:ok, bytes}} -> {field, bytes} end)}
  end

  @doc """
  The name under which `fields`, the fields of the Secret `name`, are kept: one that their hash
  gives, so that two keys never share a name, and a second run keeps no second copy.

      iex> Ehosctl.KeySecret.kept_name("ehos-openbao-seal", %{"current" => "abc"})
      "ehos-openbao-seal-replaced-98cfd9304aea"
  """
  @spec kept_name(String.t(), fields()) :: String.t()
  def kept_name(name, fields),
    do: kept_name_of(name, Map.new(fields, fn {field, bytes} -> {field, sha256(bytes)} end))

  @doc "As `kept_name/2`, from the SHA-256 of each field (`sha256/1`)."
  @spec kept_name_of(String.t(), %{String.t() => String.t()}) :: String.t()
  def kept_name_of(name, hashes) do
    lines = hashes |> Enum.sort() |> Enum.map(fn {field, hash} -> [field, " ", hash, "\n"] end)
    "#{name}-replaced-#{lines |> sha256() |> binary_part(0, 12)}"
  end

  @doc "The SHA-256 of `bytes`, in lowercase hexadecimal digits."
  @spec sha256(iodata()) :: String.t()
  def sha256(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  @doc """
  Keeps `fields` in a Secret of their own (`kept_name/2`), and returns its name. A Secret of that
  name that holds the same is the copy that an earlier run kept. One that holds anything else is
  an error, and stays.
  """
  @spec keep(Install.t(), String.t(), fields()) :: {:ok, String.t()} | {:error, String.t()}
  def keep(target, name, fields) do
    kept = kept_name(name, fields)
    manifest = manifest(kept, fields, %{})

    case piped(target, ["create", @manager, "-f"], manifest) do
      {_output, 0} -> {:ok, kept}
      result -> kept_before(target, kept, hashes(fields), result)
    end
  end

  defp kept_before(target, kept, hashes, result) do
    if reason(result) == "AlreadyExists",
      do: with(:ok <- holds(target, kept, hashes), do: {:ok, kept}),
      else:
        {:error,
         "ehosctl could not keep the key that it replaces, in the Secret #{place(kept)}#{why(result)}."}
  end

  @doc "Checks that the Secret `kept` is there, and that its fields have these hashes and no others."
  @spec holds(Install.t(), String.t(), %{String.t() => String.t()}) :: :ok | {:error, String.t()}
  def holds(target, kept, hashes) do
    with {:ok, secret} <- read(target, kept) do
      if secret != nil and hashes(secret.data) == hashes,
        do: :ok,
        else:
          {:error,
           "The Secret #{place(kept)} does not hold the key that ehosctl has to keep there."}
    end
  end

  @doc "The SHA-256 of each field."
  @spec hashes(fields()) :: %{String.t() => String.t()}
  def hashes(fields), do: Map.new(fields, fn {field, bytes} -> {field, sha256(bytes)} end)

  @doc """
  Makes the Secret `name` of `component` with `fields`, with the labels and the annotations by which
  Helm owns the Secret that the chart makes. A Secret that is there by now stays, and is an error.
  """
  @spec create(Install.t(), String.t(), String.t(), fields()) :: :ok | {:error, String.t()}
  def create(target, name, component, fields) do
    target
    |> piped(["create", @manager, "-f"], manifest(name, fields, owned(component)))
    |> written(name)
  end

  @doc "The labels and the annotations of the Secret that the chart makes for `component`."
  @spec owned(String.t()) :: %{String.t() => %{String.t() => String.t()}}
  def owned(component), do: put_in(@owned, ["labels", "app.kubernetes.io/component"], component)

  @doc """
  Gives the Secret as it was read `fields`, in which `nil` removes a field. Its other fields, its
  labels and its annotations stay. A Secret that changed since is an error, and stays.
  """
  @spec replace(Install.t(), t(), %{String.t() => binary() | nil}) :: :ok | {:error, String.t()}
  def replace(target, %__MODULE__{name: name, version: version}, fields) do
    patch = %{"metadata" => %{"resourceVersion" => version}, "data" => encoded(fields)}
    args = ["patch", "secret", name, "-n", @namespace, "--type", "merge", @manager]

    target |> piped(args ++ ["--patch-file"], patch) |> written(name)
  end

  defp written({_output, 0}, _name), do: :ok

  defp written(result, name) do
    if reason(result) in ["AlreadyExists", "Conflict", "NotFound"],
      do:
        {:error,
         "The Secret #{place(name)} changed while this command ran, and ehosctl did not write to it."},
      else: {:error, "ehosctl could not write the Secret #{place(name)}#{why(result)}."}
  end

  defp manifest(name, fields, metadata),
    do: %{
      "apiVersion" => "v1",
      "kind" => "Secret",
      "type" => "Opaque",
      "metadata" => Map.merge(metadata, %{"name" => name, "namespace" => @namespace}),
      "data" => encoded(fields)
    }

  defp encoded(fields),
    do: Map.new(fields, fn {field, bytes} -> {field, bytes && Base.encode64(bytes)} end)

  # kubectl reads the object once from the pipe, whose path is its last argument. One that ended
  # with 0 and did not take every byte wrote something else.
  defp piped(target, args, object) do
    object
    |> JSON.encode!()
    |> NamedPipe.write(&kubectl(target, args ++ [&1]))
    |> case do
      {:ok, {_output, 0}, {:error, _reason}} -> {"", 1}
      {:ok, result, _written} -> result
      {:error, message} -> {:error, message}
    end
  end

  defp kubectl(target, args),
    do: target.runner.run("kubectl", Install.kubectl_args(target, [@timeout | args]))

  # `Error from server (Forbidden): …`: the word alone.
  defp reason({output, _status}) when is_binary(output) do
    case Regex.run(~r/^Error from server \(([A-Za-z]+)\)/m, output) do
      [_line, reason] -> reason
      nil -> nil
    end
  end

  defp reason(_not_run), do: nil

  defp why({:error, :not_found}),
    do: ": kubectl is not installed, or not at the version EHOS pins. Run ehosctl doctor"

  defp why({:error, message}), do: ": " <> stopless(Ehosctl.Failure.said(message))

  defp why({_output, status} = result) do
    case reason(result) do
      nil -> ": kubectl stopped with status #{status}. Make sure that the tunnel is open"
      reason -> ": Kubernetes answered #{reason}"
    end
  end

  defp stopless(sentence), do: String.trim_trailing(sentence, ".")
end
