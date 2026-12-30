defmodule Ehosctl.Local.Release do
  @moduledoc """
  The release of EHOS that `ehosctl local` installs, and the one rule for Kubernetes it follows
  (eh-os D-268): each release names, in its `release.json`, the oldest Kubernetes that a local
  cluster may run for it, `oldest_kubernetes`, such as `"1.37"`. k3d cannot move a cluster to
  another k3s, so:

    * a release without the field came before `ehosctl local`, and is refused, with the oldest
      release that has it, from 0.51.0 on;
    * a release that needs a newer Kubernetes than the k3s this `ehosctl` pins is refused, with
      advice to update `ehosctl`;
    * a cluster that runs an older Kubernetes than the release needs is refused, with advice to
      make it again with `down` and `up`, which loses its data.

  Each is said before anything changes.
  """

  alias Ehosctl.EhosRelease
  alias Ehosctl.Failure
  alias Ehosctl.GitHub
  alias Ehosctl.Refusal
  alias EhosPlatform.K3d.Definition

  @typedoc """
  A release as `Ehosctl.EhosRelease.installable/2` gives it, with its `"oldest_kubernetes"` as a
  `{major, minor}`.
  """
  @type t :: %{required(String.t()) => String.t() | {non_neg_integer(), non_neg_integer()}}

  @doc """
  The release `version` names, or the newest, once it names its oldest Kubernetes and the k3s
  this `ehosctl` pins is not older. `opts` are `Ehosctl.GitHub`'s.
  """
  @spec find(String.t() | nil, keyword()) ::
          {:ok, t()} | {:error, Ehosctl.Output.kind(), Failure.message()}
  def find(version, opts) do
    with {:ok, releases} <- GitHub.releases("ehos", opts),
         {:ok, release} <- EhosRelease.chosen(releases, version),
         {:ok, described} <- GitHub.release_json(release, opts),
         {:ok, wanted} <- EhosRelease.installable(release, described),
         {:ok, oldest} <- oldest(described, release, releases, opts),
         :ok <- pinned_fits(wanted["version"], oldest) do
      {:ok, Map.put(wanted, "oldest_kubernetes", oldest)}
    end
  end

  @doc """
  The oldest Kubernetes a `release.json` names, `{major, minor}`, or `:error` when it names none,
  or not as `major.minor`.

      iex> Ehosctl.Local.Release.oldest_kubernetes(%{"oldest_kubernetes" => "1.37"})
      {:ok, {1, 37}}

      iex> Ehosctl.Local.Release.oldest_kubernetes(%{"version" => "0.50.0"})
      :error
  """
  @spec oldest_kubernetes(map() | nil) :: {:ok, {non_neg_integer(), non_neg_integer()}} | :error
  def oldest_kubernetes(%{"oldest_kubernetes" => value}) when is_binary(value) do
    case Regex.run(~r/\A(0|[1-9]\d*)\.(0|[1-9]\d*)\z/, value, capture: :all_but_first) do
      [major, minor] -> {:ok, {String.to_integer(major), String.to_integer(minor)}}
      nil -> :error
    end
  end

  def oldest_kubernetes(_described), do: :error

  @doc """
  `:ok` when each of `running`, the k3s of the cluster's nodes as they report it (`v1.37.1+k3s1`),
  is at least the release's oldest Kubernetes; else the refusal, which says to make the cluster
  again.
  """
  @spec cluster_fits([String.t()], t()) :: :ok | {:error, :invalid, Failure.message()}
  def cluster_fits(running, %{"oldest_kubernetes" => oldest, "version" => version}) do
    case Enum.find(running, &older?(&1, oldest)) do
      nil ->
        :ok

      older ->
        {:error, :invalid,
         Failure.new("The cluster ehos-local runs Kubernetes #{minor(older)}.",
           reason:
             "EHOS #{version} needs Kubernetes #{said(oldest)} or later, and k3d cannot move a " <>
               "cluster to another one. ehosctl changed nothing.",
           advice:
             "Make the cluster again. `ehosctl local down` deletes EHOS's data on this computer, " <>
               "and `ehosctl local up` makes a cluster with the Kubernetes of this ehosctl:",
           to_do: ["ehosctl local down", "ehosctl local up"]
         )}
    end
  end

  defp older?(running, oldest) do
    case Definition.kubernetes(running) do
      {:ok, version} -> {version.major, version.minor} < oldest
      :error -> true
    end
  end

  defp minor(running) do
    case Definition.kubernetes(running) do
      {:ok, version} -> "#{version.major}.#{version.minor}"
      :error -> Refusal.shown(running)
    end
  end

  defp said({major, minor}), do: "#{major}.#{minor}"

  defp oldest(described, release, releases, opts) do
    case oldest_kubernetes(described) do
      {:ok, oldest} -> {:ok, oldest}
      :error -> {:error, :invalid, before_local(release, oldest_with(releases, opts))}
    end
  end

  # The field came with EHOS 0.51.0, and every later release has it: the oldest listed from
  # there on, found with no download, since a walk through each release's `release.json` would
  # spend the hourly requests GitHub allows without a token.
  @first_named Version.parse!("0.51.0")

  defp oldest_with(releases, _opts) do
    releases
    |> Enum.filter(&named?/1)
    |> Enum.min_by(&Version.parse!(&1.version), Version, fn -> nil end)
  end

  defp named?(%{version: version}) do
    case Version.parse(version) do
      {:ok, parsed} -> Version.compare(parsed, @first_named) != :lt
      :error -> false
    end
  end

  defp before_local(release, nil),
    do:
      Failure.new(
        "EHOS #{release.version} does not name the oldest Kubernetes it runs on, so it came " <>
          "before `ehosctl local`, which does not install it. ehosctl changed nothing.",
        reason: "No release of EHOS names it yet.",
        advice: "Wait for a later release of EHOS, then run the command again."
      )

  defp before_local(release, newer),
    do:
      Failure.new(
        "EHOS #{release.version} does not name the oldest Kubernetes it runs on, so it came " <>
          "before `ehosctl local`, which does not install it. ehosctl changed nothing.",
        advice: "Give #{newer.version} or a later release:",
        to_do: ["ehosctl local up --version #{newer.version}"]
      )

  defp pinned_fits(version, oldest) do
    {:ok, pinned} = Definition.kubernetes(Definition.k3s())

    if {pinned.major, pinned.minor} >= oldest,
      do: :ok,
      else:
        {:error, :invalid,
         Failure.new(
           "EHOS #{version} needs Kubernetes #{said(oldest)} or later, and this ehosctl makes a " <>
             "cluster with Kubernetes #{pinned.major}.#{pinned.minor}. ehosctl changed nothing.",
           advice: "Update ehosctl, then run the command again: mise upgrade ehosctl"
         )}
  end
end
