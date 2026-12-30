defmodule Ehosctl.Local do
  @moduledoc """
  `ehosctl local`: a released EHOS on this computer, in a k3d cluster of its own, `ehos-local`,
  which a person starts, opens, stops and removes with its subcommands (eh-os D-268). Each
  subcommand is a command of its own (`c:Ehosctl.Command.mounted/0`), with its own plane, so a
  governed one can join the group.

  What they share is here: the installation `local`, its cluster and the files of both in
  `~/.ehos/local` (the k3d configuration, the kubeconfig, the CA of EHOS, what was installed and the
  kinds of secrets the install has not reported yet),
  and the options every call of `ehos_platform` takes for it. Every `k3d` command runs with that
  kubeconfig, so `~/.kube/config` is never touched. The modules that do the work are given in
  `opts`, for tests: `:k3d` (`EhosPlatform.K3d`), `:ports` (`EhosPlatform.K3d.Ports`), `:install`
  (`EhosPlatform.Install`) and `:runner` (`Ehosctl.PlatformRunner`).
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Config
  alias EhosPlatform.K3d.Cluster

  # The files `up` makes in the folder of `local`, which `down` deletes, and no other.
  @files ~w(k3d.yaml kubeconfig ca.crt install.json secrets-untold.json)

  @impl Ehosctl.Command
  def name, do: :local

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Run a released EHOS on this computer, in Docker."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Run a released EHOS on this computer, in a k3d cluster of its own, ehos-local, in " <>
          "Docker. It is the installation local, at https://ehos.localhost, which only this " <>
          "computer reaches. A command reaches it only when --installation local, " <>
          "EHOSCTL_INSTALLATION or the link of a project names it: it is never the current " <>
          "installation. Real data belongs on a server.",
      subcommands: []
    ]

  @impl Ehosctl.Command
  def mounted,
    do: [
      Ehosctl.Local.Up,
      Ehosctl.Local.Invite,
      Ehosctl.Local.Status,
      Ehosctl.Local.Stop,
      Ehosctl.Local.Start,
      Ehosctl.Local.Down
    ]

  # `ehosctl local` alone prints its help (`Ehosctl.CLI`): it has subcommands and does not run
  # bare.
  @impl Ehosctl.Command
  def call(_path, _parsed, _opts),
    do: {:error, :invalid, "Name a subcommand of `ehosctl local`, such as up."}

  @doc "The name of the installation, `local` (`Ehosctl.Config.local/0`)."
  @spec installation() :: String.t()
  def installation, do: Config.local()

  @doc "The address of EHOS on this computer."
  @spec url() :: String.t()
  def url, do: "https://ehos.localhost"

  @doc "The folder of `local`'s files: `~/.ehos/local`, or under `opts[:home]`."
  @spec dir(keyword()) :: Path.t()
  def dir(opts), do: Path.join(Ehosctl.Server.home(opts), installation())

  @doc "The files `up` makes in `dir/1`, which `down` deletes."
  @spec files() :: [String.t()]
  def files, do: @files

  @doc """
  The cluster `ehos-local`, with its k3d configuration and its kubeconfig in `dir/1`.

      iex> cluster = Ehosctl.Local.cluster(home: "/home/a/.ehos")
      iex> {cluster.name, cluster.context, cluster.kubeconfig}
      {"ehos-local", "ehos-local", "/home/a/.ehos/local/kubeconfig"}
  """
  @spec cluster(keyword()) :: Cluster.t()
  def cluster(opts) do
    dir = dir(opts)

    Cluster.ehos_local(
      config_file: Path.join(dir, "k3d.yaml"),
      kubeconfig: Path.join(dir, "kubeconfig")
    )
  end

  @doc """
  `opts` with what makes `ehos_platform`'s sentences and `Ehosctl.Install.platform_options/2`
  name the commands of `local`: `ehosctl local start`, with no `--installation`.
  """
  @spec local_opts(keyword()) :: keyword()
  def local_opts(opts),
    do: Keyword.merge(opts, server_command: "ehosctl local", name_in_commands: false)

  @doc "The options every call of `EhosPlatform.Install` for `local` takes. `opts` as the commands'."
  @spec platform_options(keyword()) :: keyword()
  def platform_options(opts),
    do: Ehosctl.Install.platform_options(installation(), local_opts(opts))

  @doc """
  The options every call of `EhosPlatform.K3d` and `EhosPlatform.K3d.Ports` takes: the runner of
  the platform plane, and the progress said on stderr.
  """
  @spec k3d_options(keyword()) :: keyword()
  def k3d_options(opts),
    do: [
      runner: runner(opts),
      progress: &Ehosctl.PlatformReport.progress/1
    ]

  @doc "The runner of the platform plane (`Ehosctl.PlatformRunner`), or the one `opts` gives."
  @spec runner(keyword()) :: module()
  def runner(opts), do: Keyword.get(opts, :runner, Ehosctl.PlatformRunner)

  @doc "The module that makes the cluster: `EhosPlatform.K3d`, or the one `opts` gives."
  @spec k3d(keyword()) :: module()
  def k3d(opts), do: Keyword.get(opts, :k3d, EhosPlatform.K3d)

  @doc "The module that checks the ports: `EhosPlatform.K3d.Ports`, or the one `opts` gives."
  @spec ports(keyword()) :: module()
  def ports(opts), do: Keyword.get(opts, :ports, EhosPlatform.K3d.Ports)

  @doc "The module that installs EHOS: `EhosPlatform.Install`, or the one `opts` gives."
  @spec install(keyword()) :: module()
  def install(opts), do: Keyword.get(opts, :install, EhosPlatform.Install)

  @doc """
  Whether k3d lists the cluster: `:present`, `:absent`, or why it could not say. Without mise or
  the pinned k3d, which only `ehosctl local up` installs, Docker says whether a container of the
  cluster is there: none is `:absent`, and one is refused with the command that installs k3d
  again, since a tool that removed it, such as `mise prune`, left the cluster.
  """
  @spec presence(keyword()) ::
          :present | :absent | {:error, :failed | :invalid, Ehosctl.Failure.message()}
  def presence(opts) do
    with {:ok, mise} <- Ehosctl.Local.Tools.mise(),
         true <- Ehosctl.Local.Tools.k3d?(mise) do
      listed(k3d(opts).presence(cluster(opts), k3d_options(opts)))
    else
      _no_k3d -> without_k3d(opts)
    end
  end

  defp without_k3d(opts) do
    case runner(opts).run("docker", [
           "ps",
           "--all",
           "--quiet",
           "--filter",
           "name=^k3d-ehos-local-"
         ]) do
      {output, 0} -> containers(String.trim(output))
      # Not :absent, after which `down` would delete the files of a cluster that may run.
      failed -> {:error, :failed, docker_failed(failed)}
    end
  end

  defp docker_failed({output, status}) when is_binary(output),
    do:
      Ehosctl.Failure.new(
        "docker ps failed with exit status #{status}, so ehosctl cannot tell whether the " <>
          "cluster ehos-local is there. ehosctl changed nothing.",
        tool_output: [{"docker", output}]
      )

  defp docker_failed({:error, :not_found}),
    do: Ehosctl.Failure.new("ehosctl cannot find docker. ehosctl changed nothing.")

  defp containers(""), do: :absent

  defp containers(_listed) do
    pin = EhosPlatform.Tools.k3d()

    {:error, :invalid,
     Ehosctl.Failure.new(
       "ehosctl cannot find k3d #{pin.version}, which runs the cluster ehos-local.",
       reason:
         "The cluster is in Docker, but mise no longer has its k3d. ehosctl changed nothing.",
       advice: "Install it again with mise, then run the command again:",
       to_do: ["mise install #{Ehosctl.PlatformRunner.backend(pin)}"]
     )}
  end

  defp listed({:error, message}), do: {:error, :failed, Ehosctl.PlatformReport.failure(message)}
  defp listed(presence), do: presence

  @doc """
  A warning for a cluster made with an older definition than this `ehosctl`'s
  (`EhosPlatform.K3d.Definition`): what it lacks, and that `down` and `up` add it and lose the
  data. Nothing is refused. A number that cannot be read is said too.
  """
  @spec warn_definition(keyword()) :: :ok
  def warn_definition(opts) do
    case k3d(opts).definition(cluster(opts), k3d_options(opts)) do
      {:ok, number} -> warn_lacks(EhosPlatform.K3d.Definition.lacks(number))
      {:error, message} -> Ehosctl.Output.warn(said(message))
    end
  end

  defp warn_lacks([]), do: :ok

  defp warn_lacks(lacks),
    do:
      Ehosctl.Output.warn(
        "The cluster ehos-local was made by an earlier ehosctl, and lacks " <>
          Enum.join(lacks, "; ") <> ".",
        "`ehosctl local down`, then `ehosctl local up`, make the cluster again with it. That " <>
          "deletes EHOS's data on this computer."
      )

  defp said(%EhosPlatform.Failure{said: said}), do: said
  defp said(message), do: message

  @doc """
  Keeps `local` in `config.json` at `url/0`, with the CA that EHOS's install wrote in `dir/1`, for
  `ehosctl login --installation local`. It does not make it current (eh-os D-268). The CAs kept for
  `local` before, such as those of the developer's cluster at the same address, are replaced.
  """
  @spec keep(keyword()) :: :ok | {:error, Ehosctl.Output.kind(), Ehosctl.Failure.message()}
  def keep(opts) do
    config_dir = config_dir(opts)
    ca_file = Path.join(dir(opts), "ca.crt")

    with {:ok, pem} when is_binary(pem) <-
           Ehosctl.TLS.ca_file_pem(%{"EHOSCTL_CA_FILE" => ca_file}),
         {:ok, _read, _written} <-
           Config.update(config_dir, fn config ->
             {:ok,
              config
              |> Config.put(installation(), url())
              |> forget_other_ca(pem)
              |> Config.put_ca(installation(), pem)}
           end) do
      :ok
    else
      {:error, _kind, _message} = error -> error
      _unread -> {:error, :failed, "ehosctl cannot read the CA of EHOS in #{ca_file}."}
    end
  end

  @doc "The folder of `config.json`: `opts[:config_dir]`, else `Ehosctl.Config.dir/1`'s."
  @spec config_dir(keyword()) :: Path.t()
  def config_dir(opts),
    do:
      Keyword.get_lazy(opts, :config_dir, fn -> Config.dir(Ehosctl.SystemEnv.current().all()) end)

  # A new cluster's CA: the data CA and the gateway CA kept for the old one go with it. A repair
  # by `start` keeps the cluster's CA, and so keeps them.
  defp forget_other_ca(config, pem) do
    if Config.ca({installation(), config.installations[installation()] || %{}}) ==
         {installation(), pem},
       do: config,
       else: Config.forget_trusted(config, installation())
  end

  @doc """
  `:ok` unless a container that is not the cluster's own holds the address k3d fixed for the
  node on the cluster's network: Docker then does not start the node ("Address already in use"), and k3d's error says
  neither which container nor what to do. The refusal names the container and the command that
  takes it off the network. A node with no fixed address, or no node, is `:ok`: `start` says
  the rest.
  """
  @spec address_free(keyword()) :: :ok | {:error, :failed, Ehosctl.Failure.message()}
  def address_free(opts) do
    cluster = cluster(opts)
    node = EhosPlatform.K3d.Cluster.server(cluster)
    network = "k3d-#{cluster.name}"

    case fixed_address(runner(opts), node, network) do
      nil ->
        :ok

      address ->
        address_holder(
          runner(opts),
          EhosPlatform.K3d.Cluster.containers(cluster),
          network,
          address
        )
    end
  end

  defp fixed_address(runner, node, network) do
    format =
      ~s({{with index .NetworkSettings.Networks "#{network}"}}{{with .IPAMConfig}}) <>
        "{{.IPv4Address}}{{end}}{{end}}"

    case runner.run("docker", ["inspect", "--type", "container", "--format", format, node]) do
      {output, 0} -> output |> String.trim() |> nil_when_empty()
      _no_node -> nil
    end
  end

  defp nil_when_empty(""), do: nil
  defp nil_when_empty(address), do: address

  # Docker lists a network's running containers only, which are the ones that hold an address.
  defp address_holder(runner, own, network, address) do
    # ~S: Go's template reads the \n, which a newline of Elixir's would break.
    format = ~S({{range .Containers}}{{.Name}} {{.IPv4Address}}{{"\n"}}{{end}})

    case runner.run("docker", ["network", "inspect", "--format", format, network]) do
      {output, 0} -> holder(output, own, address, network)
      _no_network -> :ok
    end
  end

  # The cluster's own load balancer or registry may hold it too: `EhosPlatform.K3d.start/2`
  # stops that one first.
  defp holder(listed, own, address, network) do
    holders =
      for line <- String.split(listed, "\n", trim: true),
          [name, held] <- [String.split(line, " ", parts: 2)],
          name not in own,
          held |> String.split("/") |> hd() == address,
          do: name

    case holders do
      [] -> :ok
      [name | _others] -> {:error, :failed, address_taken(name, address, network)}
    end
  end

  defp address_taken(name, address, network),
    do:
      Ehosctl.Failure.new(
        "The container #{name} holds #{address}, the address of the node of ehos-local, so " <>
          "the cluster cannot start. ehosctl changed nothing.",
        reason:
          "k3d fixes the node's address in the network #{network}, and Docker gives no " <>
            "container an address that another one holds.",
        advice: "Take that container off the network, then run the command again:",
        to_do: ["docker network disconnect #{network} #{name}"]
      )

  @doc """
  `:ok` while no other cluster, container or program holds a port the cluster publishes: the
  cluster's own containers may. Else the refusal, which names the developer's cluster `ehos` with
  the command that stops it (eh-os D-268).
  """
  @spec ports_free(keyword()) :: :ok | {:error, :failed, Ehosctl.Failure.message()}
  def ports_free(opts) do
    cluster = cluster(opts)

    case Enum.reject(
           ports(opts).taken(cluster, runner: runner(opts)),
           &match?({_port, {:cluster, "ehos-local"}}, &1)
         ) do
      [] ->
        :ok

      taken ->
        {:error, :failed,
         Ehosctl.Failure.new("`ehosctl local` needs ports 443 and 5111. ehosctl changed nothing.",
           reason: Enum.map_join(taken, " ", &held/1)
         )}
    end
  end

  defp held({port, {:cluster, "ehos"}}),
    do:
      "Port #{port} is held by the developer's cluster ehos. Stop it with `mix ehos.cluster " <>
        "stop` in the checkout of eh-os, then run this again."

  defp held(taken), do: EhosPlatform.K3d.Ports.said(taken) <> "."

  @doc """
  `:ok` unless `dir/1` holds a server of `ehosctl server` under the name `local`, made before the
  name was kept for the EHOS on this computer. `up`, `start` and `down` refuse it: its kubeconfig,
  CA and install record are in the same files as the cluster's.
  """
  @spec server_free(keyword()) :: :ok | {:error, :invalid, Ehosctl.Failure.message()}
  def server_free(opts) do
    if EhosPlatform.Server.made?(home: Ehosctl.Server.home(opts), name: installation()),
      do: {:error, :invalid, server_there(opts)},
      else: :ok
  end

  defp server_there(opts),
    do:
      Ehosctl.Failure.new("The name local is taken.",
        reason:
          "#{dir(opts)} holds a server of `ehosctl server` under the name local. " <>
            "ehosctl changed nothing.",
        advice:
          "Move that folder to another name, which then names the server, and run the " <>
            "command again."
      )
end
