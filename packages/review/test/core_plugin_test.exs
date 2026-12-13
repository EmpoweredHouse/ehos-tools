defmodule CorePluginTest do
  # T-33: `ehos-core` holds the way of working, and each domain plugin (`ehos-dev`, `ehos-app`)
  # only its domain. A repository enables `ehos-core` beside its domain plugin, so a skill in both
  # would load twice under two names, and its copies would drift, as `plan` and `retro` did in
  # `ehos-app` (#1518). `ehos-core` reads a domain plugin's part by its skill's name or by a path,
  # which has to exist at the same tag.
  use ExUnit.Case, async: true

  @plugins Path.expand("../../../plugins", __DIR__)
  @core Path.join(@plugins, "ehos-core")

  test "no skill is in ehos-core and in a domain plugin" do
    core = skills("ehos-core")

    shared =
      for plugin <- domain_plugins(),
          skill <- skills(plugin),
          skill in core,
          do: "#{plugin}:#{skill}"

    assert core != []
    assert shared == [], "move each to ehos-core alone, or rename it: #{Enum.join(shared, ", ")}"
  end

  test "every skill, agent and file of a plugin that ehos-core names exists" do
    missing =
      for path <- Path.wildcard(Path.join(@core, "**/*.md")),
          text = File.read!(path),
          name <- skill_names(text) ++ links(text, path),
          not exists?(name),
          do: "#{Path.relative_to(path, @plugins)} names #{describe(name)}"

    assert missing == []
  end

  defp domain_plugins do
    for dir <- File.ls!(@plugins),
        dir != "ehos-core",
        File.dir?(Path.join([@plugins, dir, "skills"])),
        do: dir
  end

  defp skills(plugin) do
    @plugins
    |> Path.join(plugin)
    |> Path.join("skills/*/SKILL.md")
    |> Path.wildcard()
    |> Enum.map(&(&1 |> Path.dirname() |> Path.basename()))
  end

  # `ehos-app:review`, and "the `ehos-app` plugin's `plan` skill", for a plugin in this repository.
  defp skill_names(text) do
    plugins = Enum.join(["ehos-core" | domain_plugins()], "|")

    for {kind, regex} <- [
          {:name, ~r/(?<![\w-])(#{plugins}):([a-z][a-z0-9-]*)/},
          {:skill, ~r/`(#{plugins})` plugin's `([a-z][a-z0-9-]*)` skill/}
        ],
        [_, plugin, name] <- Regex.scan(regex, text),
        uniq: true,
        do: {kind, plugin, name}
  end

  # A Markdown link to a file in this repository's plugins, relative to the file that has it.
  defp links(text, path) do
    for [_, target] <- Regex.scan(~r/\]\(([^)#\s]+)(?:#[^)]*)?\)/, text),
        not String.contains?(target, "://"),
        file = Path.expand(target, Path.dirname(path)),
        String.starts_with?(file, @plugins <> "/"),
        uniq: true,
        do: {:file, file}
  end

  # `plugin:name` names a skill or an agent, such as `ehos-core:reader`; "the plugin's skill" a
  # skill alone.
  defp exists?({:name, plugin, name}),
    do: exists?({:skill, plugin, name}) or File.regular?(agent(plugin, name))

  defp exists?({:skill, plugin, skill}),
    do: File.regular?(Path.join([@plugins, plugin, "skills", skill, "SKILL.md"]))

  defp exists?({:file, file}), do: File.exists?(file)

  defp describe({_kind, plugin, name}), do: "#{plugin}:#{name}"
  defp describe({:file, file}), do: Path.relative_to(file, @plugins)

  defp agent(plugin, name), do: Path.join([@plugins, plugin, "agents", name <> ".md"])
end
