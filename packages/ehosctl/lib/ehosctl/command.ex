defmodule Ehosctl.Command do
  @moduledoc """
  What every `ehosctl` command declares: its place in the command line, its plane, its group and
  summary in `ehosctl --help`, and the function that runs it.

  The plane is the one eh-os D-87 gives every command, and `Ehosctl.CLI` prints it in the
  command's help:

    * `:governed` acts as a person EHOS knows, through EHOS's API, with only what
      `ehosctl login` obtained; EHOS decides and records every call.
    * `:platform` acts with an account EHOS does not issue: a cloud provider's, an SSH key,
      a kubeconfig. It never reads or writes an application's data.
    * `:local` needs neither: it works on this machine alone, as `init` does.
  """

  @type plane :: :governed | :platform | :local

  @typedoc "Where `ehosctl --help` lists the command: under what a person does with it."
  @type group :: :start | :sign_in | :applications | :access | :installation

  @typedoc """
  What a command returns: an exit code it has already reported on, or a result for
  `Ehosctl.Output` to print, or an error of a kind with a stable exit code, and, for a refusal of
  EHOS's, what `--json` prints beside it (`Ehosctl.Output.error/4`).
  """
  @type result ::
          non_neg_integer()
          | {:ok, Ehosctl.Output.t()}
          | {:error, Ehosctl.Output.kind(), Ehosctl.Failure.message()}
          | {:error, Ehosctl.Output.kind(), Ehosctl.Failure.message(), Ehosctl.Output.refusal()}

  @doc "The command's name on the command line, as an atom: `:init` for `ehosctl init`."
  @callback name() :: atom()

  @doc """
  The command's declaration for Optimus (T-06): `about`, `args`, `flags`, `options` and
  `subcommands`, without the name.
  """
  @callback spec() :: keyword()

  @doc "The plane the command belongs to (eh-os D-87)."
  @callback plane() :: plane()

  @doc "The group that `ehosctl --help` lists the command under."
  @callback group() :: group()

  @doc """
  One sentence that `ehosctl --help` prints beside the command's name. The detail is in the
  `about` of `spec/0`, which `ehosctl help <command>` prints.
  """
  @callback summary() :: String.t()

  @doc """
  Runs the command. `path` names the subcommand under this command (`[]` for the command
  itself), `parsed` is what Optimus read, and `opts` are what tests inject.
  """
  @callback call(path :: [atom()], parsed :: Optimus.ParseResult.t(), opts :: keyword()) ::
              result()

  @doc """
  Whether the command chooses its installation itself, as `ehosctl login` does from its URL. A
  governed command that does not is handed the one `--installation`, `EHOSCTL_INSTALLATION` or
  the current one names, and does not run without one (T-07). Optional; `false` when not defined.
  """
  @callback chooses_installation?() :: boolean()

  @doc """
  Whether the command runs with no subcommand although it has some, as `ehosctl apps` lists the
  applications and `ehosctl apps register` registers one. A command with subcommands that does not
  prints its help instead. Optional; `false` when not defined.
  """
  @callback runs_bare?() :: boolean()

  @doc """
  Commands of their own that run as subcommands of this one, each on its own plane, as
  `ehosctl resources add-database` runs on the platform plane under the governed
  `ehosctl resources`. Each implements this behaviour, and its `c:name/0` is the subcommand's
  name. Optional; none when not defined.
  """
  @callback mounted() :: [module()]

  @doc """
  Whether the subcommand `path` takes the application of the directory it runs in when its
  `--app` is left out (T-56): the application the manifest `ehosctl verify` wrote names
  (`Ehosctl.Here`). Its `--app` is then not `required` in `c:spec/0`, and the command is refused
  when no application is known. Only an `--app` that a command cannot run without takes one: an
  optional `--app` keeps its meaning when it is left out. Optional; `false` when not defined.
  """
  @callback takes_project_app?(path :: [atom()]) :: boolean()

  @doc """
  The one installation a governed command talks to, whatever `--installation`,
  `EHOSCTL_INSTALLATION`, the link of the project or the current installation name, as
  `ehosctl local setup` talks to `local` alone (eh-os D-268). Such a command takes no
  `--installation`. Optional; a governed command that does not define it is handed the one those
  name.
  """
  @callback only_installation() :: String.t()

  @optional_callbacks chooses_installation?: 0,
                      runs_bare?: 0,
                      mounted: 0,
                      takes_project_app?: 1,
                      only_installation: 0

  @doc "The planes a command can belong to."
  @spec planes() :: [plane()]
  def planes, do: [:governed, :platform, :local]

  @doc "The groups, in the order `ehosctl --help` lists them, each with its heading."
  @spec groups() :: [{group(), String.t()}]
  def groups,
    do: [
      start: "START",
      sign_in: "SIGN IN",
      applications: "APPLICATIONS",
      access: "PEOPLE AND ACCESS",
      installation: "INSTALLATION"
    ]
end
