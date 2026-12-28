defmodule EhosPlatform.Registry do
  @moduledoc """
  Whether GHCR lets anyone pull a package, as a way out (T-20): an install with no token asks it
  before it changes anything (`EhosPlatform.Install.server/1`), and a test says what GHCR answers.
  A caller names an implementation in `opts[:registry]`, and `EhosPlatform.RegistryImpl`, which
  asks GHCR over HTTPS, is the default.
  """

  @doc """
  Asks whether `repository`, such as `ghcr.io/empoweredhouse/ehos`, can be pulled with no
  credential: `:ok`; `:refused` when GHCR refuses, for a package that is private or does not
  exist, which GHCR does not tell apart; or `{:error, reason}`, a sentence, when GHCR gave no
  answer to that.
  """
  @callback anonymous_pull(repository :: String.t()) :: :ok | :refused | {:error, String.t()}
end

defmodule EhosPlatform.RegistryImpl do
  @moduledoc """
  The `EhosPlatform.Registry` that asks GHCR, with Req, for the token that a client with no
  credential pulls with. GHCR gives one for a public package alone. The token is not read.
  """

  @behaviour EhosPlatform.Registry

  @impl true
  def anonymous_pull("ghcr.io/" <> path) do
    with {:ok, _apps} <- Application.ensure_all_started(:req),
         {:ok, %Req.Response{status: 200}} <-
           Req.get("https://ghcr.io/token",
             params: [service: "ghcr.io", scope: "repository:#{path}:pull"],
             # The status is the answer: the body, which holds the token, is not read.
             into: fn {:data, _data}, answer -> {:halt, answer} end,
             redirect: false,
             retry: false,
             connect_options: [timeout: 10_000],
             receive_timeout: 15_000
           ) do
      :ok
    else
      {:ok, %Req.Response{status: status}} when status in [401, 403, 404] -> :refused
      {:ok, %Req.Response{status: status}} -> {:error, "GHCR answered #{status}"}
      {:error, %{__exception__: true} = error} -> {:error, Exception.message(error)}
      {:error, reason} -> {:error, inspect(reason)}
    end
  end
end
