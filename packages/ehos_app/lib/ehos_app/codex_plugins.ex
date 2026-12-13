defmodule EhosApp.CodexPlugins do
  @moduledoc """
  Configures and verifies the native Codex marketplaces used by generated applications.

  The project enables the original plugins at pinned commits. Setup uses Codex's own installer;
  review checks the installed versions, enabled state, source repositories and checkout commits.
  It never consults Claude's cache or copies skills into the application.
  """

  @failure "Cannot verify the pinned Codex plugins. Trust this project in Codex, reconcile " <>
             ".codex/config.toml with this installer's pins, run mix ehos_app.codex.setup, " <>
             "and restart the session before review."

  @doc "Returns the shared pins with the names of their native Codex marketplaces."
  @spec pins() :: [map()]
  defdelegate pins(), to: EhosApp.PluginPins, as: :all

  @doc "Returns project configuration for the pinned Git marketplaces and enabled plugins."
  @spec config() :: String.t()
  def config do
    "# EHOS plugin settings. Keep your other Codex settings when updating these pins.\n\n" <>
      Enum.map_join(marketplaces(), "\n", fn [pin | _] = plugins ->
        """
        [marketplaces.#{pin.marketplace}]
        source_type = "git"
        source = "https://github.com/#{pin.repo}.git"
        ref = "#{pin.commit}"
        """ <>
          Enum.map_join(plugins, fn plugin ->
            """

            [plugins."#{plugin.name}@#{plugin.marketplace}"]
            enabled = true
            """
          end)
      end)
  end

  # Two plugins of one marketplace, as `ehos-app` and `ehos-core`, share its repository and
  # commit, and TOML refuses a table written twice.
  defp marketplaces, do: EhosApp.PluginPins.by_marketplace()

  @doc """
  Installs the configured plugins with Codex and verifies the result.

  Run in a trusted project with its `.codex/config.toml`. `opts[:command]` selects an
  `EhosApp.Command`, defaulting to `EhosApp.CommandImpl`. Failures never include subprocess output.
  """
  @spec setup(Path.t(), keyword()) :: {:ok, [String.t()]} | {:error, String.t()}
  def setup(dir, opts \\ []) do
    command = Keyword.get(opts, :command, EhosApp.CommandImpl)

    with :ok <- configured(dir),
         :ok <- install_all(command, required(dir), dir) do
      check(dir, opts)
    end
  end

  @doc """
  Verifies that the expected plugin versions are enabled and their marketplaces have the pinned commits.

  Missing Codex, malformed answers, different repositories, missing or disabled plugins, stale versions,
  and dirty or stale marketplace checkouts refuse review. A plugin its pin marks optional, as
  `ehos-core`, is not required where the project's `.codex/config.toml` turns it off.
  `opts[:command]` selects `EhosApp.Command`.
  The installed version is Codex's reported version, not a signature of locally modified cache files.
  """
  @spec check(Path.t(), keyword()) :: {:ok, [String.t()]} | {:error, String.t()}
  def check(dir, opts \\ []) do
    command = Keyword.get(opts, :command, EhosApp.CommandImpl)

    with :ok <- configured(dir),
         true <- Enum.all?(required(dir), &installed_at?(&1, command, dir)),
         {:ok, %{"marketplaces" => marketplaces}} when is_list(marketplaces) <-
           ask(command, ["plugin", "marketplace", "list", "--json"], dir),
         true <- Enum.all?(marketplaces(), &held?(hd(&1), marketplaces, command)) do
      {:ok, []}
    else
      _failure -> {:error, @failure}
    end
  end

  defp configured(dir) do
    if File.regular?(Path.join(dir, ".codex/config.toml")), do: :ok, else: {:error, @failure}
  end

  # Each marketplace's plugins that the project needs: every one but an optional plugin that
  # `.codex/config.toml` turns off. `ehos-core` holds no skill a review needs, so a developer may
  # turn it off, and `setup` does not add it back (T-33). A marketplace keeps its first plugin,
  # which `installed_at?/3` asks Codex by.
  defp required(dir) do
    off = turned_off(dir)

    for plugins <- marketplaces(),
        do: Enum.reject(plugins, &(&1[:optional] && "#{&1.name}@#{&1.marketplace}" in off))
  end

  # A config that cannot be read turns nothing off, so every plugin stays required.
  defp turned_off(dir) do
    with {:ok, content} <- File.read(Path.join(dir, ".codex/config.toml")),
         {:ok, %{"plugins" => plugins}} when is_map(plugins) <- Toml.decode(content) do
      for {id, %{"enabled" => false}} <- plugins, do: id
    else
      _other -> []
    end
  end

  defp install_all(command, marketplaces, dir) do
    Enum.reduce_while(marketplaces, :ok, fn [pin | _] = plugins, :ok ->
      with {:ok, _output} <-
             command.run(
               "codex",
               ["plugin", "marketplace", "upgrade", pin.marketplace, "--json"],
               dir
             ),
           :ok <- add_all(command, plugins, dir) do
        {:cont, :ok}
      else
        _failure -> {:halt, {:error, @failure}}
      end
    end)
  end

  defp add_all(command, plugins, dir) do
    Enum.reduce_while(plugins, :ok, fn plugin, :ok ->
      case command.run(
             "codex",
             ["plugin", "add", "#{plugin.name}@#{plugin.marketplace}", "--json"],
             dir
           ) do
        {:ok, _output} -> {:cont, :ok}
        _failure -> {:halt, {:error, @failure}}
      end
    end)
  end

  defp ask(command, args, dir) do
    with {:ok, output} <- command.run("codex", args, dir), do: JSON.decode(output)
  end

  # Filtering avoids contacting unrelated remote plugin catalogs during a local review.
  defp installed_at?([pin | _] = plugins, command, dir) do
    case ask(command, ["plugin", "list", "--marketplace", pin.marketplace, "--json"], dir) do
      {:ok, %{"installed" => installed}} when is_list(installed) ->
        Enum.all?(plugins, &installed?(&1, installed))

      _failure ->
        false
    end
  end

  defp installed?(pin, installed) do
    Enum.any?(installed, fn
      %{"pluginId" => id, "version" => version, "installed" => true, "enabled" => true} = plugin ->
        id == "#{pin.name}@#{pin.marketplace}" and version == pin.version and source?(plugin, pin)

      _other ->
        false
    end)
  end

  defp source?(%{"marketplaceSource" => %{"sourceType" => "git", "source" => source}}, pin),
    do: source == "https://github.com/#{pin.repo}.git"

  defp source?(_entry, _pin), do: false

  defp held?(pin, marketplaces, command) do
    entry = Enum.find(marketplaces, &(is_map(&1) and &1["name"] == pin.marketplace))
    checkout?(entry, pin, command)
  end

  # Codex writes its own install record into the checkout; every other untracked file counts.
  defp checkout?(%{"root" => root} = entry, pin, command) when is_binary(root) do
    with true <- source?(entry, pin),
         {:ok, revision} <- command.run("git", ["rev-parse", "HEAD"], root),
         true <- String.trim(revision) == pin.commit,
         {:ok, ""} <-
           command.run(
             "git",
             [
               "status",
               "--porcelain",
               "--untracked-files=all",
               "--",
               ".",
               ":(exclude).codex-marketplace-install.json"
             ],
             root
           ) do
      true
    else
      _failure -> false
    end
  end

  defp checkout?(_entry, _pin, _command), do: false
end
