defmodule EhosPlatform.K3d.Definition do
  @moduledoc """
  What a local cluster is made with, whoever makes it: the k3s it runs, pinned by its digest, the
  flags of k3s, the files k3d writes into the node before k3s starts, among them the API server's
  audit policy (eh-os D-264), and the number of this definition, which `EhosPlatform.K3d` writes
  on the cluster (eh-os D-268).

  A cluster keeps what it was made with: k3d cannot change the flags or the files of a cluster
  that exists. So a change here that a cluster made before lacks gets a new `number/0`, and a line
  in `lacks/1`, which says what such a cluster misses.
  """

  @k3s "v1.37.1-k3s1"
  @k3s_digest "sha256:ca7f37d993d82ef0dcdcfecb2e0e2618ea541dbaffc620c8cedebe01a82acd0d"

  @audit_policy_file Path.join([__DIR__, "..", "..", "..", "priv", "k3d", "audit-policy.yaml"])
  @external_resource @audit_policy_file
  @audit_policy File.read!(@audit_policy_file)

  @audit_policy_path "/etc/rancher/k3s/ehos-audit-policy.yaml"
  @audit_log_path "/var/log/ehos-apiserver/audit.log"

  # What each number added, for a cluster made with an earlier one. A cluster with no number was
  # made before numbers were written, from eh-os's deploy/k3d/ehos.yaml.
  @added %{
    1 =>
      "the Kubernetes API published on 127.0.0.1 alone, and not on every address of this computer"
  }

  @number @added |> Map.keys() |> Enum.max()

  @label "io.empoweredhouse.ehos.definition"

  @doc """
  The k3s a new cluster runs, as rancher/k3s tags it: Kubernetes 1.37.1, k3s's revision 1. The
  Kubernetes of the OpenTofu modules' servers, which eh-os's tests hold equal to it.

      iex> EhosPlatform.K3d.Definition.k3s()
      "v1.37.1-k3s1"
  """
  @spec k3s() :: String.t()
  def k3s, do: @k3s

  @doc """
  The image of k3s `tag`: the pinned one by its digest too, so that a tag moved on Docker Hub
  does not change what runs. Another tag, such as the oldest Kubernetes a release names, which
  eh-os's Cluster job runs in one shard, is named by its tag alone.

      iex> EhosPlatform.K3d.Definition.image("v1.37.1-k3s1")
      "rancher/k3s:v1.37.1-k3s1@sha256:ca7f37d993d82ef0dcdcfecb2e0e2618ea541dbaffc620c8cedebe01a82acd0d"

      iex> EhosPlatform.K3d.Definition.image("v1.36.4-k3s1")
      "rancher/k3s:v1.36.4-k3s1"
  """
  @spec image(String.t()) :: String.t()
  def image(@k3s), do: "rancher/k3s:#{@k3s}@#{@k3s_digest}"
  def image(tag), do: "rancher/k3s:#{tag}"

  @doc """
  The Kubernetes of a k3s, as rancher/k3s tags it or as a node reports it (`v1.37.1+k3s1`): k3s's
  own revision is not part of it. `:error` for anything else.

      iex> EhosPlatform.K3d.Definition.kubernetes("v1.37.1-k3s1")
      {:ok, Version.parse!("1.37.1")}

      iex> EhosPlatform.K3d.Definition.kubernetes("v1.37.1+k3s2")
      {:ok, Version.parse!("1.37.1")}

      iex> EhosPlatform.K3d.Definition.kubernetes("latest")
      :error
  """
  @spec kubernetes(String.t()) :: {:ok, Version.t()} | :error
  def kubernetes("v" <> version) do
    case Regex.run(~r/\A(\d+\.\d+\.\d+)[-+]k3s\d+\z/, version, capture: :all_but_first) do
      [kubernetes] -> Version.parse(kubernetes)
      nil -> :error
    end
  end

  def kubernetes(_other), do: :error

  @doc """
  The number of this definition. A cluster made with an earlier one lacks what `lacks/1` says.

      iex> EhosPlatform.K3d.Definition.number()
      1
  """
  @spec number() :: pos_integer()
  def number, do: @number

  @doc """
  The Docker label of a cluster's containers that holds the number of the definition it was made
  with.

      iex> EhosPlatform.K3d.Definition.label()
      "io.empoweredhouse.ehos.definition"
  """
  @spec label() :: String.t()
  def label, do: @label

  @doc """
  What a cluster made with definition `number` lacks, one sentence for each later number, oldest
  first. `0` is a cluster made before numbers were written.

      iex> EhosPlatform.K3d.Definition.lacks(1)
      []

      iex> EhosPlatform.K3d.Definition.lacks(0)
      ["the Kubernetes API published on 127.0.0.1 alone, and not on every address of this computer"]
  """
  @spec lacks(non_neg_integer()) :: [String.t()]
  def lacks(number) when is_integer(number) and number >= 0 do
    for {added, what} <- Enum.sort(@added), added > number, do: what
  end

  @doc """
  The API server's audit policy (eh-os D-264): the one a server's first boot writes, which
  eh-os's tests hold equal to it. It is `priv/k3d/audit-policy.yaml`.
  """
  @spec audit_policy() :: String.t()
  def audit_policy, do: @audit_policy

  @doc """
  The files k3d writes into the server node before k3s starts: the audit policy, and an empty
  line for the audit log, which EHOS's collector reads and skips. k3d makes no empty file, and a
  file the API server makes itself is readable by root alone.
  """
  @spec files() :: [map()]
  def files,
    do: [
      %{
        "description" => "The API server's audit policy",
        "destination" => @audit_policy_path,
        "nodeFilters" => ["server:*"],
        "source" => @audit_policy
      },
      %{
        "description" => "The API server's audit log, readable by EHOS's collector",
        "destination" => @audit_log_path,
        "nodeFilters" => ["server:*"],
        "source" => "\n"
      }
    ]

  @doc """
  The flags of k3s. EHOS installs its own Traefik, so k3s's bundled one is not installed, nor the
  bindings to cluster-admin it is installed through (eh-os D-117); nor are k3s 1.37's Gateway API
  CRDs, which EHOS does not use (eh-os D-148). The API server writes its audit log to the file
  above, 250 MB at most (eh-os D-264).

      iex> hd(EhosPlatform.K3d.Definition.k3s_args())
      "--disable=traefik"
  """
  @spec k3s_args() :: [String.t()]
  def k3s_args,
    do: [
      "--disable=traefik",
      "--disable=gateway-api-crd",
      "--kube-apiserver-arg=audit-policy-file=#{@audit_policy_path}",
      "--kube-apiserver-arg=audit-log-path=#{@audit_log_path}",
      "--kube-apiserver-arg=audit-log-maxsize=10",
      "--kube-apiserver-arg=audit-log-maxbackup=24",
      "--kube-apiserver-arg=audit-log-maxage=8"
    ]
end
