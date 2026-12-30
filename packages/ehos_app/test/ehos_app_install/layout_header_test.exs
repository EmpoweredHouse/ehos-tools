defmodule Mix.Tasks.EhosApp.InstallTest.LayoutHeader do
  # The header of `Layouts.app/1`, on each page that uses it: Phoenix's sample until the installer
  # gives the application one of its own.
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

    test "replaces Phoenix's header in a project with CRLF line endings, in those" do
      layouts =
        phx_test_project()
        |> edit_file(@layouts, &String.replace(&1, "\n", "\r\n"))
        |> edit_file(@logo, &String.replace(&1, "\n", "\r\n"))
        |> install_on()
        |> content(@layouts)

      assert layouts == installed() |> content(@layouts) |> String.replace("\n", "\r\n")
    end

    test "leaves a header the developer changed, and says what is still Phoenix's in it" do
      theirs =
        phx_test_project() |> edit_file(@layouts, &String.replace(&1, "Get Started", "Start"))

      igniter = install_on(theirs)

      assert content(igniter, @layouts) == content(theirs, @layouts)

      assert notices_about(igniter, @layouts) == [
               notice("it is not one that this version of ehos_app recognises")
             ]
    end

    test "leaves Phoenix's header around the application's own logo, and says so" do
      theirs = phx_test_project() |> replace_file(@logo, "<svg>Shop</svg>\n")
      igniter = install_on(theirs)

      assert content(igniter, @layouts) == content(theirs, @layouts)

      assert notices_about(igniter, @layouts) == [
               notice("#{@logo} is the application's own logo")
             ]
    end

    test "says nothing of a header of the application's own, above a link to Phoenix's site" do
      own = String.replace(@application_header, "Test", "Our shop")
      footer = ~s|    <footer><a href="https://phoenixframework.org/">Phoenix</a></footer>\n|

      theirs =
        phx_test_project() |> edit_file(@layouts, &String.replace(&1, header(&1), own <> footer))

      igniter = install_on(theirs)

      assert content(igniter, @layouts) == content(theirs, @layouts)
      assert notices_about(igniter, @layouts) == []
    end

    # What a developer changes in `app/1` above a header they never touched.
    test "replaces Phoenix's header where app/1 opens in another way" do
      opening = ~s|  def app(assigns) do\n    ~H"""\n|

      changed = """
        def app(%{flash: _flash} = assigns) when is_map(assigns) do
          assigns = assign_new(assigns, :banner, fn -> "Closed today" end)

          ~H\"""
          <%!-- Read out first. --%>
          <a href="#main">Skip to the content</a>
      """

      theirs = phx_test_project() |> edit_file(@layouts, &String.replace(&1, opening, changed))
      assert content(theirs, @layouts) =~ changed
      igniter = install_on(theirs)

      assert content(igniter, @layouts) ==
               theirs
               |> content(@layouts)
               |> then(&String.replace(&1, header(&1), @application_header))

      assert notices_about(igniter, @layouts) == []
    end

    # As the formatter breaks a tag that is too long for one line.
    test "says what is still Phoenix's in a header whose tag is on lines of its own" do
      theirs =
        phx_test_project()
        |> edit_file(
          @layouts,
          &String.replace(&1, ~s|<header class="|, ~s|<header\n      id="top"\n      class="|)
        )

      igniter = install_on(theirs)

      assert content(igniter, @layouts) == content(theirs, @layouts)

      assert notices_about(igniter, @layouts) == [
               notice("it is not one that this version of ehos_app recognises")
             ]
    end

    test "replaces the header of app/1 alone, below another layout with Phoenix's" do
      phoenix = phx_test_project() |> content(@layouts) |> header()
      print = ~s|  def print(assigns) do\n    ~H"""\n#{phoenix}    """\n  end\n\n|

      # Above the attributes of app/1, which belong to the function after them.
      layouts =
        phx_test_project()
        |> edit_file(
          @layouts,
          &String.replace(
            &1,
            ~s|  @doc """\n  Renders your|,
            print <> ~s|  @doc """\n  Renders your|
          )
        )
        |> install_on()
        |> content(@layouts)

      [_module, printed, app | _rest] = String.split(layouts, "(assigns) do\n")
      assert {header(printed), header(app)} == {phoenix, @application_header}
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
