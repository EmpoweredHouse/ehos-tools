defmodule Ehosctl.LocalSetupTest do
  # `ehosctl local setup` (eh-os D-268): through EHOS's API, as the person signed in to `local`,
  # against a fake EHOS at https://ehos.localhost. Not async: it captures stderr.
  use Ehosctl.Case, async: false

  import Ehosctl.SignInCase, only: [api: 5, json_requests: 2, json_request: 2]

  alias Ehosctl.FakeProvider

  @moduletag :tmp_dir

  @templates "/api/v1/environment-templates"
  @sandbox %{"name" => "sandbox", "default" => true, "bindings" => []}
  @bound %{@sandbox | "bindings" => [%{"kind" => "postgres", "resource" => "trial"}]}

  setup %{tmp_dir: dir} do
    provider = FakeProvider.start(origin: "https://ehos.localhost")
    Ehosctl.Case.stub_browser(FakeProvider.browser(provider))

    opts = [
      config_dir: Path.join(dir, "config"),
      state_dir: Path.join(dir, "state"),
      timeout: 5_000
    ]

    %{provider: provider, opts: opts}
  end

  describe "local setup, signed in to local" do
    setup %{opts: opts} do
      {0, _stdout, _stderr} =
        ehosctl(~w(login https://ehos.localhost --installation local), opts)

      :ok
    end

    test "classifies trial, makes the default template sandbox, and binds trial to it", %{
      provider: provider,
      opts: opts
    } do
      api(provider, "GET", "/api/v1/resources/trial", 200, %{"resource" => trial(nil)})

      api(provider, "POST", "/api/v1/resources/trial/classify", 200, %{
        "resource" => trial("non_production")
      })

      api(provider, "GET", @templates, 200, %{"templates" => []})
      api(provider, "POST", @templates, 201, %{"template" => @sandbox})

      api(provider, "POST", @templates <> "/sandbox/bindings", 201, %{
        "binding" => %{"kind" => "postgres", "resource" => "trial"}
      })

      assert ehosctl(~w(local setup), opts) ==
               {0,
                """
                ✓ The resource trial now serves non-production environments.
                ✓ Created the environment template sandbox, the default of the installation.
                ✓ The environment template sandbox now gives trial for PostgreSQL.
                  An ephemeral environment made from it gets its database on trial.
                """, ""}

      assert json_requests(provider, "POST /api/v1/resources/trial/classify") == [
               json_request("/api/v1/resources/trial/classify", %{"serves" => "non_production"})
             ]

      assert json_requests(provider, "POST " <> @templates) == [
               json_request(@templates, %{"name" => "sandbox", "default" => true})
             ]

      assert json_requests(provider, "POST #{@templates}/sandbox/bindings") == [
               json_request("#{@templates}/sandbox/bindings", %{"resource" => "trial"})
             ]
    end

    test "changes nothing a second time", %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/resources/trial", 200, %{
        "resource" => trial("non_production")
      })

      api(provider, "GET", @templates, 200, %{"templates" => [@bound]})

      assert ehosctl(~w(local setup), opts) ==
               {0,
                """
                · The resource trial serves non-production environments already.
                · The default environment template is sandbox already.
                · The environment template sandbox gives trial for PostgreSQL already.
                """, ""}

      assert FakeProvider.requests(provider, "POST /api/v1/resources/trial/classify") == []
      assert FakeProvider.requests(provider, "POST " <> @templates) == []
    end

    test "makes sandbox the default where it is not, and keeps another default", %{
      provider: provider,
      opts: opts
    } do
      api(provider, "GET", "/api/v1/resources/trial", 200, %{
        "resource" => trial("non_production")
      })

      api(provider, "GET", @templates, 200, %{
        "templates" => [%{@bound | "default" => false}]
      })

      api(provider, "PATCH", @templates <> "/sandbox", 200, %{"template" => @bound})

      {0, stdout, ""} = ehosctl(~w(local setup), opts)
      assert stdout =~ "✓ The environment template sandbox is now the default."

      assert json_requests(provider, "PATCH #{@templates}/sandbox") == [
               json_request("#{@templates}/sandbox", %{"default" => true})
             ]

      # Another person's default, which gives another resource, is kept and said.
      other = %{"name" => "small", "default" => true, "bindings" => []}
      bound_elsewhere = %{other | "bindings" => [%{"kind" => "postgres", "resource" => "shared"}]}
      api(provider, "GET", @templates, 200, %{"templates" => [bound_elsewhere, @bound]})

      {0, stdout, ""} = ehosctl(~w(local setup), opts)
      assert stdout =~ "· The default environment template is small already."

      assert stdout =~
               "! The environment template small gives shared for PostgreSQL, and ehosctl keeps it."

      assert stdout =~ "ehosctl env template bind small trial --installation local"
    end

    test "refuses where trial serves production, and changes nothing", %{
      provider: provider,
      opts: opts
    } do
      api(provider, "GET", "/api/v1/resources/trial", 200, %{"resource" => trial("production")})

      assert {2, "", stderr} = ehosctl(~w(local setup), opts)
      assert stderr =~ "The resource trial serves production environments, and its class"
      assert stderr =~ "ehosctl resources list --installation local"
      assert FakeProvider.requests(provider, "GET " <> @templates) == []
    end

    # eh-os D-268: `local` is never the current installation, and setup talks to it alone.
    test "talks to local whatever installation is named", %{provider: provider, opts: opts} do
      api(provider, "GET", "/api/v1/resources/trial", 200, %{
        "resource" => trial("non_production")
      })

      api(provider, "GET", @templates, 200, %{"templates" => [@bound]})
      stub_env(%{"EHOSCTL_INSTALLATION" => "office"})

      assert {0, _stdout, ""} = ehosctl(~w(local setup), opts)
      assert {2, "", stderr} = ehosctl(~w(local setup --installation office), opts)
      assert stderr =~ "--installation"
    end
  end

  # An installation kept as `local` at another address, before eh-os D-268, keeps its name:
  # setup's changes, such as a class set once, never go there.
  test "refuses local at another address, and sends it nothing", %{opts: opts} do
    office = FakeProvider.start(origin: "https://ehos.office.client")
    Ehosctl.Case.stub_browser(FakeProvider.browser(office))

    File.mkdir_p!(opts[:config_dir])

    File.write!(
      Path.join(opts[:config_dir], "config.json"),
      Jason.encode!(%{
        "version" => 1,
        "installations" => %{"local" => %{"url" => "https://ehos.office.client"}}
      })
    )

    {0, _stdout, _stderr} =
      ehosctl(~w(login https://ehos.office.client --installation local), opts)

    assert {2, "", stderr} = ehosctl(~w(local setup), opts)

    assert stderr =~
             "The installation local is at https://ehos.office.client, not on this computer."

    assert stderr =~ "ehosctl logout --installation local"
    assert FakeProvider.requests(office, "GET /api/v1/resources/trial") == []
  end

  test "says to sign in to local first", %{opts: opts} do
    assert {_status, "", stderr} = ehosctl(~w(local setup), opts)
    assert stderr =~ "No installation is named \"local\"."
  end

  defp trial(serves),
    do: %{"name" => "trial", "kind" => "postgres", "serves" => serves}
end
