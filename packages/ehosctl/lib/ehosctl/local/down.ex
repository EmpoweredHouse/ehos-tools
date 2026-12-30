defmodule Ehosctl.Local.Down do
  @moduledoc """
  `ehosctl local down`: deletes the cluster `ehos-local` with EHOS and all its data, after it says
  what is lost and asks; `--yes` answers for a script (eh-os D-268).

  It deletes only what `ehosctl local up` made: the cluster, with its registry, and the files of
  `local` in `~/.ehos/local`. Where the CA that `ehosctl` keeps for `local` is this cluster's, it
  forgets the CAs kept for `local`, so a new cluster does not meet the old ones. It keeps the
  address of `local` and the links of projects to it: without its link, a project's next command
  would go to the current installation, which can be a company's. It then says what stays, each
  with the command that removes it.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Config
  alias Ehosctl.Local
  alias Ehosctl.Output

  # A tag that `ehosctl local push` gives, with its port: `localhost:5111/shop:local`.
  @pushed ~r{\Alocalhost:(\d+)/[a-z0-9]+(?:[._-][a-z0-9]+)*:local\z}

  @impl Ehosctl.Command
  def name, do: :down

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Delete the EHOS on this computer, with its data."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Delete the cluster ehos-local with EHOS and all its data, and the files of the " <>
          "installation local in ~/.ehos/local, after a question. The tools, Docker's images " <>
          "and the sign-in stay: it says how to remove each.",
      flags: [
        yes: [
          long: "--yes",
          help: "Answer yes to the question, for a script."
        ]
      ]
    ]

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    opts = Local.local_opts(opts)

    with {:ok, _docker} <- Local.Docker.check(opts),
         :ok <- Local.server_free(opts),
         presence when presence in [:present, :absent] <- Local.presence(opts),
         :ok <- Ehosctl.Install.confirmed(question(presence), parsed),
         ca = own_ca(opts),
         :ok <- deleted(presence, opts),
         # Before the files: a second `down` after a failure finds the CA in ca.crt again.
         :ok <- cas_forgotten(ca, opts),
         :ok <- files_deleted(opts) do
      {:ok, %{text: text(presence, pushed(opts)), json: nil}}
    else
      :not_confirmed ->
        {:ok, %{text: Output.outcome(:unchanged, "ehosctl changed nothing."), json: nil}}

      error ->
        error
    end
  end

  defp question(:absent), do: nil

  defp question(:present) do
    Output.before_question(
      Output.outcome(
        :warning,
        "This deletes, on this computer, and nobody can get them back:",
        Output.list([
          "The cluster ehos-local, with EHOS, its databases and OpenBao's data.",
          "The applications deployed there, their environments and their data.",
          "The images sent to its registry.",
          "The k3d configuration, the kubeconfig and the CA of EHOS in ~/.ehos/local."
        ])
      )
    )

    "Delete EHOS on this computer?"
  end

  defp deleted(:absent, _opts), do: :ok

  defp deleted(:present, opts) do
    case Local.k3d(opts).delete(Local.cluster(opts), Local.k3d_options(opts)) do
      {:ok, _deleted_or_absent} -> :ok
      {:error, message} -> {:error, :failed, Ehosctl.PlatformReport.failure(message)}
    end
  end

  # Only the files `up` made; the folder goes when nothing else is in it.
  # sobelow_skip ["Traversal.FileModule"]
  defp files_deleted(opts) do
    dir = Local.dir(opts)

    case Enum.find(Local.files(), &(File.rm(Path.join(dir, &1)) not in [:ok, {:error, :enoent}])) do
      nil ->
        _kept_when_not_empty = File.rmdir(dir)
        :ok

      file ->
        {:error, :failed, "ehosctl could not delete #{Path.join(dir, file)}."}
    end
  end

  # The CA of this cluster, read before the file goes, as `Ehosctl.Local.keep/1` read it: EHOS's
  # install writes it as Go encodes a PEM, and `ehosctl` keeps it as Erlang does.
  defp own_ca(opts) do
    case Ehosctl.TLS.ca_file_pem(%{"EHOSCTL_CA_FILE" => Path.join(Local.dir(opts), "ca.crt")}) do
      {:ok, pem} when is_binary(pem) -> pem
      _none_or_unreadable -> nil
    end
  end

  defp cas_forgotten(nil, _opts), do: :ok

  defp cas_forgotten(pem, opts) do
    result =
      Config.update(Local.config_dir(opts), fn config ->
        if Config.ca({Local.installation(), config.installations[Local.installation()] || %{}}) ==
             {Local.installation(), pem},
           do: {:ok, Config.forget_trusted(config, Local.installation())},
           else: {:ok, config}
      end)

    case result do
      {:ok, _read, _written} -> :ok
      {:error, _kind, _message} = error -> error
    end
  end

  # The tags `ehosctl local push` gave images in this computer's Docker, which stay. One that
  # Docker cannot list is left out: `down` deleted the cluster all the same.
  defp pushed(opts) do
    port = Local.cluster(opts).registry_port

    case Local.runner(opts).run("docker", [
           "image",
           "ls",
           "--filter",
           "reference=localhost:#{port}/*",
           "--format",
           "{{.Repository}}:{{.Tag}}"
         ]) do
      {output, 0} ->
        output |> String.split("\n", trim: true) |> Enum.filter(&pushed_tag?(&1, port))

      _failed ->
        []
    end
  end

  # Only a tag `push` gives, `localhost:PORT/NAME:local`: Docker also lists an image whose tag a
  # later push moved, as `NAME:<none>`, and the runner gives its stderr, a warning among it.
  defp pushed_tag?(line, port) do
    Regex.run(@pushed, line) == [line, to_string(port)]
  end

  defp text(presence, pushed) do
    outcome =
      if presence == :present,
        do: Output.outcome(:done, "EHOS on this computer is deleted, with its data."),
        else: Output.outcome(:unchanged, "There is no cluster ehos-local on this computer.")

    Output.lines([
      outcome,
      "",
      "These stay, and each command removes one:",
      "",
      Output.commands("The sign-in to local, of no use once its cluster is gone:", [
        "ehosctl logout --installation local"
      ]),
      "",
      Output.commands("The installation local and the links of projects to it:", [
        "ehosctl installations remove local"
      ]),
      "",
      Output.commands("The images of k3s, k3d and its registry in Docker:", [
        "docker image rm #{Enum.join(images(), " ")}"
      ]),
      "",
      pushed_kept(pushed),
      "",
      Output.commands(
        "The tools that `ehosctl local up` installed with mise. Keep Helm and kubectl if you " <>
          "run `ehosctl server`, `install` or `upgrade`: they use the same ones.",
        uninstalls()
      )
    ])
  end

  defp pushed_kept([]), do: nil

  defp pushed_kept(pushed),
    do:
      Output.commands("The tags that `ehosctl local push` gave images in Docker:", [
        "docker image rm #{Enum.map_join(pushed, " ", &EhosPlatform.Shell.word/1)}"
      ])

  @doc """
  The images in Docker that the cluster was made from, which `down` keeps: k3s's, and k3d's load
  balancer, tools and registry.
  """
  @spec images() :: [String.t()]
  def images do
    k3d = EhosPlatform.Tools.k3d().version

    [
      # By its digest, as k3d pulled it: Docker then holds it with no tag.
      EhosPlatform.K3d.Definition.image(EhosPlatform.K3d.Definition.k3s()),
      "ghcr.io/k3d-io/k3d-proxy:#{k3d}",
      "ghcr.io/k3d-io/k3d-tools:#{k3d}",
      "registry:2"
    ]
  end

  defp uninstalls,
    do:
      Enum.map(
        Local.Tools.pins(),
        &"mise uninstall #{Ehosctl.PlatformRunner.backend(&1)}"
      )
end
