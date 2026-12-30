defmodule Ehosctl.NoticeTest do
  # The update notice (eh-os D-91, ehos-tools#97): at most once a day, after a command, on
  # stderr; never in CI, under --json, without a terminal, or when switched off; never in the
  # command's way. Not async, through Ehosctl.SignInCase: each test compares stderr whole, which
  # capture_io(:stderr) captures for every process.
  use Ehosctl.SignInCase

  alias Ehosctl.FakeGitHub
  alias Ehosctl.FakeHTTP
  alias Ehosctl.Notice

  @now ~U[2026-10-11 09:00:00Z]
  @env %{"GITHUB_TOKEN" => "ghp_test"}

  @described %{
    "component" => "ehos",
    "version" => "0.5.0",
    "commit" => nil,
    "produces" => ["ehos.api/v1"],
    "accepts" => [],
    "requires" => %{"ehosctl" => ">= 100.0.0"},
    "routes" => []
  }

  setup %{opts: opts, tmp_dir: tmp_dir} do
    github = FakeGitHub.start()
    test = self()

    # ehosctl 99.0.0, newer than any build of this one; each list of releases is reported.
    FakeHTTP.stub(github, "GET", "/repos/EmpoweredHouse/ehos-tools/releases", fn conn ->
      send(test, :github_asked)

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.resp(
        200,
        JSON.encode!([
          %{
            "tag_name" => "v99.0.0",
            "draft" => false,
            "prerelease" => false,
            "html_url" => "https://github.com/EmpoweredHouse/ehos-tools/releases/tag/v99.0.0",
            "body" => "",
            "assets" => []
          }
        ])
      )
    end)

    cache_dir = Path.join(tmp_dir, "cache")
    stub_env(@env)
    stub_now(@now)
    mock_error_terminal(true)

    notice = [cache_dir: cache_dir]

    %{github: github, notice: notice, cache_dir: cache_dir, opts: opts}
  end

  test "says a newer ehosctl is released, once a day", %{notice: notice} do
    assert noticed(context(), notice) == released()
    assert asked()

    # Within the day: neither said again nor asked again.
    stub_now(DateTime.add(@now, 23 * 3600))
    assert noticed(context(), notice) == ""
    refute asked()

    # A day later, asked and said again.
    stub_now(DateTime.add(@now, 25 * 3600))
    assert noticed(context(), notice) == released()
    assert asked()
  end

  test "stays silent, asks nothing and writes nothing, whenever it should",
       %{notice: notice, cache_dir: cache_dir} do
    silent = [
      {context(), %{"CI" => "true"}, true},
      {context(), %{"CI" => "1", "GITHUB_TOKEN" => "x"}, true},
      {context(), %{"EHOSCTL_NO_UPDATE_NOTICE" => ""}, true},
      {context(), %{"EHOSCTL_NO_UPDATE_NOTICE" => "1"}, true},
      {context(%{json?: true}), @env, true},
      {context(%{stopped?: true}), @env, true},
      {context(), @env, false},
      {context(%{command: :versions}), @env, true},
      {context(%{command: :changelog}), @env, true}
    ]

    for {context, env, tty?} <- silent do
      stub_env(env)
      mock_error_terminal(tty?)
      assert noticed(context, notice) == "", inspect({env, tty?})
      refute asked(), inspect({env, tty?})
      refute File.exists?(cache_dir)
    end

    # `CI` set to nothing is not CI.
    mock_error_terminal(true)
    stub_env(Map.put(@env, "CI", ""))
    assert noticed(context(), notice) == released()
  end

  test "with a cache it cannot write, asks nothing and says nothing, command after command",
       %{notice: notice, tmp_dir: tmp_dir} do
    File.write!(Path.join(tmp_dir, "a-file"), "")

    for unusable <- [Path.join([tmp_dir, "a-file", "cache"]), read_only(tmp_dir)],
        _command <- 1..2 do
      assert noticed(context(), Keyword.put(notice, :cache_dir, unusable)) == ""
      refute asked()
    end
  end

  test "offline, says nothing, and asks again only the next day",
       %{github: github, notice: notice} do
    FakeHTTP.down(github)
    assert noticed(context(), notice) == ""

    FakeHTTP.up(github)
    stub_now(DateTime.add(@now, 3600))
    assert noticed(context(), notice) == ""
    refute asked()
  end

  test "gives GitHub two seconds, and goes on without its answer", %{
    github: github,
    notice: notice
  } do
    github_never_answers(github)

    # The wait is real time: the notice gives up on its own timeout.
    {microseconds, stderr} = :timer.tc(fn -> noticed(context(), notice) end)
    assert stderr == ""
    assert_received :github_asked
    assert microseconds >= 2_000_000 and microseconds < 3_000_000
  end

  test "reads a cache it cannot trust as empty", %{notice: notice, cache_dir: cache_dir} do
    File.mkdir_p!(cache_dir)

    for contents <- [
          "not json",
          ~s({"version": 2, "ehosctl": {"checked_at": "2026-10-11T08:00:00Z", "newest": "0.1.0"}}),
          ~s({"version": 1, "ehosctl": {"checked_at": "yesterday", "newest": "0.1.0"}}),
          ~s({"version": 1, "ehosctl": {"checked_at": "2026-10-11T08:00:00Z", "newest": "\\u001b[2J"}}),
          ~s({"version": 1, "noticed_at": 3, "installations": {"x": {"checked_at": 1}}})
        ] do
      File.write!(Path.join(cache_dir, "notice.json"), contents)
      assert noticed(context(), notice) == released(), contents
      assert asked(), contents
    end
  end

  test "keeps what it learned in the cache, and reads it back", %{notice: notice, cache_dir: dir} do
    noticed(context(), notice)

    assert Notice.read(dir) == %{
             noticed_at: @now,
             ehosctl: %{checked_at: @now, newest: "99.0.0"},
             installations: %{}
           }

    assert File.stat!(Path.join(dir, "notice.json")).mode |> Bitwise.band(0o077) == 0
  end

  describe "after a command that used an installation" do
    setup %{provider: provider, opts: opts} do
      login!(provider, opts)
      FakeProvider.stub_api(provider, "GET", "/api/v1", fn _ -> {200, @described} end)
      :ok
    end

    test "says when the installation no longer accepts this ehosctl, and leaves the " <>
           "command's output and exit code as they were",
         %{provider: provider, opts: opts, notice: notice} do
      FakeProvider.put_me(provider, roles: [])

      {0, plain, announced} = ehosctl(["roles"], opts)
      assert announced == announced(provider)

      # The command names its installation first, at a terminal as here (`notice`'s setup).
      assert ehosctl(["roles"], Keyword.put(opts, :notice, notice)) ==
               {0, plain, announced(provider) <> released() <> refused()}
    end

    test "says which API this version of ehosctl reads when the installation's API differs",
         %{provider: provider, opts: opts, notice: notice} do
      FakeProvider.put_me(provider, roles: [])

      FakeProvider.stub_api(provider, "GET", "/api/v1", fn _ ->
        {200, %{@described | "produces" => ["ehos.api/v2"], "requires" => %{}}}
      end)

      {0, plain, _announced} = ehosctl(["roles"], opts)

      assert ehosctl(["roles"], Keyword.put(opts, :notice, notice)) ==
               {0, plain,
                announced(provider) <>
                  released() <>
                  "\e[33m! localhost runs EHOS 0.5.0, which does not accept this ehosctl " <>
                  "(#{Ehosctl.version()}): this version of ehosctl reads ehos.api/v1, and this " <>
                  "installation's API is ehos.api/v2.\e[0m\n" <>
                  "  `ehosctl versions` says whether it accepts the newest release.\n"}
    end

    test "a command that fails keeps its exit code", %{
      provider: provider,
      opts: opts,
      notice: notice
    } do
      FakeProvider.stub_api(provider, "GET", "/api/v1/installation", fn _ ->
        {403, %{"error" => "forbidden", "message" => "Not yours."}}
      end)

      assert ehosctl(["status"], Keyword.put(opts, :notice, notice)) ==
               {3, "",
                announced(provider) <>
                  "\e[31mehosctl:\e[0m Not yours.\n" <>
                  released() <> refused()}
    end

    test "after verify, judges the installation verify chose", %{
      provider: provider,
      opts: opts,
      notice: notice,
      tmp_dir: tmp_dir
    } do
      dir = Path.join(tmp_dir, "not-an-application")
      opts = Keyword.put(opts, :dir, dir)

      # verify names the installation it chose before it acts, at a terminal as here.
      assert ehosctl(["verify"], Keyword.put(opts, :notice, notice)) ==
               {2, "",
                announced(provider) <>
                  "\e[31mehosctl:\e[0m #{dir} is not the directory of an application.\n" <>
                  "  It has no mix.exs and no ehos.yaml and no .tool-versions as a regular file.\n" <>
                  "What to do:\n" <>
                  "  Run ehosctl verify in the directory that holds mix.exs, ehos.yaml and " <>
                  ".tool-versions of the application, or in the directory of a utility service, " <>
                  "which holds ehos.yaml and no mix.exs.\n" <>
                  released() <> refused()}
    end

    test "never under --json", %{opts: opts, notice: notice} do
      {0, json, ""} = ehosctl(["roles", "--json"], opts)
      assert ehosctl(["roles", "--json"], Keyword.put(opts, :notice, notice)) == {0, json, ""}
    end
  end

  # A reading of `GET /api/v1/license` for an installation with no license and a license server,
  # as eh-os `docs/installation-api.md` gives it.
  @unregistered %{
    "identifier" => "installation-id",
    "state" => "unregistered",
    "in_force" => nil,
    "licenses" => [],
    "known_features" => [],
    "server" => "https://get-license.empowered.house",
    "registration" => nil
  }

  @registration %{
    "user_code" => "KQTR-WMZB",
    "verification_uri" => "https://get-license.empowered.house/register",
    "verification_uri_complete" => "https://get-license.empowered.house/register?code=KQTR-WMZB",
    "expires_at" => "2026-10-11T10:00:00Z",
    "state" => "pending"
  }

  # T-61: an administrator is warned after each command while no license is in force and the
  # installation has a license server, from the state read once a day and after a `license`
  # command. Each runs through the CLI, so the output-shapes judge reads the warning. Time passes
  # by moving the cache's times back, since a stubbed clock would leave no cached credential.
  describe "while no license is in force" do
    setup %{provider: provider, opts: opts} do
      login!(provider, opts)
      FakeProvider.put_me(provider, roles: [])

      FakeProvider.stub_api(provider, "GET", "/api/v1", fn _ ->
        {200, %{@described | "requires" => %{}}}
      end)

      api(provider, "GET", "/api/v1/license", 200, @unregistered)
      {0, plain, _announced} = ehosctl(["roles"], opts)
      %{plain: plain}
    end

    test "warns after each command, from what it read once a day, and keeps the other " <>
           "notices to once a day",
         %{provider: provider, opts: opts, notice: notice, plain: plain, cache_dir: dir} do
      opts = Keyword.put(opts, :notice, notice)

      assert ehosctl(["roles"], opts) ==
               {0, plain, announced(provider) <> released() <> no_license(provider, "localhost")}

      assert license_reads(provider) == 1

      # An hour later: the warning again, from the cache, which is not written again.
      earlier(dir, 1)
      cache = File.read!(Path.join(dir, "notice.json"))

      assert ehosctl(["roles"], opts) ==
               {0, plain, announced(provider) <> no_license(provider, "localhost")}

      assert license_reads(provider) == 1
      assert File.read!(Path.join(dir, "notice.json")) == cache

      # A day later, read again, with the update notice.
      earlier(dir, 24)

      assert ehosctl(["roles"], opts) ==
               {0, plain, announced(provider) <> released() <> no_license(provider, "localhost")}

      assert license_reads(provider) == 2
    end

    test "names the installation the command used, in the command it gives",
         %{provider: provider, opts: opts, notice: notice, plain: plain} do
      login!(provider, opts, ["--installation", "dev"])

      plain = String.replace(plain, "roles in localhost", "roles in dev")

      assert ehosctl(["roles", "--installation", "dev"], Keyword.put(opts, :notice, notice)) ==
               {0, plain,
                "Installation: dev (#{provider.issuer}), from --installation\n\n" <>
                  released() <> no_license(provider, "dev")}
    end

    test "says nothing while a license is in force, without a license server, while a " <>
           "registration waits, and when it may not read the license",
         %{provider: provider, opts: opts, notice: notice, plain: plain, tmp_dir: tmp_dir} do
      waiting = %{"state" => "pending", "expires_at" => "2026-10-11T10:00:00Z"}

      answers = [
        {200, %{@unregistered | "state" => "ce"}},
        {200, %{@unregistered | "state" => "ee"}},
        {200, %{@unregistered | "server" => nil}},
        {200, Map.delete(@unregistered, "server")},
        {200, %{@unregistered | "registration" => waiting}},
        {200, %{@unregistered | "state" => "gold"}},
        {403, %{"error" => "forbidden", "message" => "Not yours."}},
        {404, %{"error" => "not_found", "message" => "No such route."}},
        {500, %{"error" => "internal", "message" => "Down."}}
      ]

      for {{status, body}, n} <- Enum.with_index(answers) do
        api(provider, "GET", "/api/v1/license", status, body)
        notice = Keyword.put(notice, :cache_dir, Path.join(tmp_dir, "cache-#{n}"))

        assert ehosctl(["roles"], Keyword.put(opts, :notice, notice)) ==
                 {0, plain, announced(provider) <> released()},
               inspect({status, body})
      end
    end

    test "stops warning when what it read is 2 days old and cannot be read again",
         %{provider: provider, opts: opts, notice: notice, plain: plain, cache_dir: dir} do
      opts = Keyword.put(opts, :notice, notice)
      {0, _plain, _warned} = ehosctl(["roles"], opts)

      api(provider, "GET", "/api/v1/license", 500, %{"error" => "internal", "message" => "Down."})
      earlier(dir, 25)

      assert ehosctl(["roles"], opts) ==
               {0, plain, announced(provider) <> released() <> no_license(provider, "localhost")}

      earlier(dir, 24)
      assert ehosctl(["roles"], opts) == {0, plain, announced(provider) <> released()}
    end

    test "forgets the state when it may no longer read the license, and asks no more for " <>
           "that sign-in, also after a license command",
         %{provider: provider, opts: opts, notice: notice, plain: plain, cache_dir: dir} do
      opts = Keyword.put(opts, :notice, notice)
      {0, _plain, _warned} = ehosctl(["roles"], opts)

      api(provider, "GET", "/api/v1/license", 403, %{"error" => "forbidden", "message" => "No."})
      earlier(dir, 25)
      assert ehosctl(["roles"], opts) == {0, plain, announced(provider) <> released()}
      assert license_reads(provider) == 2

      earlier(dir, 25)
      assert ehosctl(["roles"], opts) == {0, plain, announced(provider) <> released()}
      assert {3, "", _refused} = ehosctl(~w(license show), opts)
      # The first two, and the one `license show` made itself.
      assert license_reads(provider) == 3
    end

    test "after a license command, reads the state again, so a registration ends the warning",
         %{provider: provider, opts: opts, notice: notice, plain: plain} do
      opts = Keyword.put(opts, :notice, notice)
      {0, _plain, _warned} = ehosctl(["roles"], opts)

      api(provider, "POST", "/api/v1/license/register", 201, @registration)

      api(provider, "GET", "/api/v1/license", 200, %{
        @unregistered
        | "registration" => %{"state" => "pending", "expires_at" => "2026-10-11T10:00:00Z"}
      })

      # The person has a code to enter: no warning tells them to register again.
      assert {0, _code, announced} = ehosctl(~w(license register --no-wait), opts)
      assert announced == announced(provider)

      api(provider, "GET", "/api/v1/license", 200, %{@unregistered | "state" => "ce"})
      assert {0, _shown, ^announced} = ehosctl(~w(license show), opts)
      assert ehosctl(["roles"], opts) == {0, plain, announced}
      assert license_reads(provider) == 4
    end

    test "says nothing after a license command when it cannot write what it reads again",
         %{provider: provider, opts: opts, notice: notice, cache_dir: cache_dir, plain: plain} do
      opts = Keyword.put(opts, :notice, notice)
      {0, _plain, _warned} = ehosctl(["roles"], opts)

      # The command may have changed the state, and the notice cannot read it again.
      File.chmod!(cache_dir, 0o500)
      on_exit(fn -> File.chmod(cache_dir, 0o700) end)
      api(provider, "POST", "/api/v1/license/register", 201, @registration)
      assert {0, _code, announced} = ehosctl(~w(license register --no-wait), opts)
      assert announced == announced(provider)

      # An ordinary command still says what is known, until it is a day old and cannot be read
      # again.
      assert ehosctl(["roles"], opts) ==
               {0, plain, announced <> no_license(provider, "localhost")}

      File.chmod!(cache_dir, 0o700)
      earlier(cache_dir, 25)
      File.chmod!(cache_dir, 0o500)
      assert ehosctl(["roles"], opts) == {0, plain, announced}
      assert license_reads(provider) == 1
    end

    test "says nothing after a sign-out, which ended the sign-in the state was read for",
         %{provider: provider, opts: opts, notice: notice} do
      opts = Keyword.put(opts, :notice, notice)
      {0, _plain, _warned} = ehosctl(["roles"], opts)

      assert {0, _out, err} = ehosctl(["logout"], opts)
      assert err == announced(provider)
    end

    test "says nothing to another sign-in from what one sign-in read, and reads it again for it",
         %{provider: provider, opts: opts, notice: notice, plain: plain} do
      opts = Keyword.put(opts, :notice, notice)
      {0, _plain, _warned} = ehosctl(["roles"], opts)

      # Another sign-in on this computer, for which EHOS does not answer: what the first one read
      # is kept, and not said to it.
      signed_in_again(opts, "localhost", "2026-10-11T09:30:00Z")
      api(provider, "GET", "/api/v1/license", 500, %{"error" => "internal", "message" => "Down."})

      assert ehosctl(["roles"], opts) == {0, plain, announced(provider)}
      assert license_reads(provider) == 2

      # And not asked again on the next command: a read that failed waits for the next day.
      assert ehosctl(["roles"], opts) == {0, plain, announced(provider)}
      assert license_reads(provider) == 2
    end

    test "forgets the state when it cannot read it again after a license command, which may " <>
           "have changed it",
         %{provider: provider, opts: opts, notice: notice, plain: plain} do
      opts = Keyword.put(opts, :notice, notice)
      {0, _plain, _warned} = ehosctl(["roles"], opts)

      api(provider, "GET", "/api/v1/license", 500, %{"error" => "internal", "message" => "Down."})
      assert {code, "", _refused} = ehosctl(~w(license show), opts)
      assert code != 0
      assert ehosctl(["roles"], opts) == {0, plain, announced(provider)}
    end

    test "keeps what each sign-in read apart, for two names of one installation",
         %{provider: provider, opts: opts, notice: notice, plain: plain} do
      login!(provider, opts, ["--installation", "dev"])
      signed_in_again(opts, "dev", "2026-10-11T09:30:00Z")
      opts = Keyword.put(opts, :notice, notice)
      dev = String.replace(plain, "roles in localhost", "roles in dev")
      announced_dev = "Installation: dev (#{provider.issuer}), from --installation\n\n"
      announced_local = "Installation: localhost (#{provider.issuer}), from --installation\n\n"

      # `localhost`'s sign-in may not read the license; `dev`'s may.
      api(provider, "GET", "/api/v1/license", 403, %{"error" => "forbidden", "message" => "No."})

      assert ehosctl(["roles", "--installation", "localhost"], opts) ==
               {0, plain, announced_local <> released()}

      api(provider, "GET", "/api/v1/license", 200, @unregistered)

      assert ehosctl(["roles", "--installation", "dev"], opts) ==
               {0, dev, announced_dev <> no_license(provider, "dev")}

      assert ehosctl(["roles", "--installation", "localhost"], opts) ==
               {0, plain, announced_local}

      assert ehosctl(["roles", "--installation", "dev"], opts) ==
               {0, dev, announced_dev <> no_license(provider, "dev")}

      assert license_reads(provider) == 2
    end

    test "never under --json or in CI", %{opts: opts, notice: notice} do
      {0, json, ""} = ehosctl(["roles", "--json"], opts)
      assert ehosctl(["roles", "--json"], Keyword.put(opts, :notice, notice)) == {0, json, ""}

      stub_env(Map.put(@env, "CI", "1"))
      plain = ehosctl(["roles"], opts)
      assert ehosctl(["roles"], Keyword.put(opts, :notice, notice)) == plain
    end
  end

  # eh-os D-247: EHOS sends the day the Enterprise license ends, or ended, in a header of each
  # answer to a person; the notice says it at most once a day for each installation.
  describe "while the Enterprise license ends soon or has ended" do
    @community %{
      "identifier" => "installation-id",
      "state" => "ee",
      "in_force" => nil,
      "licenses" => [],
      "known_features" => []
    }

    setup %{provider: provider, opts: opts} do
      login!(provider, opts)

      FakeProvider.stub_api(provider, "GET", "/api/v1", fn _ ->
        {200, %{@described | "requires" => %{}}}
      end)

      :ok
    end

    test "says the end once a day, after a command whose answer carried it",
         %{provider: provider, opts: opts, notice: notice, cache_dir: dir} do
      ends(provider, "ehos-enterprise-ends", "2026-11-10")
      opts = Keyword.put(opts, :notice, notice)

      {0, plain, said} = ehosctl(["roles"], opts)
      assert said == announced(provider) <> released() <> ends_line("ends on 10 November 2026")

      # An hour later, nothing: it was said today.
      earlier(dir, 1)
      assert ehosctl(["roles"], opts) == {0, plain, announced(provider)}

      # A day later, again.
      earlier(dir, 24)

      assert ehosctl(["roles"], opts) ==
               {0, plain,
                announced(provider) <> released() <> ends_line("ends on 10 November 2026")}
    end

    test "says that it ended, and nothing for an answer with no header or a header that is " <>
           "not a day",
         %{provider: provider, opts: opts, notice: notice, cache_dir: dir} do
      opts = Keyword.put(opts, :notice, notice)

      ends(provider, "ehos-enterprise-ended", "2026-10-01")
      assert {0, _plain, said} = ehosctl(["roles"], opts)
      assert said == announced(provider) <> released() <> ended_line("ended on 1 October 2026")

      File.rm!(Path.join(dir, "notice.json"))
      ends(provider, "ehos-enterprise-ends", "soon")
      assert {0, _plain, said} = ehosctl(["roles"], opts)
      assert said == announced(provider) <> released()

      File.rm!(Path.join(dir, "notice.json"))

      FakeProvider.stub_api(provider, "GET", "/api/v1/me/roles", fn _ ->
        {200, %{"roles" => []}}
      end)

      assert {0, _plain, said} = ehosctl(["roles"], opts)
      assert said == announced(provider) <> released()
    end

    test "says nothing after a license command, which shows the warning itself, and says it " <>
           "after the next command",
         %{provider: provider, opts: opts, notice: notice} do
      ends(provider, "ehos-enterprise-ends", "2026-11-10")

      FakeProvider.stub_api(provider, "GET", "/api/v1/license", fn _ ->
        {200, [{"ehos-enterprise-ends", "2026-11-10"}], @community}
      end)

      opts = Keyword.put(opts, :notice, notice)

      assert {0, _shown, said} = ehosctl(~w(license show), opts)
      assert said == announced(provider) <> released()

      assert {0, _plain, said} = ehosctl(["roles"], opts)
      assert said == announced(provider) <> ends_line("ends on 10 November 2026")
    end

    test "never under --json or in CI", %{provider: provider, opts: opts, notice: notice} do
      ends(provider, "ehos-enterprise-ends", "2026-11-10")

      {0, json, ""} = ehosctl(["roles", "--json"], opts)
      assert ehosctl(["roles", "--json"], Keyword.put(opts, :notice, notice)) == {0, json, ""}

      stub_env(Map.put(@env, "CI", "1"))
      plain = ehosctl(["roles"], opts)
      assert ehosctl(["roles"], Keyword.put(opts, :notice, notice)) == plain
    end
  end

  # `GET /api/v1/me/roles` answers no roles, with the Enterprise header `name` set to `day`.
  defp ends(provider, name, day) do
    FakeProvider.stub_api(provider, "GET", "/api/v1/me/roles", fn _ ->
      {200, [{name, day}], %{"roles" => []}}
    end)
  end

  defp ends_line(said) do
    "\e[33m! The Enterprise license of localhost #{said}.\e[0m\n" <>
      "  Run `ehosctl license show --installation localhost` for the Enterprise features that " <>
      "then add nothing new.\n"
  end

  defp ended_line(said) do
    "\e[33m! The Enterprise license of localhost #{said}.\e[0m\n" <>
      "  Run `ehosctl license show --installation localhost` for the Enterprise features that " <>
      "add nothing new now.\n"
  end

  # The notice's warning while no license is in force on the installation `name`.
  defp no_license(provider, name) do
    "\e[33m! No license is in force on #{name}.\e[0m\n" <>
      "  Run `ehosctl license register --installation #{name}` to get its Community license, " <>
      "or open #{provider.issuer}/installation/license.\n"
  end

  # Gives the sign-in to the installation `name` another time, as a new sign-in does.
  defp signed_in_again(opts, name, at) do
    path = Path.join(opts[:config_dir], "config.json")
    config = path |> File.read!() |> JSON.decode!()
    config = put_in(config, ["installations", name, "sign_in", "signed_in_at"], at)
    File.write!(path, JSON.encode!(config))
  end

  defp license_reads(provider), do: length(FakeProvider.requests(provider, "GET /api/v1/license"))

  # Moves every time the cache keeps `hours` back, as if that much time had passed.
  defp earlier(dir, hours) do
    path = Path.join(dir, "notice.json")

    File.write!(
      path,
      path |> File.read!() |> JSON.decode!() |> shifted(-hours * 3600) |> JSON.encode!()
    )
  end

  defp shifted(%{} = map, seconds),
    do: Map.new(map, fn {key, value} -> {key, shifted(key, value, seconds)} end)

  defp shifted(key, value, seconds) when is_binary(value) do
    with true <- String.ends_with?(key, "_at") or key == "pending_until",
         {:ok, at, _offset} <- DateTime.from_iso8601(value) do
      at |> DateTime.add(seconds) |> DateTime.to_iso8601()
    else
      _other -> value
    end
  end

  defp shifted(_key, %{} = map, seconds), do: shifted(map, seconds)
  defp shifted(_key, value, _seconds), do: value

  # The notice's warning for ehosctl 99.0.0, at a terminal, as each test here is.
  defp released do
    "\e[33m! ehosctl 99.0.0 is released, and this ehosctl is #{Ehosctl.version()}.\e[0m\n" <>
      "  Run `mise use -g github:EmpoweredHouse/ehos-tools@99.0.0`, and `ehosctl changelog " <>
      "ehosctl` to see what changed.\n"
  end

  # The notice's warning for the installation `@described` describes.
  defp refused do
    "\e[33m! localhost runs EHOS 0.5.0, which does not accept this ehosctl " <>
      "(#{Ehosctl.version()}): this installation requires ehosctl >= 100.0.0.\e[0m\n" <>
      "  `ehosctl versions` says whether it accepts the newest release.\n"
  end

  defp context(fields \\ %{}),
    do: Map.merge(%{command: :roles, json?: false, stopped?: false, installation: nil}, fields)

  defp noticed(context, notice) do
    ExUnit.CaptureIO.capture_io(:stderr, fn ->
      assert Notice.after_command(context, notice) == :ok
    end)
  end

  defp asked do
    receive do
      :github_asked -> true
    after
      0 -> false
    end
  end

  defp read_only(tmp_dir) do
    dir = Path.join(tmp_dir, "read-only")
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o500)
    on_exit(fn -> File.chmod(dir, 0o700) end)
    dir
  end

  # GitHub takes the request and never answers it.
  defp github_never_answers(github) do
    test = self()

    FakeHTTP.stub(github, "GET", "/repos/EmpoweredHouse/ehos-tools/releases", fn _conn ->
      send(test, :github_asked)
      Process.sleep(:infinity)
    end)
  end

  defp mock_error_terminal(tty?), do: stub(Ehosctl.TerminalMock, :error_terminal?, fn -> tty? end)

  defp announced(provider),
    do: "Installation: localhost (#{provider.issuer}), the current installation\n\n"
end
