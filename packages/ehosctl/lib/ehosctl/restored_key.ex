defmodule Ehosctl.RestoredKey do
  @moduledoc """
  What the two parts of `ehosctl server restore-keys` share (T-69), `Ehosctl.RestoredOpenBao` and
  `Ehosctl.RestoredSecondFactor`: what each is given, what each answers, its question, what the
  cluster's record of the last kit says where EHOS is not installed, and the installation's Lease
  that each holds while it writes, so that no install, upgrade or backup of EHOS runs at the same
  time.
  """

  alias Ehosctl.KeySecret
  alias Ehosctl.Output
  alias Ehosctl.Terminal
  alias EhosPlatform.Install

  @second "second-factor-key"

  @typedoc """
  What a part is given: the installation, the kit's file, its cluster, the names of its Secrets
  and who reads them next (`t:EhosPlatform.Install.key_readers/0`), what the kit holds, the
  cluster's record of the last kit (`:not_read` where EHOS is installed), a function that gives
  what `EhosPlatform.Server.connect/1` takes, read only when a part needs the server, a function
  that reads the names and their readers again, and the command's options.
  """
  @type run :: %{
          installation: String.t(),
          file: Path.t(),
          target: Install.t(),
          names: Install.recovery_key_secrets(),
          readers: Install.key_readers(),
          kit: %{installation: String.t(), keys: [EhosPlatform.RecoveryKey.t()]},
          record:
            {:ok, EhosPlatform.RecoveryKey.recorded() | nil} | {:error, String.t()} | :not_read,
          server: (-> keyword()),
          names_again: (-> {:ok, Install.recovery_key_secrets(), Install.key_readers()}
                           | {:error, String.t()}),
          opts: keyword()
        }

  @typedoc """
  How a part ended. The key of the kit is in place after `:restored`, `:written`, `:unproven` and
  `:unchanged`. It is not proven right, or not there, after any other.
  """
  @type result ::
          :restored
          | :written
          | :unproven
          | :unchanged
          | :sealed
          | :wrong
          | :not_started
          | :not_restarted
          | :refused
          | :declined

  @typedoc """
  What a part did: its key, the Secret, how it ended, the names of the Secrets that keep what it
  replaced, the sentences that say so (`nil` for none), and the commands that a person runs instead.
  A part with `holds_next_step` holds back the step that installs EHOS again, which could lose a key.
  """
  @type part :: %{
          required(:key) => :openbao | :second_factor,
          required(:secret) => String.t(),
          required(:result) => result(),
          required(:kept) => [String.t()],
          required(:said) => [String.t() | nil],
          required(:to_do) => [String.t()],
          optional(:holds_next_step) => true
        }

  @typedoc "A part's answer. An error is a sentence, and says what the part did before it."
  @type outcome :: {:ok, part()} | {:error, String.t()}

  @doc "The fields of the Secret of `key`, as the kit holds them."
  @spec fields(run(), :openbao | :second_factor) :: KeySecret.fields()
  def fields(run, :openbao) do
    for %{name: "openbao-" <> field, bytes: bytes} <- run.kit.keys, into: %{}, do: {field, bytes}
  end

  def fields(run, :second_factor) do
    for %{name: "second-factor", bytes: bytes} <- run.kit.keys, into: %{}, do: {@second, bytes}
  end

  @doc "Whether the Secret, as it was read, holds each of `fields`."
  @spec holds?(KeySecret.t() | nil, KeySecret.fields()) :: boolean()
  def holds?(nil, _fields), do: false
  def holds?(%{data: data}, fields), do: Map.take(data, Map.keys(fields)) == fields

  @doc """
  Whether a revision of EHOS is deployed. Where none is, nothing reads a key until EHOS is
  installed again, so a part restarts nothing (T-69).
  """
  @spec installed?(run()) :: boolean()
  def installed?(run), do: run.readers == :deployed

  # The field of the record, and the field of the Secret, of each key's current value.
  @recorded %{openbao: {"openbao-current", "current"}, second_factor: {"second-factor", @second}}

  @doc """
  Whether, where EHOS is not installed, the Secret as it was read holds the key that the record of
  the last kit names, and the kit holds another: the kit is then most likely not the last one, and
  nothing else can say so before the install (T-69).
  """
  @spec contradicted?(run(), :openbao | :second_factor, KeySecret.t() | nil) :: boolean()
  def contradicted?(%{record: {:ok, %{hashes: hashes}}} = run, key, %KeySecret{data: data}) do
    {name, field} = Map.fetch!(@recorded, key)
    recorded = hashes[name]
    kit = fields(run, key)[field]

    not installed?(run) and is_binary(recorded) and is_binary(data[field]) and is_binary(kit) and
      KeySecret.sha256(data[field]) == recorded and KeySecret.sha256(kit) != recorded
  end

  def contradicted?(_run, _key, _secret), do: false

  @doc "When the record of the last kit was written, as a person reads it."
  @spec recorded_at(EhosPlatform.RecoveryKey.recorded()) :: String.t()
  def recorded_at(%{written_at: at}), do: Ehosctl.Output.date(at)

  @doc "Whether the key of the kit is where EHOS reads it, and nothing says that it is wrong."
  @spec in_place?(part()) :: boolean()
  def in_place?(%{result: result}),
    do: result in [:restored, :written, :unproven, :unchanged]

  @doc """
  Prints `review`, its sentences, and asks `question` at the terminal, whose default is no. A kit
  of another installation is said first, with both names, and where EHOS is not installed, what
  the record of the last kit says last.
  """
  @spec confirmed?(run(), [String.t() | nil], String.t()) :: boolean()
  def confirmed?(run, review, question) do
    [first | more] = ([other(run) | review] ++ [record(run)]) |> Enum.reject(&is_nil/1)
    Output.before_question(Output.outcome(:warning, first, Enum.join(more, "\n")))
    Terminal.confirm_at_terminal(question) == true
  end

  defp other(%{installation: name, kit: %{installation: name}}), do: nil

  defp other(run),
    do:
      "The recovery kit is of the installation #{run.kit.installation}, and you restore its keys " <>
        "into #{run.installation}."

  # The record holds the hashes of the keys of the last kit written, and no ids.
  defp record(%{readers: :deployed}), do: nil
  defp record(%{record: :not_read}), do: nil

  defp record(%{record: {:ok, nil}}),
    do:
      "EHOS is not installed, so nothing tests the key before the install. The cluster has no " <>
        "record of a recovery kit to compare the kit with."

  defp record(%{record: {:ok, recorded}} = run) do
    kit = Map.new(run.kit.keys, &{&1.name, EhosPlatform.RecoveryKey.sha256(&1)})

    if kit == recorded.hashes,
      do:
        "EHOS is not installed, so nothing tests the key before the install. The kit holds the " <>
          "keys of the last kit that the cluster recorded, on #{recorded_at(recorded)}: this " <>
          "says nothing of a key that was changed after that.",
      else:
        "EHOS is not installed, so nothing tests the key before the install. The kit does not " <>
          "hold the keys of the last kit that the cluster recorded, on #{recorded_at(recorded)}."
  end

  defp record(%{record: {:error, _message}}),
    do:
      "EHOS is not installed, so nothing tests the key before the install. ehosctl could not " <>
        "read the cluster's record of the last recovery kit."

  @doc """
  Runs `work` with the installation's Lease (`Ehosctl.InstallLease`), after it checked that EHOS
  still reads its keys where the question said.
  """
  @spec held(run(), (Ehosctl.InstallLease.t() -> outcome())) :: outcome()
  def held(run, work) do
    # The Lease's own answer is a command's, whose text no part has yet: the part's goes beside it.
    answer =
      Ehosctl.InstallLease.held(run.installation, run.opts, fn lease ->
        {:ok, %{text: [], json: same_names(run, work, lease)}}
      end)

    case answer do
      {:ok, %{json: outcome}} -> outcome
      {:error, _kind, message} -> {:error, this_key(Ehosctl.Failure.sentence(message))}
    end
  end

  # The Lease speaks for a whole command, and this one can have changed the other key by now.
  defp this_key(message),
    do: String.replace(message, "ehosctl changed nothing", "ehosctl did not change this key")

  defp same_names(%{names: names, readers: readers} = run, work, lease) do
    case run.names_again.() do
      {:ok, ^names, ^readers} ->
        work.(lease)

      {:ok, _others, _readers} ->
        {:error,
         "EHOS changed while ehosctl waited for your answer, and reads a key from another place " <>
           "or by another id. ehosctl did not change the key. Run the command again."}

      {:error, message} ->
        {:error, message <> " ehosctl did not change this key."}
    end
  end

  @doc """
  `:ok` while this run holds the Lease, asked before each step that changes the cluster. It asks the
  cluster too: the clocks of this computer alone can say yes for a Lease that another run took.
  """
  @spec still_held(Ehosctl.InstallLease.t()) :: :ok | {:error, String.t()}
  def still_held(lease) do
    with :ok <- Ehosctl.InstallLease.check(lease),
         {:error, _kind, message} <- Ehosctl.InstallLease.confirm(lease),
         do: {:error, Ehosctl.Failure.sentence(message)}
  end

  @doc """
  The answer of a step that ran after the keys in `kept` were kept: an error names them too.

      iex> Ehosctl.RestoredKey.after_keeping(["key-replaced-1"], {:error, "It failed."})
      {:error, "It failed. ehosctl kept the key that was there in ehos-system/key-replaced-1."}
  """
  @spec after_keeping([String.t()], {:ok, term()} | {:error, String.t()}) ::
          {:ok, term()} | {:error, String.t()}
  def after_keeping([_ | _] = kept, {:error, message}),
    do:
      {:error,
       "#{message} ehosctl kept the key that was there in " <>
         "#{Enum.map_join(kept, " and ", &KeySecret.place/1)}."}

  def after_keeping(_kept, answer), do: answer
end
