defmodule EhosPlatform.K3d.Subnet do
  @moduledoc """
  Whether another Docker network holds a part of the subnet a local cluster's network needs
  (eh-os D-268). The subnet of each cluster is fixed, so Docker refuses to make the cluster's
  network while another network's subnet overlaps it, and k3d then fails with Docker's words
  alone. A wider network, such as one on 10.0.0.0/8, overlaps as much as one on the same subnet.

  The cluster's own network, `k3d-<name>`, is not another: k3d uses it again when it makes the
  cluster. A route of this computer to the same addresses, as a VPN adds, does not stop Docker,
  which makes the network all the same.
  """

  import Bitwise

  alias EhosPlatform.CommandRunnerImpl
  alias EhosPlatform.K3d.Cluster

  @doc """
  The other Docker networks whose subnet overlaps `cluster`'s, each `{network, subnet}`, in the
  order Docker lists them: `[]` when none does, or when Docker does not list its networks, since
  k3d then says what Docker says.

  Options: `:runner`, the `EhosPlatform.CommandRunner` that asks Docker.
  """
  @spec taken(Cluster.t(), keyword()) :: [{String.t(), String.t()}]
  def taken(%Cluster{} = cluster, opts \\ []) do
    runner = Keyword.get(opts, :runner, CommandRunnerImpl)
    own = "k3d-#{cluster.name}"

    for {network, subnet} <- networks(runner),
        network != own,
        overlap?(subnet, cluster.subnet),
        do: {network, subnet}
  end

  defp networks(runner) do
    case runner.run("docker", ["network", "ls", "--quiet"]) do
      {output, 0} -> inspected(runner, String.split(output, "\n", trim: true))
      _no_answer -> []
    end
  end

  # A network removed between the two commands fails `inspect`, which still prints the others.
  # Only a line Docker gave counts: its warnings and errors share the output.
  defp inspected(runner, ids) do
    format = ~S({{.Name}}{{range .IPAM.Config}}	{{.Subnet}}{{end}})

    case runner.run("docker", ["network", "inspect", "--format", format | ids]) do
      {output, _status} when is_binary(output) ->
        for line <- String.split(output, "\n", trim: true),
            [network | subnets] = String.split(String.trim(line), "\t"),
            subnet <- subnets,
            do: {network, subnet}

      _no_answer ->
        []
    end
  end

  @doc """
  Whether the subnets `a` and `b`, in CIDR notation, share an address: one holds the other, or
  both are the same. Subnets of IPv4 and IPv6 never overlap, and one that does not parse overlaps
  nothing.

      iex> EhosPlatform.K3d.Subnet.overlap?("10.0.0.0/8", "10.249.0.0/24")
      true

      iex> EhosPlatform.K3d.Subnet.overlap?("10.248.0.0/24", "10.249.0.0/24")
      false
  """
  @spec overlap?(String.t(), String.t()) :: boolean()
  def overlap?(a, b) do
    with {:ok, {bits, first, first_length}} <- parsed(a),
         {:ok, {^bits, second, second_length}} <- parsed(b) do
      shift = bits - min(first_length, second_length)
      first >>> shift == second >>> shift
    else
      _other -> false
    end
  end

  defp parsed(cidr) do
    with [address, length] <- String.split(cidr, "/"),
         {:ok, ip} <- :inet.parse_strict_address(String.to_charlist(address)),
         bits = if(tuple_size(ip) == 4, do: 32, else: 128),
         {length, ""} when length in 0..bits//1 <- Integer.parse(length) do
      {:ok, {bits, integer(ip), length}}
    else
      _unread -> :error
    end
  end

  # IPv4's four parts have 8 bits each, IPv6's eight have 16.
  defp integer(ip) do
    size = if tuple_size(ip) == 4, do: 8, else: 16
    ip |> Tuple.to_list() |> Enum.reduce(0, &(&2 <<< size ||| &1))
  end

  @doc """
  What to tell a person about networks that hold a part of `cluster`'s subnet: which, and that the
  cluster cannot be made until the subnet is free. It warns that a network may carry data. The
  command it gives names no network: a name is Docker's, and may hold the shell's syntax.

      iex> cluster = EhosPlatform.K3d.Cluster.ehos(config_file: "k3d.yaml")
      iex> EhosPlatform.K3d.Subnet.said([{"k3d-old", "10.248.0.0/24"}], cluster)
      "The Docker network k3d-old (10.248.0.0/24) overlaps 10.248.0.0/24, the subnet the " <>
        "network of the cluster ehos needs. Run `docker network inspect NETWORK` to see what " <>
        "uses it. Remove it only if you no longer need what runs on it: that can delete data. " <>
        "Then run this again"
  """
  @spec said([{String.t(), String.t()}, ...], Cluster.t()) :: String.t()
  def said(taken, %Cluster{} = cluster) do
    "The Docker #{networks_said(taken)} #{cluster.subnet}, the subnet the network of the " <>
      "cluster #{cluster.name} needs. Run `docker network inspect NETWORK` to see what uses " <>
      "#{it(taken)}. Remove #{it(taken)} only if you no longer need what runs on #{it(taken)}: " <>
      "that can delete data. Then run this again"
  end

  defp networks_said([{network, subnet}]), do: "network #{network} (#{subnet}) overlaps"

  defp networks_said(taken),
    do:
      "networks " <>
        Enum.map_join(taken, ", ", fn {network, subnet} -> "#{network} (#{subnet})" end) <>
        " overlap"

  defp it([_one]), do: "it"
  defp it(_many), do: "them"
end
