defmodule Ehosctl.BackupPodTest do
  # The pod of `ehosctl server backup` (ehos-tools#1795), with kubectl mocked. What it does in a
  # cluster is in test/cluster/backup_pod_on_a_cluster_test.exs. Not async: it captures stderr.
  use Ehosctl.Case, async: false

  import ExUnit.CaptureIO

  alias Ehosctl.BackupPod
  alias Ehosctl.CommandRunnerMock
  alias Ehosctl.Failure

  doctest Ehosctl.BackupPod

  @moduletag :tmp_dir

  @image "ghcr.io/cloudnative-pg/postgresql:18.6@sha256:abc"
  @label "ehos.empowered.house/backup"
  @run_label "ehos.empowered.house/backup-run"
  @run "0a1b2c3d4e5f6a7b"
  @job "job/ehosctl-backup-0a1b2c3d4e5f6a7b"

  setup %{tmp_dir: dir} do
    File.mkdir_p!(Path.join(dir, "acme"))
    kubeconfig = Path.join([dir, "acme", "kubeconfig"])
    File.write!(kubeconfig, "")
    platform = Ehosctl.Install.platform_options("acme", home: dir, runner: CommandRunnerMock)
    %{platform: platform, kubeconfig: kubeconfig}
  end

  describe "own_database/1" do
    test "takes the database EHOS's chart makes, after a warning of kubectl", %{
      platform: platform
    } do
      mock_kubectl(fn ["get", "deployment", "ehos-governance" | _rest] ->
        {"Warning: a line first\n" <> deployment("ehos-governance-db-app", "uri"), 0}
      end)

      assert BackupPod.own_database(platform) == {:ok, "ehos@sha256:def"}
    end

    test "refuses an address from another Secret or key, a plain one, and none", %{
      platform: platform
    } do
      other = [
        deployment("rds-owner", "url"),
        deployment("ehos-governance-db-app", "password"),
        deployment(%{"name" => "DATABASE_URL", "value" => "postgresql://db.example.com/ehos"}),
        deployment(%{"name" => "OTHER", "value" => "1"}),
        "{}"
      ]

      for deployment <- other do
        mock_kubectl(fn ["get", "deployment" | _rest] -> {deployment, 0} end)

        assert {:error, :refused, %Failure{said: "ehosctl made no backup.", reason: reason}} =
                 BackupPod.own_database(platform)

        assert reason =~ "a database that EHOS's chart did not make"
      end
    end

    test "refuses when there is no Deployment to read it from", %{platform: platform} do
      mock_kubectl(fn ["get", "deployment" | _rest] -> {"", 0} end)

      assert {:error, :refused, %Failure{reason: reason}} = BackupPod.own_database(platform)
      assert reason =~ "no Deployment ehos-governance"
    end

    test "gives what kubectl printed when it fails", %{platform: platform} do
      mock_kubectl(fn _args -> {"connection refused\n", 1} end)

      assert BackupPod.own_database(platform) ==
               {:error, :failed,
                Failure.new("`kubectl` failed with exit status 1.",
                  tool_output: [{"kubectl", "connection refused\n"}]
                )}
    end
  end

  describe "image/1" do
    test "is the image of the primary's postgres container", %{platform: platform} do
      mock_kubectl(fn ["get", "pods", selector | _rest] ->
        assert selector ==
                 "--selector=cnpg.io/cluster=ehos-governance-db,cnpg.io/instanceRole=primary"

        {pods([[{"sidecar", "other"}, {"postgres", @image}]]), 0}
      end)

      assert BackupPod.image(platform) == {:ok, @image}
    end

    test "fails with no primary, and with two", %{platform: platform} do
      for primaries <- [[], [[{"postgres", @image}], [{"postgres", @image}]]] do
        mock_kubectl(fn ["get", "pods" | _rest] -> {pods(primaries), 0} end)

        assert {:error, :failed, %Failure{reason: reason}} = BackupPod.image(platform)
        assert reason == "EHOS's database has no single primary instance now."
      end
    end
  end

  describe "with_pod/5" do
    test "makes the pod, runs the work in it, and removes it", %{platform: platform} do
      test = self()

      stub_kubectl(fn
        ["create", "-f", path] ->
          items = JSON.decode!(File.read!(path))["items"]
          send(test, {:made, Enum.map(items, & &1["metadata"]["name"])})
          {"", 0}

        args ->
          send(test, step(args))
          {"", 0}
      end)

      assert BackupPod.with_pod(platform, @image, &held/0, fn job ->
               send(test, {:work, job})
               :copied
             end) == :copied

      assert ["get job,networkpolicy", {:made, [name, name]} | steps] = received()
      assert name =~ ~r/^ehosctl-backup-[0-9a-f]{16}$/

      assert steps == [
               "wait job/" <> name,
               {:work, "job/" <> name},
               "delete job/" <> name,
               "delete networkpolicy/" <> name
             ]
    end

    test "first removes what earlier backups left, the pod of a policy that is alone too", %{
      platform: platform
    } do
      test = self()

      stub_kubectl(fn
        ["get", "job,networkpolicy", "--selector=" <> @label <> "=true", "-o", "name"] ->
          {"Warning: a line first\njob.batch/ehosctl-backup-a\n" <>
             "networkpolicy.networking.k8s.io/ehosctl-backup-a\n" <>
             "networkpolicy.networking.k8s.io/ehosctl-backup-b\n", 0}

        ["delete" | args] ->
          send(test, args)
          {"", 0}
      end)

      # The Lease is lost during the wait, so no pod is made.
      lost = {:error, :failed, "lost"}

      held = fn ->
        if Process.put(:asked, true), do: lost, else: :ok
      end

      assert BackupPod.with_pod(platform, @image, held, fn _job -> flunk("no work") end) == lost

      waits = ["--ignore-not-found", "--cascade=foreground", "--wait", "--timeout=60s"]

      assert received() == [
               ["job/ehosctl-backup-a", "job/ehosctl-backup-b" | waits],
               ["networkpolicy/ehosctl-backup-a", "networkpolicy/ehosctl-backup-b" | waits]
             ]
    end

    test "keeps the policy of an earlier pod that it could not remove, and does no work", %{
      platform: platform
    } do
      stub_kubectl(fn
        ["get" | _rest] -> {"job.batch/ehosctl-backup-a\n", 0}
        ["delete", "job/ehosctl-backup-a" | _rest] -> {"timed out\n", 1}
      end)

      assert {:error, :failed, _message} =
               BackupPod.with_pod(platform, @image, &held/0, fn _job -> flunk("no work") end)
    end

    test "removes and makes nothing when the Lease was lost before the clean-up", %{
      platform: platform
    } do
      test = self()
      lost = {:error, :failed, "lost"}

      stub_kubectl(fn ["get", "job,networkpolicy" | _rest] ->
        send(test, :listed)
        {"job.batch/ehosctl-backup-of-another\n", 0}
      end)

      # Asked after the list: a name listed while the Lease was held is of an earlier backup.
      held = fn ->
        assert_received :listed
        lost
      end

      assert BackupPod.with_pod(platform, @image, held, fn _job -> flunk("no work") end) == lost
    end

    test "gives the pod its signs of life while it waits for the database", %{
      platform: platform
    } do
      test = self()

      stub_kubectl(fn
        ["exec", _job, "--", "bash", "-c", "touch /tmp/alive"] ->
          send(test, {:sign, self()})
          {"", 0}

        ["wait" | _rest] ->
          assert_receive {:sign, signing}, 1_000
          # It watches this process, which it gives the signs for, so as to end with it.
          assert signing in watchers()
          send(test, {:signing, signing})
          {"", 0}

        _args ->
          {"", 0}
      end)

      work = fn _job -> :copied end
      assert BackupPod.with_pod(platform, @image, &held/0, work, sign_every: 10) == :copied

      assert_received {:signing, signing}
      refute Process.alive?(signing)
    end

    test "waits no longer for a pod once the run may not go on, and removes it", %{
      platform: platform
    } do
      test = self()

      stub_kubectl(fn args ->
        send(test, step(args))

        if hd(args) == "wait",
          do: {"error: timed out waiting for the condition\n", 1},
          else: {"", 0}
      end)

      # The clean-up asks once, and each wait that ended without the pod ready asks again.
      assert BackupPod.with_pod(platform, @image, stopped_after(2), fn _job ->
               flunk("the pod is not ready")
             end) == 143

      assert ["get job,networkpolicy", "create -f", "wait job/" <> name | steps] = received()

      assert steps == [
               "wait job/" <> name,
               "delete job/" <> name,
               "delete networkpolicy/" <> name
             ]
    end

    # Its dump holds locks that the run which took the Lease would wait for.
    test "gives the pod no more signs of life once the Lease is lost", %{platform: platform} do
      test = self()
      lost = :atomics.new(1, [])

      stub_kubectl(fn
        ["exec", job, "--", "bash", "-c", "touch /tmp/alive"] ->
          send(test, {:sign, job})
          {"", 0}

        _args ->
          {"", 0}
      end)

      held = fn ->
        answer = if :atomics.get(lost, 1) == 1, do: {:error, :failed, "lost"}, else: :ok
        send(test, {:asked, answer})
        answer
      end

      work = fn job ->
        assert_receive {:sign, ^job}, 1_000
        :atomics.put(lost, 1, 1)
        # Two refusals: the sign that was on its way before the first one has arrived by then.
        assert_receive {:asked, {:error, :failed, "lost"}}, 1_000
        _signs = received()
        assert_receive {:asked, {:error, :failed, "lost"}}, 1_000
        assert_receive {:asked, {:error, :failed, "lost"}}, 1_000
        refute_received {:sign, _job}
        :copied
      end

      assert BackupPod.with_pod(platform, @image, held, work, sign_every: 10) == :copied
    end

    test "says why the pod did not get ready, does no work, and removes it", %{platform: platform} do
      test = self()

      stub_kubectl(fn args ->
        send(test, step(args))

        case args do
          ["wait" | _rest] -> {"error: timed out waiting for the condition\n", 1}
          ["get", "pods" | _rest] -> {"ehosctl-backup-x 0/1 ImagePullBackOff\n", 0}
          _other -> {"", 0}
        end
      end)

      assert BackupPod.with_pod(platform, @image, &held/0, fn _job -> flunk("there is no pod") end) ==
               {:error, :failed,
                Failure.new("The pod of the backup did not get ready, so ehosctl made no backup.",
                  reason: "The pod did not start, or EHOS's database did not answer it.",
                  tool_output: [
                    {"kubectl", "error: timed out waiting for the condition\n"},
                    {"kubectl get pods", "ehosctl-backup-x 0/1 ImagePullBackOff\n"}
                  ]
                )}

      assert ["delete job/ehosctl-backup-" <> run, "delete networkpolicy/ehosctl-backup-" <> run] =
               Enum.take(received(), -2)
    end

    test "removes the pod when the work raises", %{platform: platform} do
      test = self()

      stub_kubectl(fn args ->
        send(test, step(args))
        {"", 0}
      end)

      assert_raise RuntimeError, "disk full", fn ->
        BackupPod.with_pod(platform, @image, &held/0, fn _job -> raise "disk full" end)
      end

      assert ["delete job/ehosctl-backup-" <> run, "delete networkpolicy/ehosctl-backup-" <> run] =
               Enum.take(received(), -2)
    end

    test "keeps the answer of the work, and warns, when the pod is not removed after it", %{
      platform: platform
    } do
      worked = :atomics.new(1, [])

      stub_kubectl(fn
        ["delete" | _rest] -> {"no answer\n", :atomics.get(worked, 1)}
        _args -> {"", 0}
      end)

      warning =
        capture_io(:stderr, fn ->
          assert BackupPod.with_pod(platform, @image, &held/0, fn _job ->
                   :atomics.put(worked, 1, 1)
                   :copied
                 end) == :copied
        end)

      assert Regex.replace(~r/[0-9a-f]{16}/, warning, "RUN") == """
             ! ehosctl could not remove the pod of the backup, ehos-system/ehosctl-backup-RUN.
               The pod ends by itself in about 2 minutes. The next backup removes what is left of it.
             """
    end
  end

  describe "manifest/2" do
    test "has the policy before the Job, both with the label the clean-up finds" do
      assert [policy, job] = BackupPod.manifest(@image, @run)["items"]
      assert {policy["kind"], job["kind"]} == {"NetworkPolicy", "Job"}

      for object <- [policy, job] do
        assert object["metadata"] == %{
                 "name" => "ehosctl-backup-" <> @run,
                 "namespace" => "ehos-system",
                 "labels" => %{@label => "true", @run_label => @run}
               }
      end
    end

    test "lets the pod reach DNS and the database alone" do
      [policy, _job] = BackupPod.manifest(@image, @run)["items"]
      assert policy["spec"]["podSelector"] == %{"matchLabels" => %{@run_label => @run}}
      assert policy["spec"]["policyTypes"] == ["Ingress", "Egress"]
      refute Map.has_key?(policy["spec"], "ingress")

      assert for(
               %{"to" => [to], "ports" => ports} <- policy["spec"]["egress"],
               do: {to["podSelector"]["matchLabels"], Enum.map(ports, & &1["port"])}
             ) == [
               {%{"k8s-app" => "kube-dns"}, [53, 53]},
               {%{"cnpg.io/cluster" => "ehos-governance-db"}, [5432]}
             ]
    end

    test "gives the pod the labels the database admits, and not the name EHOS's Service selects" do
      assert job()["template"]["metadata"]["labels"] == %{
               "app.kubernetes.io/instance" => "ehos",
               "app.kubernetes.io/component" => "governance",
               @label => "true",
               @run_label => @run
             }
    end

    test "runs the image once, as nobody, with no token, and nothing to write to but /tmp" do
      pod = job()["template"]["spec"]
      [container] = pod["containers"]

      assert {job()["backoffLimit"], pod["restartPolicy"], pod["automountServiceAccountToken"]} ==
               {0, "Never", false}

      assert %{"runAsNonRoot" => true, "runAsUser" => 65_534} = pod["securityContext"]

      assert container["securityContext"] == %{
               "allowPrivilegeEscalation" => false,
               "readOnlyRootFilesystem" => true,
               "capabilities" => %{"drop" => ["ALL"]}
             }

      assert container["image"] == @image
      assert container["resources"]["limits"]["memory"] == "512Mi"
    end

    test "only waits in the container, so that no dump reaches the pod's log" do
      [container] = job()["template"]["spec"]["containers"]
      refute inspect(container["command"]) =~ ~r/pg_dump|psql|DATABASE_URL/
    end

    test "takes the connection from the environment, so that no argument shows the password" do
      [container] = job()["template"]["spec"]["containers"]

      assert for(
               %{"name" => name, "valueFrom" => %{"secretKeyRef" => from}} <- container["env"],
               do: {name, from["name"], from["key"]}
             ) == [
               {"PGHOST", "ehos-governance-db-app", "host"},
               {"PGPORT", "ehos-governance-db-app", "port"},
               {"PGDATABASE", "ehos-governance-db-app", "dbname"},
               {"PGUSER", "ehos-governance-db-app", "username"},
               {"PGPASSWORD", "ehos-governance-db-app", "password"}
             ]
    end

    test "is ready once the database answers it" do
      [container] = job()["template"]["spec"]["containers"]
      assert container["readinessProbe"]["exec"]["command"] == ["pg_isready", "--quiet"]
    end

    test "mounts the certificate of the database's CA without its key, and holds the server to it" do
      spec = job()["template"]["spec"]
      [container] = spec["containers"]

      assert List.last(spec["volumes"])["secret"] == %{
               "secretName" => "ehos-governance-db-ca",
               "items" => [%{"key" => "ca.crt", "path" => "ca.crt"}]
             }

      assert %{"name" => "PGSSLMODE", "value" => "verify-full"} in container["env"]
    end
  end

  test "has the server drop the dump of a pod that ended, also while the dump waits for a lock" do
    [container] = job()["template"]["spec"]["containers"]

    assert %{"name" => "PGOPTIONS", "value" => "-c client_connection_check_interval=10s"} in container[
             "env"
           ]
  end

  describe "migration/2" do
    test "is the last migration, after a warning of kubectl", %{platform: platform} do
      mock_kubectl(fn ["exec", @job, "--", "bash", "-c", query] ->
        assert query =~ "SELECT max(version) FROM schema_migrations"
        {"Warning: a line first\n20261214101500\n", 0}
      end)

      assert BackupPod.migration(platform, @job) == {:ok, "20261214101500"}
    end

    test "gives its programs no address of the database, which holds the password", %{
      platform: platform
    } do
      mock_kubectl(fn ["exec", _job, "--", "bash", "-c", query] ->
        refute query =~ ~r/DATABASE_URL|PGPASSWORD/
        {"20261214101500\n", 0}
      end)

      assert BackupPod.migration(platform, @job) == {:ok, "20261214101500"}
    end

    test "is given up when the database does not answer, so the Lease is not kept", %{
      platform: platform
    } do
      expect(CommandRunnerMock, :run_bounded, fn "kubectl", _args, 30_000 ->
        {:error, :timeout}
      end)

      assert BackupPod.migration(platform, @job) ==
               {:error, :failed,
                Failure.new("The cluster or EHOS's database gave no answer in time.",
                  reason:
                    "ehosctl stopped waiting, so that it does not block other ehosctl commands.",
                  advice:
                    "Make sure that ehosctl server tunnel is open, then run the command again."
                )}
    end

    test "fails when the database names none", %{platform: platform} do
      mock_kubectl(fn ["exec" | _rest] -> {"\n", 0} end)

      assert {:error, :failed, "EHOS's database names no migration" <> _} =
               BackupPod.migration(platform, @job)
    end
  end

  test "dump/2 runs pg_dump through kubectl exec in the pod, with no terminal", %{
    platform: platform,
    kubeconfig: kubeconfig,
    tmp_dir: dir
  } do
    kubectl = Path.join(dir, "kubectl")
    File.write!(kubectl, "")
    stub(Ehosctl.OSMock, :find_executable, fn "mise" -> "/mise" end)
    stub(Ehosctl.RunnerMock, :run, fn "/mise", ["which", "kubectl" | _], _ -> {kubectl, 0} end)

    assert {:ok, command} = BackupPod.dump(platform, @job)
    {script, command} = List.pop_at(command, -1)

    assert command ==
             [kubectl, "--kubeconfig", kubeconfig, "--context", "ehos-acme"] ++
               ~w(--namespace ehos-system exec #{@job} -- bash -c)

    assert script =~ "pg_dump --format=custom |"
  end

  test "sum/1 takes one line, and neither two nor a cut one" do
    line = "ehos-sha256 " <> String.duplicate("0a", 32) <> "\n"
    assert BackupPod.sum(line <> line) == :error
    assert BackupPod.sum("ehos-sha256 0a0a\n") == :error
    assert BackupPod.sum("ehos-sha256 \n" <> line) == :error
  end

  defp held, do: :ok

  # Yes for `yes` times, then a stop.
  defp stopped_after(yes) do
    asked = :counters.new(1, [])

    fn ->
      :counters.add(asked, 1, 1)
      if :counters.get(asked, 1) > yes, do: 143, else: :ok
    end
  end

  # The processes that watch this one. Others come and go, such as that of a file it writes.
  defp watchers do
    {:monitored_by, watchers} = Process.info(self(), :monitored_by)
    watchers
  end

  defp job do
    [_policy, job] = BackupPod.manifest(@image, @run)["items"]
    job["spec"]
  end

  defp deployment(secret, key),
    do:
      deployment(%{
        "name" => "DATABASE_URL",
        "valueFrom" => %{"secretKeyRef" => %{"name" => secret, "key" => key}}
      })

  defp deployment(env) do
    migrate = %{
      "name" => "migrate",
      "image" => "ehos@sha256:def",
      "env" => [%{"name" => "PORT", "value" => "1"}, env]
    }

    JSON.encode!(%{"spec" => %{"template" => %{"spec" => %{"initContainers" => [migrate]}}}})
  end

  defp pods(pods) do
    items =
      for containers <- pods do
        containers = for {name, image} <- containers, do: %{"name" => name, "image" => image}
        %{"spec" => %{"containers" => containers}}
      end

    JSON.encode!(%{"items" => items})
  end

  # What kubectl does, in two words.
  defp step([verb, what | _rest]), do: "#{verb} #{what}"

  defp received do
    receive do
      step -> [step | received()]
    after
      0 -> []
    end
  end

  defp mock_kubectl(answer),
    do:
      expect(CommandRunnerMock, :run_bounded, fn "kubectl", args, _limit ->
        args |> command() |> answer.()
      end)

  defp stub_kubectl(answer),
    do:
      stub(CommandRunnerMock, :run_bounded, fn "kubectl", args, _limit ->
        args |> command() |> answer.()
      end)

  # The arguments after those that name the cluster, the namespace and the time limit.
  defp command([option, _value | rest]) when option in ~w(--kubeconfig --context --namespace),
    do: command(rest)

  defp command(["--request-timeout=" <> _time | rest]), do: command(rest)
  defp command(args), do: args
end
