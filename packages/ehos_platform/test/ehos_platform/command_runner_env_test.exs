defmodule EhosPlatform.CommandRunnerEnvTest do
  # Not async: it sets secrets in this process's own environment, which every async test would
  # otherwise see. ExUnit runs this module after them, alone.
  use ExUnit.Case, async: false

  alias EhosPlatform.CommandRunnerImpl, as: Runner

  @passphrase "a passphrase of 16+"
  @secrets %{
    "EHOS_STATE_PASSPHRASE" => @passphrase,
    "GHCR_TOKEN" => "a token",
    "SMTP_PASSWORD" => "a password",
    "GITHUB_APP_CLIENT_SECRET" => "a client secret"
  }
  @print ~s(printf '%s|' "${EHOS_STATE_PASSPHRASE-unset}" "${GHCR_TOKEN-unset}" ) <>
           ~s("${SMTP_PASSWORD-unset}" "${GITHUB_APP_CLIENT_SECRET-unset}" ) <>
           ~s("${TF_VAR_state_passphrase-unset}")

  setup do
    before = Map.new(@secrets, fn {name, _value} -> {name, System.get_env(name)} end)
    System.put_env(@secrets)
    on_exit(fn -> System.put_env(before) end)
  end

  test "no program gets an installation's secrets from this process's environment" do
    printed = {"unset|unset|unset|unset|unset|", 0}

    assert Runner.run("sh", ["-c", @print]) == printed
    assert Runner.run_in(System.tmp_dir!(), "sh", ["-c", @print]) == printed
    assert Runner.run_env("sh", ["-c", @print], []) == printed
    assert Runner.run_bounded("sh", ["-c", @print], 5_000) == printed
  end

  test "a program run as tofu is, gets the passphrase only as TF_VAR_state_passphrase" do
    env = [{"TF_VAR_state_passphrase", @passphrase}, {"TF_IN_AUTOMATION", "1"}]

    assert Runner.run_env("sh", ["-c", @print], env) ==
             {"unset|unset|unset|unset|#{@passphrase}|", 0}
  end

  test "a program gets a secret when its caller sets it" do
    env = [
      {"EHOS_STATE_PASSPHRASE", "another one"},
      {"GHCR_TOKEN", "another token"},
      {"SMTP_PASSWORD", "another password"},
      {"GITHUB_APP_CLIENT_SECRET", "another client secret"}
    ]

    assert Runner.run_env("sh", ["-c", @print], env) ==
             {"another one|another token|another password|another client secret|unset|", 0}
  end
end
