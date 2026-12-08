defmodule EhosApp.CodexFixture do
  @moduledoc false

  def installed do
    for pin <- EhosApp.CodexPlugins.pins() do
      %{
        "pluginId" => "#{pin.name}@#{pin.marketplace}",
        "version" => pin.version,
        "installed" => true,
        "enabled" => true,
        "marketplaceSource" => source(pin)
      }
    end
  end

  def marketplaces do
    for pin <- Enum.uniq_by(EhosApp.CodexPlugins.pins(), & &1.marketplace) do
      %{"name" => pin.marketplace, "root" => pin.marketplace, "marketplaceSource" => source(pin)}
    end
  end

  def mock_check do
    Hammox.stub(EhosApp.CommandMock, :run, fn
      "codex", ["plugin", "list", "--marketplace", _marketplace, "--json"], _dir ->
        {:ok, JSON.encode!(%{"installed" => installed()})}

      program, args, dir ->
        answer(program, args, dir)
    end)
  end

  # What Codex and git answer a check, besides the list of installed plugins.
  def answer("codex", ["plugin", "marketplace", "list", "--json"], _dir),
    do: {:ok, JSON.encode!(%{"marketplaces" => marketplaces()})}

  def answer("git", ["rev-parse", "HEAD"], dir),
    do: {:ok, Enum.find(EhosApp.CodexPlugins.pins(), &(&1.marketplace == dir)).commit <> "\n"}

  def answer(
        "git",
        [
          "status",
          "--porcelain",
          "--untracked-files=all",
          "--",
          ".",
          ":(exclude).codex-marketplace-install.json"
        ],
        _dir
      ),
      do: {:ok, ""}

  defp source(pin), do: %{"sourceType" => "git", "source" => "https://github.com/#{pin.repo}.git"}
end
