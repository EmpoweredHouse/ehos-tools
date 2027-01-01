defmodule Ehosctl.InstallLease do
  @moduledoc """
  The installation's Lease (T-58, T-65): every command that installs EHOS's chart holds it from
  after its question until its work on the cluster ends, `server backup` while it copies the
  database, and `server restore-keys` while it writes a key, so that two of them never run at once
  on one installation, from two computers. The second is refused before it changes anything, or
  before it changes that key for `restore-keys`, which takes the Lease for each key. What only reads
  after an install, such as `Ehosctl.RecoveryCheck.compared/3`, runs once the Lease is free.

  `held/3` takes the Lease, runs the command's work and frees it, however the work ends. While
  the work runs, a process of its own renews the Lease every 30 seconds for 120. The platform
  asks `check/1` before each step that changes the cluster: it answers no once the last renewal
  that passed is 90 seconds old, before any other run can take the expired Lease. The time the
  computer slept counts too.
  """

  alias Ehosctl.Refusal
  alias EhosPlatform.Shell

  @duration 120
  @renew_every 30_000
  @deadline 90_000

  @enforce_keys [:holder, :renewer, :renewed, :platform]
  defstruct @enforce_keys

  @typedoc """
  A Lease this run holds: its holder, the process that renews it, the time of the last renewal
  that passed (on the monotonic clock and as the time of day, both in milliseconds, in an atomics
  the renewer writes), and the platform's options.
  """
  @type t :: %__MODULE__{
          holder: String.t(),
          renewer: pid(),
          renewed: :atomics.atomics_ref(),
          platform: keyword()
        }

  @doc """
  Takes the installation's Lease, runs `work` with it, and frees it once `work` returned or
  raised. Refused, with nothing run, while another run holds it. `opts` may name `:renew_every`,
  the milliseconds between two renewals.
  """
  @spec held(String.t(), keyword(), (t() -> Ehosctl.Command.result())) ::
          Ehosctl.Command.result()
  def held(name, opts, work) do
    platform = Ehosctl.Install.platform_options(name, opts)
    every = Keyword.get(opts, :renew_every, @renew_every)
    # The deadline counts from before the Lease is written, as the cluster's expiry does.
    at = reading()
    platform |> taken(holder(), {name, opts}) |> working(platform, {name, every, at}, work)
  end

  # The `after` is entered as soon as the Lease is taken, so it is freed however the work ends.
  defp working({:ok, version, holder}, platform, {name, every, at}, work) do
    lease = started(platform, holder, version, {every, at})
    # A stop of ehosctl frees it too, once the programs the command started have ended (T-72).
    held = Ehosctl.Stopping.current().holding(lease.renewer, fn -> freed(lease, name) end)

    try do
      work.(lease)
    after
      freed(lease, name)
      Ehosctl.Stopping.current().released(held)
    end
  end

  defp working(refused, _platform, _name, _work), do: refused

  @doc """
  `:ok` while this run still holds the Lease, `{:error, message}` once it lost it: its renewer
  stopped, or its last renewal that passed is 90 seconds old. It asks only the clocks of this
  computer; `confirm/1` asks the cluster.
  """
  @spec check(t()) :: :ok | {:error, String.t()}
  def check(%__MODULE__{} = lease) do
    if Process.alive?(lease.renewer) and age(lease.renewed) < @deadline,
      do: :ok,
      else:
        {:error,
         "This run lost the installation's Lease: it could not renew it in time, and another " <>
           "ehosctl command may run now."}
  end

  # The monotonic clock stops while the computer sleeps, on macOS and Linux, and the time of day can
  # be set back: the larger of the two ages counts, so neither alone keeps a lost Lease.
  defp age(renewed) do
    {monotonic, time} = reading()
    max(monotonic - :atomics.get(renewed, 1), time - :atomics.get(renewed, 2))
  end

  defp reading,
    do: {clock().monotonic(), DateTime.to_unix(clock().now(), :millisecond)}

  defp put_renewed(renewed, {monotonic, time}) do
    :atomics.put(renewed, 1, monotonic)
    :atomics.put(renewed, 2, time)
  end

  @doc """
  `:ok` when the cluster's Lease names this run now and has not expired. It asks the cluster, which
  `check/1` does not: `check/1` trusts the clocks of this computer, so it can answer yes for a
  Lease that another run took, when the clocks of the two computers differ or a person deleted
  the Lease.
  """
  @spec confirm(t()) ::
          :ok | {:error, Ehosctl.Output.kind(), Ehosctl.Failure.message()}
  def confirm(%__MODULE__{holder: holder} = lease) do
    case lease().read(lease.platform) do
      {:ok, held} ->
        if live?(held, holder, clock().now()),
          do: :ok,
          else:
            {:error, :failed,
             "This run lost the installation's Lease, and another ehosctl command may run now."}

      {:error, message} ->
        {:error, :failed, Ehosctl.PlatformReport.failure(message)}
    end
  end

  defp live?(%{holder: holder} = lease, holder, now), do: not expired?(lease, now)
  defp live?(_another_or_none, _holder, _now), do: false

  # A random id of the run, which tells two runs of one computer apart, and who runs it.
  defp holder do
    id = 6 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)
    user = Ehosctl.SystemEnv.current().all()["USER"] || "someone"
    "#{id} #{user}@#{Ehosctl.OS.current().hostname()}"
  end

  defp taken(platform, holder, {name, opts}) do
    with {:ok, lease} <- read(platform, name),
         {:ok, version} <-
           lease
           |> taking(clock().now())
           |> deletable(name, opts)
           |> written(platform, holder, name),
         do: {:ok, version, holder}
  end

  defp taking(nil, _now), do: :create

  defp taking(%{holder: nil} = lease, _now), do: {:replace, lease.version}

  defp taking(lease, now) do
    cond do
      expired?(lease, now) -> {:replace, lease.version}
      ahead?(lease, now) -> {:refused, :clock, lease}
      true -> {:refused, :held, lease}
    end
  end

  # A Lease renewed ahead of this computer's clock cannot be shown to be live or dead from here:
  # the refusal names the command that deletes it, for the person who knows its run ended,
  # and only at the version this run read, so a renewal since keeps it.
  defp deletable({:refused, :clock, lease}, name, opts),
    do: {:refused, {:clock, delete_command(lease, name, opts)}, lease}

  defp deletable(decision, _name, _opts), do: decision

  defp delete_command(lease, name, opts) do
    [namespace, lease_name] = String.split(EhosPlatform.InstallLease.place(), "/")
    kubeconfig = Shell.word(Path.join([Ehosctl.Server.home(opts), name, "kubeconfig"]))

    Ehosctl.KubectlDelete.command(
      "kubectl --kubeconfig #{kubeconfig} --context #{Shell.word("ehos-" <> name)}",
      "/apis/coordination.k8s.io/v1/namespaces/#{namespace}/leases/#{lease_name}",
      %{"resourceVersion" => lease.version}
    )
  end

  defp expired?(%{renewed: nil}, _now), do: true

  defp expired?(lease, now),
    do: DateTime.compare(DateTime.add(lease.renewed, lease.duration || @duration), now) == :lt

  defp ahead?(lease, now),
    do: DateTime.diff(lease.renewed, now) > (lease.duration || @duration)

  defp written({:refused, why, lease}, _platform, _holder, name), do: refused(why, lease, name)

  defp written(:create, platform, holder, name),
    do: platform |> lease().create(spec(holder)) |> settled(platform, holder, name)

  defp written({:replace, version}, platform, holder, name),
    do: platform |> lease().replace(spec(holder), version) |> settled(platform, holder, name)

  defp settled({:ok, version}, _platform, _holder, _name), do: {:ok, version}

  # Refused, or with no answer: what the Lease holds now says whether the write went through.
  defp settled(answer, platform, holder, name) do
    case {answer, read(platform, name)} do
      {_answer, {:ok, %{holder: ^holder, version: version}}} -> {:ok, version}
      {:conflict, {:ok, lease}} when lease != nil -> refused(:held, lease, name)
      {:conflict, {:ok, nil}} -> refused(:held, %{holder: nil, renewed: nil}, name)
      {{:error, message}, _read} -> {:error, :failed, Ehosctl.PlatformReport.failure(message)}
      {:conflict, error} -> error
    end
  end

  defp read(platform, name) do
    case lease().read(platform) do
      {:ok, lease} ->
        {:ok, lease}

      {:error, message} ->
        {:error, :failed,
         message
         |> EhosPlatform.Failure.within("ehosctl could not read the Lease of #{name}: ", "")
         |> Ehosctl.PlatformReport.failure()}
    end
  end

  defp refused(:held, lease, name),
    do:
      {:error, :refused,
       "Another ehosctl command runs on #{name}: #{holder_said(lease)} holds the " <>
         "installation's Lease#{until(lease)}. ehosctl changed nothing. Run the command again " <>
         "once that command ended."}

  defp refused({:clock, command}, lease, name),
    do:
      {:error, :refused,
       Ehosctl.Failure.new("ehosctl changed nothing.",
         reason:
           "#{holder_said(lease)} renewed the Lease of #{name} at " <>
             "#{Ehosctl.Output.date(lease.renewed)}, later than the clock of this computer.",
         advice:
           "Set the clocks of both computers to the right time, then run the command again. If " <>
             "the command on that computer ended without freeing the Lease, delete the Lease " <>
             "first. Kubernetes refuses this delete once that command renewed the Lease again:",
         to_do: [command]
       )}

  defp holder_said(%{holder: nil}), do: "another run"
  defp holder_said(%{holder: holder}), do: Refusal.shown(holder)

  defp until(%{renewed: nil}), do: ""

  defp until(lease),
    do:
      " until #{Ehosctl.Output.date(DateTime.add(lease.renewed, lease.duration || @duration))}, " <>
        "unless it renews it"

  defp spec(holder), do: %{holder: holder, renewed: clock().now(), duration: @duration}

  defp started(platform, holder, version, {every, at}) do
    renewed = :atomics.new(2, signed: true)
    put_renewed(renewed, at)
    run = self()

    # Not linked: a renewer that fails leaves the run to be refused at its next step, and a run
    # that ends, the renewer sees through its monitor.
    {:ok, renewer} =
      Task.start(fn ->
        Process.monitor(run)

        renewing(%{
          platform: platform,
          holder: holder,
          version: version,
          renewed: renewed,
          every: every
        })
      end)

    %__MODULE__{holder: holder, renewer: renewer, renewed: renewed, platform: platform}
  end

  defp renewing(state) do
    receive do
      {:stop, from, ref} ->
        send(from, {ref, state.version})

      {:DOWN, _ref, :process, _run, _reason} ->
        # The run ended without freeing the Lease, as a raise in a process it started can.
        _freed = lease().replace(state.platform, spec(nil), state.version)
    after
      state.every -> state |> renewed() |> renewing_on()
    end
  end

  defp renewing_on({:ok, state}), do: renewing(state)
  defp renewing_on(:lost), do: :lost

  defp renewed(state) do
    at = reading()
    spec = spec(state.holder)

    case lease().replace(state.platform, spec, state.version) do
      {:ok, version} -> renewal_passed(state, version, at)
      _refused_or_failed -> reread(state, spec, at)
    end
  end

  # A renewal that went through with no answer holds the Lease from when it was written. A Lease
  # that still holds an earlier renewal of this run is renewed again at once, at the version read;
  # until a write passes, the deadline stays where it was. A Lease another run took is lost.
  defp reread(state, spec, at) do
    case lease().read(state.platform) do
      {:ok, %{holder: holder} = lease} when holder == state.holder ->
        own_read(state, lease, at, written?(lease, spec))

      {:ok, _another_or_none} ->
        :lost

      {:error, _message} ->
        {:ok, state}
    end
  end

  defp own_read(state, lease, at, true), do: renewal_passed(state, lease.version, at)
  defp own_read(state, lease, _at, false), do: renewed_again(state, lease.version)

  # Once only: a write that fails again is tried at the next renewal.
  defp renewed_again(state, version) do
    at = reading()

    case lease().replace(state.platform, spec(state.holder), version) do
      {:ok, version} -> renewal_passed(state, version, at)
      _refused_or_failed -> {:ok, %{state | version: version}}
    end
  end

  defp written?(%{renewed: nil}, _spec), do: false
  defp written?(lease, spec), do: DateTime.compare(lease.renewed, spec.renewed) == :eq

  defp renewal_passed(state, version, at) do
    put_renewed(state.renewed, at)
    {:ok, %{state | version: version}}
  end

  defp freed(lease, name) do
    ref = Process.monitor(lease.renewer)
    send(lease.renewer, {:stop, self(), ref})

    receive do
      {^ref, version} ->
        Process.demonitor(ref, [:flush])
        free(lease, version, name)

      {:DOWN, ^ref, :process, _renewer, _reason} ->
        # The Lease was lost, or the renewer failed while the Lease may still name this run: the
        # Lease says which, and one still this run's is freed at the version read.
        lease.platform |> lease().read() |> changed_free(lease, name)
    end
  end

  defp free(lease, version, name) do
    lease.platform |> lease().replace(spec(nil), version) |> free_answer(lease, name)
  end

  defp free_answer({:ok, _version}, _lease, _name), do: :ok

  # Changed since the last renewal ehosctl knows of: a renewal that went through unanswered, or
  # another run that took the expired Lease. The Lease says which.
  defp free_answer(:conflict, lease, name),
    do: lease.platform |> lease().read() |> changed_free(lease, name)

  defp free_answer({:error, _message}, _lease, name), do: unfreed(name)

  defp changed_free({:ok, %{holder: holder, version: version}}, %{holder: holder} = lease, name) do
    case lease().replace(lease.platform, spec(nil), version) do
      {:ok, _version} -> :ok
      _refused_or_failed -> unfreed(name)
    end
  end

  defp changed_free({:ok, nil}, _lease, _name), do: :ok
  defp changed_free({:ok, %{holder: nil}}, _lease, _name), do: :ok

  defp changed_free({:ok, _another}, _lease, name) do
    Ehosctl.Output.warn(
      "ehosctl lost the Lease of #{name} before this command ended.",
      "Another ehosctl command took it, and may change #{name} now."
    )
  end

  defp changed_free({:error, _message}, _lease, name), do: unfreed(name)

  defp unfreed(name) do
    Ehosctl.Output.warn(
      "ehosctl could not free the Lease of #{name}.",
      "Another ehosctl command on #{name} is refused until it expires, in 2 minutes."
    )
  end

  defp lease, do: Ehosctl.ClusterLease.current()
  defp clock, do: Ehosctl.Clock.current()
end
