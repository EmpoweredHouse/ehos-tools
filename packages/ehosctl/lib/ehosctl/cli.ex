defmodule Ehosctl.CLI do
  @moduledoc """
  Reads the command line, runs one command and returns the exit code.

  The command line is declared once, with Optimus (T-06): each command in `commands/0`
  gives its own declaration, and a command's help, usage and parse errors follow from it. What
  Optimus does not know is kept here: the top-level help, which lists each command's summary
  under its group, the plane each command prints in its help (eh-os D-87), `--json`, and the
  exit code of each kind of error (`Ehosctl.Output`).

  Returning the code rather than halting keeps every command testable: only
  `Ehosctl.Application` halts the VM, and only inside the binary.
  """

  alias Ehosctl.Config
  alias Ehosctl.Output

  # In the order `ehosctl --help` lists them within their group: what a person does first, first.
  @commands [
    Ehosctl.Init,
    Ehosctl.Verify,
    Ehosctl.Login,
    Ehosctl.Logout,
    Ehosctl.Whoami,
    Ehosctl.Terminals,
    Ehosctl.Assistants,
    Ehosctl.Installations,
    Ehosctl.Link,
    Ehosctl.Unlink,
    Ehosctl.Credential,
    Ehosctl.Apps,
    Ehosctl.Builds,
    Ehosctl.Deploy,
    Ehosctl.Promotions,
    Ehosctl.Promote,
    Ehosctl.Approve,
    Ehosctl.Refuse,
    Ehosctl.Call,
    Ehosctl.Logs,
    Ehosctl.Secrets,
    Ehosctl.Db,
    Ehosctl.Domains,
    Ehosctl.Mail,
    Ehosctl.Services,
    Ehosctl.Env,
    Ehosctl.Resources,
    Ehosctl.Landscape,
    Ehosctl.Graph,
    Ehosctl.People,
    Ehosctl.Agents,
    Ehosctl.Roles,
    Ehosctl.RoleBindings,
    Ehosctl.AssistantClients,
    Ehosctl.EiRecipients,
    Ehosctl.Trusts,
    Ehosctl.GitHubAccounts,
    Ehosctl.Audit,
    Ehosctl.Activity,
    Ehosctl.Status,
    Ehosctl.Versions,
    Ehosctl.License,
    Ehosctl.SecondFactor,
    Ehosctl.Changelog,
    Ehosctl.Doctor,
    Ehosctl.Local.Group,
    Ehosctl.Server,
    Ehosctl.Install,
    Ehosctl.Upgrade
  ]

  # Optimus's own default runs `tput cols`, which needs a terminal and a `tput`; help is
  # read on a terminal, and :io.columns/0 asks the one we write to.
  @default_width 80

  # The column the summaries start at in `ehosctl --help`, after `role-bindings`. A longer name,
  # `assistant-clients`, takes two spaces after it instead: a wider column would push other
  # summaries past 80 characters.
  @name_width 16

  @doc "Every command, as the modules that implement `Ehosctl.Command`."
  @spec commands() :: [module()]
  def commands, do: @commands

  @doc """
  Every command and every command mounted under one as a subcommand
  (`c:Ehosctl.Command.mounted/0`), at any depth, each a module that implements `Ehosctl.Command`.
  """
  @spec every_command([module()]) :: [module()]
  def every_command(commands \\ @commands),
    do: Enum.flat_map(commands, &[&1 | every_command(mounted(&1))])

  defp mounted(command) do
    Code.ensure_loaded!(command)
    if function_exported?(command, :mounted, 0), do: command.mounted(), else: []
  end

  # The command that runs `path` under `command`: a mounted one, with the rest of the path under
  # it, or `command` itself.
  defp resolved(command, [sub | rest] = path) do
    case Enum.find(mounted(command), &(&1.name() == sub)) do
      nil -> {command, path}
      mounted -> resolved(mounted, rest)
    end
  end

  defp resolved(command, []), do: {command, []}

  @doc """
  Runs the command `argv` names and returns its exit code.

  `opts` are what tests inject: `:commands` replaces the command line's commands, and the
  rest is handed to the command (`:config_dir`, and what `Ehosctl.Init` takes). `:notice`, a
  keyword list of `Ehosctl.Notice`'s options over the command's, prints the update notice after
  a command; without it, as in the tests, none is printed. The binary passes it
  (`Ehosctl.Application`).
  """
  @spec main([String.t()], keyword()) :: non_neg_integer()
  def main(argv, opts \\ []) do
    {commands, opts} = Keyword.pop(opts, :commands, @commands)
    {notice, opts} = Keyword.pop(opts, :notice)
    optimus = optimus(commands)
    # Read before parsing, since a command line Optimus refuses has no parse result: an error
    # is JSON when `--json` was asked for as a flag, before any `--`.
    json? = "--json" in Enum.take_while(argv, &(&1 != "--"))

    case Optimus.parse(optimus, argv |> installation_last() |> normalize(optimus)) do
      {:ok, [name | path], parsed} ->
        run_or_help(optimus, commands, [name | path], parsed, opts, notice, json?)

      {:ok, _parsed} ->
        say(help(optimus, commands, []))

      :version ->
        say(version_text())

      :help ->
        say(help(optimus, commands, []))

      {:help, path} ->
        say(help(optimus, commands, path))

      {:error, errors} ->
        invalid(unknown_command(argv, optimus) || errors, "ehosctl --help", json?)

      {:error, path, errors} ->
        {_, [_ | names]} = Optimus.fetch_subcommand(optimus, path)
        invalid(errors, "ehosctl help #{Enum.join(names, " ")}", json?)
    end
  end

  defp run_or_help(optimus, commands, [name | path], parsed, opts, notice, json?) do
    # A command, or a group of subcommands within one (`apps sign-in`), named without the
    # subcommand to run prints its help; only a command may run bare.
    {group, _names} = Optimus.fetch_subcommand(optimus, [name | path])
    {command, under} = commands |> Enum.find(&(&1.name() == name)) |> resolved(path)

    if group.subcommands != [] and
         (under != [] or not optional?(command, :runs_bare?)) do
      say(help(optimus, commands, [name | path]))
    else
      {result, installation} = run(command, under, parsed, opts, json?)
      code = finish(result, json?)

      # After the command has printed, so the notice never comes before its output, and
      # whatever it does, the command's exit code is the one returned.
      if notice, do: notice(notice, command, installation, opts, json?, code)

      code
    end
  end

  # `installation` is the one the command was handed or chose (`run/5`), so the notice reads no
  # configuration again.
  defp notice(notice, command, installation, opts, json?, code) do
    context = %{
      command: command.name(),
      json?: json?,
      stopped?: code == Output.stopped(),
      installation: installation
    }

    opts = Config.trusting(opts, installation)
    Ehosctl.Notice.after_command(context, Keyword.merge(opts, notice))
  end

  # A governed command is handed the installation it talks to, and does not run without one
  # (T-07), unless it chooses one itself. Either way, its requests trust the CA kept for that
  # installation (T-14); `login`'s are its URL's, which it settles itself. Returns the command's
  # result, and the installation it was handed, for the notice.
  defp run(command, path, parsed, opts, json?) do
    opts = here_put(command, opts)

    if command.plane() == :governed and not chooses_installation?(command) do
      dir = Keyword.get_lazy(opts, :config_dir, &Config.dir/0)
      env = Ehosctl.SystemEnv.current().all()
      here = opts[:here]

      with {:ok, config} <- Config.read(dir),
           {:ok, {name, %{"url" => url}} = installation, from} <-
             selected(command, config, parsed, {env, here.project}),
           {:ok, parsed} <- project_app(command, path, parsed, here) do
        opts =
          opts
          |> Keyword.put(:installation, installation)
          |> Keyword.put(:application, application(parsed))
          |> Config.trusting(installation)

        # Before it runs, so a person at a terminal reads which installation, and why (T-52); in an
        # application's directory, the application it acts on, which `--app` can name (T-56).
        here = %{
          here
          | application: here.application && (application(parsed) || here.application)
        }

        Ehosctl.InstallationLine.say(name, url, from, json?, here)
        {command.call(path, parsed, opts), installation}
      else
        error -> {error, nil}
      end
    else
      # A platform command says its installation once it settles the name
      # (`Ehosctl.Server.installation/3`), unless under `--json`; one that chooses its own, here.
      opts = Keyword.put(opts, :json?, json?)
      chosen = chosen(command, parsed, opts)
      installation = chosen_installation(chosen)
      # The command acts on the installation the line named, or on none when none was chosen:
      # `Config.chosen/2` answers what was read here.
      opts = opts |> chosen_put(chosen) |> Config.trusting(installation)
      {command.call(path, parsed, opts), installation}
    end
  end

  # The repository and the application of the directory, read once for a command that talks to an
  # installation (T-56); `login` is given its installation's URL, and a local command none.
  defp here_put(command, opts) do
    if command.plane() != :local and command.name() != :login,
      do: Keyword.put_new_lazy(opts, :here, fn -> Ehosctl.Here.current().here() end),
      else: opts
  end

  # A required `--app` left out is the directory's application (T-56), for the subcommands whose
  # command says so; with none known, the command is refused as Optimus refused it before.
  defp project_app(command, path, %{options: %{app: nil}} = parsed, here) do
    cond do
      not optional_with(command, :takes_project_app?, [path]) -> {:ok, parsed}
      here.application -> {:ok, put_in(parsed.options.app, here.application)}
      true -> {:error, :invalid, no_app()}
    end
  end

  defp project_app(_command, _path, parsed, _here), do: {:ok, parsed}

  defp no_app do
    Ehosctl.Failure.new(
      "Name the application with --app. ehosctl knows the application of a directory only " <>
        Ehosctl.Output.mentioned(["after ", {:command, "ehosctl verify"}, " ran there."]),
      advice: "Give the application, or check it in its directory:",
      to_do: ["ehosctl verify"]
    )
  end

  # The application a command names, `deploy <application>`, `--app` or `--application`, which a
  # GitHub Actions job's exchange names as the trust it means (T-18); `nil` when it names none, as
  # `env show` does, whose exchange is then accepted only for a repository one application trusts.
  defp application(parsed) do
    case parsed.args[:application] || parsed.options[:app] || parsed.options[:application] do
      name when is_binary(name) and name != "" -> name
      _none -> nil
    end
  end

  defp chooses_installation?(command), do: optional?(command, :chooses_installation?)

  # The installation a governed command names as its only one (`c:Ehosctl.Command.only_installation/0`),
  # whatever else names one; else the one `--installation`, `EHOSCTL_INSTALLATION`, the project's
  # link or the current one names.
  defp selected(command, config, parsed, {env, project}) do
    if fixed_installation?(command) do
      with {:ok, installation, _flag} <- Config.selected(config, command.only_installation(), %{}),
           do: {:ok, installation, :command}
    else
      Config.selected(config, parsed.options[:installation], env, project)
    end
  end

  defp fixed_installation?(command) do
    Code.ensure_loaded!(command)
    function_exported?(command, :only_installation, 0)
  end

  # The installation a command that chooses its own talks to, as `verify` chooses it, said on
  # stderr before it runs: `{:ok, nil}` when none is named or current, and `:unread` for any other
  # command, for `login`, whose installation is its URL's, and when the configuration refuses, so
  # the command reads it and says why.
  defp chosen(command, parsed, opts) do
    with true <- command.plane() == :governed and chooses_installation?(command),
         false <- command.name() == :login,
         {:ok, chosen} <- Config.chosen_from(parsed.options[:installation], opts) do
      said(chosen, opts)
    else
      _unread -> :unread
    end
  end

  defp said(nil, _opts), do: {:ok, nil}

  # Before it runs, as for a governed command handed its installation (T-52).
  defp said({{name, %{"url" => url}} = installation, from}, opts) do
    Ehosctl.InstallationLine.say(name, url, from, opts[:json?] == true, opts[:here])
    {:ok, installation}
  end

  defp chosen_put(opts, {:ok, _installation_or_nil} = chosen),
    do: Keyword.put(opts, :chosen, chosen)

  defp chosen_put(opts, :unread), do: opts

  defp chosen_installation({:ok, installation}), do: installation
  defp chosen_installation(:unread), do: nil

  # An optional callback of `Ehosctl.Command`, `false` when the command does not define it.
  defp optional?(command, callback), do: optional_with(command, callback, [])

  defp optional_with(command, callback, args) do
    Code.ensure_loaded!(command)
    function_exported?(command, callback, length(args)) and apply(command, callback, args)
  end

  # `--installation NAME` moves after the subcommand's name: Optimus takes it only on the command
  # that runs, and stops looking for a subcommand at the first option, so
  # `ehosctl env --installation x list` was refused. It stays before `--`. Given more than once,
  # it is left where it is, so the line is refused rather than one name chosen silently.
  defp installation_last(argv) do
    {words, rest} = Enum.split_while(argv, &(&1 != "--"))

    case Enum.filter(Enum.with_index(words), fn {word, _index} -> installation?(word) end) do
      [{_word, index}] ->
        taken = if Enum.at(words, index) == "--installation", do: 2, else: 1
        {before, after_flag} = Enum.split(words, index)
        {flag, others} = Enum.split(after_flag, taken)
        # Before a closing `--help`, which `normalize/2` reads as the last word.
        {others, help} = help_last(others)
        before ++ others ++ flag ++ help ++ rest

      _none_or_more ->
        argv
    end
  end

  defp installation?(word),
    do: word == "--installation" or String.starts_with?(word, "--installation=")

  defp help_last(words) do
    case Enum.split(words, -1) do
      {others, [flag]} when flag in ["--help", "-h"] -> {others, [flag]}
      _ -> {words, []}
    end
  end

  # Optimus reads `--help` and `help <command>` only as the whole command line, so
  # `<command…> --help` and `-h`, as people type them, are turned into those first. Only the
  # leading words that name a command or subcommand are kept: `init shop --help` is the help of
  # `init`. After `--`, a `-h` is an argument like any other.
  defp normalize(argv, _optimus) when argv in [["-h"], ["help"]], do: ["--help"]

  defp normalize(argv, optimus) do
    case Enum.split(argv, -1) do
      {[_ | _] = words, [flag]} when flag in ["--help", "-h"] ->
        words = Enum.drop_while(words, &(&1 == "help"))
        path = command_path(optimus, words)

        cond do
          "--" in words -> argv
          words == [] -> ["--help"]
          # A word after the commands that names none of a command's subcommands: Optimus
          # says it is not one, rather than printing the help of the command before it.
          (next = unknown_after(optimus, words, path)) != nil -> ["help" | path ++ [next]]
          true -> ["help" | path]
        end

      _ ->
        argv
    end
  end

  # The word after `path` in `words`, when it is not a flag and `path` names no command, or a
  # command whose subcommands it is not one of.
  defp unknown_after(optimus, words, path) do
    case Enum.drop(words, length(path)) do
      [next | _] ->
        if not String.starts_with?(next, "-") and
             (path == [] or subcommands_at(optimus, path) != []),
           do: next

      [] ->
        nil
    end
  end

  defp subcommands_at(optimus, []), do: optimus.subcommands

  defp subcommands_at(optimus, [word | rest]) do
    optimus.subcommands |> Enum.find(&(&1.name == word)) |> subcommands_at(rest)
  end

  defp command_path(optimus, [word | rest]) do
    case Enum.find(optimus.subcommands, &(&1.name == word)) do
      nil -> []
      sub -> [word | command_path(sub, rest)]
    end
  end

  defp command_path(_optimus, []), do: []

  # At the top, Optimus reads a word it does not know as an argument nobody declared, or, after
  # `help`, as an invalid subcommand; a person typed it as a command.
  defp unknown_command(argv, optimus) do
    words = Enum.drop_while(argv, &(&1 == "help"))
    path = command_path(optimus, words)

    case unknown_after(optimus, words, path) do
      nil -> nil
      word -> ["#{inspect(Enum.join(path ++ [word], " "))} is not a command of ehosctl."]
    end
  end

  defp finish(code, _json?) when is_integer(code), do: code
  defp finish({:ok, output}, json?), do: Output.result(output, json?)
  defp finish({:error, kind, message}, json?), do: Output.error(kind, message, json?)

  defp finish({:error, kind, message, %{} = refusal}, json?),
    do: Output.error(kind, message, json?, refusal)

  defp invalid(errors, hint, json?) do
    message = Enum.join(errors, "; ")
    message = if json?, do: message, else: message <> "\n\nSee `#{hint}`."
    Output.error(:invalid, message, json?)
  end

  @doc """
  The command line's declaration for Optimus, built from each of `commands`' own. Every
  governed command that runs, a subcommand when it has them, takes `--installation` (T-07).
  """
  @spec optimus([module()]) :: Optimus.t()
  def optimus(commands \\ @commands) do
    Optimus.new!(
      name: "ehosctl",
      description: "ehosctl",
      version: Ehosctl.version(),
      about: "The command-line tool for EHOS.",
      allow_unknown_args: false,
      parse_double_dash: true,
      subcommands: Enum.map(commands, &{&1.name(), declared(&1)})
    )
  end

  # Each mounted command on its own plane, after the governed options were given to this
  # command's own subcommands; a mounted command may mount others (`server admin key`).
  defp declared(command) do
    spec = Keyword.put(command.spec(), :name, Atom.to_string(command.name()))

    spec =
      if command.plane() == :governed and not fixed_installation?(command),
        do: governed(spec, optional?(command, :runs_bare?)),
        else: spec

    case Enum.map(mounted(command), &{&1.name(), declared(&1)}) do
      [] -> spec
      subs -> Keyword.update(spec, :subcommands, subs, &(&1 ++ subs))
    end
  end

  defp governed(spec, bare? \\ false) do
    option = [
      installation: [
        long: "--installation",
        value_name: "NAME",
        help:
          "The installation to talk to, instead of EHOSCTL_INSTALLATION, the link of this " <>
            "project or the current installation."
      ]
    ]

    # Only on the command that runs: Optimus stops looking for subcommands at the first option,
    # so `--installation` before a subcommand's name would hide it, and `main/2` moves it after
    # that name (`installation_last/1`). A command that also runs bare takes it itself as well.
    case spec[:subcommands] do
      nil ->
        Keyword.update(spec, :options, option, &(&1 ++ option))

      subs ->
        spec = if bare?, do: Keyword.update(spec, :options, option, &(&1 ++ option)), else: spec
        Keyword.put(spec, :subcommands, Enum.map(subs, fn {k, v} -> {k, governed(v)} end))
    end
  end

  # The top-level help is the commands under their groups, one line each; Optimus would list them
  # in one column, each with the whole of its `about`, which is the command's own help.
  defp help(_optimus, commands, []) do
    groups =
      for {group, heading} <- Ehosctl.Command.groups(),
          members = Enum.filter(commands, &(&1.group() == group)),
          members != [] do
        lines =
          Enum.map(members, fn command ->
            name = Atom.to_string(command.name())
            width = max(@name_width, String.length(name) + 2)
            "    #{String.pad_trailing(name, width)}#{command.summary()}"
          end)

        ["", "#{heading}:" | lines]
      end

    Enum.join(
      [
        "ehosctl #{Ehosctl.version()}",
        "The command-line tool for EHOS.",
        "",
        "USAGE:",
        "    ehosctl <command> [options]",
        "    ehosctl help <command>",
        "    ehosctl --version"
        | List.flatten(groups)
      ],
      "\n"
    )
  end

  # Optimus's help of a command, and under it the command's plane (eh-os D-87). Optimus pads
  # every line it wraps to the full width, which the trim takes off again.
  defp help(optimus, commands, [name | under] = path) do
    width =
      case :io.columns() do
        {:ok, columns} -> columns
        _ -> @default_width
      end

    {command, _rest} = commands |> Enum.find(&(&1.name() == name)) |> resolved(under)
    plane = plane(command.plane())

    (Optimus.Help.help(optimus, path, width) ++ [plane, ""])
    |> Enum.map_join("\n", &String.trim_trailing(IO.chardata_to_string(&1)))
  end

  defp plane(:local),
    do: "Plane: local. This command works on this machine only, and needs no EHOS."

  defp plane(:governed),
    do:
      "Plane: governed. This command acts as you, through EHOS. EHOS decides and records " <>
        "each request."

  defp plane(:platform),
    do:
      "Plane: platform. This command acts with an account that EHOS does not issue: an " <>
        "account of a cloud provider, an SSH key or a kubeconfig."

  # The pins `ehosctl init` creates an application from, which `--version` prints after the
  # version.
  defp template do
    pins = Ehosctl.Template.pins()
    width = pins |> Enum.map(fn {label, _} -> String.length(label) end) |> Enum.max()

    lines =
      Enum.map(pins, fn {label, value} -> "  #{String.pad_trailing(label, width)}   #{value}" end)

    # What `init` itself would make of the variable, so `--version` never names a source
    # it refuses.
    override =
      case {Ehosctl.Template.source_override(), Ehosctl.Template.install_dep()} do
        {nil, _} ->
          []

        {source, {:ok, _}} ->
          ["", "  ehos_app is taken from EHOSCTL_TEMPLATE_SOURCE=#{inspect(source)} instead."]

        {source, {:error, _}} ->
          [
            "",
            "  EHOSCTL_TEMPLATE_SOURCE is #{inspect(source)}, and init does not accept it.",
            "  #{Ehosctl.Template.source_usage()}."
          ]
      end

    ["Creates applications from:"] ++ lines ++ override
  end

  # The version on the first line, which CI compares with the tag; the commit it was built from
  # on a second, since builds of one version differ by it alone (eh-os D-205); then what `init`
  # creates an application from.
  defp version_text, do: Enum.join(version_lines(Ehosctl.commit()) ++ [""] ++ template(), "\n")

  defp version_lines(nil), do: ["ehosctl #{Ehosctl.version()}"]
  defp version_lines(commit), do: ["ehosctl #{Ehosctl.version()}", "commit #{commit}"]

  defp say(text) do
    IO.puts(text)
    0
  end
end
