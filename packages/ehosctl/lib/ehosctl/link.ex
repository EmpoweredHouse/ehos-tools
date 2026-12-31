defmodule Ehosctl.Link do
  @moduledoc """
  `ehosctl link [--installation NAME]` and `ehosctl link --show`: the installation the repository
  of the current directory is linked to (T-56). In a linked repository, every command uses that
  installation unless `--installation`, `EHOSCTL_INSTALLATION` or `EHOSCTL_URL` names another.

  The link is kept in `config.json` (`Ehosctl.Config`), under the repository's key
  (`Ehosctl.ProjectKey`), so every worktree and clone of the repository shares it. It reads and
  writes `Ehosctl.Config` and nothing else, so it is on the local plane. `ehosctl unlink`
  removes the link (`Ehosctl.Unlink`).
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Config
  alias Ehosctl.Failure
  alias Ehosctl.Output

  @impl Ehosctl.Command
  def name, do: :link

  @impl Ehosctl.Command
  def plane, do: :local

  @impl Ehosctl.Command
  def group, do: :sign_in

  @impl Ehosctl.Command
  def summary, do: "Link this project to an installation, or show its link."

  @impl Ehosctl.Command
  def spec do
    [
      about:
        "Link the project of this directory to an installation. Each command in the project " <>
          "then uses that installation, unless you name another with --installation or " <>
          "EHOSCTL_INSTALLATION. Every worktree and clone of the repository has the link.",
      options: [
        installation: [
          long: "--installation",
          value_name: "NAME",
          help: "The installation to link the project to. By default, the current installation."
        ]
      ],
      flags:
        [show: [long: "--show", help: "Show the link of this project, and change nothing."]] ++
          Output.json_flag()
    ]
  end

  @doc """
  Links the repository `Ehosctl.Here` reads to the installation `--installation` names, else the
  current one, in the configuration in `opts[:config_dir]`, through `Ehosctl.Config.update/2`; or,
  with `--show`, says the link, the current installation and the application, and changes nothing.
  """
  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([], parsed, opts) do
    dir = Keyword.get_lazy(opts, :config_dir, &Config.dir/0)
    here = Ehosctl.Here.current().here()

    with {:ok, project} <- project(here) do
      run(parsed.flags[:show] == true, parsed.options[:installation], project, here, dir)
    end
  end

  defp run(true, nil, project, here, dir) do
    with {:ok, config} <- Config.read(dir), do: {:ok, shown(config, project, here)}
  end

  defp run(true, _name, _project, _here, _dir),
    do:
      {:error, :invalid,
       "--show changes nothing, so it takes no --installation. Give one of them."}

  defp run(false, flag, project, _here, dir) do
    with {:ok, config} <- Config.read(dir),
         # Refused before the lock, so it leaves no directory behind; chosen again under it, where
         # another command may have made another installation current or removed this one.
         {:ok, name} <- chosen(config, flag),
         :ok <- Config.known(config, name),
         {:ok, _read, written} <- Config.update(dir, &link(&1, project, flag)) do
      name = Config.linked(written, project)

      {:ok,
       %{
         text:
           Output.outcome(
             :done,
             "The project #{project} is linked to the installation #{name}.",
             "Each command in this project uses #{name}, unless you name another installation."
           ),
         json: %{project: project, installation: name}
       }}
    end
  end

  @doc """
  The key of the repository in `here`, or the refusal a command that needs a repository gives
  outside one.
  """
  @spec project(Ehosctl.Here.t()) :: {:ok, String.t()} | Config.error()
  def project(%{project: project}) when is_binary(project), do: {:ok, project}

  def project(_here) do
    {:error, :invalid,
     Failure.new(
       "This directory is not in a git repository that ehosctl can link. ehosctl links a " <>
         "project by its repository, and cannot link one whose path has a control character.",
       advice: "Run the command in the directory of the project."
     )}
  end

  defp link(config, project, flag) do
    with {:ok, name} <- chosen(config, flag), do: Config.link(config, project, name)
  end

  defp chosen(_config, name) when is_binary(name), do: {:ok, name}
  defp chosen(config, nil), do: config |> Config.current_name() |> current_chosen()

  defp current_chosen(current) when is_binary(current), do: {:ok, current}

  defp current_chosen(nil) do
    {:error, :invalid,
     Failure.new("No installation is named or current.",
       advice: "Name the installation to link this project to:",
       to_do: ["ehosctl link --installation NAME"]
     )}
  end

  defp shown(config, project, here) do
    linked = Config.linked(config, project)

    installation =
      if linked,
        do: "#{linked}, linked",
        else: "none linked. Commands here use the current installation#{current(config)}."

    application =
      here.application ||
        Output.mentioned([
          "not known. ehosctl knows it after ",
          {:command, "ehosctl verify"},
          " ran in the application's directory."
        ])

    %{
      text:
        Output.fields([
          [{"Project", project}, {"Installation", installation}, {"Application", application}]
        ]),
      json: %{project: project, installation: linked, application: here.application}
    }
  end

  defp current(config), do: config |> Config.current_name() |> current_said()

  defp current_said(nil), do: ", and no installation is current"
  defp current_said(current), do: ", #{current}"
end
