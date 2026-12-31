defmodule Ehosctl.Local do
  @moduledoc """
  What the subcommands of `ehosctl local` on the platform plane share (eh-os D-268): a released
  EHOS on this computer, in a k3d cluster of its own, `ehos-local`. The group itself is
  `Ehosctl.Local.Group`, which lists them; this module lists none, so a command that uses it
  reaches no other subcommand, such as the governed `ehosctl local setup`.

  What they share is here: the installation `local`, its cluster and the files of both in
  `~/.ehos/local` (the k3d configuration, the kubeconfig, the CA of EHOS, what was installed and the
  kinds of secrets the install has not reported yet),
  and the options every call of `ehos_platform` takes for it. Every `k3d` command runs with that
  kubeconfig, so `~/.kube/config` is never touched. The modules that do the work are given in
  `opts`, for tests: `:k3d` (`EhosPlatform.K3d`), `:ports` (`EhosPlatform.K3d.Ports`), `:subnet`
  (`EhosPlatform.K3d.Subnet`), `:install` (`EhosPlatform.Install`) and `:runner`
  (`Ehosctl.PlatformRunner`).
  """

  alias Ehosctl.Config
  alias EhosPlatform.K3d.Cluster

  # The files `up` makes in the folder of `local`, which `down` deletes, and no other.
  @files ~w(k3d.yaml kubeconfig ca.crt install.json secrets-untold.json)

  @doc "The name of the installation, `local` (`Ehosctl.Config.local/0`)."
  @spec installation() :: String.t()
  def installation, do: Config.local()

  @doc "The address of EHOS on this computer (`Ehosctl.Config.local_url/0`)."
  @spec url() :: String.t()
  def url, do: Config.local_url()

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

  @doc """
  The module that checks the network's subnet: `EhosPlatform.K3d.Subnet`, or the one `opts` gives.
  """
  @spec subnet(keyword()) :: module()
  def subnet(opts), do: Keyword.get(opts, :subnet, EhosPlatform.K3d.Subnet)

  @doc "The module that installs EHOS: `EhosPlatform.Install`, or the one `opts` gives."
  @spec install(keyword()) :: module()
  def install(opts), do: Keyword.get(opts, :install, EhosPlatform.Install)

  @doc """
  `:ok` when the cluster is there, as `presence/1` says, for a command that needs it: none is
  refused with `ehosctl local up`, and a cluster `presence/1` could not see is its refusal.
  """
  @spec present(keyword()) :: :ok | {:error, :failed | :invalid, Ehosctl.Failure.message()}
  def present(opts), do: opts |> presence() |> present_of()

  defp present_of(:present), do: :ok
  defp present_of({:error, _kind, _message} = error), do: error

  defp present_of(:absent),
    do:
      {:error, :failed,
       Ehosctl.Failure.new("There is no EHOS on this computer.",
         advice: "Start one with:",
         to_do: ["ehosctl local up"]
       )}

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
  `local` before, such as those of the developer's cluster at the same address, are replaced. A
  name `local` that another address has is left as it is, and refused.
  """
  @spec keep(keyword()) :: :ok | {:error, Ehosctl.Output.kind(), Ehosctl.Failure.message()}
  def keep(opts) do
    config_dir = config_dir(opts)
    ca_file = Path.join(dir(opts), "ca.crt")

    with {:ok, pem} when is_binary(pem) <-
           Ehosctl.TLS.ca_file_pem(%{"EHOSCTL_CA_FILE" => ca_file}),
         {:ok, _read, _written} <-
           Config.update(config_dir, &kept(&1, pem)) do
      :ok
    else
      {:error, _kind, _message} = error -> error
      _unread -> {:error, :failed, "ehosctl cannot read the CA of EHOS in #{ca_file}."}
    end
  end

  # A name local that another address has is the person's, as `up` refuses to take it: kept.
  defp kept(config, pem) do
    ours = url()

    case config.installations[installation()] do
      %{"url" => other} when other != ours ->
        {:error, :invalid,
         "ehosctl knows the installation local at #{Ehosctl.Refusal.shown(other)}, and keeps " <>
           "it. `ehosctl login` reaches the EHOS on this computer once that name is free."}

      _none_or_ours ->
        {:ok,
         config
         |> Config.put(installation(), ours)
         |> forget_other_ca(pem)
         |> Config.put_ca(installation(), pem)}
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

    # The cluster's own load balancer or registry may hold it too: `EhosPlatform.K3d.start/2`
    # stops that one first.
    case EhosPlatform.K3d.address_holders(cluster, runner: runner(opts)) do
      %{address: address, other: [name | _others]} ->
        {:error, :failed, address_taken(name, address, "k3d-#{cluster.name}")}

      _free ->
        :ok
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
  `:ok` while no other Docker network holds a part of the subnet of the network of `ehos-local`,
  10.249.0.0/24, which `up` cannot change: Docker would refuse to make the network. Else the
  refusal, which names each network with its subnet. It does not tell the person to remove one
  as a harmless step: another cluster, with its data, may use it. The network of `ehos-local`
  itself, left by an earlier run, is not another.
  """
  @spec subnet_free(keyword()) :: :ok | {:error, :failed, Ehosctl.Failure.message()}
  def subnet_free(opts) do
    cluster = cluster(opts)

    case subnet(opts).taken(cluster, runner: runner(opts)) do
      [] -> :ok
      taken -> {:error, :failed, subnet_taken(taken, cluster)}
    end
  end

  defp subnet_taken(taken, cluster) do
    said = Enum.map_join(taken, ", ", fn {network, subnet} -> "#{network} (#{subnet})" end)

    Ehosctl.Failure.new(
      "`ehosctl local` needs the subnet #{cluster.subnet} for its Docker network, and " <>
        "another network holds a part of it: #{said}. ehosctl changed nothing.",
      reason:
        "The network k3d-#{cluster.name} is always on #{cluster.subnet}, and Docker makes no " <>
          "network whose subnet overlaps the subnet of another network.",
      advice:
        "See what uses that network. Remove it, or the cluster that it belongs to, only if " <>
          "you no longer need what runs on it: that can delete data. Then run the command again.",
      # A name is Docker's, which may hold the shell's syntax: quoted, one command each, so that
      # a name no command can hold leaves out its own alone.
      to_do:
        for(
          {network, _subnet} <- taken,
          do: "docker network inspect #{EhosPlatform.Shell.word(network)}"
        )
    )
  end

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
            "command again. A state passphrase that the keychain keeps for local stays " <>
            "under that name: set EHOS_STATE_PASSPHRASE to it for the server's commands."
      )
end
