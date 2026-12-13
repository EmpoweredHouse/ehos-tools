defmodule Bench.CasesTest do
  @moduledoc """
  The committed settings and cases are what `Bench.plan/3` reads from a base: each parses, and
  each case names commits this repository has, with its file at its head. It reads real git, so
  CI's checkout of this package fetches the whole history.
  """

  use ExUnit.Case, async: true

  @root Path.expand("../../../..", __DIR__)
  @cases Path.wildcard(Path.join(@root, "packages/bench/cases/*.yaml"))

  test "the settings parse" do
    text = File.read!(Path.join(@root, "packages/bench/settings.yaml"))
    assert {:ok, %Bench.Settings{skill: "pre-pr-review"}} = Bench.Settings.parse(text)
  end

  test "there are cases to find and controls" do
    expects = for path <- @cases, {:ok, c} = parse(path), do: c.expect
    assert Enum.count(expects, &(&1 == :found)) >= 2
    assert Enum.any?(expects, &(&1 == :clean))
  end

  for path <- @cases do
    @path path
    test "case #{Path.basename(path, ".yaml")} names commits this repository has" do
      assert {:ok, c} = parse(@path)
      commits = Enum.reject([c.base, c.head, c.fix], &is_nil/1)

      for commit <- commits, do: assert(git(["cat-file", "-e", "#{commit}^{commit}"]) == 0)
      assert git(["merge-base", "--is-ancestor", c.base, c.head]) == 0
      assert git(["cat-file", "-e", "#{c.head}:#{c.file}"]) == 0
    end
  end

  defp parse(path), do: Bench.Case.parse(Path.basename(path, ".yaml"), File.read!(path))

  defp git(args) do
    {_output, status} = System.cmd("git", ["-C", @root | args], stderr_to_stdout: true)
    status
  end
end
