defmodule Ehosctl.InstallationLine do
  @moduledoc """
  The line a command prints on stderr before it acts: the installation, and where it came from
  (T-52), and, in a repository, the application and whether the repository is linked to an
  installation (T-56). A person who works with several installations reads which one before the
  command changes anything. It is printed only at a terminal, and not under `--json` or in CI, so
  no output a script reads changes.
  """

  @typedoc """
  Where the installation came from: `--installation`, `EHOSCTL_INSTALLATION`, `EHOSCTL_URL`, the
  link of the repository the command runs in, the current installation, the only server on this
  computer, none of them (`trial`), or the command itself, which talks to one installation alone
  (`c:Ehosctl.Command.only_installation/0`).
  """
  @type from :: :flag | :env | :url | :project | :current | :only | :default | :command

  @doc """
  The line for the installation `name`, at `url` when it has one, run `here`.

      iex> Ehosctl.InstallationLine.text("staging", "https://ehos.example.com", :current)
      "Installation: staging (https://ehos.example.com), the current installation"

      iex> Ehosctl.InstallationLine.text("acme", nil, :only)
      "Installation: acme, the only server on this computer"

  An address `EHOSCTL_URL` gives has no name of its own: the variable is not one.

      iex> Ehosctl.InstallationLine.text("EHOSCTL_URL", "https://ehos.ci.example", :url)
      "Installation: https://ehos.ci.example, from EHOSCTL_URL"

  In a repository, the line names the application, and says on a line of its own when the
  repository has no link, that is when the installation is the current one, the only server or
  `trial`:

      iex> Ehosctl.InstallationLine.text("office", "https://ehos.example.com", :project, %{project: "github.com/acme/shop", application: "shop"})
      "Installation: office (https://ehos.example.com), from this project, for the application shop"

      iex> Ehosctl.InstallationLine.text("staging", "https://ehos.example.com", :current, %{project: "github.com/acme/shop", application: nil})
      "Installation: staging (https://ehos.example.com), the current installation\\nThis project has no link to an installation; `ehosctl link` makes one."
  """
  @spec text(String.t(), String.t() | nil, from(), Ehosctl.Here.t()) :: String.t()
  def text(name, url, from, here \\ Ehosctl.Here.nowhere()),
    do: installation(name, url, from) <> application(here) <> unlinked(from, here)

  defp installation(_name, url, :url), do: "Installation: #{url}, from EHOSCTL_URL"
  defp installation(name, nil, from), do: "Installation: #{name}, #{said(from)}"
  defp installation(name, url, from), do: "Installation: #{name} (#{url}), #{said(from)}"

  defp application(%{application: application}) when is_binary(application),
    do: ", for the application #{application}"

  defp application(_here), do: ""

  # The link is read before these three, so the repository has none.
  defp unlinked(from, %{project: project})
       when is_binary(project) and from in [:current, :only, :default],
       do:
         "\n" <>
           Ehosctl.Output.mentioned([
             "This project has no link to an installation; ",
             {:command, "ehosctl link"},
             " makes one."
           ])

  defp unlinked(_from, _here), do: ""

  @doc """
  Prints `text/4`'s line on stderr when a person reads it: unless `json?`, `CI` is set, or stderr
  is not a terminal. An empty line follows it, so that it reads as a heading over what the
  command prints, not as its first line.
  """
  @spec say(String.t(), String.t() | nil, from(), boolean(), Ehosctl.Here.t()) :: :ok
  def say(name, url, from, json?, here \\ Ehosctl.Here.nowhere()) do
    if not json? and (Ehosctl.SystemEnv.current().all()["CI"] || "") == "" and
         Ehosctl.Terminal.current().error_terminal?(),
       do: Ehosctl.Output.aside([text(name, url, from, here), "\n"]),
       else: :ok
  end

  defp said(:flag), do: "from --installation"
  defp said(:env), do: "from EHOSCTL_INSTALLATION"
  defp said(:project), do: "from this project"
  defp said(:current), do: "the current installation"
  defp said(:only), do: "the only server on this computer"
  defp said(:default), do: "no installation is named or current"
  defp said(:command), do: "the only one this command talks to"
end
