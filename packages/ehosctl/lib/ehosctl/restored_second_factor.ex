defmodule Ehosctl.RestoredSecondFactor do
  @moduledoc """
  Puts the key of second factors of a recovery kit back into its Secret, for `ehosctl server
  restore-keys` (T-69), and restarts governance, which reads the key when it starts. Where no
  revision of EHOS is deployed, it restarts nothing: governance reads the key once EHOS is
  installed again.

  governance says whether its key is right before anything is asked: it tries the key on the phone
  that was added last. When the key is right and is not the kit's, `run/1` refuses, since the key of
  the kit would then refuse the codes of the phones. After the restart it asks governance again.
  A key that is replaced stays in the cluster under a name of its own. So does the key that
  governance runs with, when its Secret is gone or holds another: a restart would lose the last copy.
  """

  alias Ehosctl.ComponentPod
  alias Ehosctl.KeySecret
  alias Ehosctl.OwnKeyCommands
  alias Ehosctl.RestoredKey

  @component "governance"
  @field "second-factor-key"
  @every 3_000
  # The migrations wait up to 3 minutes for the database before governance starts.
  @start_within 300_000

  # Run by `bin/ehos eval` in governance's container. The key itself is asked only when it is the
  # last copy, and comes back on kubectl's own connection.
  @check "Ehos.Release.check_second_factor_key()"
  @running_hash ~S|IO.puts("\nsecond_factor_running: " <> Base.encode16(:crypto.hash(:sha256, System.get_env("SECOND_FACTOR_KEY", "")), case: :lower))|
  @running_key ~S|IO.puts("\nsecond_factor_running: " <> Base.encode64(System.get_env("SECOND_FACTOR_KEY", "")))|

  @doc "Puts the key back, as the moduledoc says. An error names what ehosctl did before it."
  @spec run(RestoredKey.run()) :: RestoredKey.outcome()
  def run(run) do
    with {:ok, seen} <- seen(run),
         do: done(seen |> change(key(run)) |> uninstalled(run, seen), run, seen)
  end

  # The kit holds the text that the Secret does, Base64 already.
  defp key(run), do: run |> RestoredKey.fields(:second_factor) |> Map.fetch!(@field)

  defp seen(run) do
    with {:ok, secret} <- KeySecret.read(run.target, run.names.second_factor),
         {:ok, pods} <- ComponentPod.all(run.target, @component) do
      pod = ready_first(pods.running)

      {:ok,
       %{
         secret: secret,
         held: secret && secret.data[@field],
         pod: pod,
         uids: pods.uids,
         answer: answer(run.target, pod),
         running: running(run.target, pod)
       }}
    end
  end

  defp ready_first(pods), do: Enum.find(pods, List.first(pods), & &1.ready?)

  # An answer that is none of the three can hold a phone's encrypted secret, so it is not shown.
  defp answer(_target, nil), do: :stopped

  defp answer(target, pod) do
    with {output, 0} <- evaluated(target, pod, @check),
         [_line, answer] <-
           Regex.run(~r/^second_factor_key: (right|wrong|no_phone)\s*$/m, output) do
      Map.fetch!(%{"right" => :right, "wrong" => :wrong, "no_phone" => :no_phone}, answer)
    else
      {output, _status} when is_binary(output) ->
        if output =~ "UndefinedFunctionError", do: :no_check, else: :unknown

      _no_answer ->
        :unknown
    end
  end

  # The SHA-256 of the key that governance started with, which its Secret need not hold any more.
  defp running(_target, nil), do: nil

  defp running(target, pod) do
    with {output, 0} <- evaluated(target, pod, @running_hash),
         [_line, hash] <- Regex.run(~r/^second_factor_running: ([0-9a-f]{64})\s*$/m, output) do
      hash
    else
      _unread -> nil
    end
  end

  defp evaluated(target, pod, expression),
    do: ComponentPod.exec(target, @component, pod.name, ["bin/ehos", "eval", expression])

  defp change(seen, key) do
    in_secret? = seen.held == key
    change(seen.answer, in_secret?, seen.running && seen.running == KeySecret.sha256(key))
  end

  # The answer of governance, whether the Secret holds the kit's key, and whether governance runs
  # with it (`nil` when it did not say).
  defp change(:right, _in_secret?, nil), do: :unread
  defp change(:right, true, true), do: :none
  defp change(:wrong, _in_secret?, true), do: :wrong
  defp change(_not_wrong, false, true), do: :write
  defp change(:right, _in_secret?, _runs?), do: :refuse
  defp change(_unproven, true, true), do: :none
  defp change(_not_right, true, _runs?), do: :restart
  defp change(_not_right, false, _runs?), do: :write_and_restart

  # T-69: the chart's workloads can be gone, so nothing is restarted. A governance that still runs
  # answers as where EHOS is installed, and the key it runs with is kept before the uninstall ends.
  defp uninstalled(change, run, seen) do
    case {RestoredKey.installed?(run), change, running_key(seen)} do
      {false, :restart, :only_copy} -> :keep_running
      {false, change, :unread} when change in [:restart, :write_and_restart] -> :unread_running
      {false, :unread, _running} -> :unread_running
      {false, :restart, _running} -> :in_place
      {false, :write_and_restart, _running} -> :write_only
      {_installed?, change, _running} -> change
    end
  end

  # What is known of the key that a governance still running has.
  defp running_key(%{pod: nil}), do: :none
  defp running_key(%{running: nil}), do: :unread

  defp running_key(seen) do
    if only_copy?(seen), do: :only_copy, else: :in_secret
  end

  # The step that installs EHOS again removes the pod: its key can be the last copy. So the part
  # holds the command's next step back.
  defp done(:unread_running, run, _seen),
    do:
      {:ok,
       run
       |> part(:refused, [], [
         "governance still runs, but ehosctl could not read the key of second factors that it " <>
           "runs with. That key can be its last copy, and removing the pod of governance, as " <>
           "the end of an uninstall or an install does, loses it. ehosctl did not change the " <>
           "key. Do not remove the pod before you know that key. Run this command again."
       ])
       |> Map.put(:holds_next_step, true)}

  defp done(:in_place, run, _seen),
    do:
      {:ok,
       part(run, :unchanged, [], [
         "The Secret #{place(run)} holds the kit's key of second factors already. governance " <>
           "reads it when it starts, once EHOS is installed again."
       ])}

  defp done(:none, run, seen),
    do:
      {:ok,
       part(run, :unchanged, [], [
         "The Secret #{place(run)} holds the kit's key of second factors already, and governance " <>
           "runs with it. ehosctl did not change it.",
         proof(seen.answer)
       ])}

  # The key that is right can be another than the kit's, and in no Secret.
  defp done(:unread, run, _seen),
    do:
      {:ok,
       part(run, :refused, [], [
         "governance runs with a key of second factors that is right, but ehosctl could not read " <>
           "which key it is. ehosctl did not change the key of second factors. Do not restart " <>
           "governance, which can have the last copy of that key. Run the command again."
       ])}

  defp done(:wrong, run, seen),
    do:
      {:ok,
       part(run, :wrong, [], [
         "governance runs with the kit's key of second factors already, and the key does not read " <>
           "the phone that was added last. ehosctl did not change its Secret. Restore the kit of " <>
           "the installation that governance's database is from.",
         wrong_secret(run, seen)
       ])}

  defp done(:refuse, run, seen),
    do: {:ok, refused(run, only_copy?(seen), seen)}

  defp done(change, run, seen) do
    if RestoredKey.confirmed?(run, review(change, run, seen), question(change)),
      do: RestoredKey.held(run, &changed(change, run, seen, &1)),
      else:
        {:ok,
         part(run, :declined, [], [
           "ehosctl did not change the key of second factors, as you answered."
         ])}
  end

  defp wrong_secret(run, %{held: nil}),
    do: "The Secret #{place(run)} holds no key, and governance cannot start again without one."

  defp wrong_secret(run, seen) do
    if only_copy?(seen), do: "The Secret #{place(run)} holds another key than the kit."
  end

  # Whether governance runs with a key that its Secret does not hold.
  defp only_copy?(%{running: nil}), do: false
  defp only_copy?(%{held: nil}), do: true
  defp only_copy?(%{held: held, running: running}), do: KeySecret.sha256(held) != running

  defp refused(run, false, _seen),
    do:
      part(run, :refused, [], [
        "governance runs with another key of second factors than the kit's, and that key is right: " <>
          "it reads the phone that was added last. ehosctl did not change it."
      ])

  defp refused(run, true, seen) do
    part = refused(run, false, seen)

    %{
      part
      | said:
          part.said ++
            [
              "Do not restart governance: the Secret #{place(run)} does not hold that key, and " <>
                "governance has the last copy. First put it back in the Secret."
            ],
        to_do: [OwnKeyCommands.running_second_factor(run, seen.pod.name, seen.secret != nil)]
    }
  end

  defp review(change, run, seen),
    do: [
      state(seen.answer),
      secret_state(change, run, seen),
      running_state(change, seen),
      then(change)
    ]

  defp state(:right), do: "The key of second factors that governance runs with is right."

  defp state(:wrong),
    do:
      "governance runs with a wrong key of second factors: it does not read the phone that was " <>
        "added last."

  defp state(:no_phone),
    do: "Nobody has a phone in EHOS, so nothing proves that a key of second factors is right."

  defp state(:no_check),
    do:
      "This EHOS cannot say whether its key of second factors is right, so ehosctl cannot check " <>
        "the key."

  defp state(:unknown),
    do:
      "governance did not say whether its key of second factors is right, so the key that it has " <>
        "can be right."

  defp state(:stopped),
    do: "governance does not run, so ehosctl cannot check its key of second factors."

  defp secret_state(:restart, run, _seen),
    do:
      "The Secret #{place(run)} holds the key of the kit already, but governance did not start " <>
        "with it."

  defp secret_state(:keep_running, run, _seen),
    do: "The Secret #{place(run)} holds the key of the kit already."

  defp secret_state(_write, run, %{secret: nil}),
    do: "The Secret #{place(run)} is not in the cluster."

  defp secret_state(_write, run, %{secret: %{data: data}}) when data == %{},
    do: "The Secret #{place(run)} is empty."

  defp secret_state(_write, run, _seen),
    do:
      "The Secret #{place(run)} holds another key than the kit. ehosctl keeps that key under " <>
        "another name first."

  defp running_state(:write, _seen), do: "governance runs with the key of the kit already."

  defp running_state(_restart, %{pod: nil}), do: nil

  defp running_state(_restart, %{running: nil}),
    do:
      "ehosctl could not read the key that governance runs with. If its Secret does not hold that " <>
        "key, the restart loses the last copy."

  defp running_state(_restart, seen) do
    if only_copy?(seen),
      do:
        "governance runs with a key that is not in its Secret, and has the last copy. ehosctl " <>
          "keeps that key in the cluster first."
  end

  defp then(:write), do: "ehosctl does not restart governance."

  defp then(:write_only),
    do:
      "EHOS is not installed, so ehosctl restarts nothing. governance reads the key when it " <>
        "starts, once EHOS is installed again."

  defp then(:keep_running),
    do:
      "EHOS is not installed, so ehosctl writes no key and restarts nothing. governance reads the " <>
        "key of the kit when it starts, once EHOS is installed again."

  defp then(_restart),
    do:
      "ehosctl then restarts governance, and asks it again. The console does not answer for a " <>
        "short time."

  defp question(:restart), do: "Restart governance?"
  defp question(:keep_running), do: "Keep the key that governance runs with?"

  defp question(write) when write in [:write, :write_only],
    do: "Write the kit's key of second factors?"

  defp question(:write_and_restart),
    do: "Write the kit's key of second factors, and restart governance?"

  defp changed(change, run, seen, lease) do
    # What is read again names the pods from before the restart, and the one that has the last copy.
    with {:ok, now} <- seen(run),
         :ok <- same(seen, now),
         {:ok, kept} <- kept(change, run, now),
         {:ok, _written} <- RestoredKey.after_keeping(kept, write(change, run, now, lease)) do
      {result, answer} = restarted(change, run, now, lease)
      {:ok, part(run, result, kept, said(result, answer, run))}
    end
  end

  defp same(seen, now) do
    if facts(seen) == facts(now),
      do: :ok,
      else:
        {:error,
         "governance or its Secret changed while ehosctl waited for your answer. ehosctl did not " <>
           "change the key of second factors. Run the command again."}
  end

  defp facts(seen), do: {seen.secret && seen.secret.version, seen.answer, seen.running}

  # Both keys can be there: the one in the Secret, and the one that governance started with.
  defp kept(change, run, seen) do
    with {:ok, kept} <- kept_secret(change, run, seen.secret),
         {:ok, running} <- RestoredKey.after_keeping(kept, kept_pod(change, run, seen)),
         do: {:ok, kept ++ running}
  end

  defp kept_secret(change, run, %{data: data})
       when change not in [:restart, :keep_running] and data != %{} do
    with {:ok, name} <- KeySecret.keep(run.target, run.names.second_factor, data),
         do: {:ok, [name]}
  end

  defp kept_secret(_change, _run, _secret), do: {:ok, []}

  defp kept_pod(change, run, seen) do
    if change != :write and only_copy?(seen),
      do: kept_running(run, seen.pod, seen.running),
      else: {:ok, []}
  end

  defp kept_running(run, pod, hash) do
    with {output, 0} <- evaluated(run.target, pod, @running_key),
         [_line, encoded] <- Regex.run(~r/^second_factor_running: (\S+)\s*$/m, output),
         {:ok, key} <- Base.decode64(encoded),
         true <- KeySecret.sha256(key) == hash,
         {:ok, name} <-
           KeySecret.keep(run.target, run.names.second_factor, %{@field => key}) do
      {:ok, [name]}
    else
      {:error, message} when is_binary(message) ->
        {:error, message}

      _unread ->
        {:error,
         "ehosctl could not read the key that governance runs with, which is its last copy. " <>
           "ehosctl did not change the key of second factors."}
    end
  end

  defp write(change, _run, _seen, _lease) when change in [:restart, :keep_running],
    do: {:ok, :none}

  defp write(_change, run, seen, lease) do
    with :ok <- RestoredKey.still_held(lease),
         :ok <- put(run, seen.secret, %{@field => key(run)}),
         do: {:ok, :written}
  end

  defp put(run, nil, fields),
    do: KeySecret.create(run.target, run.names.second_factor, @component, fields)

  defp put(run, secret, fields), do: KeySecret.replace(run.target, secret, fields)

  defp restarted(:write, _run, %{answer: answer}, _lease), do: proven(answer)
  defp restarted(:write_only, _run, _seen, _lease), do: {:written, nil}
  defp restarted(:keep_running, _run, _seen, _lease), do: {:unchanged, nil}

  defp restarted(_restart, run, seen, lease) do
    with :ok <- RestoredKey.still_held(lease),
         :ok <- ComponentPod.restart(run.target, @component) do
      Ehosctl.Output.progress("Waiting for governance to start")
      checked(run.target, waited(run.target, seen.uids, now()))
    else
      {:error, message} -> {:not_restarted, message}
    end
  end

  # Only a pod from after the restart has read the new key.
  defp waited(target, before, started) do
    case {started_since(target, before), now() - started >= @start_within} do
      {%{} = pod, _late?} ->
        pod

      {nil, true} ->
        nil

      {nil, false} ->
        :ok = Ehosctl.Clock.current().sleep(@every)
        waited(target, before, started)
    end
  end

  defp started_since(target, before) do
    case ComponentPod.all(target, @component) do
      {:ok, %{running: running}} -> Enum.find(running, &(&1.ready? and &1.uid not in before))
      _unread -> nil
    end
  end

  defp now, do: Ehosctl.Clock.current().monotonic()

  defp checked(_target, nil), do: {:not_started, :stopped}

  defp checked(target, pod), do: target |> answer(pod) |> proven()

  defp proven(:right), do: {:restored, :right}
  defp proven(:wrong), do: {:wrong, :wrong}
  defp proven(unproven), do: {:unproven, unproven}

  defp said(:restored, _answer, run),
    do: ["The Secret #{place(run)} holds the kit's key of second factors.", proof(:right)]

  defp said(:unchanged, _answer, run),
    do: [
      "The Secret #{place(run)} holds the kit's key of second factors already. governance reads " <>
        "it when it starts, once EHOS is installed again."
    ]

  defp said(:written, _answer, run),
    do: [
      "The Secret #{place(run)} holds the kit's key of second factors. governance reads it when " <>
        "it starts, once EHOS is installed again, and only that tests it."
    ]

  defp said(:wrong, _answer, run),
    do: [
      "The Secret #{place(run)} holds the kit's key of second factors, and governance started with " <>
        "it. The key does not read the phone that was added last. Restore the kit of the " <>
        "installation that governance's database is from."
    ]

  defp said(:unproven, answer, run),
    do: [
      "The Secret #{place(run)} holds the kit's key of second factors, and governance started " <>
        "with it.",
      proof(answer)
    ]

  defp said(:not_started, _answer, run),
    do: [
      "The Secret #{place(run)} holds the kit's key of second factors, but governance did not " <>
        "start in 5 minutes. Run the command again: it says whether the key is right."
    ]

  defp said(:not_restarted, message, run),
    do: [
      "The Secret #{place(run)} holds the kit's key of second factors, but governance can still " <>
        "run with the key from before.",
      message,
      "Run the command again."
    ]

  defp proof(:right), do: "The key is right: it reads the phone that was added last."
  defp proof(:no_phone), do: "Nobody has a phone, so nothing proves that the key is right."
  defp proof(:no_check), do: "This EHOS cannot check the key, so nothing proves that it is right."

  defp proof(_unknown),
    do: "governance did not say whether the key is right. Run the command again to ask it."

  defp place(run), do: KeySecret.place(run.names.second_factor)

  defp part(run, result, kept, said),
    do: %{
      key: :second_factor,
      secret: run.names.second_factor,
      result: result,
      kept: kept,
      said: said,
      to_do: []
    }
end
