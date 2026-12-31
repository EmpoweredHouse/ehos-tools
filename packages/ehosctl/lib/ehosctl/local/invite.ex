defmodule Ehosctl.Local.Invite do
  @moduledoc """
  `ehosctl local invite EMAIL`: prints a link that signs the person in to the EHOS on this
  computer once, within 15 minutes (eh-os D-35). When nobody is the platform's administrator
  yet, EHOS makes that person the administrator. `ehosctl local up` invites the same way.

  The link is a password: whoever opens it first is that person (eh-os D-268). So it is printed
  only where the command's output is a terminal. Elsewhere, as in a script or under an AI agent,
  the command prints no link and says why: the person runs it in a terminal of their own. This
  guards against an accident, not against a program that opens a terminal of its own.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Failure
  alias Ehosctl.Local
  alias Ehosctl.Output
  alias EhosPlatform.Install

  @impl Ehosctl.Command
  def name, do: :invite

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Print a link that signs a person in to the EHOS on this computer."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Print a link that signs the person EMAIL in to the EHOS on this computer once, within " <>
          "15 minutes. If nobody is the administrator yet, that person becomes the " <>
          "administrator. Whoever opens the link first is that person, so it is printed only " <>
          "in a terminal.",
      args: [
        email: [
          value_name: "EMAIL",
          help: "The email address of the person to sign in.",
          required: true
        ]
      ]
    ]

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    with {:ok, email} <- email(parsed.args.email),
         :ok <- at_terminal(),
         {:ok, text} <- invited(email, opts) do
      {:ok, %{text: text, json: nil}}
    end
  end

  @doc "`email` once EHOS would take it (`EhosPlatform.Install.email/1`), or the refusal."
  @spec email(String.t()) :: {:ok, String.t()} | {:error, :invalid, String.t()}
  def email(email) do
    case Install.email(email) do
      {:ok, email} -> {:ok, email}
      {:error, message} -> {:error, :invalid, message <> "."}
    end
  end

  @doc "Whether the link may be printed: the command's output is a terminal."
  @spec terminal?() :: boolean()
  def terminal?, do: Ehosctl.Terminal.current().output_terminal?()

  @doc """
  The command a person runs in a terminal of their own for the link, for a run that prints none.

      iex> Ehosctl.Local.Invite.command("ada@example.com")
      "ehosctl local invite ada@example.com"
  """
  @spec command(String.t() | nil) :: String.t()
  def command(nil), do: "ehosctl local invite EMAIL"
  def command(email), do: "ehosctl local invite #{EhosPlatform.Shell.word(email)}"

  @doc """
  Invites `email` on the EHOS on this computer, and returns the outcome with the link, after the
  warning that the link is a password is printed on stderr. `opts` as the commands'.
  """
  @spec invited(String.t(), keyword()) ::
          {:ok, Output.text()} | {:error, :failed, Failure.message()}
  def invited(email, opts) do
    invite =
      opts
      |> Local.platform_options()
      |> Keyword.take([:name, :home, :runner, :server_command, :name_option, :name_in_commands])
      |> Keyword.put(:email, email)

    case Local.install(opts).invite(invite) do
      {:ok, said} -> {:ok, text(said, email)}
      {:error, message} -> {:error, :failed, Ehosctl.PlatformReport.failure(message)}
    end
  end

  @link_sets_none "The link sets no password. `ehosctl login` asks for a password."

  @doc """
  What to do about the password that a sign-in link does not set. `:you` says it to whoever runs
  the command and opens the link, and ends without a full stop, for the caller to end the
  sentence. `:person` says it to an operator who gives the link to another person (`ehosctl
  server invite`), as a whole sentence. The console asks for a sign-in of the last 10 minutes
  before it sets a password.
  """
  @spec no_password(:you | :person) :: String.t()
  def no_password(:you),
    do:
      @link_sets_none <>
        " Set one in your account in EHOS within 10 minutes after you open the link"

  def no_password(:person),
    do:
      @link_sets_none <>
        " Tell the person to set one in their account in EHOS within 10 minutes after they open " <>
        "the link."

  defp text(%{invited: invited, link: link} = said, email) do
    Output.warn(
      EhosPlatform.Secret.weight(:invitation_link),
      "Whoever opens it first signs in as that person, and as the administrator while there " <>
        "is no other. Open it at once in your own browser, and give it to nobody. A new link " <>
        "does not end it."
    )

    with {head, explanation} <- said[:interrupted], do: Output.warn(head, explanation)

    Output.lines(
      [Output.outcome(:done, invited), "", "    " <> link] ++
        if(said[:administrator], do: ["", said[:administrator]], else: []) ++
        [
          "",
          # eh-os D-89, as D-257 amends it: a terminal's sign-in counts only a password or a
          # passkey used for it, and the link, a sign-in of its own, sets neither.
          Output.commands(
            Output.mentioned(
              [
                no_password(:you) <> ", or run ",
                {:command, command(email)},
                " again for a new link. Then sign in with:"
              ],
              no_password(:you) <>
                ", or run `#{command(nil)}` again, with the address, for a new link. Then sign " <>
                "in with:"
            ),
            ["ehosctl login #{Ehosctl.Config.local_url()}"]
          )
        ]
    )
  end

  defp at_terminal do
    if terminal?(),
      do: :ok,
      else:
        {:error, :invalid,
         Failure.new("ehosctl printed no link: its output is not a terminal.",
           reason:
             "The link signs in whoever opens it first, so ehosctl prints it only in a terminal, " <>
               "not to a program or a file.",
           advice: "Run the command in a terminal of your own."
         )}
  end
end
