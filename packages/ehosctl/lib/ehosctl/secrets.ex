defmodule Ehosctl.Secrets do
  @moduledoc """
  `ehosctl secrets list | set | rotate | delete`: an application's secrets, such as a mail
  server's password or a payment provider's key, one value per environment or as a template's
  default, through EHOS's API (eh-os
  [`docs/secrets-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/secrets-api.md),
  [D-99](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0099-the-values-of-secrets-people-supply-are-kept-in-openbao-in-the-installation-written-by-the-governance-plane-and-read-by-the-operator.md),
  [D-103](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0103-an-application-s-secrets-are-managed-through-a-capability-of-their-own-held-by-its-administrators-and-a-secret-in-use-is-not-deleted.md)),
  as the application's page in the console does.

  Each names its place with `--env` (an environment of the application) or `--template` (the
  template's default for the application, which an ephemeral environment made from it gets when
  it has no value of its own). Setting and deleting need `ehos.secret.manage` there; listing needs
  that or `ehos.application.deploy`. EHOS decides and records each call, and its refusal is printed
  in its words.

  Nobody reads a value back, and `ehosctl` never prints one. `set` reads the value from
  `--from-file`, as the file holds it, or else from standard input, a pipe or a file, less one
  line break at the end, as `echo` adds; never typed at a terminal, which would show or keep it,
  and never from a `--from-file` path to a device, such as `/dev/tty`.
  Neither is read past the 64 KiB EHOS takes. Never from an argument, which another process can read, and never in the request's
  address: the value goes in its body alone. Each `set` is a new version, and the deployments
  given the secret without a pin roll to it; `rotate` is `set` under the name of what it does.
  `delete` removes a secret with every version, asking first, and EHOS refuses it while a
  deployment that may be in force runs with it.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Api
  alias Ehosctl.Config
  alias Ehosctl.Output
  alias Ehosctl.Refusal
  alias Ehosctl.SecretInput
  alias Ehosctl.Terminal
  alias EhosPlatform.Shell

  require Ehosctl.Api

  # EHOS's bound on a value, in bytes (eh-os `docs/secrets-api.md`).
  @max_value 65_536

  @impl Ehosctl.Command
  def name, do: :secrets

  @impl Ehosctl.Command
  def plane, do: :governed

  @impl Ehosctl.Command
  def group, do: :applications

  @impl Ehosctl.Command
  def takes_project_app?(_path), do: true

  @impl Ehosctl.Command
  def summary, do: "List, set and delete the secrets of an application."

  @impl Ehosctl.Command
  def spec do
    place = [
      app: [
        long: "--app",
        value_name: "APPLICATION",
        help:
          "The application that the secrets belong to. By default, the application of the directory you run it in."
      ],
      env: [
        long: "--env",
        value_name: "ENVIRONMENT",
        help: "The environment of the application. Give --env or --template."
      ],
      template: [
        long: "--template",
        value_name: "TEMPLATE",
        help:
          "The environment template. An ephemeral environment made from it gets this value if " <>
            "it has no value of its own. Give --env or --template."
      ]
    ]

    secret = [
      secret: [
        value_name: "NAME",
        required: true,
        help:
          "The name of the secret, in lowercase. The workload gets smtp_password as " <>
            "SMTP_PASSWORD."
      ]
    ]

    set = fn about ->
      [
        name: nil,
        about: about,
        args: secret,
        options:
          place ++
            [
              from_file: [
                long: "--from-file",
                value_name: "PATH",
                help:
                  "Read the value from this file, as it is. Without it, ehosctl reads standard " <>
                    "input from a pipe or a file, never from a terminal."
              ]
            ],
        flags: Output.json_flag()
      ]
    end

    [
      about:
        "List, set and delete the secrets of an application, one value for each environment. " <>
          "Nobody can read a value back.",
      subcommands: [
        list: [
          name: "list",
          about:
            "List the secrets of an application in one place, with their versions. ehosctl " <>
              "never shows a value.",
          options: place,
          flags: Output.json_flag()
        ],
        set:
          Keyword.put(
            set.("Set the value of a secret. Each value is a new version of the secret."),
            :name,
            "set"
          ),
        rotate:
          Keyword.put(
            set.(
              "Rotate a secret: set a new value, as `set` does. Each deployment that does not " <>
                "pin a version rolls to it."
            ),
            :name,
            "rotate"
          ),
        delete: [
          name: "delete",
          about:
            "Delete a secret and all its versions. EHOS refuses it while a deployment that " <>
              "is pending, activating or active uses the secret.",
          args: secret,
          options: place,
          flags: [yes: [long: "--yes", help: "Delete without a question."]] ++ Output.json_flag()
        ]
      ]
    ]
  end

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([:list], parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)
    app = parsed.options.app

    with :ok <- segments(parsed.options),
         {:ok, place} <- place(parsed.options),
         {:ok, %{"secrets" => secrets}} when is_list(secrets) <-
           Api.read(installation, path(app, place), opts),
         true <- Enum.all?(secrets, &secret?/1) || Api.unexpected(installation) do
      secrets = Enum.map(secrets, &listed/1)

      {:ok,
       %{
         text: table(app, place, secrets),
         json: Map.merge(%{application: app, secrets: secrets}, place_json(place))
       }}
    else
      {:ok, _body} -> Api.unexpected(installation)
      error -> error
    end
  end

  def call([command], parsed, opts) when command in [:set, :rotate] do
    %{app: app, from_file: file} = parsed.options
    name = parsed.args.secret

    with :ok <- named(name),
         :ok <- segments(parsed.options),
         {:ok, place} <- place(parsed.options),
         {:ok, value} <- value(file, name, again(command, parsed, opts)),
         :ok <- fits(value) do
      Api.write(
        opts,
        {:put, path(app, place) <> "/" <> Api.segment(name), %{value: value}},
        [
          status: 200,
          key: nil,
          valid?: &(set?(&1) and &1["secret"]["name"] == name),
          only: &only_set/1,
          look: look(app, place)
        ],
        &set_said(&1, app, place)
      )
    end
  end

  def call([:delete], parsed, opts) do
    app = parsed.options.app
    name = parsed.args.secret

    with :ok <- named(name),
         :ok <- segments(parsed.options),
         {:ok, place} <- place(parsed.options),
         :ok <- confirmed(name, app, place, parsed.flags.yes) do
      Api.write(
        opts,
        {:delete, path(app, place) <> "/" <> Api.segment(name), nil},
        [
          status: 200,
          key: "secret",
          valid?: &(version?(&1) and &1["name"] == name),
          only: &Map.take(&1, ["name", "version"]),
          look: look(app, place),
          refused: &in_use/1
        ],
        fn secret ->
          Output.outcome(
            :done,
            "Deleted #{Refusal.shown(secret["name"])} of #{Refusal.shown(app)} " <>
              "#{shown(place)}, and all its versions."
          )
        end
      )
    end
  end

  # Exactly one place: an environment or a template.
  defp place(%{env: env, template: nil}) when is_binary(env), do: {:ok, {:environment, env}}

  defp place(%{env: nil, template: template}) when is_binary(template),
    do: {:ok, {:template, template}}

  defp place(%{env: nil, template: nil}),
    do:
      {:error, :invalid,
       "The command does not say where the secret is. Give --env for an environment of the " <>
         "application, or --template for an environment template."}

  defp place(_options),
    do: {:error, :invalid, "--env and --template name two places. Give only one of them."}

  defp path(app, {kind, name}) do
    segment = if kind == :environment, do: "environments", else: "templates"
    "/api/v1/applications/#{Api.segment(app)}/#{segment}/#{Api.segment(name)}/secrets"
  end

  defp named(name) when Api.is_nameless(name),
    do:
      {:error, :invalid,
       "#{Refusal.shown(name)} is not the name of a secret. Give a name in lowercase, such as " <>
         "smtp_password."}

  defp named(_name), do: :ok

  # Each of these is a segment of the request's address: a dot segment, which a proxy may resolve,
  # would send the value to another route than the one named.
  defp segments(options) do
    case Enum.find([app: options.app, env: options.env, template: options.template], fn {_k, v} ->
           Api.is_nameless(v)
         end) do
      nil ->
        :ok

      {key, value} ->
        {:error, :invalid,
         "--#{key} #{Refusal.shown(value)} is not a name. Give the name of the #{thing(key)}."}
    end
  end

  defp thing(:app), do: "application"
  defp thing(:env), do: "environment"
  defp thing(:template), do: "environment template"

  defp only_set(body) do
    %{"secret" => Map.take(body["secret"], ["name", "version"]), "rotated" => body["rotated"]}
  end

  defp shown({:environment, env}), do: "in #{Refusal.shown(env)}"

  defp shown({:template, template}),
    do: "as the default of the environment template #{Refusal.shown(template)}"

  # The command that says whether a write was done: the secrets of the place it named.
  defp look(app, {:environment, env}),
    do: "ehosctl secrets list --app #{Shell.word(app)} --env #{Shell.word(env)}"

  defp look(app, {:template, template}),
    do: "ehosctl secrets list --app #{Shell.word(app)} --template #{Shell.word(template)}"

  defp place_json({:environment, env}), do: %{environment: env}
  defp place_json({:template, template}), do: %{template: template}

  # The value, from the file as it is, or from a pipe or a file on standard input, less the one
  # line break `echo` ends with; never typed at a terminal (`Ehosctl.SecretInput`). Neither is
  # read past what EHOS takes.
  defp value(file, name, again) when is_binary(file),
    do: SecretInput.read(file, @max_value, texts(name, again))

  defp value(nil, name, again) do
    with {:ok, value} <- SecretInput.read(:stdin, @max_value, texts(name, again)),
         do: {:ok, SecretInput.chomp(value)}
  end

  # The command the person ran, as one to run again with the value on a pipe, and their shell.
  defp again(command, parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)
    %{app: app, env: env, template: template} = parsed.options
    place = if env, do: "--env #{Shell.word(env)}", else: "--template #{Shell.word(template)}"

    {Config.command(
       "ehosctl secrets #{command} #{Shell.word(parsed.args.secret)} --app #{Shell.word(app)} " <>
         place,
       installation
     ), Ehosctl.SystemEnv.current().get("SHELL")}
  end

  defp texts(name, {command, shell}) do
    {advice, to_do} =
      SecretInput.hidden(command, {"Value of #{name}: ", "--from-file"}, shell)

    %{
      subject: "The value",
      of: "the value of #{Refusal.shown(name)}",
      most: "the most that EHOS accepts",
      nothing: "Nothing was set.",
      from: "It reads the value from a pipe, or from the file that --from-file names.",
      advice: advice,
      to_do: to_do
    }
  end

  defp too_long,
    do:
      "The value is longer than #{@max_value} bytes, the most that EHOS accepts. Nothing was " <>
        "set."

  # EHOS refuses these too; said here, nothing is sent.
  defp fits(""),
    do:
      {:error, :invalid,
       "The value is empty, so nothing was set. Give the value on standard input or with " <>
         "--from-file."}

  defp fits(value) do
    cond do
      byte_size(value) > @max_value ->
        {:error, :invalid, too_long()}

      not String.valid?(value) ->
        {:error, :invalid,
         "The value is not UTF-8 text, so nothing was set. EHOS accepts only UTF-8 text."}

      true ->
        :ok
    end
  end

  # A deletion is asked only when stdin and stderr are both a terminal, so a question is never
  # awaited unseen.
  defp set_said(%{"secret" => secret, "rotated" => rotated}, app, place) do
    rolled =
      case length(rotated) do
        0 -> nil
        1 -> "1 deployment rolls to it."
        n -> "#{n} deployments roll to it."
      end

    Output.outcome(
      :done,
      "Set #{Refusal.shown(secret["name"])} of #{Refusal.shown(app)} #{shown(place)}: " <>
        "version #{secret["version"]}.",
      rolled
    )
  end

  # A deletion asks first, unless --yes; where nobody can answer, as in a job or a pipe, it is
  # not asked, and nothing is deleted.
  defp confirmed(_name, _app, _place, true), do: :ok

  defp confirmed(name, app, place, false) do
    question =
      "Delete #{Refusal.shown(name)} of #{Refusal.shown(app)} #{shown(place)}, and all its " <>
        "versions?"

    case Terminal.confirm_at_terminal(question) do
      true ->
        :ok

      false ->
        {:error, :invalid, "You did not confirm, so nothing was deleted."}

      nil ->
        {:error, :invalid,
         "Nothing was deleted: ehosctl asks before it deletes #{Refusal.shown(name)}, and " <>
           "nobody can answer here. Answer on a terminal, or give --yes."}
    end
  end

  # `in_use` names the deployments that run with the secret, besides EHOS's sentence.
  defp in_use(%{"error" => "in_use", "deployments" => deployments})
       when is_list(deployments) and deployments != [] do
    if Enum.all?(deployments, &is_binary/1),
      do:
        " The deployments that run with it: " <>
          Enum.map_join(deployments, ", ", &Refusal.shown/1) <> ".",
      else: nil
  end

  defp in_use(_body), do: nil

  defp secret?(%{"name" => name, "version" => version, "versions" => versions} = secret)
       when is_binary(name) and is_integer(version) and is_list(versions),
       do: nil_or_text?(secret["updated_at"]) and Enum.all?(versions, &version_entry?/1)

  defp secret?(_secret), do: false

  defp version_entry?(%{"version" => version} = entry) when is_integer(version),
    do: nil_or_text?(entry["set_by"]) and nil_or_text?(entry["set_at"])

  defp version_entry?(_entry), do: false

  defp set?(%{"secret" => secret, "rotated" => rotated}) when is_list(rotated),
    do: version?(secret) and Enum.all?(rotated, &is_binary/1)

  defp set?(_body), do: false

  defp version?(%{"name" => name, "version" => version}),
    do: is_binary(name) and is_integer(version)

  defp version?(_secret), do: false

  defp nil_or_text?(value), do: is_nil(value) or is_binary(value)

  defp listed(secret) do
    secret
    |> Map.take(~w(name version updated_at versions))
    |> Map.update!("versions", fn versions ->
      Enum.map(versions, &Map.take(&1, ~w(version set_by set_at)))
    end)
  end

  defp table(app, place, []),
    do:
      Output.outcome(
        :unchanged,
        "#{Refusal.shown(app)} has no secrets #{shown(place)}.",
        Output.mentioned([
          "A secret shows here when a person sets it with ",
          {:command, "ehosctl secrets set"},
          "."
        ])
      )

  defp table(_app, _place, secrets) do
    secrets
    |> Enum.map(fn secret ->
      newest = Enum.find(secret["versions"], &(&1["version"] == secret["version"])) || %{}

      %{
        "NAME" => Refusal.shown(secret["name"]),
        "VERSION" => Integer.to_string(secret["version"]),
        "SET BY" => Refusal.named(newest["set_by"]),
        "SET AT" => Output.date(newest["set_at"] || secret["updated_at"])
      }
    end)
    |> Output.table(["NAME", "VERSION", "SET BY", "SET AT"])
  end
end
