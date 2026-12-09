defmodule PluginLinksTest do
  # A skill reads another skill's reference of the same plugin by a path relative to its own
  # file, as Markdown link or as a path in code: `../pre-pr-review/references/lenses.md`. A
  # plugin is installed alone, at one version, so each such path has to exist in it.
  use ExUnit.Case, async: true

  @plugins Path.expand("../../../plugins", __DIR__)

  test "every relative path a plugin's skill names is a file of the same plugin" do
    paths = Path.wildcard(Path.join(@plugins, "*/skills/**/*.md"))

    broken =
      for path <- paths,
          text = File.read!(path),
          target <- targets(text),
          file = Path.expand(target, Path.dirname(path)),
          not (String.starts_with?(file, plugin_dir(path) <> "/") and File.exists?(file)),
          uniq: true,
          do: "#{Path.relative_to(path, @plugins)} -> #{target}"

    assert paths != []
    assert broken == []
  end

  # A Markdown link that is not a URL or an anchor, and a path in code that starts with `../`.
  defp targets(text) do
    links =
      for [_, target] <- Regex.scan(~r/\]\(([\w.\/-]+)(?:#[^)]*)?\)/, text),
          not String.contains?(target, "://"),
          not String.starts_with?(target, "mailto:"),
          do: target

    code = for [_, target] <- Regex.scan(~r/`(\.\.\/[^`\s]+)`/, text), do: target
    links ++ code
  end

  defp plugin_dir(path) do
    [plugin | _] = path |> Path.relative_to(@plugins) |> Path.split()
    Path.join(@plugins, plugin)
  end
end
