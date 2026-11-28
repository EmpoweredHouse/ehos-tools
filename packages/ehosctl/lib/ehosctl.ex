defmodule Ehosctl do
  @moduledoc """
  The terminal's way into EHOS.

  Its first command, `ehosctl init`, needs no EHOS at all: it creates an application
  from the template. The commands that talk to EHOS (`login`, `verify`, calling a
  declared command) follow as EHOS grows the API they go through.
  """

  # The commit this build is made from, and whether it is a release's (`Ehosctl.Build`).
  @commit Ehosctl.Build.commit()
  @release Ehosctl.Build.release?()

  @doc false
  # Asked by Mix before a compile: a checkout that moved to another commit, or a release's build
  # after another, recompiles this module, so an incremental build does not keep what it was first
  # compiled with. Never fails.
  def __mix_recompile__? do
    Ehosctl.Build.commit() != @commit or Ehosctl.Build.release?() != @release
  rescue
    _error -> false
  end

  @doc "The version this binary was built as."
  @spec version() :: String.t()
  def version, do: Application.spec(:ehosctl, :vsn) |> to_string()

  @doc """
  The commit this binary was built from, 40 hexadecimal digits, or `nil` when the build was not
  told it and had no git checkout to ask.
  """
  @spec commit() :: String.t() | nil
  # Through `Ehosctl.Build.sha/1` again, so the compiler does not take this build's commit for the
  # only one there is.
  def commit, do: Ehosctl.Build.sha(@commit)

  @doc """
  Whether this binary is a release's build, the one its version's tag publishes. A build from a
  checkout has a released version too, since `main` keeps the last one (eh-os D-205).
  """
  @spec release?() :: boolean()
  # Through `Ehosctl.Build.release?/1`, so the compiler does not take this build's for the only
  # answer there is.
  def release?, do: Ehosctl.Build.release?(%{"EHOSCTL_RELEASE" => to_string(@release)})

  @doc """
  The command that installs `version` of `ehosctl` and makes it the one that runs. It names the
  version: `mise upgrade` does not know the tool as `ehosctl`, and neither it nor `mise use`
  without a version sees a release younger than mise's `minimum_release_age`. The version it
  writes into mise's global config is moved by the next such command.

      iex> Ehosctl.upgrade_command("0.4.0")
      "mise use -g github:EmpoweredHouse/ehos-tools@0.4.0"
  """
  @spec upgrade_command(String.t()) :: String.t()
  def upgrade_command(version), do: "mise use -g github:EmpoweredHouse/ehos-tools@#{version}"
end
