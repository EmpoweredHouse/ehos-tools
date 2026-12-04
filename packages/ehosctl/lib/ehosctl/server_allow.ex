defmodule Ehosctl.ServerAllow do
  @moduledoc """
  `ehosctl server allow [--name NAME] [--address BLOCK]... | --remove ENTRY | --list`: the
  addresses SSH to the server admits, kept as named entries beside the state
  ([T-48](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0048-ehosctl-server-allow-keeps-the-addresses-ssh-admits-as-named-entries-beside-the-state-and-only-the-owner-of-the-state-changes-them.md)),
  with `EhosPlatform.Server.allow/1`, `remove_entry/1` and `entries/1`.

  It runs under `ehosctl server` (`c:Ehosctl.Command.mounted/0`), on the platform plane: a change
  plans and applies the SSH rule of the server's module with the release `up` kept, so it needs
  the state passphrase and a sign-in to the cloud account, as `up` does. A change holds the
  installation's lock (`Ehosctl.Server.with_lock/3`, T-47); `--list` reads the folder alone. A
  copy that does not own the state refuses a change, and prints the command its owner runs.
  """

  @behaviour Ehosctl.Command

  alias EhosPlatform.Report

  @impl Ehosctl.Command
  def name, do: :allow

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Admit SSH to the server from the addresses of one person or range."

  @impl Ehosctl.Command
  def spec do
    [
      about:
        "Admit SSH to the server from the addresses of one installation administrator, or of " <>
          "another holder of a range, and change nothing else. Each entry has a name. ehosctl " <>
          "changes the firewall rule of SSH alone. It needs the state passphrase and a sign-in " <>
          "to the cloud account, as up does. Only the owner of the state changes the entries.",
      options: [
        installation: [
          long: "--installation",
          value_name: "NAME",
          help:
            "The installation of the server. By default EHOSCTL_INSTALLATION, else the current " <>
              "installation, else trial."
        ],
        name: [
          long: "--name",
          value_name: "NAME",
          help:
            "The name of the entry: an installation administrator, or another holder of a " <>
              "range, such as office-vpn. By default your user name on this computer."
        ],
        address: [
          long: "--address",
          value_name: "BLOCK",
          multiple: true,
          help:
            "An IPv4 address or block of the entry, /16 or narrower. Repeat it for each block: " <>
              "the entry gets these blocks alone. By default the public addresses of this " <>
              "computer."
        ],
        remove: [
          long: "--remove",
          value_name: "ENTRY",
          help:
            "Remove an entry: its name, or the block of an entry without a name. ehosctl " <>
              "refuses to remove the last entry."
        ],
        region: [
          long: "--region",
          value_name: "REGION",
          help: "The region on AWS, GCP and OVHcloud. On Oracle, the region of the profile."
        ],
        aws_profile: [long: "--aws-profile", value_name: "PROFILE", help: "The AWS profile."],
        gcp_project: [long: "--gcp-project", value_name: "PROJECT", help: "The GCP project."],
        oci_profile: [
          long: "--oci-profile",
          value_name: "PROFILE",
          help:
            "On Oracle Cloud, the profile in ~/.oci/config. By default the profile that `up` " <>
              "recorded, else DEFAULT."
        ],
        os_cloud: [
          long: "--os-cloud",
          value_name: "ENTRY",
          help:
            "On OVHcloud, the entry in clouds.yaml of OpenStack. By default OS_CLOUD, else ovh."
        ]
      ],
      flags: [
        list: [
          long: "--list",
          help:
            "List the entries, each with its blocks and when it changed. It changes nothing, and " <>
              "needs no sign-in."
        ]
      ]
    ]
  end

  @doc """
  Adds or replaces an entry, removes one with `--remove`, or lists them with `--list`. `opts` are
  what `Ehosctl.Server` takes, `:server` among them.
  """
  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    server = Keyword.get(opts, :server, EhosPlatform.Server)

    with {:ok, action} <- action(parsed),
         {:ok, name} <- Ehosctl.Server.installation(parsed.options[:installation], opts),
         {:ok, text} <-
           held(action, Ehosctl.Server.home(opts), name, fn ->
             run(action, server, name, parsed, opts)
           end) do
      {:ok, %{text: text, json: nil}}
    end
  end

  defp action(%{flags: %{list: true}, options: options}) do
    if Enum.any?([:name, :address, :remove], &given?(options, &1)),
      do:
        {:error, :invalid,
         "--list changes nothing, so it takes no --name, --address or --remove."},
      else: {:ok, :list}
  end

  defp action(%{options: options}) do
    if given?(options, :remove) and (given?(options, :name) or given?(options, :address)),
      do:
        {:error, :invalid,
         "--remove takes the entry alone. Give --name and --address without it to change an entry."},
      else: {:ok, if(given?(options, :remove), do: :remove, else: :allow)}
  end

  defp given?(options, key), do: options[key] not in [nil, []]

  # T-48: a change writes the state, as `up` does, so it holds the lock; a list reads.
  defp held(:list, _home, _name, fun), do: fun.()
  defp held(_change, home, name, fun), do: Ehosctl.Server.with_lock(home, name, fun)

  # A list reads the folder alone, and so does the refusal of a change from a copy: neither
  # downloads the modules of a release (#1391).
  defp run(:list, server, name, parsed, opts),
    do: ran(:list, server, Ehosctl.Server.local_opts(name, parsed, opts), parsed)

  defp run(change, server, name, parsed, opts) do
    local = Ehosctl.Server.local_opts(name, parsed, opts)

    if match?({:ok, %{copy?: true}}, server.entries(local)) do
      ran(change, server, local, parsed)
    else
      with {:ok, platform_opts} <- Ehosctl.Server.platform_opts(name, parsed, opts),
           do: ran(change, server, platform_opts, parsed)
    end
  end

  defp ran(:list, server, platform_opts, _parsed),
    do: platform_opts |> server.entries() |> listed(platform_opts[:name])

  defp ran(:remove, server, platform_opts, parsed),
    do:
      platform_opts
      |> Keyword.put(:entry, parsed.options.remove)
      |> server.remove_entry()
      |> reported()

  defp ran(:allow, server, platform_opts, parsed),
    do:
      platform_opts
      |> Keyword.merge(
        entry: parsed.options[:name],
        addresses: parsed.options[:address] || [],
        default_administrator: Ehosctl.Server.user_name()
      )
      |> server.allow()
      |> reported()

  defp listed({:ok, %{entries: []}}, name),
    do:
      reported(
        {:ok,
         %Report{
           outcome: "ehosctl keeps no SSH entry for ehos-#{name}.",
           next: ["ehosctl server up --installation #{EhosPlatform.Shell.word(name)}"],
           warnings: [
             {"The next up writes the first entry.",
              "It admits the public addresses of this computer, under your name."}
           ]
         }}
      )

  defp listed({:ok, %{entries: entries, copy?: copy?}}, name),
    do:
      reported(
        {:ok,
         %Report{
           outcome: "SSH to ehos-#{name} is admitted from #{count(entries)}.",
           values: Enum.map(entries, &value/1),
           warnings: if(copy?, do: [copy_warning()], else: [])
         }}
      )

  defp listed({:error, _message} = failed, _name), do: reported(failed)

  defp count([_one]), do: "1 entry"
  defp count(entries), do: "#{length(entries)} entries"

  defp value(entry),
    do: {entry.name || "No name", Enum.join(entry.blocks, ", ") <> changed(entry.changed_at)}

  defp changed(nil), do: ""
  defp changed(at), do: ", changed #{Ehosctl.Output.date(at)}"

  defp copy_warning,
    do:
      {"This computer holds a copy of the installation.",
       "The entries are as they were when the copy was made. Only the owner of the state " <>
         "changes them."}

  defp reported({:ok, %Report{} = report}), do: {:ok, Ehosctl.PlatformReport.text(report)}

  defp reported({:error, message}),
    do: {:error, :failed, Ehosctl.PlatformReport.failure(message)}
end
