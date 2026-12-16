defmodule Ehosctl.GitHubApp do
  @moduledoc """
  Registers an installation's GitHub App from a manifest (eh-os D-222), for `ehosctl install
  --github-app` and `ehosctl upgrade --github-app`: the app through which each person links their
  GitHub account by signing in with GitHub.

  The manifest asks for no permission and subscribes to no event. Its webhook is inactive, the app
  is public, so a developer outside the owning organization can authorize it, and its one callback
  URL is the console's `/github-accounts/callback`. GitHub makes the app under the installation
  administrator's account, or under an organization they name, once they confirm it on GitHub's
  own page.

  `register/2`'s implementation, `Ehosctl.GitHubAppImpl`, is a way out (T-20): it opens the
  browser and talks to GitHub, so a test of a command mocks it. What it builds is here, as data.
  """

  @typedoc """
  The registration asked for: the installation's name, the console's host, and the organization
  to own the app, or `nil` for the installation administrator's own account.
  """
  @type request :: %{installation: String.t(), host: String.t(), owner: String.t() | nil}

  @typedoc """
  The app GitHub made: its `"name"`, its page on GitHub (`"html_url"`), the login of the account
  that owns it (`"owner"`), its `"client_id"` and its `"client_secret"`. Nothing else GitHub
  returns is kept, its private key and webhook secret included.
  """
  @type registered :: %{String.t() => String.t()}

  @doc """
  Registers the app `request` describes: sends the browser to GitHub with its manifest, waits for
  GitHub's code on a loopback address, checks the `state` it sent, and converts the code into the
  app's client id and secret. An app GitHub made under another account than the organization
  `request` names is refused.
  """
  @callback register(request()) ::
              {:ok, registered()} | {:error, Ehosctl.Output.kind(), Ehosctl.Failure.message()}

  @impl_module Application.compile_env!(:ehosctl, [__MODULE__, :impl])

  # The longest name GitHub gives an app.
  @max_name 34

  @doc "The implementation the configuration chose."
  @spec current() :: module()
  def current, do: @impl_module

  @doc """
  The app's name for the installation `installation`: `EHOS <installation> <suffix>`, cut to the
  #{@max_name} characters GitHub allows. GitHub's app names are unique across GitHub, and GitHub
  says a name is taken only on its own page, so the suffix makes it unique first.

      iex> Ehosctl.GitHubApp.app_name("kestrow", "a1b2c3")
      "EHOS kestrow a1b2c3"

      iex> Ehosctl.GitHubApp.app_name(String.duplicate("x", 40), "a1b2c3") |> String.length()
      34
  """
  @spec app_name(String.t(), String.t()) :: String.t()
  def app_name(installation, suffix) do
    room = @max_name - String.length("EHOS  ") - String.length(suffix)
    "EHOS #{String.slice(installation, 0, room)} #{suffix}"
  end

  @doc """
  The manifest of the app named `name` for the console at `host`, whose code GitHub sends back to
  `redirect_url`.
  """
  @spec manifest(String.t(), String.t(), String.t()) :: map()
  def manifest(name, host, redirect_url) do
    console = "https://#{host}"

    %{
      "name" => name,
      "description" =>
        "Links the GitHub account of a person to the EHOS installation at #{host}. It asks " <>
          "for no permission.",
      "url" => console,
      "redirect_url" => redirect_url,
      "callback_urls" => ["#{console}/github-accounts/callback"],
      "public" => true,
      "default_permissions" => %{},
      "hook_attributes" => %{"url" => "#{console}/", "active" => false},
      "request_oauth_on_install" => false,
      "setup_on_update" => false
    }
  end

  @doc """
  GitHub's page that makes an app from a manifest, under `owner`, an organization, or the account
  signed in to GitHub when `nil`, with the `state` GitHub sends back.

      iex> Ehosctl.GitHubApp.new_app_url(nil, "s")
      "https://github.com/settings/apps/new?state=s"

      iex> Ehosctl.GitHubApp.new_app_url("EmpoweredHouse", "s")
      "https://github.com/organizations/EmpoweredHouse/settings/apps/new?state=s"
  """
  @spec new_app_url(String.t() | nil, String.t()) :: String.t()
  def new_app_url(nil, state),
    do: "https://github.com/settings/apps/new?" <> URI.encode_query(%{"state" => state})

  def new_app_url(owner, state),
    do:
      "https://github.com/organizations/#{owner}/settings/apps/new?" <>
        URI.encode_query(%{"state" => state})

  @doc """
  Whether `owner` is a name GitHub gives an organization: letters, digits and single inner
  hyphens, at most 39.

      iex> Ehosctl.GitHubApp.owner?("EmpoweredHouse")
      true

      iex> Ehosctl.GitHubApp.owner?("a/b")
      false
  """
  @spec owner?(term()) :: boolean()
  # The chart's own rule, which the platform checks before it writes the owner (eh-os D-237).
  def owner?(owner), do: EhosPlatform.Install.github_owner?(owner)
end

defmodule Ehosctl.GitHubAppImpl do
  @moduledoc """
  The `Ehosctl.GitHubApp` that registers the app on GitHub: a page on a loopback address posts
  the manifest to GitHub when the person selects its button, GitHub sends its code back to the
  same address, and GitHub's API converts the code.
  """

  @behaviour Ehosctl.GitHubApp

  alias Ehosctl.Failure
  alias Ehosctl.GitHubApp
  alias Ehosctl.Loopback
  alias Ehosctl.Output

  # GitHub's code is valid for an hour; the person has ten minutes to confirm the app.
  @timeout_ms 10 * 60 * 1000
  @api "https://api.github.com"
  # The conversion's answer is a few kilobytes, its private key included.
  @max_bytes 64 * 1024
  @code ~r/\A[A-Za-z0-9_-]{1,100}\z/

  @impl true
  def register(request) do
    name = GitHubApp.app_name(request.installation, random_hex(3))

    with {:ok, listener} <- listen(),
         {:ok, code} <- browsed(listener, request, name),
         {:ok, app} <- converted(code, name) do
      owned(app, request.owner)
    end
  end

  defp browsed(listener, request, name) do
    browse(listener, request, name)
  after
    Loopback.close(listener)
  end

  defp random_hex(bytes), do: Base.encode16(:crypto.strong_rand_bytes(bytes), case: :lower)

  defp listen do
    case Loopback.open() do
      {:ok, listener} ->
        {:ok, listener}

      {:error, reason} ->
        {:error, :failed,
         "127.0.0.1: ehosctl cannot listen there for GitHub's answer " <>
           "(#{:inet.format_error(reason)}). ehosctl changed nothing."}
    end
  end

  defp browse(listener, request, name) do
    state = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    manifest = GitHubApp.manifest(name, request.host, Loopback.redirect_uri(listener))
    # The page holds the state: at a random path, given to the browser alone, and served once.
    # The browser's opener has the path among its arguments, which another user of the computer
    # can read: the owner of the app converted is checked or shown for that.
    path = "/" <> random_hex(16)
    start = Loopback.url(listener, path)

    Output.progress("Opening the browser to register the GitHub App #{name} on GitHub")

    Output.aside(
      Output.lines(["  If the browser does not open, go to this address:", "", "    " <> start])
    )

    Output.progress("Waiting for you to create the app on GitHub")
    Ehosctl.Browser.current().open(start, [])

    pages = %{path => start_page(request, state, manifest)}

    case Loopback.await(listener, @timeout_ms, &answer(&1, state), pages) do
      {:ok, {:ok, code}} ->
        {:ok, code}

      {:ok, {:error, message}} ->
        {:error, :failed, message}

      {:error, :timeout} ->
        {:error, :failed,
         "You did not create the GitHub App on GitHub in time. ehosctl changed nothing."}

      # Another program may have read the state from it, and could hand ehosctl the code of an
      # app of its own.
      {:error, :reopened} ->
        {:error, :failed,
         "The page of the registration was opened a second time, by the browser or another " <>
           "program, so ehosctl stopped. If GitHub made the app #{name}, delete it on GitHub, " <>
           "under Settings, Developer settings, GitHub Apps. Then run the command again. " <>
           "ehosctl changed nothing."}

      {:error, reason} ->
        {:error, :failed,
         "ehosctl did not receive GitHub's answer: #{:inet.format_error(reason)}. ehosctl " <>
           "changed nothing."}
    end
  end

  defp start_page(request, state, manifest),
    do: %{
      tone: :ok,
      title: "Register the GitHub App",
      text:
        "GitHub makes the app through which people link their GitHub accounts to EHOS at " <>
          "#{request.host}. The app asks for no permission.",
      hint: "On GitHub, select Create GitHub App. Then return to the terminal.",
      form: %{
        action: GitHubApp.new_app_url(request.owner, state),
        fields: [{"manifest", JSON.encode!(manifest)}],
        button: "Continue to GitHub"
      }
    }

  # A callback whose `state` is not the one sent is ignored: a program that found the port must
  # not hand ehosctl the code of an app someone else owns. The state is on the start page alone,
  # which `Ehosctl.Loopback` serves once, and the app converted must bear the name asked for.
  defp answer(%{"state" => given} = params, state) do
    cond do
      not (is_binary(given) and byte_size(given) == byte_size(state) and
               :crypto.hash_equals(given, state)) ->
        {:ignore,
         page(:error, "Not this registration", "This answer is not for ehosctl's request.")}

      is_binary(params["code"]) and params["code"] =~ @code ->
        {:done, {:ok, params["code"]},
         page(:ok, "GitHub made the app", "Return to the terminal. ehosctl installs it now.")}

      true ->
        {:done, {:error, "GitHub did not give ehosctl the app's code. ehosctl changed nothing."},
         page(:error, "No app", "GitHub did not give ehosctl the app's code.")}
    end
  end

  defp answer(_params, _state),
    do:
      {:ignore,
       page(:error, "Not this registration", "This answer is not for ehosctl's request.")}

  defp page(tone, title, text), do: %{tone: tone, title: title, text: text}

  # The code, converted into the app. Only what EHOS keeps is read from the answer: the private
  # key and the webhook secret it also holds are never kept, logged or printed.
  defp converted(code, name) do
    url = "#{@api}/app-manifests/#{code}/conversions"

    headers = [{"x-github-api-version", "2022-11-28"}]

    case Ehosctl.HTTP.current().request(:post, url, nil, :none,
           headers: headers,
           max_bytes: @max_bytes,
           public: true
         ) do
      {:ok, %{status: 201, body: %{"name" => ^name} = body}} -> app(body)
      {:ok, %{status: 201, body: %{"name" => _other}}} -> other_app(name)
      {:ok, %{status: status}} -> not_converted("answered HTTP #{status}")
      {:error, kind, message} -> {:error, kind, Failure.added(message, made(name))}
      {:error, kind, message, :sent} -> {:error, kind, Failure.added(message, made(name))}
    end
  end

  # By the time GitHub sends the code back, it has made the app.
  defp made(name),
    do:
      " GitHub made the GitHub App #{name}, and EHOS does not use it. Delete it on GitHub, " <>
        "under Settings, Developer settings, GitHub Apps. ehosctl changed nothing."

  defp app(%{"client_id" => id, "client_secret" => secret} = body)
       when is_binary(secret) and secret != "" do
    owner = get_in(body, ["owner", "login"])

    with true <- EhosPlatform.Install.github_client_id?(id),
         true <- Output.printable?(secret) and byte_size(secret) <= 200,
         true <- https?(body["html_url"]) and is_binary(body["name"]),
         true <- is_binary(owner) and GitHubApp.owner?(owner) do
      {:ok,
       %{
         "name" => body["name"],
         "html_url" => body["html_url"],
         "owner" => owner,
         "client_id" => id,
         "client_secret" => secret
       }}
    else
      false -> not_converted("answered with an app ehosctl cannot read")
    end
  end

  defp app(_body), do: not_converted("answered without the app's client id and secret")

  defp https?(url) when is_binary(url),
    do: String.starts_with?(url, "https://github.com/") and Output.printable?(url)

  defp https?(_url), do: false

  # The organization named must own the app: a code for an app of the same name that someone else
  # made would otherwise pass.
  defp owned(app, nil), do: {:ok, app}

  defp owned(%{"owner" => login} = app, owner) do
    if String.downcase(login) == String.downcase(owner),
      do: {:ok, app},
      else:
        {:error, :failed,
         "GitHub gave ehosctl the app #{app["name"]} of the GitHub account #{login}, not of " <>
           "#{owner}, so ehosctl does not use it. Delete it on GitHub: #{app["html_url"]}. " <>
           "ehosctl changed nothing."}
  end

  defp other_app(name),
    do:
      {:error, :failed,
       "GitHub gave ehosctl an app that is not named #{name}, so ehosctl does not use it. If " <>
         "you renamed the app on GitHub, delete it there, under Settings, Developer settings, " <>
         "GitHub Apps, and run the command again without a change to the name. ehosctl " <>
         "changed nothing."}

  defp not_converted(why),
    do:
      {:error, :failed,
       "GitHub #{why} when ehosctl asked for the new app's client id and secret. GitHub " <>
         "made the app: delete it on GitHub, under Settings, Developer settings, GitHub " <>
         "Apps. ehosctl changed nothing."}
end
