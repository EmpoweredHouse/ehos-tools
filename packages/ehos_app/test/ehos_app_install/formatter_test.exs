defmodule Mix.Tasks.EhosApp.InstallTest.Formatter do
  use Mix.Tasks.EhosApp.InstallCase, async: true

  @path ".formatter.exs"

  @notice """
  mix format no longer adds parentheses to the words of a contract, such as command and event:
  .formatter.exs now has :ehos_contract in import_deps. It keeps the parentheses it added
  before. To write a contract as ehos_contract's docs do, remove them by hand.
  """

  # A formatter's configuration with a dependency, a rule and a comment of the developer's.
  @own """
  [
    # Ours.
    import_deps: [:ecto, :ash],
    locals_without_parens: [rule: 2],
    inputs: ["{config,lib,test}/**/*.{ex,exs}"]
  ]
  """

  describe "the formatter" do
    test "imports the contract's words in a new project, with no notice" do
      install = install()

      assert :ehos_contract in formatter(apply_igniter!(install))[:import_deps]
      assert notices_about(install, "mix format") == []
    end

    test "imports them on an upgrade, keeps the developer's own entries, and says so" do
      upgrade = installed() |> replace_file(@path, @own) |> install_on()

      assert upgrade |> apply_igniter!() |> content(@path) == """
             [
               # Ours.
               import_deps: [:ehos_contract, :ecto, :ash],
               locals_without_parens: [rule: 2],
               inputs: ["{config,lib,test}/**/*.{ex,exs}"]
             ]
             """

      assert notices_about(upgrade, "mix format") == [@notice]
    end

    test "formats no other file of the developer's on that upgrade" do
      unformatted = "defmodule Test.Own do\r\n  def own( a,b ), do: {a,b}\r\nend\r\n"

      upgrade =
        installed()
        |> replace_file(@path, @own)
        |> with_file("lib/test/own.ex", unformatted)
        |> install_on()

      assert :ehos_contract in formatter(upgrade)[:import_deps]
      assert content(upgrade, "lib/test/own.ex") == unformatted
    end

    test "changes nothing on a second run, and says nothing" do
      again = install_on(installed())

      assert_unchanged(again, @path)
      assert notices_about(again, "mix format") == []
    end

    test "leaves a project that imports them in a form of its own" do
      own = String.replace(@own, "[:ecto, :ash]", "~w(ecto ehos_contract)a")
      again = installed() |> replace_file(@path, own) |> install_on()

      assert_unchanged(again, @path)
      assert notices_about(again, "mix format") == []
      assert again.warnings == []
    end

    test "does not bring back a .formatter.exs the developer removed" do
      upgrade = installed() |> Igniter.rm(@path) |> install_on()

      refute Igniter.exists?(upgrade, @path)
      assert notices_about(upgrade, "mix format") == []
      assert upgrade.warnings == []
    end

    test "leaves the file as it is where Igniter cannot add to the list, and warns" do
      own =
        @own |> String.replace("[:ecto, :ash]", "~w(ecto ash)a") |> String.replace("\n", "\r\n")

      # `replace_file/3` would format it.
      upgrade = installed() |> unread(@path) |> with_file(@path, own) |> install_on()

      assert content(upgrade, @path) == own
      assert_unchanged(upgrade, @path)
      assert notices_about(upgrade, "mix format") == []

      assert upgrade.warnings == [
               """
               Could not import dependency :ehos_contract into `.formatter.exs`.

               Please add the import manually, i.e

                   import_deps: [:ehos_contract]
               """
             ]
    end
  end

  defp unread(igniter, path), do: %{igniter | rewrite: Rewrite.drop(igniter.rewrite, [path])}

  defp formatter(igniter), do: igniter |> content(@path) |> Code.eval_string() |> elem(0)
end
