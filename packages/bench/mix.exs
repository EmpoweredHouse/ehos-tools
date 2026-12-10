defmodule Bench.MixProject do
  use Mix.Project

  def project do
    [
      app: :bench,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      aliases: aliases(),
      deps: deps(),
      dialyzer: dialyzer()
    ]
  end

  defp deps do
    [
      # The cases and the settings are YAML, which a maintainer writes and reviews.
      {:yaml_elixir, "~> 2.12"},
      {:hammox, "~> 1.0", only: :test},
      {:credo, "~> 1.7", only: :test, runtime: false},
      {:dialyxir, "~> 1.4", only: :test, runtime: false}
    ]
  end

  # The PLTs live in `_build/`, which CI caches. `mix bench` is a Mix task, so Mix is in the PLT,
  # and ExUnit too, since the repository's conventions case is compiled in `test`, where this
  # runs.
  defp dialyzer,
    do: [
      plt_core_path: "_build/plts",
      plt_local_path: "_build/plts",
      plt_add_apps: [:mix, :ex_unit]
    ]

  # The repository's conventions case every package's tests share (ehos-tools#690), by an
  # absolute path, since Mix reads a relative one as inside the project.
  defp elixirc_paths(:test), do: ["lib", Path.expand("../../test/support", __DIR__)]
  defp elixirc_paths(_env), do: ["lib"]

  def cli, do: [preferred_envs: [check: :test, credo: :test, dialyzer: :test]]

  def application, do: [extra_applications: [:logger, :crypto]]

  defp aliases do
    [
      # The repository's `.credo.exs`, whichever way Credo is run (`.credo.exs` says why).
      credo: "credo --config-file ../../.credo.exs",
      check: [
        &hex_audit/1,
        "format --check-formatted",
        "compile --force --warnings-as-errors",
        "credo",
        "test --warnings-as-errors",
        "dialyzer"
      ]
    ]
  end

  # `mix hex.audit`, first in `check`, as a process of its own, as `packages/review`'s `mix.exs`
  # says why (ehos-tools#507).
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
