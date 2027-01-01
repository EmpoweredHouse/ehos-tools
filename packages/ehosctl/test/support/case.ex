defmodule Ehosctl.Case do
  @moduledoc """
  `ExUnit.Case` with the mocks of ehosctl's ways out (T-20) imported and verified on exit. Each
  test starts with an empty environment (`Ehosctl.SystemEnv`), which one that needs a variable
  gives with `stub_env/1`; this machine's answers to `Ehosctl.OS`, its real `Ehosctl.Clock` and
  its real disk (`Ehosctl.FileSystem`), which one that must say them stubs or expects; no terminal with nothing typed
  (`Ehosctl.Terminal`); `Ehosctl.FakeKeychain` as the system's keychain
  (`Ehosctl.SystemKeychain`); no keychain for a state passphrase (`Ehosctl.StatePassphrase`); a stop
  that never comes (`Ehosctl.Stop`); and a current directory in no
  repository and of no application (`Ehosctl.Here`).
  `Ehosctl.Runner` and `Ehosctl.Browser` have no default: a test that
  runs a program or opens a page says so. `ehosctl/2` runs a command line and returns its exit
  code, stdout and stderr, and fails when they hold a date or an empty value not in `Ehosctl.Output`'s
  form (`refute_raw_values/3`), or text outside its shapes (`assert_shaped/2`); a test that is
  not async gets it.
  """

  use ExUnit.CaseTemplate

  using opts do
    helpers = [
      change_config_while_locked: 2,
      kit_compared: 1,
      stub_browser: 1,
      stub_env: 1,
      stub_home: 1,
      stub_now: 1,
      stub_virtual_clock: 0
    ]

    helpers = if opts[:async], do: helpers, else: [{:ehosctl, 2} | helpers]

    quote do
      import Hammox

      import Ehosctl.Case, only: unquote(helpers)

      setup :verify_on_exit!
    end
  end

  setup do
    Hammox.stub_with(Ehosctl.OSMock, Ehosctl.OSImpl)
    Hammox.stub_with(Ehosctl.ClockMock, Ehosctl.ClockImpl)
    # T-58: the installation's Lease is always free, unless a test says otherwise.
    Hammox.stub(Ehosctl.ClusterLeaseMock, :read, fn _platform -> {:ok, nil} end)
    Hammox.stub(Ehosctl.ClusterLeaseMock, :create, fn _platform, _spec -> {:ok, "1"} end)

    Hammox.stub(Ehosctl.ClusterLeaseMock, :replace, fn _platform, _spec, _version ->
      {:ok, "2"}
    end)

    # T-64: the keys are those of the last recovery kit, unless a test says otherwise.
    Hammox.stub(Ehosctl.RecoveryCheckMock, :read, fn _platform -> same_keys() end)
    Hammox.stub_with(Ehosctl.FileSystemMock, Ehosctl.FileSystemImpl)
    Hammox.stub(Ehosctl.TerminalMock, :gets, fn _prompt -> nil end)
    Hammox.stub(Ehosctl.TerminalMock, :read_input, fn _count -> :eof end)
    Hammox.stub(Ehosctl.TerminalMock, :input_terminal?, fn -> false end)
    Hammox.stub(Ehosctl.TerminalMock, :output_terminal?, fn -> false end)
    Hammox.stub(Ehosctl.TerminalMock, :error_terminal?, fn -> false end)
    Hammox.stub(Ehosctl.SystemKeychainMock, :backend, fn -> Ehosctl.FakeKeychain end)
    Hammox.stub(Ehosctl.StatePassphraseMock, :get, fn _name -> :none end)
    Hammox.stub(Ehosctl.StatePassphraseMock, :put, fn _name, _passphrase -> {:error, :none} end)
    Hammox.stub(Ehosctl.StatePassphraseMock, :where, fn -> nil end)
    Hammox.stub(Ehosctl.HereMock, :here, &Ehosctl.Here.nowhere/0)
    Hammox.stub(Ehosctl.StopMock, :arm, fn -> :ok end)
    Hammox.stub(Ehosctl.StoppingMock, :holding, fn _keeper, _free -> make_ref() end)
    Hammox.stub(Ehosctl.StoppingMock, :released, fn _ref -> :ok end)
    Hammox.stub(Ehosctl.StatePassphraseMock, :commands, fn _name -> nil end)
    stub_env(%{})
  end

  @doc """
  Answers a comparison of the keys with the last recovery kit with `check`, the fields of an
  `EhosPlatform.RecoveryCheck`, and sends the test `{:compared, opts}`.
  """
  @spec kit_compared(map()) :: module()
  def kit_compared(check) do
    test = self()

    Hammox.stub(Ehosctl.RecoveryCheckMock, :read, fn opts ->
      send(test, {:compared, opts})
      struct!(EhosPlatform.RecoveryCheck, check)
    end)
  end

  defp same_keys do
    hash = String.duplicate("a", 64)
    hashes = %{"openbao-current" => hash, "second-factor" => hash}

    %EhosPlatform.RecoveryCheck{
      record: {:ok, %{written_at: ~U[2026-12-28 10:00:00Z], hashes: hashes}},
      keys: {:ok, hashes}
    }
  end

  @doc """
  The options a fake platform was given, without `:held`: each install is given one, and it
  answers that the installation's Lease is held (T-58).
  """
  @spec without_held(keyword()) :: keyword()
  def without_held(opts) do
    :ok = Keyword.fetch!(opts, :held).()
    Keyword.delete(opts, :held)
  end

  @doc "Makes `browse`, a function of the URL, the browser `Ehosctl.Browser` opens a page in."
  @spec stub_browser((String.t() -> term())) :: :ok
  def stub_browser(browse) do
    Hammox.stub(Ehosctl.BrowserMock, :open, fn url, _opts ->
      browse.(url)
      :ok
    end)

    :ok
  end

  @doc """
  Makes `Ehosctl.Clock` a clock whose waits take no time: its monotonic time starts at 0, and the
  time of day at the real one's whole second, and both move on only by what it is told to sleep,
  so a wait of ten minutes is read at once, and passes.
  """
  @spec stub_virtual_clock() :: :ok
  def stub_virtual_clock do
    {:ok, clock} = Agent.start_link(fn -> 0 end)
    started = DateTime.truncate(DateTime.utc_now(), :second)
    Hammox.stub(Ehosctl.ClockMock, :monotonic, fn -> Agent.get(clock, & &1) end)

    Hammox.stub(Ehosctl.ClockMock, :now, fn ->
      DateTime.add(started, Agent.get(clock, & &1), :millisecond)
    end)

    Hammox.stub(Ehosctl.ClockMock, :sleep, fn ms -> Agent.update(clock, &(&1 + ms)) end)
    :ok
  end

  @doc """
  Holds `config.json.lock` in `dir` in another process until a command waits for it, then
  writes the configuration `change` returns, as another command at the same moment would, and
  lets the lock go. Returns that process, for `Task.await/1` after the command.

  The wait is seen as the command's first `Ehosctl.Clock` sleep, which this stubs for the rest of
  the test: a command that sleeps before it waits for the lock is not one to test with it.
  """
  @spec change_config_while_locked(Path.t(), (-> Ehosctl.Config.t())) :: Task.t()
  def change_config_while_locked(dir, change) do
    test = self()
    File.mkdir_p!(dir)

    holder =
      Task.async(fn ->
        Ehosctl.FileLock.with_lock(Ehosctl.Config.path(dir) <> ".lock", "the test holds it", fn ->
          send(test, :locked)

          receive do
            :waiting -> Ehosctl.Config.write(change.(), dir)
          end
        end)
      end)

    Hammox.stub(Ehosctl.ClockMock, :sleep, fn ms ->
      send(holder.pid, :waiting)
      Process.sleep(ms)
    end)

    receive do
      :locked -> holder
    after
      5_000 -> raise "the test could not take #{Ehosctl.Config.path(dir)}.lock"
    end
  end

  @doc "Makes `home` the user's home directory, as `Ehosctl.OS` gives it."
  @spec stub_home(Path.t()) :: :ok
  def stub_home(home) do
    Hammox.stub(Ehosctl.OSMock, :home, fn -> home end)
    :ok
  end

  @doc "Makes the environment `env`, a map of names to values, for this test's processes."
  @spec stub_env(%{String.t() => String.t()}) :: :ok
  def stub_env(env) do
    Hammox.stub(Ehosctl.SystemEnvMock, :all, fn -> env end)
    Hammox.stub(Ehosctl.SystemEnvMock, :get, &Map.get(env, &1))
    :ok
  end

  @doc "Makes `now` the time of day `Ehosctl.Clock` gives."
  @spec stub_now(DateTime.t()) :: :ok
  def stub_now(now) do
    Hammox.stub(Ehosctl.ClockMock, :now, fn -> now end)
    :ok
  end

  @doc """
  Runs `argv` with `opts`, returning `{exit code, stdout, stderr}`. It captures stderr, which is
  one device for every process, so only a test that is not async imports it.
  """
  @spec ehosctl([String.t()], keyword()) :: {non_neg_integer(), String.t(), String.t()}
  def ehosctl(argv, opts) do
    {{code, stdout}, stderr} =
      ExUnit.CaptureIO.with_io(:stderr, fn ->
        ExUnit.CaptureIO.with_io(fn -> Ehosctl.CLI.main(argv, opts) end)
      end)

    refute_raw_values(argv, stdout, stderr)
    assert_shaped(argv, {stdout, stderr})
    {code, stdout, stderr}
  end

  @doc """
  Fails when what `argv` printed for a person holds a date that did not go through
  `Ehosctl.Output.date/1` (ISO 8601, or `2026-10-16 14:02`), or an empty value in a form other
  than `Ehosctl.Output.none/0`'s (`(none)`, `(not set)`), as T-28 asks: `ehosctl/2` checks every
  command it runs. `--json` keeps EHOS's values, and `logs` prints each line with the time its
  application wrote, to the nanosecond.
  """
  @spec refute_raw_values([String.t()], String.t(), String.t()) :: :ok
  def refute_raw_values(argv, stdout, stderr) do
    raw =
      if "--json" in argv or List.first(argv) == "logs",
        do: [],
        else:
          for(text <- [stdout, stderr], line <- String.split(text, "\n"), raw?(line), do: line)

    if raw != [] do
      raise ExUnit.AssertionError,
        message:
          "ehosctl #{Enum.join(argv, " ")} printed a date not through Output.date/1, or an " <>
            "empty value not as Output.none/0:\n" <> Enum.join(raw, "\n")
    end

    :ok
  end

  @doc """
  Fails when what `argv` printed for a person, `{stdout, stderr}`, breaks a rule of the shapes
  of T-60 (`Ehosctl.Shapes`), unless its command is exempt for good. `--json` is for scripts, and
  keeps none of them; a document `call` or `graph` prints as JSON keeps none on stdout. A judged
  run counts as its command's (`Ehosctl.Shapes.refute_unjudged/1`).
  """
  @spec assert_shaped([String.t()], {String.t(), String.t()}) :: :ok
  def assert_shaped(argv, {stdout, stderr}) do
    {exemption, path} = Ehosctl.Shapes.exemption(argv, stdout)

    broken =
      case exemption do
        :permanent -> []
        # A document's stdout is another's JSON; what the command says beside it is still its own.
        :document -> Ehosctl.Shapes.broken("", stderr, path)
        _judged -> Ehosctl.Shapes.broken(stdout, stderr, path)
      end

    case exemption do
      :permanent ->
        :ok

      judged when judged in [nil, :document] and broken == [] ->
        Ehosctl.Shapes.judged(path)

      _judged ->
        raise ExUnit.AssertionError,
          message:
            "ehosctl #{Enum.join(argv, " ")} printed outside the shapes of T-60 " <>
              "(Ehosctl.Shapes):\n" <> Enum.join(broken, "\n")
    end
  end

  defp raw?(line),
    do: line =~ ~r/\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}/ or line =~ ~r/\(none\)|\(not set\)/
end
