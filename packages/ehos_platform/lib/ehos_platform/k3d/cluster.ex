defmodule EhosPlatform.K3d.Cluster do
  @moduledoc """
  A local k3d cluster, described by parameters (eh-os D-268): the developer's `ehos`, which
  `mix ehos.cluster` makes, and `ehos-local`, which `ehosctl local` makes. The two differ in each
  name, registry, context, Docker subnet and kubeconfig, so neither command changes or deletes the
  other's cluster. Both publish EHOS on port 443 and the registry on 5111, since the address of
  EHOS is one string in the browser and in the cluster (eh-os D-45): only one of them runs at a
  time.

  Every port is published on 127.0.0.1 alone, the Kubernetes API's too, so that nothing else on
  the network reaches the cluster.

  The fields:

    * `:name` — the cluster's name to k3d, and the prefix of its containers' names.
    * `:context` — the kubeconfig context of the cluster. k3d writes `k3d-<name>`, and
      `EhosPlatform.K3d.create/2` renames it when this is another.
    * `:kubeconfig` — the file the kubeconfig is written to, at an absolute path in a directory of the cluster's own, which `EhosPlatform.K3d.create/2` keeps
      to this user (0700), and that every
      `k3d` command gets as `KUBECONFIG`, since `k3d cluster delete` otherwise writes the person's
      own `~/.kube/config` again; `nil` for the default file, as the developer's cluster has it.
    * `:registry`, `:registry_port` — the registry k3d makes with the cluster: the name the
      cluster pulls by, and its port on 127.0.0.1, where this computer pushes.
    * `:https_port` — the port of EHOS's ingress on 127.0.0.1, 443, which the address of EHOS
      names.
    * `:subnet` — the Docker network's subnet.
    * `:restart` — whether Docker starts the cluster's containers again after a restart. A node
      that came back by itself can have another address, which EHOS's network policies do not
      name, so `ehos-local` waits for its `start`.
    * `:k3s` — the k3s the cluster runs, as rancher/k3s tags it. `EhosPlatform.K3d.Definition.k3s/0`
      unless a caller names an older one, as eh-os's Cluster job does for the oldest Kubernetes a
      release names.
    * `:config_file` — where the k3d configuration of the cluster is written.
    * `:command` — the command a person runs on the cluster, which messages name, such as
      `mix ehos.cluster` or `ehosctl local`.
  """

  alias EhosPlatform.K3d.Definition

  @enforce_keys [:name, :context, :registry, :subnet, :restart, :config_file, :command]
  defstruct @enforce_keys ++
              [
                kubeconfig: nil,
                registry_port: 5111,
                https_port: 443,
                k3s: Definition.k3s()
              ]

  @type t :: %__MODULE__{
          name: String.t(),
          context: String.t(),
          kubeconfig: Path.t() | nil,
          registry: String.t(),
          registry_port: :inet.port_number(),
          https_port: :inet.port_number(),
          subnet: String.t(),
          restart: boolean(),
          k3s: String.t(),
          config_file: Path.t(),
          command: String.t()
        }

  @doc """
  The developer's cluster, `ehos`, which `mix ehos.cluster` makes: its context is k3d's own,
  written into the default kubeconfig, and Docker starts its containers again, as before
  eh-os D-268. `opts` sets `:config_file`, which it needs, and may set any other field. A
  `:kubeconfig` it sets is checked as in `ehos_local/1`, and raises the same `ArgumentError`.

      iex> cluster = EhosPlatform.K3d.Cluster.ehos(config_file: "_build/k3d/ehos.yaml")
      iex> {cluster.name, cluster.context, cluster.kubeconfig, cluster.registry, cluster.subnet}
      {"ehos", "k3d-ehos", nil, "k3d-ehos-registry.localhost", "10.248.0.0/24"}
  """
  @spec ehos(keyword()) :: t()
  def ehos(opts) do
    __MODULE__
    |> struct!(
      Keyword.merge(
        [
          name: "ehos",
          context: "k3d-ehos",
          registry: "k3d-ehos-registry.localhost",
          # eh-os's tests give a container an address of their choosing in the network's last
          # /28, which Docker allows only on a network with a subnet a user configured (eh-os
          # D-170).
          subnet: "10.248.0.0/24",
          restart: true,
          command: "mix ehos.cluster"
        ],
        opts
      )
    )
    |> own_kubeconfig_when_set!()
    |> valid!()
  end

  @doc """
  A person's cluster, `ehos-local`, which `ehosctl local` makes: its context is `ehos-local`, in a
  kubeconfig of its own, and its containers wait for `ehosctl local start` (eh-os D-268). `opts`
  sets `:config_file` and `:kubeconfig`, an absolute path, which it needs, and may set any other
  field. The kubeconfig's directory is the cluster's own: `EhosPlatform.K3d.create/2` makes it
  readable to this user alone (0700). A kubeconfig that is not one raises an `ArgumentError`, as do a port of EHOS other than
  443 and a `:k3s` that is not a release, here and in `ehos/1`.

      iex> cluster = EhosPlatform.K3d.Cluster.ehos_local(
      ...>   config_file: "/home/a/.ehos/local/k3d.yaml",
      ...>   kubeconfig: "/home/a/.ehos/local/kubeconfig"
      ...> )
      iex> {cluster.name, cluster.context, cluster.registry, cluster.subnet, cluster.restart}
      {"ehos-local", "ehos-local", "k3d-ehos-local-registry.localhost", "10.249.0.0/24", false}
  """
  @spec ehos_local(keyword()) :: t()
  def ehos_local(opts) do
    __MODULE__
    |> struct!(
      Keyword.merge(
        [
          name: "ehos-local",
          context: "ehos-local",
          registry: "k3d-ehos-local-registry.localhost",
          subnet: "10.249.0.0/24",
          restart: false,
          command: "ehosctl local"
        ],
        opts
      )
    )
    |> own_kubeconfig!()
    |> valid!()
  end

  defp own_kubeconfig_when_set!(%__MODULE__{kubeconfig: nil} = cluster), do: cluster
  defp own_kubeconfig_when_set!(cluster), do: own_kubeconfig!(cluster)

  # An empty KUBECONFIG is the default file to k3d and kubectl alike, and one with `:` a list to
  # k3d, so the kubeconfig of its own is one absolute path.
  defp own_kubeconfig!(%__MODULE__{kubeconfig: kubeconfig} = cluster) do
    if is_binary(kubeconfig) and Path.type(kubeconfig) == :absolute and
         not String.contains?(kubeconfig, ":"),
       do: cluster,
       else:
         raise(
           ArgumentError,
           "the cluster #{cluster.name} needs a kubeconfig of its own, at an absolute path " <>
             "without a colon"
         )
  end

  # A caller's mistake raises, as in the rest of the package. 443 is what EHOS's address names
  # (eh-os D-45), and the k3s is compared with what the nodes run.
  # rancher/k3s tags a release `v1.37.1-k3s1`; a node reports `v1.37.1+k3s1`, which no image tag
  # can hold. Its version must parse too (`v01.37.1-k3s1` does not), since checking the cluster
  # compares it with the nodes'.
  defp valid!(%__MODULE__{https_port: 443, k3s: k3s} = cluster) do
    if is_binary(k3s) and Regex.match?(~r/\Av\d+\.\d+\.\d+-k3s\d+\z/, k3s) and
         match?({:ok, _}, Definition.kubernetes(k3s)),
       do: cluster,
       else:
         raise(
           ArgumentError,
           "the k3s of the cluster #{cluster.name} must be a release as rancher/k3s tags it, " <>
             "such as #{Definition.k3s()}, not #{inspect(k3s)}"
         )
  end

  defp valid!(cluster),
    do:
      raise(
        ArgumentError,
        "the cluster #{cluster.name} publishes EHOS on 443, which its address names"
      )

  @doc """
  The name of the cluster's server node's container, which holds its address and the number of
  its definition.

      iex> EhosPlatform.K3d.Cluster.server(EhosPlatform.K3d.Cluster.ehos(config_file: "k3d.yaml"))
      "k3d-ehos-server-0"
  """
  @spec server(t()) :: String.t()
  def server(%__MODULE__{name: name}), do: "k3d-#{name}-server-0"

  @doc """
  The name of the cluster's load balancer's container, which publishes port 443.

      iex> EhosPlatform.K3d.Cluster.load_balancer(EhosPlatform.K3d.Cluster.ehos(config_file: "k3d.yaml"))
      "k3d-ehos-serverlb"
  """
  @spec load_balancer(t()) :: String.t()
  def load_balancer(%__MODULE__{name: name}), do: "k3d-#{name}-serverlb"

  @doc """
  The containers k3d makes for the cluster and keeps: the server node, the load balancer and the
  registry, whose container has the registry's name.
  """
  @spec containers(t()) :: [String.t()]
  def containers(cluster), do: [server(cluster), load_balancer(cluster), cluster.registry]

  @doc """
  The address of EHOS on this computer and in the cluster (eh-os D-45).

      iex> EhosPlatform.K3d.Cluster.url(EhosPlatform.K3d.Cluster.ehos(config_file: "k3d.yaml"))
      "https://ehos.localhost"
  """
  @spec url(t()) :: String.t()
  def url(%__MODULE__{https_port: 443}), do: "https://ehos.localhost"

  @doc """
  The prefix of an image in the cluster's registry, as the cluster pulls it.

      iex> EhosPlatform.K3d.Cluster.image_prefix(EhosPlatform.K3d.Cluster.ehos(config_file: "k3d.yaml"))
      "k3d-ehos-registry.localhost:5111/"
  """
  @spec image_prefix(t()) :: String.t()
  def image_prefix(cluster), do: "#{cluster.registry}:#{cluster.registry_port}/"

  @doc """
  The k3d configuration of the cluster, as a map that `EhosPlatform.K3d.config/1` writes as JSON,
  which k3d reads as YAML: the definition of `EhosPlatform.K3d.Definition` with the cluster's
  parameters, every port on 127.0.0.1, and the number of the definition as a label of the
  server's container.
  """
  @spec config(t()) :: map()
  def config(%__MODULE__{} = cluster) do
    server = ["server:*"]

    %{
      "apiVersion" => "k3d.io/v1alpha5",
      "kind" => "Simple",
      "metadata" => %{"name" => cluster.name},
      "servers" => 1,
      "agents" => 0,
      "subnet" => cluster.subnet,
      "image" => Definition.image(cluster.k3s),
      # The Kubernetes API on a port k3d chooses, on 127.0.0.1 alone, which the kubeconfig names.
      "kubeAPI" => %{"host" => "127.0.0.1", "hostIP" => "127.0.0.1"},
      "ports" => [
        %{"port" => "127.0.0.1:#{cluster.https_port}:443", "nodeFilters" => ["loadbalancer"]}
      ],
      "registries" => %{
        "create" => %{
          "name" => cluster.registry,
          "host" => "127.0.0.1",
          "hostPort" => to_string(cluster.registry_port)
        }
      },
      "files" => Definition.files(),
      "options" => %{
        "k3d" => %{"wait" => true},
        "k3s" => %{
          "extraArgs" =>
            for(arg <- Definition.k3s_args(), do: %{"arg" => arg, "nodeFilters" => server})
        },
        "kubeconfig" => %{"updateDefaultKubeconfig" => true, "switchCurrentContext" => false},
        "runtime" => %{
          "labels" => [
            %{
              "label" => "#{Definition.label()}=#{Definition.number()}",
              "nodeFilters" => server
            }
          ]
        }
      }
    }
  end
end
