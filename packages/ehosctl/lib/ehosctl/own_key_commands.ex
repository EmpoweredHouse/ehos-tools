defmodule Ehosctl.OwnKeyCommands do
  @moduledoc """
  The commands that `ehosctl server restore-keys` prints for a key that it does not write itself
  (T-66): a key in a Secret of the company's own, OpenBao's keys while their ids differ from the
  cluster's, and a key that only governance's process still holds.

  Each is one line for bash or zsh, which a person pastes: `sh` can lack `pipefail`, and then stops
  before it writes. A key goes from `age` to `kubectl`
  through pipes and one variable of a subshell: it is in no file, no argument, no environment, no
  history and no trace of `set -x`. The line stops at the first program that fails, and then it wrote
  nothing. Before it changes a Secret, it copies the Secret to `<name>-before-restore`, which it
  never writes over.
  """

  alias Ehosctl.KeySecret
  alias EhosPlatform.Install
  alias EhosPlatform.Shell

  @namespace "ehos-system"

  @doc """
  Puts OpenBao's keys of the kit in the Secret `name`, which is there or, as `there?` says, is made.
  With a previous key in the kit, `age` asks for the passphrase twice.
  """
  @spec openbao(map(), String.t(), boolean()) :: String.t()
  def openbao(run, name, there?) do
    fields =
      for %{name: "openbao-" <> field} <- run.kit.keys, do: {field, "openbao-#{field}", field}

    from_kit(run, name, there?, fields)
  end

  @doc "Puts the kit's key of second factors in the Secret `name`, as `openbao/3` does."
  @spec second_factor(map(), String.t(), boolean()) :: String.t()
  def second_factor(run, name, there?),
    do: from_kit(run, name, there?, [{"second-factor-key", "second-factor", "key"}])

  @doc "Puts the key of second factors that governance's pod `pod` runs with back in its Secret."
  @spec running_second_factor(map(), String.t(), boolean()) :: String.t()
  def running_second_factor(run, pod, there?) do
    name = run.names.second_factor

    subshell(["running", "key", "version", "data"], [
      ~s|running=$(#{kubectl(run)} exec #{Shell.word(pod)} -c governance -- | <>
        ~s|printenv SECOND_FACTOR_KEY)|,
      ~s|[ -n "$running" ]|,
      ~s|key=$(printf %s "$running" \| base64)|
      | written(run, name, there?, [{"second-factor-key", "key"}])
    ])
  end

  defp from_kit(run, name, there?, fields) do
    read =
      Enum.flat_map(fields, fn {_field, member, variable} ->
        [
          "#{variable}=$(age -d #{Shell.word(run.file)} | tar -xzOf - ehos-keys.d/#{member} | base64)",
          ~s|[ -n "$#{variable}" ]|
        ]
      end)

    variables = Enum.map(fields, fn {_field, _member, variable} -> variable end)
    pairs = Enum.map(fields, fn {field, _member, variable} -> {field, variable} end)
    subshell(variables ++ ["version", "data"], read ++ written(run, name, there?, pairs))
  end

  defp written(run, name, true, pairs),
    do: [
      # Read first, so that a change after it stops the patch.
      "version=$(#{kubectl(run)} get secret #{name} -o jsonpath='{.metadata.resourceVersion}')",
      "data=$(#{kubectl(run)} get secret #{name} -o jsonpath='{.data}')",
      ~s|[ -n "$data" ]|,
      ~s|printf '#{manifest(name <> "-before-restore", "%s")}' "$data" \| #{kubectl(run)} create -f -|,
      ~s|printf '{"metadata":{"resourceVersion":"%s"},"data":#{data(pairs)}}' "$version" | <>
        ~s|#{values(pairs)} \| #{kubectl(run)} patch secret | <>
        "#{name} --type merge --patch-file /dev/stdin"
    ]

  defp written(run, name, false, pairs),
    do: [
      "printf '#{manifest(name, data(pairs), marks(name))}' #{values(pairs)} | " <>
        "#{kubectl(run)} create -f -"
    ]

  # The chart's own Secret needs Helm's marks, or the next upgrade refuses it.
  defp marks(name) do
    case Install.chart_key_secrets() do
      %{seal: ^name} -> KeySecret.owned("openbao")
      %{second_factor: ^name} -> KeySecret.owned("governance")
      _own -> %{}
    end
  end

  # `data` holds printf's `%s`, so it goes in as text, last.
  defp manifest(name, data, marks \\ %{}) do
    metadata = Map.merge(marks, %{"name" => name, "namespace" => @namespace})
    ~s|{"apiVersion":"v1","kind":"Secret","metadata":#{JSON.encode!(metadata)},"data":#{data}}|
  end

  defp data(pairs), do: "{" <> Enum.map_join(pairs, ",", fn {f, _v} -> ~s|"#{f}":"%s"| end) <> "}"

  defp values(pairs),
    do: Enum.map_join(pairs, " ", fn {_field, variable} -> ~s|"$#{variable}"| end)

  # An exported variable of the same name, or `set -a`, would put the key in the environment of each
  # program here.
  defp subshell(variables, steps),
    do: "(unset #{Enum.join(variables, " ")}; set +ax -o pipefail; #{Enum.join(steps, " && ")})"

  defp kubectl(run) do
    words = Install.kubectl_args(run.target, ["-n", @namespace])
    Enum.map_join(["kubectl" | words], " ", &if(option?(&1), do: &1, else: Shell.word(&1)))
  end

  defp option?(word), do: word in ["-n", "--kubeconfig", "--context"]
end
