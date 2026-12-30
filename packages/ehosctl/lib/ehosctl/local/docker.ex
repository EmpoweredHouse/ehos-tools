defmodule Ehosctl.Local.Docker do
  @moduledoc """
  What `ehosctl local` checks of Docker before it changes anything (eh-os D-268):

    * Docker is installed and answers. `ehosctl` does not install it: it says how, and stops.
    * Docker runs on this computer. A port published on 127.0.0.1 is closed to the network only
      on this computer's own Docker, so a Docker that `DOCKER_HOST` or the Docker context reaches
      by anything but a socket of this computer is refused.
    * On Linux, Docker Engine is 28 or later: an older one lets hosts on the same network reach
      the ports published to 127.0.0.1.

  `room/2` then says what Docker has against what EHOS needs: the memory and the CPUs of eh-os
  D-241's smallest server, and the free disk. Below them, `up` warns and goes on, as `install`
  does. Every program runs through the runner in `opts[:runner]` (`Ehosctl.Local.runner/1`).
  """

  alias Ehosctl.Failure
  alias Ehosctl.Output

  # eh-os D-268: Docker Engine 28 keeps ports published to 127.0.0.1 from hosts on the network.
  @engine 28

  # The disk that a cluster with EHOS and one application takes, with room for images that `push`
  # sends and the databases' growth: the end-to-end test of ehos-tools' CI measures what one takes.
  @disk_gib 20

  @typedoc "What Docker says of itself that `ehosctl local` reads."
  @type info :: %{
          version: String.t(),
          memory: non_neg_integer() | nil,
          cpus: non_neg_integer() | nil,
          root: String.t() | nil
        }

  @doc """
  What Docker says of itself, once it answers, runs on this computer and, on Linux, is Docker
  Engine #{@engine} or later; else the refusal, with nothing changed.
  """
  @spec check(keyword()) :: {:ok, info()} | {:error, Output.kind(), Failure.message()}
  def check(opts) do
    runner = Ehosctl.Local.runner(opts)

    with {:ok, endpoint} <- endpoint(runner),
         :ok <- on_this_computer(endpoint),
         {:ok, info} <- info(runner),
         do: engine(info, Ehosctl.OS.current().type())
  end

  @doc """
  The smallest EHOS on this computer: the memory and CPUs of eh-os D-241's smallest server, and
  the free disk, in bytes and CPUs.

      iex> Ehosctl.Local.Docker.minimum()
      %{memory: 5_192_548_352, cpus: 2, disk: 21_474_836_480}
  """
  @spec minimum() :: %{memory: pos_integer(), cpus: pos_integer(), disk: pos_integer()}
  def minimum do
    %{memory_mib: memory, millicores: millicores} = EhosPlatform.Install.minimum_server()
    %{memory: memory * 1_048_576, cpus: div(millicores, 1000), disk: @disk_gib * 1_073_741_824}
  end

  @doc """
  The warnings for what Docker has below `minimum/0`, each `{head, explanation}`: none when it
  has enough, or when a size cannot be read. The free disk is that of Docker's folder on Linux,
  and of the home folder elsewhere, where Docker keeps its disk in a file there.
  """
  @spec room(info(), keyword()) :: [{String.t(), String.t()}]
  def room(info, opts) do
    minimum = minimum()
    disk = free_disk(disk_path(info, Ehosctl.OS.current().type()), Ehosctl.Local.runner(opts))

    Enum.reject(
      [
        short(info.memory, minimum.memory, &"#{div(&1, 1_048_576)} MiB of memory", :memory),
        short(info.cpus, minimum.cpus, &"#{&1} CPUs", :cpus),
        short(disk, minimum.disk, &"#{div(&1, 1_073_741_824)} GiB of free disk", :disk)
      ],
      &is_nil/1
    )
  end

  defp short(has, needs, said, kind) when is_integer(has) and has < needs,
    do: {"Docker has #{said.(has)}, and EHOS needs #{said.(needs)}.", risk(kind)}

  defp short(_has, _needs, _said, _kind), do: nil

  defp risk(:memory),
    do:
      "Kubernetes may stop EHOS's pods when the memory runs out. Give Docker more memory: " <>
        "Docker Desktop sets it in its settings, under Resources."

  defp risk(:cpus),
    do:
      "Kubernetes may never start the second copy of an application. Give Docker more CPUs: " <>
        "Docker Desktop sets them in its settings, under Resources."

  defp risk(:disk),
    do:
      "A full disk stops EHOS's databases and other containers. Free some disk, or remove " <>
        "Docker's images that you do not use."

  # Docker's own setting first: DOCKER_HOST wins over the context, as Docker reads them.
  defp endpoint(runner) do
    case Ehosctl.SystemEnv.current().get("DOCKER_HOST") do
      host when host not in [nil, ""] -> {:ok, {host, "DOCKER_HOST"}}
      _unset -> context_endpoint(runner)
    end
  end

  defp context_endpoint(runner) do
    case runner.run("docker", ["context", "inspect", "--format", "{{.Endpoints.docker.Host}}"]) do
      {output, 0} -> {:ok, {last_line(output), "the Docker context"}}
      {:error, :not_found} -> {:error, :failed, not_installed()}
      {output, _status} -> {:error, :failed, not_answering(output)}
    end
  end

  # A socket of this computer: a Unix socket, or a named pipe of Docker Desktop on Windows.
  defp on_this_computer({"unix://" <> _path, _from}), do: :ok
  defp on_this_computer({"npipe://" <> _path, _from}), do: :ok

  defp on_this_computer({endpoint, from}),
    do:
      {:error, :invalid,
       Failure.new("`ehosctl local` runs EHOS only on the Docker of this computer.",
         reason:
           "#{from} names the Docker at #{Ehosctl.Refusal.shown(host(endpoint))}. A port that Docker " <>
             "publishes on 127.0.0.1 there is not this computer's, and is closed to nobody on " <>
             "that computer's network. ehosctl changed nothing.",
         advice: "Use the Docker of this computer, such as with: docker context use default"
       )}

  # Its scheme and host alone: a user and a password in it stay out of what ehosctl prints.
  defp host(endpoint) do
    case URI.parse(endpoint) do
      %URI{scheme: scheme, host: host} when is_binary(scheme) and is_binary(host) ->
        "#{scheme}://#{host}"

      _not_a_url ->
        "another computer"
    end
  end

  defp info(runner) do
    case runner.run("docker", ["info", "--format", "{{json .}}"]) do
      {output, 0} -> decoded(output)
      {:error, :not_found} -> {:error, :failed, not_installed()}
      {output, _status} -> {:error, :failed, not_answering(output)}
    end
  end

  # Docker's warnings share the output, before the document.
  defp decoded(output) do
    with "{" <> _rest = line <- last_line(output),
         {:ok, %{"ServerVersion" => version} = info} when is_binary(version) <- JSON.decode(line) do
      {:ok,
       %{
         version: version,
         memory: integer(info["MemTotal"]),
         cpus: integer(info["NCPU"]),
         root: string(info["DockerRootDir"])
       }}
    else
      _unread -> {:error, :failed, not_answering(output)}
    end
  end

  defp integer(value) when is_integer(value) and value > 0, do: value
  defp integer(_other), do: nil

  defp string(value) when is_binary(value) and value != "", do: value
  defp string(_other), do: nil

  defp engine(info, {:unix, :linux}) do
    case Integer.parse(info.version) do
      {major, _rest} when major >= @engine ->
        {:ok, info}

      _older_or_unread ->
        {:error, :invalid,
         Failure.new(
           "`ehosctl local` needs Docker Engine #{@engine} or later, and this one is " <>
             "#{Ehosctl.Refusal.shown(info.version)}.",
           reason:
             "An older Docker Engine lets other hosts on the same network reach the ports " <>
               "that it publishes on 127.0.0.1. ehosctl changed nothing.",
           advice: "Update Docker Engine: https://docs.docker.com/engine/install/"
         )}
    end
  end

  defp engine(info, _other_system), do: {:ok, info}

  defp disk_path(%{root: root}, {:unix, :linux}) when is_binary(root), do: root
  defp disk_path(_info, _system), do: Ehosctl.OS.current().home()

  # `df -Pk` prints a heading, then the path's file system with its free space in KiB, fourth.
  defp free_disk(path, runner) do
    with {output, 0} <- runner.run("df", ["-Pk", path]),
         [_heading, line | _rest] <- String.split(output, "\n", trim: true),
         [_fs, _size, _used, free | _rest] <- String.split(line),
         {kib, ""} <- Integer.parse(free) do
      kib * 1024
    else
      _unread -> nil
    end
  end

  defp last_line(output),
    do: output |> String.split("\n", trim: true) |> List.last("") |> String.trim()

  defp not_installed,
    do:
      Failure.new("ehosctl cannot find Docker. ehosctl changed nothing.",
        reason: "`ehosctl local` runs EHOS in Docker, which it does not install.",
        advice: "Install Docker, then run the command again: https://docs.docker.com/get-docker/"
      )

  defp not_answering(output),
    do:
      Failure.new("Docker does not answer. ehosctl changed nothing.",
        tool_output: [{"docker", output}],
        advice: "Start Docker, such as Docker Desktop, then run the command again."
      )
end
