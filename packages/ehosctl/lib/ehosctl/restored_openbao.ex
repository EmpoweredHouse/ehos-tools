defmodule Ehosctl.RestoredOpenBao do
  @moduledoc """
  Puts OpenBao's key of a recovery kit back into its Secret, for `ehosctl server restore-keys`
  (T-69).

  OpenBao reads its key when it starts, and only then. So a sealed OpenBao is restarted with the key
  of the kit, and the answer after the restart says whether the key is right. An OpenBao that is
  unsealed goes on with the key that it started with, whatever its Secret holds: the key is
  written, and nothing is restarted, since a wrong key would then seal it.

  `run/1` asks first, and does nothing on any answer but yes. Each key that it replaces stays in the
  cluster under a name of its own (`Ehosctl.KeySecret.kept_name/2`), and is never put back. With
  the Secret gone, the file in OpenBao's pod can be the last copy of the key, which the new Secret
  writes over: that file is kept first (`Ehosctl.MountedKey`). Where no revision of EHOS is
  deployed, it writes and restarts nothing: OpenBao reads the key once EHOS is installed again.
  """

  alias Ehosctl.ComponentPod
  alias Ehosctl.KeySecret
  alias Ehosctl.MountedKey
  alias Ehosctl.RestoredKey

  @component "openbao"
  @every 3_000
  @start_within 180_000
  # OpenBao tries its key again every 5 seconds.
  @sealed_for 30_000

  @doc """
  Puts the key back, as the moduledoc says. An error names what ehosctl did before it.
  """
  @spec run(RestoredKey.run()) :: RestoredKey.outcome()
  def run(run) do
    fields = RestoredKey.fields(run, :openbao)

    with {:ok, seen} <- seen(run),
         {:ok, seen} <- mounted(run, seen, fields) do
      done(seen |> change(fields) |> uninstalled(run), run, seen, fields)
    end
  end

  defp seen(run) do
    with {:ok, secret} <- KeySecret.read(run.target, run.names.seal),
         {:ok, pods} <- ComponentPod.all(run.target, @component),
         {:ok, status} <- status(run.target, pods.running),
         do: {:ok, %{secret: secret, status: status, uids: pods.uids, mounted: []}}
  end

  defp status(_target, []), do: {:ok, :stopped}

  defp status(target, [pod | _others]) do
    case asked(target, pod) do
      nil ->
        {:error,
         "OpenBao runs, but does not say whether it is sealed. Make sure that the tunnel is " <>
           "open, and run the command again."}

      status ->
        {:ok, status}
    end
  end

  # `bao status` exits with 2 when OpenBao is sealed.
  defp asked(target, pod) do
    with {output, exit} when exit in [0, 2] <-
           ComponentPod.exec(target, @component, pod.name, ["bao", "status", "-format=json"]),
         [json] <- Regex.run(~r/^\{.*^\}/ms, output),
         {:ok, %{"sealed" => sealed?}} when is_boolean(sealed?) <- JSON.decode(json) do
      if sealed?, do: :sealed, else: :unsealed
    else
      _no_answer -> nil
    end
  end

  # Only with no Secret can the file be the last copy: while there is one, the kubelet writes it
  # into the file. A pod that runs has the file, so none found is a file that was not read. With no
  # pod at all, as after an uninstall, the kubelet has removed the file.
  defp mounted(_run, %{secret: nil, uids: []} = seen, _fields), do: {:ok, seen}

  defp mounted(run, %{secret: nil} = seen, fields) do
    case {MountedKey.hashes(run.server.()), seen.status} do
      {{:error, :unread}, _status} -> {:ok, %{seen | mounted: :unread}}
      {{:ok, []}, status} when status != :stopped -> {:ok, %{seen | mounted: :unread}}
      {{:ok, mounted}, _status} -> {:ok, %{seen | mounted: other_than(mounted, fields)}}
    end
  end

  defp mounted(_run, seen, _fields), do: {:ok, seen}

  # A previous key that the kit does not have goes with the old file too, so all fields count.
  defp other_than(mounted, fields) do
    hashes = KeySecret.hashes(fields)
    Enum.reject(mounted, &(&1.hashes == hashes))
  end

  defp change(%{secret: secret, status: status}, fields) do
    case {RestoredKey.holds?(secret, fields), status} do
      {true, :unsealed} -> :none
      {true, _status} -> :restart
      {false, :unsealed} -> :write
      {false, _status} -> :write_and_restart
    end
  end

  # T-69: the chart's workloads can be gone, so nothing is restarted.
  defp uninstalled(change, run) do
    case {RestoredKey.installed?(run), change} do
      {true, change} -> change
      {false, :restart} -> :in_place
      {false, :none} -> :none
      {false, _write} -> :write_only
    end
  end

  defp done(:in_place, run, _seen, _fields),
    do:
      {:ok,
       part(run, :unchanged, [], [
         "The Secret #{place(run)} holds OpenBao's key of the kit already. OpenBao reads it when " <>
           "it starts, once EHOS is installed again."
       ])}

  defp done(:none, run, _seen, _fields),
    do:
      {:ok,
       part(run, :unchanged, [], [
         "The Secret #{place(run)} holds OpenBao's key of the kit already, and OpenBao is " <>
           "unsealed. ehosctl did not change it. OpenBao can still work with a key from before: " <>
           "only a restart tests this one."
       ])}

  defp done(change, run, seen, fields) do
    if RestoredKey.confirmed?(run, review(change, run, seen), question(change)),
      do: RestoredKey.held(run, &changed(change, run, seen, fields, &1)),
      else:
        {:ok,
         part(run, :declined, [], ["ehosctl did not change OpenBao's key, as you answered."])}
  end

  defp review(change, run, seen),
    do: [
      state(seen.status) <> " " <> secret_state(change, run, seen),
      mounted_state(seen.mounted),
      then(change),
      if(unpaired?(run), do: unpaired())
    ]

  defp state(:sealed),
    do: "OpenBao is sealed: it could not open its data with the key that it has."

  defp state(:unsealed), do: "OpenBao is unsealed: it works with the key that it started with."
  defp state(:stopped), do: "OpenBao does not run."

  defp secret_state(:restart, run, _seen),
    do: "Its Secret #{place(run)} holds the key of the kit already."

  defp secret_state(_write, run, %{secret: nil}),
    do: "Its Secret #{place(run)} is not in the cluster."

  defp secret_state(_write, run, %{secret: %{data: data}}) when data == %{},
    do: "Its Secret #{place(run)} is empty."

  defp secret_state(_write, run, _seen),
    do:
      "Its Secret #{place(run)} holds another key than the kit. ehosctl keeps that key under " <>
        "another name first."

  defp mounted_state([]), do: nil

  defp mounted_state(:unread),
    do:
      "OpenBao's pod can hold the last copy of its key, and ehosctl could not read it on the " <>
        "server, for which it needs the state passphrase and your SSH key. If you continue, that " <>
        "copy is lost. If the kit is not of this installation, " <>
        "nobody can then open OpenBao's data after a restart. Answer no, unless you are sure of " <>
        "the kit."

  defp mounted_state([_ | _]),
    do:
      "OpenBao's pod holds the last copy of its key, which is not the same as the kit's. ehosctl " <>
        "keeps that copy in the cluster first."

  defp then(:write), do: "ehosctl does not restart OpenBao. Only a restart tests the new key."

  defp then(:write_only),
    do:
      "EHOS is not installed, so ehosctl restarts nothing. Only OpenBao's start, once EHOS is " <>
        "installed again, tests the key."

  defp then(_restart), do: "ehosctl then restarts OpenBao, and says whether it is unsealed."

  defp question(:restart), do: "Restart OpenBao?"
  defp question(write) when write in [:write, :write_only], do: "Write OpenBao's key of the kit?"
  defp question(:write_and_restart), do: "Write OpenBao's key of the kit, and restart OpenBao?"

  # The person can take an hour to answer, so all that the question said is read again.
  defp changed(change, run, seen, fields, lease) do
    with {:ok, now} <- seen(run),
         :ok <- same(seen, now),
         # A pod that started while the person thought is one from before the restart.
         seen = %{seen | uids: now.uids},
         {:ok, kept} <- kept(run, seen),
         {:ok, _written} <-
           RestoredKey.after_keeping(kept, write(change, run, seen, fields, lease)) do
      ended = restarted(change, run, seen, lease)
      {:ok, part(run, result(ended), kept, said(ended, run))}
    end
  end

  defp same(seen, now) do
    if version(seen) == version(now) and seen.status == now.status,
      do: :ok,
      else:
        {:error,
         "OpenBao or its Secret changed while ehosctl waited for your answer. ehosctl did not " <>
           "change OpenBao's key. Run the command again."}
  end

  defp version(%{secret: nil}), do: nil
  defp version(%{secret: secret}), do: secret.version

  defp kept(run, %{secret: nil, mounted: [_ | _] = mounted}) do
    Enum.reduce_while(mounted, {:ok, []}, fn pod, {:ok, kept} ->
      case kept_mounted(run, pod) do
        {:ok, name} -> {:cont, {:ok, [name | kept]}}
        error -> {:halt, RestoredKey.after_keeping(kept, error)}
      end
    end)
  end

  defp kept(_run, %{secret: nil}), do: {:ok, []}

  # `:restart` replaces nothing, and an empty Secret holds nothing.
  defp kept(run, %{secret: %{data: data} = secret}) do
    if data == %{} or RestoredKey.holds?(secret, RestoredKey.fields(run, :openbao)),
      do: {:ok, []},
      else:
        with({:ok, name} <- KeySecret.keep(run.target, run.names.seal, data), do: {:ok, [name]})
  end

  defp kept_mounted(run, %{uid: uid, hashes: hashes}) do
    name = KeySecret.kept_name_of(run.names.seal, hashes)
    :ok = MountedKey.keep(run.server.(), uid, name)
    with :ok <- KeySecret.holds(run.target, name, hashes), do: {:ok, name}
  end

  defp write(:restart, _run, _seen, _fields, _lease), do: {:ok, :none}

  defp write(_change, run, seen, fields, lease) do
    with :ok <- RestoredKey.still_held(lease),
         :ok <- put(run, seen.secret, fields),
         do: {:ok, :written}
  end

  defp put(run, nil, fields),
    do: KeySecret.create(run.target, run.names.seal, @component, fields)

  # A previous key that the kit does not have goes: the cluster names no id for it, or the ids
  # would differ.
  defp put(run, secret, fields),
    do: KeySecret.replace(run.target, secret, Map.merge(%{"previous" => nil}, fields))

  defp restarted(:write, _run, _seen, _lease), do: :written
  defp restarted(:write_only, _run, _seen, _lease), do: :written_only

  defp restarted(_restart, run, seen, lease) do
    with :ok <- RestoredKey.still_held(lease),
         :ok <- ComponentPod.restart(run.target, @component) do
      Ehosctl.Output.progress("Waiting for OpenBao to start")
      waited(run.target, seen.uids, now(), nil)
    else
      {:error, message} -> {:not_restarted, message}
    end
  end

  defp result({:not_restarted, _message}), do: :not_restarted
  defp result(:written_only), do: :written
  defp result(result), do: result

  # Only a pod from after the restart has read the new key.
  defp waited(target, before, started, sealed_since) do
    case {answer(target, before), sealed_since} do
      {:unsealed, _since} ->
        :restored

      {:sealed, nil} ->
        again(target, before, started, now())

      # No answer says nothing of the key: the tunnel can have closed.
      {answer, since} ->
        cond do
          answer == :sealed and now() - since >= @sealed_for -> :sealed
          now() - started >= @start_within -> :not_started
          true -> again(target, before, started, since)
        end
    end
  end

  defp again(target, before, started, sealed_since) do
    :ok = Ehosctl.Clock.current().sleep(@every)
    waited(target, before, started, sealed_since)
  end

  defp answer(target, before) do
    with {:ok, %{running: running}} <- ComponentPod.all(target, @component),
         %{} = pod <- Enum.find(running, &(&1.uid not in before)),
         do: asked(target, pod)
  end

  defp now, do: Ehosctl.Clock.current().monotonic()

  defp said(:restored, run),
    do: [
      "The Secret #{place(run)} holds OpenBao's key of the kit. OpenBao started with it, and is " <>
        "unsealed."
    ]

  defp said(:written, run),
    do: [
      "The Secret #{place(run)} holds OpenBao's key of the kit. ehosctl did not restart OpenBao, " <>
        "which still works with the key that it started with. Only a restart tests the new key."
    ]

  defp said(:written_only, run),
    do: [
      "The Secret #{place(run)} holds OpenBao's key of the kit. OpenBao reads it when it starts, " <>
        "once EHOS is installed again, and only that tests it."
    ]

  defp said(:sealed, run),
    do: [
      "The Secret #{place(run)} holds OpenBao's key of the kit. OpenBao started with it, and is " <>
        "still sealed: the key does not open OpenBao's data. Restore the kit of the " <>
        "installation that the data is from.",
      if(unpaired?(run), do: unpaired())
    ]

  defp said(:not_started, run),
    do: [
      "The Secret #{place(run)} holds OpenBao's key of the kit, but OpenBao did not start in 3 " <>
        "minutes. Run the command again: it says whether OpenBao is unsealed."
    ]

  defp said({:not_restarted, message}, run),
    do: [
      "The Secret #{place(run)} holds OpenBao's key of the kit, but OpenBao can still run with " <>
        "the key from before.",
      message,
      "Run the command again."
    ]

  defp unpaired?(run),
    do: Enum.any?(run.kit.keys, &match?(%{name: "openbao-previous", id: nil}, &1))

  defp unpaired,
    do:
      "The kit holds a previous key with no id, so the id of the current key can be wrong. If " <>
        "OpenBao stays sealed with the right kit, set `secrets.seal.currentKeyId` to the id of " <>
        "the current key, and `secrets.seal.previousKeyId` to the id of the previous key."

  defp place(run), do: KeySecret.place(run.names.seal)

  defp part(run, result, kept, said),
    do: %{
      key: :openbao,
      secret: run.names.seal,
      result: result,
      kept: kept,
      said: said,
      to_do: []
    }
end
