defmodule Ehosctl.RestoredKey do
  @moduledoc """
  What the two parts of `ehosctl server restore-keys` share (T-66), `Ehosctl.RestoredOpenBao` and
  `Ehosctl.RestoredSecondFactor`: what each is given, what each answers, its question, and the
  installation's Lease that each holds while it writes, so that no install, upgrade or
  backup of EHOS runs at the same time.
  """

  alias Ehosctl.KeySecret
  alias Ehosctl.Output
  alias Ehosctl.Terminal
  alias EhosPlatform.Install

  @typedoc """
  What a part is given: the installation, the kit's file, its cluster, the names of its Secrets, what the kit
  holds, a function that gives what `EhosPlatform.Server.connect/1` takes, read only when a part
  needs the server, a function that reads the names again, and the command's options.
  """
  @type run :: %{
          installation: String.t(),
          file: Path.t(),
          target: Install.t(),
          names: Install.recovery_key_secrets(),
          kit: %{installation: String.t(), keys: [EhosPlatform.RecoveryKey.t()]},
          server: (-> keyword()),
          names_again: (-> {:ok, Install.recovery_key_secrets()} | {:error, String.t()}),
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
  What a part did: its key, the Secret (`nil` for one of the role `ei` whose name cannot be read), how
  it ended, the names of the Secrets that keep what it replaced, the sentences that say so (`nil` for
  none), and the commands that a person runs instead.
  """
  @type part :: %{
          key: :openbao | :second_factor | :ei_pseudonym,
          secret: String.t() | nil,
          result: result(),
          kept: [String.t()],
          said: [String.t() | nil],
          to_do: [String.t()]
        }

  @typedoc "A part's answer. An error is a sentence, and says what the part did before it."
  @type outcome :: {:ok, part()} | {:error, String.t()}

  # `:pseudonym` and what else the role `ei` has can change meanwhile, since no part writes its key.
  @names [:seal, :current_id, :previous_id, :second_factor]

  @doc "The names by which EHOS reads the keys that the parts write. Each must stay while they run."
  @spec names() :: [:seal | :current_id | :previous_id | :second_factor]
  def names, do: @names

  @doc "The fields of the Secret of `key`, as the kit holds them."
  @spec fields(run(), :openbao | :second_factor | :ei_pseudonym) :: KeySecret.fields()
  def fields(run, :openbao) do
    for %{name: "openbao-" <> field, bytes: bytes} <- run.kit.keys, into: %{}, do: {field, bytes}
  end

  def fields(run, :second_factor) do
    for %{name: "second-factor", bytes: bytes} <- run.kit.keys,
        into: %{},
        do: {"second-factor-key", bytes}
  end

  def fields(run, :ei_pseudonym) do
    for %{name: "ei-pseudonym", bytes: bytes} <- run.kit.keys, into: %{}, do: {"key", bytes}
  end

  @doc "Whether the Secret, as it was read, holds each of `fields`."
  @spec holds?(KeySecret.t() | nil, KeySecret.fields()) :: boolean()
  def holds?(nil, _fields), do: false
  def holds?(%{data: data}, fields), do: Map.take(data, Map.keys(fields)) == fields

  @doc "Whether the key of the kit is where EHOS reads it, and nothing says that it is wrong."
  @spec in_place?(part()) :: boolean()
  def in_place?(%{result: result}),
    do: result in [:restored, :written, :unproven, :unchanged]

  @doc """
  Prints `review`, its sentences, and asks `question` at the terminal, whose default is no. A kit
  of another installation is said first, with both names.
  """
  @spec confirmed?(run(), [String.t() | nil], String.t()) :: boolean()
  def confirmed?(run, review, question) do
    [first | more] = [other(run) | review] |> Enum.reject(&is_nil/1)
    Output.before_question(Output.outcome(:warning, first, Enum.join(more, "\n")))
    Terminal.confirm_at_terminal(question) == true
  end

  defp other(%{installation: name, kit: %{installation: name}}), do: nil

  defp other(run),
    do:
      "The recovery kit is of the installation #{run.kit.installation}, and you restore its keys " <>
        "into #{run.installation}."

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

  defp same_names(run, work, lease) do
    names = Map.take(run.names, @names)

    with {:ok, again} <- run.names_again.(),
         ^names <- Map.take(again, @names) do
      work.(lease)
    else
      {:error, message} ->
        {:error, message <> " ehosctl did not change this key."}

      _others ->
        {:error,
         "EHOS changed while ehosctl waited for your answer, and reads a key from another place " <>
           "or by another id. ehosctl did not change the key. Run the command again."}
    end
  end

  @doc """
  `:ok` while this run holds the Lease, asked before each step that changes the cluster. It asks the
  cluster too: after a Mac slept, the clock of this computer alone can still say yes.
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
