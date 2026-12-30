defmodule EhosPlatform.RecoveryKey do
  @moduledoc """
  The keys without which nobody restores an installation, as a recovery kit holds them
  (ehos-tools T-64): OpenBao's seal key, the key before it while OpenBao's Secret has one,
  governance's key of second factors, and the pseudonym key of the role `ei`, which only an
  installation that ran the role has. `read/1` reads them from the Secrets that the running EHOS
  names, the chart's or the company's own, and `record/3` records in the cluster which keys the
  last kit holds.

  The record is the Secret `ehos-recovery-kit` in `ehos-system`. It holds no key. Its fields:

    * `written-at`: when the kit was written, in UTC, as ISO 8601 (`2026-12-28T10:00:00Z`);
    * `openbao-current-sha256`, `openbao-previous-sha256`, `second-factor-sha256` and
      `ei-pseudonym-sha256`: the SHA-256 of the bytes of each key, as 64 lowercase hexadecimal
      digits. The bytes are the Secret's value once Kubernetes' own Base64 is decoded, so
      `base64 -d | sha256sum` of the Secret's field gives the same. A kit without a key has no
      field for it.

  A key in memory shows no bytes when it is inspected, and no error here repeats what `kubectl`
  printed when that can hold one. Options as `EhosPlatform.Install.installed/1`'s.
  """

  alias EhosPlatform.CommandRunner
  alias EhosPlatform.Failure
  alias EhosPlatform.Install
  alias EhosPlatform.TmpDir

  @namespace "ehos-system"
  @record "ehos-recovery-kit"
  @request_timeout "--request-timeout=10s"
  # Each key is 32 bytes, or their Base64.
  @max_bytes 4096
  # What EHOS needs of the pseudonym key (eh-os, `Ehos.Ei.Keys`).
  @min_pseudonym_bytes 32
  @names ["openbao-current", "openbao-previous", "second-factor", "ei-pseudonym"]
  @guide "https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md"

  @derive {Inspect, except: [:bytes]}
  @enforce_keys [:name, :bytes]
  defstruct [:name, :id, :bytes]

  @typedoc """
  A key: its name, one of `names/0`; the id by which OpenBao knows it, `nil` for a key that is not
  OpenBao's and for a previous key whose id the chart is not given; and its exact bytes.
  """
  @type t :: %__MODULE__{name: String.t(), id: String.t() | nil, bytes: binary()}

  @doc """
  The names a key can have.

      iex> EhosPlatform.RecoveryKey.names()
      ["openbao-current", "openbao-previous", "second-factor", "ei-pseudonym"]
  """
  @spec names() :: [String.t()]
  def names, do: @names

  @doc "The most bytes that a key may have."
  @spec max_bytes() :: pos_integer()
  def max_bytes, do: @max_bytes

  @doc """
  Whether `bytes` are a pseudonym key: EHOS takes the space around them away and needs 32 bytes
  then, and no kit holds a key of more than `max_bytes/0`. A Secret with another value holds no key,
  although the role can still run with the one that it read before.

      iex> key = String.duplicate("k", 32)
      iex> EhosPlatform.RecoveryKey.pseudonym?(key <> "\\n")
      true
      iex> EhosPlatform.RecoveryKey.pseudonym?("\\n")
      false
  """
  @spec pseudonym?(binary()) :: boolean()
  def pseudonym?(bytes),
    do:
      byte_size(bytes) <= @max_bytes and
        byte_size(String.trim(bytes)) >= @min_pseudonym_bytes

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

  @typedoc """
  A pseudonym key that the installation must have and the cluster does not: the Secret that EHOS
  reads it from, whether that Secret is there with no key that `pseudonym?/1` takes (`:empty`),
  whether the role runs (`:ei`), and whether the release names that Secret (`:own`), in which the
  chart makes no key.
  """
  @type lacking :: %{secret: String.t(), empty: boolean(), ei: boolean(), own: boolean()}

  @doc """
  The keys the installation's cluster holds, in the order of `names/0`, from the Secrets that the
  deployed revision of EHOS names (`EhosPlatform.Install.recovery_key_secrets/1`), and the
  pseudonym key that it must hold and does not, `nil` for none. It never leaves out OpenBao's key or
  the key of second factors: a Secret or a field of theirs that is missing, empty or unreadable is
  an error that names it. The previous key is there when the Secret has one, and must be there when
  the chart names its id. One with no id can be left from a change of the key that ended, or be of
  one that has not: then the id of the current key can be the previous one's.

  The pseudonym key is there when the cluster has it, also while the role `ei` is off: the role
  needs the same one when it runs again. There may never have been one where the cluster has no such
  Secret, the role is off, the release names no Secret for the key and the record names none in the
  last kit, so nothing is said of it. Else it is `t:lacking/0`, whose words `lacking/1` gives, and
  not an error: the other keys are worth a kit without it.

  `opts` as `EhosPlatform.Install.recovery_key_secrets/1`'s, `:deadline` included, and without
  `:same`: a kit needs the place of each key.
  """
  @spec read(keyword()) :: {:ok, [t()], lacking() | nil} | {:error, Failure.message()}
  def read(opts) do
    with {:ok, named} <- Install.recovery_key_secrets(opts),
         {:ok, target} <- Install.lease_target(opts),
         {:ok, seal} <- secret(target, named.seal, :openbao, opts),
         {:ok, current} <- key(seal, named.seal, "current", "openbao-current", named.current_id),
         {:ok, previous} <- previous(seal, named),
         {:ok, factors} <- secret(target, named.second_factor, :second_factor, opts),
         {:ok, second_factor} <-
           key(factors, named.second_factor, "second-factor-key", "second-factor", nil),
         {:ok, held} <- held(target, named.pseudonym, opts),
         {:ok, expected?} <- expected?(held, target, named, opts) do
      {pseudonym, lacking} = pseudonym(held, expected?, named)
      {:ok, [current | previous] ++ [second_factor | pseudonym], lacking}
    end
  end

  # Whether the installation must have a pseudonym key: the role runs, the release names a Secret
  # for it, or the last kit holds it. With none of these, one that lost its key looks like one that
  # never ran the role. The record of the kit without the key no longer names it, so nothing is said
  # after the first such kit.
  defp expected?(nil, target, %{ei: false, own_pseudonym: false}, opts) do
    with {:ok, record} <- held(target, @record, opts),
         do: {:ok, is_map_key(record || %{}, record_field("ei-pseudonym"))}
  end

  defp expected?(_held, _target, _named, _opts), do: {:ok, true}

  # `held/3`'s data of the Secret of the key. A kit with a value that is no key would look complete.
  defp pseudonym(nil, false, _named), do: {[], nil}
  defp pseudonym(nil, true, named), do: {[], lacks(named, false)}

  defp pseudonym(data, _expected?, named) do
    with {:ok, key} <- key(data, named.pseudonym, "key", "ei-pseudonym", nil),
         true <- pseudonym?(key.bytes) do
      {[key], nil}
    else
      _no_key -> {[], lacks(named, true)}
    end
  end

  defp lacks(named, empty?),
    do: %{secret: named.pseudonym, empty: empty?, ei: named.ei, own: named.own_pseudonym}

  @doc """
  What to do about the pseudonym key that the cluster lacks, for the explanation of a warning whose
  head says that the key is missing.
  """
  @spec lacking(lacking()) :: String.t()
  def lacking(lacking),
    do:
      "#{gone(lacking)} If you did not remove the key on purpose, put it back. The page of " <>
        "`ehosctl server recovery-kit` says how to take it from an earlier kit. If no kit has it, " <>
        "the page of `ehosctl server restore-keys` says where else it can be.\n" <>
        "Before it is back, do not #{before_back(lacking)} Once it is back, write a new kit. If " <>
        "an earlier kit holds the key, keep that kit.\n" <>
        "If you removed the key on purpose, or no copy of it is left, the role needs a new key. " <>
        "The page of `ehosctl ei-recipients` says how to give it one. If a recipient has read, " <>
        "EHOS refuses every read until an administrator of EHOS accepts the new key. Each " <>
        "recipient then gets new pseudonyms, for good."

  defp gone(%{empty: true, secret: secret}),
    do:
      "The Secret #{@namespace}/#{secret} has no key in its field `key`, or one that ehosctl does " <>
        "not take. EHOS needs at least #{@min_pseudonym_bytes} bytes there, without the spaces and " <>
        "line breaks around them. ehosctl takes at most #{@max_bytes}."

  # With neither, only the record says that there was a key (`expected?/4`). The kit it is of is an
  # earlier one, also for the command that has just written another. The key can have been in a
  # Secret of the installation's own, whose name a later change of the values dropped.
  defp gone(%{ei: false, own: false, secret: secret}),
    do:
      "An earlier recovery kit holds the key. The cluster has no Secret #{@namespace}/#{secret}, " <>
        "and the Helm release ehos names no other one. The key can still be in a Secret that the " <>
        "role used before, or in an earlier revision of Helm."

  defp gone(%{secret: secret}),
    do: "The cluster has no Secret #{@namespace}/#{secret}, which holds the key."

  # An install restarts the pods of the role, whose file can be the last copy of the key.
  defp before_back(%{ei: true} = lacking),
    do:
      "run `ehosctl install`, `ehosctl upgrade`, or a `helm upgrade` that names no Secret with the " <>
        "key: #{without_key(lacking)} The same is true for a command that changes the list of " <>
        "databases outside the installation. Do not stop or restart the role: its pods can hold the " <>
        "last copy of the key. The page of `ehosctl server restore-keys` says how to copy it."

  defp before_back(lacking), do: "turn the role on: #{without_key(lacking)}"

  # The chart makes a key in the Secret that is its own when the field is empty, and keeps any other
  # value. It makes none in one that the release names. No pod of the role starts without a key.
  defp without_key(%{own: true}), do: "the role cannot start without it."

  defp without_key(%{empty: true}),
    do: "EHOS can then get another key, or the role does not start."

  defp without_key(_chart), do: "EHOS can then get another key."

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
      _no_key -> {:error, no_key(secret, field, name)}
    end
  end

  @doc "The error of the Secret `secret` whose `field` holds no key `name`, one of `names/0`."
  @spec no_key(String.t(), String.t(), String.t()) :: String.t()
  def no_key(secret, field, name),
    do:
      "The Secret #{@namespace}/#{secret} has no key in its field `#{field}`. EHOS reads " <>
        "#{what(name)} from there. Put the key in that field first"

  defp what("openbao-current"), do: "OpenBao's key"
  defp what("openbao-previous"), do: "OpenBao's previous key"
  defp what("second-factor"), do: "the key of second factors"
  defp what("ei-pseudonym"), do: "the pseudonym key"

  defp secret(target, name, kind, opts) do
    with {:ok, nil} <- held(target, name, opts), do: {:error, missing(name, kind)}
  end

  # The data of the Secret `name`, `nil` where the cluster has none.
  defp held(target, name, opts) do
    args = ["get", "secret", name, "-n", @namespace, "--ignore-not-found", "-o", "json"]

    case kubectl(target, args, opts) do
      {output, 0} -> data(output, name)
      result -> failure(result)
    end
  end

  # What kubectl printed can hold the key, so no answer repeats it.
  defp data(output, name) do
    case object(output) do
      {:ok, secret} -> {:ok, secret["data"] || %{}}
      :none -> {:ok, nil}
      :unreadable -> {:error, not_the_secret(name)}
    end
  end

  # The Secret that kubectl printed, after a warning if it gave one.
  defp object(output) do
    with [json] <- Regex.run(~r/^\{.*\}$/ms, output),
         {:ok, %{"kind" => "Secret"} = secret} <- Jason.decode(json) do
      {:ok, secret}
    else
      nil -> :none
      _other -> :unreadable
    end
  end

  defp not_the_secret(name),
    do: "kubectl gave something other than the Secret #{@namespace}/#{name}"

  @doc """
  The error of a cluster with no Secret `name`, which holds OpenBao's key or the key of second
  factors, with what to do first.
  """
  @spec missing(String.t(), :openbao | :second_factor) :: String.t()
  # While OpenBao runs, its pod's file can be the last copy of its key.
  def missing(name, :openbao),
    do:
      "The cluster has no Secret #{@namespace}/#{name}, which holds OpenBao's key. Do not " <>
        "restart OpenBao: its pod can hold the last copy of the key. Put the Secret back " <>
        "first, as the installation guide says: #{@guide}#backing-up-and-restoring-openbao"

  def missing(name, :second_factor),
    do:
      "The cluster has no Secret #{@namespace}/#{name}, which holds the key of second factors. " <>
        "EHOS before 0.48.0 has no such key: first back up OpenBao's key by hand, as the " <>
        "installation guide says in \"Backing up and restoring OpenBao\", then upgrade EHOS. In a " <>
        "later EHOS, put the Secret back first, as the same guide says: " <>
        "#{@guide}#back-up-the-key-of-second-factors"

  @typedoc "The record of the last kit: when it was written, and the hash of each key in it by name."
  @type recorded :: %{written_at: DateTime.t(), hashes: %{String.t() => String.t()}}

  @doc """
  The record of the last kit, `nil` when the cluster has none: a kit can still exist, since the
  record is written after the file. A record in another form than `record/3` writes is an error.
  Options as `read/1`'s.
  """
  @spec recorded(keyword()) :: {:ok, recorded() | nil} | {:error, Failure.message()}
  def recorded(opts) do
    args = ["get", "secret", @record, "-n", @namespace, "--ignore-not-found", "-o", "json"]

    with {:ok, target} <- Install.lease_target(opts),
         {output, 0} <- kubectl(target, args, opts),
         {:ok, record} <- object(output) do
      recorded_fields(decoded(record["data"]))
    else
      :none -> {:ok, nil}
      :unreadable -> {:error, not_a_record()}
      {:error, message} when message not in [:not_found, :timeout] -> {:error, message}
      result -> failure(result)
    end
  end

  defp decoded(%{} = data) do
    for {field, encoded} when is_binary(encoded) <- data,
        {:ok, text} <- [Base.decode64(encoded)],
        into: %{},
        do: {field, text}
  end

  defp decoded(_none), do: %{}

  @doc """
  The record that the fields of its Secret say, once Kubernetes' own Base64 is decoded: `nil` for
  `nil`, no record. The error repeats no field.
  """
  @spec recorded_fields(%{String.t() => term()} | nil | term()) ::
          {:ok, recorded() | nil} | {:error, String.t()}
  def recorded_fields(nil), do: {:ok, nil}

  def recorded_fields(%{"written-at" => written_at} = fields) when is_binary(written_at) do
    with {:ok, written_at, _offset} <- DateTime.from_iso8601(written_at),
         {:ok, hashes} <- hashes(fields) do
      {:ok, %{written_at: written_at, hashes: hashes}}
    else
      _other -> {:error, not_a_record()}
    end
  end

  def recorded_fields(_other), do: {:error, not_a_record()}

  @doc """
  The hash of each key by its name, from the fields of a record (`record_field/1`): `:error` when
  one that is always there is not, or when one is no SHA-256.
  """
  @spec hashes(%{String.t() => term()}) :: {:ok, %{String.t() => String.t()}} | :error
  def hashes(fields) do
    hashes = for name <- @names, hash = fields[record_field(name)], into: %{}, do: {name, hash}

    if Enum.all?(["openbao-current", "second-factor"], &is_map_key(hashes, &1)) and
         Enum.all?(hashes, fn {_name, hash} -> sha256?(hash) end),
       do: {:ok, hashes},
       else: :error
  end

  defp sha256?(hash), do: is_binary(hash) and hash =~ ~r/\A[0-9a-f]{64}\z/

  @doc "The error of a Secret in the place of the record that is no record of a kit."
  @spec not_a_record() :: String.t()
  def not_a_record,
    do: "The Secret #{record_place()} cannot be read as the record of a recovery kit"

  @doc """
  Records in the cluster that a kit written at `written_at` holds `keys`: the Secret that the
  moduledoc describes, in place of the record of the kit before it. For a caller that has the
  whole kit: the record says that the company can restore these keys.

  The record of a later kit, by `written-at`, stays, and is an error: another installation
  administrator can write a kit at the same time. So is a record that is made or changes meanwhile.
  """
  @spec record([t()], DateTime.t(), keyword()) :: :ok | {:error, Failure.message()}
  def record(keys, written_at, opts) do
    with {:ok, target} <- Install.lease_target(opts),
         {:ok, version} <- replaceable(target, written_at),
         do:
           TmpDir.with_tmp_dir(
             "ehos-recovery-kit",
             &written(&1, target, version, manifest(keys, written_at, version))
           )
  end

  # The `resourceVersion` of the record there, `nil` for none. Kubernetes refuses to replace a
  # record that is no longer at it.
  defp replaceable(target, written_at) do
    args = ["get", "secret", @record, "-n", @namespace, "--ignore-not-found", "-o", "json"]

    with {output, 0} <- kubectl(target, args),
         {:ok, record} <- object(output) do
      if later?(record, written_at),
        do: {:error, later_record()},
        else: {:ok, get_in(record, ["metadata", "resourceVersion"])}
    else
      :none -> {:ok, nil}
      :unreadable -> {:error, not_the_secret(@record)}
      result -> failure(result)
    end
  end

  # A time that cannot be read is no reason to keep the record that has it.
  defp later?(record, written_at) do
    with encoded when is_binary(encoded) <- record["data"]["written-at"],
         {:ok, text} <- Base.decode64(encoded),
         {:ok, recorded, _offset} <- DateTime.from_iso8601(text) do
      DateTime.after?(recorded, written_at)
    else
      _no_time -> false
    end
  end

  defp later_record,
    do:
      "The record there is of a later kit, and it stays. If no later kit exists, the clock of a " <>
        "computer was wrong: delete the Secret #{record_place()} first"

  # Hashes and a time alone: no key is in the file.
  defp written(dir, target, version, manifest) do
    path = Path.join(dir, "record.json")
    :ok = File.write(path, Jason.encode!(manifest), [:exclusive])

    # `create` refuses when another kit's record came first, which `apply` would replace. `replace`
    # leaves no field of the record before, such as the hash of a previous key.
    verb = if version, do: "replace", else: "create"

    case kubectl(target, [verb, "--field-manager=ehosctl-recovery-kit", "-f", path]) do
      {_output, 0} -> :ok
      result -> if modified?(result), do: {:error, modified()}, else: failure(result)
    end
  end

  # The reasons Kubernetes gives for a record that was made, and for a `resourceVersion` that is no
  # longer the record's.
  defp modified?({output, _status}) when is_binary(output),
    do: output =~ "(AlreadyExists)" or output =~ "(Conflict)"

  defp modified?(_not_found), do: false

  defp modified,
    do: "The record there changed at the same time, as when another kit is written, and it stays"

  defp manifest(keys, written_at, version) do
    fields =
      Map.new(keys, &{record_field(&1.name), sha256(&1)})
      |> Map.put("written-at", DateTime.to_iso8601(written_at))

    %{
      "apiVersion" => "v1",
      "kind" => "Secret",
      "type" => "Opaque",
      "metadata" => metadata(version),
      "data" => Map.new(fields, fn {field, value} -> {field, Base.encode64(value)} end)
    }
  end

  defp metadata(nil), do: %{"name" => @record, "namespace" => @namespace}
  defp metadata(version), do: Map.put(metadata(nil), "resourceVersion", version)

  defp kubectl(target, args, opts \\ []) do
    args = Install.kubectl_args(target, [@request_timeout | args])
    CommandRunner.run_until(target.runner, "kubectl", args, opts)
  end

  defp failure({:error, :timeout}), do: {:error, "`kubectl` did not answer in time"}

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
