defmodule Ehosctl.Whoami do
  @moduledoc """
  `ehosctl whoami`: who is signed in to the installation, and until when (eh-os D-89).

  It says what `ehosctl login` kept, and asks EHOS nothing: the person is the ID token's `email`,
  else its `sub`, and the sign-in lasts until the earlier of its seven days and three days after
  its last renewal (`Ehosctl.Credentials.until/2`). EHOS may end it sooner, which the next
  renewal finds.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Credentials
  alias Ehosctl.Output

  @impl Ehosctl.Command
  def name, do: :whoami

  @impl Ehosctl.Command
  def plane, do: :governed

  @impl Ehosctl.Command
  def group, do: :sign_in

  @impl Ehosctl.Command
  def summary, do: "Show who you are signed in as, and until when."

  @impl Ehosctl.Command
  def spec,
    do: [about: "Show who you are signed in as, and until when.", flags: Output.json_flag()]

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], _parsed, opts) do
    {name, installation} = Keyword.fetch!(opts, :installation)
    url = installation["url"]

    with {:ok, sign_in} <- Credentials.signed_in({name, installation}),
         {:ok, session} <- Credentials.session(name, url, opts) do
      until = Credentials.until(sign_in, session)

      if DateTime.after?(until, Ehosctl.Clock.current().now()) do
        person = sign_in["email"] || sign_in["subject"]

        {:ok,
         %{
           text:
             Output.lines([
               Output.outcome(:done, "You are #{person}, signed in to #{name}."),
               Output.values([{"Address", url}, {"Until", Output.date(until)}])
             ]),
           json: %{
             installation: name,
             url: url,
             subject: sign_in["subject"],
             email: sign_in["email"],
             signed_in_at: sign_in["signed_in_at"],
             until: DateTime.to_iso8601(until)
           }
         }}
      else
        Credentials.expired(name)
      end
    end
  end
end
