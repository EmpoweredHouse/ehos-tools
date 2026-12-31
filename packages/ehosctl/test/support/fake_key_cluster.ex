defmodule Ehosctl.FakeKeyCluster do
  @moduledoc """
  A cluster for the tests of `ehosctl server restore-keys`: the Secrets of `ehos-system`, a pod of
  OpenBao and one of governance that read their key when they start, and the file that OpenBao's pod
  has mounted on the server. `run/3` answers `kubectl`, `helm`, `tofu` and `ssh` as they would, and
  keeps each call, with what a path among its arguments was when it was given.
  """

  @seal "ehos-openbao-seal"
  @factor "ehos-governance-second-factor-key"

  @doc """
  Starts one. `state` replaces parts of the default: `:secrets`, `:history` (Helm's revisions, each
  its number and status, none for no release), `:values` (Helm's for each revision, as JSON),
  `:data_key` (the one that opens OpenBao's data), `:openbao` and `:governance` (`:key`, `:running?`,
  `:gone` for no pod at all),
  `:mounted` (the fields of the file, or `nil`), `:check` (governance's answer from the key it runs
  with), `:starts?` (whether a restarted pod starts), and `:fail`, what a verb, or the first three
  arguments as a list, answers instead.
  """
  @spec start(map()) :: pid()
  def start(state) do
    default = %{
      secrets: %{},
      history: [{1, "deployed"}],
      values: ~s({"secrets":{"seal":{"currentKeyId":"ehos-1"}}}),
      data_key: nil,
      openbao: %{key: nil, running?: true},
      governance: %{key: nil, running?: true},
      mounted: nil,
      check: fn _key -> {"second_factor_key: right\n", 0} end,
      starts?: true,
      fail: %{},
      ssh?: true,
      version: 0,
      uids: %{"openbao" => 1, "governance" => 2},
      calls: []
    }

    state = Map.merge(default, state)
    secrets = Map.new(state.secrets, fn {name, data} -> {name, secret(name, data, 1)} end)
    {:ok, cluster} = Agent.start_link(fn -> %{state | secrets: secrets, version: 1} end)
    cluster
  end

  defp secret(name, data, version, metadata \\ %{}) do
    encoded = Map.new(data, fn {field, bytes} -> {field, Base.encode64(bytes)} end)

    %{
      "kind" => "Secret",
      "metadata" => Map.merge(metadata, %{"name" => name, "resourceVersion" => "#{version}"}),
      "data" => encoded
    }
  end

  @doc "Changes the state, as another person would."
  @spec change(pid(), (map() -> map())) :: :ok
  def change(cluster, change), do: Agent.update(cluster, change)

  @doc "Gives the Secret `name` other data, or removes it for `nil`."
  @spec put(pid(), String.t(), map() | nil) :: :ok
  def put(cluster, name, nil),
    do: change(cluster, &%{&1 | secrets: Map.delete(&1.secrets, name)})

  def put(cluster, name, data) do
    change(cluster, fn state ->
      version = state.version + 1
      secrets = Map.put(state.secrets, name, secret(name, data, version))
      %{state | version: version, secrets: secrets}
    end)
  end

  @doc "The fields of each Secret, decoded."
  @spec secrets(pid()) :: %{String.t() => map()}
  def secrets(cluster) do
    for {name, %{"data" => data}} <- Agent.get(cluster, & &1.secrets), into: %{} do
      {name, Map.new(data, fn {field, value} -> {field, Base.decode64!(value)} end)}
    end
  end

  @doc "The labels and annotations of the Secret `name`."
  @spec metadata(pid(), String.t()) :: map()
  def metadata(cluster, name),
    do: Agent.get(cluster, &Map.take(&1.secrets[name]["metadata"], ["labels", "annotations"]))

  @doc "The verbs that changed the cluster, in order."
  @spec changes(pid()) :: [String.t()]
  def changes(cluster) do
    for {_program, [verb | rest], _files} <- calls(cluster),
        verb in ["create", "patch", "rollout", "keep"],
        do:
          Enum.join(
            [verb | Enum.filter(rest, &(&1 =~ ~r"^(deployment/|ehos-)" and &1 != "ehos-system"))],
            " "
          )
  end

  @doc "Every call: the program, its arguments but for the target, and each path with its type."
  @spec calls(pid()) :: [{String.t(), [String.t()], [{Path.t(), atom()}]}]
  def calls(cluster), do: cluster |> Agent.get(& &1.calls) |> Enum.reverse()

  @doc "What `EhosPlatform.CommandRunner.run/2` answers."
  @spec run(pid(), String.t(), [String.t()]) :: {String.t(), non_neg_integer()}
  def run(cluster, program, args) do
    files =
      for "/" <> _path = path <- args, {:ok, stat} <- [File.lstat(path)], do: {path, stat.type}

    args = plain(program, args)
    # A pipe is read outside the agent, in the process that was given it.
    object = object(args)

    Agent.get_and_update(cluster, fn state ->
      state = %{state | calls: [{program, args, files} | state.calls]}

      case state.fail[Enum.take(args, 3)] || state.fail[hd(args)] do
        nil -> answer(program, args, object, state)
        failed -> {failed, state}
      end
    end)
  end

  defp plain("kubectl", args) do
    [context | rest] = args |> Enum.drop_while(&(&1 != "--context")) |> tl()
    "ehos-" <> _name = context
    Enum.reject(rest, &String.starts_with?(&1, "--request-timeout"))
  end

  defp plain("ssh", args), do: [if(List.last(args) =~ "mounted end", do: "hashes", else: "shell")]

  defp plain("sh", [_c, _exec, input | _args]),
    do: ["keep" | input |> File.read!() |> String.split()]

  defp plain(_program, args), do: args

  defp object(["create" | _args] = args), do: read(args)
  defp object(["patch" | _args] = args), do: read(args)
  defp object(_args), do: nil

  defp read(args), do: args |> List.last() |> File.read!() |> JSON.decode!()

  defp answer("helm", ["history" | _args], _object, %{history: []} = state),
    do: {{"Error: release: not found\n", 1}, state}

  defp answer("helm", ["history" | _args], _object, state) do
    listed =
      for {revision, status} <- state.history,
          do: %{"revision" => revision, "status" => status, "updated" => "", "description" => ""}

    {{JSON.encode!(listed), 0}, state}
  end

  defp answer("helm", ["get", "values" | _args], _object, state), do: {{state.values, 0}, state}

  defp answer("tofu", args, _object, state) do
    output = if "output" in args, do: ~s({"public_ip":{"value":"203.0.113.10"}}), else: ""
    {{output, 0}, state}
  end

  defp answer("ssh", _args, _object, %{ssh?: false} = state),
    do: {{"Connection refused\n", 255}, state}

  defp answer("ssh", ["hashes"], _object, state) do
    lines =
      for {field, bytes} <- state.mounted || %{},
          do: "mounted #{uid(state, "openbao")} #{field} #{sha256(bytes)}\n"

    {{Enum.join(lines) <> "mounted end\n", 0}, state}
  end

  defp answer("sh", ["keep", _uid, name], _object, state),
    do: {{"", 0}, added(state, name, secret(name, state.mounted, 0))}

  defp answer("kubectl", ["get", "secret", name | _args], _object, state) do
    case state.secrets[name] do
      nil -> {{"", 0}, state}
      # kubectl prints an object on many lines.
      secret -> {{Jason.encode!(secret, pretty: true) <> "\n", 0}, state}
    end
  end

  defp answer("kubectl", ["get", "pods" | args], _object, state) do
    component =
      if Enum.any?(args, &(&1 =~ "component=openbao")), do: "openbao", else: "governance"

    pod = Map.fetch!(state, String.to_existing_atom(component))
    {{pods(component, pod, state), 0}, state}
  end

  defp answer("kubectl", ["exec" | args], _object, state) do
    {if("bao" in args, do: bao(state), else: governance(List.last(args), state)), state}
  end

  defp answer("kubectl", ["create" | _args], object, state) do
    name = object["metadata"]["name"]

    if state.secrets[name],
      do: {{"Error from server (AlreadyExists): #{JSON.encode!(object)}\n", 1}, state},
      else: {{"secret/#{name} created\n", 0}, added(state, name, object)}
  end

  defp answer("kubectl", ["patch", "secret", name | _args], object, state) do
    secret = state.secrets[name]

    if object["metadata"]["resourceVersion"] == secret["metadata"]["resourceVersion"] do
      data = secret["data"] |> Map.merge(object["data"]) |> Map.reject(&match?({_field, nil}, &1))
      {{"secret/#{name} patched\n", 0}, added(state, name, %{secret | "data" => data})}
    else
      {{"Error from server (Conflict): #{JSON.encode!(object)}\n", 1}, state}
    end
  end

  defp answer(
         "kubectl",
         ["rollout", "restart", "deployment/ehos-" <> component | _args],
         _o,
         state
       ) do
    {name, field} =
      %{"openbao" => {@seal, "current"}, "governance" => {@factor, "second-factor-key"}}[
        component
      ]

    key = Base.decode64!(state.secrets[name]["data"][field])
    pod = %{key: key, running?: state.starts?}
    state = Map.put(state, String.to_existing_atom(component), pod)
    {{"restarted\n", 0}, %{state | uids: Map.update!(state.uids, component, &(&1 + 10))}}
  end

  defp pods(_component, %{running?: :gone}, _state), do: Jason.encode!(%{"items" => []})

  defp pods(component, pod, state) do
    running = if pod.running?, do: %{"running" => %{}}, else: %{"waiting" => %{}}

    item = %{
      "metadata" => %{
        "name" => "ehos-#{component}-#{state.uids[component]}",
        "uid" => uid(state, component)
      },
      "status" => %{
        "containerStatuses" => [
          %{"name" => component, "ready" => pod.running?, "state" => running}
        ]
      }
    }

    Jason.encode!(%{"items" => [item]}, pretty: true)
  end

  defp added(state, name, object) do
    version = state.version + 1
    object = put_in(object, ["metadata", "resourceVersion"], "#{version}")
    %{state | version: version, secrets: Map.put(state.secrets, name, object)}
  end

  defp bao(%{openbao: %{key: key}, data_key: data_key}) do
    sealed? = key != data_key
    {Jason.encode!(%{"sealed" => sealed?}, pretty: true), if(sealed?, do: 2, else: 0)}
  end

  defp governance(expression, %{governance: %{key: key}} = state) do
    cond do
      expression =~ "check_second_factor_key" -> state.check.(key)
      expression =~ "sha256" -> {"\nsecond_factor_running: #{sha256(key)}\n", 0}
      true -> {"\nsecond_factor_running: #{Base.encode64(key)}\n", 0}
    end
  end

  defp uid(state, component),
    do: "00000000-0000-0000-0000-" <> String.pad_leading("#{state.uids[component]}", 12, "0")

  defp sha256(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)
end
