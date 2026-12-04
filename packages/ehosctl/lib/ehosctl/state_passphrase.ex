defmodule Ehosctl.StatePassphrase do
  @moduledoc """
  The state passphrase of an installation in the system's keychain, where `ehosctl server import`
  keeps it, and where `ehosctl server` reads it when `EHOS_STATE_PASSPHRASE` is not set (T-45): a
  way out, since it runs the keychain's tool (T-20); tests mock it.

  It is apart from `Ehosctl.TokenStore`, which keeps a sign-in's refresh token: only governed
  commands reach a sign-in (eh-os D-87), and `ehosctl server` is on the platform plane.
  """

  @doc "The passphrase kept for the installation `name`, or `:none`."
  @callback get(name :: String.t()) :: {:ok, String.t()} | :none | {:error, String.t()}

  @doc """
  Keeps `passphrase` for the installation `name`, replacing what was there. `{:error, :none}` when
  this system has no keychain that ehosctl can use.
  """
  @callback put(name :: String.t(), passphrase :: String.t()) ::
              :ok | {:error, :none} | {:error, String.t()}

  @doc "The keychain, as a person reads its name, or `nil` when this system has none."
  @callback where() :: String.t() | nil

  @doc """
  The commands of the system's own tool that print and that remove the item of the installation
  `name`, for a person to run, or `nil` when this system has no keychain that ehosctl can use.
  """
  @callback commands(name :: String.t()) :: %{read: String.t(), remove: String.t()} | nil

  @impl_module Application.compile_env!(:ehosctl, [__MODULE__, :impl])

  @doc "The implementation the configuration chose."
  @spec current() :: module()
  def current, do: @impl_module
end

defmodule Ehosctl.StatePassphraseImpl do
  @moduledoc """
  The `Ehosctl.StatePassphrase` of this machine: one item per installation, its service
  `ehosctl-state-passphrase` and its account the installation's name, in macOS's keychain through
  `security`, or in Linux's Secret Service through `secret-tool` when it is installed.

  The passphrase never reaches a command line. `/bin/sh`'s built-in `printf` writes it from its
  environment, which it unsets before the tool starts, to `security -i` as hexadecimal, or to
  `secret-tool store` on its standard input. The tool prints it back to `ehosctl` alone, on its
  standard output.
  """

  @behaviour Ehosctl.StatePassphrase

  @service "ehosctl-state-passphrase"
  @security "/usr/bin/security"
  # `security` exits with errSecItemNotFound's code when there is no such item.
  @not_found 44

  @impl true
  def where do
    case tool() do
      :security -> "macOS's keychain"
      :secret_tool -> "the Secret Service"
      nil -> nil
    end
  end

  @impl true
  def get(name) do
    case {tool(), run(command(tool(), :get, name, nil))} do
      {nil, _none} -> :none
      {:security, {output, 0}} -> {:ok, String.trim_trailing(output, "\n")}
      {:security, {_output, @not_found}} -> :none
      {:secret_tool, {output, 0}} when output != "" -> {:ok, output}
      {:secret_tool, {"", 1}} -> :none
      {_tool, {_output, status}} -> {:error, "#{where()} did not answer (status #{status})"}
    end
  end

  @impl true
  def put(name, passphrase) do
    put(tool(), name, passphrase)
  end

  # `security find-generic-password -w` prints a password that holds a byte other than printable
  # ASCII in hexadecimal, so such a passphrase would come back as another one.
  defp put(:security, name, passphrase) do
    if printable_ascii?(passphrase),
      do: kept(:security, name, passphrase),
      else:
        {:error,
         "macOS's keychain would give back a passphrase with characters other than " <>
           "printable ASCII in another form"}
  end

  defp put(tool, name, passphrase), do: kept(tool, name, passphrase)

  defp printable_ascii?(text),
    do: for(<<byte <- text>>, reduce: true, do: (ok -> ok and byte in 0x20..0x7E))

  defp kept(tool, name, passphrase) do
    case {tool, run(command(tool, :put, name, passphrase))} do
      {nil, _none} ->
        {:error, :none}

      {_tool, {_output, 0}} ->
        :ok

      {_tool, {output, _status}} ->
        {:error, "#{where()} did not keep it: " <> String.trim(output)}
    end
  end

  @impl true
  def commands(name), do: commands(tool(), EhosPlatform.Shell.word(name))

  defp commands(:security, name),
    do: %{
      read: "security find-generic-password -s #{@service} -a #{name} -w",
      remove: "security delete-generic-password -s #{@service} -a #{name}"
    }

  defp commands(:secret_tool, name),
    do: %{
      read: "secret-tool lookup service #{@service} account #{name}",
      remove: "secret-tool clear service #{@service} account #{name}"
    }

  defp commands(nil, _name), do: nil

  defp tool do
    case Ehosctl.OS.current().type() do
      {:unix, :darwin} -> :security
      {:unix, :linux} -> if Ehosctl.OS.current().find_executable("secret-tool"), do: :secret_tool
      _other -> nil
    end
  end

  defp command(nil, _operation, _name, _passphrase), do: nil

  defp command(:security, :put, name, passphrase),
    do: %{
      script:
        ~s(printf 'add-generic-password -U -s %s -a %s -X %s\\n' "$1" "$2" "$EHOSCTL_SECRET" ) <>
          ~s[| (unset EHOSCTL_SECRET; exec #{@security} -i) 2>&1],
      args: [@service, name],
      env: [{"EHOSCTL_SECRET", Base.encode16(passphrase, case: :lower)}]
    }

  defp command(:security, :get, name, nil),
    do: %{
      script: ~s(#{@security} find-generic-password -s "$1" -a "$2" -w 2>/dev/null),
      args: [@service, name],
      env: []
    }

  defp command(:secret_tool, :put, name, passphrase),
    do: %{
      script:
        ~s[printf '%s' "$EHOSCTL_SECRET" | (unset EHOSCTL_SECRET; ] <>
          ~s[exec secret-tool store --label="$3" service "$1" account "$2") 2>&1],
      args: [@service, name, "ehosctl: the state passphrase of #{name}"],
      env: [{"EHOSCTL_SECRET", passphrase}]
    }

  # An item that is not there is exit 1 with nothing said; exit 2 here is exit 1 with something
  # said, a D-Bus or keyring failure.
  defp command(:secret_tool, :get, name, nil),
    do: %{
      script:
        ~S|exec 3>&1; err=$(secret-tool lookup service "$1" account "$2" 2>&1 1>&3); s=$?; | <>
          ~S|if [ "$s" = 1 ] && [ -n "$err" ]; then exit 2; fi; exit "$s"|,
      args: [@service, name],
      env: []
    }

  defp run(nil), do: nil

  defp run(%{script: script, args: args, env: env}),
    do: Ehosctl.Runner.current().run("/bin/sh", ["-c", script, "sh" | args], env: env)
end
