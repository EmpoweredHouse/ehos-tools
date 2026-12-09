defmodule Ehosctl.InstallationLine do
  @moduledoc """
  The line a command prints on stderr before it acts: the installation, and where it came from
  (T-52). A person who works with several installations reads which one before the command
  changes anything. It is printed only at a terminal, and not under `--json` or in CI, so no output
  a script reads changes.
  """

  @typedoc """
  Where the installation came from: `--installation`, `EHOSCTL_INSTALLATION`, `EHOSCTL_URL`, the
  current installation, the only server on this computer, or none of them (`trial`).
  """
  @type from :: :flag | :env | :url | :current | :only | :default

  @doc """
  The line for the installation `name`, at `url` when it has one.

      iex> Ehosctl.InstallationLine.text("staging", "https://ehos.example.com", :current)
      "Installation: staging (https://ehos.example.com), the current installation"

      iex> Ehosctl.InstallationLine.text("acme", nil, :only)
      "Installation: acme, the only server on this computer"

  An address `EHOSCTL_URL` gives has no name of its own: the variable is not one.

      iex> Ehosctl.InstallationLine.text("EHOSCTL_URL", "https://ehos.ci.example", :url)
      "Installation: https://ehos.ci.example, from EHOSCTL_URL"
  """
  @spec text(String.t(), String.t() | nil, from()) :: String.t()
  def text(_name, url, :url), do: "Installation: #{url}, from EHOSCTL_URL"
  def text(name, nil, from), do: "Installation: #{name}, #{said(from)}"
  def text(name, url, from), do: "Installation: #{name} (#{url}), #{said(from)}"

  @doc """
  Prints `text/3`'s line on stderr when a person reads it: unless `json?`, `CI` is set, or stderr
  is not a terminal.
  """
  @spec say(String.t(), String.t() | nil, from(), boolean()) :: :ok
  def say(name, url, from, json?) do
    if not json? and (Ehosctl.SystemEnv.current().all()["CI"] || "") == "" and
         Ehosctl.Terminal.current().error_terminal?(),
       do: IO.puts(:stderr, text(name, url, from)),
       else: :ok
  end

  defp said(:flag), do: "from --installation"
  defp said(:env), do: "from EHOSCTL_INSTALLATION"
  defp said(:current), do: "the current installation"
  defp said(:only), do: "the only server on this computer"
  defp said(:default), do: "no installation is named or current"
end
