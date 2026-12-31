defmodule Ehosctl.Local.Group do
  @moduledoc """
  `ehosctl local`: a released EHOS on this computer, in a k3d cluster of its own, `ehos-local`,
  which a person starts, opens, prepares, stops, upgrades and removes with its subcommands
  (eh-os D-268). Each subcommand is a command of its own (`c:Ehosctl.Command.mounted/0`), with
  its own plane: `setup` is governed, the others are on the platform plane.

  This module only lists them, so `Ehosctl.CommandTest` looks at each subcommand and not at this
  file, as D-268 asks of a group that holds commands of two planes. What the platform's
  subcommands share is `Ehosctl.Local`.
  """

  @behaviour Ehosctl.Command

  @impl Ehosctl.Command
  def name, do: :local

  @impl Ehosctl.Command
  def plane, do: :platform

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Run a released EHOS on this computer, in Docker."

  @impl Ehosctl.Command
  def spec,
    do: [
      about:
        "Run a released EHOS on this computer, in a k3d cluster of its own, ehos-local, in " <>
          "Docker. It is the installation local, at https://ehos.localhost, which only this " <>
          "computer reaches. A command reaches it only when --installation local, " <>
          "EHOSCTL_INSTALLATION or the link of a project names it: it is never the current " <>
          "installation. Real data belongs on a server.",
      subcommands: []
    ]

  @impl Ehosctl.Command
  def mounted,
    do: [
      Ehosctl.Local.Up,
      Ehosctl.Local.Invite,
      Ehosctl.Local.Setup,
      Ehosctl.Local.Push,
      Ehosctl.Local.Status,
      Ehosctl.Local.Stop,
      Ehosctl.Local.Start,
      Ehosctl.Local.Upgrade,
      Ehosctl.Local.Down
    ]

  # `ehosctl local` alone prints its help (`Ehosctl.CLI`): it has subcommands and does not run
  # bare.
  @impl Ehosctl.Command
  def call(_path, _parsed, _opts),
    do: {:error, :invalid, "Name a subcommand of `ehosctl local`, such as up."}
end
