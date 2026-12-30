defmodule Ehosctl.Local.Status do
  @moduledoc """
  `ehosctl local status`: the cluster `ehos-local`, whether it runs, the release of EHOS on it,
  EHOS's pods, and the disk its containers take (eh-os D-268). It changes nothing.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Local
  alias Ehosctl.Output
  alias EhosPlatform.K3d.Cluster

  @impl Ehosctl.Command
  def name, do: :status

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Show the EHOS on this computer."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Show the cluster ehos-local, whether it runs, the release of EHOS on it, EHOS's pods " <>
          "and the disk that its containers take. It changes nothing."
    ]

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], _parsed, opts) do
    opts = Local.local_opts(opts)

    with {:ok, _docker} <- Local.Docker.check(opts) do
      opts |> Local.presence() |> shown(opts)
    end
  end

  defp shown(:absent, _opts),
    do:
      {:ok,
       %{
         text:
           Output.lines([
             Output.outcome(:unchanged, "There is no EHOS on this computer."),
             "",
             Output.next(["ehosctl local up"])
           ]),
         json: nil
       }}

  defp shown({:error, _kind, _message} = error, _opts), do: error

  defp shown(:present, opts) do
    runner = Local.runner(opts)
    cluster = Local.cluster(opts)
    running? = running?(runner, cluster)

    fields = [
      {"Cluster", "ehos-local"},
      {"State", if(running?, do: "running", else: "stopped")},
      {"Address", Local.url()},
      {"Disk", disk(runner, cluster)}
    ]

    {:ok, %{text: text(running?, fields, opts), json: nil}}
  end

  defp text(false, fields, _opts),
    do: Output.lines([Output.fields([fields]), "", Output.next(["ehosctl local start"])])

  defp text(true, fields, opts) do
    Output.lines([
      Output.fields([fields ++ [{"EHOS", release(opts)}]]),
      "",
      pods(Local.runner(opts), Local.cluster(opts))
    ])
  end

  defp release(opts) do
    case Local.install(opts).what_runs(Local.platform_options(opts)) do
      {:ok, %{running: %{"version" => version}}} -> version
      {:ok, %{running: :unknown}} -> "unknown: EHOS runs, with no record of its release"
      {:ok, _none} -> Output.none()
      {:error, _message} -> "unknown: ehosctl could not read it"
    end
  end

  # Every container of the cluster runs, as Docker says.
  defp running?(runner, cluster) do
    case runner.run("docker", [
           "inspect",
           "--format",
           "{{.State.Running}}" | Cluster.containers(cluster)
         ]) do
      {output, 0} ->
        answers =
          output |> String.split("\n", trim: true) |> Enum.filter(&(&1 in ["true", "false"]))

        answers != [] and Enum.all?(answers, &(&1 == "true"))

      _not_there ->
        false
    end
  end

  # What Docker counts for the cluster's containers: what each wrote, the registry's images among
  # it. Docker's warnings share the output, so only the lines of a container count.
  defp disk(runner, cluster) do
    args = [
      "ps",
      "--all",
      "--size",
      "--filter",
      "name=k3d-#{cluster.name}",
      "--format",
      "{{.Names}}: {{.Size}}"
    ]

    case runner.run("docker", args) do
      {output, 0} ->
        output
        |> String.split("\n", trim: true)
        |> Enum.filter(&String.starts_with?(&1, "k3d-#{cluster.name}"))
        |> Enum.join("\n")
        |> then(&if(&1 == "", do: Output.none(), else: &1))

      _unread ->
        "unknown: ehosctl could not read it"
    end
  end

  defp pods(runner, cluster) do
    args =
      EhosPlatform.K3d.kubectl_args(cluster, [
        "--request-timeout=10s",
        "--namespace",
        "ehos-system",
        "get",
        "pods"
      ])

    case runner.run("kubectl", args) do
      {output, 0} -> Output.lines(["EHOS's pods:", "", String.trim_trailing(output)])
      {output, _status} when is_binary(output) -> Output.tool_output("kubectl", output)
      {:error, :not_found} -> "ehosctl cannot find kubectl to list EHOS's pods."
    end
  end
end
