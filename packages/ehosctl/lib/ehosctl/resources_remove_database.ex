defmodule Ehosctl.ResourcesRemoveDatabase do
  @moduledoc """
  `ehosctl resources remove-database NAME`: takes a database outside the installation out of
  `dataResources.external`, installs the EHOS that runs again, and then deletes the Secret of its
  managing role, `ehos-external-<name>` in `ehos-data`, when ehosctl made it (eh-os D-192, T-29),
  at the version it read before the install (T-58).
  EHOS keeps the resource registered, not listed, and its data stays on the database.

  It runs as `Ehosctl.ExternalDatabaseList` says. EHOS's check before the upgrade refuses the
  change while a resource binding names the database, before Helm changes anything; for a
  database that is gone for good, `ehosctl resources mark-gone` lets those bindings go first.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.ExternalDatabaseList
  alias Ehosctl.Output
  alias EhosPlatform.ExternalDatabases
  alias EhosPlatform.Shell

  @impl Ehosctl.Command
  def name, do: :"remove-database"

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Take a database outside the installation out of the list."

  @impl Ehosctl.Command
  def spec,
    do:
      ExternalDatabaseList.spec(
        "Take a database outside the installation out of the list of resources, and delete " <>
          "the Secret of its managing role that ehosctl made. ehosctl installs the version of " <>
          "EHOS that runs again from its release, through the tunnel to the server. EHOS " <>
          "refuses it while a resource binding names the database. The data on the database " <>
          "stays. Needs GHCR_TOKEN only for private packages.",
        ["The name of the resource, as `ehosctl resources list` shows it."]
      )

  @doc """
  Takes the database out of the list. `opts` as `Ehosctl.Install.call/3`'s: `:install` is the
  module that does the platform's work, `EhosPlatform.Install` by default.
  """
  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    ExternalDatabaseList.changed(parsed, opts, %{
      listed: fn running, entry, _name -> {:ok, List.delete(running, entry)} end,
      preview: &preview/3,
      question: fn entry, name, version ->
        "Take #{entry["name"]} out of the list, install EHOS #{version} on #{name} again, and " <>
          "delete the Secret of its managing role?"
      end,
      before: &read/3,
      done: &done/4,
      left_after_helm: &left_after_helm/4
    })
  end

  defp preview(entry, name, version) do
    Output.lines([
      Output.fields([
        {"ehosctl takes the database #{entry["name"]} outside the installation out of the " <>
           "list of #{name}, which runs EHOS #{version}:",
         [
           {"Server", ExternalDatabaseList.server(entry)},
           {"Database", entry["database"]},
           {"Managing role", "In the Secret #{secret(entry["name"])}"}
         ]}
      ]),
      "",
      "EHOS refuses it while a resource binding names the database. The data on the database " <>
        "stays.",
      "ehosctl installs EHOS #{version} again without the database, then deletes the Secret."
    ])
  end

  # T-58: read under the installation's Lease before the install, and deleted at that version, so
  # the Secret of an addition by an older ehosctl, made since, is kept.
  defp read(entry, name, opts) do
    platform = Keyword.get(opts, :install, EhosPlatform.Install)

    case platform.external_secret(Ehosctl.Install.platform_options(name, opts), entry["name"]) do
      {:ok, held} -> {:ok, held}
      {:error, message} -> {:error, :failed, Ehosctl.PlatformReport.failure(message)}
    end
  end

  # After the install: the database is out of the list whatever happens to its Secret.
  defp done(entry, name, held, opts) do
    database = entry["name"]
    out = "#{name} no longer lists the database #{database} outside the installation."

    case secret_deleted({database, held}, name, opts, out) do
      {:ok, :absent} ->
        {:ok,
         Output.lines([
           Output.outcome(:done, out),
           "The Secret #{secret(database)} was not there."
         ])}

      {:ok, said} ->
        {:ok, Output.lines([Output.outcome(:done, out), said])}

      error ->
        error
    end
  end

  defp secret_deleted({database, held}, name, opts, out) do
    platform = Keyword.get(opts, :install, EhosPlatform.Install)

    deleted =
      platform.delete_external_secret(
        Ehosctl.Install.platform_options(name, opts) ++
          [
            progress: &Ehosctl.PlatformReport.progress/1,
            # T-58: the delete, too, waits for nothing once the Lease is lost.
            held: fn -> Ehosctl.InstallLease.check(Keyword.fetch!(opts, :lease)) end
          ],
        database,
        held
      )

    case deleted do
      {:ok, :deleted} ->
        {:ok, "ehosctl deleted the Secret #{secret(database)} of its managing role."}

      {:ok, :absent} ->
        {:ok, :absent}

      {:ok, {:kept, why}} ->
        {:ok, "ehosctl kept the Secret #{secret(database)}: #{why}."}

      {:error, message} ->
        {:error, :failed,
         message
         |> EhosPlatform.Failure.within(
           "#{out} ehosctl could not delete the Secret #{secret(database)} of its managing " <>
             "role:\n",
           ""
         )
         |> Ehosctl.PlatformReport.failure()
         |> Ehosctl.Failure.with_to_do(read_first(), [by_hand(name, database, held, opts)])}
    end
  end

  # ehos-tools#1700: Helm took the database out of the list, and the run stopped before the delete,
  # which takes only a Secret ehosctl made.
  defp left_after_helm(_entry, _name, nil, _opts), do: nil

  defp left_after_helm(entry, name, held, opts) do
    if ExternalDatabases.holder(held, entry["name"]) == :ours,
      do: secret_left(entry, name, held, opts)
  end

  defp secret_left(entry, name, held, opts),
    do:
      {"Then, once `ehosctl resources list --installation #{Shell.word(name)}` no longer lists " <>
         "#{entry["name"]}, delete the Secret #{secret(entry["name"])} of its managing role with " <>
         "the second. Kubernetes refuses that delete once the Secret changed since ehosctl read it:",
       [by_hand(name, entry["name"], held, opts)]}

  # The Secret read before the install is the one to delete: one that changed since, such as one
  # another command wrote for a database of the same name, is kept.
  defp read_first,
    do:
      "EHOS runs without the database. Once the server answers and no other ehosctl command runs, " <>
        "delete the Secret. Kubernetes refuses this delete once the Secret changed since ehosctl " <>
        "read it:"

  defp by_hand(name, database, held, opts) do
    Ehosctl.KubectlDelete.command(
      "kubectl --kubeconfig #{kubeconfig(name, opts)} --context #{Shell.word("ehos-" <> name)}",
      "/api/v1/namespaces/#{ExternalDatabases.namespace()}/secrets/" <>
        ExternalDatabases.secret_name(database),
      %{
        "uid" => get_in(held, ["metadata", "uid"]),
        "resourceVersion" => get_in(held, ["metadata", "resourceVersion"])
      }
    )
  end

  defp kubeconfig(name, opts),
    do: Shell.word(Path.join([Ehosctl.Server.home(opts), name, "kubeconfig"]))

  defp secret(database),
    do: "#{ExternalDatabases.namespace()}/#{ExternalDatabases.secret_name(database)}"
end
