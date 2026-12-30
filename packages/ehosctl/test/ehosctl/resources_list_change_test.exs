defmodule Ehosctl.ResourcesListChangeTest do
  # eh-os D-192: `ehosctl resources mark-gone` and `remove-database` change one entry of the list
  # of databases outside the installation and install the EHOS that runs again.
  # Not async: capture_io(:stderr) captures stderr for every process.
  use Ehosctl.Case, async: false

  alias Ehosctl.FakeGitHub

  @moduletag :tmp_dir

  @env %{"GHCR_TOKEN" => "ghp_token", "EHOS_STATE_PASSPHRASE" => "a passphrase of 16+"}
  @host "ehos.acme.example.org"
  @image "ghcr.io/empoweredhouse/ehos@sha256:" <> String.duplicate("b", 64)
  @chart "oci://ghcr.io/empoweredhouse/charts/ehos@sha256:" <> String.duplicate("c", 64)
  @digest "sha256:" <> String.duplicate("b", 64)
  @running %{"version" => "0.30.0", "image" => @image, "chart" => @chart}
  # The first EHOS with the role `ei`.
  @with_role %{@running | "version" => "0.52.0"}
  @on_acme ~w(--installation acme --yes)

  # In place of `EhosPlatform.Install`: answers what runs as the test puts it, and says what it
  # was asked to render, install and delete.
  defmodule Platform do
    @moduledoc false

    def installed(opts) do
      send(self(), {:installed, opts})
      Process.get({__MODULE__, :installed})
    end

    def mark(opts) do
      with {:ok, installed} <- installed(opts), do: {:ok, installed.mark}
    end

    def render_running(opts) do
      send(self(), {:render, opts})
      Process.get({__MODULE__, :rendered}, {:ok, "---\n"})
    end

    def server(opts) do
      # T-58: another run a test starts while this one installs, under its Lease.
      with during when during != nil <- Process.delete({__MODULE__, :during}),
           do: send(self(), {:during, during.()})

      send(self(), {:server, Ehosctl.Case.without_held(opts)})

      case Process.get({__MODULE__, :server}) do
        nil ->
          dir = opts[:home] |> Path.expand() |> Path.join(opts[:name])
          File.write!(Path.join(dir, "install.json"), ~s({"host":"ehos.acme.example.org"}))
          File.write!(Path.join(dir, "ca.crt"), Process.get({__MODULE__, :ca}))

          {:ok,
           %EhosPlatform.Report{outcome: "EHOS is running at https://ehos.acme.example.org."}}

        refused ->
          refused
      end
    end

    def external_secret(opts, name) do
      send(self(), {:read_secret, opts, name})

      Process.get(
        {__MODULE__, :secret},
        {:ok, %{"metadata" => %{"uid" => "5f1c", "resourceVersion" => "41"}}}
      )
    end

    def delete_external_secret(opts, name, held) do
      send(self(), {:delete_secret, opts, name, held})
      # T-58: what the Lease answers just before the delete.
      send(self(), {:held_at_delete, opts[:held].()})
      Process.get({__MODULE__, :deleted}, {:ok, :deleted})
    end
  end

  setup %{tmp_dir: dir} do
    github = FakeGitHub.start()
    FakeGitHub.releases(github, "EmpoweredHouse/eh-os", [release("0.52.0"), release("0.30.0")])

    %{cert: der} = :public_key.pkix_test_root_cert(~c"EHOS CA", [])
    Process.put({Platform, :ca}, :public_key.pem_encode([{:Certificate, der, :not_encrypted}]))
    stub_env(@env)

    opts = [
      install: Platform,
      runner: Ehosctl.CommandRunnerMock,
      home: Path.join(dir, "ehos"),
      config_dir: Path.join(dir, "config")
    ]

    File.mkdir_p!(Path.join(opts[:home], "acme"))
    File.write!(Path.join([opts[:home], "acme", "server.tfvars.json"]), "{}")
    File.write!(Path.join([opts[:home], "acme", "installation.json"]), ~s({"provider": "oci"}))
    File.write!(Path.join([opts[:home], "acme", "kubeconfig"]), "{}")

    runs([listed("audit"), listed("ledger")])
    %{opts: opts}
  end

  for command <- ~w(mark-gone remove-database) do
    # Helm would otherwise stop the role, and give it another pseudonym key.
    test "resources #{command} keeps the role ei and the names of the Secrets with its keys", %{
      opts: opts
    } do
      own = %{
        "ei.pseudonymKey.existingSecret" => "office-pseudonyms",
        "ei.cursorKey.existingSecret" => "office-cursors"
      }

      runs([listed("ledger")], %{running: @with_role, ei: true, own_secrets: own})

      assert {0, _stdout, _stderr} =
               ehosctl(["resources", unquote(command), "ledger" | @on_acme], opts)

      assert_received {:server, server}
      assert server[:ei] == true
      assert server[:own_secrets] == own
    end

    test "resources #{command} refuses after a change of the role ei that failed", %{opts: opts} do
      runs([listed("ledger")], %{
        running: @with_role,
        revision: 4,
        ei: false,
        failed_ei: 5,
        failed_version: "0.52.0",
        last: %{revision: 5, status: "failed", description: "context deadline exceeded"}
      })

      assert ehosctl(["resources", unquote(command), "ledger" | @on_acme], opts) ==
               {2, "",
                """
                ehosctl cannot tell if the role ei runs. ehosctl changed nothing.
                  The role does not run in revision 4 of Helm, the last deployed one. Revision 5 came later and runs it, and Helm can have applied that one. While the role runs, production data can leave the installation.
                What to do:
                  Stop the role before you run this command again. To run the role, give --ei in place of --no-ei:
                  env -u SMTP_PASSWORD -u GITHUB_APP_CLIENT_SECRET ehosctl install --installation acme --version 0.52.0 --no-ei
                """}

      refute_received {:render, _opts}
      refute_received {:server, _opts}
      refute_received {:delete_secret, _opts, _name, _held}
    end
  end

  describe "resources mark-gone" do
    test "installs the EHOS that runs again with the entry marked gone, the others kept", %{
      opts: opts
    } do
      {code, stdout, _stderr} =
        ehosctl(~w(resources mark-gone ledger --installation acme --yes), opts)

      assert code == 0

      assert stdout =~
               "ehosctl marks the database ledger outside the installation gone for good on " <>
                 "acme, which runs EHOS 0.30.0:"

      assert stdout =~ "✓ acme marks the database ledger outside the installation gone for good."

      assert stdout =~
               "Once the resource shows no binding, take it out of the list.\n\nNext:\n  " <>
                 "ehosctl resources show ledger --installation acme\n  " <>
                 "ehosctl resources remove-database ledger --installation acme\n"

      listed = [listed("audit"), Map.put(listed("ledger"), "gone", true)]
      assert_received {:render, render}
      assert render[:external_databases] == listed
      assert_received {:server, server}
      assert server[:external_databases] == listed
      assert server[:external_under_development] == true
      assert server[:installed] == @running
      refute_received {:delete_secret, _opts, _name, _held}
    end

    test "refuses a database marked gone already, and one the list does not name", %{
      opts: opts
    } do
      runs([listed("audit"), Map.put(listed("ledger"), "gone", true)])

      assert {2, "", stderr} =
               ehosctl(~w(resources mark-gone ledger --installation acme --yes), opts)

      assert stderr =~ "acme marks the database ledger gone already."

      assert {2, "", stderr} =
               ehosctl(~w(resources mark-gone billing --installation acme --yes), opts)

      assert stderr =~ "acme lists no database billing outside the installation."
      refute_received {:render, _opts}
      refute_received {:server, _opts}
    end

    # ehos-tools#1812: dropped, EHOS would start on the new, empty database its chart makes.
    test "refuses a governance database of the installation's own, and writes nothing", %{
      opts: opts
    } do
      runs([listed("audit"), listed("ledger")], %{
        own_database: ["governance.database.secretName"]
      })

      assert {2, "",
              "ehosctl: The Helm release ehos sets up EHOS's database with values that " <> _} =
               ehosctl(~w(resources mark-gone ledger --installation acme --yes), opts)

      refute_received {:render, _opts}
      refute_received {:server, _opts}
    end

    test "asks before it writes, and writes nothing without a yes", %{opts: opts} do
      stub(Ehosctl.TerminalMock, :input_terminal?, fn -> true end)
      stub(Ehosctl.TerminalMock, :gets, fn _question -> "n\n" end)

      assert {0, stdout, _stderr} =
               ehosctl(~w(resources mark-gone ledger --installation acme), opts)

      assert stdout =~ "ehosctl changed nothing."
      refute_received {:server, _opts}
    end
  end

  describe "resources remove-database" do
    # T-58: the removal holds the Lease until its Secret is deleted.
    test "a second removal is refused while the first holds the installation's Lease", %{
      opts: opts
    } do
      lease = Ehosctl.FakeLease.stub()
      argv = ~w(resources remove-database ledger --installation acme --yes)
      Process.put({Platform, :during}, fn -> ehosctl(argv, opts) end)

      assert {0, _stdout, _stderr} = ehosctl(argv, opts)

      assert_received {:during, {3, _preview, stderr}}
      assert stderr =~ "Another ehosctl command runs on acme: "
      assert_received {:read_secret, _opts, "ledger"}
      refute_received {:read_secret, _opts, "ledger"}
      assert_received {:delete_secret, _opts, "ledger", _held}
      refute_received {:delete_secret, _opts, "ledger", _held}
      assert %{holder: nil} = Ehosctl.FakeLease.lease(lease)
    end

    test "installs the EHOS that runs again without the entry, then deletes its Secret", %{
      opts: opts
    } do
      {code, stdout, _stderr} =
        ehosctl(~w(resources remove-database ledger --installation acme --yes), opts)

      assert code == 0
      assert stdout =~ "✓ acme no longer lists the database ledger outside the installation."
      assert stdout =~ "ehosctl deleted the Secret ehos-data/ehos-external-ledger"

      assert_received {:server, server}
      assert server[:external_databases] == [listed("audit")]

      assert_received {:delete_secret, _opts, "ledger",
                       %{"metadata" => %{"uid" => "5f1c", "resourceVersion" => "41"}}}

      # The delete is asked under the Lease the install held.
      assert_received {:held_at_delete, :ok}
    end

    test "takes the last entry away with an empty list, and keeps a Secret it did not make", %{
      opts: opts
    } do
      runs([listed("ledger")])
      Process.put({Platform, :deleted}, {:ok, {:kept, "it does not have the label"}})

      {0, stdout, _stderr} =
        ehosctl(~w(resources remove-database ledger --installation acme --yes), opts)

      assert_received {:server, server}
      assert server[:external_databases] == []

      assert stdout =~
               "ehosctl kept the Secret ehos-data/ehos-external-ledger: it does not have the label."
    end

    # A tunnel that closed after the install: the command fails, and says how to delete it.
    test "fails when the Secret cannot be deleted, and says how to delete it and what the install said",
         %{opts: opts} do
      Process.put({Platform, :deleted}, {:error, "kubectl could not reach the cluster"})

      assert {1, stdout, stderr} =
               ehosctl(~w(resources remove-database ledger --installation acme --yes), opts)

      assert stdout =~ "EHOS is running at https://ehos.acme.example.org."

      kubeconfig = EhosPlatform.Shell.word(Path.join([opts[:home], "acme", "kubeconfig"]))

      assert stderr ==
               "ehosctl: acme no longer lists the database ledger outside the installation. " <>
                 "ehosctl could not delete the Secret ehos-data/ehos-external-ledger of its " <>
                 "managing role:\nkubectl could not reach the cluster\n" <>
                 "What to do:\n" <>
                 "  EHOS runs without the database. Once the server answers and no other ehosctl " <>
                 "command runs, delete the Secret. Kubernetes refuses this delete once the Secret changed " <>
                 "since ehosctl read it:\n" <>
                 ~s[  printf '%s' '{"apiVersion":"v1","kind":"DeleteOptions",] <>
                 ~s["preconditions":{"resourceVersion":"41","uid":"5f1c"}}' | kubectl ] <>
                 "--kubeconfig #{kubeconfig} --context ehos-acme delete --raw " <>
                 "/api/v1/namespaces/ehos-data/secrets/ehos-external-ledger -f -\n"
    end

    # ehos-tools#1700: Helm took the database out of the list, and the run lost the Lease before
    # the restarts: the Secret is not deleted, and the refusal says how to finish both.
    test "says how to finish the install and delete the Secret when the Lease is lost after Helm",
         %{opts: opts} do
      Process.put(
        {Platform, :secret},
        {:ok,
         %{
           "metadata" => %{
             "uid" => "5f1c",
             "resourceVersion" => "41",
             "labels" => %{"app.kubernetes.io/managed-by" => "ehosctl"},
             "annotations" => %{"ehos.empowered.house/external-database" => "ledger"}
           }
         }}
      )

      Process.put(
        {Platform, :server},
        {:error,
         EhosPlatform.Failure.applied(
           "Lost. Helm installed the chart, and the install stopped before the restarts."
         )}
      )

      assert {1, _stdout, stderr} =
               ehosctl(~w(resources remove-database ledger --installation acme --yes), opts)

      kubeconfig = EhosPlatform.Shell.word(Path.join([opts[:home], "acme", "kubeconfig"]))

      assert stderr ==
               "ehosctl: Lost. Helm installed the chart, and the install stopped before the " <>
                 "restarts.\n" <>
                 "What to do:\n" <>
                 "  Once no other ehosctl command runs on acme, run the install again, which does them, " <>
                 "with the first command. Then, once `ehosctl resources list --installation " <>
                 "acme` no longer lists ledger, delete the Secret ehos-data/ehos-external-ledger " <>
                 "of its managing role with the second. Kubernetes refuses that delete once the " <>
                 "Secret changed since ehosctl read it:\n" <>
                 "  env -u SMTP_PASSWORD -u GITHUB_APP_CLIENT_SECRET ehosctl install " <>
                 "--installation acme --version 0.30.0\n" <>
                 ~s[  printf '%s' '{"apiVersion":"v1","kind":"DeleteOptions",] <>
                 ~s["preconditions":{"resourceVersion":"41","uid":"5f1c"}}' | kubectl ] <>
                 "--kubeconfig #{kubeconfig} --context ehos-acme delete --raw " <>
                 "/api/v1/namespaces/ehos-data/secrets/ehos-external-ledger -f -\n"

      refute_received {:delete_secret, _opts, _name, _held}
    end

    test "offers no delete of a Secret it did not make when the Lease is lost after Helm", %{
      opts: opts
    } do
      Process.put(
        {Platform, :server},
        {:error, EhosPlatform.Failure.applied("Lost after Helm.")}
      )

      assert {1, _stdout, stderr} =
               ehosctl(~w(resources remove-database ledger --installation acme --yes), opts)

      assert stderr ==
               "ehosctl: Lost after Helm.\n" <>
                 "What to do:\n" <>
                 "  Once no other ehosctl command runs on acme, run the install again, which does them:\n" <>
                 "  env -u SMTP_PASSWORD -u GITHUB_APP_CLIENT_SECRET ehosctl install " <>
                 "--installation acme --version 0.30.0\n"
    end

    # EHOS's check before the upgrade refuses while a resource binding names the database.
    test "deletes no Secret when the install is refused", %{opts: opts} do
      Process.put(
        {Platform, :server},
        {:error,
         EhosPlatform.Failure.exited(
           "helm",
           1,
           "Error: UPGRADE FAILED: pre-upgrade hooks failed\n"
         )}
      )

      assert {1, _stdout, stderr} =
               ehosctl(~w(resources remove-database ledger --installation acme --yes), opts)

      assert stderr =~ "pre-upgrade hooks failed"
      refute_received {:delete_secret, _opts, _name, _held}
    end
  end

  # What runs on acme: EHOS 0.30.0 listing `external`, with `fields` over it.
  defp runs(external, fields \\ %{}),
    do:
      Process.put(
        {Platform, :installed},
        {:ok,
         Map.merge(
           %{
             running: @running,
             digest: @digest,
             host: @host,
             sign_in: nil,
             four_eyes: nil,
             four_eyes_runs: nil,
             mail: nil,
             allowed_domains: nil,
             allowed_image_prefixes: nil,
             mark: nil,
             external_databases: external,
             external_under_development: true,
             github_app: nil,
             github_app_owner: nil,
             second_factor_key_secret: nil,
             own_secrets: %{},
             ei: nil,
             own_database: [],
             warnings: [],
             failed_seal: nil,
             failed_ei: nil,
             failed_version: nil,
             removed: nil,
             unchecked: [],
             revision: 3,
             last: nil
           },
           fields
         )}
      )

  defp release(version) do
    described = %{
      "schema" => "ehos.release/v1",
      "component" => "ehos",
      "version" => version,
      "image" => @image,
      "chart" => @chart
    }

    {"v#{version}",
     %{"assets" => %{"release.json" => described}, "body" => "What #{version} changed."}}
  end

  defp listed(name),
    do: %{
      "name" => name,
      "version" => 17,
      "host" => "#{name}.db.example.com",
      "port" => 5432,
      "database" => name,
      "ca" => "-----BEGIN CERTIFICATE-----\n",
      "addressRanges" => ["10.30.0.0/24"],
      "managingRoleSecret" => "ehos-external-#{name}"
    }
end
