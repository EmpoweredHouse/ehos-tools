defmodule Ehosctl.ServerAdmin do
  @moduledoc """
  `ehosctl server admin add | remove | list`: the installation administrators of a server, each
  with an SSH key of their own and a ClusterRoleBinding of their own (eh-os D-199), with
  `EhosPlatform.Server.Administrators`.

  It runs under `ehosctl server` (`c:Ehosctl.Command.mounted/0`), on the platform plane: it works
  over SSH with the key this workstation logs in with, and reads the server's address from the
  installation's state, so it needs the state passphrase. `add` and `list` need no cloud
  credential. The installation is chosen as for every `ehosctl server` command (`Ehosctl.Server.installation/3`).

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
  alias Ehosctl.SealedCopy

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
          "installation, else the only server on this computer, else trial."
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

  @last_entry "It is the last entry, and ehosctl keeps at least one. Once another entry " <>
                "admits SSH, run:"

  @impl Ehosctl.Command
  def spec do
    [
      about:
        "Add, remove and list the installation administrators of the server. Each one logs in " <>
          "with an SSH key of their own and has a ClusterRoleBinding of their own. ehosctl " <>
          "changes the server over SSH. It needs the state passphrase. Only remove needs a " <>
          "sign-in to the cloud account, for the SSH entry of the person.",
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
          options: @where ++ Ehosctl.Server.account_options()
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
  def call([:remove], parsed, opts) do
    with {:ok, platform_opts} <- platform_opts(parsed, opts),
         do:
           removed(
             Ehosctl.ServerAdministrators.current(),
             Keyword.get(opts, :server, EhosPlatform.Server),
             parsed.args.name,
             platform_opts
           )
  end

  def call([subcommand], parsed, opts) do
    with {:ok, platform_opts} <- platform_opts(parsed, opts),
         do:
           subcommand
           |> run(Ehosctl.ServerAdministrators.current(), parsed, platform_opts)
           |> reported()
  end

  defp platform_opts(parsed, opts) do
    with {:ok, name} <- Ehosctl.Server.installation(parsed.options[:installation], opts),
         do: Ehosctl.Server.platform_opts(name, parsed, opts)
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
    entries = server.entries(platform_opts)

    entries
    |> entry(person)
    |> removed(administrators, server, person, platform_opts)
    |> Ehosctl.RecoveryCheck.reminded(platform_opts[:name], owns(entries, platform_opts))
    |> reported()
  end

  defp owns({:ok, %{copy?: copy?}}, _platform_opts), do: if(copy?, do: :copy, else: :owner)

  # Entries that cannot be read do not say whose folder it is; its record does.
  defp owns({:error, _message}, platform_opts) do
    place = platform_opts[:home] |> Path.join(platform_opts[:name]) |> SealedCopy.place()
    if SealedCopy.owns_state?(place), do: :owner, else: :copy
  end

  defp removed(entry, administrators, server, person, platform_opts) do
    case entry do
      :none ->
        administrators.remove(person, platform_opts)

      :copy ->
        person
        |> administrators.remove(platform_opts)
        |> with_warning(entry_kept(person, platform_opts, "Ask the owner of the state to run:"))

      :last ->
        person
        |> administrators.remove(platform_opts)
        |> with_warning(entry_kept(person, platform_opts, @last_entry))

      :owner ->
        Ehosctl.Server.with_lock(platform_opts[:home], platform_opts[:name], fn ->
          person
          |> administrators.remove(platform_opts)
          |> entry_removed(server, person, platform_opts)
        end)
    end
  end

  # A folder whose entries cannot be read has none of this person's that ehosctl can remove: the
  # key goes, and `allow --list` says why the entries cannot be read.
  defp entry({:ok, %{entries: entries, copy?: copy?}}, person),
    do: entry(Enum.any?(entries, &(&1.name == person)), entries, copy?)

  defp entry({:error, _message}, _person), do: :none

  # A copy's entries may be old, so only its owner knows whether the entry is the last one. The
  # platform refuses to remove the last entry (T-48).
  defp entry(false, _entries, _copy?), do: :none
  defp entry(true, _entries, true), do: :copy
  defp entry(true, [_last], false), do: :last
  defp entry(true, _entries, false), do: :owner

  defp entry_removed({:ok, report}, server, person, platform_opts),
    do:
      platform_opts
      |> Keyword.put(:entry, person)
      |> server.remove_entry()
      |> with_entry(report, person, platform_opts)

  defp entry_removed(refused, _server, _person, _platform_opts), do: refused

  defp with_entry({:ok, entry}, report, _person, _platform_opts),
    do:
      {:ok,
       %{
         report
         | outcome: report.outcome <> " " <> entry.outcome,
           warnings: report.warnings ++ entry.warnings
       }}

  # What the program printed is shown apart, under its name, as for any failure.
  defp with_entry({:error, message}, report, person, platform_opts) do
    {said, tool_output} = EhosPlatform.Failure.parts(message)

    with_warning(
      {:ok, %{report | tool_output: report.tool_output ++ tool_output}},
      entry_failed(EhosPlatform.Failure.applied?(message), person, platform_opts, said)
    )
  end

  defp entry_failed(false, person, platform_opts, said),
    do: entry_kept(person, platform_opts, "#{sentence(said)} To remove it later, run:")

  # The entries may already be written without the person's, so a removal again can be refused:
  # the list says what is left.
  defp entry_failed(true, person, platform_opts, said),
    do:
      {"The firewall may already have stopped admitting the addresses of the entry #{person}.",
       "#{sentence(said)} To see the entries that are left, run:\n  " <>
         "ehosctl server allow --installation #{EhosPlatform.Shell.word(platform_opts[:name])} " <>
         "--list"}

  defp sentence(said) do
    said = String.trim_trailing(said)
    if String.ends_with?(said, [".", "!", "?"]), do: said, else: said <> "."
  end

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
