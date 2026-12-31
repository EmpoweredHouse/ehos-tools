defmodule Ehosctl.SignInLink do
  @moduledoc """
  What `ehosctl local invite` and `ehosctl server invite` say of the one-time sign-in link that
  EHOS prints. It is a module of its own, which depends on nothing, so that `Ehosctl.Server`,
  which governed commands reach, does not reach the cluster on this computer through
  `Ehosctl.Local.Invite`.
  """

  # eh-os D-89, as D-257 amends it: a terminal's sign-in counts only a password or a passkey used
  # for it, and the link, a sign-in of its own, sets neither.
  @sets_none "The link sets no password. `ehosctl login` asks for a password."

  @doc """
  What to do about the password that the link does not set. `:you` says it to whoever runs the
  command and opens the link, and ends without a full stop, for the caller to end the sentence.
  `:person` says it to an operator who gives the link to another person, as a whole sentence. The
  console asks for a sign-in of the last 10 minutes before it sets a password.
  """
  @spec no_password(:you | :person) :: String.t()
  def no_password(:you),
    do: @sets_none <> " Set one in your account in EHOS within 10 minutes after you open the link"

  def no_password(:person),
    do:
      @sets_none <>
        " Tell the person to set one in their account in EHOS within 10 minutes after they open " <>
        "the link."
end
