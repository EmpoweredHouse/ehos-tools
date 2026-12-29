defmodule Mix.Tasks.EhosApp.InstallTest.SignIn do
  use Mix.Tasks.EhosApp.InstallCase, async: true

  # The way in and out as 0.4 generated it, for `TestWeb`, formatted as Igniter writes it. Not
  # `.ex`, which `mix test` would warn matches no test file.
  @sign_in_components_04 File.read!("test/fixtures/sign_in_components_0.4.ex.txt")

  @endpoint "lib/test_web/endpoint.ex"
  @router "lib/test_web/router.ex"
  @root "lib/test_web/components/layouts/root.html.heex"
  @home "lib/test_web/controllers/page_html/home.html.heex"
  @components "lib/test_web/sign_in_components.ex"
  @call "<TestWeb.SignInComponents.sign_in_or_out conn={@conn} />"
  @secure_setting "Application.compile_env(:test, [__MODULE__, :secure_session], false)"
  @flash "<Layouts.flash_group flash={@flash} />\n"

  # The root layout's body with the way in and out at its top, as a new project has it.
  @body_with_call """
    <body>
      <TestWeb.SignInComponents.sign_in_or_out conn={@conn} />
      {@inner_content}
    </body>
  """

  @body_without_call """
    <body>
      {@inner_content}
    </body>
  """

  # The component's div out of 0.4's corner, rendered whether or not the session was fetched,
  # and the same div rendered only where it was.
  @div ~s|    <div id="sign-in-or-out" class="relative z-10 flex justify-end px-4 py-2 sm:px-6 lg:px-8">|
  @guarded_div ~s|    <div :if={@session?} id="sign-in-or-out" class="relative z-10 flex justify-end px-4 py-2 sm:px-6 lg:px-8">|
  @developers_guard "        Map.has_key?(assigns.conn.private, :plug_session) and"

  # The way in and out as a new project renders it, guarded against a conn whose session was
  # never fetched.
  @guarded_sign_in_or_out ~S'''
    def sign_in_or_out(assigns) do
      # `get_session/2` raises on a conn whose session was never fetched.
      session? = Map.has_key?(assigns.conn.private, :plug_session)

      assigns =
        assigns
        |> assign(:session?, session?)
        |> assign(
          :signed_in?,
          session? and Plug.Conn.get_session(assigns.conn, Session.session_key()) != nil
        )

      ~H"""
      <div :if={@session?} id="sign-in-or-out" class="relative z-10 flex justify-end px-4 py-2 sm:px-6 lg:px-8">
        <.form :if={@signed_in?} id="sign-out" for={%{}} action="/auth/ehos/sign-out" method="post">
          <button type="submit" class="btn btn-sm">Sign out</button>
        </.form>
        <.link :if={!@signed_in?} id="sign-in" href="/auth/ehos/sign-in" class="btn btn-sm btn-primary">
          Sign in
        </.link>
      </div>
      """
    end
  '''

  describe "signing people in through EHOS" do
    test "starts the client only where it is configured, so development and tests start none" do
      sign_in = installed() |> content("lib/test/sign_in.ex")

      assert sections(sign_in, "  def child_spec(opts) do", "  end") == [
               """
                 def child_spec(opts) do
                   # The library checks the settings, which hold a secret: what it raises quotes none of them.
                   if Application.get_env(:ehos_contract_auth, :sign_in) in [nil, false],
                     do: %{id: EhosContract.Auth.SignIn, start: {__MODULE__, :start_link, [opts]}},
                     else: EhosContract.Auth.SignIn.child_spec(opts)
                 end
               """
             ]

      # Unconfigured, as in ehos_app's own tests, the child starts nothing. The package is not a
      # dependency here, so the compiler's warning that its module is missing is kept quiet.
      {[{module, _}], _missing_package} =
        Code.with_diagnostics(fn -> Code.compile_string(sign_in) end)

      assert module.child_spec([]) ==
               %{id: EhosContract.Auth.SignIn, start: {module, :start_link, [[]]}}

      assert module.start_link([]) == :ignore
    end

    @tag :tmp_dir
    test "leaves settings of another shape to the library, and quotes no secret of them", %{
      tmp_dir: dir
    } do
      # The library in place of the package, which is not a dependency here.
      File.write!(Path.join(dir, "library.exs"), """
      defmodule EhosContract.Auth.SignIn do
        def child_spec(_opts), do: :checked_by_the_library
      end
      """)

      File.write!(Path.join(dir, "sign_in.ex"), content(installed(), "lib/test/sign_in.ex"))

      assert child_spec_with(dir, ~s|%{secret_key_base: "s3cret"}|) ==
               {":checked_by_the_library\n", 0}

      assert {ignored, 0} = child_spec_with(dir, "false")
      assert ignored =~ "{Test.SignIn, :start_link, [[]]}"
    end

    test "encrypts the cookie session, which holds the sign-in's state between redirect and callback" do
      [options] = installed() |> content(@endpoint) |> sections("  @session_options [", "  ]")

      # Both salts are random; the encryption salt is eight characters, as Phoenix's own.
      [[signing_salt], [encryption_salt]] =
        Regex.scan(~r/_salt: "(.*)"/, options, capture: :all_but_first)

      assert encryption_salt =~ ~r/\A[A-Za-z0-9+\/]{8}\z/

      assert options == """
               @session_options [
                 store: :cookie,
                 key:
                   if Application.compile_env(:test, [__MODULE__, :secure_session], false) do
                     "__Host-_test_key"
                   else
                     "_test_key"
                   end,
                 signing_salt: "#{signing_salt}",
                 same_site: "Lax",
                 encryption_salt: "#{encryption_salt}",
                 secure: Application.compile_env(:test, [__MODULE__, :secure_session], false)
               ]
             """
    end

    @tag :tmp_dir
    test "marks the session cookie Secure in production, whatever scheme reaches the endpoint", %{
      tmp_dir: tmp_dir
    } do
      igniter = installed()

      assert igniter |> content(@endpoint) |> lines_with("secure:") == [
               "    secure: Application.compile_env(:test, [__MODULE__, :secure_session], false)"
             ]

      assert get_in(read_config(igniter, :prod, tmp_dir), [
               :test,
               TestWeb.Endpoint,
               :secure_session
             ]) ==
               true

      assert get_in(read_config(igniter, :dev, tmp_dir), [
               :test,
               TestWeb.Endpoint,
               :secure_session
             ]) ==
               nil
    end

    test "names the session cookie with `__Host-` exactly where it is Secure" do
      igniter = installed()

      assert cookie(igniter, true) == [key: "__Host-_test_key", secure: true]
      assert cookie(igniter, false) == [key: "_test_key", secure: false]

      # LiveView's socket reads the session with the options that `Plug.Session` writes it with.
      endpoint = content(igniter, @endpoint)

      assert lines_with(endpoint, "[session: @session_options]") == [
               "    websocket: [connect_info: [session: @session_options]],",
               "    longpoll: [connect_info: [session: @session_options]]"
             ]

      assert lines_with(endpoint, "Plug.Session") == ["  plug(Plug.Session, @session_options)"]
    end

    # The options an earlier version of the installer left, and the ones a developer changed.
    for {what, key, secure, names} <- [
          {"moves an earlier version's session cookie to `__Host-` in production",
           ~s|"_test_key"|, @secure_setting, {"__Host-_test_key", "_test_key"}},
          {"keeps the developer's own name after `__Host-`", ~s|"office"|, @secure_setting,
           {"__Host-office", "office"}},
          {"names a session cookie that is always Secure with `__Host-` in production",
           ~s|"_test_key"|, "true", {"__Host-_test_key", "_test_key"}},
          {"takes `__Host-` off a session cookie that is not Secure in development",
           ~s|"__Host-office"|, @secure_setting, {"__Host-office", "office"}},
          {"leaves a session cookie that is always Secure and has `__Host-` as it is",
           ~s|"__Host-office"|, "true", {"__Host-office", "__Host-office"}}
        ] do
      test what do
        igniter = with_session(key: unquote(key), secure: unquote(secure))
        first = apply_igniter!(igniter)

        assert {cookie(first, true)[:key], cookie(first, false)[:key]} == unquote(names)
        assert cookie_warnings(igniter) == []

        second = install_on(first)

        assert cookie_warnings(second) == []
        assert second |> apply_igniter!() |> content(@endpoint) == content(first, @endpoint)
      end
    end

    # A browser drops a `__Host-` cookie that is not Secure, or has a domain or another path.
    for {what, options, reason, fix} <- [
          {"a domain", [key: ~s|"_test_key"|, domain: ~s|"office.example"|],
           "`@session_options` sets `domain:`", "Remove `domain:`"},
          {"a path of its own", [key: ~s|"_test_key"|, path: ~s|"/app"|],
           "`@session_options` sets a `path:` other than `\"/\"`", "Remove `path:`"},
          {"a `secure:` of its own",
           [key: ~s|"_test_key"|, secure: ~s|System.get_env("X") == "1"|],
           "`@session_options` has a `secure:` of the project's own",
           "Set `secure: #{@secure_setting}`"},
          {"an `extra:`", [key: ~s|"_test_key"|, extra: ~s|"Domain=office.example"|],
           "`@session_options` sets an `extra:` that can hold a domain or a path",
           "Write an `extra:` without them"}
        ] do
      test "leaves the name of a session cookie with #{what}, and says what to do" do
        igniter = with_session(unquote(options))

        assert cookie_warnings(igniter) == [kept_warning(unquote(reason), unquote(fix))]

        endpoint = igniter |> apply_igniter!() |> content(@endpoint)
        assert lines_with(endpoint, " key: ") == ["    key: #{unquote(options[:key])},"]
        refute endpoint =~ "__Host-"
      end
    end

    test "leaves a computed name of a session cookie, and says that it may have no prefix" do
      igniter = with_session(key: "@cookie")

      assert cookie_warnings(igniter) == [
               """
               The name of the session cookie of TestWeb.Endpoint may not start with `__Host-`, because
               the `key:` of `@session_options` is not a string. Without the prefix, another application of the installation can set the cookie.
               Write the name as a string, then run the installer again.
               """
             ]

      endpoint = igniter |> apply_igniter!() |> content(@endpoint)
      assert lines_with(endpoint, " key: ") == ["    key: @cookie,"]
    end

    test "names a session cookie whose `extra:` holds no domain and no path" do
      igniter = with_session(key: ~s|"_test_key"|, extra: ~s|"Priority=High"|)

      assert cookie_warnings(igniter) == []
      assert cookie(apply_igniter!(igniter), true)[:key] == "__Host-_test_key"
    end

    test "reads whether the session cookie is Secure from an umbrella's config, at its root" do
      project = umbrella_child()
      igniter = install_on(project)

      assert cookie_warnings(igniter) == []
      assert cookie(apply_igniter!(igniter), true)[:key] == "__Host-_test_key"

      kept =
        project
        |> edit_file(
          "../../config/prod.exs",
          &(&1 <> "\nconfig :test, TestWeb.Endpoint, secure_session: false\n")
        )
        |> install_on()

      assert cookie_warnings(kept) == [
               kept_warning(
                 "`secure_session:` in `config/prod.exs` is not `true`",
                 "Set `secure_session: true` there"
               )
             ]
    end

    # What else may read or write the cookie by its old name, or keep it from being Secure.
    for {what, from, to, reason, fix} <- [
          {"whose plug takes other options", "plug(Plug.Session, @session_options)",
           ~s|plug(Plug.Session, [domain: "office.example"] ++ @session_options)|,
           "`Plug.Session` does not take `@session_options` as it is",
           "Write `plug Plug.Session, @session_options`"},
          {"that a WebSocket reads with options of its own",
           "websocket: [connect_info: [session: @session_options]]",
           ~s|websocket: [connect_info: [session: [store: :cookie, key: "_test_key"]]]|,
           "a `socket` does not show that it reads the session with `@session_options`",
           "Write `connect_info: [session: @session_options]` in each `socket`"},
          {"that long polling reads through a function",
           "longpoll: [connect_info: [session: @session_options]]",
           "longpoll: [connect_info: [session: {TestWeb.Session, :options, []}]]",
           "a `socket` does not show that it reads the session with `@session_options`",
           "Write `connect_info: [session: @session_options]` in each `socket`"},
          {"defined twice", "  plug(Plug.Session, @session_options)",
           ~s|  @session_options [store: :cookie, key: "_office", signing_salt: "s"]\n| <>
             "  plug(Plug.Session, @session_options)",
           "`@session_options` is defined more than once", "Define it once"}
        ] do
      test "leaves the name of a session cookie #{what}, and says what to do" do
        igniter =
          phx_test_project()
          |> edit_file(@endpoint, &replace!(&1, unquote(from), unquote(to)))
          |> install_on()

        assert cookie_warnings(igniter) == [kept_warning(unquote(reason), unquote(fix))]

        first = apply_igniter!(igniter)
        refute content(first, @endpoint) =~ "__Host-"
        assert first |> install_again() |> content(@endpoint) == content(first, @endpoint)
      end
    end

    test "leaves the name of a session cookie that config/prod.exs keeps from being Secure, and says so" do
      igniter =
        phx_test_project()
        |> edit_file(
          "config/prod.exs",
          &(&1 <> "\nconfig :test, TestWeb.Endpoint, secure_session: false\n")
        )
        |> install_on()

      assert cookie_warnings(igniter) == [
               kept_warning(
                 "`secure_session:` in `config/prod.exs` is not `true`",
                 "Set `secure_session: true` there"
               )
             ]

      refute igniter |> apply_igniter!() |> content(@endpoint) =~ "__Host-"
    end

    # A project that had the prefix, changed since.
    for {what, file, from, to, reason, consequence, fix} <- [
          {"a domain", @endpoint, ~s|same_site: "Lax"|, ~s|same_site: "Lax", domain: "a.example"|,
           "`@session_options` sets `domain:`",
           "A browser drops such a cookie, so nobody can sign in.", "Remove `domain:`"},
          {"a `secure:` of its own", @endpoint, "secure: #{@secure_setting}",
           ~s|secure: System.get_env("X") == "1"|,
           "`@session_options` has a `secure:` of the project's own",
           "Where that is not `true`, a browser drops the cookie, and nobody can sign in.",
           "Set `secure: #{@secure_setting}`"},
          {"a plug with other options", @endpoint, "plug(Plug.Session, @session_options)",
           ~s|plug(Plug.Session, store: :cookie, key: "_test_key", signing_salt: "s")|,
           "`Plug.Session` does not take `@session_options` as it is",
           "The plug may set another cookie, without the prefix.",
           "Write `plug Plug.Session, @session_options`"},
          {"`secure_session: false` in production", "config/prod.exs", "secure_session: true",
           "secure_session: false", "`secure_session:` in `config/prod.exs` is not `true`",
           "Production then uses the name without it, and another application can set the cookie.",
           "Set `secure_session: true` there"}
        ] do
      test "says what follows when a `__Host-` session cookie gets #{what}" do
        igniter =
          installed()
          |> edit_file(unquote(file), &replace!(&1, unquote(from), unquote(to)))
          |> install_on()

        assert cookie_warnings(igniter) == [
                 """
                 The name of the session cookie of TestWeb.Endpoint starts with `__Host-`, but
                 #{unquote(reason)}. #{unquote(consequence)}
                 #{unquote(fix)}, then run the installer again.
                 """
               ]
      end
    end

    test "says that it cannot name the session cookie of an endpoint whose options are not a list" do
      igniter =
        phx_test_project()
        |> edit_file(
          @endpoint,
          &String.replace(
            &1,
            ~r/@session_options \[.*?\n  \]/s,
            "@session_options Application.compile_env!(:test, :session)"
          )
        )
        |> install_on()

      assert messages_starting(igniter.warnings, "The installer cannot read or write") == [
               """
               The installer cannot read or write the name of the session cookie of TestWeb.Endpoint,
               because `@session_options` is not a list written there, and nothing there names a cookie with
               `__Host-`. Without that prefix, another application of the installation can set the cookie.
               Write `@session_options` as a list with a `key:`, and give it to `Plug.Session` and to the
               `session:` of each socket, then run the installer again.
               """
             ]
    end

    test "leaves a name the project computes with `__Host-` itself, without a warning" do
      key = ~s|if(Mix.env() == :prod, do: "__Host-office", else: "office")|
      igniter = with_session(key: key)

      assert cookie_warnings(igniter) == []

      assert igniter |> apply_igniter!() |> content(@endpoint) |> lines_with("__Host-") == [
               "    key: #{key},"
             ]
    end

    # One test per case, so each runs the installer once within ExUnit's timeout for a test.
    for {what, theirs, secure} <- [
          {"replaces a session cookie set never to be Secure", "false",
           "Application.compile_env(:test, [__MODULE__, :secure_session], false)"},
          {"keeps a session cookie set always to be Secure", "true", "true"},
          {"keeps a session cookie made Secure by an expression of the project's own",
           ~s|System.get_env("X") == "1"|, ~s|System.get_env("X") == "1"|}
        ] do
      test what do
        endpoint =
          phx_test_project()
          |> edit_file(
            @endpoint,
            &String.replace(
              &1,
              ~s|same_site: "Lax"|,
              ~s|same_site: "Lax",\n    secure: #{unquote(theirs)}|
            )
          )
          |> install_on()
          |> apply_igniter!()
          |> content(@endpoint)

        assert lines_with(endpoint, "secure:") == ["    secure: #{unquote(secure)},"]
      end
    end

    test "serves signing in and out under /auth/ehos, behind the browser's session and CSRF protection" do
      router = installed() |> content(@router)

      assert sections(router, ~s|  scope "/auth" do|, "  end") == [
               """
                 scope "/auth" do
                   pipe_through(:browser)

                   forward("/ehos", EhosContract.Auth.SignIn.Router)
                 end
               """
             ]

      assert sections(router, "  pipeline :signed_in do", "  end") == [
               """
                 pipeline :signed_in do
                   plug(EhosContract.Auth.Session)
                 end
               """
             ]
    end

    test "offers a way in and out at the top of the root layout, which every page renders, and tests it" do
      igniter = installed()

      assert body(igniter) == [@body_with_call]
      refute content(igniter, @home) =~ "sign_in_or_out"

      components = content(igniter, @components)
      assert lines_with(components, "defmodule") == ["defmodule TestWeb.SignInComponents do"]

      # Out of the corner 0.4 fixed it in, in the page's flow.
      assert sections(components, "    <div", "    </div>") == [
               """
               #{@guarded_div}
                     <.form :if={@signed_in?} id="sign-out" for={%{}} action="/auth/ehos/sign-out" method="post">
                       <button type="submit" class="btn btn-sm">Sign out</button>
                     </.form>
                     <.link :if={!@signed_in?} id="sign-in" href="/auth/ehos/sign-in" class="btn btn-sm btn-primary">
                       Sign in
                     </.link>
                   </div>
               """
             ]

      test = content(igniter, "test/test_web/sign_in_test.exs")
      assert lines_with(test, "defmodule") == ["defmodule TestWeb.SignInTest do"]
      assert lines_with(test, "  use ") == ["  use TestWeb.ConnCase, async: true"]

      # It renders the root layout, not a page, so replacing the home page leaves it as it is.
      assert sections(test, "  defp root_layout(conn) do", "  end") == [
               """
                 defp root_layout(conn) do
                   render_component(&TestWeb.Layouts.root/1, conn: conn, inner_content: "")
                   |> LazyHTML.from_document()
                 end
               """
             ]

      refute test =~ ~s|get(~p"/")|
    end

    test "moves the way in and out from the home page 0.4 put it on to the root layout" do
      installed = installed()
      home = content(installed, @home)
      as_04 = at_04(installed, @sign_in_components_04)

      assert body(as_04) == [@body_without_call]

      upgraded =
        as_04
        |> Igniter.compose_task("ehos_app.install", [])
        |> apply_igniter!()

      assert body(upgraded) == [@body_with_call]
      assert content(upgraded, @home) == home

      # 0.4's component is given the new one's guard and its place in the page's flow; what
      # else it says is left as it was.
      [sign_in_or_out_04] =
        sections(@sign_in_components_04, "  def sign_in_or_out(assigns) do", "  end")

      component = content(upgraded, @components)

      assert component ==
               String.replace(@sign_in_components_04, sign_in_or_out_04, @guarded_sign_in_or_out)

      assert {:ok, _} = Code.string_to_quoted(component)

      upgraded
      |> Igniter.compose_task("ehos_app.install", [])
      |> assert_unchanged()
    end

    test "takes 0.4's line off the home page when the developer has put the call on the root too" do
      installed = installed()
      home = content(installed, @home)

      upgraded =
        installed
        |> edit_file(@home, &String.replace(&1, @flash, @flash <> @call <> "\n"))
        |> replace_file(@components, @sign_in_components_04)
        |> install_on()
        |> apply_igniter!()

      assert body(upgraded) == [@body_with_call]
      assert content(upgraded, @home) == home

      # 0.4's component, now on every page, gets the guard here too.
      assert upgraded |> content(@components) |> sections("  def sign_in_or_out", "  end") ==
               [@guarded_sign_in_or_out]

      upgraded
      |> Igniter.compose_task("ehos_app.install", [])
      |> assert_unchanged()
    end

    test "moves the line 0.4 wrote from a CRLF home page too" do
      installed = installed()
      home = content(installed, @home)

      upgraded =
        installed
        |> edit_file(@root, &String.replace(&1, "    " <> @call <> "\n", ""))
        |> edit_file(@home, fn content ->
          content
          |> String.replace(@flash, @flash <> @call <> "\n")
          |> String.replace("\n", "\r\n")
        end)
        |> install_on()
        |> apply_igniter!()

      assert body(upgraded) == [@body_with_call]
      assert content(upgraded, @home) == String.replace(home, "\n", "\r\n")
    end

    test "conditions 0.4's div on the session? its own function assigns, in a pipe" do
      own =
        String.replace(
          @sign_in_components_04,
          ~r/assigns =\s*assign\(\s*assigns,\s*:signed_in\?,[^)]*\)\) != nil\s*\)/,
          """
          session? = Map.has_key?(assigns.conn.private, :plug_session)

              assigns =
                assigns
                |> assign(:session?, session?)
                |> assign(:signed_in?, session? and Plug.Conn.get_session(assigns.conn, :ehos) != nil)\
          """
        )

      assert own != @sign_in_components_04

      component = own |> as_04() |> apply_igniter!() |> content(@components)

      assert lines_with(component, "<div") == [@guarded_div]
    end

    test "guards a CRLF 0.4 component in its own line endings" do
      component =
        @sign_in_components_04
        |> String.replace("\n", "\r\n")
        |> as_04()
        |> apply_igniter!()
        |> content(@components)

      assert sections(component, "  def sign_in_or_out(assigns) do", "  end") ==
               [String.replace(@guarded_sign_in_or_out, "\n", "\r\n")]

      refute component =~ ~r/[^\r]\n/
    end

    test "keeps an encryption salt the project has" do
      endpoint =
        phx_test_project()
        |> edit_file(
          @endpoint,
          &String.replace(
            &1,
            ~s|same_site: "Lax"|,
            ~s|same_site: "Lax",\n    encryption_salt: "theirs00"|
          )
        )
        |> install_on()
        |> apply_igniter!()
        |> content(@endpoint)

      assert lines_with(endpoint, "encryption_salt:") == [~s|    encryption_salt: "theirs00",|]
    end

    test "puts the way in and out on the root layout once, and leaves it where the developer moves it" do
      moved =
        installed()
        |> edit_file(@root, &String.replace(&1, "    " <> @call <> "\n", ""))
        |> install_on()
        |> apply_igniter!()

      assert body(moved) == [@body_without_call]
      refute content(moved, @home) =~ @call
    end

    test "leaves a 0.4 component the developer guarded their own way out of the corner alone" do
      own =
        String.replace(
          @sign_in_components_04,
          "Plug.Conn.get_session(assigns.conn, Session.session_key()) != nil",
          "Map.has_key?(assigns.conn.private, :plug_session) and\n" <>
            "          Plug.Conn.get_session(assigns.conn, Session.session_key()) != nil"
        )

      igniter = installed() |> at_04(own) |> Igniter.compose_task("ehos_app.install", [])
      component = igniter |> apply_igniter!() |> content(@components)

      # Moved out of the corner, and the developer's guard kept, with no `@session?` of the
      # installer's beside it.
      assert lines_with(component, "<div") == [@div]
      assert lines_with(component, "plug_session") == [@developers_guard]
      assert lines_with(component, "session?") == []
      assert notices_about(igniter, "guard it as a new project's") == []
    end

    test "does not take another function's session? for the one 0.4's component renders" do
      elsewhere =
        @sign_in_components_04
        |> String.replace(
          "Plug.Conn.get_session(assigns.conn, Session.session_key()) != nil",
          "Plug.Conn.get_session(assigns.conn, :ehos) != nil"
        )
        |> String.replace(
          ~r/\nend\s*\z/,
          "\n\n  def other(assigns), do: assigns |> assign(:session?, true)\nend\n"
        )

      refute elsewhere =~ "Session.session_key()) != nil"

      assert lines_with(elsewhere, "def other") == [
               "  def other(assigns), do: assigns |> assign(:session?, true)"
             ]

      component = elsewhere |> as_04() |> apply_igniter!() |> content(@components)

      assert lines_with(component, "<div") == [@div]
    end

    test "does not take :session? given as a value for an assign of it" do
      as_value =
        String.replace(
          @sign_in_components_04,
          "Plug.Conn.get_session(assigns.conn, Session.session_key()) != nil",
          "Plug.Conn.get_session(assigns.conn, :ehos) != nil) |> assign(:mode, :session?"
        )

      assert as_value != @sign_in_components_04

      component = as_value |> as_04() |> apply_igniter!() |> content(@components)

      assert lines_with(component, "<div") == [@div]
    end

    # One test per comment, so each runs the installer once within ExUnit's timeout for a test.
    for {how, commented} <- [
          {"a HEEx comment", "<%!-- #{@call} --%>"},
          {"an HTML comment", "<!-- #{@call} -->"},
          {"an EEx comment", "<%# #{@call} %>"}
        ] do
      test "keeps 0.4's line on the home page when the root holds the call in #{how} alone" do
        commented = unquote(commented)

        igniter =
          installed()
          |> edit_file(@root, &String.replace(&1, @call, commented))
          |> edit_file(@home, &String.replace(&1, @flash, @flash <> @call <> "\n"))
          |> install_on()

        assert notices_about(igniter, "commented out") == [
                 """
                 The way in and out is on #{@home}, and commented out on #{@root}, so both were left as
                 they are. An application's first page of its own replaces the home page, and the
                 link with it: uncomment `#{@call}` on #{@root}, and the next run takes it off
                 #{@home}.
                 """
               ],
               commented

        applied = apply_igniter!(igniter)
        assert applied |> content(@home) |> lines_with(@call) == [@call], commented

        assert body(applied) == ["  <body>\n    #{commented}\n    {@inner_content}\n  </body>\n"],
               commented
      end
    end

    test "says what to guard in a 0.4 component the developer changed, when it moves it" do
      changed =
        String.replace(
          @sign_in_components_04,
          "Plug.Conn.get_session(assigns.conn, Session.session_key()) != nil",
          "Plug.Conn.get_session(assigns.conn, :ehos) != nil"
        )

      igniter = as_04(changed)

      assert notices_about(igniter, "guard it as a new project's") == [
               """
               #{@components} calls `get_session/2`, which raises on a conn whose session was never
               fetched, and it was changed since 0.4 wrote it, so no guard was added. On the root
               layout it is rendered on every page, so if the project renders error pages with the
               root layout, guard it as a new project's component does:
               `Map.has_key?(assigns.conn.private, :plug_session)` first.
               """
             ]

      component = igniter |> apply_igniter!() |> content(@components)

      assert lines_with(component, ":ehos) != nil") == [
               "        Plug.Conn.get_session(assigns.conn, :ehos) != nil"
             ]

      # Out of the corner, but reading no `@session?` that nothing assigns.
      assert lines_with(component, "<div") == [@div]
    end

    test "says the way in and out is still on 0.4's home page when the root layout is not Phoenix's" do
      igniter =
        installed()
        |> replace_file(@root, "<html>{@inner_content}</html>\n")
        |> edit_file(@home, &String.replace(&1, @flash, @flash <> @call <> "\n"))
        |> install_on()

      assert notices_about(igniter, "is still on #{@home}") == [
               """
               The way in and out is still on #{@home}, which the application's first page of its
               own replaces. Move `#{@call}` to the top of the root layout's <body>, which every
               page renders, a LiveView's included.
               """
             ]

      assert igniter |> apply_igniter!() |> content(@home) |> lines_with(@call) == [@call]
    end

    test "says where the way in and out goes when the root layout is not Phoenix's" do
      igniter = phx_test_project() |> Igniter.rm(@root) |> install_on()

      assert notices_about(igniter, "at the top of the root layout's <body>") == [
               """
               Put `#{@call}` at the top of the root layout's <body>: it offers a visitor to sign
               in through EHOS, and a signed-in person to sign out, on every page.
               """
             ]
    end

    test "wires no pages into a project that serves none" do
      igniter =
        phx_test_project()
        |> Igniter.update_elixir_file(@router, fn zipper ->
          with {:ok, pipeline} <-
                 Igniter.Code.Function.move_to_function_call(zipper, :pipeline, 2, fn call ->
                   Igniter.Code.Function.argument_equals?(call, 0, :browser)
                 end) do
            {:ok, Sourceror.Zipper.remove(pipeline)}
          end
        end)
        |> install_on()

      assert igniter.warnings == [
               """
               No Phoenix endpoint and router with a `:browser` pipeline were found, so nothing serves
               the pages people sign in to through EHOS. ehos_contract_auth's README, "Signing
               people in", says what to add; until then, remove `sign_in` from ehos.yaml, which asks
               EHOS for a client the application cannot use.
               """
             ]

      assert igniter |> content(@router) |> sections(~s|  scope "/auth"|, "  end") == []
      refute Igniter.exists?(igniter, @components)
    end
  end

  # A project as 0.4 left it, from `igniter` as the installer wrote it: the call under the home
  # page's flash group, the root layout without it, and `component` as its sign-in component.
  defp at_04(igniter, component) do
    igniter
    |> edit_file(@root, &String.replace(&1, "    " <> @call <> "\n", ""))
    |> edit_file(@home, &String.replace(&1, @flash, @flash <> @call <> "\n"))
    |> replace_file(@components, component)
    |> apply_igniter!()
  end

  # The installer run on a 0.4 project whose sign-in component is `component`.
  defp as_04(component) do
    installed()
    |> at_04(component)
    |> Igniter.compose_task("ehos_app.install", [])
  end

  # The installer run on a project whose `@session_options` has these options, written as code.
  defp with_session(options) do
    {key, others} = Keyword.pop!(options, :key)
    others = Enum.map_join(others, fn {name, code} -> ",\n    #{name}: #{code}" end)

    phx_test_project()
    |> edit_file(@endpoint, fn endpoint ->
      endpoint
      |> String.replace(~s|key: "_test_key"|, "key: #{key}")
      |> String.replace(~s|same_site: "Lax"|, ~s|same_site: "Lax"| <> others)
    end)
    |> install_on()
  end

  # A Phoenix project that is an umbrella's child: its config files are at the umbrella's root.
  defp umbrella_child do
    project =
      edit_file(
        phx_test_project(),
        "mix.exs",
        &replace!(
          &1,
          "deps: deps()",
          ~s|config_path: "../../config/config.exs",\n      deps: deps()|
        )
      )

    paths = Map.keys(project.assigns.test_files) ++ Rewrite.paths(project.rewrite)
    config = paths |> Enum.uniq() |> Enum.filter(&String.starts_with?(&1, "config/"))
    moved = Map.new(config, &{"../../" <> &1, content(project, &1)})
    files = project.assigns.test_files |> Map.drop(config) |> Map.merge(moved)

    %{
      project
      | rewrite: Rewrite.drop(project.rewrite, config),
        assigns: Map.put(project.assigns, :test_files, files)
    }
  end

  # What the generated `child_spec/1` answers where `sign_in:` is `settings`, in a process of its
  # own, so that this one's configuration stays as it is.
  defp child_spec_with(dir, settings) do
    script = """
    Application.put_env(:ehos_contract_auth, :sign_in, #{settings})
    IO.inspect(Test.SignIn.child_spec([]))
    """

    args = ["-r", "library.exs", "-r", "sign_in.ex", "-e", script]
    System.cmd("elixir", args, cd: dir, stderr_to_stdout: true)
  end

  # As `String.replace/3`, but fails when the code has no `from`, so that a test edits what it means to.
  defp replace!(code, from, to) do
    assert code =~ from
    String.replace(code, from, to)
  end

  # The name and `secure:` of the session cookie, evaluated as the endpoint compiled with
  # `secure_session` set to `secure?` has them.
  defp cookie(igniter, secure?) do
    {:ok, ast} = igniter |> content(@endpoint) |> Code.string_to_quoted()

    {_ast, [options]} =
      Macro.prewalk(ast, [], fn
        {:@, _, [{:session_options, _, [options]}]} = node, found -> {node, [options | found]}
        node, found -> {node, found}
      end)

    {options, _binding} =
      options
      |> Macro.prewalk(fn
        {{:., _, [{:__aliases__, _, [:Application]}, :compile_env]}, _, _} -> secure?
        node -> node
      end)
      |> Code.eval_quoted()

    Keyword.take(options, [:key, :secure])
  end

  defp cookie_warnings(igniter), do: Enum.filter(igniter.warnings, &(&1 =~ "session cookie of"))

  defp kept_warning(reason, fix) do
    """
    The name of the session cookie of TestWeb.Endpoint does not start with `__Host-`, because
    #{reason}. Another application of the installation can set the cookie.
    #{fix}, then run the installer again.
    """
  end

  defp body(igniter), do: igniter |> content(@root) |> sections("  <body>", "  </body>")
end
