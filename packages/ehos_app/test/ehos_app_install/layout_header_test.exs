defmodule Mix.Tasks.EhosApp.InstallTest.LayoutHeader do
  # The header of `Layouts.app/1`, which every LiveView shows: Phoenix's sample until the
  # installer gives the application one of its own.
  use Mix.Tasks.EhosApp.InstallCase, async: true

  @layouts "lib/test_web/components/layouts.ex"
  @logo "priv/static/images/logo.svg"

  @application_header """
      <header class="navbar px-4 sm:px-6 lg:px-8">
        <div class="flex-1">
          <a href="/" class="flex w-fit items-center text-sm font-semibold">Test</a>
        </div>
        <div class="flex-none">
          <.theme_toggle />
        </div>
      </header>
  """

  describe "the header of the layout" do
    test "names the application, and keeps Phoenix's theme toggle and the rest of the layout" do
      phoenix = phx_test_project() |> content(@layouts)
      layouts = installed() |> content(@layouts)

      assert layouts == String.replace(phoenix, header(phoenix), @application_header)
      refute layouts =~ "phoenixframework"
      refute layouts =~ "logo.svg"
      refute layouts =~ ":vsn"
    end

    # phx_new 1.8.14 and 1.8.15 wrote one class more on the list of links.
    test "replaces the header an earlier phx_new wrote" do
      igniter =
        phx_test_project()
        |> edit_file(@layouts, &String.replace(&1, ~s|"flex px-1 |, ~s|"flex flex-column px-1 |))
        |> install_on()
        |> apply_igniter!()

      assert igniter |> content(@layouts) |> header() == @application_header
    end

    test "replaces the header of a project an earlier version made, once" do
      phoenix = phx_test_project() |> content(@layouts)

      upgraded =
        installed()
        |> edit_file(@layouts, &String.replace(&1, header(&1), header(phoenix)))
        |> install_again()

      assert upgraded |> content(@layouts) |> header() == @application_header
      upgraded |> Igniter.compose_task("ehos_app.install", []) |> assert_unchanged()
    end

    test "replaces a CRLF copy of Phoenix's header, in its own line endings" do
      layouts =
        phx_test_project()
        |> edit_file(@layouts, &String.replace(&1, "\n", "\r\n"))
        |> install_on()
        |> content(@layouts)

      assert layouts == installed() |> content(@layouts) |> String.replace("\n", "\r\n")
    end

    test "leaves a header the developer changed, and says what is still Phoenix's in it" do
      theirs =
        phx_test_project() |> edit_file(@layouts, &String.replace(&1, "Get Started", "Start"))

      igniter = install_on(theirs)

      assert content(igniter, @layouts) == content(theirs, @layouts)
      assert notices_about(igniter, @layouts) == [notice("it is not as `phx.new` wrote it")]
    end

    test "leaves Phoenix's header around the application's own logo, and says so" do
      theirs = phx_test_project() |> replace_file(@logo, "<svg>Shop</svg>\n")
      igniter = install_on(theirs)

      assert content(igniter, @layouts) == content(theirs, @layouts)

      assert notices_about(igniter, @layouts) == [
               notice("#{@logo} is the application's own logo")
             ]
    end

    test "says nothing of a header of the application's own" do
      own = String.replace(@application_header, "Test", "Our shop")

      theirs = phx_test_project() |> edit_file(@layouts, &String.replace(&1, header(&1), own))
      igniter = install_on(theirs)

      assert content(igniter, @layouts) == content(theirs, @layouts)
      assert notices_about(igniter, @layouts) == []
    end
  end

  # The header of a layout, with its indentation and its last line ending.
  defp header(layouts) do
    [header] = Regex.run(~r/^    <header .*?^    <\/header>\n/ms, layouts)
    header
  end

  defp notice(why) do
    """
    #{@layouts} still links to Phoenix's site in the header of `Layouts.app/1`.
    The installer did not replace the header: #{why}.
    Give it the application's name, and remove what is Phoenix's: each page that uses
    `Layouts.app/1` shows it.
    """
  end
end
