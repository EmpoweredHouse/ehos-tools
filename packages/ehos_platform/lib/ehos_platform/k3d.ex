defmodule EhosPlatform.K3d do
  @moduledoc """
  Makes, starts, stops and deletes a local k3d cluster that an `EhosPlatform.K3d.Cluster`
  describes, and pushes an image to its registry: the code for `mix ehos.cluster` and
  `ehosctl local` to share (eh-os D-268). What is installed in the cluster is the caller's, through
  `EhosPlatform.Install`, and so are the checks that need EHOS's chart, such as that k3s runs no
  Traefik of its own (eh-os D-117).

  Every `k3d` command runs with the cluster's own kubeconfig as `KUBECONFIG` when it has one, and
  every `kubectl` command names the cluster's kubeconfig and context, so no other cluster, and no
  other kubeconfig, is touched. Every program runs through the `EhosPlatform.CommandRunner` in
  `opts[:runner]`, `EhosPlatform.CommandRunnerImpl` by default.

    * `create/2` makes the cluster after it checks its ports and its network's subnet, or keeps
      the one that exists;
    * `start/2` starts a stopped cluster and says whether the node came back at another address
      than EHOS's network policies name, which the caller repairs by installing the chart again;
    * `stop/2` and `delete/2` stop and delete it, and nothing when it does not exist;
    * `check/2` refuses a cluster that publishes no port 443, or runs an older k3s than the
      cluster's `:k3s`, and `kubernetes/2` says which k3s it runs;
    * `definition/2` reads the number of the definition the cluster was made with, so that the
      caller warns about what `EhosPlatform.K3d.Definition.lacks/1` says it lacks;
    * `push/4` pushes an image of this computer's Docker to the cluster's registry.

  Each returns `{:ok, _}` or `:ok`, or `{:error, message}`, where the message says what to do
  next, and holds what a program printed as an `EhosPlatform.Failure`. Options shared by all:
  `:runner`, `:progress`, a function called with each `t:EhosPlatform.Report.event/0`, and
  `:clock`, the `EhosPlatform.Clock` that waits between tries, `EhosPlatform.ClockImpl` by
  default.
  """

  alias EhosPlatform.ClockImpl
  alias EhosPlatform.CommandRunnerImpl
  alias EhosPlatform.Failure
  alias EhosPlatform.K3d.Cluster
  alias EhosPlatform.K3d.Definition
  alias EhosPlatform.K3d.Ports
  alias EhosPlatform.K3d.Subnet

  # How long `start/2` waits for the API server, and for its address: 90 tries, 2 seconds apart.
  @api_attempts 90
  @api_wait 2_000

  # eh-os#2420: a port free when it was checked can be taken before k3d's load balancer binds it,
  # as on a CI runner. When k3d then says it rolled back the cluster it could not start, the
  # cluster is made again after a wait, a few times, before the failure is said. A rollback that
  # failed leaves what k3d made, so that failure is said at once.
  @create_attempts 3
  @create_wait 10_000

  @typedoc "An error, with what a program printed apart (`EhosPlatform.Failure`)."
  @type error :: {:error, Failure.message()}

  @doc """
  The k3d configuration of `cluster`, `EhosPlatform.K3d.Cluster.config/1`, as the JSON that
  `create/2` writes to its `:config_file`. k3d reads it as YAML, of which JSON is a part.
  """
  @spec config(Cluster.t()) :: String.t()
  def config(%Cluster{} = cluster), do: Jason.encode!(Cluster.config(cluster), pretty: true)

  @doc """
  The arguments of a `kubectl` command on `cluster`: its kubeconfig, when it has one, and its
  context, before `args`.

      iex> cluster = EhosPlatform.K3d.Cluster.ehos_local(config_file: "/a/k3d.yaml", kubeconfig: "/a/kubeconfig")
      iex> EhosPlatform.K3d.kubectl_args(cluster, ["get", "nodes"])
      ["--kubeconfig", "/a/kubeconfig", "--context", "ehos-local", "get", "nodes"]
  """
  @spec kubectl_args(Cluster.t(), [String.t()]) :: [String.t()]
  def kubectl_args(%Cluster{kubeconfig: nil, context: context}, args),
    do: ["--context", context | args]

  def kubectl_args(%Cluster{kubeconfig: kubeconfig, context: context}, args),
    do: ["--kubeconfig", kubeconfig, "--context", context | args]

  @doc """
  Whether k3d lists the cluster: `:present`, `:absent`, or why it could not say. Only a list k3d
  gave says the cluster is not there: with Docker stopped, `k3d cluster get` also says it found no
  nodes, while `list` fails.
  """
  @spec presence(Cluster.t(), keyword()) :: :present | :absent | error()
  def presence(%Cluster{} = cluster, opts \\ []) do
    with {:ok, clusters} <- list(cluster, runner(opts)) do
      if Enum.any?(clusters, &match?(%{"name" => name} when name == cluster.name, &1)),
        do: :present,
        else: :absent
    end
  end

  @doc """
  Makes the cluster, or keeps the one that exists: `{:ok, :created}` or `{:ok, :kept}`.

  A new cluster is made once every port it publishes is free, or refused with what holds each
  (`EhosPlatform.K3d.Ports`), and once no other Docker network holds a part of its subnet, or
  refused with the networks that do (`EhosPlatform.K3d.Subnet`). Its configuration is written to
  the cluster's `:config_file` first. A cluster that exists is kept when it publishes EHOS's
  port; one made before that is refused, since k3d cannot add a port to a cluster. Either way,
  the context gets the cluster's name, and a cluster that waits for its `start` gets the restart
  policy `no` on its containers, so a second run finishes what a first one that stopped left.

  A kubeconfig of the cluster's own is in a directory only this user can open, and only this
  user can read it (eh-os D-268): it holds the key of the cluster's administrator.

  Options, besides the shared ones: `:loopback`, as `EhosPlatform.K3d.Ports.taken/2` takes it.
  """
  @spec create(Cluster.t(), keyword()) :: {:ok, :created | :kept} | error()
  def create(%Cluster{} = cluster, opts \\ []) do
    case presence(cluster, opts) do
      :present -> keep(cluster, runner(opts), progress(opts))
      :absent -> make(cluster, opts)
      {:error, _message} = error -> error
    end
  end

  defp keep(cluster, runner, progress) do
    progress.({:step, "The cluster #{cluster.name} exists; keeping it"})

    with :ok <- require_published(cluster, runner),
         :ok <- finish(cluster, runner),
         do: {:ok, :kept}
  end

  defp make(cluster, opts) do
    with :ok <- ports_free_to_make(cluster, opts),
         :ok <- subnet_free(cluster, runner(opts)),
         do: make_free(cluster, runner(opts), progress(opts), clock(opts))
  end

  defp ports_free_to_make(cluster, opts) do
    case Ports.taken(cluster, Keyword.put(opts, :runner, runner(opts))) do
      [] -> :ok
      taken -> {:error, Enum.map_join(taken, ". ", &Ports.said/1)}
    end
  end

  defp subnet_free(cluster, runner) do
    case Subnet.taken(cluster, runner: runner) do
      [] -> :ok
      taken -> {:error, Subnet.said(taken, cluster)}
    end
  end

  defp make_free(cluster, runner, progress, clock) do
    progress.({:step, "Creating the cluster #{cluster.name}"})

    with :ok <- write_config(cluster),
         :ok <- create_cluster(cluster, runner, progress, clock, 1),
         :ok <- finish(cluster, runner),
         do: {:ok, :created}
  end

  # The paths are the cluster's `:config_file` and `:kubeconfig`, which its caller chooses, never
  # input from a request.
  # sobelow_skip ["Traversal.FileModule"]
  defp write_config(cluster) do
    with :ok <- in_path(File.mkdir_p(Path.dirname(cluster.config_file)), cluster.config_file),
         :ok <- private_dir(cluster.kubeconfig),
         :ok <- in_path(File.write(cluster.config_file, config(cluster)), cluster.config_file) do
      :ok
    else
      {:error, {path, reason}} ->
        {:error,
         "Could not write the files of the cluster #{cluster.name} at #{path}: " <>
           "#{:file.format_error(reason)}"}
    end
  end

  defp in_path(:ok, _path), do: :ok
  defp in_path({:error, reason}, path), do: {:error, {path, reason}}

  defp private_dir(nil), do: :ok

  # sobelow_skip ["Traversal.FileModule"]
  defp private_dir(kubeconfig) do
    dir = Path.dirname(kubeconfig)
    with :ok <- in_path(File.mkdir_p(dir), dir), do: in_path(File.chmod(dir, 0o700), dir)
  end

  # k3d writes the kubeconfig as the umask lets it, which other users of the computer can read.
  defp private_kubeconfig(%Cluster{kubeconfig: nil}), do: :ok

  # sobelow_skip ["Traversal.FileModule"]
  defp private_kubeconfig(%Cluster{kubeconfig: kubeconfig} = cluster) do
    with :ok <- private_dir(kubeconfig),
         :ok <- in_path(File.chmod(kubeconfig, 0o600), kubeconfig) do
      :ok
    else
      {:error, {path, reason}} ->
        {:error,
         "Could not keep the kubeconfig of the cluster #{cluster.name} to this user at " <>
           "#{path}: #{:file.format_error(reason)}"}
    end
  end

  defp create_cluster(cluster, runner, progress, clock, attempt) do
    cluster
    |> k3d(runner, ["cluster", "create", "--config", cluster.config_file])
    |> created(cluster, runner, progress, clock, attempt)
  end

  defp created({_output, 0}, _cluster, _runner, _progress, _clock, _attempt), do: :ok

  defp created({output, status}, cluster, runner, progress, clock, attempt)
       when is_binary(output) and attempt < @create_attempts do
    if output =~ "address already in use" and output =~ "all changes have been rolled back" do
      progress.(
        {:warning, "A port the cluster needs was taken while k3d started it",
         "k3d removed what it made. Trying again in #{div(@create_wait, 1000)} seconds " <>
           "(attempt #{attempt + 1} of #{@create_attempts})."}
      )

      :ok = clock.sleep(@create_wait)
      create_cluster(cluster, runner, progress, clock, attempt + 1)
    else
      k3d_failure(cluster, {output, status})
    end
  end

  defp created(result, cluster, _runner, _progress, _clock, _attempt),
    do: k3d_failure(cluster, result)

  defp k3d_failure(cluster, {output, _status} = result) when is_binary(output) do
    {:error, message} = failure("k3d", result)

    {:error,
     Failure.added(
       message,
       port_hint(
         cluster,
         output =~ "address already in use",
         output =~ "all changes have been rolled back"
       ) <> subnet_hint(cluster, output =~ "Pool overlaps")
     )}
  end

  defp k3d_failure(_cluster, result), do: failure("k3d", result)

  # Another network took a part of the subnet after `create/2` checked it.
  defp subnet_hint(cluster, true = _overlaps?),
    do:
      " Docker refused the network of the cluster: another Docker network holds a part of " <>
        "#{cluster.subnet}, the subnet it needs. Run `docker network ls`, then `docker network " <>
        "inspect NETWORK` to find it. Remove it only if you no longer need what runs on it: " <>
        "that can delete data. Then run this again"

  defp subnet_hint(_cluster, false), do: ""

  defp port_hint(_cluster, true = _port_taken?, true = _rolled_back?),
    do:
      " A port the cluster needs was taken while k3d started it. Stop whatever listens on it, " <>
        "then run this again"

  # What k3d could not remove would be kept as a cluster that exists.
  defp port_hint(cluster, true, false),
    do:
      " A port the cluster needs was taken while k3d started it, and k3d could not remove what " <>
        "it made. Run `#{cluster.command} down`, stop whatever listens on the port, then run " <>
        "this again"

  defp port_hint(_cluster, false, _rolled_back?), do: ""

  defp finish(cluster, runner) do
    with :ok <- name_context(cluster, runner),
         :ok <- private_kubeconfig(cluster),
         do: restart_policy(cluster, runner)
  end

  # k3d names the context `k3d-<name>`. A kubeconfig without the cluster's context, as after a run
  # stopped before k3d wrote it, gets k3d's written again, renamed when the cluster names another.
  defp name_context(cluster, runner) do
    with {:ok, contexts} <- contexts(cluster, runner) do
      if cluster.context in contexts, do: :ok, else: restore_context(cluster, runner)
    end
  end

  defp restore_context(cluster, runner) do
    merge = [
      "kubeconfig",
      "merge",
      cluster.name,
      "--kubeconfig-merge-default",
      "--kubeconfig-switch-context=false"
    ]

    with :ok <- ran("k3d", k3d(cluster, runner, merge)), do: rename_context(cluster, runner)
  end

  defp rename_context(%Cluster{context: context, name: name}, _runner)
       when context == "k3d-" <> name,
       do: :ok

  defp rename_context(cluster, runner),
    do:
      kubectl(
        cluster,
        runner,
        ["config", "rename-context", "k3d-" <> cluster.name, cluster.context]
      )

  defp contexts(cluster, runner) do
    case runner.run("kubectl", config_args(cluster, ["config", "get-contexts", "--output=name"])) do
      {output, 0} -> {:ok, String.split(output)}
      result -> failure("kubectl", result)
    end
  end

  defp restart_policy(%Cluster{restart: true}, _runner), do: :ok

  defp restart_policy(cluster, runner),
    do:
      ran(
        "docker",
        runner.run("docker", ["update", "--restart", "no" | Cluster.containers(cluster)])
      )

  @doc """
  `:ok` when the cluster publishes EHOS's port (eh-os D-45) and no node runs an older k3s than
  the cluster's `:k3s` (eh-os D-148), or what to do instead. A cluster that exists keeps the k3s
  it was made with, since k3d cannot move it to another image.
  """
  @spec check(Cluster.t(), keyword()) :: :ok | error()
  def check(%Cluster{} = cluster, opts \\ []) do
    runner = runner(opts)

    with :ok <- require_published(cluster, runner),
         {:ok, running} <- kubernetes(cluster, opts),
         do: none_older(cluster, running)
  end

  @doc """
  The k3s each node of the cluster runs, as the node reports it, such as `v1.37.1+k3s1`. An
  answer that names none, or one that is not a release, is an error rather than a cluster that
  passes.
  """
  @spec kubernetes(Cluster.t(), keyword()) :: {:ok, [String.t()]} | error()
  def kubernetes(%Cluster{} = cluster, opts \\ []) do
    args = ["get", "nodes", "--output", "jsonpath={.items[*].status.nodeInfo.kubeletVersion}"]

    case runner(opts).run("kubectl", kubectl_args(cluster, args)) do
      {output, 0} -> releases(cluster, String.split(output))
      result -> failure("kubectl", result)
    end
  end

  defp releases(cluster, []),
    do: {:error, "No node of the cluster #{cluster.name} said which k3s it runs"}

  defp releases(cluster, running) do
    case Enum.find(running, &(Definition.kubernetes(&1) == :error)) do
      nil ->
        {:ok, running}

      unread ->
        {:error,
         "A node of the cluster #{cluster.name} runs k3s #{inspect(unread)}, which is not a release"}
    end
  end

  defp none_older(cluster, running) do
    {:ok, pinned} = Definition.kubernetes(cluster.k3s)

    case Enum.find(running, &older?(&1, pinned)) do
      nil ->
        :ok

      older ->
        {:error,
         "The cluster #{cluster.name} runs k3s #{older}, older than the #{cluster.k3s} it is made " <>
           "with now, on which a policy made again refuses every new environment's pods " <>
           "(eh-os D-148). Run `#{cluster.command} down`, then `#{cluster.command} up`"}
    end
  end

  defp older?(running, pinned) do
    {:ok, version} = Definition.kubernetes(running)
    Version.compare(version, pinned) == :lt
  end

  # A cluster made before EHOS was served on 443 (eh-os D-45) publishes 8080, and k3d cannot add
  # a port to a cluster that exists.
  defp require_published(cluster, runner) do
    case k3d(cluster, runner, ["cluster", "get", cluster.name, "--output", "json"]) do
      {output, 0} -> require_port(cluster, published_ports(output), output)
      result -> failure("k3d", result)
    end
  end

  defp require_port(_cluster, :error, output),
    do: {:error, "`k3d cluster get` did not describe a load balancer:\n" <> output}

  defp require_port(%Cluster{https_port: port} = cluster, {:ok, ports}, _output) do
    if port in ports,
      do: :ok,
      else:
        {:error,
         "The cluster #{cluster.name} does not publish port #{port}: it was made before EHOS " <>
           "was served at #{Cluster.url(cluster)} (eh-os D-45). Run `#{cluster.command} down`, " <>
           "then `#{cluster.command} up`"}
  end

  # k3d's own description of the cluster: its load balancer's port mappings name the host's ports.
  # Anything else is an error, not a cluster that publishes nothing.
  defp published_ports(output) do
    with {:ok, [_ | _] = clusters} <- Jason.decode(json(output, "[")),
         [_ | _] = balancers <-
           for(
             %{"nodes" => nodes} <- clusters,
             %{"role" => "loadbalancer"} = node <- nodes,
             do: node["portMappings"] || %{}
           ) do
      {:ok,
       for(
         mappings <- balancers,
         {_container, hosts} <- mappings,
         %{"HostPort" => host_port} <- List.wrap(hosts),
         {port, ""} <- [Integer.parse(host_port)],
         do: port
       )}
    else
      _unreadable -> :error
    end
  end

  @doc """
  The number of the definition the cluster was made with, from the label of its server's
  container: `0` for a cluster made before numbers were written. A cluster with a number below
  `EhosPlatform.K3d.Definition.number/0` lacks what `EhosPlatform.K3d.Definition.lacks/1` says.
  """
  @spec definition(Cluster.t(), keyword()) :: {:ok, non_neg_integer()} | error()
  def definition(%Cluster{} = cluster, opts \\ []) do
    format = ~s({{index .Config.Labels "#{Definition.label()}"}})

    case runner(opts).run("docker", ["inspect", "--format", format, Cluster.server(cluster)]) do
      {output, 0} -> number(cluster, output)
      result -> failure("docker", result)
    end
  end

  # Docker's warnings share the output, before the value: the number is its last line, which is
  # empty for a container without the label.
  defp number(cluster, output) do
    last =
      output
      |> String.replace_suffix("\n", "")
      |> String.split("\n")
      |> List.last()
      |> String.trim()

    case Integer.parse(last) do
      {number, ""} when number > 0 ->
        {:ok, number}

      _none when last in ["", "<no value>"] ->
        {:ok, 0}

      _other ->
        {:error,
         "The container #{Cluster.server(cluster)} names a definition that is not a number: " <>
           inspect(last)}
    end
  end

  @doc """
  Starts the stopped cluster again, waits until its API server answers at the node's address,
  and says whether EHOS's network policies name that address: `{:ok, :current}`, or
  `{:ok, {:moved, addresses}}` when they do not, which the caller repairs by installing EHOS's
  chart again, so that its pods reach the API server.

  Docker gives a container without a fixed address the lowest free one when it starts. A node
  whose address k3d fixed, as it does in a network with a subnet the configuration names, k3d
  starts first, and it takes that address; a load balancer or a registry of the cluster that holds
  it already is stopped first, so that the node can start, and k3d starts it again; another container that
  holds it is refused, and named, before anything is stopped (`address_holders/2`). A node without a fixed
  address, in a cluster made before its configuration named a subnet, starts after the load
  balancer, so that each gets its address back. A cluster that runs is checked all the same.

  Before it starts anything, it refuses while another cluster, a container or a program holds a
  port the cluster publishes, and names it (eh-os D-268): the load balancer would not start, and
  the API server behind it would not answer. When k3d's start fails and a container of a cluster
  that waits for its `start` stopped, nothing starts that container again: it fails at once,
  names each stopped container, and gives what k3d printed and the last lines of their logs.
  Options, besides the shared ones: `:loopback`, as `EhosPlatform.K3d.Ports.taken/2` takes it.
  """
  @spec start(Cluster.t(), keyword()) ::
          {:ok, :current} | {:ok, {:moved, [String.t()]}} | error()
  def start(%Cluster{} = cluster, opts \\ []) do
    runner = runner(opts)
    clock = clock(opts)

    with :present <- presence(cluster, opts),
         :ok <- ports_free(cluster, opts),
         progress(opts).({:step, "Starting the cluster #{cluster.name}"}),
         holders = address_holders(cluster, opts),
         :ok <- no_other_holder(cluster, holders),
         :ok <- own_containers_off(runner, holders, progress(opts)),
         since = clock.utc_now(),
         :ok <- first_started(cluster, runner, holders),
         started = k3d(cluster, runner, ["cluster", "start", cluster.name]),
         :ok <-
           api_ready(
             cluster,
             {runner, clock},
             %{started: started, since: since, docker: true},
             @api_attempts
           ),
         :ok <- running(cluster, runner, started),
         {:ok, node} <- node_addresses(cluster, runner),
         {:ok, api} <- settled(cluster, runner, clock, node, @api_attempts),
         {:ok, pinned} <- pinned_addresses(cluster, runner, api.ports) do
      {:ok, current(api.addresses, pinned)}
    else
      :absent ->
        {:error, "There is no cluster #{cluster.name}. Run `#{cluster.command} up`"}

      {:error, _message} = error ->
        error
    end
  end

  @doc """
  The address k3d fixed for the node of `cluster` on its network, with the running containers
  that hold it besides the node: `own`, the cluster's load balancer or registry, which `start/2`
  stops so that the node can start, and `other`, any other container, for which `start/2`
  refuses. `nil` for a node with no fixed address, as in a cluster made before its
  configuration named a subnet, and for a node or a network Docker does not know.

  k3d fixes a server's address in a network whose subnet the configuration names. Docker gives
  a container without a fixed address the lowest free one when it starts, which can be the
  node's while the node is stopped, and the node then does not start ("Address already in use").
  """
  @spec address_holders(Cluster.t(), keyword()) ::
          %{address: String.t(), own: [String.t()], other: [String.t()]} | nil
  def address_holders(%Cluster{} = cluster, opts \\ []) do
    runner = runner(opts)

    case fixed_address(cluster, runner) do
      nil -> nil
      address -> held(cluster, runner, address)
    end
  end

  defp fixed_address(cluster, runner) do
    format =
      ~s|{{with index .NetworkSettings.Networks "k3d-#{cluster.name}"}}{{with .IPAMConfig}}| <>
        "{{.IPv4Address}}{{end}}{{end}}"

    case runner.run("docker", [
           "inspect",
           "--type",
           "container",
           "--format",
           format,
           Cluster.server(cluster)
         ]) do
      {output, 0} -> output |> String.split() |> Enum.find(&address?/1)
      _no_answer -> nil
    end
  end

  # Docker lists the running containers of a network, the ones that hold an address. ~S: Go's
  # template reads the \n, which a newline of Elixir's would break.
  defp held(cluster, runner, address) do
    format = ~S({{range .Containers}}{{.Name}} {{.IPv4Address}}{{"\n"}}{{end}})
    server = Cluster.server(cluster)
    own = Cluster.containers(cluster) -- [server]

    case runner.run("docker", ["network", "inspect", "--format", format, "k3d-#{cluster.name}"]) do
      {output, 0} ->
        holders =
          for line <- String.split(output, "\n", trim: true),
              [name, held] <- [String.split(line, " ", parts: 2)],
              name != server,
              held |> String.split("/") |> hd() == address,
              do: name

        {own_holders, other} = Enum.split_with(holders, &(&1 in own))
        %{address: address, own: own_holders, other: other}

      _no_network ->
        nil
    end
  end

  defp no_other_holder(cluster, %{address: address, other: [name | _others]}) do
    {:error,
     "The container #{name} holds #{address}, the address of the node of the cluster " <>
       "#{cluster.name}, so it cannot start. Take it off the network with " <>
       "`docker network disconnect k3d-#{cluster.name} #{name}`, then start again"}
  end

  defp no_other_holder(_cluster, _holders), do: :ok

  # The cluster's own load balancer or registry that holds the node's address is stopped, and
  # started again after the node: k3d starts every container of the cluster.
  defp own_containers_off(runner, %{address: address, own: own}, progress) do
    for name <- own do
      progress.({:step, "#{name} holds #{address}, the node's address: stopping it"})
      runner.run("docker", ["stop", name])
    end

    :ok
  end

  defp own_containers_off(_runner, nil, _progress), do: :ok

  # A node with a fixed address is left to k3d, which starts the servers before the load
  # balancer, so the node takes its address first. k3d writes CoreDNS's NodeHosts only for a
  # server it starts itself, and CoreDNS does not start without it (eh-os#3040). A node without
  # one starts after the load balancer, which would otherwise lose its address to the node, as
  # k3d starts the node first (eh-os#2551).
  defp first_started(cluster, runner, nil) do
    runner.run("docker", ["start", Cluster.load_balancer(cluster)])
    :ok
  end

  defp first_started(_cluster, _runner, _fixed), do: :ok

  # The cluster's own containers hold its ports while it runs.
  defp ports_free(cluster, opts) do
    case Enum.reject(
           Ports.taken(cluster, Keyword.put(opts, :runner, runner(opts))),
           &own?(&1, cluster)
         ) do
      [] -> :ok
      taken -> {:error, Enum.map_join(taken, ". ", &Ports.said/1)}
    end
  end

  defp own?({_port, holder}, cluster), do: holder == {:cluster, cluster.name}

  # Whether each policy admits every address the Service sends to: a policy that a stopped
  # upgrade left with the old address keeps its pods from the API server. A policy that admits
  # any address is left out by `pinned/2`, and a cluster where EHOS is not installed has none.
  defp current(addresses, pinned) do
    if Enum.all?(pinned, &MapSet.subset?(addresses, &1)),
      do: :current,
      else: {:moved, Enum.sort(addresses)}
  end

  # k3d can say it failed while the node still comes up, so the API server decides, unless a
  # container of the cluster stopped after k3d started it: with the restart policy `no`, nothing
  # starts it again (ehos-tools#2008).
  defp api_ready(cluster, {runner, _clock} = tools, run, attempts) do
    args = kubectl_args(cluster, ["--request-timeout=5s", "get", "--raw", "/readyz"])

    case runner.run("kubectl", args) do
      {_output, 0} ->
        :ok

      _not_yet ->
        waited(cluster, tools, run, attempts, stopped_by_start(cluster, runner, run))
    end
  end

  # The last attempt looks for a stopped container too, before it says the API server never
  # answered.
  defp waited(cluster, _tools, run, attempts, none)
       when attempts <= 1 and none in [[], :no_answer],
       do:
         {:error,
          "The API server of #{cluster.name} did not answer after #{@api_attempts} attempts. " <>
            "k3d said:\n" <> said(run.started)}

  defp waited(cluster, {_runner, clock} = tools, run, attempts, []) do
    :ok = clock.sleep(@api_wait)
    api_ready(cluster, tools, run, attempts - 1)
  end

  # A Docker that did not answer is not asked again in this start, so that its bound is not
  # added to each attempt's wait.
  defp waited(cluster, {_runner, clock} = tools, run, attempts, :no_answer) do
    :ok = clock.sleep(@api_wait)
    api_ready(cluster, tools, %{run | docker: false}, attempts - 1)
  end

  defp waited(cluster, {runner, _clock}, run, _attempts, stopped),
    do: {:error, stopped_failure(cluster, runner, run, stopped)}

  # Docker answers within this, or the wait goes on as if no container had stopped.
  @docker_timeout 10_000

  # How far Docker's clock may be behind this computer's, as a virtual machine's can be after the
  # computer slept. A container that k3d never reached last started minutes before.
  @clock_skew 30

  # Each container of the cluster that exited after this start began, with its exit status: one
  # that k3d never reached, as when it failed on the node, exited before, and its log is an old
  # run's. Docker's warnings share the output, so only its answers count.
  defp stopped_by_start(%Cluster{restart: false} = cluster, runner, %{
         started: {output, status},
         since: since,
         docker: true
       })
       when is_binary(output) and status != 0 do
    format = "{{.Name}} {{.State.Status}} {{.State.ExitCode}} {{.State.StartedAt}}"
    containers = Cluster.containers(cluster)
    from = DateTime.add(since, -@clock_skew, :second)

    case runner.run_bounded(
           "docker",
           ["inspect", "--format", format | containers],
           @docker_timeout
         ) do
      {answer, _status} when is_binary(answer) ->
        for line <- String.split(answer, "\n", trim: true),
            ["/" <> name, "exited", code, started_at] <- [String.split(line)],
            name in containers,
            {:ok, started, _offset} <- [DateTime.from_iso8601(started_at)],
            DateTime.compare(started, from) != :lt,
            do: {name, code}

      _no_answer ->
        :no_answer
    end
  end

  defp stopped_by_start(_cluster, _runner, _run), do: []

  # A container that stopped while k3d started it says why in its own log since then, as k3d's
  # load balancer does when nginx does not start.
  defp stopped_failure(cluster, runner, %{started: {k3d_output, _status}, since: since}, stopped) do
    logs_since =
      since |> DateTime.add(-@clock_skew, :second) |> DateTime.to_unix() |> Integer.to_string()

    logs =
      for {name, _code} <- stopped,
          {log, 0} <-
            [
              runner.run_bounded(
                "docker",
                ["logs", "--since", logs_since, "--tail", "20", name],
                @docker_timeout
              )
            ],
          String.trim(log) != "",
          do: {name, log}

    %Failure{
      said:
        "k3d could not start the cluster #{cluster.name}: #{stopped_said(stopped)} while k3d " <>
          "started the cluster. Start it again with `#{cluster.command} start`.",
      tool_output: [{"k3d", k3d_output} | logs]
    }
  end

  defp stopped_said([{name, code}]),
    do: "the container #{name} stopped with exit status #{code}"

  defp stopped_said(stopped) do
    {last, others} = List.pop_at(stopped, -1)

    "the containers " <>
      Enum.map_join(others, ", ", &with_status/1) <> " and #{with_status(last)} stopped"
  end

  defp with_status({name, code}), do: "#{name} (exit status #{code})"

  # k3d starts the node before its helpers, so the API server can answer while the registry did
  # not start: a failed start is accepted only when every container of the cluster runs.
  defp running(_cluster, _runner, {_output, 0}), do: :ok

  defp running(cluster, runner, started) do
    containers = Cluster.containers(cluster)
    args = ["inspect", "--format", "{{.State.Running}}" | containers]

    if all_running?(runner.run("docker", args), length(containers)),
      do: :ok,
      else:
        {:error,
         "k3d could not start every container of the cluster #{cluster.name}. k3d said:\n" <>
           said(started)}
  end

  # Docker's warnings share the output, so only its answers count.
  defp all_running?({output, 0}, count) do
    answers = output |> String.split("\n", trim: true) |> Enum.filter(&(&1 in ["true", "false"]))
    answers == List.duplicate("true", count)
  end

  defp all_running?(_result, _count), do: false

  defp said({output, _status}) when is_binary(output), do: output
  defp said({:error, :not_found}), do: "`k3d` is not installed"

  # The address Docker gave the node's container on the cluster's own network, as
  # `api_endpoints/2` writes it. Docker's warnings share the output, so only an address counts.
  defp node_addresses(cluster, runner) do
    server = Cluster.server(cluster)

    format =
      ~s|{{with index .NetworkSettings.Networks "k3d-#{cluster.name}"}}{{.IPAddress}}{{end}}|

    case runner.run("docker", ["inspect", "--format", format, server]) do
      {output, 0} -> listed(Enum.filter(String.split(output), &address?/1), server)
      result -> failure("docker", result)
    end
  end

  defp address?(word), do: match?({:ok, _}, :inet.parse_address(String.to_charlist(word)))

  defp listed([], server), do: {:error, "Docker gives the container #{server} no address"}
  defp listed(addresses, _server), do: {:ok, MapSet.new(addresses, &cidr/1)}

  defp cidr(address),
    do: if(String.contains?(address, ":"), do: address <> "/128", else: address <> "/32")

  # The API server writes its new address into the `kubernetes` Service some time after it
  # answers, and until then the Service can still name the old one.
  defp settled(cluster, runner, clock, node, attempts) do
    case api_endpoints(cluster, runner) do
      {:ok, %{addresses: addresses} = api} when addresses != %MapSet{} and addresses == node ->
        {:ok, api}

      {:ok, _old} when attempts > 1 ->
        :ok = clock.sleep(@api_wait)
        settled(cluster, runner, clock, node, attempts - 1)

      {:ok, api} ->
        {:error,
         "The kubernetes Service of #{cluster.name} names #{named(api.addresses)}, not the " <>
           "node's #{named(node)}, after #{@api_attempts} attempts"}

      {:error, _message} = error ->
        error
    end
  end

  defp named(addresses) do
    if Enum.empty?(addresses), do: "no address", else: Enum.join(addresses, ", ")
  end

  # The API server's addresses, as the chart writes them in a policy, and its ports.
  defp api_endpoints(cluster, runner) do
    args = ["--request-timeout=5s", "-n", "default", "get", "endpointslice", "kubernetes"]

    with {:ok, slice} <- kubectl_json(cluster, runner, args ++ ["--output", "json"]) do
      addresses =
        for endpoint <- slice["endpoints"] || [],
            address <- endpoint["addresses"] || [],
            into: MapSet.new(),
            do: cidr(address)

      ports = for port <- slice["ports"] || [], into: MapSet.new(), do: port["port"]
      {:ok, %{addresses: addresses, ports: ports}}
    end
  end

  @doc """
  The addresses each of EHOS's network policies lets a pod reach the API server at: for each
  policy, the `ipBlock`s of its egress rules to one of `ports`. A policy that has none, or one that
  admits any address, is left out.

      iex> EhosPlatform.K3d.pinned(%{"items" => [
      ...>   %{"spec" => %{"egress" => [
      ...>     %{"to" => [%{"ipBlock" => %{"cidr" => "192.168.107.3/32"}}], "ports" => [%{"port" => 6443}]},
      ...>     %{"to" => [%{"ipBlock" => %{"cidr" => "10.0.0.0/8"}}], "ports" => [%{"port" => 53}]}
      ...>   ]}},
      ...>   %{"spec" => %{"egress" => [
      ...>     %{"to" => [%{"ipBlock" => %{"cidr" => "0.0.0.0/0"}}], "ports" => [%{"port" => 6443}]}
      ...>   ]}}
      ...> ]}, MapSet.new([6443]))
      [MapSet.new(["192.168.107.3/32"])]
  """
  @spec pinned(map(), MapSet.t(pos_integer())) :: [MapSet.t(String.t())]
  def pinned(policies, ports) do
    for policy <- policies["items"] || [],
        cidrs = api_cidrs(policy, ports),
        cidrs != [] and not Enum.any?(cidrs, &String.ends_with?(&1, "/0")),
        do: MapSet.new(cidrs)
  end

  defp api_cidrs(policy, ports) do
    for rule <- get_in(policy, ["spec", "egress"]) || [],
        Enum.any?(rule["ports"] || [], &MapSet.member?(ports, &1["port"])),
        to <- rule["to"] || [],
        cidr = get_in(to, ["ipBlock", "cidr"]),
        is_binary(cidr),
        do: cidr
  end

  defp pinned_addresses(cluster, runner, ports) do
    args = [
      "--request-timeout=5s",
      "get",
      "networkpolicy",
      "--all-namespaces",
      "--selector",
      "app.kubernetes.io/part-of=ehos,app.kubernetes.io/managed-by=Helm",
      "--output",
      "json"
    ]

    with {:ok, policies} <- kubectl_json(cluster, runner, args),
         do: {:ok, pinned(policies, ports)}
  end

  @doc """
  Stops the cluster: `{:ok, :stopped}`, or `{:ok, :absent}` when there is none. Its data stays.
  """
  @spec stop(Cluster.t(), keyword()) :: {:ok, :stopped | :absent} | error()
  def stop(%Cluster{} = cluster, opts \\ []) do
    case presence(cluster, opts) do
      :present -> halt(cluster, runner(opts), progress(opts))
      :absent -> {:ok, :absent}
      {:error, _message} = error -> error
    end
  end

  defp halt(cluster, runner, progress) do
    progress.({:step, "Stopping the cluster #{cluster.name}"})

    with :ok <- ran("k3d", k3d(cluster, runner, ["cluster", "stop", cluster.name])),
         do: {:ok, :stopped}
  end

  @doc """
  Deletes the cluster with its registry and all their data: `{:ok, :deleted}`, or
  `{:ok, :absent}` when there is none, without a question; whether to delete is the caller's.
  When k3d cannot list its clusters, as with Docker stopped, it says why and deletes nothing.

  k3d deletes the registry that it made with the cluster when it reads the cluster's
  configuration, which is written again first. It takes its entries out of the cluster's
  kubeconfig, and the context it was renamed to is taken out too, also when the cluster is
  already gone.
  """
  @spec delete(Cluster.t(), keyword()) :: {:ok, :deleted | :absent} | error()
  def delete(%Cluster{} = cluster, opts \\ []) do
    case presence(cluster, opts) do
      :present -> remove(cluster, runner(opts), progress(opts))
      :absent -> forgotten(cluster, runner(opts))
      {:error, _message} = error -> error
    end
  end

  defp remove(cluster, runner, progress) do
    progress.({:step, "Deleting the cluster #{cluster.name}"})

    with :ok <- write_config(cluster),
         :ok <-
           ran(
             "k3d",
             k3d(cluster, runner, ["cluster", "delete", "--config", cluster.config_file])
           ),
         :ok <- forget_context(cluster, runner),
         do: {:ok, :deleted}
  end

  # A delete that stopped after k3d removed the cluster can have left the renamed context.
  defp forgotten(cluster, runner) do
    with :ok <- forget_context(cluster, runner), do: {:ok, :absent}
  end

  defp forget_context(%Cluster{context: context, name: name}, _runner)
       when context == "k3d-" <> name,
       do: :ok

  # A kubeconfig of its own that is gone holds no context to take out.
  # sobelow_skip ["Traversal.FileModule"]
  defp forget_context(%Cluster{kubeconfig: kubeconfig} = cluster, runner) do
    if is_nil(kubeconfig) or File.exists?(kubeconfig),
      do: forget_listed(cluster, runner),
      else: :ok
  end

  defp forget_listed(cluster, runner) do
    with {:ok, contexts} <- contexts(cluster, runner) do
      if cluster.context in contexts,
        do: kubectl(cluster, runner, ["config", "delete-context", cluster.context]),
        else: :ok
    end
  end

  @doc """
  Pushes the image `source`, which this computer's Docker holds, to the cluster's registry as
  `name`, through its port on 127.0.0.1. Returns its digest and the reference the cluster pulls it
  by, `<registry>:<port>/<name>@<digest>`, which a deployment names.

  Options: `:runner`, and `:tag`, the tag of the pushed image, `dev` by default.
  """
  @spec push(Cluster.t(), String.t(), String.t(), keyword()) ::
          {:ok, %{digest: String.t(), reference: String.t()}} | error()
  def push(%Cluster{} = cluster, name, source, opts \\ []) do
    runner = runner(opts)
    tag = "localhost:#{cluster.registry_port}/#{name}:#{Keyword.get(opts, :tag, "dev")}"

    with :ok <- ran("docker", runner.run("docker", ["tag", source, tag])),
         {:ok, digest} <- pushed_digest(runner, tag) do
      {:ok, %{digest: digest, reference: "#{Cluster.image_prefix(cluster)}#{name}@#{digest}"}}
    end
  end

  defp pushed_digest(runner, tag) do
    case runner.run("docker", ["push", tag]) do
      {output, 0} -> digest(output)
      result -> failure("docker", result)
    end
  end

  defp digest(push_output) do
    case Regex.run(~r/digest: (sha256:[0-9a-f]{64})/, push_output, capture: :all_but_first) do
      [digest] ->
        {:ok, digest}

      nil ->
        {:error, Failure.new("`docker push` did not report a digest.", "docker", push_output)}
    end
  end

  defp list(cluster, runner) do
    case k3d(cluster, runner, ["cluster", "list", "--output", "json"]) do
      {output, 0} -> clusters(output)
      result -> failure("k3d", result)
    end
  end

  defp clusters(output) do
    case Jason.decode(json(output, "[")) do
      {:ok, clusters} when is_list(clusters) ->
        {:ok, clusters}

      _other ->
        {:error,
         Failure.new("k3d listed its clusters in a form this does not read.", "k3d", output)}
    end
  end

  # Every k3d command with the cluster's own kubeconfig, since `k3d cluster delete` and
  # `k3d kubeconfig merge` otherwise write the default one (eh-os D-268).
  defp k3d(%Cluster{kubeconfig: nil}, runner, args), do: runner.run("k3d", args)

  defp k3d(%Cluster{kubeconfig: kubeconfig}, runner, args),
    do: runner.run_env("k3d", args, [{"KUBECONFIG", kubeconfig}])

  defp kubectl(cluster, runner, args),
    do: ran("kubectl", runner.run("kubectl", config_args(cluster, args)))

  # `kubectl config` acts on a file, not on a context.
  defp config_args(%Cluster{kubeconfig: nil}, args), do: args

  defp config_args(%Cluster{kubeconfig: kubeconfig}, args),
    do: ["--kubeconfig", kubeconfig | args]

  defp kubectl_json(cluster, runner, args) do
    case runner.run("kubectl", kubectl_args(cluster, args)) do
      {output, 0} -> object(output)
      result -> failure("kubectl", result)
    end
  end

  # kubectl's warnings share the output, before the JSON.
  defp object(output) do
    case Jason.decode(json(output, "{")) do
      {:ok, %{} = decoded} ->
        {:ok, decoded}

      _other ->
        {:error, Failure.new("kubectl answered something other than JSON.", "kubectl", output)}
    end
  end

  # The runner merges stderr into the output, so JSON starts at the first line that opens it.
  defp json(output, opening) do
    output
    |> String.split("\n")
    |> Enum.drop_while(&(not String.starts_with?(&1, opening)))
    |> Enum.join("\n")
  end

  defp ran(_program, {_output, 0}), do: :ok
  defp ran(program, result), do: failure(program, result)

  defp failure(program, {:error, :not_found}),
    do: {:error, "`#{program}` is not installed, or not on the PATH"}

  defp failure(program, {output, status}), do: {:error, Failure.exited(program, status, output)}

  defp runner(opts), do: Keyword.get(opts, :runner, CommandRunnerImpl)
  defp clock(opts), do: Keyword.get(opts, :clock, ClockImpl)
  defp progress(opts), do: Keyword.get(opts, :progress, fn _event -> :ok end)
end
