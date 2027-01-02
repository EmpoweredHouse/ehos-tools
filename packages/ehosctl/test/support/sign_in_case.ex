defmodule Ehosctl.SignInCase do
  @moduledoc """
  What the tests of the commands that talk to EHOS share: a fake EHOS (`Ehosctl.FakeProvider`),
  a configuration and a state directory of their own, `Ehosctl.Case.ehosctl/2` to run a command
  line, and helpers that answer EHOS's API and read back what was sent to it. The keychain is
  `Ehosctl.Case`'s fake.

  Not async: `Ehosctl.Case.ehosctl/2` captures stderr, which is one device for every process, so
  tests that ran beside each other would read each other's errors.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      use Ehosctl.Case, async: false

      import Ehosctl.SignInCase

      alias Ehosctl.Config
      alias Ehosctl.FakeKeychain
      alias Ehosctl.FakeProvider
      alias Ehosctl.TokenStore

      @moduletag :tmp_dir
    end
  end

  setup %{tmp_dir: tmp_dir} do
    provider = Ehosctl.FakeProvider.start()
    Ehosctl.Case.stub_browser(Ehosctl.FakeProvider.browser(provider))

    opts = [
      config_dir: Path.join(tmp_dir, "config"),
      state_dir: Path.join(tmp_dir, "state"),
      timeout: 5_000
    ]

    %{provider: provider, opts: opts}
  end

  @doc "Signs in to the fake provider as `name`, and returns the command's stdout."
  @spec login!(Ehosctl.FakeProvider.t(), keyword(), [String.t()]) :: String.t()
  def login!(provider, opts, extra \\ []) do
    {0, stdout, _stderr} = Ehosctl.Case.ehosctl(["login", provider.issuer | extra], opts)
    stdout
  end

  @doc "Answers `method` at `path` of the fake EHOS's API with `status` and `body`, whatever is sent."
  @spec api(Ehosctl.FakeProvider.t(), String.t(), String.t(), pos_integer(), term()) :: :ok
  def api(provider, method, path, status, body),
    do: Ehosctl.FakeProvider.stub_api(provider, method, path, fn _request -> {status, body} end)

  @doc """
  Answers `GET /api/v1` as an EHOS of `version` whose routes are `routes`, each a method and a path.
  """
  @spec describes(Ehosctl.FakeProvider.t(), String.t(), [{String.t(), String.t()}]) :: :ok
  def describes(provider, version, routes) do
    api(provider, "GET", "/api/v1", 200, %{
      "component" => "ehos",
      "version" => version,
      "produces" => ["ehos.api/v1"],
      "accepts" => ["ehos.bundle/v1"],
      "requires" => %{},
      "routes" => for({method, path} <- routes, do: %{"method" => method, "path" => path})
    })
  end

  @doc "Answers `GET /api/v1` as an EHOS that knows the two parts of a people agreement."
  @spec knows_the_parts(Ehosctl.FakeProvider.t()) :: :ok
  def knows_the_parts(provider),
    do: describes(provider, "0.50.0", [{"POST", "/api/v1/people/capability-checks"}])

  @doc """
  Answers `GET /schemas/ehos.bundle/v3.json` with `status`, as an EHOS that reads
  `ehos.bundle/v3` answers 200 and one before it 404, and any other as a gateway in front of EHOS
  answers, with no code of EHOS's own. The schema is public: each request sends the
  test `{:bundle_v3_asked, authorization}`, the request's `authorization` headers, to show that
  none is sent.
  """
  @spec serve_bundle_v3(Ehosctl.FakeProvider.t(), pos_integer()) :: :ok
  def serve_bundle_v3(provider, status),
    do: serve_bundle(provider, "ehos.bundle/v3", :bundle_v3_asked, status)

  @doc """
  Answers `GET /schemas/ehos.bundle/v4.json` with `status`, as `serve_bundle_v3/2` answers for
  `v3`; each request sends the test `{:bundle_v4_asked, authorization}`.
  """
  @spec serve_bundle_v4(Ehosctl.FakeProvider.t(), pos_integer()) :: :ok
  def serve_bundle_v4(provider, status),
    do: serve_bundle(provider, "ehos.bundle/v4", :bundle_v4_asked, status)

  defp serve_bundle(provider, version, asked, status) do
    test = self()

    Ehosctl.FakeHTTP.stub(provider.http, "GET", "/schemas/#{version}.json", fn conn ->
      send(test, {asked, Plug.Conn.get_req_header(conn, "authorization")})

      case status do
        200 -> json(conn, 200, ~s({"title":"#{version}"}))
        404 -> json(conn, 404, ~s({"error":"not_found"}))
        # As a gateway in front of EHOS answers: not EHOS's refusal, with no code of its own.
        status -> Plug.Conn.send_resp(conn, status, "upstream unavailable")
      end
    end)
  end

  defp json(conn, status, body) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, body)
  end

  @doc """
  The requests sent to the fake EHOS's API as `key`, `"<METHOD> <path>"`, oldest first, each with
  its JSON body decoded.
  """
  @spec json_requests(Ehosctl.FakeProvider.t(), String.t()) :: [map()]
  def json_requests(provider, key) do
    for request <- Ehosctl.FakeProvider.requests(provider, key),
        do: %{request | body: JSON.decode!(request.body)}
  end

  @doc "A request to `path` with no query and `body` as JSON, as `json_requests/2` reads one back."
  @spec json_request(String.t(), term()) :: map()
  def json_request(path, body),
    do: %{path: path, query: %{}, body: body, content_type: "application/json"}
end
