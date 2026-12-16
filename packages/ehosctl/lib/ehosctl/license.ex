defmodule Ehosctl.License do
  @moduledoc """
  `ehosctl license show` and `ehosctl license install FILE`: the licenses of an installation, through
  EHOS's API (eh-os
  [`docs/installation-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/installation-api.md),
  D-212), as the console's License page does. Each call needs `ehos.license.manage` at the whole
  platform; EHOS decides and records it, and its refusal is printed in its words.

  `show` prints the identifier of the installation, its state, the license in force and each
  license the installation holds. `install` reads the license from a file, or from stdin as `-`,
  and sends it as it is: EHOS checks it, with no connection to EmpoweredHouse. `--json` prints
  EHOS's answer, kept to the fields read.
  """

  @behaviour Ehosctl.Command

  alias Ehosctl.Api
  alias Ehosctl.ManifestFile
  alias Ehosctl.Output
  alias Ehosctl.Refusal

  @path "/api/v1/license"
  @look "ehosctl license show"
  # EHOS keeps a license of at most 16 000 bytes.
  @max_bytes 16_000
  @fields ~w(jti edition org features report issued_at not_before expires_at in_force)
  @states ~w(unregistered ce ee ee_lapsed)

  @impl Ehosctl.Command
  def name, do: :license

  @impl Ehosctl.Command
  def plane, do: :governed

  @impl Ehosctl.Command
  def group, do: :installation

  @impl Ehosctl.Command
  def summary, do: "Show the licenses of the installation, and install one."

  @impl Ehosctl.Command
  def runs_bare?, do: false

  @impl Ehosctl.Command
  def spec do
    [
      about:
        "Show the licenses of the installation, and install one. A license turns on the " <>
          "Enterprise features that it names. EHOS runs in full without a license.",
      subcommands: [
        show: [
          name: "show",
          about:
            "Show the identifier of the installation, its state, the license in force and each " <>
              "license that the installation holds.",
          flags: Output.json_flag()
        ],
        install: [
          name: "install",
          about:
            "Install a license from the file that EmpoweredHouse gave you. EHOS checks the " <>
              "license before it keeps it. A newer license takes over from an older one at once.",
          args: [
            file: [
              value_name: "FILE",
              required: true,
              help: "The license file, or - to read the license from stdin."
            ]
          ],
          flags: Output.json_flag()
        ]
      ]
    ]
  end

  @impl Ehosctl.Command
  @spec call([atom()], Optimus.ParseResult.t(), keyword()) :: Ehosctl.Command.result()
  def call([:show], _parsed, opts) do
    installation = Keyword.fetch!(opts, :installation)

    with {:ok, body} <- Api.read(installation, @path, opts),
         {:ok, reading} <- reading(body, installation) do
      {:ok, %{text: shown(reading), json: reading}}
    end
  end

  def call([:install], %{args: %{file: file}}, opts) do
    read = [what: "license file", file_bytes: @max_bytes]

    with {:ok, token} <- ManifestFile.read(file, read) do
      Api.write(
        opts,
        {:post, @path, %{license: String.trim(token)}},
        [
          status: 201,
          key: nil,
          valid?: &license?/1,
          only: &Map.take(&1, @fields),
          look: @look
        ],
        &installed/1
      )
    end
  end

  # What a reading is (eh-os `docs/installation-api.md`); fields a later EHOS adds are dropped.
  defp reading(
         %{
           "identifier" => identifier,
           "state" => state,
           "licenses" => licenses,
           "known_features" => known
         } = body,
         installation
       )
       when is_binary(identifier) and state in @states and is_list(licenses) and is_list(known) do
    in_force = body["in_force"]

    if Enum.all?(licenses, &license?/1) and (is_nil(in_force) or license?(in_force)) and
         Enum.all?(known, &is_binary/1) do
      {:ok,
       %{
         "identifier" => identifier,
         "state" => state,
         "in_force" => in_force && Map.take(in_force, @fields),
         "licenses" => Enum.map(licenses, &Map.take(&1, @fields)),
         "known_features" => known
       }}
    else
      Api.unexpected(installation)
    end
  end

  defp reading(_body, installation), do: Api.unexpected(installation)

  defp license?(%{"jti" => jti, "edition" => edition, "org" => org} = license),
    do:
      is_binary(jti) and edition in ["ce", "ee"] and is_binary(org) and
        names?(license["features"]) and is_boolean(license["in_force"]) and
        report?(license["report"]) and times?(license)

  defp license?(_license), do: false

  defp names?(features), do: is_list(features) and Enum.all?(features, &is_binary/1)

  defp times?(license),
    do:
      time?(license["issued_at"]) and time?(license["not_before"]) and
        (is_nil(license["expires_at"]) or time?(license["expires_at"]))

  defp report?("none"), do: true
  defp report?(days), do: is_integer(days) and days in 1..30

  defp time?(at) when is_binary(at),
    do: match?({:ok, _datetime, _offset}, DateTime.from_iso8601(at))

  defp time?(_at), do: false

  defp installed(license),
    do:
      "Installed the #{edition(license["edition"])} license for #{Refusal.shown(license["org"])}." <>
        in_force(license["in_force"])

  defp in_force(true), do: " It is in force."

  defp in_force(false),
    do: " It is not in force now. Run ehosctl license show to see the license in force."

  defp shown(reading) do
    """
    Installation identifier  #{Refusal.shown(reading["identifier"])}
    State                    #{state(reading["state"])}
    """ <> in_force_lines(reading["in_force"]) <> "\n" <> table(reading["licenses"])
  end

  defp in_force_lines(nil), do: ""

  defp in_force_lines(license) do
    """
    Organization             #{Refusal.shown(license["org"])}
    Features                 #{features(license["features"])}
    Valid until              #{until(license["expires_at"])}
    Report                   #{report(license["report"])}
    """
  end

  @columns ["EDITION", "FEATURES", "FROM", "UNTIL", "IN FORCE"]

  defp table([]),
    do:
      "No licenses. A license shows here when an administrator installs one with ehosctl license install."

  defp table(licenses) do
    licenses
    |> Enum.map(fn license ->
      %{
        "EDITION" => edition(license["edition"]),
        "FEATURES" => features(license["features"]),
        "FROM" => Output.date(license["not_before"]),
        "UNTIL" => until(license["expires_at"]),
        "IN FORCE" => if(license["in_force"], do: "yes", else: "no")
      }
    end)
    |> Output.table(@columns)
  end

  defp state("unregistered"), do: "unregistered: no license is installed"
  defp state("ce"), do: "Community"
  defp state("ee"), do: "Enterprise"

  defp state("ee_lapsed"),
    do: "Community: the Enterprise license has ended, and its features are off"

  defp edition("ce"), do: "Community"
  defp edition("ee"), do: "Enterprise"

  defp features([]), do: "none"
  defp features(features), do: Enum.map_join(features, ", ", &Refusal.shown/1)

  defp until(nil), do: "no end"
  defp until(at), do: Output.date(at)

  defp report("none"), do: "the license allows no report"
  defp report(1), do: "every day"
  defp report(days), do: "every #{days} days"
end
