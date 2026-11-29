defmodule EhosBus.MixProject do
  use Mix.Project

  # The last released version: only a release's pull request, which ehos_release opens, changes
  # it, and between releases the commit tells a build apart (eh-os D-205). 0.0.0 until the first
  # release, which takes 0.1.0 from its fragment.
  @version "0.0.0"

  def project do
    [
      app: :ehos_bus,
      version: @version,
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      aliases: aliases(),
      deps: deps(),
      dialyzer: dialyzer(),
      package: [licenses: ["Apache-2.0"]],
      source_url: "https://github.com/EmpoweredHouse/ehos-tools",
      docs: docs()
    ]
  end

  # An application's adapter to its bus proxy (eh-os D-206, D-210): ehos_contract's behaviour and
  # message, and Req, which a Phoenix project already has.
  defp deps do
    [
      # Pinned by the commit ehos_contract's tag v0.19.0 names; not on Hex. An application's own
      # `ehos_contract` is `override: true`, so its pin, not this one, is what it builds.
      {:ehos_contract, ">= 0.18.0 and < 1.0.0",
       github: "EmpoweredHouse/ehos_contract",
       sparse: "packages/ehos_contract",
       ref: "3b6bf859106c456a737840b2a5e1cb02b868e2ae"},
      {:req, "~> 0.7"},
      {:jason, "~> 1.4"},
      {:nimble_options, "~> 1.1"},
      # The test proxy the adapter's tests publish and fetch through, over HTTP.
      {:bandit, "~> 1.6", only: :test},
      {:credo, "~> 1.7", only: :test, runtime: false},
      {:dialyxir, "~> 1.4", only: :test, runtime: false},
      {:ex_doc, "~> 0.40", only: [:dev, :test], runtime: false}
    ]
  end

  # The PLTs live in `_build/`, which CI caches. Mix and ExUnit are in them, since the
  # repository's conventions case is compiled in `test`, where this runs, and calls both.
  defp dialyzer,
    do: [
      plt_core_path: "_build/plts",
      plt_local_path: "_build/plts",
      plt_add_apps: [:mix, :ex_unit]
    ]

  # The repository's conventions case every package's tests share (ehos-tools#690), by an
  # absolute path, since Mix reads a relative one as inside the project.
  defp elixirc_paths(:test),
    do: ["lib", "test/support", Path.expand("../../test/support", __DIR__)]

  defp elixirc_paths(_env), do: ["lib"]

  # Credo and Dialyzer are test-only dependencies, so `mix check`, `mix credo` and `mix dialyzer`
  # run in `test`, where they are. A project that depends on this package never gets them.
  def cli, do: [preferred_envs: [check: :test, credo: :test, dialyzer: :test]]

  # No processes of its own: a consumer runs under the engine's inbox, and Req's default pool is
  # Req's.
  def application, do: [extra_applications: [:logger]]

  defp aliases do
    [
      "ehos_bus.release_file": &release_file/1,
      # The repository's `.credo.exs`, whichever way Credo is run (`.credo.exs` says why).
      credo: "credo --config-file ../../.credo.exs",
      check: [
        &hex_audit/1,
        "format --check-formatted",
        "compile --force --warnings-as-errors",
        "credo",
        "test --warnings-as-errors",
        "dialyzer",
        "docs --warnings-as-errors"
      ]
    ]
  end

  # The documentation, built by `mix docs` into `doc/`. The gate builds it with warnings as
  # errors, so a reference to a module or function that does not exist fails it.
  defp docs do
    [
      main: "readme",
      source_url_pattern:
        "https://github.com/EmpoweredHouse/ehos-tools/blob/main/packages/ehos_bus/%{path}#L%{line}",
      extras: ["README.md", "CHANGELOG.md"],
      # The repository's conventions case and the test proxy are compiled in `test`, where the
      # gate builds this, and are no part of what the package is (ehos-tools#690).
      filter_modules: fn _module, %{source_path: path} ->
        not String.contains?(to_string(path), "/test/support/")
      end,
      groups_for_modules: [
        Adapter: [EhosBus, EhosBus.Error],
        "The proxy's interface": [EhosBus.Proxy, EhosBus.ProxyImpl]
      ]
    ]
  end

  # `mix ehos_bus.release_file --commit <sha> [--output <path>]`: the release's
  # `release.json`, from `EhosBus.release/1` (eh-os D-91), for the release workflow. An alias,
  # not a task, so that a project depending on this package does not get it.
  defp release_file(args) do
    {opts, rest} = OptionParser.parse!(args, strict: [commit: :string, output: :string])
    commit = opts[:commit]

    unless rest == [] and is_binary(commit) and commit =~ ~r/\A[0-9a-f]{40}\z/ do
      Mix.raise("Usage: mix ehos_bus.release_file --commit <full sha> [--output <path>]")
    end

    Mix.Task.run("compile")
    :ok = Application.ensure_loaded(:ehos_bus)
    output = Keyword.get(opts, :output, "release.json")
    # Called through apply/3: the module is the package's, compiled after this file.
    # credo:disable-for-next-line Credo.Check.Refactor.Apply
    File.write!(output, [JSON.encode!(apply(EhosBus, :release, [commit])), ?\n])
    Mix.shell().info("wrote #{output}")
  end

  # `mix hex.audit`, first in `check`, as a process of its own: run as a task of the alias it is
  # not found after `compile`, which prunes Hex's archive from the code paths, and a finding does
  # not stop the steps after it (ehos-tools#507). Hex before 2.5 audits retirements alone, 2.5.0
  # cannot acknowledge an advisory, and before 2.6.0 an audit whose registry fetch failed passed
  # without checking the package. `MIX_ENV` is passed on, since `preferred_envs` sets the
  # alias's environment without exporting it.
  defp hex_audit(_args) do
    Application.load(:hex)
    hex = to_string(Application.spec(:hex, :vsn) || "0.0.0")

    if Version.match?(hex, "< 2.6.0") do
      Mix.raise(
        "mix hex.audit needs Hex 2.6.0 or later, and this is #{hex}: run mix local.hex --force"
      )
    end

    case Mix.shell().cmd("mix hex.audit", env: [{"MIX_ENV", to_string(Mix.env())}]) do
      0 -> :ok
      status -> Mix.raise("mix hex.audit exited with #{status}", exit_status: status)
    end
  end
end
