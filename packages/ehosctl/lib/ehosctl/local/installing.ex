defmodule Ehosctl.Local.Installing do
  @moduledoc """
  Installs a release of EHOS on the cluster `ehos-local`, for `ehosctl local up` and the repair in
  `ehosctl local start`: through `EhosPlatform.Install.server/1`, the path of a server, as
  `ehosctl install` installs one (eh-os D-268), under the installation's Lease (T-58).

  It gives the three options only `local` takes: the console at `ehos.localhost`, the cluster's
  own registry as the one prefix of images beside EHOS's, and the empty address of the license
  server. It gives no pull credential: the images of EHOS are public, and `GHCR_TOKEN` is never
  read. The chart's other defaults stay: its sizes, no second person for a promotion, and no mail.
  The revisions of Helm that `EhosPlatform.Install.installed/1` could not read are asked about
  first, and passed on as they were read. Helm's history is read once before the Lease is held
  and once after it, so that a change another command made in between is seen.
  """

  alias Ehosctl.InstallLease
  alias Ehosctl.Local
  alias Ehosctl.PlatformReport
  alias EhosPlatform.K3d.Cluster
  alias EhosPlatform.Source

  # Ctrl-C ends ehosctl at once, with no word after it (T-70), so the way on is said before. The
  # same command ends the change that stopped: `up` and `start` end it with its own release, and
  # `upgrade` with that release or a later one.
  @again "If you stop this with Ctrl-C, run the same command again to finish it"

  @doc """
  Installs `wanted`, a release as `Ehosctl.EhosRelease.installable/2` gives it, on `local`, and
  keeps `local` in `config.json` for `login` (`Ehosctl.Local.keep/1`). `parsed`'s `--yes` answers
  the question about revisions that could not be read. `opts`' `:history`, where given, is the
  history of Helm the caller read in this run before the Lease (`t:EhosPlatform.Install.history/0`),
  and `EhosPlatform.Install.installed/1` then reads none of its own before the Lease. It never
  goes to `EhosPlatform.Install.server/1`. `opts`' `:before_install`, where given, runs once the
  Lease is held and before anything changes, and its refusal stops the install; where it gives
  `{:ok, history}`, the history it read under the Lease, the install reads none again.
  Then it says what to do after Ctrl-C, which stops the command with no word after it. Returns
  the report's text, as a result with no JSON, or why it stopped.
  """
  @spec install(%{String.t() => term()}, Optimus.ParseResult.t(), keyword()) ::
          Ehosctl.Command.result() | :not_confirmed
  def install(wanted, parsed, opts) do
    opts = Local.local_opts(opts)

    read = Local.platform_options(opts) ++ Keyword.take(opts, [:history])

    with {:ok, installed} <- platform(Local.install(opts).installed(read)),
         :ok <- Ehosctl.Install.warn_left_out(installed),
         :ok <- Ehosctl.Install.confirmed(Ehosctl.Install.unchecked_question(installed), parsed) do
      InstallLease.held(Local.installation(), opts, &held(wanted, installed.unchecked, &1, opts))
    end
  end

  @doc """
  The options `install/3` gives `EhosPlatform.Install.server/1` for `wanted`, with `unchecked`,
  the revisions asked about, and `held`, the check of the Lease. `opts` as `install/3`'s.
  """
  @spec server_options(
          %{String.t() => term()},
          [pos_integer()],
          (-> :ok | {:error, String.t()}),
          keyword()
        ) ::
          keyword()
  def server_options(wanted, unchecked, held, opts) do
    Local.platform_options(opts) ++
      [
        source: %Source{chart: {:oci, wanted["chart"]}, modules: nil},
        digest: wanted["digest"],
        installed: Map.take(wanted, ["version", "image", "chart"]),
        localhost: true,
        local_registry: Cluster.image_prefix(Local.cluster(opts)),
        license_server_url: "",
        progress: &PlatformReport.progress/1,
        held: held
      ] ++ if(unchecked == [], do: [], else: [unchecked: unchecked])
  end

  defp held(wanted, unchecked, lease, opts) do
    with {:ok, history} <- before_install(opts) do
      Ehosctl.Output.progress(@again)
      server(wanted, unchecked, {lease, history}, opts)
    end
  end

  # The history of Helm read before the Lease was held is never given to the install, which reads
  # its own under the Lease unless `:before_install` gives the one it read there.
  defp before_install(opts) do
    case Keyword.get(opts, :before_install, fn -> :ok end).() do
      :ok -> {:ok, nil}
      {:ok, history} -> {:ok, history}
      refused -> refused
    end
  end

  defp server(wanted, unchecked, {lease, history}, opts) do
    held = fn -> InstallLease.check(lease) end
    options = wanted |> server_options(unchecked, held, opts) |> maybe_put(:history, history)

    case Local.install(opts).server(options) do
      {:ok, report} -> kept(report, opts)
      {:error, message} -> {:error, :failed, PlatformReport.failure(message)}
    end
  end

  defp maybe_put(options, _key, nil), do: options
  defp maybe_put(options, key, value), do: Keyword.put(options, key, value)

  @doc """
  Keeps the installation `local`, its address and the CA in `~/.ehos/local`, in the configuration
  for `ehosctl login` (`Ehosctl.Local.keep/1`). EHOS runs all the same, so a failure is a
  warning. `opts` as `install/3`'s.
  """
  @spec keep(keyword()) :: :ok
  def keep(opts) do
    with {:error, _kind, message} <- Local.keep(opts) do
      Ehosctl.Output.warn(
        "ehosctl could not keep the installation local in its configuration.",
        message_text(message)
      )
    end

    :ok
  end

  defp kept(report, opts) do
    keep(opts)
    {:ok, %{text: PlatformReport.text(for_this_computer(report)), json: nil}}
  end

  # What the install says for a server, left out: `up` and `start` say what to run next
  # themselves, and a recovery kit, which the secrets' warnings send their keys to, is for an
  # installation with real data, which belongs on a server (eh-os D-268).
  defp for_this_computer(report), do: %{report | next: [], secrets: []}

  defp message_text(%Ehosctl.Failure{said: said}), do: said
  defp message_text(message), do: message

  defp platform({:ok, result}), do: {:ok, result}
  defp platform({:error, message}), do: {:error, :failed, PlatformReport.failure(message)}
end
