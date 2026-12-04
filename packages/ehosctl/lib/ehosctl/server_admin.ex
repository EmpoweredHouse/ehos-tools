defmodule Ehosctl.ServerAdmin do
  @moduledoc """
  `ehosctl server admin add | remove | list`: the installation administrators of a server, each
  with an SSH key of their own and a ClusterRoleBinding of their own (eh-os D-199), with
  `EhosPlatform.Server.Administrators`.

  It runs under `ehosctl server` (`c:Ehosctl.Command.mounted/0`), on the platform plane: it works
  over SSH with the key this workstation logs in with, reads the server's address from the
  installation's state, so it needs the state passphrase, and needs no cloud credential. The
  installation is chosen as for every `ehosctl server` command (`Ehosctl.Server.installation/3`).

  `remove` removes the person's SSH entry too, when one has their name (T-48): in the folder that
  owns the state it holds the installation's lock, removes the key, then the entry, which needs a
  sign-in to the cloud account, as `allow --remove` does. From a copy, it removes the key, and
  prints the `allow --remove` command the owner runs.

  On an installation made before eh-os D-199, every administrator holds the shared key: `list`
  shows it unnamed, `add` names it `shared` and adds a person beside it, and `remove shared`
  removes it once a person has access of their own.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.PlatformReport

  @impl Ehosctl.Command
  def name, do: :admin

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Add, remove and list the installation administrators of the server."

  @impl Ehosctl.Command
  def mounted, do: [Ehosctl.ServerAdminKey]

  @where [
    installation: [
      long: "--installation",
      value_name: "NAME",
      help:
        "The installation of the server. By default EHOSCTL_INSTALLATION, else the current " <>
          "installation, else trial."
    ],
    ssh_key: [
      long: "--ssh-key",
      value_name: "PATH",
      help:
        "The private key to log in with. ehosctl keeps its .pub on the server. By default the " <>
          "key that `up` recorded, else ~/.ssh/ehos_oci."
    ]
  ]

  @name [
    value_name: "NAME",
    required: true,
    help:
      "The name of the installation administrator: 1 to 31 lowercase letters, digits and " <>
        "hyphens, that starts with a letter."
  ]

  @impl Ehosctl.Command
  def spec do
    [
      about:
        "Add, remove and list the installation administrators of the server. Each one logs in " <>
          "with an SSH key of their own and has a ClusterRoleBinding of their own. ehosctl " <>
          "changes the server over SSH. It needs the state passphrase, and no cloud credential.",
      subcommands: [
        add: [
          name: "add",
          about:
            "Add an installation administrator: a line with their public key in " <>
              "authorized_keys, then a ClusterRoleBinding to cluster-admin.",
          args: [name: @name],
          options:
            [
              public_key: [
                long: "--public-key",
                value_name: "FILE",
                required: true,
                help:
                  "The .pub file of the new key of the person: one ssh-ed25519 or " <>
                    "ecdsa-sha2-nistp256 key, with no options."
              ]
            ] ++ @where
        ],
        remove: [
          name: "remove",
          about:
            "Remove an installation administrator, or the shared key: their line in " <>
              "authorized_keys, then their user from each ClusterRoleBinding and RoleBinding. " <>
              "ehosctl refuses to remove the last one. It removes their SSH entry too, which " <>
              "needs a sign-in to the cloud account. An SSH session that is open stays open.",
          args: [
            name:
              Keyword.put(@name, :help, "The name of the installation administrator, or shared.")
          ],
          options: @where
        ],
        list: [
          name: "list",
          about:
            "List the installation administrators, each key in authorized_keys that names " <>
              "nobody, each other subject bound to cluster-admin, and the certificate signing " <>
              "requests.",
          options: @where
        ]
      ]
    ]
  end

  @doc """
  Runs `add`, `remove` or `list` through `Ehosctl.ServerAdministrators`. `opts` are what
  `Ehosctl.Server` takes.
  """
  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([subcommand], parsed, opts) do
    administrators = Ehosctl.ServerAdministrators.current()
    server = Keyword.get(opts, :server, EhosPlatform.Server)

    with {:ok, name} <- Ehosctl.Server.installation(parsed.options[:installation], opts),
         {:ok, platform_opts} <- Ehosctl.Server.platform_opts(name, parsed, opts) do
      if subcommand == :remove,
        do: removed(administrators, server, parsed.args.name, platform_opts),
        else: subcommand |> run(administrators, parsed, platform_opts) |> reported()
    end
  end

  defp run(:add, administrators, parsed, platform_opts),
    do:
      administrators.add(
        parsed.args.name,
        Path.expand(parsed.options.public_key),
        platform_opts
      )

  defp run(:list, administrators, _parsed, platform_opts), do: administrators.list(platform_opts)

  # T-48: the person's SSH entry goes with their key. Only the folder that owns the state changes
  # the entries, under the lock, as `allow --remove` does.
  defp removed(administrators, server, person, platform_opts) do
    case entry(server, person, platform_opts) do
      :none ->
        person |> administrators.remove(platform_opts) |> reported()

      :copy ->
        person
        |> administrators.remove(platform_opts)
        |> with_warning(entry_kept(person, platform_opts, "Ask the owner of the state to run:"))
        |> reported()

      :owner ->
        platform_opts[:home]
        |> Ehosctl.Server.with_lock(platform_opts[:name], fn ->
          person
          |> administrators.remove(platform_opts)
          |> entry_removed(server, person, platform_opts)
        end)
        |> reported()
    end
  end

  # A folder whose entries cannot be read has none of this person's that ehosctl can remove: the
  # key goes, and `allow --list` says why the entries cannot be read.
  defp entry(server, person, platform_opts) do
    case server.entries(platform_opts) do
      {:ok, %{entries: entries, copy?: copy?}} ->
        cond do
          not Enum.any?(entries, &(&1.name == person)) -> :none
          copy? -> :copy
          true -> :owner
        end

      {:error, _message} ->
        :none
    end
  end

  defp entry_removed({:ok, report}, server, person, platform_opts) do
    case server.remove_entry(Keyword.put(platform_opts, :entry, person)) do
      {:ok, entry} ->
        {:ok,
         %{
           report
           | outcome: report.outcome <> " " <> entry.outcome,
             warnings: report.warnings ++ entry.warnings
         }}

      {:error, message} ->
        kept = entry_kept(person, platform_opts, "#{message}. To remove it later, run:")
        with_warning({:ok, report}, kept)
    end
  end

  defp entry_removed(refused, _server, _person, _platform_opts), do: refused

  defp entry_kept(person, platform_opts, advice) do
    command =
      "ehosctl server allow --installation #{EhosPlatform.Shell.word(platform_opts[:name])} " <>
        "--remove #{EhosPlatform.Shell.word(person)}"

    {"SSH to the server still admits the addresses of the entry #{person}.",
     "#{advice}\n  #{command}"}
  end

  defp with_warning({:ok, report}, warning),
    do: {:ok, %{report | warnings: report.warnings ++ [warning]}}

  defp with_warning(refused, _warning), do: refused

  defp reported({:ok, report}), do: {:ok, %{text: PlatformReport.text(report), json: nil}}
  defp reported({:error, message}), do: {:error, :failed, PlatformReport.failure(message)}
  defp reported({:error, _kind, _message} = busy), do: busy
end
