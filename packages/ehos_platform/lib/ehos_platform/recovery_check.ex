defmodule EhosPlatform.RecoveryCheck do
  @moduledoc """
  Says if the keys that an installation uses now are those of its last recovery kit (ehos-tools
  T-64), and what to do when they are not, or when no kit is recorded.

  The keys and the record are read in one of two ways. `read/1` reads them through the kubeconfig
  that `ehosctl server tunnel` wrote. `script/0` reads them on the server, for a command that is
  there over SSH, and `answered/1` takes what it printed. The script takes no value: it finds the
  names of the Secrets in the values of the deployed Helm release, as
  `EhosPlatform.Install.recovery_key_secrets/1` does. Of a key, only its SHA-256 leaves the
  server. What the server answers is checked again here before it is shown.

  Only the keys are compared. A kit is also old once the state of the server changed, which no
  answer here knows, so each text says what was compared.

  Where a key is missing, nothing is compared. The pseudonym key of the role `ei` is the exception
  (T-67): the others are compared without it, and a warning says that it must be there.
  """

  alias EhosPlatform.ClockImpl
  alias EhosPlatform.Failure
  alias EhosPlatform.RecoveryKey
  alias EhosPlatform.Shell

  # As `EhosPlatform.Install` matches the name of a Secret in the Helm values.
  @secret_name ~r/\A[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?\z/

  @enforce_keys [:record, :keys]
  defstruct [:record, :keys, :lacking]

  @typedoc "The hash of each key, by the key's name, one of `EhosPlatform.RecoveryKey.names/0`."
  @type hashes :: %{String.t() => String.t()}

  @typedoc """
  What was read: the record of the last kit, `nil` for none, and the keys of the cluster, each an
  error with its reason when it could not be read. `:not_asked` when the record could not be read.
  `:not_installed` when the server's own script found no EHOS; `read/1` gives that as an error,
  since its callers ask only where EHOS runs. `:lacking` is the pseudonym key that the cluster must
  hold and does not, as `EhosPlatform.RecoveryKey.read/1` gives it.
  """
  @type t :: %__MODULE__{
          record: {:ok, RecoveryKey.recorded() | nil} | {:error, String.t()},
          keys: {:ok, hashes()} | {:error, String.t()} | :not_installed | :not_asked,
          lacking: RecoveryKey.lacking() | nil
        }

  # For all the calls of `read/1` together: a warning must not hold a command that has ended.
  @most 60_000

  @doc """
  Reads the record and the keys through the installation's kubeconfig. Helm and kubectl run for a
  minute at most, together; a runner that looks for them first adds that time. Options as
  `EhosPlatform.Install.installed/1`'s, and `:clock`, an `EhosPlatform.Clock`.
  """
  @spec read(keyword()) :: t()
  def read(opts) do
    clock = Keyword.get(opts, :clock, ClockImpl)
    opts = Keyword.put(opts, :deadline, clock.monotonic() + @most)

    case RecoveryKey.recorded(opts) do
      {:ok, record} -> keys({:ok, record}, opts)
      {:error, message} -> unread(reason(message))
    end
  end

  defp keys(record, opts) do
    case RecoveryKey.read(opts) do
      {:ok, keys, lacking} ->
        hashes = Map.new(keys, &{&1.name, RecoveryKey.sha256(&1)})
        %__MODULE__{record: record, keys: {:ok, hashes}, lacking: lacking}

      {:error, message} ->
        %__MODULE__{record: record, keys: {:error, reason(message)}}
    end
  end

  defp unread(reason), do: %__MODULE__{record: {:error, reason}, keys: :not_asked}

  # The words alone: what a program printed after them can be long, and the kit's own command
  # shows it.
  defp reason(message) do
    {said, _tool_output} = Failure.parts(message)

    said
    |> String.split(":\n", parts: 2)
    |> hd()
    |> String.replace("\n", " ")
    |> String.trim()
    |> String.trim_trailing(".")
  end

  # Runs under `python3 -c '…'`, so it holds no single quote. Python is on each server: cloud-init,
  # which makes the first boot, is written in it. It prints one line of JSON once it has read
  # everything, and no value that it does not know the form of. As `Install.recovery_key_secrets/1`,
  # it reads the last deployed revision and each one after it, but it takes no id that is a number
  # with a fraction. `timeout` runs under `sudo`, since the script's user cannot stop root's
  # program, and all the calls together end before `@script`'s limit, so what was read is printed.
  # `SPACE` is what `String.trim/1` takes away in `RecoveryKey.pseudonym?/1`: with no argument,
  # Python's `strip` takes other characters too.
  @python ~S"""
  import base64, hashlib, json, re, subprocess, time, zlib

  END = time.monotonic() + 40
  MOST_BYTES = 32 * 1024 * 1024

  class Stop(Exception):
      pass

  def get(*args):
      left = min(15, int(END - time.monotonic()))
      if left < 1:
          raise Stop("kubernetes")
      run = subprocess.run(
          ["sudo", "timeout", str(left), "k3s", "kubectl", "get", "--request-timeout=10s",
           "-n", "ehos-system", "--ignore-not-found", *args],
          stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
      if run.returncode != 0:
          raise Stop("kubernetes")
      return run.stdout

  def secret(name):
      printed = get("secret", name, "-o", "json")
      return (json.loads(printed).get("data") or {}) if printed.strip() else None

  def recorded():
      data = secret("ehos-recovery-kit")
      if data is None:
          return None
      fields = {}
      for field, form in FORMS.items():
          if field in data:
              text = base64.b64decode(data[field]).decode("ascii", "replace")
              if not re.fullmatch(form, text):
                  raise Stop("record")
              fields[field] = text
      return fields

  HASH = "[0-9a-f]{64}"
  FORMS = {"written-at": "[0-9TZ:.+-]{1,40}", "openbao-current-sha256": HASH,
           "openbao-previous-sha256": HASH, "second-factor-sha256": HASH,
           "ei-pseudonym-sha256": HASH}

  def revisions():
      columns = "custom-columns=N:.metadata.name,V:.metadata.labels.version,S:.metadata.labels.status"
      listed = get("secret", "-l", "owner=helm,name=ehos", "--no-headers", "-o", columns)
      rows = [line.split() for line in listed.decode().splitlines()]
      return sorted((int(version), status, name) for name, version, status in rows)

  def merged(given, default):
      if not (isinstance(given, dict) and isinstance(default, dict)):
          return given
      both = {**default, **given}
      return {key: merged(value, default.get(key)) for key, value in both.items() if value is not None}

  def unpacked(packed):
      if packed[:2] != b"\x1f\x8b":
          return packed
      unzip = zlib.decompressobj(31)
      release = unzip.decompress(packed, MOST_BYTES)
      if not unzip.eof:
          raise Stop("unread")
      return release

  def values(name):
      packed = base64.b64decode(base64.b64decode(secret(name)["release"]))
      release = json.loads(unpacked(packed))
      return merged(release.get("config") or {}, release["chart"].get("values") or {})

  def given(values, path):
      for key in path.split("."):
          values = values.get(key) if isinstance(values, dict) else None
      return values

  def named(values, path, form, default, empty=(None, "", 0, False)):
      values = given(values, path)
      if any(values is one or (type(values) is type(one) and values == one) for one in empty):
          return default
      if isinstance(values, bool) or (isinstance(values, int) and abs(values) < 2 ** 53):
          values = str(values).lower()
      if not isinstance(values, str) or not re.fullmatch(form, values):
          raise Stop("names")
      return values

  OBJECT_NAME = "[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?"
  PSEUDONYM = "ei.pseudonymKey.existingSecret"

  def names(found):
      key_id = "[A-Za-z0-9][A-Za-z0-9._-]{0,63}"
      return (
          named(found, "secrets.seal.existingSecret", OBJECT_NAME, "ehos-openbao-seal"),
          named(found, "secrets.seal.currentKeyId", key_id, "ehos-1", (None, "")),
          named(found, "secrets.seal.previousKeyId", key_id, None),
          named(found, "governance.secondFactorKey.existingSecret", OBJECT_NAME,
                "ehos-governance-second-factor-key"),
          named(found, PSEUDONYM, OBJECT_NAME, "ehos-ei-pseudonym-key"))

  SPACE = "\t\n\v\f\r \x85\xa0\u1680\u2028\u2029\u202f\u205f\u3000" + "".join(
      map(chr, range(0x2000, 0x200b)))

  def is_pseudonym(value):
      text = value.decode("utf-8", "surrogateescape").strip(SPACE)
      return len(value) <= 4096 and len(text.encode("utf-8", "surrogateescape")) >= 32

  def hashed(data, name, field, key):
      value = base64.b64decode(data.get(field) or "")
      if not 0 < len(value) <= 4096:
          raise Stop("field", name, field, key)
      return hashlib.sha256(value).hexdigest()

  def ei_runs(running):
      if given(running, "ei.enabled") is not True:
          return False
      if isinstance(given(running, "ei.pseudonymKey"), dict):
          return True
      # As `Install.recovery_key_secrets/1`: the Deployment tells, and with no answer the role runs.
      try:
          return get("deployment", "ehos-ei", "-o", "name").strip() != b""
      except Stop:
          return True

  def keys():
      listed = revisions()
      deployed = [row for row in listed if row[1] == "deployed"]
      if not deployed:
          raise Stop("not_installed")
      last = deployed[-1]
      later = [row for row in listed if row[0] > last[0]]
      if len(later) > 20 or len(later) != listed[-1][0] - last[0]:
          raise Stop("revisions")
      running = values(last[2])
      used = names(running)
      for row in later:
          if names(values(row[2])) != used:
              raise Stop("change", str(row[0]))
      seal, _current_id, previous_id, factors, pseudonym = used
      held = secret(seal)
      if held is None:
          raise Stop("missing", seal, "openbao")
      found = {"openbao-current-sha256": hashed(held, seal, "current", "openbao-current")}
      if held.get("previous") or previous_id is not None:
          found["openbao-previous-sha256"] = hashed(held, seal, "previous", "openbao-previous")
      held = secret(factors)
      if held is None:
          raise Stop("missing", factors, "second_factor")
      found["second-factor-sha256"] = hashed(held, factors, "second-factor-key", "second-factor")
      held = secret(pseudonym)
      value = base64.b64decode((held or {}).get("key") or "")
      if is_pseudonym(value):
          found["ei-pseudonym-sha256"] = hashlib.sha256(value).hexdigest()
          return found
      runs = ei_runs(running)
      own = named(running, PSEUDONYM, OBJECT_NAME, None) is not None
      if held is not None or runs or own or "ei-pseudonym-sha256" in (answer["record"] or {}):
          answer["lacking"] = {
              "secret": pseudonym, "empty": held is not None, "ei": runs, "own": own}
      return found

  answer = {}
  try:
      answer["record"] = recorded()
      answer["keys"] = keys()
  except Stop as stop:
      answer["stopped"] = list(stop.args)
  except Exception:
      answer["stopped"] = ["unread"]
  print(json.dumps(answer))
  """

  # `timeout`, so that the script never holds the command that runs it.
  @script "timeout 60 python3 -I -c '#{@python}' 2>/dev/null || " <>
            ~S(echo '{"stopped": ["script"]}')

  @doc """
  The shell line that reads the record and the keys on the server, with the `kubectl` of k3s. It
  is fixed, ends 0 whatever Kubernetes did, within a minute, and prints one line of JSON for
  `answered/1`: hashes, the time of the kit, the names of Secrets and, where the pseudonym key is
  missing, if the role `ei` runs. It prints no key.
  """
  @spec script() :: String.t()
  def script, do: @script

  @doc """
  What `script/0` printed. An answer in another form is one that could not be read, and it is not
  repeated.

      iex> EhosPlatform.RecoveryCheck.answered(~s({"record": null, "stopped": ["not_installed"]}))
      %EhosPlatform.RecoveryCheck{record: {:ok, nil}, keys: :not_installed}
  """
  @spec answered(String.t()) :: t()
  def answered(printed) do
    case Jason.decode(printed) do
      {:ok, %{"record" => fields} = answer} ->
        fields |> RecoveryKey.recorded_fields() |> answered_record(answer)

      {:ok, %{"stopped" => stopped}} ->
        unread(stopped(stopped))

      _other ->
        unread(stopped(:other))
    end
  end

  defp answered_record({:ok, record}, answer) do
    case answered_lacking(answer["lacking"]) do
      {:ok, lacking} ->
        %__MODULE__{record: {:ok, record}, keys: answered_keys(answer), lacking: lacking}

      :error ->
        %__MODULE__{record: {:ok, record}, keys: {:error, stopped(:other)}}
    end
  end

  defp answered_record({:error, message}, _answer), do: unread(message)

  defp answered_lacking(nil), do: {:ok, nil}

  defp answered_lacking(%{"secret" => secret, "empty" => empty?, "ei" => ei?, "own" => own?})
       when is_boolean(empty?) and is_boolean(ei?) and is_boolean(own?) do
    if matches?(secret, @secret_name),
      do: {:ok, %{secret: secret, empty: empty?, ei: ei?, own: own?}},
      else: :error
  end

  defp answered_lacking(_other), do: :error

  defp answered_keys(%{"keys" => %{} = fields}), do: hashes(RecoveryKey.hashes(fields))
  defp answered_keys(%{"stopped" => ["not_installed"]}), do: :not_installed
  defp answered_keys(%{"stopped" => stopped}), do: {:error, stopped(stopped)}
  defp answered_keys(_other), do: {:error, stopped(:other)}

  defp hashes({:ok, hashes}), do: {:ok, hashes}
  defp hashes(:error), do: {:error, stopped(:other)}

  # Each value the server names is matched in full: a line break in one could add a command to what
  # the operator is told to run.
  defp stopped([code | values] = stopped) do
    if known?(code, values), do: reason_of(stopped), else: other()
  end

  defp stopped(_other), do: other()

  defp other, do: "The server gave something other than the hashes of the keys"

  defp known?("change", [revision]), do: matches?(revision, ~r/\A[0-9]{1,10}\z/)

  defp known?("missing", [secret, kind]),
    do: matches?(secret, @secret_name) and kind in ["openbao", "second_factor"]

  defp known?("field", [secret, field, name]) do
    fields = ["current", "previous", "second-factor-key"]
    matches?(secret, @secret_name) and field in fields and name in RecoveryKey.names()
  end

  defp known?(code, []), do: code in ["kubernetes", "record", "names", "revisions", "script"]
  defp known?(_code, _values), do: false

  defp matches?(value, form), do: is_binary(value) and value =~ form

  defp reason_of(["kubernetes"]), do: "Kubernetes on the server did not answer"
  defp reason_of(["record"]), do: RecoveryKey.not_a_record()

  defp reason_of(["names"]),
    do:
      "The names of the Secrets of OpenBao's key, of the key of second factors and of the " <>
        "pseudonym key, or the ids of OpenBao's keys, cannot be read exactly from the Helm " <>
        "release ehos. Set each again as text with Helm and --set-string"

  defp reason_of(["revisions"]),
    do:
      "Too many changes to EHOS did not succeed since the one that runs, and one can have " <>
        "changed a key. Back up OpenBao's key by hand, then run `ehosctl upgrade` or `ehosctl " <>
        "install` until it succeeds"

  defp reason_of(["change", revision]),
    do:
      "A change to EHOS, revision #{revision} of Helm, names another Secret or id for OpenBao's " <>
        "key, the key of second factors or the pseudonym key, and it did not succeed or has not " <>
        "ended. EHOS can use either key. Finish that change first"

  defp reason_of(["missing", secret, "openbao"]),
    do: RecoveryKey.missing(secret, :openbao)

  defp reason_of(["missing", secret, "second_factor"]),
    do: RecoveryKey.missing(secret, :second_factor)

  defp reason_of(["field", secret, field, name]),
    do: RecoveryKey.no_key(secret, field, name)

  defp reason_of(["script"]),
    do: "The script that compares the keys did not run on the server, or took more than a minute"

  @doc """
  The last kit as a value of a report: its date, or that none is recorded, and what the
  comparison found. It says that only the keys were compared.
  """
  @spec value(t()) :: {String.t(), String.t()}
  def value(%__MODULE__{} = check), do: {"Recovery kit", said(check)}

  defp said(%{record: {:error, _reason}}), do: "not read"

  defp said(%{record: {:ok, nil}, keys: :not_installed}),
    do: "none recorded. Helm deployed no EHOS there"

  defp said(%{record: {:ok, nil}}), do: "none recorded"

  defp said(%{record: {:ok, record}} = check),
    do: "written #{date(record.written_at)}. " <> compared(differences(check), check.lacking)

  defp compared([_ | _], _lacking), do: "The installation uses other keys now"
  defp compared(:not_compared, _lacking), do: "ehosctl did not compare the keys"

  defp compared([], nil),
    do:
      "Its keys are the keys that the installation uses. ehosctl compared only the keys, not " <>
        "the state"

  # The pods of the role can use a pseudonym key that neither the cluster nor the kit holds.
  defp compared([], _lacking),
    do:
      "The cluster does not have the pseudonym key, so ehosctl did not compare it. The other " <>
        "keys are the keys that the installation uses. ehosctl compared only the keys, not the " <>
        "state"

  # As `ehosctl` writes each moment a person reads.
  defp date(written_at),
    do:
      written_at
      |> DateTime.shift_zone!("Etc/UTC")
      |> Calendar.strftime("%-d %B %Y, %H:%M UTC")

  @doc """
  What the operator of the installation `name` must know, as the warnings of an
  `EhosPlatform.Report`: that the cluster lacks the pseudonym key, that a key is not the last
  kit's, that no kit is recorded, or that the keys were not compared, with the reason. None when the
  keys are the same, which does not say that the kit is current, and none for a server with no EHOS
  and no kit.
  """
  @spec warnings(t(), String.t()) :: [{String.t(), String.t()}]
  # First: the key goes back before a new kit is written, which the others say to do.
  def warnings(%__MODULE__{lacking: %{} = lacking} = check, name),
    do: [
      {"The cluster does not have the pseudonym key of the role ei.",
       RecoveryKey.lacking(lacking)}
      | warnings(%{check | lacking: nil}, name)
    ]

  def warnings(%__MODULE__{record: {:error, reason}}, _name), do: [not_compared(reason)]
  def warnings(%__MODULE__{record: {:ok, nil}, keys: :not_installed}, _name), do: []

  def warnings(%__MODULE__{record: {:ok, nil}, keys: {:ok, _hashes}}, name),
    do: [
      {"No recovery kit of the installation #{name} is recorded.",
       "Without a kit, the company that owns the installation can lose the secret values and " <>
         "the second factors with the server. If a person has a kit that ehosctl could not " <>
         "record, keep it. Write a kit on the computer " <>
         "that owns the state of the server, and give it to the company:\n  " <> command(name)}
    ]

  # The reason says what to do first: an EHOS before 0.48.0 has no key of second factors, and the
  # command refuses it.
  def warnings(%__MODULE__{record: {:ok, nil}, keys: {:error, reason}}, name),
    do: [
      {"No recovery kit of the installation #{name} is recorded.",
       "ehosctl cannot write one yet, because it could not read the keys. #{reason}. When " <>
         "ehosctl can read the keys, write a kit on the computer that owns the state of the " <>
         "server:\n  " <> command(name)}
    ]

  def warnings(%__MODULE__{keys: {:error, reason}}, _name), do: [not_compared(reason)]

  def warnings(%__MODULE__{keys: :not_installed}, _name),
    do: [not_compared("Helm deployed no EHOS there")]

  def warnings(%__MODULE__{record: {:ok, record}} = check, name) do
    case differences(check) do
      [] -> []
      differences -> [differ(differences, by_hand(check), date(record.written_at), name)]
    end
  end

  defp not_compared(reason),
    do:
      {"ehosctl did not compare the keys of the installation with the last recovery kit.",
       "#{reason}. A key can have changed since the last kit."}

  # A key can be wrong in the cluster, and the kit then holds the last copy of the right one: the
  # text does not send the person to replace it before they know.
  defp differ(differences, by_hand, date, name),
    do:
      {"The installation #{name} uses other keys than its last recovery kit holds.",
       "The kit is of #{date}. Different: #{Enum.join(differences, "; ")}. ehosctl compared " <>
         "only the keys. If nobody changed a key on purpose, find the cause first, and do not " <>
         "restart OpenBao or EHOS: the kit can hold the only copy of the right key. Keep that " <>
         "kit, also after you write a new one. If a key of the kit is the right one, put it back " <>
         "with `ehosctl server restore-keys`. #{by_hand}If the change is right, write a new kit " <>
         "on the computer that owns the state of the server:\n  " <> command(name)}

  # `restore-keys` writes each key that a kit holds but this one (T-67).
  defp by_hand(%{record: {:ok, %{hashes: kit}}, keys: {:ok, cluster}}) do
    if kit["ei-pseudonym"] in [nil, cluster["ei-pseudonym"]],
      do: "",
      else:
        "That command does not write the pseudonym key: the page of `ehosctl server " <>
          "recovery-kit` says how to put it back by hand. "
  end

  defp command(name), do: "ehosctl server recovery-kit --installation #{Shell.word(name)}"

  # What differs, in words, in the order of the keys' names.
  defp differences(%{record: {:ok, %{hashes: kit}}, keys: {:ok, cluster}}) do
    for name <- RecoveryKey.names(), kit[name] != cluster[name] do
      difference(name, kit[name], cluster[name])
    end
  end

  defp differences(_not_read), do: :not_compared

  defp difference("openbao-current", _kit, _cluster), do: "OpenBao's key"
  defp difference("second-factor", _kit, _cluster), do: "the key of second factors"

  defp difference("openbao-previous", nil, _cluster),
    do: "OpenBao's previous key, which the kit does not hold"

  defp difference("openbao-previous", _kit, nil),
    do: "OpenBao's previous key, which the cluster no longer holds"

  defp difference("openbao-previous", _kit, _cluster), do: "OpenBao's previous key"

  defp difference("ei-pseudonym", nil, _cluster),
    do: "the pseudonym key of the role ei, which the kit does not hold"

  defp difference("ei-pseudonym", _kit, nil),
    do: "the pseudonym key of the role ei, which the cluster no longer holds"

  defp difference("ei-pseudonym", _kit, _cluster), do: "the pseudonym key of the role ei"
end
