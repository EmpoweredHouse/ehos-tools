defmodule Ehosctl.Cluster do
  @moduledoc """
  A local cluster with EHOS for the tests tagged `:cluster`, which `mix check` leaves out.
  `mix test --only cluster` runs them, with EHOSCTL_CLUSTER_KUBECONFIG naming the kubeconfig of a
  cluster that was made for them. They run the real kubectl, and change what is in that cluster.
  """

  import ExUnit.Assertions

  @namespace "ehos-system"
  @installation "judge"

  @doc "The kubeconfig EHOSCTL_CLUSTER_KUBECONFIG names. Raises when there is none."
  @spec kubeconfig!() :: Path.t()
  def kubeconfig! do
    System.get_env("EHOSCTL_CLUSTER_KUBECONFIG") ||
      raise "EHOSCTL_CLUSTER_KUBECONFIG names no kubeconfig: give the one of a cluster with " <>
              "EHOS that was made for this test"
  end

  @doc "The name of the installation `home!/2` makes."
  @spec installation() :: String.t()
  def installation, do: @installation

  @doc """
  A home directory in `dir` that knows the cluster of `kubeconfig` as the installation
  `installation/0`: ehosctl reads the kubeconfig there, under the context it gives that name.
  """
  @spec home!(Path.t(), Path.t()) :: Path.t()
  def home!(dir, kubeconfig) do
    home = Path.join(dir, "home")
    installation = Path.join([home, ".ehos", @installation])
    File.mkdir_p!(installation)
    copy = Path.join(installation, "kubeconfig")

    # Not a plain copy: a path in a kubeconfig, such as that of a certificate, starts at its folder.
    File.touch!(copy)
    File.chmod!(copy, 0o600)
    File.write!(copy, kubectl!(kubeconfig, ~w(config view --raw --flatten)))
    context = copy |> kubectl!(~w(config current-context)) |> String.trim()
    kubectl!(copy, ["config", "rename-context", context, "ehos-" <> @installation])
    File.write!(Path.join(installation, "installation.json"), ~s({"provider":"gcp"}))
    # By this file ehosctl knows that the installation has a server.
    File.write!(Path.join(installation, "server.tfvars.json"), "{}")
    home
  end

  @doc "What kubectl prints for `args` in EHOS's namespace. Fails the test when it fails."
  @spec kubectl!(Path.t(), [String.t()]) :: String.t()
  def kubectl!(kubeconfig, args) do
    {printed, status} =
      System.cmd(
        program("kubectl"),
        ["--kubeconfig", kubeconfig, "--namespace", @namespace | args],
        stderr_to_stdout: true
      )

    assert status == 0, "kubectl #{hd(args)} failed with #{status}:\n#{printed}"
    printed
  end

  @doc "The pod of EHOS's database that takes writes, and the image it runs."
  @spec database!(Path.t()) :: %{primary: String.t(), image: String.t()}
  def database!(kubeconfig) do
    get = fn path ->
      kubectl!(kubeconfig, [
        "get",
        "pods",
        "--selector=cnpg.io/cluster=ehos-governance-db,cnpg.io/instanceRole=primary",
        "--output=jsonpath={.items[0]" <> path <> "}"
      ])
    end

    %{
      primary: get.(".metadata.name"),
      image: get.(~S|.spec.containers[?(@.name=="postgres")].image|)
    }
  end

  @typedoc "The cluster: its kubeconfig, and the pod of EHOS's database that takes writes."
  @type t :: %{
          :kubeconfig => Path.t(),
          :primary => String.t(),
          optional(atom()) => term()
        }

  @doc "The program and arguments that run `command` beside EHOS's database, in its pod."
  @spec exec(t(), [String.t()]) :: [String.t(), ...]
  def exec(cluster, command) do
    [program("kubectl"), "--kubeconfig", cluster.kubeconfig, "--namespace", @namespace] ++
      ["exec", cluster.primary, "--container=postgres", "--" | command]
  end

  @doc """
  Holds a table of EHOS's database against every reader, pg_dump among them, until `unlocked/1`,
  for ten minutes at most: a dump then waits in its middle. The table is the first by name but the
  one of the migrations, which the backup itself reads. Returns once the database gave the lock.
  """
  @spec locked(t()) :: Task.t()
  def locked(cluster) do
    lock = """
    DO $$ BEGIN EXECUTE format('LOCK TABLE %I.%I IN ACCESS EXCLUSIVE MODE', 'public',
      (SELECT min(tablename::text) FROM pg_tables
       WHERE schemaname = 'public' AND tablename <> 'schema_migrations')); END $$
    """

    [kubectl | args] = exec(cluster, psql("BEGIN; #{lock}; SELECT pg_sleep(600)"))
    lock = Task.async(fn -> System.cmd(kubectl, args, stderr_to_stdout: true) end)
    eventually(30, fn -> locks(cluster) > 0 end)
    lock
  end

  defp locks(cluster),
    do:
      count(
        cluster,
        "SELECT count(*) FROM pg_locks JOIN pg_stat_activity USING (pid) " <>
          "WHERE locktype = 'relation' AND mode = 'AccessExclusiveLock' AND granted " <>
          "AND query LIKE '%pg_sleep(600)%' AND pid <> pg_backend_pid()"
      )

  @doc "Ends what `locked/1` holds."
  @spec unlocked(t()) :: :ok
  def unlocked(cluster) do
    sql =
      "SELECT pg_terminate_backend(pid) FROM pg_stat_activity " <>
        "WHERE query LIKE '%pg_sleep(600)%' AND pid <> pg_backend_pid()"

    [kubectl | args] = exec(cluster, psql(sql))
    {_printed, 0} = System.cmd(kubectl, args)
    :ok
  end

  @doc "How many pg_dump EHOS's database serves now."
  @spec dumps(t()) :: non_neg_integer()
  def dumps(cluster),
    do:
      count(
        cluster,
        "SELECT count(*) FROM pg_stat_activity WHERE application_name = 'pg_dump'"
      )

  defp count(cluster, sql) do
    [kubectl | args] = exec(cluster, psql(sql))
    {count, 0} = System.cmd(kubectl, args)
    count |> String.trim() |> String.to_integer()
  end

  defp psql(sql), do: ["psql", "-U", "postgres", "-At", "-c", sql, "ehos"]

  @doc "The names of the objects that `args` of `kubectl get` select, such as `job.batch/shop`."
  @spec objects(Path.t(), [String.t()]) :: [String.t()]
  def objects(kubeconfig, args) do
    kubeconfig
    |> kubectl!(["get", "--output=name", "--ignore-not-found" | args])
    |> String.split("\n", trim: true)
    |> Enum.filter(&(&1 =~ "/"))
  end

  @doc """
  Runs the Elixir code `run` with `argv` in a VM of its own, which a test can kill, on the code of
  `dev`, whose ways out are the real ones, with `home` as the home directory. A port, whose
  messages come to the caller.
  """
  @spec process(String.t(), [String.t()], Path.t()) :: port()
  def process(run, argv, home) do
    {_printed, 0} = System.cmd("mix", ["compile"], env: [{"MIX_ENV", "dev"}])
    elixir = Path.expand("../../bin/elixir", :code.lib_dir(:elixir))
    erlang = Path.join(:code.root_dir(), "bin")
    code = Enum.flat_map(Path.wildcard("_build/dev/lib/*/ebin"), &["-pa", &1])
    # What mise installed is under the person's own home, not the test's.
    mise = System.get_env("MISE_DATA_DIR") || Path.expand("~/.local/share/mise")

    env = %{
      "HOME" => home,
      "MISE_DATA_DIR" => mise,
      "PATH" => erlang <> ":" <> System.fetch_env!("PATH")
    }

    Port.open({:spawn_executable, elixir}, [
      :binary,
      :exit_status,
      :stderr_to_stdout,
      args: code ++ ["-e", run, "--" | argv],
      env: Enum.map(env, fn {name, value} -> {~c"#{name}", ~c"#{value}"} end)
    ])
  end

  @doc "Kills the VM of `process/3`, as `kill -KILL` does."
  @spec kill!(port()) :: :ok
  def kill!(process), do: signal!(process, "-KILL")

  @doc "Stops the VM of `process/3`, as `kill` does."
  @spec stop!(port()) :: :ok
  def stop!(process), do: signal!(process, "-TERM")

  defp signal!(process, signal) do
    {:os_pid, pid} = Port.info(process, :os_pid)
    {_printed, 0} = System.cmd("kill", [signal, Integer.to_string(pid)])
    :ok
  end

  @doc "Waits until `check` returns true, asked once a second for `seconds`, or fails the test."
  @spec eventually(non_neg_integer(), (-> boolean())) :: :ok
  def eventually(seconds, check) do
    cond do
      check.() ->
        :ok

      seconds <= 0 ->
        flunk("it did not happen in time")

      true ->
        Process.sleep(1_000)
        eventually(seconds - 1, check)
    end
  end

  @doc "The path of the program `name`. Fails the test when it is not on the PATH."
  @spec program(String.t()) :: Path.t()
  def program(name), do: System.find_executable(name) || flunk("#{name} is not on the PATH")
end
