defmodule Ehosctl.GitHubAppTest do
  use Ehosctl.Case

  import ExUnit.CaptureIO

  alias Ehosctl.GitHubApp
  alias Ehosctl.GitHubAppImpl

  doctest Ehosctl.GitHubApp

  @request %{installation: "kestrow", host: "ehos.kestrow.example", owner: nil}

  @converted %{
    "id" => 101,
    "slug" => "ehos-kestrow-a1b2c3",
    "name" => "EHOS kestrow a1b2c3",
    "html_url" => "https://github.com/apps/ehos-kestrow-a1b2c3",
    "client_id" => "Iv23liAbC",
    "client_secret" => "the-client-secret",
    "owner" => %{"login" => "EmpoweredHouse", "type" => "Organization"},
    "pem" => "-----BEGIN RSA PRIVATE KEY-----\nthe-key\n-----END RSA PRIVATE KEY-----\n",
    "webhook_secret" => "the-webhook-secret"
  }

  describe "the manifest" do
    test "asks for no permission, keeps its webhook inactive, and calls back the console" do
      assert GitHubApp.manifest(
               "EHOS kestrow a1b2c3",
               "ehos.kestrow.example",
               "http://127.0.0.1:4000/callback"
             ) == %{
               "name" => "EHOS kestrow a1b2c3",
               "description" =>
                 "Links the GitHub account of a person to the EHOS installation at " <>
                   "ehos.kestrow.example. It asks for no permission.",
               "url" => "https://ehos.kestrow.example",
               "redirect_url" => "http://127.0.0.1:4000/callback",
               "callback_urls" => ["https://ehos.kestrow.example/github-accounts/callback"],
               "public" => true,
               "default_permissions" => %{},
               "hook_attributes" => %{
                 "url" => "https://ehos.kestrow.example/",
                 "active" => false
               },
               "request_oauth_on_install" => false,
               "setup_on_update" => false
             }
    end
  end

  describe "register/1" do
    test "posts the manifest to GitHub from a loopback page, and keeps only the client id and secret" do
      test = self()
      browse(test, fn state -> %{"code" => "the-code", "state" => state} end)

      expect(Ehosctl.HTTPMock, :request, fn :post, url, nil, :none, opts ->
        send(test, {:converted, url, opts})
        {:ok, %{status: 201, headers: %{}, body: converted()}}
      end)

      {result, stderr} = with_io(:stderr, fn -> GitHubAppImpl.register(@request) end)
      assert_receive {:start_page, url, 200, policy, action, manifest, done}
      name = manifest["name"]
      assert name =~ ~r/\AEHOS kestrow [0-9a-f]{6}\z/

      assert result ==
               {:ok,
                %{
                  "name" => name,
                  "html_url" => "https://github.com/apps/ehos-kestrow-a1b2c3",
                  "owner" => "EmpoweredHouse",
                  "client_id" => "Iv23liAbC",
                  "client_secret" => "the-client-secret"
                }}

      # The page that holds the state is at a path no other program can guess.
      assert url =~ ~r"\Ahttp://127\.0\.0\.1:\d+/[0-9a-f]{32}\z"
      assert policy =~ ~r{form-action https://github\.com\z}
      assert action =~ ~r"\Ahttps://github\.com/settings/apps/new\?state=[A-Za-z0-9_-]{43}\z"

      assert manifest["callback_urls"] == [
               "https://ehos.kestrow.example/github-accounts/callback"
             ]

      assert manifest["redirect_url"] =~ ~r{\Ahttp://127\.0\.0\.1:\d+/callback\z}
      assert done == 200

      assert_received {:converted, "https://api.github.com/app-manifests/the-code/conversions",
                       opts}

      assert opts[:public] == true
      assert opts[:headers] == [{"x-github-api-version", "2022-11-28"}]

      refute stderr =~ "the-client-secret"
      assert stderr =~ "==> Opening the browser to register the GitHub App #{name} on GitHub\n"
    end

    test "sends the browser to the organization's page when an owner is named" do
      browse(self(), fn state -> %{"code" => "the-code", "state" => state} end)

      expect(Ehosctl.HTTPMock, :request, fn :post, _url, nil, :none, _opts ->
        {:ok, %{status: 201, headers: %{}, body: converted()}}
      end)

      capture_io(:stderr, fn ->
        assert {:ok, _app} = GitHubAppImpl.register(%{@request | owner: "EmpoweredHouse"})
      end)

      assert_receive {:start_page, _url, 200, _policy, action, _manifest, _done}

      assert action =~
               ~r{\Ahttps://github\.com/organizations/EmpoweredHouse/settings/apps/new\?state=}
    end

    test "ignores an answer with another state, and waits on for GitHub's" do
      test = self()

      browse(test, [
        fn _state -> %{"code" => "someone-elses", "state" => "another"} end,
        fn state -> %{"code" => "the-code", "state" => state} end
      ])

      expect(Ehosctl.HTTPMock, :request, fn :post, url, nil, :none, _opts ->
        send(test, {:converted, url})
        {:ok, %{status: 201, headers: %{}, body: converted()}}
      end)

      capture_io(:stderr, fn -> assert {:ok, _app} = GitHubAppImpl.register(@request) end)

      assert_receive {:start_page, _url, 200, _policy, _action, _manifest, [400, 200]}
      assert_received {:converted, "https://api.github.com/app-manifests/the-code/conversions"}
    end

    # Another program that read the page could hand ehosctl the code of its own app.
    test "stops when the page is opened a second time, and converts nothing" do
      test = self()

      stub(Ehosctl.BrowserMock, :open, fn url, _opts ->
        Task.start(fn ->
          {:ok, {{_, first, _}, _, _}} = :httpc.request(String.to_charlist(url))
          {:ok, {{_, second, _}, _, _}} = :httpc.request(String.to_charlist(url))
          send(test, {:opened, first, second})
        end)

        :ok
      end)

      {result, _stderr} = with_io(:stderr, fn -> GitHubAppImpl.register(@request) end)
      assert_receive {:opened, 200, 404}
      assert {:error, :failed, message} = result

      assert message =~
               ~r/\AThe page of the registration was opened a second time, by the browser or another program, so ehosctl stopped. If GitHub made the app EHOS kestrow [0-9a-f]{6}, delete it on GitHub, under Settings, Developer settings, GitHub Apps. Then run the command again. ehosctl changed nothing.\z/
    end

    test "refuses GitHub's answer without a code, and converts nothing" do
      browse(self(), fn state -> %{"state" => state, "error" => "access_denied"} end)

      {result, _stderr} = with_io(:stderr, fn -> GitHubAppImpl.register(@request) end)

      assert result ==
               {:error, :failed,
                "GitHub did not give ehosctl the app's code. ehosctl changed nothing."}
    end

    test "says the person did not finish in time" do
      stub(Ehosctl.BrowserMock, :open, fn _url, _opts -> :ok end)
      # The wait's start, then ten minutes and a millisecond later.
      {:ok, reads} = Agent.start_link(fn -> [0] end)

      stub(Ehosctl.ClockMock, :monotonic, fn ->
        Agent.get_and_update(reads, fn
          [first] -> {first, []}
          [] -> {600_001, []}
        end)
      end)

      {result, _stderr} = with_io(:stderr, fn -> GitHubAppImpl.register(@request) end)

      assert result ==
               {:error, :failed,
                "You did not create the GitHub App on GitHub in time. ehosctl changed nothing."}
    end

    test "says to delete the app when GitHub does not convert the code" do
      browse(self(), fn state -> %{"code" => "the-code", "state" => state} end)

      expect(Ehosctl.HTTPMock, :request, fn :post, _url, nil, :none, _opts ->
        {:ok, %{status: 422, headers: %{}, body: %{"message" => "the-client-secret"}}}
      end)

      {result, _stderr} = with_io(:stderr, fn -> GitHubAppImpl.register(@request) end)

      assert result ==
               {:error, :failed,
                "GitHub answered HTTP 422 when ehosctl asked for the new app's client id and " <>
                  "secret. GitHub made the app: delete it on GitHub, under Settings, " <>
                  "Developer settings, GitHub Apps. ehosctl changed nothing."}
    end

    test "says to delete the app when GitHub cannot be reached for the conversion" do
      browse(self(), fn state -> %{"code" => "the-code", "state" => state} end)

      expect(Ehosctl.HTTPMock, :request, fn :post, _url, nil, :none, _opts ->
        {:error, :unreachable, "ehosctl could not reach https://api.github.com."}
      end)

      {result, _stderr} = with_io(:stderr, fn -> GitHubAppImpl.register(@request) end)
      assert {:error, :unreachable, message} = result

      assert message =~
               ~r/\Aehosctl could not reach https:\/\/api.github.com. GitHub made the GitHub App EHOS kestrow [0-9a-f]{6}, and EHOS does not use it. Delete it on GitHub, under Settings, Developer settings, GitHub Apps. ehosctl changed nothing.\z/
    end

    test "refuses an app that does not bear the name asked for" do
      browse(self(), fn state -> %{"code" => "the-code", "state" => state} end)

      expect(Ehosctl.HTTPMock, :request, fn :post, _url, nil, :none, _opts ->
        {:ok, %{status: 201, headers: %{}, body: %{converted() | "name" => "Someone's app"}}}
      end)

      {result, _stderr} = with_io(:stderr, fn -> GitHubAppImpl.register(@request) end)
      assert {:error, :failed, message} = result

      assert message =~
               ~r/\AGitHub gave ehosctl an app that is not named EHOS kestrow [0-9a-f]{6}, so/
    end

    # Another user of the computer can read the page's address from the browser opener's
    # arguments, and register an app of the same name under an account of their own.
    test "refuses an app of another account than the organization named" do
      browse(self(), fn state -> %{"code" => "the-code", "state" => state} end)

      expect(Ehosctl.HTTPMock, :request, fn :post, _url, nil, :none, _opts ->
        {:ok,
         %{status: 201, headers: %{}, body: %{converted() | "owner" => %{"login" => "mallory"}}}}
      end)

      {result, _stderr} =
        with_io(:stderr, fn -> GitHubAppImpl.register(%{@request | owner: "EmpoweredHouse"}) end)

      assert {:error, :failed, message} = result

      assert message =~
               ~r/\AGitHub gave ehosctl the app EHOS kestrow [0-9a-f]{6} of the GitHub account mallory, not of EmpoweredHouse, so ehosctl does not use it. Delete it on GitHub: https:\/\/github.com\/apps\/ehos-kestrow-a1b2c3. ehosctl changed nothing.\z/
    end

    test "refuses a conversion whose client id GitHub would not give" do
      browse(self(), fn state -> %{"code" => "the-code", "state" => state} end)

      expect(Ehosctl.HTTPMock, :request, fn :post, _url, nil, :none, _opts ->
        {:ok, %{status: 201, headers: %{}, body: %{converted() | "client_id" => "a b"}}}
      end)

      {result, _stderr} = with_io(:stderr, fn -> GitHubAppImpl.register(@request) end)

      assert {:error, :failed, message} = result
      assert message =~ "GitHub answered with an app ehosctl cannot read when"
    end
  end

  # What GitHub converts the code into: the app of the manifest the browser posted, whose name
  # the browser told the test before it sent the code back.
  defp converted do
    receive do
      {:manifest, %{"name" => name}} -> Map.put(@converted, "name", name)
    after
      5_000 -> flunk("the browser posted no manifest")
    end
  end

  # The browser: opens the start page, reads the form it would post to GitHub, then visits the
  # loopback callback with each query `answers` builds from the form's state, as GitHub would.
  defp browse(test, answers) do
    answers = List.wrap(answers)

    stub(Ehosctl.BrowserMock, :open, fn url, _opts ->
      Task.start(fn -> send(test, visited(test, url, answers)) end)
      :ok
    end)
  end

  defp visited(test, url, answers) do
    {:ok, {{_, status, _}, headers, body}} = :httpc.request(String.to_charlist(url))
    body = to_string(body)
    policy = headers |> List.keyfind(~c"content-security-policy", 0) |> elem(1) |> to_string()
    [_, action] = Regex.run(~r/<form method="post" action="([^"]+)"/, body)
    [_, manifest] = Regex.run(~r/name="manifest" value="([^"]+)"/, body)
    action = unescape(action)
    manifest = manifest |> unescape() |> JSON.decode!()
    state = URI.decode_query(URI.parse(action).query)["state"]
    send(test, {:manifest, manifest})

    done = Enum.map(answers, &call_back(manifest["redirect_url"], &1.(state)))
    done = if length(done) == 1, do: hd(done), else: done
    {:start_page, url, status, policy, action, manifest, done}
  end

  # GitHub sending the browser back to the loopback with `query`; the status it is answered with.
  defp call_back(redirect_url, query) do
    callback = redirect_url <> "?" <> URI.encode_query(query)
    {:ok, {{_, status, _}, _, _}} = :httpc.request(String.to_charlist(callback))
    status
  end

  defp unescape(text),
    do:
      text
      |> String.replace("&quot;", "\"")
      |> String.replace("&lt;", "<")
      |> String.replace("&gt;", ">")
      |> String.replace("&amp;", "&")
end
