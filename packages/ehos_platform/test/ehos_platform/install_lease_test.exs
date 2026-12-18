defmodule EhosPlatform.InstallLeaseTest do
  use ExUnit.Case, async: true

  import Hammox

  alias EhosPlatform.CommandRunnerMock
  alias EhosPlatform.InstallLease

  setup :verify_on_exit!

  @moduletag :tmp_dir

  @renewed ~U[2026-12-17 10:00:00.123456Z]
  @spec_held %{holder: "a1b2 emil@laptop", renewed: @renewed, duration: 120}

  setup %{tmp_dir: tmp_dir} do
    home = Path.join(tmp_dir, "ehos")
    File.mkdir_p!(Path.join(home, "acme"))
    File.write!(Path.join([home, "acme", "kubeconfig"]), "{}")

    %{
      opts: [
        server_command: "ehosctl server",
        name_option: "--name",
        runner: CommandRunnerMock,
        home: home,
        name: "acme"
      ]
    }
  end

  test "read/1 gives the holder, the renewal, the duration and the version, or none",
       %{opts: opts} do
    lease = %{
      "kind" => "Lease",
      "metadata" => %{"name" => "ehosctl-install", "resourceVersion" => "17"},
      "spec" => %{
        "holderIdentity" => "a1b2 emil@laptop",
        "renewTime" => "2026-12-17T10:00:00.123456Z",
        "leaseDurationSeconds" => 120
      }
    }

    for {printed, expected} <- [
          {"Warning: something\n" <> Jason.encode!(lease, pretty: true),
           {:ok, %{holder: "a1b2 emil@laptop", renewed: @renewed, duration: 120, version: "17"}}},
          {Jason.encode!(put_in(lease, ["spec"], %{})),
           {:ok, %{holder: nil, renewed: nil, duration: nil, version: "17"}}},
          {"", {:ok, nil}},
          # A line after the JSON that looks like one is something other than the Lease.
          {Jason.encode!(lease, pretty: true) <> "\n{not json}",
           {:error, "kubectl gave something other than the Lease ehos-system/ehosctl-install"}}
        ] do
      expect(CommandRunnerMock, :run, fn "kubectl", args ->
        assert step(args) ==
                 ~w(--request-timeout=10s get lease ehosctl-install -n ehos-system --ignore-not-found -o json)

        {printed, 0}
      end)

      assert InstallLease.read(opts) == expected
    end
  end

  test "create/2 makes ehos-system when it is missing, then the Lease, and gives its version",
       %{opts: opts} do
    test = self()

    for {namespace, made} <- [{"namespace/ehos-system\n", false}, {"", true}] do
      stub(CommandRunnerMock, :run, fn "kubectl", args ->
        case step(args) do
          ["--request-timeout=10s", "get", "namespace" | _] ->
            {namespace, 0}

          ["--request-timeout=10s", "create", "namespace", "ehos-system"] ->
            send(test, :namespace_made)
            {"namespace/ehos-system created\n", 0}

          ["--request-timeout=10s", "create", "-f", path | rest] ->
            assert rest == ["-o", "jsonpath={.metadata.resourceVersion}"]
            send(test, {:created, path |> File.read!() |> Jason.decode!()})
            {"18", 0}
        end
      end)

      assert InstallLease.create(opts, @spec_held) == {:ok, "18"}
      assert_received {:created, manifest}

      assert manifest == %{
               "apiVersion" => "coordination.k8s.io/v1",
               "kind" => "Lease",
               "metadata" => %{"name" => "ehosctl-install", "namespace" => "ehos-system"},
               "spec" => %{
                 "holderIdentity" => "a1b2 emil@laptop",
                 "leaseDurationSeconds" => 120,
                 "renewTime" => "2026-12-17T10:00:00.123456Z"
               }
             }

      if made, do: assert_received(:namespace_made), else: refute_received(:namespace_made)
    end
  end

  test "create/2 is a conflict when a Lease exists", %{opts: opts} do
    stub(CommandRunnerMock, :run, fn "kubectl", args ->
      case step(args) do
        ["--request-timeout=10s", "get", "namespace" | _] ->
          {"namespace/ehos-system\n", 0}

        ["--request-timeout=10s", "create", "-f" | _] ->
          {~s|Error from server (AlreadyExists): leases.coordination.k8s.io "ehosctl-install" already exists\n|,
           1}
      end
    end)

    assert InstallLease.create(opts, @spec_held) == :conflict
  end

  test "replace/3 writes at the version given, frees with no holder, and is a conflict once it changed",
       %{opts: opts} do
    test = self()
    free = %{@spec_held | holder: nil}

    for {spec, printed, expected} <- [
          {@spec_held, {"19", 0}, {:ok, "19"}},
          {free, {"20", 0}, {:ok, "20"}},
          {@spec_held,
           {~s|Error from server (Conflict): Operation cannot be fulfilled on leases.coordination.k8s.io "ehosctl-install": the object has been modified\n|,
            1}, :conflict},
          {@spec_held,
           {~s|Error from server (NotFound): leases.coordination.k8s.io "ehosctl-install" not found\n|,
            1}, :conflict},
          {@spec_held, {"Unable to connect to the server: dial tcp: i/o timeout\n", 1},
           {:error,
            EhosPlatform.Failure.exited(
              "kubectl",
              1,
              "Unable to connect to the server: dial tcp: i/o timeout\n"
            )}}
        ] do
      expect(CommandRunnerMock, :run, fn "kubectl", args ->
        ["--request-timeout=10s", "replace", "-f", path | _] = step(args)
        send(test, {:replaced, path |> File.read!() |> Jason.decode!()})
        printed
      end)

      assert InstallLease.replace(opts, spec, "18") == expected
      assert_received {:replaced, manifest}
      assert manifest["metadata"]["resourceVersion"] == "18"
      assert manifest["spec"]["holderIdentity"] == spec.holder
    end
  end

  defp step(["--kubeconfig", _, "--context", _ | rest]), do: rest
end
