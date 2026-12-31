defmodule EhosPlatform.InstallTest do
  use ExUnit.Case, async: true

  import Hammox
  import EhosPlatform.TestSupport

  alias EhosPlatform.CertificateLogMock
  alias EhosPlatform.ClockMock
  alias EhosPlatform.CommandRunnerMock
  alias EhosPlatform.DnsMock
  alias EhosPlatform.EnvMock
  alias EhosPlatform.ExternalDatabases
  alias EhosPlatform.IngressBounds
  alias EhosPlatform.Install
  alias EhosPlatform.PublicCertificates
  alias EhosPlatform.RegistryMock
  alias EhosPlatform.Report
  alias EhosPlatform.Secret
  alias EhosPlatform.Source

  doctest Install

  setup :verify_on_exit!

  @moduletag :tmp_dir

  # What kubectl names cert-manager's kind Certificate by, once cert-manager is installed.
  @certificate_crd "customresourcedefinition.apiextensions.k8s.io/certificates.cert-manager.io"

  @digest "sha256:" <> String.duplicate("ab", 32)
  @pending_digest "sha256:" <> String.duplicate("cd", 32)
  @failed_digest "sha256:" <> String.duplicate("ef", 32)
  # An eh-os checkout the commands are told about; every command is the mock's.
  @source Source.checkout("/src/eh-os")
  # The operator's home as the system has it, which no test creates.
  @system_home "/home/operator"
  # Test CAs, certificates only, made with openssl: one whose name constraints permit @host alone
  # and exclude every IP address, as the installation's CA's do, and one constraining names alone,
  # as it did before.
  @ca_pem File.read!("test/support/fixtures/certificates/ca-excluding-ip.pem")
  @names_only_pem File.read!("test/support/fixtures/certificates/ca-names-only.pem")
  @example_org_pem File.read!("test/support/fixtures/certificates/ca-example-org.pem")
  # One for a host of sslip.io that a person chose, not `ehos.<address>`.
  @own_sslip_pem File.read!("test/support/fixtures/certificates/ca-own-sslip.pem")
  # The installation's CA for another host, as it was before `--host` moved it (eh-os D-124).
  @other_host_pem File.read!("test/support/fixtures/certificates/ca-other-host.pem")
  @host "ehos.152-70-8-238.sslip.io"
  @token "ghp_not_a_real_token_0123456789"
  # OpenBao's key as the chart made it: its uid, and labels a new chart can change.
  @seal %{
    "metadata" => %{
      "name" => "ehos-openbao-seal",
      "uid" => "5f1c0e2a-0000-4000-8000-000000000001",
      "resourceVersion" => "1",
      "labels" => %{"helm.sh/chart" => "ehos-0.5.0"}
    },
    "data" => %{"current" => Base.encode64("thirty-two bytes of a seal key!!")}
  }
  # eh-os D-257: the key of second factors as the chart made it.
  @second_factor %{
    "metadata" => %{"name" => "ehos-governance-second-factor-key"},
    "data" => %{"second-factor-key" => Base.encode64("the key of the first Secret")}
  }
  @second_factor_place "ehos-system/ehos-governance-second-factor-key"
  # The pseudonym key of the role `ei` as the chart made it.
  @pseudonym %{
    "metadata" => %{"name" => "ehos-ei-pseudonym-key"},
    "data" => %{"key" => Base.encode64("the first pseudonym key")}
  }
  @pseudonym_place "ehos-system/ehos-ei-pseudonym-key"
  # The `.dockerconfigjson` of the pull credential ehos-system holds.
  @held_credential Base.encode64(~s({"auths":{"ghcr.io":{"auth":"b2N0b2NhdDp0b2tlbg=="}}}))
  # eh-os D-117: the console's Certificate as a chart that makes it renders it, its keys in another
  # order and the name quoted, read as YAML, not as a layout; and as one from before renders it.
  @chart_with_certificate """
  ---
  # Source: ehos/templates/governance.yaml
  apiVersion: cert-manager.io/v1
  kind: Certificate
  metadata:
    labels:
      app.kubernetes.io/component: governance
    namespace: ehos-system
    name: "ehos-governance-tls"
  """

  @chart_without_certificate """
  ---
  # Source: ehos/templates/data-ca.yaml
  apiVersion: cert-manager.io/v1
  kind: Certificate
  metadata:
    name: ehos-data-ca
  ---
  # Source: ehos/templates/governance.yaml
  apiVersion: networking.k8s.io/v1
  kind: Ingress
  metadata:
    name: ehos-governance-tls
  """

  # The Certificate's managed fields as cert-manager's ingress-shim leaves them, an update, beside
  # an update of k3s's.
  @shim_fields [
    %{
      "manager" => "cert-manager-ingress-shim",
      "operation" => "Update",
      "apiVersion" => "cert-manager.io/v1",
      "fieldsType" => "FieldsV1",
      "fieldsV1" => %{"f:metadata" => %{"f:labels" => %{"f:helm.sh/chart" => %{}}}}
    },
    %{
      "manager" => "k3s",
      "operation" => "Update",
      "fieldsType" => "FieldsV1",
      "fieldsV1" => %{}
    }
  ]

  # The shim's fields Helm is given: its update, an apply of Helm's; k3s's, as they were.
  @shim_fields_as_helms ~s([{"apiVersion":"cert-manager.io/v1","fieldsType":"FieldsV1",) <>
                          ~s("fieldsV1":{"f:metadata":{"f:labels":{"f:helm.sh/chart":{}}}},) <>
                          ~s("manager":"helm","operation":"Apply"},) <>
                          ~s({"fieldsType":"FieldsV1","fieldsV1":{},"manager":"k3s","operation":"Update"}])

  # What server/1 says of a CA it had issued again.
  @issued_again {:warning,
                 "The CA of the installation was issued again, so that it signs #{@host} and no " <>
                   "IP address.",
                 "Its key is the same. Replace each copy of its old certificate that you trust " <>
                   "with the new one."}

  # EHOS's namespace, applied with each Secret in case it is not there yet.
  @namespace_document %{
    "apiVersion" => "v1",
    "kind" => "Namespace",
    "metadata" => %{"name" => "ehos-system"}
  }

  # What a read of Helm that passed its limit says, and what to check where no tunnel is certain.
  @no_answer "`helm` did not get an answer from the cluster in the time that it has. The server " <>
               "can have too much load, or the connection to it can be slow or broken."
  @check_connection " Make sure that the server runs and, if you connect through a tunnel, that " <>
                      "the tunnel is open. Then run the command again."

  @not_json "Helm's answer about what is installed is not JSON. A program that Helm runs, " <>
              "such as a sign-in plugin of the kubeconfig, can print text beside it"

  # The chart's values that name an installation's own Secrets, as `installed/1` reads them.
  @own_secrets %{
    "secrets.seal.existingSecret" => "office-seal",
    "secrets.seal.currentKeyId" => "2",
    "secrets.seal.previousKeyId" => "ehos-1",
    "governance.signingKeys.existingSecret" => "office-signing",
    "governance.secretKeyBase.existingSecret" => "office-sessions",
    "mcp.requestState.existingSecret" => "office-mcp",
    "telemetry.store.existingSecret" => "office-logs"
  }

  # What server/1 records in the release's values, read back by installed/1.
  @installed %{"version" => "0.5.0", "image" => "i", "chart" => "c"}

  # A database outside the installation as the chart lists it (eh-os D-170).
  @external_entry %{
    "name" => "ledger",
    "version" => 17,
    "host" => "ledger.db.example.com",
    "port" => 5432,
    "database" => "ledger",
    "ca" => File.read!("test/support/fixtures/certificates/ca-excluding-ip.pem"),
    "addressRanges" => ["10.20.0.0/24"],
    "managingRoleSecret" => "ehos-external-ledger"
  }

  # A sign-in link as EHOS writes one: its token 32 random bytes in URL-safe Base64 without
  # padding.
  @link "https://ehos.152-70-8-238.sslip.io/people/log-in/AbC-dEf_0123456789AbC-dEf_0123456789AbC-dEf"

  # How the chart describes a server made on Oracle with no size recorded.
  @oci ~s({"name":"trial","provider":"oci"})

  # The chart's values for the SMTP server `a@b.cd` sends through, `h`, as `u`.
  @github_app_values ["--set-json", ~s(governance.github.app.clientId="Iv23liAbC")]

  @smtp_values [
    "--set-json",
    ~s(governance.mail={"from":"a@b.cd","smtp":{"host":"h",) <>
      ~s("password":{"secretKey":"password","secretName":"ehos-smtp"},"port":587,"username":"u"}})
  ]

  describe "for_host/2" do
    test "writes the installation's CA and its admission policy for another host" do
      rendered = "local-ca.yaml" |> Install.manifest() |> File.read!() |> Install.for_host(@host)

      refute rendered =~ "localhost"
      documents = YamlElixir.read_all_from_string!(rendered)

      [certificate] = Enum.filter(documents, &(&1["kind"] == "Certificate"))

      assert certificate ==
               %{
                 "apiVersion" => "cert-manager.io/v1",
                 "kind" => "Certificate",
                 "metadata" => %{"name" => "ehos-local-ca", "namespace" => "cert-manager"},
                 "spec" => %{
                   "isCA" => true,
                   "commonName" => "EHOS local cluster CA",
                   "secretName" => "ehos-local-ca",
                   "duration" => "8760h",
                   "privateKey" => %{
                     "algorithm" => "ECDSA",
                     "size" => 256,
                     "rotationPolicy" => "Never"
                   },
                   "nameConstraints" => %{
                     "critical" => true,
                     "permitted" => %{"dnsDomains" => [@host]},
                     # A constraint on names alone leaves every IP address open (RFC 5280).
                     "excluded" => %{"ipRanges" => ["0.0.0.0/0", "::/0"]}
                   },
                   "issuerRef" => %{
                     "name" => "ehos-local-selfsigned",
                     "kind" => "Issuer",
                     "group" => "cert-manager.io"
                   }
                 }
               }

      [policy] = Enum.filter(documents, &(&1["kind"] == "ValidatingAdmissionPolicy"))
      [namespaces, _requests, names, _signing] = policy["spec"]["validations"]

      assert names["expression"] ==
               String.trim_trailing(~S"""
               !variables.local || request.resource.resource != 'certificates' || (!object.spec.?isCA.orValue(false) &&
                !has(object.spec.literalSubject) && !has(object.spec.subject) &&
                object.spec.?usages.orValue([]).all(usage,
                  usage in ['digital signature', 'key encipherment', 'server auth']) &&
                !has(object.spec.ipAddresses) && !has(object.spec.uris) &&
                !has(object.spec.emailAddresses) && !has(object.spec.otherNames) &&
                variables.names.size() > 0 &&
                (request.namespace == 'ehos-system'
                  ? variables.names.all(name, name == 'ehos.152-70-8-238.sslip.io')
                  : variables.own || variables.environment != '' && variables.names.all(name,
                      name.matches('^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?\\.' +
                        variables.environment + '\\.ehos\\.152-70-8-238\\.sslip\\.io$'))))
               """)

      # eh-os#828: an address's certificate in ehos-addresses, for the environment its label names.
      variables = Map.new(policy["spec"]["variables"], &{&1["name"], &1["expression"]})

      assert variables["environment"] ==
               "request.namespace == 'ehos-addresses' ? variables.labelled : ''"

      # eh-os D-215: the MCP server's address or the role ei's in ehos-addresses, one alone, with no
      # environment, and no other name.
      assert namespaces["expression"] =~ "variables.environment != '' || variables.own ||"

      assert variables["own"] ==
               "request.namespace == 'ehos-addresses' && " <>
                 "!('ehos.empowered.house/environment' in object.metadata.?labels.orValue({})) && " <>
                 "variables.names.size() > 0 && " <>
                 "(variables.names.all(name, name == 'mcp.ehos.152-70-8-238.sslip.io') ||\n " <>
                 "variables.names.all(name, name == 'ei.ehos.152-70-8-238.sslip.io'))"
    end

    test "writes the CoreDNS rule for another host, and nothing broader" do
      rendered =
        "coredns-custom.yaml" |> Install.manifest() |> File.read!() |> Install.for_host(@host)

      assert YamlElixir.read_from_string!(rendered) ==
               %{
                 "apiVersion" => "v1",
                 "kind" => "ConfigMap",
                 "metadata" => %{"name" => "coredns-custom", "namespace" => "kube-system"},
                 "data" => %{
                   "ehos.override" =>
                     ~S"rewrite stop name regex ^([^._]+\.)*ehos\.152-70-8-238\.sslip\.io\.$ " <>
                       "traefik.ehos-ingress.svc.cluster.local. answer auto\n"
                 }
               }
    end
  end

  describe "coredns-custom.yaml's rule" do
    # eh-os D-158 (eh-os#1195): RE2, as CoreDNS reads it; Elixir's Regex reads this one the same.
    setup do
      %{"data" => %{"ehos.override" => rule}} =
        "coredns-custom.yaml"
        |> Install.manifest()
        |> File.read!()
        |> Install.for_host(@host)
        |> YamlElixir.read_from_string!()

      ["rewrite", "stop", "name", "regex", pattern | _] = String.split(rule)

      %{rule: Regex.compile!(pattern)}
    end

    test "sends the console's host and every address under it to Traefik", %{rule: rule} do
      for name <- [@host, "ledger.production.#{@host}", "ledger-api.ab-12.#{@host}"] do
        assert Regex.match?(rule, name <> "."), name
      end
    end

    test "leaves the names acme-dns answers, and any other with an underscore, to the resolver",
         %{rule: rule} do
      for name <- [
            "_acme-challenge.#{@host}",
            "_acme-dns.#{@host}",
            "0b5e1c2d-4f6a._acme-dns.#{@host}",
            "_dmarc.#{@host}",
            "evil#{@host}",
            "#{@host}.example.org"
          ] do
        refute Regex.match?(rule, name <> "."), name
      end
    end
  end

  describe "external-names.yaml" do
    test "admits an ExternalName Service only in ehos-addresses and ehos-ingress, whoever asks" do
      documents =
        "external-names.yaml"
        |> Install.manifest()
        |> File.read!()
        |> YamlElixir.read_all_from_string!()

      [policy] = Enum.filter(documents, &(&1["kind"] == "ValidatingAdmissionPolicy"))
      [binding] = Enum.filter(documents, &(&1["kind"] == "ValidatingAdmissionPolicyBinding"))
      assert binding["spec"]["policyName"] == policy["metadata"]["name"]
      assert binding["spec"]["validationActions"] == ["Deny"]
      assert policy["spec"]["failurePolicy"] == "Fail"
      refute Map.has_key?(policy["spec"], "matchConditions")

      assert policy["spec"]["matchConstraints"] == %{
               "resourceRules" => [
                 %{
                   "apiGroups" => [""],
                   "apiVersions" => ["v1"],
                   "resources" => ["services"],
                   "operations" => ["CREATE", "UPDATE"]
                 }
               ]
             }

      [validation] = policy["spec"]["validations"]

      assert validation["expression"] ==
               "object.spec.?type.orValue('ClusterIP') != 'ExternalName' || " <>
                 "request.namespace in ['ehos-addresses', 'ehos-ingress']"
    end
  end

  describe "permits_only?/2" do
    test "tells a CA for the host from one for another host, or for names alone" do
      assert Install.permits_only?(@ca_pem, @host)
      refute Install.permits_only?(@other_host_pem, @host)
      refute Install.permits_only?(@names_only_pem, @host)
      refute Install.permits_only?("not a certificate", @host)
    end
  end

  describe "excludes_every_ip?/1" do
    test "tells a CA whose name constraints exclude every IP address from one that constrains names alone" do
      assert Install.excludes_every_ip?(@ca_pem)
      refute Install.excludes_every_ip?(@names_only_pem)
      refute Install.excludes_every_ip?("not a certificate")
    end
  end

  describe "kubectl_args/2" do
    test "names the context, and the kubeconfig when the target has one" do
      local = %Install{
        server_command: "ehosctl server",
        context: "k3d-ehos",
        host: "ehos.localhost",
        source: @source
      }

      server = %Install{
        server_command: "ehosctl server",
        context: "ehos-trial",
        host: @host,
        kubeconfig: "/k",
        source: @source
      }

      assert Install.kubectl_args(local, ["get", "nodes"]) == [
               "--context",
               "k3d-ehos",
               "get",
               "nodes"
             ]

      assert Install.kubectl_args(server, ["get", "nodes"]) ==
               ["--kubeconfig", "/k", "--context", "ehos-trial", "get", "nodes"]
    end
  end

  describe "server/1" do
    setup %{tmp_dir: tmp_dir} do
      home = Path.join(tmp_dir, "ehos")
      dir = Path.join(home, "trial")
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "kubeconfig"), "{}")
      File.write!(Path.join(dir, "tunnel.json"), ~s({"address":"152.70.8.238","port":16443}))

      opts = [
        server_command: "ehosctl server",
        name_option: "--name",
        runner: CommandRunnerMock,
        source: @source,
        home: home,
        digest: @digest,
        token: @token,
        username: "octocat",
        env: EnvMock,
        clock: ClockMock,
        registry: RegistryMock
      ]

      # The environment holds nothing a test does not set, the system puts the operator's home at
      # @system_home, and nothing waits.
      stub(EnvMock, :get, fn _name -> nil end)
      stub(EnvMock, :user_home, fn -> @system_home end)
      stub(ClockMock, :sleep, fn _ms -> :ok end)
      stub_now()

      %{opts: opts, dir: dir}
    end

    test "installs the prerequisites, the CA for the server's host and the chart, in the installation's context",
         %{opts: opts, dir: dir} do
      calls = record_calls()

      assert Install.server(opts) == {:ok, running(dir)}

      assert calls.() ==
               server_calls(dir, server_steps(dir))

      assert File.read!(Path.join(dir, "ca.crt")) == @ca_pem

      assert dir |> Path.join("install.json") |> File.read!() |> Jason.decode!() == %{
               "digest" => @digest,
               "host" => @host,
               "repository" => "ghcr.io/empoweredhouse/ehos"
             }
    end

    # ehos-tools#1015: one rule for the installation's directory, so a later file with a secret
    # does not copy a file written at the umask's mode.
    test "writes the CA and install.json readable by their owner alone", %{opts: opts, dir: dir} do
      record_calls()

      assert Install.server(opts) == {:ok, running(dir)}

      assert Bitwise.band(File.stat!(Path.join(dir, "ca.crt")).mode, 0o777) == 0o600
      assert Bitwise.band(File.stat!(Path.join(dir, "install.json")).mode, 0o777) == 0o600
    end

    # ehos-tools#840: a move's first pass, or its wait for the console's certificate, stopped and
    # never run again.
    test "removes what a move that was abandoned left, once the installation's CA is there",
         %{opts: opts, dir: dir} do
      calls =
        record_calls(fn
          "kubectl", args ->
            case step(args) do
              ["get", "certificate.cert-manager.io/ehos-governance-public-tls" | _] ->
                {"certificate.cert-manager.io/ehos-governance-public-tls\n" <>
                   "clusterissuer.cert-manager.io/ehos-acme-console\n" <>
                   "validatingadmissionpolicy.admissionregistration.k8s.io/ehos-acme-issuers\n",
                 0}

              _other ->
                nil
            end

          _program, _args ->
            nil
        end)

      assert Install.server(opts) == {:ok, running(dir)}

      removed = [
        {:kubectl,
         [
           "delete",
           "certificate/ehos-governance-public-tls",
           "-n",
           "ehos-system",
           "--ignore-not-found"
         ]},
        {:kubectl, ["delete", "clusterissuer/ehos-acme-console", "--ignore-not-found"]},
        {:kubectl,
         ["delete", "validatingadmissionpolicy/ehos-acme-issuers", "--ignore-not-found"]}
      ]

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   ca:
                     ca_steps() ++
                       [abandoned_step() | removed] ++
                       seal_steps()
                 )
               )
    end

    # ehos-tools#680: after the chart gives the class, before the governance plane would restart.
    test "restarts the PostgreSQL whose pods run without its cluster's class once the chart is installed",
         %{opts: opts, dir: dir} do
      calls =
        mock_databases(
          %{
            "ehos-data" =>
              {[cnpg_cluster("shared", "ehos-platform")], [instance_pod("shared", nil)]}
          },
          %{
            "shared" => [
              {cnpg_json(cnpg_cluster("shared", "ehos-platform")),
               kubectl_list([instance_pod("shared", "ehos-platform")])}
            ]
          }
        )

      assert Install.server(opts) == {:ok, running(dir)}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   databases:
                     database_list_steps(["ehos-data"]) ++
                       database_restart_steps("ehos-data", "shared") ++
                       database_poll_steps("ehos-data", "shared")
                 )
               )
    end

    # eh-os D-158 (eh-os#1236): the issuer of the console's certificate is read before the
    # prerequisites, when a new server has no kind Certificate yet.
    test "installs on a new server, where cert-manager's kind Certificate is not there yet", %{
      opts: opts,
      dir: dir
    } do
      calls = record_calls([{{:kubectl, console_issuer_step() |> elem(1)}, {"", 0}}])

      assert Install.server(opts) == {:ok, running(dir)}
      # The console's Certificate is not asked for.
      assert calls.() == server_calls(dir, server_steps(dir))
    end

    test "stops when the cluster cannot say whether cert-manager's kind is there", %{
      opts: opts,
      dir: dir
    } do
      calls =
        record_calls([
          {{:kubectl, console_issuer_step() |> elem(1)},
           {"The connection to the server was refused", 1}}
        ])

      assert Install.server(opts) ==
               {:error, failed("kubectl", "The connection to the server was refused")}

      assert calls.() == server_calls(dir, checked_steps() ++ [console_issuer_step()])
    end

    test "installs as new where cert-manager is there but the console's certificate is not", %{
      opts: opts,
      dir: dir
    } do
      calls =
        record_calls([
          {{:kubectl, console_issuer_step() |> elem(1)}, {@certificate_crd, 0}},
          {{:kubectl, console_certificate_read_step() |> elem(1)}, {"", 0}}
        ])

      assert Install.server(opts) == {:ok, running(dir)}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   public: [
                     console_issuer_step(),
                     console_certificate_read_step(),
                     public_certificate_read_step()
                   ]
                 )
               )
    end

    test "stops when the console's certificate cannot be read", %{opts: opts, dir: dir} do
      calls =
        record_calls([
          {{:kubectl, console_issuer_step() |> elem(1)}, {@certificate_crd, 0}},
          {{:kubectl, console_certificate_read_step() |> elem(1)},
           {"The connection to the server was refused", 1}}
        ])

      assert Install.server(opts) ==
               {:error, failed("kubectl", "The connection to the server was refused")}

      assert calls.() ==
               server_calls(
                 dir,
                 checked_steps() ++ [console_issuer_step(), console_certificate_read_step()]
               )
    end

    # eh-os D-92: what runs, recorded for `upgrade` to read back.
    test "records what is installed in the release's values when told, and nothing otherwise", %{
      opts: opts,
      dir: dir
    } do
      installed = %{
        "version" => "0.17.0",
        "image" => "ghcr.io/empoweredhouse/ehos@#{@digest}",
        "chart" => "oci://ghcr.io/empoweredhouse/charts/ehos@#{@digest}"
      }

      for {given, extra} <- [
            # As JSON, which Helm reads whole: `--set` would split it on its commas.
            {installed,
             [
               "--set-json",
               ~s(installed={"chart":"oci://ghcr.io/empoweredhouse/charts/ehos@#{@digest}",) <>
                 ~s("image":"ghcr.io/empoweredhouse/ehos@#{@digest}","version":"0.17.0"})
             ]},
            {nil, []}
          ] do
        calls = record_calls()
        assert Install.server(Keyword.put(opts, :installed, given)) == {:ok, running(dir)}

        assert calls.() ==
                 server_calls(dir, server_steps(dir, extra: extra))
      end
    end

    # eh-os D-113: as JSON, beside the installation's description; none given, the chart's defaults.
    test "gives the chart the sign-in limits when given, and none otherwise", %{
      opts: opts,
      dir: dir
    } do
      for {given, extra} <- [
            {%{"absolute" => "30d", "idle" => "14d"},
             ["--set-json", ~s(governance.signIn={"absolute":"30d","idle":"14d"})]},
            {nil, []},
            {%{}, []}
          ] do
        calls = record_calls()
        assert Install.server(Keyword.put(opts, :sign_in, given)) == {:ok, running(dir)}

        assert calls.() ==
                 server_calls(dir, server_steps(dir, extra: extra))
      end
    end

    # eh-os D-155: only the ACME account certifies a domain of the company's own.
    test "refuses allowed domains without public certificates, before it changes anything", %{
      opts: opts
    } do
      calls = record_calls()

      assert Install.server(Keyword.put(opts, :allowed_domains, ["client.example"])) ==
               {:error,
                "Allowed domains need public certificates: Let's Encrypt issues the certificate " <>
                  "of each mapped domain. Install with public certificates first, or give no " <>
                  "allowed domain. Nothing was changed"}

      refute Enum.any?(calls.(), &match?({"helm", ["upgrade" | _]}, &1))
    end

    # eh-os D-105: only when given; none leaves it to the chart (eh-os D-128 from EHOS 0.14.0).
    test "gives the chart four eyes when given, and nothing otherwise", %{opts: opts, dir: dir} do
      for {given, extra} <- [
            {false, ["--set-json", "governance.promotion.fourEyes=false"]},
            {true, ["--set-json", "governance.promotion.fourEyes=true"]},
            {nil, []}
          ] do
        calls = record_calls()
        assert Install.server(Keyword.put(opts, :four_eyes, given)) == {:ok, running(dir)}

        assert calls.() ==
                 server_calls(dir, server_steps(dir, extra: extra))
      end
    end

    # eh-os D-55, ehos-tools#1646: EHOS's own prefix first, whatever is given, then the company's.
    test "gives the chart EHOS's own image prefix and the prefixes given", %{opts: opts} do
      for {given, expected} <- [
            {["ghcr.io/demo-org/", "registry.example:5000/team/"],
             "environments.allowedImagePrefixes=" <>
               "{ghcr.io/empoweredhouse/,ghcr.io/demo-org/,registry.example:5000/team/}"},
            {["ghcr.io/demo-org/", "ghcr.io/empoweredhouse/"],
             "environments.allowedImagePrefixes={ghcr.io/empoweredhouse/,ghcr.io/demo-org/}"},
            {[], "environments.allowedImagePrefixes={ghcr.io/empoweredhouse/}"},
            {nil, "environments.allowedImagePrefixes={ghcr.io/empoweredhouse/}"}
          ] do
        calls = record_calls()

        assert {:ok, _report} =
                 Install.server(Keyword.put(opts, :allowed_image_prefixes, given))

        {"helm", upgrade} =
          Enum.find(calls.(), &match?({"helm", ["upgrade", "--install", "ehos" | _]}, &1))

        assert expected in upgrade
      end
    end

    # Helm has no compare-and-set: another command's change during the prerequisites stays.
    test "installs the chart only when the release is still at the mark the caller read",
         %{opts: opts} do
      read = mark(3, "deployed")
      at_3 = history([{2, "superseded"}, {3, "deployed"}])
      absent = {"Error: release: not found\n", 1}

      # The mark read, then the history before the host is named and before `helm upgrade`.
      for {expected, first, last, installs?} <- [
            {read, at_3, at_3, true},
            {nil, absent, absent, true},
            {read, history([{3, "superseded"}, {4, "deployed"}]), at_3, false},
            {read, at_3, history([{3, "superseded"}, {4, "deployed"}]), false},
            {read, at_3, history([{3, "deployed"}, {4, "pending-upgrade"}]), false},
            # Made again after `helm uninstall`: the history starts at 1 again, at another time.
            {read, at_3, history_at([{3, "deployed"}], "2026-10-12T13:05:00+00:00"), false},
            {nil, absent, history([{1, "deployed"}]), false}
          ] do
        Process.put(:histories, [first, last])

        calls =
          record_calls(fn
            "helm", ["history" | _] ->
              [answer | rest] = Process.get(:histories)
              Process.put(:histories, rest)
              answer

            _program, _args ->
              nil
          end)

        test = self()

        result =
          opts
          |> Keyword.put(:expected_mark, expected)
          |> Keyword.put(:secrets_written, fn ->
            send(test, {:secrets_written, calls.()})
            :ok
          end)
          |> Install.server()

        made = calls.()

        chart_at =
          Enum.find_index(made, &match?({"helm", ["upgrade", "--install", "ehos" | _]}, &1))

        reads = for {{"helm", ["history" | _]}, at} <- Enum.with_index(made), do: at

        # The caller's Secrets are written only once the read before the cluster's names passed.
        if length(reads) == 2 do
          assert_received {:secrets_written, before}
          assert List.last(before) == Enum.at(made, hd(reads))
        else
          refute_received {:secrets_written, _before}
        end

        if installs? do
          assert {:ok, _report} = result
          # The second read is the last call before the chart's.
          assert [_before_the_host, before_the_chart] = reads
          assert before_the_chart == chart_at - 1
        else
          assert result ==
                   {:error,
                    "Another command installed, upgraded or removed EHOS on this server after " <>
                      "this one read it, so this one did not install the chart over it. What " <>
                      "this one wrote before stays, such as the prerequisites, and possibly the " <>
                      "secrets it was given. After a switch from k3s's Traefik, the console is " <>
                      "down until a command installs the chart. Run the command again, with the " <>
                      "same secrets: it then keeps the settings the other command installed"}

          assert chart_at == nil

          # Refused at the first read, the cluster's names stay as they were.
          if List.first(reads) == List.last(reads),
            do: refute(Enum.any?(made, fn {_program, args} -> "deployment/coredns" in args end))

          # After the refusing read, what failed is only read.
          assert made
                 |> Enum.drop(List.last(reads) + 1)
                 |> Enum.all?(fn {_program, args} -> "get" in args end)
        end
      end
    end

    # ehos-tools T-58: a run that lost the installation's Lease changes nothing more.
    test "asks whether the Lease is held before each step that changes the cluster, and stops at a no",
         %{opts: opts} do
      steps = [
        "the pull credential",
        "the removal of an earlier Service",
        "the Traefik switch",
        "the prerequisites",
        "the installation's authority",
        "the Secrets' write",
        "the cluster's name",
        "the console's certificate",
        "Helm",
        "the restarts"
      ]

      test = self()

      for {before, lost_at} <- Enum.with_index(steps) do
        calls = record_calls()
        Process.put(:asked, 0)

        held = fn ->
          asked = Process.get(:asked)
          Process.put(:asked, asked + 1)

          if asked == lost_at do
            send(test, {:lost, length(calls.())})
            {:error, "Another install took the Lease."}
          else
            :ok
          end
        end

        assert Install.server(Keyword.put(opts, :held, held)) ==
                 {:error, stopped("Another install took the Lease.", before)}

        assert Process.get(:asked) == lost_at + 1
        assert_received {:lost, at}

        # After the refusal, what failed is only read.
        assert calls.()
               |> Enum.drop(at)
               |> Enum.all?(fn {program, args} ->
                 "get" in args or (program == "helm" and "history" in args)
               end)
      end

      # Every step passed: each was asked once, and the install ran.
      record_calls()
      Process.put(:asked, 0)

      held = fn ->
        Process.put(:asked, Process.get(:asked) + 1)
        :ok
      end

      assert {:ok, _report} = Install.server(Keyword.put(opts, :held, held))
      assert Process.get(:asked) == length(steps)
    end

    test "says to open the tunnel when the history cannot be read again", %{opts: opts} do
      record_calls(fn
        "helm", ["history" | _] -> {"Error: Kubernetes cluster unreachable\n", 1}
        _program, _args -> nil
      end)

      assert Install.server(Keyword.put(opts, :expected_mark, mark(3, "deployed"))) ==
               {:error,
                %EhosPlatform.Failure{
                  said:
                    "`helm` failed with exit status 1.\nIs the tunnel open? " <>
                      "`ehosctl server tunnel` opens it.",
                  tool_output: [{"helm", "Error: Kubernetes cluster unreachable\n"}],
                  applied: false
                }}
    end

    # ehos-tools#1850: no answer is not "no release", which the mark `nil` stands for.
    test "installs no chart when Helm cannot read the history again in time", %{opts: opts} do
      for expected <- [nil, mark(3, "deployed")] do
        calls = record_calls([{{"helm", ["history"]}, {:error, :timeout}}])

        assert Install.server(Keyword.put(opts, :expected_mark, expected)) ==
                 {:error, @no_answer <> "\nIs the tunnel open? `ehosctl server tunnel` opens it."}

        refute Enum.any?(calls.(), &match?({"helm", ["upgrade", "--install", "ehos" | _]}, &1))
      end
    end

    # ehos-tools#1850: with "not installed", the key would be read from the chart's own Secret.
    test "reads no key of second factors when Helm does not give the release's values in time",
         %{opts: opts} do
      calls =
        record_calls([{{:helm, ["get", "values", "ehos"]}, {:error, :timeout}}])

      assert {:ok, report} = Install.server(opts)
      refute Enum.any?(report.secrets, &(&1.kind == :second_factor_key))

      refute Enum.any?(calls.(), fn {_program, args} ->
               "ehos-governance-second-factor-key" in args
             end)
    end

    test "says that the registry did not send a chart in time, and installs nothing from it",
         %{opts: opts} do
      chart = "oci://ghcr.io/empoweredhouse/charts/ehos@" <> @digest
      release = %EhosPlatform.Source{chart: {:oci, chart}, modules: nil}
      {:helm, ["pull", traefik | _]} = traefik_pull_step()

      for {pulled, opts, name} <- [
            {chart, Keyword.put(opts, :source, release), "ehos"},
            {traefik, opts, "traefik"}
          ] do
        calls = record_calls([{{"helm", ["pull", pulled]}, {:error, :timeout}}])

        assert Install.server(opts) ==
                 {:error,
                  "ghcr.io did not send the chart #{pulled} within 5 minutes, so this command " <>
                    "stopped `helm pull`. The network can be slow, or ghcr.io can have a " <>
                    "problem. Make sure that this computer can connect to ghcr.io. Then run " <>
                    "the command again"}

        refute Enum.any?(calls.(), &match?({"helm", ["upgrade", "--install", ^name | _]}, &1))
      end
    end

    # eh-os D-55: the chart's own form, so Helm never renders a pattern it refuses.
    test "refuses an image prefix that is not a registry and a path ending in a slash, before it changes anything",
         %{opts: opts} do
      for prefix <- [
            "ghcr.io/demo-org",
            "ghcr.io/",
            "registry.example:5000/",
            "ghcr.io/*/",
            "GHCR.io/demo-org/",
            "demo-org/",
            "https://ghcr.io/demo-org/",
            "ghcr.io/demo,org/"
          ] do
        calls = record_calls()

        assert Install.server(
                 Keyword.put(opts, :allowed_image_prefixes, ["ghcr.io/demo-org/", prefix])
               ) ==
                 {:error,
                  "#{inspect(prefix)} is not an image prefix that can be allowed. Give a " <>
                    "registry host and a path, in lowercase, ending in a slash, such as " <>
                    "ghcr.io/client-org/. The host has a dot or a port, or is localhost. A " <>
                    "prefix has no wildcard and at most 200 characters. Nothing was changed"}

        assert calls.() == []
      end
    end

    # T-29: Helm does not reuse a release's values, so an upgrade that did not give the list again
    # would drop every database outside the installation.
    test "an upgrade of a release that lists databases outside the installation writes the same list again",
         %{opts: opts, dir: dir} do
      values = %{
        "installed" => @installed,
        "dataResources" => %{
          "external" => [@external_entry],
          "externalUnderDevelopment" => true
        }
      }

      record_calls(fn
        "helm", ["history" | _] -> history([{1, "deployed"}])
        "helm", ["get", "values" | _] -> {Jason.encode!(values), 0}
        _program, _args -> nil
      end)

      {:ok, installed} = Install.installed(opts)
      test = self()

      calls =
        record_calls(fn
          "helm", ["upgrade", "--install", "ehos" | args] ->
            path = value_of(args, "-f")
            send(test, {:external, Jason.decode!(File.read!(path)), path})
            nil

          _program, _args ->
            nil
        end)

      assert Install.server(
               opts ++
                 [
                   external_databases: installed.external_databases,
                   external_under_development: installed.external_under_development
                 ]
             ) == {:ok, running(dir)}

      # eh-os D-170: in a values file, before the values the installer sets, never in an
      # argument.
      external = ["-f", tmp("ehos-external", "secret.json")]

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   chart: chart_steps(external ++ ehos_values(dir), []) ++ seal_steps()
                 )
               )

      assert_received {:external, written, path}
      assert written == %{"dataResources" => values["dataResources"]}
      refute File.exists?(path)
    end

    # Linux takes at most 128 KiB in one argument, and an RDS bundle of CAs is about 160 KB.
    test "gives Helm a list whose CA is over 128 KiB in a file, and no argument holds it", %{
      opts: opts
    } do
      test = self()
      entry = %{@external_entry | "ca" => String.duplicate(@external_entry["ca"], 200)}
      assert byte_size(entry["ca"]) > 131_072

      record_calls(fn
        "helm", ["upgrade", "--install", "ehos" | args] ->
          path = value_of(args, "-f")
          send(test, {:upgrade, args, Jason.decode!(File.read!(path))})
          nil

        _program, _args ->
          nil
      end)

      assert {:ok, _said} = Install.server(opts ++ [external_databases: [entry]])

      assert_received {:upgrade, args, written}
      refute Enum.any?(args, &String.contains?(&1, "dataResources"))
      assert Enum.all?(args, &(byte_size(&1) < 131_072))
      assert written == %{"dataResources" => %{"external" => [entry]}}
    end

    test "gives the chart no databases outside the installation when given none", %{
      opts: opts,
      dir: dir
    } do
      calls = record_calls()

      assert Install.server(opts ++ [external_databases: nil, external_under_development: nil]) ==
               {:ok, running(dir)}

      assert calls.() == server_calls(dir, server_steps(dir))
    end

    # eh-os D-36: as JSON; the password's Secret named only where the server authenticates.
    test "gives the chart the SMTP server when given, and none otherwise", %{opts: opts, dir: dir} do
      with_user = %{
        "from" => "ehos@example.com",
        "smtp" => %{"host" => "smtp.example.com", "port" => 587, "username" => "ehos"}
      }

      without_user = %{"from" => "ehos@example.com", "smtp" => %{"host" => "mail", "port" => 25}}
      empty_user = put_in(without_user, ["smtp", "username"], "")

      for {given, smtp, extra} <- [
            {with_user, [smtp_held_step()],
             [
               "--set-json",
               ~s(governance.mail={"from":"ehos@example.com","smtp":{"host":"smtp.example.com",) <>
                 ~s("password":{"secretKey":"password","secretName":"ehos-smtp"},"port":587,) <>
                 ~s("username":"ehos"}})
             ]},
            {without_user, [],
             [
               "--set-json",
               ~s(governance.mail={"from":"ehos@example.com","smtp":{"host":"mail","port":25}})
             ]},
            # The chart refuses a password's Secret without a user, after the Secrets are written.
            {empty_user, [],
             [
               "--set-json",
               ~s(governance.mail={"from":"ehos@example.com","smtp":{"host":"mail","port":25,) <>
                 ~s("username":""}})
             ]},
            {nil, [], []}
          ] do
        calls = record_calls()

        assert Install.server(Keyword.put(opts, :mail, given)) ==
                 {:ok, running(dir, smtp?: given["smtp"]["username"] not in [nil, ""])}

        restart = if smtp == [], do: [], else: [restart_pending_step()]

        assert calls.() ==
                 server_calls(dir, server_steps(dir, smtp: smtp, extra: extra, restart: restart))
      end
    end

    test "writes the SMTP password from a file only this user reads, never from an argument",
         %{opts: opts, dir: dir} do
      password = "s3cret pass"
      calls = mock_secret_files()

      mail = %{"from" => "a@b.cd", "smtp" => %{"host" => "h", "port" => 587, "username" => "u"}}

      assert opts
             |> Keyword.put(:mail, mail)
             |> Keyword.put(:smtp_password, password)
             |> Install.server() == {:ok, running(dir, smtp?: true)}

      assert_received {:secret, "ehos-smtp", contents, mode, path}
      assert Bitwise.band(mode, 0o777) == 0o600
      refute File.exists?(path)

      assert Jason.decode!(contents) == %{
               "apiVersion" => "v1",
               "kind" => "List",
               "items" => [
                 @namespace_document,
                 %{
                   "apiVersion" => "v1",
                   "kind" => "Secret",
                   "type" => "Opaque",
                   "metadata" => %{
                     "name" => "ehos-smtp",
                     "namespace" => "ehos-system",
                     "annotations" => %{"ehos.empowered.house/restart" => "pending"}
                   },
                   "data" => %{"password" => Base.encode64(password)}
                 }
               ]
             }

      for {_program, args} <- calls.(), arg <- args do
        refute arg =~ password
        refute arg =~ Base.encode64(password)
      end
    end

    test "keeps the SMTP password the cluster holds, and refuses a user with none", %{
      opts: opts,
      dir: dir
    } do
      mail = %{"from" => "a@b.cd", "smtp" => %{"host" => "h", "port" => 587, "username" => "u"}}
      opts = Keyword.put(opts, :mail, mail)

      for {answer, outcome} <- [
            {{"secret/ehos-smtp\n", 0}, :ok},
            {{~s|Error from server (NotFound): secrets "ehos-smtp" not found|, 1}, :refused},
            # A cluster EHOS was never installed in holds no password either (ehos-tools#300).
            {{~s|Error from server (NotFound): namespaces "ehos-system" not found|, 1}, :refused}
          ] do
        calls = record_calls([{smtp_held_step(), answer}])

        case outcome do
          :ok ->
            assert Install.server(opts) == {:ok, running(dir, smtp?: true)}

            # Kept as it is: nothing written over it, and nothing restarted for it.
            assert calls.() ==
                     server_calls(
                       dir,
                       server_steps(dir,
                         smtp: [smtp_held_step()],
                         extra: @smtp_values,
                         restart: [restart_pending_step()]
                       )
                     )

          :refused ->
            assert Install.server(opts) ==
                     {:error,
                      "The SMTP server is to be reached as u, but no password for it is in the " <>
                        "cluster: set SMTP_PASSWORD to it. Nothing was changed."}

            assert calls.() ==
                     server_calls(
                       dir,
                       checked_steps() ++ [console_issuer_step(), smtp_held_step()]
                     )
        end
      end
    end

    # A password given again is not a new one; a restart a failed run left owing is made on the
    # next, and only then unmarked.
    test "restarts for a password only when it changed, or when a run before did not", %{
      opts: opts,
      dir: dir
    } do
      mail = %{"from" => "a@b.cd", "smtp" => %{"host" => "h", "port" => 587, "username" => "u"}}

      for {given, held, pending, smtp, smtp_written, restart} <- [
            {"same", Base.encode64("same"), "", [smtp_password_step()], [],
             [restart_pending_step()]},
            {"new", Base.encode64("old"), "", [smtp_password_step()], secret_steps("ehos-smtp"),
             restart_steps()},
            {nil, nil, "pending", [smtp_held_step()], [],
             [restart_pending_step() | restart_steps()]},
            {"same", Base.encode64("same"), "pending", [smtp_password_step()], [],
             [restart_pending_step() | restart_steps()]}
          ] do
        calls =
          record_calls([
            {smtp_password_step(), {"#{held}", 0}},
            {restart_pending_step(), {pending, 0}}
          ])

        assert opts
               |> Keyword.put(:mail, mail)
               |> Keyword.put(:smtp_password, given)
               |> Install.server() == {:ok, running(dir, smtp?: true)}

        assert calls.() ==
                 server_calls(
                   dir,
                   server_steps(dir,
                     smtp: smtp,
                     smtp_written: smtp_written,
                     extra: @smtp_values,
                     restart: restart
                   )
                 )
      end
    end

    # The chart gives the password as a variable, read when the pod starts: a rotated one reaches
    # EHOS only through a restart, and one kept needs none.
    test "restarts the governance plane after it writes a password, and only then", %{
      opts: opts,
      dir: dir
    } do
      mail = %{"from" => "a@b.cd", "smtp" => %{"host" => "h", "port" => 587, "username" => "u"}}

      for {password, smtp, smtp_written, restart} <- [
            {"new", [smtp_password_step()], secret_steps("ehos-smtp"), restart_steps()},
            {nil, [smtp_held_step()], [], [restart_pending_step()]}
          ] do
        calls = record_calls()

        assert opts
               |> Keyword.put(:mail, mail)
               |> Keyword.put(:smtp_password, password)
               |> Install.server() == {:ok, running(dir, smtp?: true)}

        assert calls.() ==
                 server_calls(
                   dir,
                   server_steps(dir,
                     smtp: smtp,
                     smtp_written: smtp_written,
                     extra: @smtp_values,
                     restart: restart
                   )
                 )
      end
    end

    # ehos-tools T-58: the rollout's wait can be long; a run that lost the Lease meanwhile leaves
    # the mark, which another run may have made since.
    test "neither restarts the governance plane nor unmarks the Secret once the Lease is lost",
         %{opts: opts} do
      mail = %{"from" => "a@b.cd", "smtp" => %{"host" => "h", "port" => 587, "username" => "u"}}
      test = self()

      refused =
        for lost_at <- 0..20, into: %{} do
          calls = record_calls()
          Process.put(:asked, 0)

          held = fn ->
            asked = Process.get(:asked)
            Process.put(:asked, asked + 1)
            if asked == lost_at, do: {:error, "Lost."}, else: :ok
          end

          result =
            opts
            |> Keyword.put(:mail, mail)
            |> Keyword.put(:smtp_password, "new")
            |> Keyword.put(:held, held)
            |> Install.server()

          send(test, {:made, lost_at, calls.()})
          {result, lost_at}
        end

      restart = {:error, stopped("Lost.", "the governance plane's restart")}
      unmark = {:error, stopped("Lost.", "the removal of the restart's marks")}

      assert %{^restart => restart_at, ^unmark => unmark_at} = refused
      assert unmark_at == restart_at + 1

      assert_received {:made, ^restart_at, before_restart}
      refute Enum.any?(before_restart, &governance_restart?/1)

      assert_received {:made, ^unmark_at, before_unmark}
      assert Enum.any?(before_unmark, &governance_restart?/1)

      refute Enum.any?(before_unmark, fn {_program, args} ->
               "ehos.empowered.house/restart-" in args
             end)
    end

    # eh-os D-222: the client id as JSON, the client secret in the Secret the chart names by default.
    test "gives the chart the GitHub App's client id, and writes its client secret from a file before the chart",
         %{opts: opts, dir: dir} do
      calls = mock_secret_files()
      app = %{"client_id" => "Iv23liAbC", "client_secret" => "0123abcd secret"}

      assert opts |> Keyword.put(:github_app, app) |> Install.server() ==
               {:ok, running(dir, github_app?: true)}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   github_app: [github_app_held_step()],
                   github_app_written: secret_steps("ehos-github-app"),
                   extra: @github_app_values,
                   restart: restart_steps(["ehos-github-app"])
                 )
               )

      assert_received {:secret, "ehos-github-app", contents, mode, path}
      assert Bitwise.band(mode, 0o777) == 0o600
      refute File.exists?(path)

      assert Jason.decode!(contents) == %{
               "apiVersion" => "v1",
               "kind" => "List",
               "items" => [
                 @namespace_document,
                 %{
                   "apiVersion" => "v1",
                   "kind" => "Secret",
                   "type" => "Opaque",
                   "metadata" => %{
                     "name" => "ehos-github-app",
                     "namespace" => "ehos-system",
                     "annotations" => %{
                       "ehos.empowered.house/restart" => "pending",
                       "ehos.empowered.house/github-app-client-id" => "Iv23liAbC"
                     }
                   },
                   "data" => %{"clientSecret" => Base.encode64("0123abcd secret")}
                 }
               ]
             }

      for {_program, args} <- calls.(), arg <- args do
        refute arg =~ "0123abcd secret"
        refute arg =~ Base.encode64("0123abcd secret")
      end
    end

    test "keeps the GitHub App's client secret the cluster holds, and refuses an app with none",
         %{
           opts: opts,
           dir: dir
         } do
      opts = Keyword.put(opts, :github_app, %{"client_id" => "Iv23liAbC"})

      for {answer, pending, outcome} <- [
            {{"Iv23liAbC c2VjcmV0\n", 0}, "", :kept},
            # A Secret with no clientSecret, or an empty one: jsonpath reads both as "".
            {{"Iv23liAbC \n", 0}, "", :refused},
            {{"Iv23liAbC ", 0}, "", :refused},
            # Written by hand, with no client id: nothing says it is another app's.
            {{" c2VjcmV0\n", 0}, "", :kept},
            # kubectl and a credential plugin print a warning on a line of its own.
            {{"Warning: the token expires soon\nIv23liAbC c2VjcmV0", 0}, "", :kept},
            {{"Iv23liAbC c2VjcmV0\nW1212 12:00:00 warning: v1 ComponentStatus is deprecated\n",
              0}, "", :kept},
            # A run before wrote it and stopped before the restart.
            {{"Iv23liAbC c2VjcmV0\n", 0}, "pending", :restarted},
            # A mark that cannot be read counts as owed: a restart is harmless.
            {{"Iv23liAbC c2VjcmV0\n", 0}, {"Unable to connect to the server", 1}, :restarted},
            {{~s|Error from server (NotFound): secrets "ehos-github-app" not found|, 1}, "",
             :refused},
            # A run that registered another app wrote its secret, and failed before the chart.
            {{"Iv23liNew c2VjcmV0\n", 0}, "", :another_app}
          ] do
        calls =
          record_calls([
            {github_app_held_step(), answer},
            {restart_pending_step("ehos-github-app"),
             if(is_tuple(pending), do: pending, else: {pending, 0})}
          ])

        case outcome do
          :another_app ->
            assert Install.server(opts) ==
                     {:error,
                      "The cluster holds the client secret of the GitHub App Iv23liNew, but " <>
                        "EHOS runs with the GitHub App Iv23liAbC. Set GITHUB_APP_CLIENT_SECRET " <>
                        "to the client secret of Iv23liAbC, or register a new app. Nothing " <>
                        "was changed."}

            assert calls.() ==
                     server_calls(
                       dir,
                       checked_steps() ++ [console_issuer_step(), github_app_held_step()]
                     )

          :refused ->
            assert Install.server(opts) ==
                     {:error,
                      "The installation's GitHub App has no client secret in the cluster: set " <>
                        "GITHUB_APP_CLIENT_SECRET to it. Nothing was changed."}

            assert calls.() ==
                     server_calls(
                       dir,
                       checked_steps() ++ [console_issuer_step(), github_app_held_step()]
                     )

          kept_or_restarted ->
            assert Install.server(opts) == {:ok, running(dir, github_app?: true)}

            restart =
              if kept_or_restarted == :restarted,
                do: restart_steps(["ehos-github-app"]),
                else: []

            assert calls.() ==
                     server_calls(
                       dir,
                       server_steps(dir,
                         github_app: [github_app_held_step()],
                         extra: @github_app_values,
                         restart: [restart_pending_step("ehos-github-app") | restart]
                       )
                     )
        end
      end
    end

    test "keeps the client secret given when the cluster holds it for the same app, and restarts nothing",
         %{opts: opts, dir: dir} do
      app = %{"client_id" => "Iv23liAbC", "client_secret" => "secret"}

      calls =
        record_calls([
          {github_app_held_step(), {"Iv23liAbC #{Base.encode64("secret")}\n", 0}},
          {restart_pending_step("ehos-github-app"), {"", 0}}
        ])

      assert opts |> Keyword.put(:github_app, app) |> Install.server() ==
               {:ok, running(dir, github_app?: true)}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   github_app: [github_app_held_step()],
                   extra: @github_app_values,
                   restart: [restart_pending_step("ehos-github-app")]
                 )
               )
    end

    # eh-os D-237: the organization that owns the app, whose images the chart then allows; JSON,
    # so a name of digits alone stays a string.
    test "writes the organization that owns the GitHub App, as a string", %{opts: opts, dir: dir} do
      app = %{"client_id" => "Iv23liAbC", "client_secret" => "secret", "owner" => "1234"}

      calls =
        record_calls([
          {github_app_held_step(), {"Iv23liAbC #{Base.encode64("secret")}\n", 0}},
          {restart_pending_step("ehos-github-app"), {"", 0}}
        ])

      assert opts |> Keyword.put(:github_app, app) |> Install.server() ==
               {:ok, running(dir, github_app?: true)}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   github_app: [github_app_held_step()],
                   extra:
                     @github_app_values ++
                       ["--set-json", ~s(governance.github.app.owner="1234")],
                   restart: [restart_pending_step("ehos-github-app")]
                 )
               )
    end

    test "refuses a Secret's name that could not be read, before anything changes", %{opts: opts} do
      opts =
        Keyword.merge(opts,
          second_factor_key_secret: :unreadable,
          own_secrets: %{"secrets.seal.existingSecret" => :unreadable}
        )

      assert Install.server(opts) ==
               {:error,
                "The text of governance.secondFactorKey.existingSecret, " <>
                  "secrets.seal.existingSecret is not known exactly"}
    end

    # ehos-tools#1804: each as a string, and no other value of the chart whoever gives it.
    test "writes the installation's own Secrets and the ids of OpenBao's keys", %{
      opts: opts,
      dir: dir
    } do
      calls = record_calls()
      own = Map.put(@own_secrets, "governance.host", "elsewhere.example.com")

      assert opts |> Keyword.put(:own_secrets, own) |> Install.server() == {:ok, running(dir)}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   extra: [
                     "--set-json",
                     ~s(secrets.seal.existingSecret="office-seal"),
                     "--set-json",
                     ~s(secrets.seal.currentKeyId="2"),
                     "--set-json",
                     ~s(secrets.seal.previousKeyId="ehos-1"),
                     "--set-json",
                     ~s(governance.signingKeys.existingSecret="office-signing"),
                     "--set-json",
                     ~s(governance.secretKeyBase.existingSecret="office-sessions"),
                     "--set-json",
                     ~s(mcp.requestState.existingSecret="office-mcp"),
                     "--set-json",
                     ~s(telemetry.store.existingSecret="office-logs")
                   ]
                 )
               )
    end

    # eh-os D-257: JSON, so a name of digits alone stays a string.
    test "writes the Secret that holds the key of second factors, as a string", %{
      opts: opts,
      dir: dir
    } do
      calls = record_calls()

      assert opts |> Keyword.put(:second_factor_key_secret, "1234") |> Install.server() ==
               {:ok, running(dir)}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   extra: [
                     "--set-json",
                     ~s(governance.secondFactorKey.existingSecret="1234")
                   ]
                 )
               )
    end

    test "runs the role ei with the Secrets that hold its keys, as strings, and stops it", %{
      opts: opts,
      dir: dir
    } do
      for {given, extra, role} <- [
            {[ei: true], ["--set-json", "ei.enabled=true"], []},
            {[ei: false], ["--set-json", "ei.enabled=false"], nil},
            {[
               ei: true,
               own_secrets: %{
                 "ei.pseudonymKey.existingSecret" => "1234",
                 "ei.cursorKey.existingSecret" => "5678"
               }
             ],
             [
               "--set-json",
               "ei.enabled=true",
               "--set-json",
               ~s(ei.pseudonymKey.existingSecret="1234"),
               "--set-json",
               ~s(ei.cursorKey.existingSecret="5678")
             ], [name: "1234"]}
          ] do
        name = given[:own_secrets]["ei.pseudonymKey.existingSecret"]

        calls =
          record_calls([
            {{:helm, ["get", "values", "ehos"]}, pseudonym_named(name)},
            {pseudonym_step("1234"), {Jason.encode!(@pseudonym), 0}}
          ])

        assert opts |> Keyword.merge(given) |> Install.server() ==
                 {:ok, running(dir, ei: role)}

        assert calls.() == server_calls(dir, server_steps(dir, extra: extra, ei: role))
      end
    end

    test "refuses an owner of the GitHub App that is not a GitHub organization's name, before anything changes",
         %{opts: opts} do
      for owner <- [
            "",
            "client org",
            "-client",
            "client--org",
            "a/b",
            12,
            String.duplicate("a", 40)
          ] do
        app = %{"client_id" => "Iv23liAbC", "client_secret" => "s", "owner" => owner}
        calls = record_calls()

        assert opts |> Keyword.put(:github_app, app) |> Install.server() ==
                 {:error,
                  "The owner of the GitHub App is not the name of a GitHub organization. " <>
                    "Nothing was changed."}

        refute Enum.any?(calls.(), fn {_program, args} -> "apply" in args end)
      end
    end

    test "refuses a GitHub App whose client id GitHub would not give, before anything changes",
         %{opts: opts} do
      for app <- [
            %{"client_id" => "", "client_secret" => "s"},
            %{"client_id" => 12_345, "client_secret" => "s"},
            %{"client_id" => "Iv23 li\nAbC", "client_secret" => "s"},
            %{"client_secret" => "s"}
          ] do
        calls = record_calls()
        assert {:error, message} = opts |> Keyword.put(:github_app, app) |> Install.server()
        assert message =~ "Nothing was changed."
        refute message =~ "s\"" or message =~ "secret s"
        refute Enum.any?(calls.(), fn {_program, args} -> "apply" in args end)
      end
    end

    # Both Secrets owe a restart: the governance plane restarts once, and both are unmarked.
    test "restarts the governance plane once for a new SMTP password and a new client secret", %{
      opts: opts,
      dir: dir
    } do
      mail = %{"from" => "a@b.cd", "smtp" => %{"host" => "h", "port" => 587, "username" => "u"}}
      calls = record_calls([{smtp_password_step(), {"old", 0}}])

      assert opts
             |> Keyword.put(:mail, mail)
             |> Keyword.put(:smtp_password, "new")
             |> Keyword.put(:github_app, %{"client_id" => "Iv23liAbC", "client_secret" => "s"})
             |> Install.server() == {:ok, running(dir, smtp?: true, github_app?: true)}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   smtp: [smtp_password_step()],
                   smtp_written: secret_steps("ehos-smtp"),
                   github_app: [github_app_held_step()],
                   github_app_written: secret_steps("ehos-github-app"),
                   extra: @smtp_values ++ @github_app_values,
                   restart: restart_steps(["ehos-smtp", "ehos-github-app"])
                 )
               )
    end

    # eh-os D-117: the chart makes the console's Certificate since; one cert-manager made for the
    # console's Ingress is handed to the release first, or Helm refuses to take it over. Only when
    # the chart being installed makes it: a chart from before still asks for it by the Ingress.
    test "hands a console Certificate cert-manager made for the Ingress over to a chart that makes it, first",
         %{opts: opts, dir: dir} do
      calls = mock_console_certificate("Ingress", @chart_with_certificate)

      assert Install.server(opts) == {:ok, running(dir)}

      # Then Helm 4, applying as `helm`, is given the fields the ingress-shim applied: an apply of
      # Helm's, renamed alone, since an update stays another owner to server-side apply.
      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   adopt:
                     [render_step(ehos_values(dir)), hand_over_step()] ++
                       managed_fields_steps(@shim_fields_as_helms)
                 )
               )
    end

    # A run that freed it from the Ingress and stopped before Helm took its fields over.
    test "gives Helm the shim's fields of one handed over before, whatever the chart", %{
      opts: opts,
      dir: dir
    } do
      calls = mock_console_certificate("", @chart_without_certificate, @shim_fields)
      assert Install.server(opts) == {:ok, running(dir)}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir, adopt: managed_fields_steps(@shim_fields_as_helms))
               )
    end

    # Helm applied fields the shim shares with it, with the same values, so without a conflict.
    test "joins the shim's fields to an apply Helm made already", %{opts: opts, dir: dir} do
      helms = %{
        "manager" => "helm",
        "operation" => "Apply",
        "apiVersion" => "cert-manager.io/v2",
        "fieldsType" => "FieldsV1",
        "fieldsV1" => %{"f:metadata" => %{"f:labels" => %{"f:app.kubernetes.io/name" => %{}}}}
      }

      calls = mock_console_certificate("", @chart_with_certificate, @shim_fields ++ [helms])
      assert Install.server(opts) == {:ok, running(dir)}

      # One apply of Helm's, in the version Helm applies in.
      as_helms =
        ~s([{"apiVersion":"cert-manager.io/v2","fieldsType":"FieldsV1","fieldsV1":) <>
          ~s({"f:metadata":{"f:labels":{"f:app.kubernetes.io/name":{},"f:helm.sh/chart":{}}}},) <>
          ~s("manager":"helm","operation":"Apply"},) <>
          ~s({"fieldsType":"FieldsV1","fieldsV1":{},"manager":"k3s","operation":"Update"}])

      assert calls.() ==
               server_calls(dir, server_steps(dir, adopt: managed_fields_steps(as_helms)))
    end

    # ehos-tools#887: ServiceLB's port 53 for the earlier Service takes the node's resolver stub,
    # and a prerequisite's image could not be pulled before acme-dns's step changed it.
    test "removes acme-dns's Service of type LoadBalancer before anything pulls an image", %{
      opts: opts,
      dir: dir
    } do
      calls = record_calls([{{:kubectl, ["get", "service", "acme-dns"]}, {"LoadBalancer\n", 0}}])
      assert Install.server(opts) == {:ok, running(dir)}

      removed =
        {:kubectl, ["delete", "service", "acme-dns", "-n", "ehos-acme-dns", "--timeout=60s"]}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   earlier_service: [earlier_service_step(), removed, servicelb_gone_step()]
                 )
               )
    end

    # 0.5.2 renamed the shim's update `helm`'s, which server-side apply still counts as another
    # owner than Helm's apply.
    test "makes an update of Helm's, as 0.5.2 left it, Helm's apply", %{opts: opts, dir: dir} do
      left = [%{hd(@shim_fields) | "manager" => "helm"} | tl(@shim_fields)]
      calls = mock_console_certificate("", @chart_without_certificate, left)
      assert Install.server(opts) == {:ok, running(dir)}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir, adopt: managed_fields_steps(@shim_fields_as_helms))
               )
    end

    test "hands it over among other owners, and leaves one no Ingress owns", %{
      opts: opts,
      dir: dir
    } do
      calls = mock_console_certificate("Certificate Ingress", @chart_with_certificate)
      assert Install.server(opts) == {:ok, running(dir)}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   adopt:
                     [render_step(ehos_values(dir)), hand_over_step()] ++
                       managed_fields_steps(@shim_fields_as_helms)
                 )
               )

      calls = mock_console_certificate("Certificate", @chart_with_certificate)
      assert Install.server(opts) == {:ok, running(dir)}

      assert calls.() ==
               server_calls(dir, server_steps(dir, adopt: managed_fields_steps()))
    end

    test "leaves it with the Ingress when the chart being installed is one from before", %{
      opts: opts,
      dir: dir
    } do
      calls = mock_console_certificate("Ingress", @chart_without_certificate)
      assert Install.server(opts) == {:ok, running(dir)}

      assert calls.() ==
               server_calls(dir, server_steps(dir, adopt: [render_step(ehos_values(dir))]))
    end

    test "leaves a console Certificate the chart made alone, without rendering the chart", %{
      opts: opts,
      dir: dir
    } do
      calls = mock_console_certificate("", @chart_with_certificate)
      assert Install.server(opts) == {:ok, running(dir)}
      assert calls.() == server_calls(dir, server_steps(dir, adopt: managed_fields_steps()))
    end

    # eh-os#823: a server made before EHOS installed its own Traefik, switched.
    test "switches a server that runs k3s's Traefik to EHOS's, then installs", %{
      opts: opts,
      dir: dir
    } do
      test = self()
      {opts, calls} = mock_server_with_bundled_traefik(dir, opts, fn _args -> {"", 0} end, 3)

      assert Install.server(Keyword.put(opts, :progress, &send(test, {:progress, &1}))) ==
               {:ok, running(dir)}

      assert for({:progress, line} <- drain(), do: line) ==
               server_progress(
                 switch: [
                   "Switching the server from k3s's Traefik to EHOS's: the console and its " <>
                     "applications are down for a few minutes",
                   "k3s's Traefik is gone from the server"
                 ]
               )

      # What could still refuse came first; EHOS's Traefik and the chart only after. The cluster
      # asked once it was switched finds the API server restarting, then k3s's Traefik there
      # twice, then gone.
      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir, k3s: true, switch: switch_steps(dir, 4), installation: @oci)
               )
    end

    test "switches a server where the HelmChart of k3s's Traefik's CRDs alone is left", %{
      opts: opts,
      dir: dir
    } do
      {opts, calls} =
        mock_server_with_bundled_traefik(dir, opts, fn _args -> {"", 0} end, 2, "traefik-crd")

      assert Install.server(opts) == {:ok, running(dir)}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir, k3s: true, switch: switch_steps(dir, 3), installation: @oci)
               )
    end

    # ehos-tools#656: the switch logs in with the key `up` recorded, as every server command does.
    test "switches the server with the key up recorded for it", %{opts: opts, dir: dir} do
      {opts, calls} =
        mock_server_with_bundled_traefik(dir, opts, fn _args -> {"", 0} end, 2, "traefik-crd")

      File.write!(
        Path.join(dir, "installation.json"),
        ~s({"provider": "oci", "ssh_key": "/keys/ehos_acme"})
      )

      assert Install.server(opts) == {:ok, running(dir)}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   k3s: true,
                   switch: switch_steps(dir, 3, "/keys/ehos_acme"),
                   installation: @oci
                 )
               )
    end

    test "waits for the CRDs to be gone too, not the HelmCharts alone", %{opts: opts, dir: dir} do
      {opts, calls} =
        mock_server_with_bundled_traefik(
          dir,
          opts,
          fn _args -> {"", 0} end,
          2,
          "traefik traefik-crd",
          3
        )

      assert Install.server(opts) == {:ok, running(dir)}
      # Asked once before the switch; after it, until the HelmCharts went (the API restarting,
      # then once), then three more times for the CRDs; then once by the prerequisites.
      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir, k3s: true, switch: switch_steps(dir, 6), installation: @oci)
               )
    end

    test "installs on a k3s cluster made without it, and on a cluster that is not k3s", %{
      opts: opts,
      dir: dir
    } do
      calls =
        mock_bundled_traefik(
          "customresourcedefinition.apiextensions.k8s.io/helmcharts.helm.cattle.io",
          ""
        )

      assert Install.server(opts) == {:ok, running(dir)}
      assert calls.() == server_calls(dir, server_steps(dir, k3s: true))

      calls = mock_bundled_traefik("", "")
      assert Install.server(opts) == {:ok, running(dir)}
      assert calls.() == server_calls(dir, server_steps(dir))
    end

    test "pulls a release's chart with the registry credential, in a file only this user reads " <>
           "for the pull alone, and installs it from here",
         %{opts: opts, dir: dir} do
      chart = "oci://ghcr.io/empoweredhouse/charts/ehos@" <> @digest
      opts = Keyword.put(opts, :source, %EhosPlatform.Source{chart: {:oci, chart}, modules: nil})
      calls = mock_chart_pull(chart)

      assert Install.server(opts) == {:ok, running(dir)}
      assert_received {:registry, path, config, mode}
      assert Bitwise.band(mode, 0o777) == 0o600

      assert Jason.decode!(config) == %{
               "auths" => %{"ghcr.io" => %{"auth" => Base.encode64("octocat:#{@token}")}}
             }

      # Installed from the pulled package, with the credential already gone, and all of it after.
      assert_received {:package, true}
      refute File.exists?(path) or File.exists?(Path.dirname(path))

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   chart:
                     pulled_chart_steps(chart, ehos_values(dir), [
                       "--registry-config",
                       tmp("ehos-cluster", "registry.json")
                     ]) ++ seal_steps()
                 )
               )

      # A checkout's chart is packaged here, and pulls nothing of EHOS's.
      calls = record_calls()
      assert Install.server(Keyword.put(opts, :source, @source)) == {:ok, running(dir)}
      assert calls.() == server_calls(dir, server_steps(dir))
    end

    test "ends by naming the command that invites a person", %{opts: opts, dir: dir} do
      record_calls()

      named =
        Keyword.merge(opts,
          server_command: "ehosctl server",
          name_option: "--installation",
          name_in_commands: true
        )

      # ehos-tools#197: the first person is invited with a command of the caller's, not a line
      # of kubectl that a bare `kubectl` shadowed by asdf's shims cannot run. Said so that it is
      # true after an upgrade too, which ends with the same line.
      assert Install.server(named) ==
               {:ok,
                running(dir,
                  invite: "ehosctl server invite EMAIL --installation trial"
                )}

      # Without `:name_in_commands`, it names no installation, as the tunnel it suggests does not.
      record_calls()

      assert Install.server(Keyword.put(opts, :server_command, "ehosctl server")) ==
               {:ok, running(dir, invite: "ehosctl server invite EMAIL")}
    end

    # D-90: what the installation's page says it is, from what `up` recorded.
    test "describes the installation to the chart from where `up` made it", %{
      opts: opts,
      dir: dir
    } do
      for {place, vars, description} <- [
            {%{"provider" => "aws", "aws_account_id" => "1", "region" => "eu-central-1"},
             %{"instance_type" => "t4g.large"},
             ~s({"name":"trial","provider":"aws","region":"eu-central-1","size":"t4g.large"})},
            {%{"provider" => "gcp", "project" => "p", "region" => "europe-west3"},
             %{"machine_type" => "e2-standard-4"},
             ~s({"name":"trial","provider":"gcp","region":"europe-west3","size":"e2-standard-4"})},
            {%{"provider" => "oci", "tenancy_ocid" => "t", "region" => "eu-frankfurt-1"},
             %{"ocpus" => 4, "memory_gbs" => 24},
             ~s({"name":"trial","provider":"oci","region":"eu-frankfurt-1",) <>
               ~s("size":"4 OCPUs, 24 GB"})},
            # The module's default size is not recorded, so it is not said.
            {%{"provider" => "oci", "tenancy_ocid" => "t", "region" => "eu-frankfurt-1"}, %{},
             ~s({"name":"trial","provider":"oci","region":"eu-frankfurt-1"})}
          ] do
        File.write!(Path.join(dir, "installation.json"), Jason.encode!(place))
        File.write!(Path.join(dir, "server.tfvars.json"), Jason.encode!(vars))
        calls = record_calls()

        assert Install.server(opts) == {:ok, running(dir)}

        assert calls.() ==
                 server_calls(dir, server_steps(dir, installation: description))
      end
    end

    test "describes an Oracle server made before installation.json from its variables", %{
      opts: opts,
      dir: dir
    } do
      File.write!(Path.join(dir, "terraform.tfstate"), "{}")

      File.write!(
        Path.join(dir, "server.tfvars.json"),
        ~s({"tenancy_ocid":"t","region":"eu-frankfurt-1","ocpus":2})
      )

      calls = record_calls()
      assert Install.server(opts) == {:ok, running(dir)}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   installation:
                     ~s({"name":"trial","provider":"oci","region":"eu-frankfurt-1",) <>
                       ~s("size":"2 OCPUs"})
                 )
               )
    end

    test "writes the pull credential from a file only this user reads, never from an argument",
         %{opts: opts, dir: dir} do
      mock_secret_files()

      assert Install.server(opts) == {:ok, running(dir)}

      assert_received {:secret, "ehos-pull-credential", contents, mode, path}
      assert Bitwise.band(mode, 0o777) == 0o600
      refute File.exists?(path)

      {config, list} =
        contents
        |> Jason.decode!()
        |> get_and_update_in(["items", Access.at(1), "data", ".dockerconfigjson"], &{&1, nil})

      assert list == %{
               "apiVersion" => "v1",
               "kind" => "List",
               "items" => [
                 @namespace_document,
                 %{
                   "apiVersion" => "v1",
                   "kind" => "Secret",
                   "type" => "kubernetes.io/dockerconfigjson",
                   "metadata" => %{"name" => "ehos-pull-credential", "namespace" => "ehos-system"},
                   "data" => %{".dockerconfigjson" => nil}
                 }
               ]
             }

      assert config |> Base.decode64!() |> Jason.decode!() == %{
               "auths" => %{
                 "ghcr.io" => %{
                   "username" => "octocat",
                   "auth" => Base.encode64("octocat:#{@token}")
                 }
               }
             }
    end

    test "never puts the token on a command line", %{opts: opts, dir: dir} do
      calls = record_calls()
      assert Install.server(opts) == {:ok, running(dir)}

      for {_program, args} <- calls.(), arg <- args do
        refute arg =~ @token
        refute arg =~ Base.encode64("octocat:#{@token}")
      end
    end

    # ehos-tools T-30: the token in the cluster is compared by a hash, not the Secret.
    test "names the pull credential as not new when the token is the one the cluster holds", %{
      opts: opts,
      dir: dir
    } do
      record_calls()

      assert {:ok, report} = Install.server(Keyword.put(opts, :token, "token"))
      assert report == running(dir, pull_new?: false)
      refute inspect(report) =~ "token\""
    end

    test "names the pull credential as new over a held one whose auth is not text", %{
      opts: opts,
      dir: dir
    } do
      held = Base.encode64(~s({"auths":{"ghcr.io":{"auth":null}}}))
      record_calls([{{:kubectl, elem(held_credential_step(), 1)}, held_secret(held)}])

      assert Install.server(Keyword.put(opts, :token, "token")) == {:ok, running(dir)}
    end

    test "says what kubectl said when it cannot read the held pull credential", %{opts: opts} do
      record_calls([
        {{:kubectl, elem(held_credential_step(), 1)},
         {"The connection to the server was refused", 1}}
      ])

      assert Install.server(opts) ==
               {:error, failed("kubectl", "The connection to the server was refused")}
    end

    test "names OpenBao's key as new when the chart makes its Secret, and gives its name", %{
      opts: opts,
      dir: dir
    } do
      record_calls(seal_answers(nil, @seal))
      assert Install.server(opts) == {:ok, running(dir, seal_new?: true)}

      named = put_in(@seal, ["metadata", "name"], "office-seal")

      record_calls(
        [
          {{:helm, ["get", "values", "ehos"]},
           {Jason.encode!(%{"secrets" => %{"seal" => %{"existingSecret" => "office-seal"}}}), 0}}
        ] ++ seal_answers(nil, named, "office-seal")
      )

      assert {:ok, report} = Install.server(opts)

      assert Enum.find(report.secrets, &(&1.kind == :openbao_key)) ==
               %Secret{kind: :openbao_key, place: "ehos-system/office-seal", new?: true}
    end

    test "names OpenBao's key as not new when a new chart changes its labels alone, and new when its keys change",
         %{opts: opts, dir: dir} do
      relabelled =
        @seal
        |> put_in(["metadata", "resourceVersion"], "2")
        |> put_in(["metadata", "labels"], %{"helm.sh/chart" => "ehos-0.6.0"})

      record_calls(seal_answers(@seal, relabelled))
      assert Install.server(opts) == {:ok, running(dir)}

      rotated = put_in(@seal, ["data", "previous"], @seal["data"]["current"])
      record_calls(seal_answers(@seal, rotated))
      assert Install.server(opts) == {:ok, running(dir, seal_new?: true)}

      made_again = put_in(@seal, ["metadata", "uid"], "5f1c0e2a-0000-4000-8000-000000000002")
      record_calls(seal_answers(@seal, made_again))
      assert Install.server(opts) == {:ok, running(dir, seal_new?: true)}
    end

    test "names OpenBao's key and the pull credential as new on the run after one that failed once it made them",
         %{opts: opts, dir: dir} do
      record_calls(
        [{{:kubectl, ["get", "clusters.postgresql.cnpg.io"]}, {"The connection was refused", 1}}] ++
          seal_answers(nil, @seal)
      )

      assert {:error, _failed} = Install.server(opts)

      # The token is the one the cluster holds now, but the failed run wrote it.
      record_calls()

      assert Install.server(Keyword.put(opts, :token, "token")) ==
               {:ok, running(dir, seal_new?: true)}

      record_calls()

      assert Install.server(Keyword.put(opts, :token, "token")) ==
               {:ok, running(dir, pull_new?: false)}
    end

    # Helm makes the Secret before it waits, and the wait can fail.
    test "names OpenBao's key as new on the run after one whose chart failed once Helm made it",
         %{opts: opts, dir: dir} do
      [read, charted] = seal_answers(nil, @seal)

      record_calls([
        read,
        {{:helm, ["upgrade", "--install", "ehos"]},
         fn ->
           Process.put(:charted, true)
           {"Error: context deadline exceeded", 1}
         end}
      ])

      assert Install.server(opts) == {:error, failed("helm", "Error: context deadline exceeded")}

      _charted = charted
      record_calls()
      assert Install.server(opts) == {:ok, running(dir, seal_new?: true)}
    end

    # ehos-tools#1869: the installation may name another Secret than the chart's own.
    test "says that it could not read OpenBao's key after the chart, and on the next run that it cannot tell if the key is new",
         %{opts: opts, dir: dir} do
      test = self()
      opts = Keyword.put(opts, :progress, &send(test, {:progress, &1}))
      without_key = Enum.reject(running(dir).secrets, &(&1.kind == :openbao_key))

      warning =
        {:warning, "ehosctl could not read OpenBao's key, so it does not say where the key is.",
         "The Helm release ehos names the Secret of the key in secrets.seal.existingSecret. If that value is empty, the Secret is ehos-system/ehos-openbao-seal. " <>
           "Read that value before you copy a key by hand. `ehosctl server recovery-kit --installation trial` reads the key again, and writes it in the recovery kit."}

      values_unread =
        {{:helm, ["get", "values", "ehos"]},
         fn -> if Process.get(:charted), do: {"Error: timed out", 1} end}

      for answers <- [
            seal_answers(@seal, :failed),
            [values_unread | seal_answers(@seal, @seal)]
          ] do
        Process.delete(:charted)
        record_calls(answers)
        assert {:ok, report} = Install.server(opts)

        assert Enum.reject(report.secrets, &(&1.kind == :second_factor_key)) ==
                 Enum.reject(without_key, &(&1.kind == :second_factor_key))

        assert warning in for({:progress, event} <- drain(), do: event)

        record_calls()
        assert {:ok, report} = Install.server(opts)

        assert Enum.find(report.secrets, &(&1.kind == :openbao_key)) ==
                 %Secret{kind: :openbao_key, place: "ehos-system/ehos-openbao-seal"}

        assert unsure_seal("ehos-openbao-seal") in for({:progress, event} <- drain(), do: event)

        record_calls()
        assert Install.server(opts) == {:ok, running(dir)}

        refute unsure_seal("ehos-openbao-seal") in for({:progress, event} <- drain(), do: event)
      end
    end

    test "names a key that a failed run made as new, also when the run between could not read it",
         %{opts: opts, dir: dir} do
      test = self()
      opts = Keyword.put(opts, :progress, &send(test, {:progress, &1}))

      record_calls(
        [{{:kubectl, ["get", "clusters.postgresql.cnpg.io"]}, {"The connection was refused", 1}}] ++
          seal_answers(nil, @seal)
      )

      assert {:error, _failed} = Install.server(opts)

      record_calls(seal_answers(@seal, :failed))
      assert {:ok, _report} = Install.server(opts)

      record_calls()
      assert {:ok, report} = Install.server(opts)

      assert Enum.find(report.secrets, &(&1.kind == :openbao_key)) ==
               Enum.find(running(dir, seal_new?: true).secrets, &(&1.kind == :openbao_key))

      refute unsure_seal("ehos-openbao-seal") in for({:progress, event} <- drain(), do: event)
    end

    test "does not say that OpenBao's key is new when Helm could not name its Secret before the chart",
         %{opts: opts} do
      test = self()
      opts = Keyword.put(opts, :progress, &send(test, {:progress, &1}))
      named = Jason.encode!(%{"secrets" => %{"seal" => %{"existingSecret" => "office-seal"}}})

      record_calls([
        {{:helm, ["get", "values", "ehos"]},
         fn -> if Process.get(:charted), do: {named, 0}, else: {"Error: timed out", 1} end}
        | seal_answers(@seal, @seal, "office-seal")
      ])

      assert {:ok, report} = Install.server(opts)

      assert Enum.find(report.secrets, &(&1.kind == :openbao_key)) ==
               %Secret{kind: :openbao_key, place: "ehos-system/office-seal"}

      assert unsure_seal("office-seal") in for({:progress, event} <- drain(), do: event)
    end

    test "names the key of second factors as new when the chart makes its Secret or its key changes",
         %{opts: opts, dir: dir} do
      record_calls(second_factor_answers(nil, @second_factor))
      assert Install.server(opts) == {:ok, running(dir, second_factor_new?: true)}

      relabelled = put_in(@second_factor, ["metadata", "uid"], "another")
      record_calls(second_factor_answers(@second_factor, relabelled))
      assert Install.server(opts) == {:ok, running(dir)}

      record_calls(second_factor_answers(@second_factor, second_factor("another key")))
      assert Install.server(opts) == {:ok, running(dir, second_factor_new?: true)}
    end

    test "names no key of second factors for an EHOS that has none", %{opts: opts, dir: dir} do
      record_calls(second_factor_answers(nil, nil))

      assert {:ok, report} = Install.server(opts)
      assert report.secrets == without_second_factor(running(dir))
    end

    test "names the Secret the installation has for the key of second factors", %{opts: opts} do
      record_calls([
        {{:helm, ["get", "values", "ehos"]}, second_factor_named("office-key")},
        {{:kubectl, ["get", "secret", "office-key"]}, {Jason.encode!(@second_factor), 0}}
      ])

      assert {:ok, report} = Install.server(opts)

      assert List.last(report.secrets) ==
               %Secret{kind: :second_factor_key, place: "ehos-system/office-key"}
    end

    test "says at once that EHOS reads another key of second factors from another Secret, also when the run fails",
         %{opts: opts, dir: dir} do
      test = self()
      opts = Keyword.put(opts, :progress, &send(test, {:progress, &1}))

      # The release names office-key until the chart, and the chart's own Secret after it.
      renamed = [
        {{:helm, ["get", "values", "ehos"]},
         fn -> second_factor_named(if Process.get(:charted), do: "", else: "office-key") end},
        {{:kubectl, ["get", "secret", "office-key"]},
         {Jason.encode!(second_factor("the company's key")), 0}}
        | second_factor_answers(nil, @second_factor)
      ]

      warning =
        {:warning,
         "EHOS now reads the key of second factors from #{@second_factor_place}, not from ehos-system/office-key.",
         "The two keys are different. EHOS refuses each code from an app that a person added with the first key. " <>
           "To use the first key again, make the Helm release ehos name the first Secret, in governance.secondFactorKey.existingSecret. " <>
           "If you keep the new key, write a new recovery kit with `ehosctl server recovery-kit --installation trial`, and give it to the company that owns the installation."}

      record_calls(renamed)
      assert {:ok, report} = Install.server(opts)
      assert report.secrets == without_second_factor(running(dir))
      assert warning in for({:progress, event} <- drain(), do: event)

      # The new key is still one to store when the person keeps it.
      record_calls()
      assert Install.server(opts) == {:ok, running(dir, second_factor_new?: true)}
      _said = drain()

      Process.delete(:charted)

      record_calls([
        {{:kubectl, ["get", "clusters.postgresql.cnpg.io"]}, {"The connection was refused", 1}}
        | renamed
      ])

      assert {:error, _failed} = Install.server(opts)
      assert warning in for({:progress, event} <- drain(), do: event)
    end

    # The last revision failed and named the chart's Secret; the caller gives the deployed one's.
    test "does not advise against the Secret of the key of second factors that the caller names",
         %{opts: opts} do
      test = self()

      opts =
        Keyword.merge(opts,
          progress: &send(test, {:progress, &1}),
          second_factor_key_secret: "office-key"
        )

      record_calls([
        {{:helm, ["get", "values", "ehos"]},
         fn -> second_factor_named(if Process.get(:charted), do: "office-key", else: "") end},
        {{:kubectl, ["get", "secret", "office-key"]},
         {Jason.encode!(second_factor("the company's key")), 0}}
        | second_factor_answers(@second_factor, @second_factor)
      ])

      assert {:ok, report} = Install.server(opts)

      assert List.last(report.secrets) ==
               %Secret{kind: :second_factor_key, place: "ehos-system/office-key", new?: true}

      refute Enum.any?(
               drain(),
               &match?({:progress, {:warning, "EHOS now reads" <> _rest, _}}, &1)
             )
    end

    test "does not advise against the chart's Secret when the caller asks for it", %{
      opts: opts,
      dir: dir
    } do
      test = self()

      opts =
        Keyword.merge(opts,
          progress: &send(test, {:progress, &1}),
          second_factor_key_secret: nil
        )

      record_calls([
        {{:helm, ["get", "values", "ehos"]},
         fn -> second_factor_named(if Process.get(:charted), do: "", else: "office-key") end},
        {{:kubectl, ["get", "secret", "office-key"]},
         {Jason.encode!(second_factor("the company's key")), 0}}
        | second_factor_answers(@second_factor, @second_factor)
      ])

      assert Install.server(opts) == {:ok, running(dir, second_factor_new?: true)}

      refute Enum.any?(
               drain(),
               &match?({:progress, {:warning, "EHOS now reads" <> _rest, _}}, &1)
             )
    end

    test "says nothing of a new Secret's name that holds the same key of second factors",
         %{opts: opts, dir: dir} do
      record_calls([
        {{:helm, ["get", "values", "ehos"]},
         fn -> second_factor_named(if Process.get(:charted), do: "", else: "office-key") end},
        {{:kubectl, ["get", "secret", "office-key"]}, {Jason.encode!(@second_factor), 0}}
        | second_factor_answers(nil, @second_factor)
      ])

      assert Install.server(opts) == {:ok, running(dir)}
    end

    test "names the key of second factors as new on the run after one that could not read it, once",
         %{opts: opts, dir: dir} do
      record_calls(second_factor_answers(@second_factor, :failed))
      assert {:ok, report} = Install.server(opts)
      assert report.secrets == without_second_factor(running(dir))

      record_calls()
      assert Install.server(opts) == {:ok, running(dir, second_factor_new?: true)}

      record_calls()
      assert Install.server(opts) == {:ok, running(dir)}
    end

    test "does not name the chart's own Secrets when Helm cannot say which ones hold the keys",
         %{opts: opts, dir: dir} do
      calls = record_calls([{{:helm, ["get", "values", "ehos"]}, {"Error: timed out", 1}}])

      assert {:ok, report} = Install.server(opts)

      assert report.secrets ==
               Enum.reject(running(dir).secrets, &(&1.kind in [:openbao_key, :second_factor_key]))

      refute Enum.any?(calls.(), fn {_program, args} ->
               "ehos-governance-second-factor-key" in args or "ehos-openbao-seal" in args
             end)
    end

    test "names the pseudonym key as new when the chart makes its Secret or its key changes",
         %{opts: opts, dir: dir} do
      opts = Keyword.put(opts, :ei, true)

      for {before, after_, new?} <- [
            {nil, @pseudonym, true},
            {@pseudonym, put_in(@pseudonym, ["metadata", "uid"], "another"), false},
            {@pseudonym, put_in(@pseudonym, ["data", "key"], Base.encode64("another key")), true},
            {:failed, @pseudonym, true}
          ] do
        record_calls(key_answers(before, after_, "ehos-ei-pseudonym-key"))
        assert Install.server(opts) == {:ok, running(dir, ei: [new?: new?])}
      end
    end

    # A change with Helm that failed left the name out, and a recipient may have read since: EHOS
    # then took the chart's key, and this run gives it the company's.
    test "names the pseudonym key as new when the release named another Secret before the run",
         %{opts: opts, dir: dir} do
      own = %{"ei.pseudonymKey.existingSecret" => "office-key"}
      company = put_in(@pseudonym, ["data", "key"], Base.encode64("the company's key"))
      [_read, charted] = key_answers(nil, nil, "office-key")

      record_calls([
        {{:helm, ["get", "values", "ehos"]},
         fn -> pseudonym_named(if Process.get(:charted), do: "office-key") end},
        {pseudonym_step(), {Jason.encode!(@pseudonym), 0}},
        {pseudonym_step("office-key"), {Jason.encode!(company), 0}},
        charted
      ])

      assert opts |> Keyword.merge(ei: true, own_secrets: own) |> Install.server() ==
               {:ok, running(dir, ei: [name: "office-key", new?: true])}
    end

    test "names the pseudonym key as new on the run after one that failed once the chart made it, or could not read it",
         %{opts: opts, dir: dir} do
      opts = Keyword.put(opts, :ei, true)

      record_calls([
        {{:kubectl, ["get", "clusters.postgresql.cnpg.io"]}, {"The connection was refused", 1}}
        | key_answers(nil, @pseudonym, "ehos-ei-pseudonym-key")
      ])

      assert {:error, _failed} = Install.server(opts)

      record_calls()
      assert Install.server(opts) == {:ok, running(dir, ei: [new?: true])}

      record_calls(key_answers(@pseudonym, :failed, "ehos-ei-pseudonym-key"))
      assert {:ok, report} = Install.server(opts)

      assert report.secrets ==
               Enum.reject(running(dir, ei: []).secrets, &(&1.kind == :ei_pseudonym_key))

      record_calls()
      assert Install.server(opts) == {:ok, running(dir, ei: [new?: true])}

      record_calls()
      assert Install.server(opts) == {:ok, running(dir, ei: [])}
    end

    test "names the pseudonym key as new after a failed run, also when a run without the role came between",
         %{opts: opts, dir: dir} do
      with_role = Keyword.put(opts, :ei, true)

      record_calls([
        {{:kubectl, ["get", "clusters.postgresql.cnpg.io"]}, {"The connection was refused", 1}}
        | key_answers(nil, @pseudonym, "ehos-ei-pseudonym-key")
      ])

      assert {:error, _failed} = Install.server(with_role)

      record_calls()
      assert Install.server(opts) == {:ok, running(dir)}
      assert Install.server(with_role) == {:ok, running(dir, ei: [new?: true])}
      assert Install.server(with_role) == {:ok, running(dir, ei: [])}
    end

    # The warnings of both keys wait in one file.
    test "names the key it can read as new after a failed run, and OpenBao's or the pseudonym key on the run that reads it",
         %{opts: opts, dir: dir} do
      opts = Keyword.put(opts, :ei, true)

      for {name, unread, kind, first, second} <- [
            {"ehos-openbao-seal", @seal, :openbao_key, [ei: [new?: true]],
             [seal_new?: true, ei: []]},
            {"ehos-ei-pseudonym-key", @pseudonym, :ei_pseudonym_key, [seal_new?: true, ei: []],
             [ei: [new?: true]]}
          ] do
        record_calls([
          {{:kubectl, ["get", "clusters.postgresql.cnpg.io"]}, {"The connection was refused", 1}}
          | seal_answers(nil, @seal) ++ key_answers(nil, @pseudonym, "ehos-ei-pseudonym-key")
        ])

        assert {:error, _failed} = Install.server(opts)

        record_calls(key_answers(unread, :failed, name))
        read = running(dir, first)

        assert Install.server(opts) ==
                 {:ok, %{read | secrets: Enum.reject(read.secrets, &(&1.kind == kind))}}

        record_calls()
        assert Install.server(opts) == {:ok, running(dir, second)}
        assert Install.server(opts) == {:ok, running(dir, ei: [])}
      end
    end

    # The names under an sslip.io host, and under one with public certificates, resolve already.
    test "says no DNS record for the role ei under any host of sslip.io", %{opts: opts} do
      record_calls([
        {{:kubectl, ["get", "secret", "ehos-local-ca"]}, {Base.encode64(@own_sslip_pem), 0}}
      ])

      host = "acme.152-70-8-238.sslip.io"
      assert {:ok, report} = opts |> Keyword.merge(ei: true, host: host) |> Install.server()
      assert List.last(report.values) == {"Role ei", "https://ei.#{host}/"}
    end

    test "says which DNS record the role ei needs under a host of the company's own", %{
      opts: opts
    } do
      record_calls([
        {{:kubectl, ["get", "secret", "ehos-local-ca"]}, {Base.encode64(@example_org_pem), 0}}
      ])

      assert {:ok, report} =
               opts |> Keyword.merge(ei: true, host: "ehos.example.org") |> Install.server()

      assert Enum.take(report.values, -2) == [
               {"Role ei", "https://ei.ehos.example.org/"},
               {"DNS record",
                "ei.ehos.example.org needs an A record with the address of the server, unless " <>
                  "*.ehos.example.org has one."}
             ]
    end

    # A chart that knows the role makes the key with it.
    test "warns that this EHOS does not run the role ei when its chart made no pseudonym key", %{
      opts: opts,
      dir: dir
    } do
      test = self()
      opts = Keyword.merge(opts, ei: true, progress: &send(test, {:progress, &1}))

      record_calls(key_answers(nil, nil, "ehos-ei-pseudonym-key"))
      assert Install.server(opts) == {:ok, running(dir)}

      assert for({:progress, {:warning, "This EHOS" <> _, _} = warning} <- drain(), do: warning) ==
               [
                 {:warning, "This EHOS does not run the role ei, so no recipient can read.",
                  "Its chart made no pseudonym key, and each chart with this role makes one. " <>
                    "The installation keeps the setting: when you upgrade to an EHOS with the " <>
                    "role, the role starts, and production data can leave the installation. To " <>
                    "prevent this, give --no-ei."}
               ]
    end

    # The pods of the role can run with the key that they read as they started.
    test "gives the address of the role ei when a Secret of the installation's own has no key", %{
      opts: opts,
      dir: dir
    } do
      test = self()
      opts = Keyword.merge(opts, ei: true, progress: &send(test, {:progress, &1}))

      for name <- ["office-key", "ehos-ei-pseudonym-key"] do
        record_calls([
          {{:helm, ["get", "values", "ehos"]}, pseudonym_named(name)}
          | key_answers(nil, nil, name)
        ])

        own = %{"ei.pseudonymKey.existingSecret" => name}

        assert opts |> Keyword.put(:own_secrets, own) |> Install.server() ==
                 {:ok, %{running(dir, ei: []) | secrets: running(dir).secrets}}

        refute Enum.any?(drain(), &match?({:progress, {:warning, "This EHOS" <> _, _}}, &1))
      end
    end

    test "keeps the credential the cluster holds when no token is given", %{opts: opts, dir: dir} do
      calls = record_calls([{pull_credential_step(), {"secret/ehos-pull-credential\n", 0}}])

      assert Install.server(Keyword.put(opts, :token, "")) ==
               {:ok, running(dir, pull_new?: false)}

      assert calls.() ==
               server_calls(dir, server_steps(dir, credential: [pull_credential_step()]))
    end

    test "asks the GitHub CLI whose token it is when no user is given", %{opts: opts, dir: dir} do
      calls = record_calls([{{"gh", ["api", "user", "--jq", ".login"]}, {"octocat\n", 0}}])

      assert Install.server(Keyword.put(opts, :username, nil)) == {:ok, running(dir)}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   credential: [
                     {"gh", ["api", "user", "--jq", ".login"]},
                     held_credential_step() | pull_credential_steps()
                   ]
                 )
               )
    end

    test "takes the login past a notice the GitHub CLI prints after it", %{opts: opts, dir: dir} do
      mock_secret_files([
        {{"gh", ["api", "user", "--jq", ".login"]},
         {"octocat\n\nA new release of gh is available: 2.80.0 → 2.81.0\n", 0}}
      ])

      assert Install.server(Keyword.put(opts, :username, nil)) == {:ok, running(dir)}
      assert_received {:secret, "ehos-pull-credential", contents, _mode, _path}
      %{"items" => [_namespace, secret]} = Jason.decode!(contents)
      config = secret["data"][".dockerconfigjson"] |> Base.decode64!() |> Jason.decode!()

      assert config == %{
               "auths" => %{
                 "ghcr.io" => %{
                   "username" => "octocat",
                   "auth" => Base.encode64("octocat:#{@token}")
                 }
               }
             }
    end

    test "takes the host it is given instead of the tunnel's address", %{opts: opts, dir: dir} do
      # The CA as cert-manager issues it for that host.
      calls =
        record_calls([
          {{:kubectl, ["get", "secret", "ehos-local-ca"]}, {Base.encode64(@example_org_pem), 0}}
        ])

      host = "ehos.example.org"
      assert Install.server(Keyword.put(opts, :host, host)) == {:ok, running(dir, host: host)}
      assert calls.() == server_calls(dir, server_steps(dir, host: host))
    end

    test "rolls CoreDNS out by the rule's hash, the same for the same rule", %{
      opts: opts,
      dir: dir
    } do
      calls = record_calls()
      assert Install.server(opts) == {:ok, running(dir)}
      assert Install.server(opts) == {:ok, running(dir)}
      # Rolled out, never restarted.
      assert calls.() == server_calls(dir, server_steps(dir) ++ server_steps(dir))
    end

    test "waits until a CA that constrains names alone is issued again excluding IP addresses, and says to trust the new one",
         %{opts: opts, dir: dir} do
      test_pid = self()
      # Before the apply, and once after it, the CA is as it was; then it is issued again.
      calls = mock_ca_issued_again(@names_only_pem)

      progress = fn line -> send(test_pid, {:progress, line}) end
      assert Install.server(Keyword.put(opts, :progress, progress)) == {:ok, running(dir)}

      assert for({:progress, line} <- drain(), do: line) ==
               server_progress(
                 ca: [
                   "Creating the installation's CA for #{@host} (local-ca.yaml)",
                   "Waiting for the certificate cert-manager/ehos-local-ca",
                   @issued_again
                 ]
               )

      # Renewed as `cmctl renew` does: its key and name stay, so what it signed still verifies.
      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   ca:
                     ca_steps(:renewed) ++
                       [abandoned_step()] ++
                       seal_steps()
                 )
               )
    end

    # eh-os D-124: `--host` moved the console, and the CA still permits the old host.
    test "issues the CA again for a host it did not permit, with the same key", %{
      opts: opts,
      dir: dir
    } do
      test_pid = self()
      # Before the apply, and once after it, the CA permits the old host; then it is issued again.
      calls = mock_ca_issued_again(@other_host_pem)

      progress = fn line -> send(test_pid, {:progress, line}) end
      assert Install.server(Keyword.put(opts, :progress, progress)) == {:ok, running(dir)}

      assert for({:progress, line} <- drain(), do: line) ==
               server_progress(
                 ca: [
                   "Creating the installation's CA for #{@host} (local-ca.yaml)",
                   "Waiting for the certificate cert-manager/ehos-local-ca",
                   @issued_again
                 ]
               )

      # Renewed as `cmctl renew` does: its key and name stay, so what it signed still verifies.
      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   ca:
                     ca_steps(:renewed) ++
                       [abandoned_step()] ++
                       seal_steps()
                 )
               )
    end

    # eh-os D-241: EHOS runs on a server of 2 CPUs and 4952 MiB of memory, by what the node has.
    test "warns, and goes on, when the nodes have less than the minimum server", %{
      opts: opts,
      dir: dir
    } do
      # 4952 MiB is 5070848Ki.
      for {capacity, warning} <- [
            {"2/5070848Ki", []},
            {"4/8024544Ki", []},
            {"1 1/2535424Ki 2535424Ki", []},
            {"1/5070848Ki", [cpu_warning(1000)]},
            {"1999m/5070848Ki", [cpu_warning(1999)]},
            {"2/5070847Ki", [memory_warning(4951)]},
            {"2/4Gi", [memory_warning(4096)]},
            {"1/4005888Ki", [cpu_and_memory_warning(1000, 3912)]},
            {"Warning: a/b line first\n1/4005888Ki", [cpu_and_memory_warning(1000, 3912)]},
            # What cannot be read is not judged, and does not hide the other.
            {"1/lots", [cpu_warning(1000)]},
            {"some/4Gi", [memory_warning(4096)]},
            {"/", []},
            {"", []}
          ] do
        record_calls([{capacity_step(), {capacity, 0}}])

        test = self()

        assert Install.server(Keyword.put(opts, :progress, &send(test, {:progress, &1}))) ==
                 {:ok, running(dir)}

        assert for({:progress, line} <- drain(), do: line) == server_progress(checks: warning),
               capacity
      end
    end

    # Without the name, the command resizes whichever server is the operator's default.
    test "names the installation in the command that gives a larger server", %{opts: opts} do
      record_calls([{capacity_step(), {"1/4Gi", 0}}])
      test = self()

      opts =
        Keyword.merge(opts,
          name_option: "--installation",
          name_in_commands: true,
          progress: &send(test, {:progress, &1})
        )

      assert {:ok, _report} = Install.server(opts)

      assert [advice] = for({:progress, {:warning, _short, advice}} <- drain(), do: advice)

      assert advice =~
               "run `ehosctl server up --ocpus 2 --memory-gb 6 --installation trial`."
    end

    test "gives the minimum server, for a caller that holds EHOS's requests to it" do
      assert Install.minimum_server() == %{memory_mib: 4952, millicores: 2000}
    end

    # eh-os#923, eh-os D-148: on 1.36 a policy made again refused every new environment's pods.
    test "warns, and goes on, when the API server is older than Kubernetes 1.37", %{
      opts: opts,
      dir: dir
    } do
      for {answer, warning} <- [
            {{version_json("1", "36", "v1.36.4+k3s1"), 0}, [kubernetes_warning("v1.36.4+k3s1")]},
            # kubectl's own warnings, before the answer or after it.
            {{"Warning: a line first\n" <> version_json("1", "30+", "v1.30.2-gke.1"), 0},
             [kubernetes_warning("v1.30.2-gke.1")]},
            {{version_json("1", "35", "v1.35.0") <> "\nWarning: a line after\n", 0},
             [kubernetes_warning("v1.35.0")]},
            {{version_json("1", "37", "v1.37.1+k3s1"), 0}, []},
            {{version_json("1", "38", "v1.38.0"), 0}, []},
            {{"not JSON", 0}, []},
            {{"Error from server (Forbidden): forbidden", 1}, []}
          ] do
        record_calls([{version_step(), answer}])
        test = self()

        assert Install.server(Keyword.put(opts, :progress, &send(test, {:progress, &1}))) ==
                 {:ok, running(dir)}

        assert for({:progress, line} <- drain(), do: line) == server_progress(checks: warning),
               inspect(answer)
      end
    end

    test "reads the API server's version from its /version answer" do
      assert Install.server_version(version_json("1", "36", "v1.36.4+k3s1")) ==
               {1, 36, "v1.36.4+k3s1"}

      assert Install.server_version(version_json("1", "27+", "v1.27.3-gke.100")) ==
               {1, 27, "v1.27.3-gke.100"}

      assert Install.server_version(version_json("1", "35", "v1.35.0") <> "\nWarning: after") ==
               {1, 35, "v1.35.0"}

      # Printed, so only what reads as a version.
      assert Install.server_version(version_json("1", "36", "v1.36\e]8;;x\a")) == {1, 36, "1.36"}
      # A credential plugin's line, braces and all, before the answer or after it.
      assert Install.server_version(
               ~s|I1029 exec plugin: {"msg":"cached"}\n| <> version_json("1", "35", "v1.35.0")
             ) == {1, 35, "v1.35.0"}

      assert Install.server_version(version_json("1", "35", "v1.35.0") <> "\nW1029 note {x}\n") ==
               {1, 35, "v1.35.0"}

      # A credential plugin's JSON of its own, on a line before the answer.
      assert Install.server_version(
               ~s|{"level":"info","msg":"token cached"}\n| <> version_json("1", "35", "v1.35.0")
             ) == {1, 35, "v1.35.0"}

      # JSON of its own after the answer; an object shaped like it, but no answer, before it.
      assert Install.server_version(
               version_json("1", "35", "v1.35.0") <> ~s|\n{"level":"info"}\n|
             ) ==
               {1, 35, "v1.35.0"}

      assert Install.server_version(
               ~s|{"major":"x","minor":"y","gitVersion":"vx"}\n| <>
                 version_json("1", "35", "v1.35.0")
             ) == {1, 35, "v1.35.0"}

      assert Install.server_version(
               ~s|{"major":"0","minor":"4"}\n| <> version_json("1", "35", "v1.35.0")
             ) == {1, 35, "v1.35.0"}

      # An answer far larger than `/version`'s is not searched.
      assert Install.server_version(
               String.duplicate(~s|{"level":"info"}\n|, 5_000) <>
                 version_json("1", "35", "v1.35.0")
             ) == nil

      assert Install.server_version(~s|{"major": 1, "minor": "35"}|) == nil
      assert Install.server_version(version_json("1", "x", "v1.x")) == nil
      assert Install.server_version(~s|{"serverVersion": {"major": "1", "minor": "36"}}|) == nil
      assert Install.server_version("") == nil
    end

    test "reads CPU quantities as millicores" do
      assert Install.millicores("2") == 2000
      assert Install.millicores("1930m 4") == 5930
      assert Install.millicores("Warning: a line first\n1") == 1000
      assert Install.millicores("") == nil
      assert Install.millicores("1.5") == nil
    end

    test "reads memory quantities as bytes" do
      assert Install.memory_bytes("8024544Ki") == 8_217_133_056
      assert Install.memory_bytes("4Gi 512Mi") == 4_831_838_208
      assert Install.memory_bytes("1Ti") == 1_099_511_627_776
      assert Install.memory_bytes("5G 1M 1k 1") == 5_001_001_001
      assert Install.memory_bytes("") == nil
      assert Install.memory_bytes("4Gi lots") == nil
      assert Install.memory_bytes("1.5Gi") == nil
    end

    test "refuses the environment given as a map before it runs anything, and says none of it",
         %{opts: opts} do
      mock_nothing_runs()

      assert_raise ArgumentError,
                   ":env must name a module that implements EhosPlatform.Env",
                   fn ->
                     Install.server(Keyword.put(opts, :env, %{"GHCR_TOKEN" => "fixture-token"}))
                   end
    end

    # ehos-tools#543: Keyword.fetch!/2's KeyError would hold every option, the token among them.
    test "refuses a missing :source by its name before it runs anything, and holds none of the options",
         %{opts: opts} do
      mock_nothing_runs()

      error = assert_raise KeyError, fn -> Install.server(Keyword.delete(opts, :source)) end

      assert error == %KeyError{key: :source}
    end

    test "refuses a missing :server_command or :name_option by its name, before it runs anything",
         %{opts: opts} do
      mock_nothing_runs()

      for key <- [:server_command, :name_option] do
        error = assert_raise KeyError, fn -> Install.server(Keyword.delete(opts, key)) end

        assert error == %KeyError{key: key}
      end
    end

    test "refuses :sleep, which :clock replaced, before it runs anything", %{opts: opts} do
      mock_nothing_runs()

      error =
        assert_raise ArgumentError, fn ->
          Install.server(Keyword.put(opts, :sleep, fn _ms -> :ok end))
        end

      assert Exception.message(error) ==
               ":sleep is no longer taken; give :clock, a module that implements EhosPlatform.Clock"
    end

    # eh-os#846: its Traefik would not serve an older EHOS's console; refused before anything runs.
    test "installs no EHOS before 0.17.0, running nothing", %{opts: opts} do
      calls = record_calls()
      old = %{"version" => "0.16.0", "image" => "i", "chart" => "c"}

      assert Install.server(Keyword.put(opts, :installed, old)) ==
               {:error,
                "EHOS 0.16.0 keeps its console's route where the Traefik this installer installs " <>
                  "no longer reads (eh-os D-117): its console would not answer. Install 0.17.0 " <>
                  "or later. Nothing was changed"}

      assert calls.() == []
    end

    test "keeps the password out of what a failed apply printed", %{opts: opts} do
      password = "s3cret"

      record_calls([
        {secret_apply_step("ehos-smtp"),
         {"error: rejected #{password} (#{Base.encode64(password)})", 1}}
      ])

      mail = %{"from" => "a@b.cd", "smtp" => %{"host" => "h", "port" => 587, "username" => "u"}}

      assert opts
             |> Keyword.put(:mail, mail)
             |> Keyword.put(:smtp_password, password)
             |> Install.server() ==
               {:error, failed("kubectl", "error: rejected [the password] ([the password])")}
    end

    # What runs is recorded before the restart: one that fails leaves the record true, and the
    # Secret marked for the next run.
    test "records what runs before it restarts for a password", %{opts: opts, dir: dir} do
      mail = %{"from" => "a@b.cd", "smtp" => %{"host" => "h", "port" => 587, "username" => "u"}}

      record_calls([
        {{:kubectl, ["rollout", "status", "deployment/ehos-governance"]},
         {"error: timed out waiting for the condition", 1}}
      ])

      assert opts
             |> Keyword.put(:mail, mail)
             |> Keyword.put(:smtp_password, "new")
             |> Install.server() ==
               {:error, failed("kubectl", "error: timed out waiting for the condition")}

      assert dir
             |> Path.join("install.json")
             |> File.read!()
             |> Jason.decode!()
             |> Map.get("digest") == @digest
    end

    test "refuses a password with no user to give it to", %{opts: opts, dir: dir} do
      calls = record_calls()
      mail = %{"from" => "a@b.cd", "smtp" => %{"host" => "h", "port" => 587}}

      assert opts
             |> Keyword.put(:mail, mail)
             |> Keyword.put(:smtp_password, "p")
             |> Install.server() ==
               {:error,
                "SMTP_PASSWORD is set, but no SMTP user is: name the user the password belongs " <>
                  "to, or unset SMTP_PASSWORD. Nothing was changed."}

      # Before anything changes, the pull credential included.
      assert calls.() == server_calls(dir, checked_steps() ++ [console_issuer_step()])
    end

    test "installs nothing when the console's Certificate cannot be read", %{opts: opts, dir: dir} do
      calls =
        record_calls([
          {{:kubectl, console_certificate_step() |> elem(1)},
           {"The connection to the server was refused", 1}}
        ])

      assert Install.server(opts) ==
               {:error, failed("kubectl", "The connection to the server was refused")}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   chart: [package_step(), console_certificate_step()] ++ seal_steps(),
                   databases: []
                 )
               )
    end

    test "installs nothing when the chart cannot be rendered", %{opts: opts, dir: dir} do
      calls =
        record_calls([
          {{:kubectl, ["get", "certificate"]}, {"ehos-governance-tls=Ingress", 0}},
          {{"helm", ["template", "ehos"]},
           {"Error: template: ehos/templates/governance.yaml: required value", 1}}
        ])

      assert Install.server(opts) ==
               {:error,
                failed("helm", "Error: template: ehos/templates/governance.yaml: required value")}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   chart: [
                     package_step(),
                     console_certificate_step(),
                     render_step(ehos_values(dir))
                     | seal_steps()
                   ],
                   databases: []
                 )
               )
    end

    test "installs nothing when the console's Certificate cannot be handed over", %{
      opts: opts,
      dir: dir
    } do
      calls =
        record_calls([
          {{:kubectl, ["get", "certificate", "ehos-governance-tls"]},
           {"ehos-governance-tls=Ingress", 0}},
          {{:kubectl, ["patch", "certificate"]}, {"Error from server (Forbidden)", 1}},
          {{"helm", ["template", "ehos"]}, {@chart_with_certificate, 0}}
        ])

      assert Install.server(opts) ==
               {:error, failed("kubectl", "Error from server (Forbidden)")}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   chart: [
                     package_step(),
                     console_certificate_step(),
                     render_step(ehos_values(dir)),
                     hand_over_step()
                     | seal_steps()
                   ],
                   databases: []
                 )
               )
    end

    test "refuses, writing nothing, to switch a server unless told to", %{opts: opts, dir: dir} do
      {opts, calls} = mock_server_with_bundled_traefik(dir, opts, fn _args -> {"", 0} end, 0)

      assert Install.server(Keyword.delete(opts, :switch_traefik)) ==
               {:error,
                "This server runs k3s's Traefik (HelmCharts traefik traefik-crd in kube-system), " <>
                  "and EHOS installs its own (eh-os D-117). Switching it takes the console and " <>
                  "its applications down for a few minutes: run the command again with " <>
                  "--switch-traefik when that suits. Nothing was changed."}

      assert calls.() == server_calls(dir, checked_steps(true))
    end

    test "installs nothing when the switch fails, or k3s's Traefik stays", %{opts: opts, dir: dir} do
      for {ssh, gone_after, polls, said} <- [
            {fn _args -> {"sudo: a password is required", 1} end, 0, 0,
             EhosPlatform.Failure.new(
               "Switching the server's Traefik failed with exit status 1. If " <>
                 "/etc/rancher/k3s/config.yaml.d/ehos-traefik.yaml was written, k3s takes its " <>
                 "Traefik out at its next restart: run the command again with --switch-traefik " <>
                 "to finish, or remove the file over SSH.",
               "ssh",
               "sudo: a password is required"
             )},
            {fn _args -> {"", 0} end, 1_000, 60,
             "k3s's Traefik was not gone after 60 checks, 5 s apart, since k3s was restarted " <>
               ~s|without it (last: HelmCharts "traefik traefik-crd", CRDs | <>
               ~s|"ingressroutes.traefik.io middlewares.traefik.io "). The console is down until | <>
               "it is. If the cluster does not answer, see on the server `sudo systemctl status " <>
               "k3s` and `sudo journalctl -u k3s`; " <>
               "/etc/rancher/k3s/config.yaml.d/ehos-traefik.yaml is what disables it. Then run " <>
               "the command again, with --switch-traefik"}
          ] do
        {opts, calls} = mock_server_with_bundled_traefik(dir, opts, ssh, gone_after)

        assert Install.server(opts) == {:error, said}

        assert calls.() ==
                 server_calls(
                   dir,
                   checked_steps(true) ++
                     [console_issuer_step(), held_credential_step()] ++
                     pull_credential_steps() ++
                     [earlier_service_step()] ++ switch_steps(dir, polls)
                 )
      end
    end

    test "says what kubectl printed apart from the sentence when the cluster never answers after the switch",
         %{opts: opts, dir: dir} do
      {opts, _calls} = mock_server_with_bundled_traefik(dir, opts, fn _args -> {"", 0} end, 1_000)
      Process.put(:refused_after_switch, true)

      assert Install.server(opts) ==
               {:error,
                EhosPlatform.Failure.new(
                  "k3s's Traefik was not gone after 60 checks, 5 s apart, since k3s was " <>
                    "restarted without it (last: `kubectl` failed with exit status 1.). The " <>
                    "console is down until it is. If the cluster does not answer, see on the " <>
                    "server `sudo systemctl status k3s` and `sudo journalctl -u k3s`; " <>
                    "/etc/rancher/k3s/config.yaml.d/ehos-traefik.yaml is what disables it. Then " <>
                    "run the command again, with --switch-traefik",
                  "kubectl",
                  "The connection to the server 127.0.0.1:16443 was refused"
                )}
    end

    test "says why the server cannot be reached for the switch", %{opts: opts, dir: dir} do
      {opts, calls} = mock_server_with_bundled_traefik(dir, opts, fn _args -> {"", 0} end, 0)

      assert Install.server(Keyword.put(opts, :passphrase, "short")) ==
               {:error,
                "Switching the server reaches it over SSH, as the server's commands do: set " <>
                  "EHOS_STATE_PASSPHRASE to its state's passphrase. Nothing was changed."}

      assert calls.() == server_calls(dir, checked_steps(true))

      # The console's host given, so the record's address is needed for the switch alone.
      File.write!(Path.join(dir, "tunnel.json"), ~s({"port":16443}))

      assert Install.server(Keyword.put(opts, :host, "ehos.example.com")) ==
               {:error, "The tunnel's record names no server address: open the tunnel again"}
    end

    test "installs no Traefik when its chart cannot be pulled, or its CRDs not applied", %{
      opts: opts,
      dir: dir
    } do
      for {failing, answer, said} <- [
            {traefik_pull_step(),
             {"Error: GET \"https://ghcr.io/v2/traefik/helm/traefik\": 502", 1},
             failed("helm", "Error: GET \"https://ghcr.io/v2/traefik/helm/traefik\": 502")},
            {traefik_crds_step(),
             {"error: Apply failed with 1 conflict: conflict with \"helm\"", 1},
             failed("kubectl", "error: Apply failed with 1 conflict: conflict with \"helm\"")}
          ] do
        calls = record_calls([{failing, answer}])

        assert Install.server(opts) == {:error, said}

        released =
          release_steps("cnpg") ++
            release_steps("cert-manager") ++
            release_steps("trust-manager") ++ [release_list_step("ehos-ingress", "traefik")]

        traefik =
          if failing == traefik_pull_step(), do: [failing], else: [traefik_pull_step(), failing]

        assert calls.() ==
                 server_calls(
                   dir,
                   checked_steps() ++
                     [console_issuer_step(), held_credential_step()] ++
                     pull_credential_steps() ++
                     [earlier_service_step()] ++ policy_steps() ++ released ++ traefik
                 )
      end
    end

    test "installs a release with no token and no held credential, pulling everything without one",
         %{opts: opts, dir: dir} do
      chart = "oci://ghcr.io/empoweredhouse/charts/ehos@" <> @digest
      source = %EhosPlatform.Source{chart: {:oci, chart}, modules: nil}
      asked = mock_registry(fn _repository -> :ok end)
      calls = record_calls([{pull_credential_step(), no_pull_credential()}])

      assert Install.server(Keyword.merge(opts, source: source, token: nil)) ==
               {:ok, without_pull_credential(running(dir))}

      # No Secret is written or copied, the chart names none, and Helm gets no registry file.
      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   credential: [pull_credential_step(), chart_pull_step(chart)],
                   chart: pulled_chart_steps(chart, anonymous_values(dir), []) ++ seal_steps()
                 )
               )

      assert asked.() == ["ghcr.io/empoweredhouse/ehos"]
    end

    test "keeps the held credential for the images, and pulls a release's chart without a token",
         %{opts: opts, dir: dir} do
      chart = "oci://ghcr.io/empoweredhouse/charts/ehos@" <> @digest
      source = %EhosPlatform.Source{chart: {:oci, chart}, modules: nil}
      asked = mock_registry(fn _repository -> :ok end)
      calls = record_calls([{pull_credential_step(), {"secret/ehos-pull-credential\n", 0}}])

      assert Install.server(Keyword.merge(opts, source: source, token: "")) ==
               {:ok, running(dir, pull_new?: false)}

      assert calls.() ==
               server_calls(
                 dir,
                 server_steps(dir,
                   credential: [pull_credential_step(), chart_pull_step(chart)],
                   chart: pulled_chart_steps(chart, ehos_values(dir), []) ++ seal_steps()
                 )
               )

      # The held credential pulls the images, so none is asked for.
      assert asked.() == []
    end

    test "goes on without a token when GHCR gives no answer about an image, and says so",
         %{opts: opts, dir: dir} do
      mock_registry(fn _repository -> {:error, "GHCR answered 503"} end)
      record_calls([{pull_credential_step(), no_pull_credential()}])
      test = self()
      opts = Keyword.merge(opts, token: nil, progress: &send(test, {:progress, &1}))

      assert Install.server(opts) == {:ok, without_pull_credential(running(dir))}

      assert_received {:progress,
                       {:warning,
                        "ehosctl could not check that ghcr.io/empoweredhouse/ehos is public " <>
                          "(GHCR answered 503).",
                        "The install goes on. If the package is private, the cluster cannot pull " <>
                          "it. Then set GHCR_TOKEN, and run the command again."}}
    end

    test "refuses an image GHCR does not give without a token, before it changes anything", %{
      opts: opts,
      dir: dir
    } do
      chart = "oci://ghcr.io/empoweredhouse/charts/ehos@" <> @digest
      source = %EhosPlatform.Source{chart: {:oci, chart}, modules: nil}
      mock_registry(fn _repository -> :refused end)
      calls = record_calls([{pull_credential_step(), no_pull_credential()}])

      assert Install.server(Keyword.merge(opts, source: source, token: nil)) ==
               {:error,
                "GHCR refuses to give ghcr.io/empoweredhouse/ehos without a token: the package " <>
                  "is private, or does not exist. Set GHCR_TOKEN to a classic GitHub token with " <>
                  "read:packages alone. Then run the command again"}

      assert calls.() ==
               server_calls(
                 dir,
                 checked_steps() ++
                   [console_issuer_step(), pull_credential_step(), chart_pull_step(chart)]
               )
    end

    test "says that a held credential may have expired when the chart fails with it, and not with a token",
         %{opts: opts} do
      timed_out = "Error: context deadline exceeded"
      upgrade = {"helm", ["upgrade", "--install", "ehos"]}

      expired =
        "\nThe cluster pulls images with the pull credential it held before this run, " <>
          "ehos-system/ehos-pull-credential. If its token expired, GHCR refuses it: set " <>
          "GHCR_TOKEN to a new token, and run the command again"

      for {token, said} <- [{nil, expired}, {@token, ""}] do
        record_calls([
          {pull_credential_step(), {"secret/ehos-pull-credential\n", 0}},
          {upgrade, {timed_out, 1}}
        ])

        assert Install.server(Keyword.put(opts, :token, token)) ==
                 {:error, failed("helm", timed_out, said)}
      end
    end

    test "refuses a release's chart from another repository before it changes anything", %{
      opts: opts
    } do
      chart = "oci://elsewhere.example/charts/ehos@" <> @digest
      opts = Keyword.put(opts, :source, %EhosPlatform.Source{chart: {:oci, chart}, modules: nil})
      calls = record_calls()

      assert Install.server(opts) ==
               {:error,
                "The chart #{chart} is not in EHOS's repository, " <>
                  "oci://ghcr.io/empoweredhouse/charts/ehos. The installer takes a release's " <>
                  "chart only from that repository. Install a release of EHOS, whose chart is in that repository"}

      assert calls.() == []
    end

    test "says GHCR refused the chart, in words that fit, and nothing for another failure", %{
      opts: opts
    } do
      chart = "oci://ghcr.io/empoweredhouse/charts/ehos@" <> @digest
      opts = Keyword.put(opts, :source, %EhosPlatform.Source{chart: {:oci, chart}, modules: nil})

      for {output, said} <- [
            {~s(GET "https://ghcr.io/token": response status code 403: denied: denied),
             "\nGHCR refused EHOS's chart to GHCR_TOKEN: it needs read:packages, and must not " <>
               "have expired"},
            {~s(GET "https://ghcr.io/v2/x/manifests/sha256:401403": response status code 404: manifest unknown),
             ""},
            {"open /tmp/ca.crt: permission denied", ""}
          ] do
        record_calls([{{"helm", ["pull", chart]}, {"Error: " <> output, 1}}])

        assert Install.server(opts) ==
                 {:error, failed("helm", "Error: " <> output, said)}
      end
    end

    test "says what to do when GHCR refuses Helm the chart without a token, before anything changes",
         %{opts: opts, dir: dir} do
      chart = "oci://ghcr.io/empoweredhouse/charts/ehos@" <> @digest
      source = %EhosPlatform.Source{chart: {:oci, chart}, modules: nil}
      denied = ~s(Error: GET "https://ghcr.io/token": response status code 403: denied: denied)
      calls = record_calls([{{"helm", ["pull", chart]}, {denied, 1}}])

      assert Install.server(Keyword.merge(opts, source: source, token: nil)) ==
               {:error,
                failed(
                  "helm",
                  denied,
                  "\nGHCR refused EHOS's chart without GHCR_TOKEN: the package is private, or " <>
                    "does not exist, or Helm used an old login for ghcr.io. Set GHCR_TOKEN to a " <>
                    "classic GitHub token with read:packages alone. If the package is public, " <>
                    "remove the old login with `helm registry logout ghcr.io` and `docker " <>
                    "logout ghcr.io`"
                )}

      assert calls.() ==
               server_calls(
                 dir,
                 checked_steps() ++
                   [console_issuer_step(), pull_credential_step(), chart_pull_step(chart)]
               )
    end

    test "names the server's command as the caller runs it", %{opts: opts, dir: dir} do
      File.rm!(Path.join(dir, "kubeconfig"))

      assert Install.server(Keyword.put(opts, :server_command, "ehosctl server")) ==
               {:error,
                "#{Path.join(dir, "kubeconfig")} is missing. Open the tunnel first: " <>
                  "`ehosctl server tunnel`"}
    end

    test "keeps the token out of what a failed apply printed", %{opts: opts} do
      record_calls([
        {{:kubectl,
          [
            "apply",
            "--server-side",
            "--force-conflicts",
            "-f",
            tmp("ehos-pull-credential", "secret.json")
          ]}, {"error: the server rejected #{@token}", 1}}
      ])

      assert Install.server(opts) ==
               {:error, failed("kubectl", "error: the server rejected [the token]")}
    end

    test "stops when the cluster cannot say whether it holds the credential, and installs nothing",
         %{opts: opts, dir: dir} do
      calls =
        record_calls([
          {pull_credential_step(),
           {"The connection to the server 127.0.0.1:16443 was refused", 1}}
        ])

      assert Install.server(Keyword.put(opts, :token, "")) ==
               {:error,
                "kubectl could not say whether ehos-system holds the pull credential " <>
                  "ehos-pull-credential:\nThe connection to the server 127.0.0.1:16443 was refused"}

      assert calls.() ==
               server_calls(
                 dir,
                 checked_steps() ++ [console_issuer_step(), pull_credential_step()]
               )
    end

    test "refuses a digest that is not one", %{opts: opts} do
      assert Install.server(Keyword.put(opts, :digest, nil)) ==
               {:error,
                "Give --digest: the image's index, as `sha256:…`, from the summary of CI's " <>
                  "Publish index job on main"}

      for digest <- ["latest", "sha256:abc", "sha256:" <> String.duplicate("AB", 32)] do
        assert Install.server(Keyword.put(opts, :digest, digest)) ==
                 {:error, "--digest must be sha256: and 64 hex digits, the index CI published"},
               digest
      end
    end

    test "says to open the tunnel when there is no kubeconfig, or no address", %{
      opts: opts,
      dir: dir
    } do
      File.rm!(Path.join(dir, "tunnel.json"))

      assert Install.server(opts) ==
               {:error,
                "The server's address is unknown: open the tunnel first " <>
                  "(`ehosctl server tunnel`), or give --host"}

      File.rm!(Path.join(dir, "kubeconfig"))

      assert Install.server(opts) ==
               {:error,
                "#{Path.join(dir, "kubeconfig")} is missing. Open the tunnel first: " <>
                  "`ehosctl server tunnel`"}
    end

    test "refuses a host or a name that is not a plain DNS name", %{opts: opts} do
      for host <- [
            "x.org' || name != '",
            "ehos.example.org,image.repository=evil",
            "sslip.io",
            "EHOS.example.org",
            "ehos.(.*).org",
            "10.0.0.5",
            "ehos.example.org\nkind: Secret"
          ] do
        assert Install.server(Keyword.put(opts, :host, host)) ==
                 {:error,
                  "--host must be a lowercase DNS name of three labels or more, such as " <>
                    "ehos.example.org"},
               host
      end

      for name <- ["../other", "Trial", "a,b", "trial\n"] do
        assert Install.server(Keyword.put(opts, :name, name)) ==
                 {:error,
                  "The installation's name is 2 to 16 lowercase letters, digits and hyphens"},
               name
      end
    end

    test "says so when the CA is not issued again within a minute", %{opts: opts} do
      record_calls([
        {{:kubectl, ["get", "secret", "ehos-local-ca"]}, {Base.encode64(@names_only_pem), 0}}
      ])

      assert Install.server(opts) ==
               {:error,
                "The CA ehos-local-ca was not issued again for #{@host} within a minute: see " <>
                  "`kubectl describe certificate ehos-local-ca -n cert-manager`"}
    end

    test "says to open the tunnel when the cluster does not answer", %{opts: opts} do
      record_calls([
        {{:kubectl, ["get", "nodes"]},
         {"The connection to the server 127.0.0.1:16443 was refused", 1}}
      ])

      assert Install.server(opts) ==
               {:error,
                "The cluster does not answer through the tunnel (exit status 1). Open it with " <>
                  "`ehosctl server tunnel`:\nThe connection to the server 127.0.0.1:16443 was " <>
                  "refused"}
    end
  end

  # eh-os D-158 (eh-os#1236).
  @rendered_issuers """
  kind: ClusterIssuer
  metadata:
    name: ehos-acme-console
  ---
  kind: ClusterIssuer
  metadata:
    name: ehos-acme-addresses
  """
  # The prefix of the registry of the cluster `ehosctl local` makes (eh-os D-268).
  @local_registry "k3d-ehos-local-registry.localhost:5111/"
  # A test CA whose name constraints permit ehos.localhost alone, as the installation's CA does.
  @localhost_pem File.read!("test/support/fixtures/certificates/ca-localhost.pem")
  # What `ehosctl local` asks for: a release recent enough for the Traefik installed here.
  @local_installed %{"version" => "0.50.0", "image" => "i", "chart" => "c"}

  # eh-os D-268: the installation `local`, a k3d cluster on this computer that `ehosctl local`
  # makes (EmpoweredHouse/eh-os#3003).
  describe "server/1 for the installation local" do
    setup %{tmp_dir: tmp_dir} do
      home = Path.join(tmp_dir, "ehos")
      dir = Path.join(home, "local")
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "kubeconfig"), "{}")

      opts = [
        name: "local",
        server_command: "ehosctl local",
        name_option: "--installation",
        runner: CommandRunnerMock,
        source: %Source{
          chart: {:oci, "oci://ghcr.io/empoweredhouse/charts/ehos@" <> @digest},
          modules: nil
        },
        home: home,
        digest: @digest,
        installed: @local_installed,
        localhost: true,
        local_registry: @local_registry,
        license_server_url: "",
        held: fn -> :ok end,
        env: EnvMock,
        clock: ClockMock,
        registry: RegistryMock
      ]

      # GHCR_TOKEN is set, as on the computer of a developer, and must not reach the cluster.
      stub(EnvMock, :get, fn
        "GHCR_TOKEN" -> @token
        _name -> nil
      end)

      stub(EnvMock, :user_home, fn -> @system_home end)
      stub(ClockMock, :sleep, fn _ms -> :ok end)
      stub(RegistryMock, :anonymous_pull, fn _repository -> :ok end)
      stub_now()

      %{opts: opts, dir: dir}
    end

    test "installs at ehos.localhost, with the cluster's registry, no license server and no pull credential",
         %{opts: opts, dir: dir} do
      calls = stopped_calls([], %{}, [])

      assert {:ok, report} = Install.server(opts)
      assert report.outcome == "EHOS is running at https://ehos.localhost."
      assert report.next == ["ehosctl local invite EMAIL"]
      refute Enum.any?(report.secrets, &(&1.kind == :pull_credential))

      calls = calls.()
      upgrade = helm_upgrade(calls)

      assert ["--set", "governance.host=ehos.localhost"] in pairs(upgrade)

      assert [
               "--set",
               "environments.allowedImagePrefixes={ghcr.io/empoweredhouse/,#{@local_registry}}"
             ] in pairs(upgrade)

      assert ["--set-json", ~s(governance.license.serverUrl="")] in pairs(upgrade)
      refute Enum.any?(upgrade, &String.contains?(&1, "ehos-pull-credential"))
      assert Enum.take(upgrade, -4) == local_cluster(dir)

      # Nothing reads, writes or copies a pull credential, and the chart is pulled with none.
      refute Enum.any?(calls, fn {_program, args} ->
               Enum.any?(args, &String.contains?(&1, ["ehos-pull-credential", @token])) or
                 "--registry-config" in args
             end)

      # The cluster's own context and kubeconfig, never another's.
      for {"kubectl", args} <- calls,
          do:
            assert(
              Enum.take(args, 4) == ["--kubeconfig", kubeconfig(dir), "--context", "ehos-local"]
            )
    end

    test "refuses each option of local for any other installation, before anything runs",
         %{opts: opts} do
      mock_nothing_runs()

      trial =
        opts
        |> Keyword.put(:name, "trial")
        |> Keyword.drop([:localhost, :local_registry, :license_server_url])

      for {option, value} <- [
            localhost: true,
            local_registry: @local_registry,
            license_server_url: "",
            unchecked: [3]
          ] do
        assert Install.server([{option, value} | trial]) ==
                 {:error,
                  "#{option} is only for the installation local, the cluster on this computer. " <>
                    "Nothing was changed"}
      end
    end

    test "refuses local without each of its options, or with one that a server takes in their place",
         %{opts: opts} do
      mock_nothing_runs()

      for {changed, refusal} <- [
            {[localhost: nil], "localhost"},
            {[local_registry: nil], "local_registry"},
            {[license_server_url: nil], "license_server_url"},
            {[held: nil], "held"},
            {[installed: nil], "installed"}
          ] do
        assert Install.server(Keyword.merge(opts, changed)) ==
                 {:error, "The installation local needs #{refusal}. Nothing was changed"}
      end

      for {changed, refusal} <- [
            {[host: "ehos.example.org"], "host"},
            {[token: @token], "token"},
            {[allowed_image_prefixes: ["ghcr.io/demo-org/"]], "allowed_image_prefixes"},
            {[public_certificates: true], "public_certificates"},
            {[username: "octocat"], "username"},
            {[expected_mark: mark(4, "deployed")], "expected_mark"}
          ] do
        assert Install.server(Keyword.merge(opts, changed)) ==
                 {:error,
                  "The installation local takes no #{refusal}: the cluster on this computer has " <>
                    "its own settings, and its Lease keeps other commands out. Nothing was changed"}
      end

      for registry <- [
            "ghcr.io/",
            "k3d-ehos-local-registry.localhost:5111/team/",
            "k3d-ehos-local-registry.localhost/",
            "registry.example:5111/",
            "k3d-ehos-local-registry.localhost:70000/",
            "localhost:5111/"
          ] do
        assert Install.server(Keyword.put(opts, :local_registry, registry)) ==
                 {:error,
                  "#{inspect(registry)} is not the prefix of a registry on this computer: a " <>
                    "host under localhost, its port and a slash, with no path. Nothing was changed"}
      end

      assert Install.server(Keyword.put(opts, :license_server_url, "https://licenses.example")) ==
               {:error,
                ~s(license_server_url takes only the empty address, "", for which EHOS makes ) <>
                  "no call to a license server. Nothing was changed"}
    end

    test "ends a stopped upgrade by a rollback to the stopped revision, never to the deployed one, then installs",
         %{opts: opts, dir: dir} do
      calls =
        stopped_calls(
          [{4, "deployed"}, {5, "pending-upgrade"}],
          %{4 => local_values("0.49.0", @digest), 5 => local_values("0.50.0", @pending_digest)},
          [deployment([@pending_digest])]
        )

      assert {:ok, _report} = Install.server(opts)

      calls = calls.()

      rollback =
        {"helm", ["rollback", "ehos", "5", "--namespace", "ehos-system"] ++ local_cluster(dir)}

      assert rollback in calls
      assert index(calls, &(&1 == rollback)) < index(calls, &upgrade?/1)
      refute Enum.any?(calls, &match?({"helm", ["uninstall" | _]}, &1))
    end

    test "ends a stopped first install by a rollback where a Deployment of EHOS is there, and uninstalls it where none is",
         %{opts: opts, dir: dir} do
      values = %{1 => local_values("0.50.0", @pending_digest)}

      calls = stopped_calls([{1, "pending-install"}], values, [deployment([@pending_digest])])
      assert {:ok, _report} = Install.server(opts)

      rollback =
        {"helm", ["rollback", "ehos", "1", "--namespace", "ehos-system"] ++ local_cluster(dir)}

      assert index(calls.(), &(&1 == rollback)) < index(calls.(), &upgrade?/1)

      calls = stopped_calls([{1, "pending-install"}], values, [])
      assert {:ok, _report} = Install.server(opts)

      uninstall =
        {"helm",
         ["uninstall", "ehos", "--namespace", "ehos-system", "--cascade", "foreground"] ++
           ["--wait", "--timeout", "10m"] ++
           local_cluster(dir)}

      assert index(calls.(), &(&1 == uninstall)) < index(calls.(), &upgrade?/1)
      refute Enum.any?(calls.(), &match?({"helm", ["rollback" | _]}, &1))
    end

    test "rolls back a stopped first install where a Deployment runs another image, and where a revision ran before",
         %{opts: opts, dir: dir} do
      values = Map.new(1..3, &{&1, local_values("0.50.0", @pending_digest)})

      for {revisions, deployments, revision} <- [
            {[{1, "pending-install"}], [deployment(["openbao:2"])], 1},
            {[{1, "superseded"}, {2, "uninstalled"}, {3, "pending-install"}], [], 3},
            {[{1, "pending-rollback"}], [deployment([@pending_digest])], 1}
          ] do
        calls = stopped_calls(revisions, values, deployments)
        assert {:ok, _report} = Install.server(opts)

        rollback =
          {"helm",
           ["rollback", "ehos", "#{revision}", "--namespace", "ehos-system"] ++ local_cluster(dir)}

        assert index(calls.(), &(&1 == rollback)) < index(calls.(), &upgrade?/1)
        refute Enum.any?(calls.(), &match?({"helm", ["uninstall" | _]}, &1))
      end
    end

    test "ends nothing before GHCR is asked, and says nothing of GHCR_TOKEN when it refuses",
         %{opts: opts} do
      calls =
        stopped_calls(
          [{4, "deployed"}, {5, "pending-upgrade"}],
          %{4 => local_values("0.49.0", @digest), 5 => local_values("0.50.0", @pending_digest)},
          [deployment([@pending_digest])]
        )

      stub(RegistryMock, :anonymous_pull, fn _repository -> :refused end)

      assert Install.server(opts) ==
               {:error,
                "GHCR refuses to give ghcr.io/empoweredhouse/ehos without a token: the package " <>
                  "is private, or does not exist. The installation local installs only public " <>
                  "images. Nothing was changed"}

      refute Enum.any?(calls.(), &changes?/1)
    end

    test "refuses, with nothing changed, when Helm cannot read the release, and says to start the cluster",
         %{opts: opts} do
      calls =
        record_calls([{{:helm, ["history"]}, {"Error: Kubernetes cluster unreachable\n", 1}}])

      assert {:error, message} = Install.server(opts)
      assert to_string(message) =~ "Kubernetes cluster unreachable"

      assert to_string(message) =~
               "Is the cluster on this computer running? `ehosctl local start` starts it."

      refute to_string(message) =~ "tunnel"
      refute Enum.any?(calls.(), &changes?/1)
    end

    # Helm drops the oldest revisions past its limit, so neither what ran nor OpenBao's keys can
    # be told: nothing is uninstalled, and nothing is rolled back over a key it cannot read.
    test "uninstalls no stopped first install whose history Helm cut, since a revision it dropped may have run",
         %{opts: opts} do
      values = Map.new(3..4, &{&1, local_values("0.50.0", @pending_digest)})
      calls = stopped_calls([{3, "failed"}, {4, "pending-install"}], values, [])

      assert {:error, refusal} = Install.server(opts)
      assert refusal =~ "may give OpenBao another key of OpenBao than its data is under"
      refute Enum.any?(calls.(), &changes?/1)
    end

    test "says what the cluster on this computer needs when it is not there or does not answer, and GHCR refuses",
         %{opts: opts, dir: dir} do
      calls =
        record_calls([
          {{:kubectl, ["get", "nodes"]},
           {"The connection to the server 127.0.0.1 was refused\n", 1}}
        ])

      assert Install.server(opts) ==
               {:error,
                "The cluster on this computer does not answer (exit status 1). Start it with " <>
                  "`ehosctl local start`:\nThe connection to the server 127.0.0.1 was refused\n"}

      refute Enum.any?(calls.(), &changes?/1)

      stopped_calls([], %{}, [])
      test = self()
      stub(RegistryMock, :anonymous_pull, fn _repository -> {:error, "timeout"} end)
      progress = fn event -> send(test, event) end
      assert {:ok, _report} = Install.server(Keyword.put(opts, :progress, progress))

      assert_received {:warning,
                       "ehosctl could not check that ghcr.io/empoweredhouse/ehos is public (timeout).",
                       "The install goes on. If the package is private, the cluster cannot pull it."}

      record_calls(fn
        "helm", ["history" | _] ->
          {"Error: release: not found\n", 1}

        "helm", ["pull" | _] ->
          {"Error: failed to authorize: response status code 403: denied\n", 1}

        _program, _args ->
          nil
      end)

      assert {:error, message} = Install.server(opts)
      assert to_string(message) =~ "GHCR refused EHOS's chart without a token"
      assert to_string(message) =~ "`helm registry logout ghcr.io`"
      refute to_string(message) =~ "GHCR_TOKEN"

      File.rm!(kubeconfig(dir))

      assert Install.server(opts) ==
               {:error, "#{kubeconfig(dir)} is missing. Make the cluster on this computer first"}
    end

    test "ends no stopped change when the installation's place cannot be read", %{
      opts: opts,
      dir: dir
    } do
      File.write!(Path.join(dir, "installation.json"), "not json")

      calls =
        stopped_calls(
          [{4, "deployed"}, {5, "pending-upgrade"}],
          %{4 => local_values("0.49.0", @digest), 5 => local_values("0.50.0", @pending_digest)},
          [deployment([@pending_digest])]
        )

      assert {:error, _refusal} = Install.server(opts)
      refute Enum.any?(calls.(), &changes?/1)
    end

    test "keeps a server's words for a reader of an installation named local", %{opts: opts} do
      record_calls([{{:helm, ["history"]}, {"Error: Kubernetes cluster unreachable\n", 1}}])

      reader = Keyword.drop(opts, [:localhost, :local_registry, :license_server_url])
      assert {:error, message} = Install.installed(reader)
      assert to_string(message) =~ "Is the tunnel open? `ehosctl local tunnel` opens it."
    end

    test "reads the host of an installation at ehos.localhost back", %{opts: opts} do
      stopped_calls(
        [{4, "deployed"}],
        %{4 => local_values("0.50.0", @digest, %{"governance" => %{"host" => "ehos.localhost"}})},
        [deployment([@digest])]
      )

      reader = Keyword.drop(opts, [:localhost, :local_registry, :license_server_url])
      assert {:ok, %{host: "ehos.localhost"}} = Install.installed(reader)
    end

    test "says to give Docker more room, not to resize a server, when the cluster is small",
         %{opts: opts} do
      record_calls(fn
        "helm", ["history" | _] ->
          {"Error: release: not found\n", 1}

        "kubectl", args ->
          case step(args) do
            ["get", "nodes", "-o", _jsonpath] -> {"1/4Gi", 0}
            ["get", "secret", "ehos-local-ca" | _] -> {Base.encode64(@localhost_pem), 0}
            _other -> nil
          end

        _program, _args ->
          nil
      end)

      test = self()

      assert {:ok, _report} =
               Install.server(Keyword.put(opts, :progress, &send(test, {:progress, &1})))

      assert for({:progress, {:warning, _head, _why} = line} <- drain(), do: line) == [
               {:warning,
                "The nodes of the cluster have 1000m of CPU and 4096 MiB of memory, and EHOS " <>
                  "needs at least 2000m and 4952 MiB.",
                "Kubernetes may then never schedule the grants Job of an application and its " <>
                  "rollouts. The memory may then run out during an upgrade or a deployment, and " <>
                  "Kubernetes stops pods. Give Docker on this computer 2 CPUs or more and 6 GB of " <>
                  "memory or more. Docker Desktop sets them in its settings, under Resources."}
             ]
    end

    test "installs over a failed last revision without ending anything", %{opts: opts} do
      calls =
        stopped_calls(
          [{4, "deployed"}, {5, "failed"}],
          %{4 => local_values("0.49.0", @digest), 5 => local_values("0.50.0", @pending_digest)},
          []
        )

      assert {:ok, _report} = Install.server(opts)

      refute Enum.any?(
               calls.(),
               &match?({"helm", [verb | _]} when verb in ["rollback", "uninstall"], &1)
             )

      assert Enum.any?(calls.(), &upgrade?/1)
    end

    test "refuses a release older than a stopped or failed last revision's, before anything changes",
         %{opts: opts} do
      for status <- ["pending-upgrade", "failed"] do
        calls =
          stopped_calls(
            [{4, "deployed"}, {5, status}],
            %{4 => local_values("0.49.0", @digest), 5 => local_values("0.51.0", @pending_digest)},
            [deployment([@pending_digest])]
          )

        assert Install.server(opts) ==
                 {:error,
                  "EHOS 0.50.0 is older than 0.51.0, which revision 5 of Helm installs, and " <>
                    "that EHOS may have changed the database. An older EHOS can fail on it. " <>
                    "Install 0.51.0 or a later release. Nothing was changed"}

        refute Enum.any?(calls.(), &changes?/1)
      end
    end

    test "refuses a stopped or failed last revision whose release it cannot tell", %{opts: opts} do
      calls =
        stopped_calls(
          [{4, "deployed"}, {5, "failed"}],
          %{4 => local_values("0.49.0", @digest), 5 => {Jason.encode!(%{}), 0}},
          []
        )

      assert Install.server(opts) ==
               {:error,
                "It cannot be told which release revision 5 of Helm installs, and that EHOS may " <>
                  "have changed the database, so neither that EHOS 0.50.0 is not older. Nothing " <>
                  "was changed"}

      refute Enum.any?(calls.(), &changes?/1)
    end

    test "refuses to end a stopped change whose revisions have other keys of OpenBao",
         %{opts: opts} do
      other_key = %{"secrets" => %{"seal" => %{"existingSecret" => "other-seal"}}}

      calls =
        stopped_calls(
          [{4, "deployed"}, {5, "pending-upgrade"}],
          %{
            4 => local_values("0.49.0", @digest),
            5 => local_values("0.50.0", @pending_digest, other_key)
          },
          [deployment([@pending_digest])]
        )

      assert Install.server(opts) ==
               {:error,
                "The last change, revision 5 of Helm, which stopped before it ended, or a change " <>
                  "between it and the revision that runs, may give OpenBao another key of " <>
                  "OpenBao than its data is under. A rollback to end it could take the needed " <>
                  "key out, so nothing chooses that key here. Nothing was changed"}

      refute Enum.any?(calls.(), &changes?/1)
    end

    test "refuses to install over a failed revision that gave OpenBao another key, or one not read unless agreed",
         %{opts: opts} do
      other_key = %{"secrets" => %{"seal" => %{"currentKeyId" => "ehos-2"}}}

      calls =
        stopped_calls(
          [{4, "deployed"}, {5, "failed"}],
          %{
            4 => local_values("0.49.0", @digest),
            5 => local_values("0.50.0", @pending_digest, other_key)
          },
          [deployment([@digest])]
        )

      assert Install.server(opts) ==
               {:error,
                "Revision 5 of Helm, a change that failed, gives OpenBao another key than the " <>
                  "last revision that Helm deployed, or than the chart's when none was. OpenBao " <>
                  "may hold its data under that key, so nothing installs over it here. Finish " <>
                  "the change with Helm, and keep both keys until it ends. Nothing was changed"}

      refute Enum.any?(calls.(), &changes?/1)

      # Helm cut revisions 3 and 4 from its history: installed over once the person agreed.
      calls =
        stopped_calls(
          [{2, "deployed"}, {5, "failed"}],
          %{2 => local_values("0.49.0", @digest), 5 => local_values("0.50.0", @pending_digest)},
          [deployment([@digest])]
        )

      not_read =
        "ehosctl did not check 2 revisions of Helm, from 3 to 4. Helm no longer has each of " <>
          "them, or there are too many to read. If a person changed the key of OpenBao in one, " <>
          "and that change did not succeed, OpenBao can use another key than ehosctl gives it. " <>
          "Finish that change with Helm first, or agree to install over them. Nothing was changed"

      for agreed <- [nil, [3], [4, 3]] do
        assert Install.server(Keyword.put(opts, :unchecked, agreed)) == {:error, not_read}
      end

      refute Enum.any?(calls.(), &changes?/1)

      assert {:ok, _report} = Install.server(Keyword.put(opts, :unchecked, [3, 4]))
      assert Enum.any?(calls.(), &upgrade?/1)
    end

    test "ends a stopped change only once the Helm that made it can no longer run", %{opts: opts} do
      # The clock reads 09:15:42 UTC. Helm waits up to 10 minutes three times; one more is given,
      # up to the next whole minute.
      for {updated, verdict} <- [
            {"2026-10-31T09:45:10.123456789+01:00", {"08:45", "09:17"}},
            {"2026-10-31T08:44:00Z", {"08:44", "09:16"}},
            {"2026-10-31T08:43:59Z", :ended}
          ] do
        calls =
          stopped_calls(
            [{4, "deployed"}, {5, "pending-upgrade", updated}],
            %{4 => local_values("0.49.0", @digest), 5 => local_values("0.50.0", @pending_digest)},
            [deployment([@pending_digest])]
          )

        case verdict do
          {started, until} ->
            assert Install.server(opts) ==
                     {:error,
                      "The last change, revision 5 of Helm, started at #{started} UTC on 31 " <>
                        "October 2026, and the Helm that made it may still run until #{until} " <>
                        "UTC on 31 October 2026. Run this again after that. Nothing was changed"}

            refute Enum.any?(calls.(), &changes?/1)

          :ended ->
            assert {:ok, _report} = Install.server(opts)
            assert {"helm", ["rollback", "ehos", "5" | _]} = Enum.find(calls.(), &changes?/1)
        end
      end
    end

    test "ends no stopped change whose start Helm does not tell", %{opts: opts} do
      calls =
        stopped_calls(
          [{4, "deployed"}, {5, "pending-upgrade", nil}],
          %{4 => local_values("0.49.0", @digest), 5 => local_values("0.50.0", @pending_digest)},
          [deployment([@pending_digest])]
        )

      assert Install.server(opts) ==
               {:error,
                "It cannot be told when the last change, revision 5 of Helm, started, so the " <>
                  "Helm that made it may still run. Nothing was changed"}

      refute Enum.any?(calls.(), &changes?/1)
    end

    test "ends a stopped change only while it holds the installation's Lease", %{opts: opts} do
      calls =
        stopped_calls(
          [{4, "deployed"}, {5, "pending-upgrade"}],
          %{4 => local_values("0.49.0", @digest), 5 => local_values("0.50.0", @pending_digest)},
          [deployment([@pending_digest])]
        )

      # The pull credential's step asks first, and changes nothing for local.
      Process.put(:asked, 0)

      lost =
        Keyword.put(opts, :held, fn ->
          asked = Process.put(:asked, Process.get(:asked) + 1)
          if asked == 0, do: :ok, else: {:error, "The Lease of local is lost."}
        end)

      assert Install.server(lost) ==
               {:error,
                "The Lease of local is lost. The install stopped before the end of the stopped " <>
                  "change; what came before it stays."}

      refute Enum.any?(calls.(), &changes?/1)
    end
  end

  # Records the calls of server/1 for `local`, with Helm's history of `revisions`, the values of
  # each revision in `values`, and the Deployments of ehos-system `deployments`.
  defp stopped_calls(revisions, values, deployments) do
    record_calls(fn
      "helm", ["history" | _] ->
        if revisions == [], do: {"Error: release: not found\n", 1}, else: history(revisions)

      "helm", ["get", "values", "ehos", "--namespace", "ehos-system", "--kube-context" | rest] ->
        Map.fetch!(values, rest |> List.last() |> String.to_integer())

      "kubectl", args ->
        case step(args) do
          ["get", "deployments", "-n", "ehos-system" | _] ->
            {Jason.encode!(%{"items" => deployments}), 0}

          ["get", "secret", "ehos-local-ca" | _] ->
            {Base.encode64(@localhost_pem), 0}

          _other ->
            nil
        end

      _program, _args ->
        nil
    end)
  end

  # A revision's values as server/1 writes them for EHOS `version`, its image by `digest`.
  defp local_values(version, digest, extra \\ %{}) do
    {Jason.encode!(
       Map.merge(
         %{
           "installed" => %{@local_installed | "version" => version},
           "image" => %{"repository" => "ghcr.io/empoweredhouse/ehos", "digest" => digest}
         },
         extra
       )
     ), 0}
  end

  defp kubeconfig(dir), do: Path.join(dir, "kubeconfig")
  defp local_cluster(dir), do: ["--kube-context", "ehos-local", "--kubeconfig", kubeconfig(dir)]

  defp upgrade?({"helm", ["upgrade", "--install", "ehos" | _]}), do: true
  defp upgrade?(_call), do: false

  defp helm_upgrade(calls) do
    {"helm", args} = Enum.find(calls, &upgrade?/1)
    args
  end

  defp pairs(args), do: Enum.chunk_every(args, 2, 1, :discard)
  defp index(calls, fun), do: Enum.find_index(calls, fun)

  # A call that changes the cluster: anything but a read.
  defp changes?({"helm", [verb | _]}), do: verb not in ["history", "get", "list", "pull"]

  defp changes?({"kubectl", args}),
    do: hd(step(args)) not in ["get", "auth", "version"]

  defp changes?(_call), do: false

  describe "server/1 with public certificates" do
    @public_host "ehos.client.example"
    @challenge "4f2c._acme-dns.ehos.client.example"
    @console_account "https://acme-v02.api.letsencrypt.org/acme/acct/1"
    @addresses_account "https://acme-v02.api.letsencrypt.org/acme/acct/2"

    # The records' values the installer gives the chart, as the chart names them (eh-os D-162).
    @public_records %{
      "address" => "152.70.8.238",
      "challenge" => @challenge,
      "consoleAccount" => @console_account,
      "addressesAccount" => @addresses_account
    }

    setup %{tmp_dir: tmp_dir} do
      home = Path.join(tmp_dir, "ehos")
      dir = Path.join(home, "trial")
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "kubeconfig"), "{}")
      File.write!(Path.join(dir, "tunnel.json"), ~s({"address":"152.70.8.238","port":16443}))
      File.write!(Path.join(dir, "server.tfvars.json"), ~s({"public_certificates":true}))

      opts = [
        server_command: "ehosctl server",
        name_option: "--name",
        runner: CommandRunnerMock,
        source: @source,
        home: home,
        digest: @digest,
        token: @token,
        username: "octocat",
        env: EnvMock,
        clock: ClockMock,
        host: @public_host,
        public_certificates: true,
        dns: DnsMock,
        certificate_log: CertificateLogMock,
        registry: RegistryMock
      ]

      stub(EnvMock, :get, fn _name -> nil end)
      stub(EnvMock, :user_home, fn -> @system_home end)
      stub(ClockMock, :sleep, fn _ms -> :ok end)
      stub(CertificateLogMock, :certificates, fn _name -> {:ok, []} end)
      stub_now()

      %{opts: opts, dir: dir}
    end

    test "refuses a host under sslip.io, or one that is a registered domain, before it changes anything",
         %{opts: opts, dir: dir} do
      for {host, refusal} <- [
            {"ehos.152-70-8-238.sslip.io",
             "--public-certificates needs a host of your company's own, with --host: Let's " <>
               "Encrypt does not issue certificates for ehos.152-70-8-238.sslip.io. Nothing was " <>
               "changed"},
            {"client.co.uk",
             "client.co.uk is a registered domain: the cluster would then send every name of " <>
               "your company to the server. Give a host under it, such as ehos.client.co.uk. " <>
               "Nothing was changed"}
          ] do
        calls = public_calls(issuer: "")

        assert Install.server(Keyword.put(opts, :host, host)) == {:error, refusal}
        assert calls.() == server_calls(dir, checked_steps() ++ [console_issuer_step()])
      end
    end

    test "installs with no token and no held credential, writing no Secret for acme-dns's image",
         %{opts: opts} do
      asked = mock_registry(fn _repository -> :ok end)
      calls = public_calls(issuer: "", pull: :none)
      serve_zone(public_zone())

      assert {:ok, report} = Install.server(Keyword.put(opts, :token, nil))

      refute Enum.any?(report.secrets, &(&1.kind == :pull_credential))
      assert asked.() == ["ghcr.io/empoweredhouse/ehos", "ghcr.io/empoweredhouse/acme-dns"]

      steps = calls.()
      assert Enum.any?(steps, fn {program, args} -> program == "helm" and "upgrade" in args end)

      # Written to no namespace, and named in no value of the chart; an old copy is removed.
      assert for({_program, args} <- steps, arg <- args, arg =~ "ehos-pull-credential", do: arg)
             |> Enum.uniq() == ["ehos-pull-credential"]

      refute Enum.any?(steps, fn {_program, args} ->
               "ehos-pull-credential" in args and "get" not in args and "delete" not in args
             end)
    end

    test "refuses without a token when GHCR does not give acme-dns, before it changes anything",
         %{opts: opts, dir: dir} do
      mock_registry(&if(&1 == "ghcr.io/empoweredhouse/acme-dns", do: :refused, else: :ok))
      calls = public_calls(issuer: "", pull: :none)

      assert Install.server(Keyword.put(opts, :token, nil)) ==
               {:error,
                "GHCR refuses to give ghcr.io/empoweredhouse/acme-dns without a token: the " <>
                  "package is private, or does not exist. Set GHCR_TOKEN to a classic GitHub " <>
                  "token with read:packages alone. Then run the command again"}

      assert calls.() ==
               server_calls(
                 dir,
                 checked_steps() ++ [console_issuer_step(), pull_credential_step()]
               )
    end

    test "refuses a server whose port 53 up did not open", %{opts: opts, dir: dir} do
      File.write!(Path.join(dir, "server.tfvars.json"), ~s({"name":"trial"}))
      calls = public_calls(issuer: "")

      assert Install.server(opts) ==
               {:error,
                "Port 53 of the server is closed, and Let's Encrypt asks acme-dns there for " <>
                  "the console's certificate: run `ehosctl server up --public-certificates` " <>
                  "first. Nothing was changed"}

      assert calls.() == server_calls(dir, checked_steps() ++ [console_issuer_step()])
    end

    # kubectl can warn after the value, and the runner merges its stderr into the output.
    test "reads the console's issuer past a warning kubectl prints after it, or alone", %{
      opts: opts,
      dir: dir
    } do
      warning = "W1105 13:00:00.000 memcache.go:265] couldn't get current server API group list"

      calls = public_calls(issuer: "ehos-acme-console ehos.old.example\n" <> warning, held: true)
      assert {:error, "EHOS runs at ehos.old.example with public" <> _} = Install.server(opts)

      assert calls.() ==
               server_calls(
                 dir,
                 checked_steps() ++
                   [
                     console_issuer_step(),
                     console_certificate_read_step(),
                     public_certificate_read_step()
                   ]
               )

      public_calls(issuer: warning)
      File.write!(Path.join(dir, "server.tfvars.json"), ~s({"name":"trial"}))
      assert {:error, "Port 53 of the server is closed" <> _} = Install.server(opts)
    end

    test "refuses to move an installation with public certificates to another host", %{
      opts: opts,
      dir: dir
    } do
      calls = public_calls(issuer: "ehos-acme-console ehos.old.example", held: true)

      assert Install.server(opts) ==
               {:error,
                "EHOS runs at ehos.old.example with public certificates. It cannot move to " <>
                  "ehos.client.example yet: give --host ehos.old.example. Nothing was changed"}

      assert calls.() ==
               server_calls(
                 dir,
                 checked_steps() ++
                   [
                     console_issuer_step(),
                     console_certificate_read_step(),
                     public_certificate_read_step()
                   ]
               )
    end

    test "moves an installation under its own CA: the console's certificate for the new host first, then the chart, then the CA removed",
         %{opts: opts, dir: dir} do
      File.write!(Path.join(dir, "ca.crt"), "the installation's CA")
      calls = move_calls()
      serve_zone(public_zone())

      test = self()

      assert {:ok, report} =
               Install.server(Keyword.put(opts, :progress, &send(test, {:progress, &1})))

      assert report.outcome == "EHOS is running at https://ehos.client.example."

      # ehos-tools#901: the generated CI reads EHOSCTL_URL and EHOSCTL_CA_PEM of its repository.
      assert report.next == [
               "ehosctl server invite EMAIL",
               "gh variable set EHOSCTL_URL --repo OWNER/REPOSITORY --body " <>
                 "https://ehos.client.example",
               "gh variable delete EHOSCTL_CA_PEM --repo OWNER/REPOSITORY",
               "ehosctl trusts list --app APPLICATION"
             ]

      assert {:warning, "EHOS moved from ehos.152-70-8-238.sslip.io to ehos.client.example.",
              "Each person must sign in again, and links to ehos.152-70-8-238.sslip.io no " <>
                "longer open. Set the new address, and delete EHOSCTL_CA_PEM, in each " <>
                "repository of an application, with the commands under Next. Give any other " <>
                "pipeline the new EHOSCTL_URL, and #{dir}/ca.crt as EHOSCTL_CA_FILE."} in for(
               {:progress, event} <- drain(),
               do: event
             )

      assert File.read!(Path.join(dir, "ca.crt")) == File.read!(PublicCertificates.roots())

      # D-158's order: the policy and the issuers, the console's certificate for the new host,
      # issued and its Certificate deleted with its Secret kept; only then CoreDNS's rule and the
      # chart; then the installation's CA; then the addresses.
      assert moved_steps(calls.()) == [
               {"kubectl", ["get", "ehosdeployments.ehos.empowered.house", "-A"]},
               {"kubectl", ["get", "certificates.cert-manager.io", "-n", "ehos-addresses"]},
               {"kubectl",
                ["apply", "--server-side", "--field-manager=helm", "ehos-acme-issuers"]},
               {"kubectl",
                [
                  "apply",
                  "--server-side",
                  "--field-manager=helm",
                  "ehos-acme-console",
                  "ehos-acme-addresses"
                ]},
               {"kubectl",
                ["apply", "--server-side", "--field-manager=helm", "ehos-acme-console"]},
               {"kubectl",
                ["apply", "--server-side", "--field-manager=helm", "ehos-acme-addresses"]},
               {"kubectl",
                ["apply", "--server-side", "--field-manager=helm", "ehos-governance-public-tls"]},
               {"kubectl",
                [
                  "wait",
                  "--for=condition=Ready",
                  "certificate/ehos-governance-public-tls",
                  "-n",
                  "ehos-system",
                  "--timeout=600s"
                ]},
               {"kubectl",
                [
                  "delete",
                  "certificate",
                  "ehos-governance-public-tls",
                  "-n",
                  "ehos-system",
                  "--ignore-not-found",
                  "--cascade=orphan"
                ]},
               {"kubectl", ["apply", "-f", "coredns-custom.yaml"]},
               {"helm", ["upgrade", "--install", "ehos"]},
               {"kubectl",
                [
                  "wait",
                  "--for=condition=Ready",
                  "certificate/ehos-governance-public-tls",
                  "-n",
                  "ehos-system",
                  "--timeout=10m"
                ]},
               {"kubectl", ["delete", "clusterissuer/ehos-local-ca", "--ignore-not-found"]},
               {"kubectl", ["get", "certificates.cert-manager.io", "-n", "ehos-addresses"]}
             ]

      {"helm", upgrade} =
        Enum.find(calls.(), &match?({"helm", ["upgrade", "--install", "ehos" | _]}, &1))

      assert "governance.host=ehos.client.example" in upgrade
      assert "governance.ingress.tls.secretName=ehos-governance-public-tls" in upgrade
      assert "publicCertificates.enabled=true" in upgrade
    end

    # ehos-tools T-58: a move asks too, before the accounts, the console's Certificate and the CA.
    test "asks whether the Lease is held before each step of a move that changes the cluster, and stops at a no",
         %{opts: opts, dir: dir} do
      steps = [
        "the pull credential",
        "the removal of an earlier Service",
        "the Traefik switch",
        "the prerequisites",
        "the installation's authority",
        "the public certificates' accounts",
        "the console's certificate for the new host",
        "the removal of the console's Certificate",
        "the Secrets' write",
        "the cluster's name",
        "the console's certificate",
        "Helm",
        "the removal of the installation's CA",
        "the restarts"
      ]

      test = self()

      for {before, lost_at} <- Enum.with_index(steps) do
        File.write!(Path.join(dir, "ca.crt"), "the installation's CA")
        calls = move_calls()
        serve_zone(public_zone())
        Process.put(:asked, 0)

        held = fn ->
          asked = Process.get(:asked)
          Process.put(:asked, asked + 1)

          if asked == lost_at do
            send(test, {:lost, length(calls.())})
            {:error, "Another install took the Lease."}
          else
            :ok
          end
        end

        # ehos-tools#1700: after Helm, the refusal also says what the move changed for people
        # and pipelines, which a run again does not say.
        moved =
          "EHOS moved from ehos.152-70-8-238.sslip.io to ehos.client.example: each person must " <>
            "sign in again. In each repository of an application, run `gh variable set " <>
            "EHOSCTL_URL --repo OWNER/REPOSITORY --body https://ehos.client.example` and `gh " <>
            "variable delete EHOSCTL_CA_PEM --repo OWNER/REPOSITORY`. `ehosctl trusts list --app " <>
            "APPLICATION` lists the repositories. Give any other pipeline the new EHOSCTL_URL, and #{Path.join(dir, "ca.crt")} as EHOSCTL_CA_FILE."

        assert Install.server(Keyword.put(opts, :held, held)) ==
                 {:error, stopped("Another install took the Lease.", before, moved)}

        assert_received {:lost, made}

        # After the no, the run only reads.
        assert calls.()
               |> Enum.drop(made)
               |> Enum.all?(fn {_program, args} -> "get" in args or "history" in args end)
      end
    end

    # The console's certificate can take minutes: the release is read again before CoreDNS's rule.
    test "names the new host in the cluster only when the release is still at the mark read after the certificate",
         %{opts: opts, dir: dir} do
      at_3 = history([{3, "deployed"}])

      for {after_certificate, refused?} <- [
            {history([{3, "superseded"}, {4, "deployed"}]), true},
            {at_3, false}
          ] do
        File.write!(Path.join(dir, "ca.crt"), "the installation's CA")
        # Before the move, after its certificate, and before `helm upgrade`.
        Process.put(:histories, [at_3, after_certificate, at_3])

        calls =
          move_calls(fn _step -> nil end, fn
            ["history" | _] ->
              [answer | rest] = Process.get(:histories)
              Process.put(:histories, rest)
              answer

            _args ->
              nil
          end)

        serve_zone(public_zone())
        test = self()

        result =
          opts
          |> Keyword.put(:expected_mark, mark(3, "deployed"))
          |> Keyword.put(:secrets_written, fn ->
            send(test, {:secrets_written, moved_steps(calls.())})
            :ok
          end)
          |> Install.server()

        steps = moved_steps(calls.())

        certificate =
          {"kubectl",
           ["apply", "--server-side", "--field-manager=helm", "ehos-governance-public-tls"]}

        coredns = {"kubectl", ["apply", "-f", "coredns-custom.yaml"]}
        assert certificate in steps

        if refused? do
          assert {:error, refusal} = result
          assert refusal =~ "Another command installed, upgraded or removed EHOS on this server"
          refute coredns in steps
          refute {"helm", ["upgrade", "--install", "ehos"]} in steps
          # The caller's Secrets are not written: the read after the certificate refused.
          refute_received {:secrets_written, _before}
        else
          assert {:ok, _report} = result
          # Written after the certificate, before CoreDNS's rule.
          assert_received {:secrets_written, before}
          assert certificate in before
          refute coredns in before
        end
      end
    end

    # ehos-tools#839: a run stopped after the chart leaves the record naming the host that answers.
    test "records the new host as soon as the chart serves it, when the move stops after the chart",
         %{opts: opts, dir: dir} do
      File.write!(Path.join(dir, "ca.crt"), "the installation's CA")

      File.write!(
        Path.join(dir, "install.json"),
        ~s({"digest":"#{@digest}","host":"ehos.152-70-8-238.sslip.io"})
      )

      calls =
        move_calls(fn
          # The first read of own_authority_removed/1, after the chart.
          [
            "get",
            "certificate",
            "ehos-governance-tls",
            "-n",
            "ehos-system",
            "--ignore-not-found",
            "-o",
            "jsonpath={.spec.issuerRef.name}" | _
          ] ->
            {"The connection to the server was refused", 1}

          _other ->
            nil
        end)

      serve_zone(public_zone())

      assert Install.server(opts) ==
               {:error, failed("kubectl", "The connection to the server was refused")}

      assert {"helm", ["upgrade", "--install", "ehos"]} in moved_steps(calls.())

      assert dir |> Path.join("install.json") |> File.read!() |> Jason.decode!() == %{
               "digest" => @digest,
               "host" => @public_host,
               "repository" => "ghcr.io/empoweredhouse/ehos"
             }

      assert File.read!(Path.join(dir, "ca.crt")) == File.read!(PublicCertificates.roots())
    end

    # ehos-tools#827: a server made from EHOS before 0.27.0 keeps port 53 closed, though `up` was
    # given --public-certificates, which server.tfvars.json records.
    test "refuses before anything waits when acme-dns does not answer on the server's port 53",
         %{opts: opts} do
      for {calls, unchanged} <- [
            {fn -> public_calls(issuer: "") end, "EHOS is not installed yet"},
            {fn -> move_calls() end,
             "EHOS did not move, and still answers at ehos.152-70-8-238.sslip.io"}
          ] do
        calls = calls.()
        serve_zone(public_zone(), port_53: :closed)

        assert Install.server(opts) ==
                 {:error,
                  "acme-dns on the server, 152.70.8.238, does not answer on port 53 from this " <>
                    "machine (no answer (:timeout)). Let's Encrypt asks acme-dns there for the " <>
                    "console's certificate. A server that an EHOS release before 0.27.0 made " <>
                    "keeps port 53 closed, also with --public-certificates. Run `ehosctl " <>
                    "server up --public-certificates` with the modules of EHOS 0.27.0 or " <>
                    "later, then run this command again. A firewall that was added in the cloud " <>
                    "of the server can also keep port 53 closed. " <> dig() <> " " <> unchanged}

        steps = Enum.map(calls.(), fn {program, args} -> {program, step(args)} end)

        refute Enum.any?(
                 steps,
                 &match?(
                   {"kubectl", ["wait", _, "certificate/ehos-governance-public-tls" | _]},
                   &1
                 )
               )

        refute Enum.any?(steps, &match?({"helm", ["upgrade", "--install", "ehos" | _]}, &1))
      end
    end

    # ehos-tools#891: ehosctl names the release `up` takes.
    test "names the option of up that takes a release from 0.27.0", %{opts: opts} do
      public_calls(issuer: "")
      serve_zone(public_zone(), port_53: :closed)

      assert {:error, message} =
               opts
               |> Keyword.merge(
                 server_command: "ehosctl server",
                 release_option: "--version",
                 name_option: "--installation",
                 name_in_commands: true
               )
               |> Install.server()

      assert message =~
               "Run `ehosctl server up --public-certificates --version <0.27.0 or later> " <>
                 "--installation trial`, then run this command again."
    end

    # ehos-tools#891: a network that answers DNS itself gives the parent zone's SOA for the
    # server's address, so this machine cannot tell a closed port 53 from an open one. The
    # server's release can still be the cause.
    test "says that the network of this machine answers DNS itself, when it does",
         %{opts: opts} do
      public_calls(issuer: "")
      serve_zone(public_zone(), port_53: :closed, local_network: true)

      assert Install.server(opts) ==
               {:error,
                "acme-dns on the server, 152.70.8.238, does not answer on port 53 from this " <>
                  "machine (no answer (:timeout)). Let's Encrypt asks acme-dns there for the " <>
                  "console's certificate. The network of this machine answers DNS itself: an " <>
                  "answer came from 198.51.100.53, where no DNS server runs. So this machine " <>
                  "cannot tell whether port 53 of the server is open. " <>
                  dig() <>
                  " A server that an EHOS release before 0.27.0 made keeps port 53 closed, " <>
                  "also with --public-certificates. Run `ehosctl server up " <>
                  "--public-certificates` with the modules of EHOS 0.27.0 or later, then run " <>
                  "this command again. A firewall that was added in the cloud of the server can " <>
                  "also keep port 53 closed. If port 53 of the server is open, run this command " <>
                  "again from another network, such as a phone's hotspot, or with " <>
                  "--skip-port-53-check. EHOS is not installed yet"}
    end

    test "says how to check port 53 by hand when told to skip the check on another network",
         %{opts: opts} do
      public_calls(issuer: "")
      serve_zone(public_zone(), port_53: :closed)
      test = self()

      assert {:ok, _report} =
               opts
               |> Keyword.merge(skip_port_53_check: true, progress: &send(test, {:progress, &1}))
               |> Install.server()

      progress = for {:progress, line} <- drain(), do: line

      assert {:warning,
              "acme-dns on the server, 152.70.8.238, does not answer on port 53 from this " <>
                "machine (no answer (:timeout)).",
              "The install goes on, since the check is skipped. If Let's Encrypt cannot " <>
                "reach it either, the console gets no certificate. " <> dig()} in progress
    end

    test "goes on with a warning when told to skip the port 53 check", %{opts: opts} do
      public_calls(issuer: "")
      serve_zone(public_zone(), port_53: :closed, local_network: true)
      test = self()

      assert {:ok, _report} =
               opts
               |> Keyword.merge(skip_port_53_check: true, progress: &send(test, {:progress, &1}))
               |> Install.server()

      progress = for {:progress, line} <- drain(), do: line

      assert {:warning,
              "acme-dns on the server, 152.70.8.238, does not answer on port 53 from this " <>
                "machine (no answer (:timeout)).",
              "The install goes on, since the check is skipped. If Let's Encrypt cannot " <>
                "reach it either, the console gets no certificate. The network of this " <>
                "machine answers DNS itself: an answer came from 198.51.100.53, where no DNS " <>
                "server runs. So this machine cannot tell whether port 53 of the server is " <>
                "open. " <> dig()} in progress
    end

    test "asks port 53 once more 10 seconds later, when the first question has no answer",
         %{opts: opts} do
      public_calls(issuer: "")
      serve_zone(public_zone(), port_53: :late)
      expect(ClockMock, :sleep, fn 10_000 -> :ok end)

      assert {:ok, _report} = Install.server(opts)
    end

    test "upgrades an installation that has them while port 53 does not answer, and warns of it",
         %{opts: opts} do
      public_calls(issuer: "ehos-acme-console ehos.client.example", held: true)
      serve_zone(public_zone(), port_53: :closed)
      # A running installation is warned at once, without a second question.
      stub(ClockMock, :sleep, fn
        10_000 -> flunk("asked port 53 twice")
        _ms -> :ok
      end)

      test = self()

      assert {:ok, _report} =
               opts
               |> Keyword.put(:progress, &send(test, {:progress, &1}))
               |> Install.server()

      progress = for {:progress, line} <- drain(), do: line

      assert {:warning,
              "acme-dns on the server, 152.70.8.238, does not answer on port 53 from this " <>
                "machine (no answer (:timeout)).",
              "If Let's Encrypt cannot reach it either, the console's certificate is not " <>
                "renewed. Make sure that the firewall of the server lets DNS in over UDP and " <>
                "TCP."} in progress
    end

    test "makes acme-dns, the accounts and the issuers' policy for the new host, and changes nothing the installation uses while a record is missing",
         %{opts: opts, dir: dir} do
      File.write!(Path.join(dir, "ca.crt"), "the installation's CA")
      calls = move_calls()
      serve_zone(%{})

      assert {:error, message} = Install.server(opts)

      assert message =~
               "EHOS did not move, and still answers at ehos.152-70-8-238.sslip.io. acme-dns " <>
                 "and the two Let's Encrypt accounts are ready. Make these DNS records for " <>
                 "ehos.client.example, then run this command again:\n"

      assert File.read!(Path.join(dir, "ca.crt")) == "the installation's CA"

      assert moved_steps(calls.()) == [
               {"kubectl", ["get", "ehosdeployments.ehos.empowered.house", "-A"]},
               {"kubectl", ["get", "certificates.cert-manager.io", "-n", "ehos-addresses"]},
               {"kubectl",
                ["apply", "--server-side", "--field-manager=helm", "ehos-acme-issuers"]},
               {"kubectl",
                [
                  "apply",
                  "--server-side",
                  "--field-manager=helm",
                  "ehos-acme-console",
                  "ehos-acme-addresses"
                ]},
               {"kubectl",
                ["apply", "--server-side", "--field-manager=helm", "ehos-acme-console"]},
               {"kubectl",
                ["apply", "--server-side", "--field-manager=helm", "ehos-acme-addresses"]}
             ]
    end

    test "leaves the old host serving when the console's certificate for the new host is not issued",
         %{opts: opts, dir: dir} do
      File.write!(Path.join(dir, "ca.crt"), "the installation's CA")

      calls =
        move_calls(fn
          ["wait", "--for=condition=Ready", "certificate/ehos-governance-public-tls" | _] ->
            {"error: timed out waiting for the condition", 1}

          ["get", "certificate", "ehos-governance-public-tls" | _] ->
            {"Issuing certificate as Secret does not exist\nW1106 10:00:00 a warning after it\n",
             0}

          _other ->
            nil
        end)

      serve_zone(public_zone())

      assert Install.server(opts) ==
               {:error,
                "Let's Encrypt did not issue the certificate of the console for " <>
                  "ehos.client.example in 10 minutes. The installation did not move, and still " <>
                  "answers at its old host. cert-manager says: Issuing certificate as Secret " <>
                  "does not exist. Check the DNS records, then run the command again"}

      assert File.read!(Path.join(dir, "ca.crt")) == "the installation's CA"

      assert moved_steps(calls.()) |> Enum.drop(6) == [
               {"kubectl",
                ["apply", "--server-side", "--field-manager=helm", "ehos-governance-public-tls"]},
               {"kubectl",
                [
                  "wait",
                  "--for=condition=Ready",
                  "certificate/ehos-governance-public-tls",
                  "-n",
                  "ehos-system",
                  "--timeout=600s"
                ]},
               {"kubectl",
                [
                  "delete",
                  "certificate",
                  "ehos-governance-public-tls",
                  "-n",
                  "ehos-system",
                  "--ignore-not-found",
                  "--cascade=background"
                ]}
             ]
    end

    test "moves an installation under its own CA at the host it is given without saying it moved",
         %{opts: opts, dir: dir} do
      move_calls(fn
        ["get", "certificates.cert-manager.io", "ehos-governance-tls" | _] ->
          {"ehos-local-ca ehos.client.example", 0}

        _other ->
          nil
      end)

      serve_zone(public_zone())
      # `trusts list` reaches the default installation unless it is named.
      opts = Keyword.merge(opts, name_option: "--installation", name_in_commands: true)

      test = self()

      assert {:ok, report} =
               Install.server(Keyword.put(opts, :progress, &send(test, {:progress, &1})))

      assert report.values == [
               {"Image", "ghcr.io/empoweredhouse/ehos@#{@digest}"},
               {"Certificate",
                "From Let's Encrypt, which browsers trust. The CA file holds its roots, for " <>
                  "EHOSCTL_CA_FILE in a pipeline."}
             ]

      assert report.secrets == [
               %Secret{
                 kind: :pull_credential,
                 place: "ehos-system/ehos-pull-credential",
                 new?: true
               },
               %Secret{kind: :acme_account_key, place: "cert-manager/ehos-acme-console"},
               %Secret{kind: :acme_account_key, place: "cert-manager/ehos-acme-addresses"},
               %Secret{kind: :acme_dns_account, place: "cert-manager/ehos-acme-dns"},
               %Secret{kind: :console_tls_key, place: "ehos-system/ehos-governance-public-tls"},
               %Secret{kind: :ca_certificate, place: Path.join(dir, "ca.crt")},
               %Secret{kind: :openbao_key, place: "ehos-system/ehos-openbao-seal"},
               %Secret{kind: :second_factor_key, place: @second_factor_place}
             ]

      assert report.next == [
               "ehosctl server invite EMAIL --installation trial",
               "gh variable delete EHOSCTL_CA_PEM --repo OWNER/REPOSITORY",
               "ehosctl trusts list --app APPLICATION --installation trial"
             ]

      warnings =
        for {:progress, {:warning, head, explanation}} <- drain(), do: {head, explanation}

      # After the warning of a record of its own, which a first install with them gives.
      assert List.last(warnings) ==
               {"The CA of the installation no longer signs the console.",
                "Delete EHOSCTL_CA_PEM from each repository of an application, with the " <>
                  "commands under Next. Give any other pipeline #{dir}/ca.crt as " <>
                  "EHOSCTL_CA_FILE."}

      refute Enum.any?(warnings, &match?({"EHOS moved from" <> _, _}, &1))
    end

    test "names each address still without a certificate after a move, in a warning",
         %{opts: opts, dir: dir} do
      File.write!(Path.join(dir, "ca.crt"), "the installation's CA")

      move_calls(fn
        [
          "get",
          "certificates.cert-manager.io",
          "-n",
          "ehos-addresses",
          "-o",
          "jsonpath=" <> _ | _
        ] ->
          {"ehos-tls-ledger=ledger.production.ehos.client.example=ehos-acme-addresses=1=False=1\n" <>
             "ehos-tls-journal=journal.production.ehos.client.example=ehos-acme-addresses=1=" <>
             "False=1\n", 0}

        _other ->
          nil
      end)

      serve_zone(public_zone())
      test = self()

      assert {:ok, _report} =
               opts
               |> Keyword.merge(addresses_timeout: 0, progress: &send(test, {:progress, &1}))
               |> Install.server()

      progress = for {:progress, event} <- drain(), do: event

      assert {:warning, "2 addresses do not have a certificate yet.",
              "- journal.production.ehos.client.example\n" <>
                "- ledger.production.ehos.client.example\n" <>
                "cert-manager continues to ask for each certificate."} in progress
    end

    test "says a single address still without a certificate after a move in the singular",
         %{opts: opts, dir: dir} do
      File.write!(Path.join(dir, "ca.crt"), "the installation's CA")

      move_calls(fn
        [
          "get",
          "certificates.cert-manager.io",
          "-n",
          "ehos-addresses",
          "-o",
          "jsonpath=" <> _ | _
        ] ->
          {"ehos-tls-ledger=ledger.production.ehos.client.example=ehos-acme-addresses=1=False=1\n",
           0}

        _other ->
          nil
      end)

      serve_zone(public_zone())
      test = self()

      assert {:ok, _report} =
               opts
               |> Keyword.merge(addresses_timeout: 0, progress: &send(test, {:progress, &1}))
               |> Install.server()

      progress = for {:progress, event} <- drain(), do: event

      assert {:warning, "1 address does not have a certificate yet.",
              "- ledger.production.ehos.client.example\ncert-manager continues to ask for each certificate."} in progress
    end

    test "keeps what the operator trusts when the chart is not installed at the new host",
         %{opts: opts, dir: dir} do
      File.write!(Path.join(dir, "ca.crt"), "the installation's CA")

      move_calls(fn _step -> nil end, fn
        ["upgrade", "--install", "ehos" | _] -> {"Error: the registry did not answer", 1}
        _args -> nil
      end)

      serve_zone(public_zone())

      assert Install.server(opts) ==
               {:error, failed("helm", "Error: the registry did not answer")}

      assert File.read!(Path.join(dir, "ca.crt")) == "the installation's CA"
    end

    test "refuses to move an installation while a domain is mapped, before it changes anything",
         %{opts: opts} do
      calls =
        move_calls(fn
          ["get", "ehosdeployments.ehos.empowered.house" | _] ->
            {"ehos-env-production/ledger=ledger.client.example\nehos-env-production/journal=\n",
             0}

          _other ->
            nil
        end)

      assert Install.server(opts) ==
               {:error,
                "A domain is mapped to an application: ledger.client.example " <>
                  "(ehos-env-production/ledger). If the installation moves, that domain stops " <>
                  "answering. Remove each mapping, then run the command again. Nothing was " <>
                  "changed"}

      assert moved_steps(calls.()) == [
               {"kubectl", ["get", "ehosdeployments.ehos.empowered.house", "-A"]}
             ]
    end

    test "refuses to move an installation whose addresses need more certificates than Let's Encrypt issues in a week",
         %{opts: opts} do
      move_calls(fn
        ["get", "certificates.cert-manager.io", "-n", "ehos-addresses" | _] ->
          {Enum.map_join(1..50, "\n", &"ehos-tls-a#{&1}"), 0}

        _other ->
          nil
      end)

      assert Install.server(opts) ==
               {:error,
                "The move needs 51 certificates from Let's Encrypt: 1 for the console and 1 for " <>
                  "each address of an application. Let's Encrypt issues at most 50 certificates " <>
                  "in a week for one registered domain, and the other certificates of your " <>
                  "company count too. Remove ephemeral environments until the move needs 50 or " <>
                  "fewer. Nothing was changed"}
    end

    test "refuses an installation whose console's certificate another issuer signs", %{
      opts: opts
    } do
      public_calls(issuer: "letsencrypt-prod ehos.152-70-8-238.sslip.io")

      assert Install.server(opts) ==
               {:error,
                "The console's certificate is issued by letsencrypt-prod, which this installer " <>
                  "did not make, so it cannot move the installation to public certificates. " <>
                  "Nothing was changed"}
    end

    test "makes acme-dns and the accounts, then says the records and installs nothing while one is missing",
         %{opts: opts} do
      calls = public_calls(issuer: "")
      serve_zone(%{})

      assert {:error, message} = Install.server(opts)

      assert message =~
               "EHOS is not installed yet. acme-dns and the two Let's Encrypt accounts are " <>
                 "ready. Make these DNS records for ehos.client.example, then run this command " <>
                 "again:\n  ehos.client.example "

      assert message =~ "_acme-challenge.ehos.client.example  CNAME  #{@challenge}."
      assert message =~ "accounturi=#{@console_account}; validationmethods=dns-01"
      assert message =~ "accounturi=#{@addresses_account}; validationmethods=http-01"

      assert message =~
               "What your name servers answer now:\n  - ehos.client.example has no A record"

      steps = Enum.map(calls.(), fn {program, args} -> {program, step(args)} end)

      # No installation CA, no chart installed; the issuers made from the chart rendered.
      refute Enum.any?(
               steps,
               &(match?({"kubectl", ["apply", "-f", _local_ca]}, &1) and
                   String.ends_with?(elem(&1, 1) |> List.last(), "local-ca.yaml"))
             )

      refute Enum.any?(steps, &match?({"helm", ["upgrade", "--install", "ehos" | _]}, &1))
      assert Enum.any?(steps, &match?({"helm", ["template", "ehos" | _]}, &1))

      assert Enum.any?(
               steps,
               &match?(
                 {"kubectl", ["exec", "-n", "ehos-acme-dns", "deployment/acme-dns" | _]},
                 &1
               )
             )

      # acme-dns's image is in a private package: its namespace gets the credential.
      assert Enum.any?(
               steps,
               &match?(
                 {"kubectl",
                  ["annotate", "secret", "ehos-pull-credential", "-n", "ehos-acme-dns" | _]},
                 &1
               )
             )
    end

    # ehos-tools T-58: Helm can wait for minutes, after which the CA may be another run's.
    test "keeps the installation's CA when the Lease is lost after Helm", %{opts: opts} do
      test = self()

      refusals =
        for lost_at <- 0..20 do
          calls = public_calls(issuer: "")
          serve_zone(public_zone())
          Process.put(:asked, 0)

          held = fn ->
            asked = Process.get(:asked)
            Process.put(:asked, asked + 1)
            if asked == lost_at, do: {:error, "Lost."}, else: :ok
          end

          result = Install.server(Keyword.put(opts, :held, held))
          send(test, {:made, lost_at, calls.()})
          {lost_at, result}
        end

      assert [{lost_at, _refused}] =
               Enum.filter(refusals, fn {_at, result} ->
                 result == {:error, stopped("Lost.", "the removal of the installation's CA")}
               end)

      assert_received {:made, ^lost_at, made}
      refute Enum.any?(made, fn {_program, args} -> "clusterissuer/ehos-local-ca" in args end)
    end

    test "installs the chart with the ACME issuers and Let's Encrypt's roots once each record is right",
         %{opts: opts, dir: dir} do
      calls = public_calls(issuer: "")
      serve_zone(public_zone())
      test = self()

      assert {:ok, message} =
               Install.server(Keyword.put(opts, :progress, &send(test, {:progress, &1})))

      assert %Secret{kind: :ca_certificate, place: Path.join(dir, "ca.crt")} in message.secrets
      assert File.read!(Path.join(dir, "ca.crt")) == File.read!(PublicCertificates.roots())

      {"helm", upgrade} =
        Enum.find(calls.(), &match?({"helm", ["upgrade", "--install", "ehos" | _]}, &1))

      for value <- [
            "governance.ingress.annotations.cert-manager\\.io/cluster-issuer=ehos-acme-console",
            "environments.ingress.annotations.cert-manager\\.io/cluster-issuer=ehos-acme-addresses",
            "environments.caCertificate=#{PublicCertificates.roots()}",
            "governance.ingress.tls.secretName=ehos-governance-public-tls",
            "publicCertificates.enabled=true",
            "publicCertificates.addresses.solverImage=quay.io/jetstack/cert-manager-acmesolver@" <>
              "sha256:699b40d622211ab7accad8a21b04c5fbaa1841ef7a12621e8de492dbe27b2503"
          ],
          do: assert(value in upgrade, value)

      # eh-os D-162: the values it checked, which the governance plane checks each day.
      assert records(upgrade) == @public_records

      assert {"kubectl", _wait} =
               Enum.find(
                 calls.(),
                 &match?(
                   {"kubectl",
                    [
                      _,
                      _,
                      _,
                      _,
                      "wait",
                      "--for=condition=Ready",
                      "certificate/ehos-governance-public-tls",
                      "-n",
                      "ehos-system",
                      "--timeout=10m"
                    ]},
                   &1
                 )
               )

      progress = for {:progress, event} <- drain(), do: event
      assert {:step, "The DNS records for ehos.client.example are in place"} in progress

      assert Enum.any?(
               progress,
               &match?({:warning, "A record of your own under" <> _, "This applies to" <> _}, &1)
             )
    end

    # eh-os D-155, ehos-tools#853: as JSON, beside the ACME issuers that certify a mapped domain.
    test "gives the chart the allowed domains with public certificates", %{opts: opts} do
      calls = public_calls(issuer: "")
      serve_zone(public_zone())

      assert {:ok, _report} =
               opts
               |> Keyword.put(:allowed_domains, ["client.example", "client.co.uk"])
               |> Install.server()

      {"helm", upgrade} =
        Enum.find(calls.(), &match?({"helm", ["upgrade", "--install", "ehos" | _]}, &1))

      assert ~s(environments.domains.allowed=["client.example","client.co.uk"]) in upgrade
    end

    # eh-os D-155: the Public Suffix List, its private section, a wildcard and an exception; the
    # console's host; the chart's form. Refused before the cluster is asked anything.
    test "refuses an allowed domain that is a public suffix, the console's host or not a domain name, before it changes anything",
         %{opts: opts, dir: dir} do
      for {domain, refusal} <- [
            {"co.uk", public_suffix("co.uk")},
            {"github.io", public_suffix("github.io")},
            {"anything.ck", public_suffix("anything.ck")},
            {"ehos.client.example",
             "ehos.client.example is the console's host or a name under it, " <>
               "ehos.client.example, which no mapping may claim. Give a domain of your company " <>
               "outside it. Nothing was changed"},
            {"edge.ehos.client.example",
             "edge.ehos.client.example is the console's host or a name under it, " <>
               "ehos.client.example, which no mapping may claim. Give a domain of your company " <>
               "outside it. Nothing was changed"},
            {"Client.example", not_a_domain(~s("Client.example"))},
            {"client", not_a_domain(~s("client"))}
          ] do
        calls = public_calls(issuer: "")

        assert Install.server(Keyword.put(opts, :allowed_domains, ["client.example", domain])) ==
                 {:error, refusal}

        assert calls.() == server_calls(dir, [])
      end

      # An exception to the wildcard *.ck is a registered domain, as is a name under a suffix.
      public_calls(issuer: "")
      serve_zone(public_zone())

      assert {:ok, _report} =
               Install.server(Keyword.put(opts, :allowed_domains, ["www.ck", "client.github.io"]))
    end

    test "keeps public certificates on an installation that has them, given or not, and warns of a record that changed",
         %{opts: opts} do
      calls = public_calls(issuer: "ehos-acme-console ehos.client.example", held: true)
      serve_zone(Map.delete(public_zone(), {@public_host, :caa}))
      test = self()

      assert {:ok, _report} =
               opts
               |> Keyword.delete(:public_certificates)
               |> Keyword.put(:progress, &send(test, {:progress, &1}))
               |> Install.server()

      steps = Enum.map(calls.(), fn {program, args} -> {program, step(args)} end)

      # The account and both keys reused, nothing registered, the chart not rendered for issuers.
      refute Enum.any?(steps, &match?({"kubectl", ["exec" | _]}, &1))
      refute Enum.any?(steps, &match?({"helm", ["template" | _]}, &1))

      refute Enum.any?(
               steps,
               &match?(
                 {"kubectl", ["annotate", "secret", "ehos-acme-" <> _, "-n", "cert-manager" | _]},
                 &1
               )
             )

      {"helm", upgrade} =
        Enum.find(calls.(), &match?({"helm", ["upgrade", "--install", "ehos" | _]}, &1))

      assert "publicCertificates.enabled=true" in upgrade

      assert "governance.ingress.annotations.cert-manager\\.io/cluster-issuer=ehos-acme-console" in upgrade

      # The values it made the records from, not what the name servers answer.
      assert records(upgrade) == @public_records

      progress = for {:progress, event} <- drain(), do: event

      assert Enum.any?(
               progress,
               &match?(
                 {:warning, "The DNS records for ehos.client.example changed.",
                  "ehos.client.example has no CAA record" <> _},
                 &1
               )
             )
    end

    test "says no DNS record for the role ei: the wildcard of public certificates answers for it",
         %{opts: opts} do
      public_calls(issuer: "ehos-acme-console ehos.client.example", held: true)
      serve_zone(public_zone())

      assert {:ok, report} = opts |> Keyword.put(:ei, true) |> Install.server()
      assert List.last(report.values) == {"Role ei", "https://ei.ehos.client.example/"}
    end

    # ehos-tools#1850: the chart installed then would lose the records that the release has.
    test "installs no chart when acme-dns does not answer and Helm cannot read the records",
         %{opts: opts} do
      refused = "Error: query: failed to query with labels: etcdserver: request timed out"

      for {answer, error} <- [
            {{:error, :timeout}, @no_answer <> @check_connection},
            {{refused, 1}, failed("helm", refused, @check_connection)},
            {{~s(a warning{"publicCertificates":{}}), 0}, @not_json}
          ] do
        calls =
          record_calls(fn
            "kubectl", args ->
              case step(args) do
                ["rollout", "status", "deployment/acme-dns" | _] ->
                  {"error: timed out waiting for the condition", 1}

                other ->
                  public_answer(other, %{
                    issuer: "ehos-acme-console ehos.client.example",
                    held?: true
                  })
              end

            "helm", ["get", "values", "ehos" | _] ->
              answer

            _program, _args ->
              nil
          end)

        assert Install.server(opts) == {:error, error}
        refute Enum.any?(calls.(), &match?({"helm", ["upgrade", "--install", "ehos" | _]}, &1))
      end
    end

    # ehos-tools#901: the note on the network is not a change of the records.
    test "warns of a network that answers DNS itself on an upgrade, not of changed records",
         %{opts: opts} do
      public_calls(issuer: "ehos-acme-console ehos.client.example", held: true)
      serve_zone(public_zone(), local_network: true, name_server: :servfail)
      test = self()

      assert {:ok, _report} =
               opts
               |> Keyword.put(:progress, &send(test, {:progress, &1}))
               |> Install.server()

      progress = for {:progress, event} <- drain(), do: event
      assert {:warning, EhosPlatform.DomainRecords.local_network_note(), nil} in progress
      refute Enum.any?(progress, &match?({:warning, "The DNS records for " <> _, _}, &1))
    end

    test "upgrades an installation that has them while acme-dns does not answer, and says so",
         %{opts: opts} do
      calls =
        record_calls(fn
          "kubectl", args ->
            case step(args) do
              ["rollout", "status", "deployment/acme-dns" | _] ->
                {"error: timed out waiting for the condition", 1}

              other ->
                public_answer(other, %{
                  issuer: "ehos-acme-console ehos.client.example",
                  held?: true
                })
            end

          "helm", ["get", "values", "ehos" | _] ->
            {Jason.encode!(%{"publicCertificates" => %{"records" => @public_records}}), 0}

          _program, _args ->
            nil
        end)

      expect(DnsMock, :query, 0, fn _name, _type, _server -> {:error, "unused"} end)
      expect(CertificateLogMock, :certificates, 0, fn _name -> {:ok, []} end)
      test = self()

      assert {:ok, _report} =
               opts
               |> Keyword.put(:progress, &send(test, {:progress, &1}))
               |> Install.server()

      progress = for {:progress, event} <- drain(), do: event

      warned =
        Enum.find_index(
          progress,
          &match?(
            {:warning,
             "acme-dns or a Let's Encrypt account is not ready, so the DNS records were " <>
               "not checked.", _explanation},
            &1
          )
        )

      # What kubectl printed comes after the warning, as its own part, not inside its sentence.
      assert is_integer(warned)
      {:warning, _head, explanation} = Enum.at(progress, warned)
      refute explanation =~ "timed out waiting"

      assert {:tool_output, "kubectl", "error: timed out waiting for the condition"} =
               Enum.at(progress, warned + 1)

      # eh-os D-162: the release's values are kept, since the chart is installed anew.
      {"helm", upgrade} =
        Enum.find(calls.(), &match?({"helm", ["upgrade", "--install", "ehos" | _]}, &1))

      assert records(upgrade) == @public_records
    end

    test "refuses a first install while acme-dns does not answer", %{opts: opts} do
      record_calls(fn
        "kubectl", args ->
          case step(args) do
            ["rollout", "status", "deployment/acme-dns" | _] -> {"timed out", 1}
            other -> public_answer(other, %{issuer: "", held?: false})
          end

        _program, _args ->
          nil
      end)

      # Every rollout fails, the one that would close registration again too, which is said.
      assert Install.server(opts) ==
               {:error,
                failed(
                  "kubectl",
                  "timed out",
                  "\nacme-dns's registration may still be open: run the command again to close it"
                )}
    end

    test "reads the Certificate Transparency logs on a first install alone", %{opts: opts} do
      public_calls(issuer: "ehos-acme-console ehos.client.example", held: true)
      serve_zone(public_zone())
      expect(CertificateLogMock, :certificates, 0, fn _name -> {:ok, []} end)

      assert {:ok, _report} = Install.server(opts)
    end
  end

  describe "server/1, with addresses outside Traefik's bounds" do
    setup %{tmp_dir: tmp_dir} do
      home = Path.join(tmp_dir, "ehos")
      dir = Path.join(home, "trial")
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "kubeconfig"), "{}")
      File.write!(Path.join(dir, "tunnel.json"), ~s({"address":"152.70.8.238","port":16443}))

      opts = [
        server_command: "ehosctl server",
        name_option: "--name",
        runner: CommandRunnerMock,
        source: @source,
        home: home,
        digest: @digest,
        token: @token,
        username: "octocat",
        env: EnvMock,
        clock: ClockMock
      ]

      stub(EnvMock, :get, fn _name -> nil end)
      stub(EnvMock, :user_home, fn -> @system_home end)
      stub(ClockMock, :sleep, fn _ms -> :ok end)
      stub_now()

      %{opts: opts, dir: dir}
    end

    # eh-os D-229: a proxy in front of EHOS, or an office behind one address, goes from the public
    # entrypoints straight to the inner ones, behind a header of its own.
    test "gives Traefik routers that pass the addresses given by both bounds", %{opts: opts} do
      calls =
        record_calls([
          {{:kubectl, ["get", "nodes", "--request-timeout=10s"]}, {"10.42.0.0/24", 0}}
        ])

      assert {:ok, _report} =
               Install.server(
                 Keyword.put(opts, :ingress_uncapped, ["203.0.113.7", "198.51.100.0/24"])
               )

      rule = "HostSNI(`*`) && (ClientIP(`203.0.113.7`) || ClientIP(`198.51.100.0/24`))"
      tcp = traefik_file_provider(calls.())["tcp"]

      assert Map.take(tcp["routers"], ["edge-uncapped", "edge-web-uncapped"]) == %{
               "edge-uncapped" => uncapped_router("edge", rule, "websecure-uncapped"),
               "edge-web-uncapped" => uncapped_router("edge-web", rule, "web-uncapped")
             }

      assert Map.take(tcp["services"], ["websecure-uncapped", "web-uncapped"]) == %{
               "websecure-uncapped" => loopback("127.0.0.1:8444", 2),
               "web-uncapped" => loopback("127.0.0.1:8001", 2)
             }
    end

    test "keeps the addresses Traefik's routers pass when none are given", %{opts: opts} do
      running = %{
        "providers" => %{"file" => %{"content" => IngressBounds.routers(["203.0.113.7"])}}
      }

      calls =
        record_calls([
          {{:helm, ["list", "--namespace", "ehos-ingress", "--filter", "^traefik$"]},
           {~s([{"name": "traefik"}]), 0}},
          {{:helm, ["get", "values", "traefik"]}, {Jason.encode!(running), 0}},
          {{:kubectl, ["get", "nodes", "--request-timeout=10s"]}, {"10.42.0.0/24", 0}}
        ])

      assert {:ok, _report} = Install.server(opts)

      assert traefik_file_provider(calls.())["tcp"]["routers"]["edge-uncapped"] ==
               uncapped_router(
                 "edge",
                 "HostSNI(`*`) && (ClientIP(`203.0.113.7`))",
                 "websecure-uncapped"
               )
    end

    # The pinned Helm 4 has no `helm list --all`, and Helm 3 lists only deployed and failed
    # releases without a state: Traefik's release is read by each state, so a pending one is too.
    # The second list is the prerequisite's own check, which takes only a deployed release.
    test "lists Traefik's release by each state flag, not --all", %{opts: opts} do
      running = %{
        "providers" => %{"file" => %{"content" => IngressBounds.routers(["203.0.113.7"])}}
      }

      calls =
        record_calls([
          {{:helm, ["list", "--namespace", "ehos-ingress", "--filter", "^traefik$"]},
           {~s([{"name": "traefik"}]), 0}},
          {{:helm, ["get", "values", "traefik"]}, {Jason.encode!(running), 0}},
          {{:kubectl, ["get", "nodes", "--request-timeout=10s"]}, {"10.42.0.0/24", 0}}
        ])

      assert {:ok, _report} = Install.server(opts)

      lists =
        for {"helm", ["list", "--namespace", "ehos-ingress" | rest]} <- calls.(),
            do: Enum.take_while(rest, &(&1 != "--kube-context"))

      assert lists == [
               [
                 "--filter",
                 "^traefik$",
                 "--deployed",
                 "--failed",
                 "--pending",
                 "--superseded",
                 "--uninstalling",
                 "--uninstalled",
                 "--output",
                 "json"
               ],
               ["--filter", "^traefik$", "--output", "json"]
             ]
    end

    # A list that cannot be read is not an empty list: installed without it, Traefik would hold
    # the clients behind a listed proxy to one address's bound.
    test "refuses when Traefik's release is there and its values cannot be read", %{opts: opts} do
      calls =
        record_calls([
          {{:helm, ["list", "--namespace", "ehos-ingress", "--filter", "^traefik$"]},
           {~s([{"name": "traefik"}]), 0}},
          {{:helm, ["get", "values", "traefik"]}, {"Error: the server timed out", 1}}
        ])

      assert Install.server(opts) ==
               {:error,
                %EhosPlatform.Failure{
                  said: "`helm` failed with exit status 1." <> @check_connection,
                  tool_output: [{"helm", "Error: the server timed out"}],
                  applied: false
                }}

      refute Enum.any?(calls.(), &match?({"helm", ["upgrade" | _]}, &1))
    end

    # ehos-tools#1850
    test "refuses when Helm does not say in time if Traefik's release is there, or its values",
         %{opts: opts} do
      list = {:helm, ["list", "--namespace", "ehos-ingress", "--filter", "^traefik$"]}

      for answers <- [
            [{list, {:error, :timeout}}],
            [
              {list, {~s([{"name": "traefik"}]), 0}},
              {{:helm, ["get", "values", "traefik"]}, {:error, :timeout}}
            ]
          ] do
        calls = record_calls(answers)
        assert Install.server(opts) == {:error, @no_answer <> @check_connection}
        refute Enum.any?(calls.(), &match?({"helm", ["upgrade" | _]}, &1))
      end
    end

    test "refuses a list read back from Traefik's release that is not IPv4", %{opts: opts} do
      running = %{
        "providers" => %{
          "file" => %{
            "content" => %{
              "tcp" => %{
                "routers" => %{"edge-uncapped" => %{"rule" => "ClientIP(`2001:db8::/32`)"}}
              }
            }
          }
        }
      }

      record_calls([
        {{:helm, ["list", "--namespace", "ehos-ingress", "--filter", "^traefik$"]},
         {~s([{"name": "traefik"}]), 0}},
        {{:helm, ["get", "values", "traefik"]}, {Jason.encode!(running), 0}}
      ])

      assert Install.server(opts) ==
               {:error,
                "The installation passes these addresses by the bounds of the connections to " <>
                  "Traefik, and they are refused now. Give a new list, or none. " <>
                  ~s("2001:db8::/32" is not an IPv4 address or range. Give an address, such as ) <>
                  "203.0.113.7, or a range in CIDR notation, such as 198.51.100.0/24. " <>
                  "Nothing was changed"}
    end

    # The person gave no address: the refusal names the list as the installation's, and both ways
    # out.
    test "says a refused list is the one Traefik's release has, when none was given", %{
      opts: opts
    } do
      running = %{
        "providers" => %{"file" => %{"content" => IngressBounds.routers(["10.42.0.0/16"])}}
      }

      record_calls([
        {{:helm, ["list", "--namespace", "ehos-ingress", "--filter", "^traefik$"]},
         {~s([{"name": "traefik"}]), 0}},
        {{:helm, ["get", "values", "traefik"]}, {Jason.encode!(running), 0}},
        {{:kubectl, ["get", "nodes", "--request-timeout=10s"]}, {"10.42.0.0/24", 0}}
      ])

      assert Install.server(opts) ==
               {:error,
                "The installation passes these addresses by the bounds of the connections to " <>
                  "Traefik, and they are refused now. Give a new list, or none. " <>
                  "10.42.0.0/16 holds addresses of the cluster's pods (10.42.0.0/24): every pod " <>
                  "would pass the bounds of the connections to Traefik. Give the address of the " <>
                  "proxy or the office alone. Nothing was changed"}
    end

    # helm writes its warnings to stderr, which the runner gives with its answer.
    test "reads Traefik's release past a warning of helm's", %{opts: opts} do
      running = %{
        "providers" => %{"file" => %{"content" => IngressBounds.routers(["203.0.113.7"])}}
      }

      warning = "WARNING: Kubernetes configuration file is group-readable.\n"

      calls =
        record_calls([
          {{:helm, ["list", "--namespace", "ehos-ingress", "--filter", "^traefik$"]},
           {warning <> ~s([{"name": "traefik"}]), 0}},
          {{:helm, ["get", "values", "traefik"]}, {warning <> Jason.encode!(running), 0}},
          {{:kubectl, ["get", "nodes", "--request-timeout=10s"]}, {"10.42.0.0/24", 0}}
        ])

      assert {:ok, _report} = Install.server(opts)
      assert traefik_file_provider(calls.())["tcp"]["routers"]["edge-uncapped"]
    end

    test "removes them for an empty list", %{opts: opts} do
      running = %{
        "providers" => %{"file" => %{"content" => IngressBounds.routers(["203.0.113.7"])}}
      }

      calls = record_calls([{{:helm, ["get", "values", "traefik"]}, {Jason.encode!(running), 0}}])

      assert {:ok, _report} = Install.server(Keyword.put(opts, :ingress_uncapped, []))

      refute Map.has_key?(traefik_file_provider(calls.())["tcp"]["routers"], "edge-uncapped")
    end

    test "refuses an address that is not IPv4, before it asks the cluster anything", %{
      opts: opts,
      dir: dir
    } do
      calls = record_calls()

      assert Install.server(Keyword.put(opts, :ingress_uncapped, ["203.0.113.7", "2001:db8::1"])) ==
               {:error,
                ~s("2001:db8::1" is not an IPv4 address or range. Give an address, such as ) <>
                  "203.0.113.7, or a range in CIDR notation, such as 198.51.100.0/24. " <>
                  "Nothing was changed"}

      assert calls.() == server_calls(dir, [])
    end

    # Every pod in the range would pass both bounds: refused before anything changes.
    test "refuses a range that holds addresses of the cluster's pods", %{opts: opts} do
      calls =
        record_calls([
          {{:kubectl, ["get", "nodes", "--request-timeout=10s"]}, {"10.42.0.0/24", 0}}
        ])

      assert Install.server(Keyword.put(opts, :ingress_uncapped, ["10.0.0.0/8"])) ==
               {:error,
                "10.0.0.0/8 holds addresses of the cluster's pods (10.42.0.0/24): every pod " <>
                  "would pass the bounds of the connections to Traefik. Give the address of " <>
                  "the proxy or the office alone. Nothing was changed"}

      refute Enum.any?(calls.(), &match?({"helm", ["upgrade" | _]}, &1))
      refute Enum.any?(calls.(), &match?({"kubectl", ["apply" | _]}, &1))
    end
  end

  # The cluster as the public certificates' steps find it: the console's Certificate with `issuer`
  # ("" for none), and, `held`, acme-dns's account, both keys and both issuers there already.
  @public_account %{"fulldomain" => @challenge, "username" => "u", "password" => "p"}

  defp records(upgrade) do
    Enum.find_value(upgrade, fn
      "publicCertificates.records=" <> json -> Jason.decode!(json)
      _other -> nil
    end)
  end

  defp public_suffix(domain),
    do:
      "#{domain} is on the Public Suffix List: names under it belong to many owners, not to " <>
        "your company. Give a domain that your company registered, such as " <>
        "client.#{domain}. Nothing was changed"

  defp not_a_domain(shown),
    do:
      "#{shown} is not a domain that can be allowed. Give a domain name in lowercase, of at " <>
        "least two labels and at most 200 characters, such as client.example. Give an " <>
        "internationalized name as its A-label (xn--…). Nothing was changed"

  defp public_calls(opts) do
    cluster = %{issuer: Keyword.fetch!(opts, :issuer), held?: Keyword.get(opts, :held, false)}
    none? = opts[:pull] == :none
    [asked, read] = [pull_credential_step(), held_credential_step()]

    record_calls(fn
      "kubectl", args ->
        case {:kubectl, step(args)} do
          ^asked when none? -> no_pull_credential()
          ^read when none? -> {"", 0}
          {:kubectl, step} -> public_answer(step, cluster)
        end

      "helm", ["template" | _] ->
        {@rendered_issuers, 0}

      _program, _args ->
        nil
    end)
  end

  # The chart rendered for a move: the issuers, their policy and binding, and the console's
  # Certificate for the new host.
  @rendered_move @rendered_issuers <>
                   """
                   ---
                   kind: ValidatingAdmissionPolicy
                   metadata:
                     name: ehos-acme-issuers
                   ---
                   kind: ValidatingAdmissionPolicyBinding
                   metadata:
                     name: ehos-acme-issuers
                   ---
                   kind: Certificate
                   metadata:
                     name: ehos-governance-public-tls
                     namespace: ehos-system
                   spec:
                     dnsNames: [ehos.client.example]
                   """

  # An installation that runs under its own CA at sslip.io, with no domain mapped and no address,
  # asked to move to ehos.client.example; `override` answers a kubectl step first.
  defp move_calls(override \\ fn _step -> nil end, helm \\ fn _args -> nil end) do
    cluster = %{issuer: "ehos-local-ca ehos.152-70-8-238.sslip.io", held?: false}
    {:ok, applied} = Agent.start_link(fn -> [] end)

    calls =
      record_calls(fn
        "kubectl", args ->
          kept(applied, step(args))
          override.(step(args)) || public_answer(step(args), cluster)

        "helm", ["template" | _] ->
          {@rendered_move, 0}

        "helm", args ->
          helm.(args)

        _program, _args ->
          nil
      end)

    # What each server-side apply held, read while its file is there, in the order applied.
    fn ->
      names = applied |> Agent.get(& &1) |> Enum.reverse()

      calls.() |> Enum.map_reduce(names, &with_applied/2) |> elem(0)
    end
  end

  defp with_applied({"kubectl", args} = call, [held | rest] = names) do
    if match?(["apply", "--server-side", "--field-manager=helm" | _], step(args)),
      do: {{"kubectl", ["apply", "--server-side", "--field-manager=helm" | held]}, rest},
      else: {call, names}
  end

  defp with_applied(call, names), do: {call, names}

  defp kept(applied, ["apply", "--server-side", "--field-manager=helm", "-f", path]) do
    held = Jason.decode!(File.read!(path))

    names =
      for %{"metadata" => %{"name" => name}} <- held["items"] || [held], uniq: true, do: name

    Agent.update(applied, &[names | &1])
  end

  defp kept(_applied, _step), do: :ok

  # The steps of a move that matter to its order, each cut to what tells it apart: an applied
  # file by the names it holds, CoreDNS's rule by its file.
  defp moved_steps(calls) do
    for {program, args} <- calls,
        moved = moved_step(program, step(args)),
        do: moved
  end

  defp moved_step("kubectl", ["get", "ehosdeployments.ehos.empowered.house", "-A" | _]),
    do: {"kubectl", ["get", "ehosdeployments.ehos.empowered.house", "-A"]}

  defp moved_step("kubectl", ["get", "certificates.cert-manager.io", "-n", "ehos-addresses" | _]),
    do: {"kubectl", ["get", "certificates.cert-manager.io", "-n", "ehos-addresses"]}

  defp moved_step("kubectl", ["apply", "--server-side", "--field-manager=helm" | _names] = args),
    do: {"kubectl", args}

  defp moved_step("kubectl", ["apply", "-f", path]) do
    if String.ends_with?(path, "coredns-custom.yaml"),
      do: {"kubectl", ["apply", "-f", "coredns-custom.yaml"]}
  end

  defp moved_step(
         "kubectl",
         ["wait", "--for=condition=Ready", "certificate/ehos-governance-public-tls" | _] = args
       ),
       do: {"kubectl", args}

  defp moved_step("kubectl", ["delete", "certificate", "ehos-governance-public-tls" | _] = args),
    do: {"kubectl", args}

  defp moved_step("kubectl", ["delete", "clusterissuer/ehos-local-ca" | _] = args),
    do: {"kubectl", args}

  defp moved_step("helm", ["upgrade", "--install", "ehos" | _]),
    do: {"helm", ["upgrade", "--install", "ehos"]}

  defp moved_step(_program, _args), do: nil

  defp public_answer(["get", "crd", "certificates.cert-manager.io" | _], %{issuer: ""}),
    do: {"", 0}

  defp public_answer(["get", "crd", "certificates.cert-manager.io" | _], _cluster),
    do: {@certificate_crd, 0}

  # The console's Certificate is the installation's CA's under one name, the ACME issuer's under
  # another (eh-os#1301).
  defp public_answer(["get", "certificates.cert-manager.io", "ehos-governance-tls" | _], cluster),
    do: {if(String.contains?(cluster.issuer, "ehos-local-ca"), do: cluster.issuer, else: ""), 0}

  defp public_answer(
         ["get", "certificates.cert-manager.io", "ehos-governance-public-tls" | _],
         cluster
       ),
       do:
         {if(String.contains?(cluster.issuer, "ehos-local-ca"), do: "", else: cluster.issuer), 0}

  defp public_answer(["get", "secret", "ehos-acme-dns" | _], %{held?: true}),
    do: {%{@public_host => @public_account} |> Jason.encode!() |> Base.encode64(), 0}

  defp public_answer(["get", kind, "ehos-acme-" <> _ = name | rest], %{held?: true})
       when kind in ["secret", "clusterissuer"] and rest != ["-o", "jsonpath={.status.acme.uri}"],
       do: {"#{kind}/#{name}", 0}

  defp public_answer(
         ["get", "nodes", "--request-timeout=10s", "-o", "jsonpath={.items[*].spec.podCIDRs[*]}"],
         _cluster
       ),
       do: {"10.42.0.0/24", 0}

  defp public_answer(
         ["get", "nodes", "--request-timeout=10s", "-o", "jsonpath={.items[*]" <> _],
         _
       ),
       do: {"10.0.0.5", 0}

  defp public_answer(["exec" | _], _cluster), do: {Jason.encode!(@public_account), 0}

  defp public_answer(["get", "clusterissuer", "ehos-acme-console", "-o", "jsonpath=" <> _], _),
    do: {@console_account, 0}

  defp public_answer(["get", "clusterissuer", "ehos-acme-addresses", "-o", "jsonpath=" <> _], _),
    do: {@addresses_account, 0}

  defp public_answer(["get", kind, "ehos-acme-" <> _ | _], _cluster)
       when kind in ["secret", "clusterissuer"],
       do: {"", 0}

  defp public_answer(_args, _cluster), do: nil

  defp public_zone do
    %{
      {@public_host, :a} => ["152.70.8.238"],
      {"*.#{@public_host}", :a} => ["152.70.8.238"],
      {"_acme-dns.#{@public_host}", :ns} => [@public_host],
      {"_acme-challenge.#{@public_host}", :cname} => [@challenge],
      {@public_host, :caa} => [
        {0, "issue", "letsencrypt.org; accounturi=#{@console_account}; validationmethods=dns-01"},
        {0, "issuewild", ";"}
      ],
      {"*.#{@public_host}", :caa} => [
        {0, "issue",
         "letsencrypt.org; accounturi=#{@addresses_account}; validationmethods=http-01"}
      ]
    }
  end

  # The company's zone client.example, with one name server, serving `zone`: a referral for
  # `_acme-dns.<host>`, and the wildcard's records for a name with none of its own; and acme-dns,
  # answering on the server's port 53.
  defp acme_dns_soa(name),
    do: %{
      rcode: :noerror,
      answers: [%{name: name, type: :soa, data: "ehos.client.example"}],
      authority: []
    }

  # The two questions that tell a closed port 53 from a network that answers DNS itself.
  defp dig do
    "To check by hand: `dig example.com @198.51.100.53` gives no answer on a network that does " <>
      "not answer DNS itself, and `dig SOA _acme-dns.ehos.client.example @152.70.8.238` gives " <>
      "the SOA of _acme-dns.ehos.client.example once port 53 of the server is open."
  end

  defp serve_zone(zone, opts \\ []) do
    port_53 = Keyword.get(opts, :port_53, :open)
    # `:late` answers from the second question on, as a load balancer's pod that starts late.
    asked = :counters.new(1, [])
    # A network that answers port 53 itself, for any address (ehos-tools#891).
    local_network? = Keyword.get(opts, :local_network, false)
    # A name server that the network answers for with its own resolver (ehos-tools#901).
    servfail? = Keyword.get(opts, :name_server) == :servfail

    stub(DnsMock, :probe, fn
      "example.com", :a, {198, 51, 100, 53} when local_network? ->
        {:ok,
         %{
           rcode: :noerror,
           answers: [%{name: "example.com", type: :a, data: "192.0.2.80"}],
           authority: []
         }}

      "example.com", :a, {198, 51, 100, 53} ->
        {:error, "no answer (:timeout)"}
    end)

    stub(DnsMock, :query, fn
      "_acme-dns.ehos.client.example" = name, :soa, {152, 70, 8, 238} when port_53 != :open ->
        :counters.add(asked, 1, 1)

        if port_53 == :closed or :counters.get(asked, 1) == 1,
          do: {:error, "no answer (:timeout)"},
          else: {:ok, acme_dns_soa(name)}

      "client.example", :soa, :recursive ->
        {:ok,
         %{
           rcode: :noerror,
           answers: [%{name: "client.example", type: :soa, data: "ns1.dns.example"}],
           authority: []
         }}

      _name, :soa, :recursive ->
        {:ok, %{rcode: :noerror, answers: [], authority: []}}

      "client.example", :ns, :recursive ->
        {:ok,
         %{
           rcode: :noerror,
           answers: [%{name: "client.example", type: :ns, data: "ns1.dns.example"}],
           authority: []
         }}

      "ns1.dns.example", :a, :recursive ->
        {:ok,
         %{
           rcode: :noerror,
           answers: [%{name: "ns1.dns.example", type: :a, data: "192.0.2.1"}],
           authority: []
         }}

      # acme-dns on the server, on port 53, authoritative for its zone alone.
      "_acme-dns.ehos.client.example" = name, :soa, {152, 70, 8, 238} ->
        {:ok, acme_dns_soa(name)}

      _name, _type, {192, 0, 2, 1} when servfail? ->
        {:ok, %{rcode: :servfail, answers: [], authority: []}}

      "_acme-dns." <> _ = name, :ns, {192, 0, 2, 1} ->
        referral =
          for data <- Map.get(zone, {name, :ns}, []), do: %{name: name, type: :ns, data: data}

        {:ok, %{rcode: :noerror, answers: [], authority: referral}}

      name, type, {192, 0, 2, 1} ->
        own? = Enum.any?(Map.keys(zone), &match?({^name, _}, &1))

        data =
          cond do
            Map.has_key?(zone, {name, type}) ->
              Map.fetch!(zone, {name, type})

            not own? and name == "edge.#{@public_host}" ->
              Map.get(zone, {"*.#{@public_host}", type}, [])

            true ->
              []
          end

        {:ok,
         %{
           rcode: :noerror,
           answers: for(d <- data, do: %{name: name, type: type, data: d}),
           authority: []
         }}
    end)
  end

  describe "traefik_serves/1" do
    # eh-os#846: a namespaced Traefik serves no console from ehos-system.
    test "refuses an EHOS release before 0.17.0, and judges nothing that names no release" do
      for version <- ["0.16.0", "0.17.0-dev"] do
        assert Install.traefik_serves(%{"version" => version}) ==
                 {:error,
                  "EHOS #{version} keeps its console's route where the Traefik this installer " <>
                    "installs no longer reads (eh-os D-117): its console would not answer. " <>
                    "Install 0.17.0 or later. Nothing was changed"}
      end

      for installed <- [
            %{"version" => "0.17.0"},
            %{"version" => "1.0.0"},
            nil,
            %{"version" => "not a version"}
          ],
          do: assert(Install.traefik_serves(installed) == :ok, inspect(installed))
    end
  end

  describe "prerequisites/1" do
    setup do
      %{
        target: %Install{
          server_command: "ehosctl server",
          context: "k3d-ehos",
          host: "ehos.localhost",
          runner: CommandRunnerMock,
          source: @source
        }
      }
    end

    # eh-os#846: made before Traefik, as EHOS's chart makes it, and marked as that release's, which
    # Helm requires before it takes over a namespace it did not make.
    test "makes ehos-addresses as EHOS's chart does, marked as the ehos release's" do
      assert "addresses-namespace.yaml" |> Install.manifest() |> YamlElixir.read_from_file() ==
               {:ok,
                %{
                  "apiVersion" => "v1",
                  "kind" => "Namespace",
                  "metadata" => %{
                    "name" => "ehos-addresses",
                    "annotations" => %{
                      "helm.sh/resource-policy" => "keep",
                      "meta.helm.sh/release-name" => "ehos",
                      "meta.helm.sh/release-namespace" => "ehos-system"
                    },
                    "labels" => %{
                      "app.kubernetes.io/managed-by" => "Helm",
                      "pod-security.kubernetes.io/enforce" => "restricted",
                      "pod-security.kubernetes.io/audit" => "restricted",
                      "pod-security.kubernetes.io/warn" => "restricted"
                    }
                  }
                }}
    end

    # eh-os D-171: made before the chart, which then takes it over, as ehos-addresses is.
    test "makes ehos-data as EHOS's chart does, marked as the ehos release's" do
      assert "data-namespace.yaml" |> Install.manifest() |> YamlElixir.read_from_file() ==
               {:ok,
                %{
                  "apiVersion" => "v1",
                  "kind" => "Namespace",
                  "metadata" => %{
                    "name" => "ehos-data",
                    "annotations" => %{
                      "helm.sh/resource-policy" => "keep",
                      "meta.helm.sh/release-name" => "ehos",
                      "meta.helm.sh/release-namespace" => "ehos-system"
                    },
                    "labels" => %{
                      "app.kubernetes.io/managed-by" => "Helm",
                      "pod-security.kubernetes.io/enforce" => "restricted",
                      "pod-security.kubernetes.io/audit" => "restricted",
                      "pod-security.kubernetes.io/warn" => "restricted"
                    }
                  }
                }}
    end

    test "leaves a prerequisite deployed at its pinned version with its values as it is", %{
      target: target
    } do
      calls = mock_prerequisites_deployed()

      assert Install.prerequisites(target) == :ok

      # Each is still waited for, as `helm upgrade --wait` did.
      assert calls.() ==
               local_calls(
                 prerequisite_steps(
                   false,
                   deployed_release_steps("cnpg") ++
                     deployed_release_steps("cert-manager") ++
                     deployed_release_steps("trust-manager") ++ deployed_release_steps("traefik")
                 )
               )
    end

    # eh-os D-143: EHOS's own pods run at 1000000, and depend on these. At the pinned charts,
    # cert-manager's global class is its controller's, cainjector's and webhook's; trust-manager's
    # and CloudNativePG's are their operator's (ehos-tools#500).
    test "runs every prerequisite's pods as system-cluster-critical", %{target: target} do
      calls = record_calls()

      assert Install.prerequisites(target) == :ok

      assert sets_matching(calls.(), "priorityClassName") == %{
               "cnpg" => ["priorityClassName=system-cluster-critical"],
               "cert-manager" => ["global.priorityClassName=system-cluster-critical"],
               "trust-manager" => ["priorityClassName=system-cluster-critical"],
               "traefik" => ["priorityClassName=system-cluster-critical"]
             }
    end

    # At the pinned charts, cert-manager's top-level `resources` is its controller's, and its
    # cainjector and webhook have their own; trust-manager's and CloudNativePG's are their
    # operator's. Each controller's memory limit is the largest of twice its request, 128Mi above
    # it, its peak at start and its worst case (eh-os D-241, #1808), Traefik's what its connections
    # may take (EmpoweredHouse/eh-os#2438); none has a CPU limit.
    test "requests CPU and memory for every prerequisite's long-running pods, and limits their " <>
           "memory alone",
         %{target: target} do
      calls = record_calls()

      assert Install.prerequisites(target) == :ok

      assert sets_matching(calls.(), "resources.") == %{
               "cnpg" => [
                 "resources.limits.memory=208Mi",
                 "resources.requests.cpu=20m",
                 "resources.requests.memory=80Mi"
               ],
               "cert-manager" => [
                 "cainjector.resources.limits.memory=176Mi",
                 "cainjector.resources.requests.cpu=10m",
                 "cainjector.resources.requests.memory=48Mi",
                 "resources.limits.memory=304Mi",
                 "resources.requests.cpu=20m",
                 "resources.requests.memory=112Mi",
                 "webhook.resources.limits.memory=176Mi",
                 "webhook.resources.requests.cpu=10m",
                 "webhook.resources.requests.memory=48Mi"
               ],
               "trust-manager" => [
                 "resources.limits.memory=176Mi",
                 "resources.requests.cpu=10m",
                 "resources.requests.memory=48Mi"
               ],
               "traefik" => [
                 "resources.limits.memory=512Mi",
                 "resources.requests.cpu=100m",
                 "resources.requests.memory=128Mi"
               ]
             }
    end

    # EmpoweredHouse/eh-os#2470: a client reaches Traefik at `edge` (443) or `edge-web` (80), whose
    # TCP router bounds the connections of its address and passes each, behind a PROXY v2 header
    # naming it, to a middle entrypoint on the pod's loopback. There every connection comes from
    # 127.0.0.1, so a second bound counts them all; the bytes, header included, go on to
    # `websecure` or `web`, which keep every route and read the header from loopback alone.
    test "bounds Traefik's connections per client address and in total", %{target: target} do
      calls = record_calls()

      assert Install.prerequisites(target) == :ok

      assert sets_matching(calls.(), "ports.")["traefik"] == [
               "ports.edge.expose.default=true",
               "ports.edge.exposedPort=443",
               "ports.edge.port=8443",
               "ports.edge-web.expose.default=true",
               "ports.edge-web.exposedPort=80",
               "ports.edge-web.port=8000",
               "ports.mid.expose.default=false",
               "ports.mid.hostIP=127.0.0.1",
               "ports.mid.port=8445",
               "ports.mid-web.expose.default=false",
               "ports.mid-web.hostIP=127.0.0.1",
               "ports.mid-web.port=8002",
               "ports.web.asDefault=true",
               "ports.web.expose.default=false",
               "ports.web.hostIP=127.0.0.1",
               "ports.web.port=8001",
               "ports.web.proxyProtocol.trustedIPs={127.0.0.1/32}",
               "ports.websecure.asDefault=true",
               "ports.websecure.expose.default=false",
               "ports.websecure.hostIP=127.0.0.1",
               "ports.websecure.port=8444",
               "ports.websecure.proxyProtocol.trustedIPs={127.0.0.1/32}"
             ]

      assert sets_matching(calls.(), "additionalArguments")["traefik"] == [
               "additionalArguments={--entryPoints.web.http2.maxConcurrentStreams=8," <>
                 "--entryPoints.websecure.http2.maxConcurrentStreams=8}"
             ]

      assert traefik_file_provider(calls.()) == %{
               "tcp" => %{
                 "routers" => %{
                   "edge" => tcp_router("edge", "edge-address", "mid"),
                   "edge-web" => tcp_router("edge-web", "edge-web-address", "mid-web"),
                   "mid" => tcp_router("mid", "mid-total", "websecure"),
                   "mid-web" => tcp_router("mid-web", "mid-web-total", "web")
                 },
                 "middlewares" => %{
                   "edge-address" => %{"inFlightConn" => %{"amount" => "64"}},
                   "edge-web-address" => %{"inFlightConn" => %{"amount" => "16"}},
                   "mid-total" => %{"inFlightConn" => %{"amount" => "280"}},
                   "mid-web-total" => %{"inFlightConn" => %{"amount" => "64"}}
                 },
                 "services" => %{
                   "mid" => loopback("127.0.0.1:8445", 2),
                   "mid-web" => loopback("127.0.0.1:8002", 2),
                   "websecure" => loopback("127.0.0.1:8444", nil),
                   "web" => loopback("127.0.0.1:8001", nil)
                 }
               }
             }
    end

    # ehos-tools#805: a tag can move, so each image that cert-manager's and trust-manager's pinned
    # charts render is set by the digest of its index. Traefik's names its digest in its tag
    # instead; CloudNativePG's operator still runs by tag.
    test "runs cert-manager's and trust-manager's images by the digests of their indexes", %{
      target: target
    } do
      calls = record_calls()

      assert Install.prerequisites(target) == :ok

      assert sets_matching(calls.(), "image.digest=") == %{
               "cnpg" => [],
               "cert-manager" => [
                 "acmesolver.image.digest=" <>
                   "sha256:699b40d622211ab7accad8a21b04c5fbaa1841ef7a12621e8de492dbe27b2503",
                 "cainjector.image.digest=" <>
                   "sha256:c85268c64f2e0e76684bf5fe8906caff34b82523561c6affe0fae3546bd87562",
                 "image.digest=" <>
                   "sha256:70f532fd9cfde0b09d55687200942399d89838bc2d5d5b45152eb799a15912b8",
                 "startupapicheck.image.digest=" <>
                   "sha256:46e75b6866359ffb5d82624f41e3ed1c70b2994982702ced547ce5edb418a8f5",
                 "webhook.image.digest=" <>
                   "sha256:a60e2dac46dbb8a7f3df95c54ce941012f54c2fe022f0ee55aaa1ab40ed957ae"
               ],
               "trust-manager" => [
                 "image.digest=" <>
                   "sha256:0521921c2a46d14d0417336b20bcde69215ef3164f2977cc939d53c6e5224a17"
               ],
               "traefik" => []
             }
    end

    test "upgrades a prerequisite installed with no class or requests, and Traefik from its old memory",
         %{target: target} do
      calls = mock_prerequisites_deployed_with(&before_class/1)

      assert Install.prerequisites(target) == :ok

      assert calls.() ==
               local_calls(
                 prerequisite_steps(
                   false,
                   release_steps("cnpg", true) ++
                     release_steps("cert-manager", true) ++
                     release_steps("trust-manager", true) ++ release_steps("traefik", true)
                 )
               )
    end

    # ehos_platform 0.13.0 runs cert-manager's images, all but its solver's, and trust-manager's by
    # tag (ehos-tools#805).
    test "upgrades cert-manager and trust-manager from 0.13.0, whose images ran by tag", %{
      target: target
    } do
      calls = mock_prerequisites_deployed_with(&before_digests/1)

      assert Install.prerequisites(target) == :ok

      assert calls.() ==
               local_calls(
                 prerequisite_steps(
                   false,
                   deployed_release_steps("cnpg") ++
                     release_steps("cert-manager", true) ++
                     release_steps("trust-manager", true) ++ release_steps("traefik", true)
                 )
               )
    end

    # ehos_platform 0.12.0 runs them as system-cluster-critical, with no requests
    # (ehos-tools#576).
    test "upgrades a prerequisite from 0.12.0, with a class and no requests", %{target: target} do
      calls = mock_prerequisites_deployed_with(&before_requests/1)

      assert Install.prerequisites(target) == :ok

      assert calls.() ==
               local_calls(
                 prerequisite_steps(
                   false,
                   release_steps("cnpg", true) ++
                     release_steps("cert-manager", true) ++
                     release_steps("trust-manager", true) ++ release_steps("traefik", true)
                 )
               )
    end

    test "installs one at another version, with other values, or not deployed", %{target: target} do
      calls =
        record_calls([
          {{"helm", ["list", "--namespace", "cnpg-system"]},
           {~s([{"chart": "cloudnative-pg-0.28.0", "status": "deployed"}]), 0}},
          {{"helm", ["list", "--namespace", "cert-manager", "--filter", "^cert-manager$"]},
           {~s([{"chart": "cert-manager-v1.21.2", "status": "deployed"}]), 0}},
          {{"helm", ["get", "values", "cert-manager"]}, {~s({"crds": {"enabled": true}}), 0}},
          {{"helm", ["list"]}, {~s([{"chart": "trust-manager-v0.25.0", "status": "failed"}]), 0}}
        ])

      assert Install.prerequisites(target) == :ok

      assert calls.() ==
               local_calls(
                 prerequisite_steps(
                   false,
                   release_steps("cnpg") ++
                     release_steps("cert-manager", true) ++
                     release_steps("trust-manager") ++ release_steps("traefik")
                 )
               )
    end

    # ehos-tools#1850: Helm ends a TLS handshake after 10 seconds, before its limit here, and says
    # other words when the server fails once it is reached.
    test "installs nothing when Helm cannot read what is installed", %{target: target} do
      for printed <- [
            "Error: kubernetes cluster unreachable: net/http: TLS handshake timeout",
            "Error: list: failed to list: the server was unable to return a response in time"
          ] do
        calls = record_calls([{{"helm", ["list"]}, {printed, 1}}])

        assert Install.prerequisites(target) ==
                 {:error, failed("helm", printed, @check_connection)}

        refute Enum.any?(calls.(), &match?({"helm", ["upgrade" | _]}, &1))
      end
    end

    # ehos-tools#1850: a warning beside the answer does not say that a release is not installed.
    test "takes a warning that Helm prints with what is installed", %{target: target} do
      calls =
        record_calls(fn program, args ->
          with {json, 0} when program == "helm" <- deployed(program, args),
               do: {"W1228 10:00:00 warnings.go:70] a warning\n" <> json, 0}
        end)

      assert Install.prerequisites(target) == :ok
      refute Enum.any?(calls.(), &match?({"helm", ["upgrade" | _]}, &1))
    end

    # ehos-tools#1850: the answer can hold the values of the release, so it is not printed.
    test "installs nothing when Helm's answer is not JSON", %{target: target} do
      calls = record_calls([{{"helm", ["list"]}, {"a warning[]", 0}}])

      assert Install.prerequisites(target) ==
               {:error, @not_json}

      refute Enum.any?(calls.(), &match?({"helm", ["upgrade" | _]}, &1))
    end

    test "says that Helm is not installed on this computer", %{target: target} do
      record_calls(fn
        "helm", _args -> {:error, :not_found}
        _program, _args -> nil
      end)

      assert {:error, "`helm` is not installed" <> _rest} = Install.prerequisites(target)
    end

    # ehos-tools#1850: no answer does not say that a release is not installed.
    test "installs nothing when Helm does not say in time what is installed", %{target: target} do
      for step <- [["list", "--namespace", "cnpg-system"], ["get", "values", "cnpg"]] do
        calls =
          record_calls(fn program, args ->
            if program == "helm" and List.starts_with?(args, step),
              do: {:error, :timeout},
              else: deployed(program, args)
          end)

        assert Install.prerequisites(target) == {:error, @no_answer <> @check_connection}
        assert {"helm", asked} = List.last(calls.())
        assert List.starts_with?(asked, step)
      end
    end

    # ehos-tools#429: a field changed by hand, `kubectl patch` on Traefik's args, failed the
    # upgrade, and the revision before it, reading every Secret, ran on. Each release is installed
    # by server-side apply, taking such a field back (`release_args/2`), and then Traefik's rights
    # are read as they are: only its own release's cluster-wide objects, and what the API server
    # lets its account do, asked as that account, with a deadline (`traefik_rights_steps/0`).
    test "takes each release's fields back by server-side apply, then reads Traefik's rights " <>
           "as its own account",
         %{target: target} do
      calls = record_calls()
      assert Install.prerequisites(target) == :ok
      assert calls.() == local_calls(prerequisite_steps())
    end

    test "takes kubectl's no with its reason, after a warning", %{target: target} do
      record_calls([
        {{:kubectl, ["auth", "can-i"]},
         {"Warning: resource 'secrets' is not namespace scoped\nno - RBAC: no rule\n", 1}}
      ])

      assert Install.prerequisites(target) == :ok
    end

    test "takes a warning kubectl prints for no cluster-wide object", %{target: target} do
      record_calls([
        {{:kubectl, ["get", "clusterrole,clusterrolebinding"]},
         {"Warning: client-side throttling, waited 1.2s\n", 0}}
      ])

      assert Install.prerequisites(target) == :ok
    end

    test "pulls CloudNativePG's chart by its digest, as the other two" do
      for release <- Install.prerequisite_releases() do
        assert release.chart =~ ~r/\Aoci:\/\/[a-z0-9.\/_-]+@sha256:[0-9a-f]{64}\z/, release.title
      end
    end

    # eh-os D-241: 0.28.0 gave the controllers requests and no limit, and Traefik both.
    test "upgrades the controllers from 0.28.0, which had no memory limit", %{target: target} do
      calls = mock_prerequisites_deployed_with(&before_limits/1)

      assert Install.prerequisites(target) == :ok

      assert calls.() ==
               local_calls(
                 prerequisite_steps(
                   false,
                   release_steps("cnpg", true) ++
                     release_steps("cert-manager", true) ++
                     release_steps("trust-manager", true) ++ deployed_release_steps("traefik")
                 )
               )
    end

    # eh-os D-117: a cluster that is not a server, such as k3d's, is not switched but refused.
    test "refuses a cluster where k3s's Traefik is installed, installing nothing", %{
      target: target
    } do
      calls =
        record_calls([
          {{:kubectl, ["get", "crd", "helmcharts.helm.cattle.io"]}, {"crd/x", 0}},
          {{:kubectl, ["get", "helmchart"]}, {"traefik-crd", 0}}
        ])

      assert Install.prerequisites(target) ==
               {:error,
                "k3s's bundled Traefik is installed in this cluster (HelmChart traefik-crd in " <>
                  "kube-system), and EHOS installs its own in ehos-ingress (eh-os D-117). A " <>
                  "cluster is made without it by `disable: [traefik, gateway-api-crd]` in k3s's " <>
                  "configuration, or for k3d `--k3s-arg '--disable=traefik@server:*' " <>
                  "--k3s-arg '--disable=gateway-api-crd@server:*'`; k3s 1.37 installs its " <>
                  "Gateway API CRDs through a binding to cluster-admin, as it does its Traefik, " <>
                  "and EHOS uses no Gateway API (eh-os D-148). A server made before is switched " <>
                  "by installing EHOS on it with --switch-traefik (eh-os#823)"}

      assert calls.() == local_calls(bundled_traefik_steps(true))
    end

    test "installs no release when the ExternalName policy cannot be applied", %{target: target} do
      calls =
        record_calls([
          {external_names_policy_step(),
           {"error: the server could not find the requested resource", 1}}
        ])

      assert Install.prerequisites(target) ==
               {:error,
                failed("kubectl", "error: the server could not find the requested resource")}

      assert calls.() == local_calls([helmcharts_crd_step(), external_names_policy_step()])
    end

    # eh-os#828: the policy sees only what is written after it.
    test "installs no release where an ExternalName Service made before is outside the two namespaces",
         %{target: target} do
      calls =
        record_calls([
          {{:kubectl, ["get", "services", "--all-namespaces"]},
           {"ehos-addresses/office\nehos-env-production/office\nehos-ingress/console\n", 0}}
        ])

      assert Install.prerequisites(target) ==
               {:error,
                "This cluster has an ExternalName Service outside ehos-addresses and " <>
                  "ehos-ingress (ehos-env-production/office), which EHOS's Traefik would follow " <>
                  "to whatever it names (eh-os#828). Remove it, or give it another type, and run " <>
                  "again. No prerequisite was installed or changed"}

      assert calls.() ==
               local_calls([
                 helmcharts_crd_step(),
                 external_names_policy_step(),
                 external_names_step()
               ])
    end

    test "refuses while Traefik's release still has cluster-wide rights, installed or not", %{
      target: target
    } do
      for installed? <- [false, true] do
        mock_traefik_cluster_rights(installed?)

        assert Install.prerequisites(target) ==
                 {:error,
                  "Traefik's release in ehos-ingress still has cluster-wide rights " <>
                    "(clusterrole.rbac.authorization.k8s.io/traefik-ehos-ingress, " <>
                    "clusterrolebinding.rbac.authorization.k8s.io/traefik-ehos-ingress), with " <>
                    "which it reads every Secret in the cluster; `helm history traefik -n " <>
                    "ehos-ingress` says why its last upgrade did not remove them"},
               inspect(installed?)
      end
    end

    test "refuses while the API server lets Traefik's account read the cluster's Secrets", %{
      target: target
    } do
      for {question, answer, expected} <- [
            {"list", {"yes", 0}, secrets_granted("list the Secrets of every namespace")},
            {"get", {"yes", 0}, secrets_granted("read the Secrets in ehos-system")},
            # kubectl exits 1 for its own errors as for a no: refused, never taken for one.
            {"list", {"error: You must be logged in to the server (Unauthorized)", 1},
             failed("kubectl", "error: You must be logged in to the server (Unauthorized)")},
            {"get",
             {~s|Error from server (Forbidden): users "x" is forbidden: User "x" cannot | <>
                ~s|impersonate resource "serviceaccounts"|, 1},
             failed(
               "kubectl",
               ~s|Error from server (Forbidden): users "x" is forbidden: User "x" cannot | <>
                 ~s|impersonate resource "serviceaccounts"|
             )},
            {"list", {"error: unknown flag: --request-timeout", 1},
             failed("kubectl", "error: unknown flag: --request-timeout")}
          ] do
        record_calls([{{:kubectl, ["auth", "can-i", question]}, answer}])

        assert Install.prerequisites(target) == {:error, expected}, inspect(expected)
      end
    end
  end

  describe "chart/2 from a release" do
    # eh-os D-92: a release's chart is pulled by the digest its release.json names, which Helm
    # checks, and installed from what was pulled; nothing is packaged.
    @tag evidence: "eh-os D-92"
    test "pulls the chart by its digest and installs it, packaging nothing", %{tmp_dir: tmp_dir} do
      chart = "oci://ghcr.io/empoweredhouse/charts/ehos@sha256:" <> String.duplicate("1e", 32)
      calls = record_calls()

      target = %Install{
        server_command: "ehosctl server",
        context: "ehos-trial",
        host: @host,
        kubeconfig: "/k",
        runner: CommandRunnerMock,
        source: %Source{chart: {:oci, chart}, modules: tmp_dir}
      }

      assert Install.chart(target,
               repository: "ghcr.io/empoweredhouse/ehos",
               digest: @digest,
               ca_file: Path.join(tmp_dir, "ca.crt")
             ) == :ok

      # With no credential given, Helm's own login, if any, is what pulls it.
      assert calls.() ==
               on_cluster(
                 pulled_chart_steps(chart, chart_values(Path.join(tmp_dir, "ca.crt"), @host), []),
                 "ehos-trial",
                 "/k"
               )
    end

    test "refuses a chart from another repository, and pulls nothing", %{tmp_dir: tmp_dir} do
      chart = "oci://elsewhere.example/charts/ehos@sha256:" <> String.duplicate("1e", 32)
      calls = record_calls()

      target = %Install{
        server_command: "ehosctl server",
        context: "ehos-trial",
        host: @host,
        runner: CommandRunnerMock,
        source: %Source{chart: {:oci, chart}, modules: tmp_dir}
      }

      assert Install.chart(target,
               repository: "ghcr.io/empoweredhouse/ehos",
               digest: @digest,
               ca_file: Path.join(tmp_dir, "ca.crt")
             ) ==
               {:error,
                "The chart #{chart} is not in EHOS's repository, " <>
                  "oci://ghcr.io/empoweredhouse/charts/ehos. The installer takes a release's " <>
                  "chart only from that repository. Install a release of EHOS, whose chart is in that repository"}

      assert calls.() == []
    end

    test "gives Helm each values file before the values it sets", %{
      tmp_dir: tmp_dir
    } do
      chart = "oci://ghcr.io/empoweredhouse/charts/ehos@sha256:" <> String.duplicate("1e", 32)
      ca_file = Path.join(tmp_dir, "ca.crt")
      calls = record_calls()

      target = %Install{
        server_command: "ehosctl server",
        context: "ehos-trial",
        host: @host,
        runner: CommandRunnerMock,
        source: %Source{chart: {:oci, chart}, modules: tmp_dir}
      }

      assert Install.chart(target,
               repository: "ghcr.io/empoweredhouse/ehos",
               digest: @digest,
               ca_file: ca_file,
               values_files: ["/k3d/values.yaml", "/k3d/more.yaml"]
             ) == :ok

      files = ["-f", "/k3d/values.yaml", "-f", "/k3d/more.yaml"]

      assert calls.() ==
               on_cluster(
                 pulled_chart_steps(chart, files ++ chart_values(ca_file, @host), []),
                 "ehos-trial"
               )
    end

    # As a caller gives it that forwards `Keyword.get/2` of an option it may lack, as `server/1`
    # forwards `:sign_in`.
    test "gives Helm no values file when the option is nil", %{tmp_dir: tmp_dir} do
      chart = "oci://ghcr.io/empoweredhouse/charts/ehos@sha256:" <> String.duplicate("1e", 32)
      ca_file = Path.join(tmp_dir, "ca.crt")
      calls = record_calls()

      target = %Install{
        server_command: "ehosctl server",
        context: "ehos-trial",
        host: @host,
        runner: CommandRunnerMock,
        source: %Source{chart: {:oci, chart}, modules: tmp_dir}
      }

      assert Install.chart(target,
               repository: "ghcr.io/empoweredhouse/ehos",
               digest: @digest,
               ca_file: ca_file,
               values_files: nil
             ) == :ok

      assert calls.() ==
               on_cluster(
                 pulled_chart_steps(chart, chart_values(ca_file, @host), []),
                 "ehos-trial"
               )
    end

    # eh-os D-171: the keeper pulls EHOS's image in ehos-data, with a Secret of its namespace.
    @tag evidence: "eh-os D-171"
    test "gives ehos-data the pull credential before the chart, when EHOS's pods pull with it", %{
      tmp_dir: tmp_dir
    } do
      chart = "oci://ghcr.io/empoweredhouse/charts/ehos@sha256:" <> String.duplicate("1e", 32)
      ca_file = Path.join(tmp_dir, "ca.crt")
      test = self()

      calls = record_calls(&applied(test, &1, step(&2)))

      target = %Install{
        server_command: "ehosctl server",
        context: "ehos-trial",
        host: @host,
        runner: CommandRunnerMock,
        source: %Source{chart: {:oci, chart}, modules: tmp_dir}
      }

      assert Install.chart(target,
               repository: "ghcr.io/empoweredhouse/ehos",
               digest: @digest,
               ca_file: ca_file,
               own_pull_credential?: true
             ) == :ok

      own = ["--set", "imagePullSecrets[0].name=ehos-pull-credential"]

      assert calls.() ==
               on_cluster(
                 [
                   {"helm", ["pull", chart, "--destination", tmp("ehos-cluster", "chart")]},
                   console_certificate_step()
                 ] ++
                   data_credential_steps() ++
                   chart_install_steps(
                     chart_values(ca_file, @host) ++ own,
                     tmp("ehos-cluster", "chart/ehos-0.5.0.tgz")
                   ),
                 "ehos-trial"
               )

      assert_received {:applied, %{"items" => [namespace, secret]}}

      # eh-os#1632: the namespace whole, with what Helm needs to take it over. A server-side apply
      # of its name alone took back the labels that an earlier, client-side apply had set.
      assert {:ok, namespace} ==
               "data-namespace.yaml" |> Install.manifest() |> YamlElixir.read_from_file()

      assert namespace["metadata"]["labels"]["app.kubernetes.io/managed-by"] == "Helm"

      assert secret == Install.pull_secret("ehos-data", @held_credential)
    end

    # A caller may forward `Keyword.get/2` of an option it lacks, as `server/1` forwards `:sign_in`.
    test "copies no credential when the option is nil, as when EHOS's pods do not pull with it",
         %{
           tmp_dir: tmp_dir
         } do
      chart = "oci://ghcr.io/empoweredhouse/charts/ehos@sha256:" <> String.duplicate("1e", 32)
      ca_file = Path.join(tmp_dir, "ca.crt")
      calls = record_calls()

      target = %Install{
        server_command: "ehosctl server",
        context: "ehos-trial",
        host: @host,
        runner: CommandRunnerMock,
        source: %Source{chart: {:oci, chart}, modules: tmp_dir}
      }

      assert Install.chart(target,
               repository: "ghcr.io/empoweredhouse/ehos",
               digest: @digest,
               ca_file: ca_file,
               own_pull_credential?: nil
             ) == :ok

      assert calls.() ==
               on_cluster(
                 pulled_chart_steps(chart, chart_values(ca_file, @host), []),
                 "ehos-trial"
               )
    end

    # A failure that prints one field of the Secret alone prints no part of the token.
    test "hides each field of the credential in what a failed copy prints", %{tmp_dir: tmp_dir} do
      chart = "oci://ghcr.io/empoweredhouse/charts/ehos@sha256:" <> String.duplicate("1e", 32)

      record_calls([
        {{:kubectl, ["apply", "--server-side"]},
         {~s|The Secret "ehos-pull-credential" is invalid: auth: b2N0b2NhdDp0b2tlbg== | <>
            ~s|(octocat:token), password: token|, 1}}
      ])

      target = %Install{
        server_command: "ehosctl server",
        context: "ehos-trial",
        host: @host,
        runner: CommandRunnerMock,
        source: %Source{chart: {:oci, chart}, modules: tmp_dir}
      }

      assert Install.chart(target,
               repository: "ghcr.io/empoweredhouse/ehos",
               digest: @digest,
               ca_file: Path.join(tmp_dir, "ca.crt"),
               own_pull_credential?: true
             ) ==
               {:error,
                failed(
                  "kubectl",
                  ~s|The Secret "ehos-pull-credential" is invalid: auth: [the credential] | <>
                    "([the credential]), password: [the credential]"
                )}
    end

    # A credential written by hand may hold an empty token, which hides nothing.
    test "keeps a failed copy's message readable when the credential's token is empty", %{
      tmp_dir: tmp_dir
    } do
      chart = "oci://ghcr.io/empoweredhouse/charts/ehos@sha256:" <> String.duplicate("1e", 32)
      empty = Base.encode64(~s({"auths":{"ghcr.io":{"auth":"#{Base.encode64("octocat:")}"}}}))

      record_calls([
        {{:kubectl, ["get", "secret", "ehos-pull-credential"]}, held_secret(empty)},
        {{:kubectl, ["apply", "--server-side"]}, {"The connection to the server was refused", 1}}
      ])

      target = %Install{
        server_command: "ehosctl server",
        context: "ehos-trial",
        host: @host,
        runner: CommandRunnerMock,
        source: %Source{chart: {:oci, chart}, modules: tmp_dir}
      }

      assert Install.chart(target,
               repository: "ghcr.io/empoweredhouse/ehos",
               digest: @digest,
               ca_file: Path.join(tmp_dir, "ca.crt"),
               own_pull_credential?: true
             ) ==
               {:error, failed("kubectl", "The connection to the server was refused")}
    end

    test "refuses, installing nothing, when ehos-system holds no pull credential to copy", %{
      tmp_dir: tmp_dir
    } do
      chart = "oci://ghcr.io/empoweredhouse/charts/ehos@sha256:" <> String.duplicate("1e", 32)
      calls = record_calls([{{:kubectl, ["get", "secret", "ehos-pull-credential"]}, {"", 0}}])

      target = %Install{
        server_command: "ehosctl server",
        context: "ehos-trial",
        host: @host,
        runner: CommandRunnerMock,
        source: %Source{chart: {:oci, chart}, modules: tmp_dir}
      }

      assert Install.chart(target,
               repository: "ghcr.io/empoweredhouse/ehos",
               digest: @digest,
               ca_file: Path.join(tmp_dir, "ca.crt"),
               own_pull_credential?: true
             ) ==
               {:error,
                "EHOS's keeper runs in ehos-data and pulls EHOS's image with the pull credential, " <>
                  "and ehos-system holds none to copy: set GHCR_TOKEN to a classic GitHub token " <>
                  "with read:packages"}

      assert calls.() ==
               on_cluster(
                 [
                   {"helm", ["pull", chart, "--destination", tmp("ehos-cluster", "chart")]},
                   console_certificate_step()
                 ] ++ Enum.take(data_credential_steps(), 1),
                 "ehos-trial"
               )
    end

    # ehos-tools#543: Keyword.fetch!/2's KeyError would hold `:registry_auth`, the token in it.
    test "refuses a missing option by its name, and holds none of the others" do
      target = %Install{
        server_command: "ehosctl server",
        context: "ehos-trial",
        host: @host,
        source: @source
      }

      error =
        assert_raise KeyError, fn ->
          Install.chart(target, digest: @digest, ca_file: "/ca.crt", registry_auth: {"u", @token})
        end

      assert error == %KeyError{key: :repository}
    end
  end

  describe "pull_credential/1" do
    # ehos-tools#174, ehos-tools#300.
    test "is there, not there, or unknown when kubectl could not say" do
      target = %Install{
        server_command: "ehosctl server",
        context: "ehos-acme",
        host: @host,
        kubeconfig: "/k",
        source: @source,
        runner: CommandRunnerMock
      }

      for {answer, expected} <- [
            {{"secret/ehos-pull-credential\n", 0}, {:ok, true}},
            {{~s|Error from server (NotFound): secrets "ehos-pull-credential" not found|, 1},
             {:ok, false}},
            # What kubectl answers before EHOS was ever installed (ehos-tools#300).
            {{~s|Error from server (NotFound): namespaces "ehos-system" not found|, 1},
             {:ok, false}},
            # kubectl's own answer is in what it says.
            {{~s|Error from server (NotFound): namespaces "other" not found|, 1},
             {:error,
              "kubectl could not say whether ehos-system holds the pull credential " <>
                ~s|ehos-pull-credential:\nError from server (NotFound): namespaces "other" | <>
                "not found"}},
            {{"Error from server (NotFound): the server could not find the requested resource",
              1},
             {:error,
              "kubectl could not say whether ehos-system holds the pull credential " <>
                "ehos-pull-credential:\nError from server (NotFound): the server could not " <>
                "find the requested resource"}},
            {{"Unable to connect to the server: i/o timeout", 1},
             {:error,
              "kubectl could not say whether ehos-system holds the pull credential " <>
                "ehos-pull-credential:\nUnable to connect to the server: i/o timeout"}}
          ] do
        mock_pull_credential(answer)

        assert Install.pull_credential(target) == expected
      end
    end
  end

  # ehos-tools#680: CloudNativePG gives a cluster's priority class (eh-os D-143) only to a new pod.
  describe "restart_outdated_databases/1" do
    setup do
      target = %Install{
        server_command: "ehosctl server",
        context: "ehos-trial",
        host: @host,
        kubeconfig: "/k",
        source: @source,
        runner: CommandRunnerMock,
        clock: ClockMock,
        progress: &send(self(), {:progress, &1})
      }

      stub_now()
      %{target: target}
    end

    test "restarts each cluster whose pods run without its class, one at a time, until each is healthy on new pods",
         %{target: target} do
      governance = "ehos-governance-db"
      healthy = cnpg_json(cnpg_cluster(governance, "ehos-platform"))

      calls =
        mock_databases(
          %{
            "ehos-system" =>
              {[cnpg_cluster(governance, "ehos-platform")], [instance_pod(governance, nil)]},
            "ehos-data" =>
              {[cnpg_cluster("shared", "ehos-platform"), cnpg_cluster("trial", "ehos-platform")],
               [instance_pod("shared", nil), instance_pod("trial", "ehos-platform")]}
          },
          %{
            governance => [
              # The cluster cannot be asked, so it is asked again.
              {{"Unable to connect to the server: i/o timeout", 1}, nil},
              # Right after the annotation: healthy, on the old pod.
              {healthy, kubectl_list([instance_pod(governance, nil)])},
              {cnpg_json(
                 cnpg_cluster(
                   governance,
                   "ehos-platform",
                   "Waiting for the instances to become active"
                 )
               ), kubectl_list([instance_pod(governance, "ehos-platform", "False")])},
              {healthy, kubectl_list([instance_pod(governance, "ehos-platform")])}
            ],
            "shared" => [
              {cnpg_json(cnpg_cluster("shared", "ehos-platform")),
               kubectl_list([instance_pod("shared", "ehos-platform")])}
            ]
          }
        )

      expect(ClockMock, :sleep, 3, fn 5_000 -> :ok end)

      assert Install.restart_outdated_databases(target) == :ok

      assert calls.() ==
               on_cluster(
                 database_list_steps(["ehos-system", "ehos-data"]) ++
                   database_restart_steps("ehos-system", governance) ++
                   [hd(database_poll_steps("ehos-system", governance))] ++
                   List.flatten(List.duplicate(database_poll_steps("ehos-system", governance), 3)) ++
                   database_restart_steps("ehos-data", "shared") ++
                   database_poll_steps("ehos-data", "shared"),
                 "ehos-trial",
                 "/k"
               )

      assert for({:progress, line} <- drain(), do: line) == [
               {:warning,
                "The PostgreSQL pods of ehos-system/ehos-governance-db, ehos-data/shared run without the priority class of their cluster.",
                "Each cluster is restarted, one at a time. A cluster of one instance is down " <>
                  "until its new pod is ready, usually 1 to 3 minutes. The command checks a " <>
                  "cluster at most 120 times, 5 s apart. The console stops while a cluster in " <>
                  "ehos-system restarts. The applications of an instance in ehos-data stop while " <>
                  "that instance restarts."},
               {:step,
                "Restarting PostgreSQL ehos-system/ehos-governance-db, so that its pods run " <>
                  "with the priority class ehos-platform, and waiting until it is healthy"},
               {:step, "PostgreSQL ehos-system/ehos-governance-db is healthy again"},
               {:step,
                "Restarting PostgreSQL ehos-data/shared, so that its pods run with the priority " <>
                  "class ehos-platform, and waiting until it is healthy"},
               {:step, "PostgreSQL ehos-data/shared is healthy again"}
             ]
    end

    # ehos-tools T-58: the wait for one cluster can be long; the next is not restarted without the
    # Lease.
    test "restarts no further cluster once the Lease is lost", %{target: target} do
      governance = "ehos-governance-db"
      healthy = cnpg_json(cnpg_cluster(governance, "ehos-platform"))

      calls =
        mock_databases(
          %{
            "ehos-system" =>
              {[cnpg_cluster(governance, "ehos-platform")], [instance_pod(governance, nil)]},
            "ehos-data" =>
              {[cnpg_cluster("shared", "ehos-platform")], [instance_pod("shared", nil)]}
          },
          %{governance => [{healthy, kubectl_list([instance_pod(governance, "ehos-platform")])}]}
        )

      Process.put(:held, [:ok, {:error, "Lost."}])

      held = fn ->
        [answer | rest] = Process.get(:held)
        Process.put(:held, rest)
        answer
      end

      assert Install.restart_outdated_databases(target, held: held) ==
               {:error, stopped("Lost.", "the restart of PostgreSQL ehos-data/shared")}

      assert calls.() ==
               on_cluster(
                 database_list_steps(["ehos-system", "ehos-data"]) ++
                   database_restart_steps("ehos-system", governance) ++
                   database_poll_steps("ehos-system", governance),
                 "ehos-trial",
                 "/k"
               )
    end

    # Compared with the spec, never a version: a later upgrade restarts nothing.
    test "leaves a cluster whose pods run with its class, one that gives none, and one with no pod yet",
         %{target: target} do
      calls =
        mock_databases(%{
          "ehos-system" =>
            {[cnpg_cluster("ehos-governance-db", "ehos-platform")],
             [instance_pod("ehos-governance-db", "ehos-platform")]},
          "ehos-data" => {
            [cnpg_cluster("shared", nil), cnpg_cluster("trial", "ehos-platform")],
            # A cluster's `globalDefault` class, given to a pod that names none.
            [instance_pod("shared", "cluster-default")]
          }
        })

      assert Install.restart_outdated_databases(target) == :ok

      assert calls.() ==
               on_cluster(database_list_steps(["ehos-system", "ehos-data"]), "ehos-trial", "/k")

      assert drain() == []
    end

    test "leaves a cluster that is no longer healthy when its turn to restart comes", %{
      target: target
    } do
      calls =
        mock_databases(
          %{
            "ehos-data" =>
              {[cnpg_cluster("shared", "ehos-platform"), cnpg_cluster("trial", "ehos-platform")],
               [instance_pod("shared", nil), instance_pod("trial", nil)]}
          },
          %{
            "shared" => [],
            "trial" => [
              {cnpg_json(cnpg_cluster("trial", "ehos-platform")),
               kubectl_list([instance_pod("trial", "ehos-platform")])}
            ]
          },
          %{"shared" => cnpg_cluster("shared", "ehos-platform", "Failing over")}
        )

      assert Install.restart_outdated_databases(target) == :ok

      assert calls.() ==
               on_cluster(
                 database_list_steps(["ehos-data"]) ++
                   [hd(database_poll_steps("ehos-data", "shared"))] ++
                   database_restart_steps("ehos-data", "trial") ++
                   database_poll_steps("ehos-data", "trial"),
                 "ehos-trial",
                 "/k"
               )

      assert {:progress,
              {:warning,
               ~s|PostgreSQL ehos-data/shared is not restarted, because it is not healthy | <>
                 ~s|(phase "Failing over").|,
               "Its pods run without the priority class ehos-platform until it is healthy and " <>
                 "the command runs again."}} in drain()
    end

    # CloudNativePG rolls a cluster of several instances one pod at a time.
    test "waits until every pod of a cluster of several instances is new", %{target: target} do
      healthy = cnpg_json(cnpg_cluster("shared", "ehos-platform", "Cluster in healthy state", 2))
      new = &instance_pod("shared", "ehos-platform", "True", &1)
      old = &instance_pod("shared", nil, "True", &1)

      calls =
        mock_databases(
          %{
            "ehos-data" =>
              {[cnpg_cluster("shared", "ehos-platform", "Cluster in healthy state", 2)],
               [old.(1), old.(2)]}
          },
          %{
            "shared" => [
              {healthy, kubectl_list([new.(1), old.(2)])},
              {healthy, kubectl_list([new.(1)])},
              {healthy, kubectl_list([new.(1), new.(2)])}
            ]
          }
        )

      expect(ClockMock, :sleep, 2, fn 5_000 -> :ok end)

      assert Install.restart_outdated_databases(target) == :ok

      assert calls.() ==
               on_cluster(
                 database_list_steps(["ehos-data"]) ++
                   database_restart_steps("ehos-data", "shared") ++
                   List.flatten(List.duplicate(database_poll_steps("ehos-data", "shared"), 3)),
                 "ehos-trial",
                 "/k"
               )
    end

    # One that cannot come back from a restart would only be taken down again on every run.
    test "leaves a cluster that is not healthy before its restart, and says so", %{target: target} do
      failing = cnpg_cluster("shared", "ehos-platform", "Setting up primary")

      calls =
        mock_databases(
          %{
            "ehos-data" =>
              {[failing, cnpg_cluster("trial", "ehos-platform")],
               [instance_pod("shared", nil, "False"), instance_pod("trial", nil)]}
          },
          %{
            "trial" => [
              {cnpg_json(cnpg_cluster("trial", "ehos-platform")),
               kubectl_list([instance_pod("trial", "ehos-platform")])}
            ]
          }
        )

      assert Install.restart_outdated_databases(target) == :ok

      assert calls.() ==
               on_cluster(
                 database_list_steps(["ehos-data"]) ++
                   database_restart_steps("ehos-data", "trial") ++
                   database_poll_steps("ehos-data", "trial"),
                 "ehos-trial",
                 "/k"
               )

      assert for({:progress, line} <- drain(), do: line) == [
               {:warning,
                ~s|PostgreSQL ehos-data/shared is not restarted, because it is not healthy | <>
                  ~s|(phase "Setting up primary").|,
                "Its pods run without the priority class ehos-platform until it is healthy and " <>
                  "the command runs again."},
               {:warning,
                "The PostgreSQL pods of ehos-data/trial run without the priority class of their cluster.",
                "Each cluster is restarted, one at a time. A cluster of one instance is down " <>
                  "until its new pod is ready, usually 1 to 3 minutes. The command checks a " <>
                  "cluster at most 120 times, 5 s apart. The console stops while a cluster in " <>
                  "ehos-system restarts. The applications of an instance in ehos-data stop while " <>
                  "that instance restarts."},
               {:step,
                "Restarting PostgreSQL ehos-data/trial, so that its pods run with the priority " <>
                  "class ehos-platform, and waiting until it is healthy"},
               {:step, "PostgreSQL ehos-data/trial is healthy again"}
             ]
    end

    test "says what it saw last when a cluster is not healthy on new pods after 120 checks, and restarts no other",
         %{target: target} do
      old =
        {cnpg_json(cnpg_cluster("shared", "ehos-platform")),
         kubectl_list([instance_pod("shared", nil)])}

      calls =
        mock_databases(
          %{
            "ehos-data" =>
              {[cnpg_cluster("shared", "ehos-platform"), cnpg_cluster("trial", "ehos-platform")],
               [instance_pod("shared", nil), instance_pod("trial", nil)]}
          },
          %{"shared" => [old]}
        )

      expect(ClockMock, :sleep, 120, fn 5_000 -> :ok end)

      assert Install.restart_outdated_databases(target) ==
               {:error,
                "PostgreSQL ehos-data/shared was not healthy on new pods after 120 checks, 5 s " <>
                  ~s|apart, since its restart (last: phase "Cluster in healthy state", 1 of 1 | <>
                  "pods ready, 0 of 1 with the priority class ehos-platform). CloudNativePG may " <>
                  "still be restarting it: see `kubectl describe clusters.postgresql.cnpg.io -n " <>
                  "ehos-data shared`. Once it is healthy, run the command again to restart any " <>
                  "cluster whose pods still run without its priority class"}

      assert calls.() ==
               on_cluster(
                 database_list_steps(["ehos-data"]) ++
                   database_restart_steps("ehos-data", "shared") ++
                   List.flatten(List.duplicate(database_poll_steps("ehos-data", "shared"), 120)),
                 "ehos-trial",
                 "/k"
               )
    end

    test "reads kubectl's JSON among the warnings it prints before and after it", %{
      target: target
    } do
      {listing, 0} = kubectl_list([cnpg_cluster("shared", "ehos-platform")])
      {pods, 0} = kubectl_list([instance_pod("shared", "ehos-platform")])

      warned =
        &{"Warning: v1 ComponentStatus is deprecated\n" <> &1 <> "\nW1031 a later warning\n", 0}

      calls =
        record_calls([
          {{:kubectl, ["get", "clusters.postgresql.cnpg.io"]}, warned.(listing)},
          {{:kubectl, ["get", "pods"]},
           warned.(
             Jason.encode_to_iodata!(Jason.decode!(pods), pretty: true)
             |> IO.iodata_to_binary()
           )}
        ])

      assert Install.restart_outdated_databases(target) == :ok
      assert drain() == []

      # The cluster in ehos-system matched its pods, so ehos-data's listing is asked for too.
      assert calls.() ==
               on_cluster(database_list_steps(["ehos-system", "ehos-data"]), "ehos-trial", "/k")
    end

    test "restarts nothing when kubectl cannot list the clusters or answers with no JSON", %{
      target: target
    } do
      for {answer, said} <- [
            {{"Unable to connect to the server: i/o timeout", 1},
             failed("kubectl", "Unable to connect to the server: i/o timeout")},
            {{"No resources found\n", 0},
             "`kubectl get clusters.postgresql.cnpg.io -n ehos-system --request-timeout=10s -o json` " <>
               "did not answer with JSON:\nNo resources found\n"}
          ] do
        calls = record_calls([{{:kubectl, ["get", "clusters.postgresql.cnpg.io"]}, answer}])

        assert Install.restart_outdated_databases(target) ==
                 {:error,
                  EhosPlatform.Failure.within(
                    said,
                    "The PostgreSQL clusters could not be compared with their pods, so none was " <>
                      "restarted: ",
                    "\nRun the command again to restart any healthy cluster whose pods run " <>
                      "without its priority class"
                  )}

        assert calls.() ==
                 on_cluster(
                   [
                     {:kubectl,
                      [
                        "get",
                        "clusters.postgresql.cnpg.io",
                        "-n",
                        "ehos-system",
                        "--request-timeout=10s",
                        "-o",
                        "json"
                      ]}
                   ],
                   "ehos-trial",
                   "/k"
                 )
      end
    end

    test "restarts no cluster after one kubectl could not restart", %{target: target} do
      listed = %{
        "ehos-data" =>
          {[cnpg_cluster("shared", "ehos-platform"), cnpg_cluster("trial", "ehos-platform")],
           [instance_pod("shared", nil), instance_pod("trial", nil)]}
      }

      before = [{cnpg_json(cnpg_cluster("shared", "ehos-platform")), nil}]
      {:ok, agent} = Agent.start_link(fn -> %{checks: %{"shared" => before}, pods: %{}} end)

      calls =
        record_calls(fn
          "kubectl", args ->
            case step(args) do
              ["annotate" | _] -> {"Error from server (Forbidden)", 1}
              step -> database_answer(step, listed, agent)
            end

          _program, _args ->
            nil
        end)

      assert Install.restart_outdated_databases(target) ==
               {:error,
                EhosPlatform.Failure.new(
                  "kubectl did not confirm that PostgreSQL ehos-data/shared was asked to restart: " <>
                    "`kubectl` failed with exit status 1.\nRun the command again to restart it, " <>
                    "once it is healthy, and the clusters after it",
                  "kubectl",
                  "Error from server (Forbidden)"
                )}

      assert calls.() ==
               on_cluster(
                 database_list_steps(["ehos-data"]) ++
                   database_restart_steps("ehos-data", "shared"),
                 "ehos-trial",
                 "/k"
               )
    end
  end

  describe "tunnel_address/1" do
    test "reads the installation under the operator's home when :home is from ~/",
         %{tmp_dir: tmp_dir} do
      dir = Path.join(tmp_dir, ".ehos/trial")
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "tunnel.json"), ~s({"address":"152.70.8.238","port":16443}))
      stub(EnvMock, :get, fn "HOME" -> tmp_dir end)

      assert Install.tunnel_address(env: EnvMock) == "152.70.8.238"
      assert Install.tunnel_address(home: "~/elsewhere", env: EnvMock) == nil
    end
  end

  describe "installed/1" do
    setup %{tmp_dir: tmp_dir} do
      home = Path.join(tmp_dir, "ehos")
      File.mkdir_p!(Path.join(home, "acme"))
      File.write!(Path.join([home, "acme", "kubeconfig"]), "{}")

      %{
        opts: [
          runner: CommandRunnerMock,
          home: home,
          name: "acme",
          server_command: "ehosctl server",
          name_option: "--name"
        ],
        home: home
      }
    end

    test "second_factor_key/2 reads the Secret the installation names, or the chart's, and changes nothing",
         %{opts: opts, home: home} do
      cluster = [
        "--kubeconfig",
        Path.join([home, "acme", "kubeconfig"]),
        "--context",
        "ehos-acme"
      ]

      for {named, name} <- [
            {nil, "ehos-governance-second-factor-key"},
            {"office-key", "office-key"}
          ] do
        {:kubectl, args} = second_factor_step(name)

        expect(CommandRunnerMock, :run, fn "kubectl", given ->
          assert given == cluster ++ args
          {Jason.encode!(@second_factor), 0}
        end)

        assert Install.second_factor_key(named, opts) ==
                 %Secret{kind: :second_factor_key, place: "ehos-system/#{name}"}
      end
    end

    test "second_factor_key/2 is new once after a run that did not report it, and leaves the other kinds",
         %{opts: opts, home: home} do
      untold = Path.join([home, "acme", "secrets-untold.json"])
      File.write!(untold, ~s(["openbao_key","second_factor_key"]))
      stub(CommandRunnerMock, :run, fn "kubectl", _args -> {Jason.encode!(@second_factor), 0} end)

      key = %Secret{kind: :second_factor_key, place: @second_factor_place}
      assert Install.second_factor_key(nil, opts) == %{key | new?: true}
      assert File.read!(untold) == ~s(["openbao_key"])
      assert Install.second_factor_key(nil, opts) == key
    end

    test "second_factor_key/2 is nil for an EHOS with no such key, and when kubectl cannot read it",
         %{opts: opts} do
      for answer <- [{"", 0}, {"The connection to the server was refused", 1}] do
        expect(CommandRunnerMock, :run, fn "kubectl", _args -> answer end)
        assert Install.second_factor_key(nil, opts) == nil
      end
    end

    test "ei_pseudonym_key/2 reads the Secret the installation names, or the chart's, and changes nothing",
         %{opts: opts} do
      for {named, name} <- [
            {%{}, "ehos-ei-pseudonym-key"},
            {%{"ei.pseudonymKey.existingSecret" => "office-key"}, "office-key"}
          ] do
        {:kubectl, read} = pseudonym_step(name)

        expect(CommandRunnerMock, :run, fn "kubectl", given ->
          assert step(given) == read
          {Jason.encode!(@pseudonym), 0}
        end)

        assert Install.ei_pseudonym_key(named, opts) ==
                 %Secret{kind: :ei_pseudonym_key, place: "ehos-system/#{name}"}
      end
    end

    test "ei_pseudonym_key/2 is new once after a run that did not report it, and leaves the other kinds",
         %{opts: opts, home: home} do
      untold = Path.join([home, "acme", "secrets-untold.json"])
      File.write!(untold, ~s(["second_factor_key","ei_pseudonym_key"]))
      stub(CommandRunnerMock, :run, fn "kubectl", _args -> {Jason.encode!(@pseudonym), 0} end)

      key = %Secret{kind: :ei_pseudonym_key, place: @pseudonym_place}
      assert Install.ei_pseudonym_key(%{}, opts) == %{key | new?: true}
      assert File.read!(untold) == ~s(["second_factor_key"])
      assert Install.ei_pseudonym_key(%{}, opts) == key
    end

    test "ei_pseudonym_key/2 is nil where the Secret holds no key, and when kubectl cannot read it",
         %{opts: opts} do
      for answer <- [
            {"", 0},
            {Jason.encode!(put_in(@pseudonym, ["data"], %{})), 0},
            {"The connection to the server was refused", 1}
          ] do
        expect(CommandRunnerMock, :run, fn "kubectl", _args -> answer end)
        assert Install.ei_pseudonym_key(%{}, opts) == nil
      end
    end

    # `CommandRunnerMock` expects no call: another Secret, such as the chart's, is not read instead.
    test "neither reads a key whose Secret's name cannot be told exactly", %{opts: opts} do
      own = %{"ei.pseudonymKey.existingSecret" => :unreadable}
      assert Install.second_factor_key(:unreadable, opts) == nil
      assert Install.ei_pseudonym_key(own, opts) == nil
    end

    test "mark/1 reads the release's last revision, whatever its status, from the history alone",
         %{opts: opts, home: home} do
      for {answer, expected} <- [
            {history([{3, "superseded"}, {4, "deployed"}, {5, "failed"}]), mark(5, "failed")},
            {history([{4, "deployed"}]), mark(4, "deployed")},
            {{"Error: release: not found\n", 1}, nil}
          ] do
        mock_helm([answer])

        assert Install.mark(opts) == {:ok, expected}
        assert for({:helm, args} <- drain(), do: args) == Enum.take(helm_reads(home, 4), 1)
      end
    end

    # eh-os D-128, ehos-tools#350: what the server runs with, given or decided by the chart, from
    # the objects the deployed revision applied; nothing when it does not say or cannot be read.
    test "reads whether the deployed revision's server runs with four eyes", %{
      opts: opts,
      home: home
    } do
      for {answer, expected} <- [
            {manifest(true), true},
            {manifest(false), false},
            {manifest(nil), nil},
            # Not as the chart renders it: not read.
            {{"- name: EHOS_PROMOTION_FOUR_EYES\n  value: true\n", 0}, nil},
            {{"Error: something\n", 1}, nil}
          ] do
        mock_helm([
          history([{1, "deployed"}]),
          {Jason.encode!(%{"installed" => @installed}), 0},
          answer
        ])

        assert Install.installed(opts) ==
                 {:ok, %{installed(@installed) | four_eyes_runs: expected}}

        assert for({:helm, args} <- drain(), do: args) == helm_reads(home, 1)
      end
    end

    test "reads what server/1 recorded in the last deployed revision, through the installation's kubeconfig and context",
         %{opts: opts, home: home} do
      mock_helm([
        history([{1, "superseded"}, {2, "deployed"}]),
        {"WARNING: something\n" <>
           Jason.encode!(%{
             "installed" => @installed,
             "image" => %{"digest" => @digest},
             "governance" => %{"host" => @host},
             "a" => 1
           }) <> "\nWARNING: after\n", 0},
        manifest(nil)
      ])

      assert Install.installed(opts) ==
               {:ok,
                %{
                  installed(@installed)
                  | digest: @digest,
                    host: @host,
                    revision: 2,
                    mark: mark(2, "deployed")
                }}

      assert for({:helm, args} <- drain(), do: args) == helm_reads(home, 2)
    end

    test "reads the deployed revision when a later one failed, and says which", %{
      opts: opts,
      home: home
    } do
      mock_helm([
        history([{3, "superseded"}, {4, "deployed"}, {5, "failed"}]),
        {Jason.encode!(%{"installed" => @installed}), 0},
        manifest(nil),
        {Jason.encode!(%{"installed" => @installed}), 0}
      ])

      assert Install.installed(opts) ==
               {:ok,
                %{
                  installed(@installed)
                  | revision: 4,
                    mark: mark(5, "failed"),
                    last: %{revision: 5, status: "failed", description: "failed at 5"},
                    failed_version: @installed["version"]
                }}

      assert for({:helm, args} <- drain(), do: args) ==
               helm_reads(home, 4) ++ [pending_values(home, 5)]
    end

    test "what_runs/1 reads the deployed revision alone, also when a failed one since cannot be read",
         %{opts: opts, home: home} do
      # No answer is left for revision 5: reading it would fail the test.
      mock_helm([
        history([{3, "superseded"}, {4, "deployed"}, {5, "failed"}]),
        {Jason.encode!(%{"installed" => @installed, "image" => %{"digest" => @digest}}), 0}
      ])

      assert Install.what_runs(opts) ==
               {:ok,
                %{
                  running: @installed,
                  digest: @digest,
                  last: %{revision: 5, status: "failed", description: "failed at 5"}
                }}

      assert for({:helm, args} <- drain(), do: args) == Enum.take(helm_reads(home, 4), 2)
    end

    test "what_runs/1 says that nothing runs when no revision was deployed", %{opts: opts} do
      mock_helm([history([{1, "failed"}])])

      assert Install.what_runs(opts) ==
               {:ok,
                %{
                  running: :none,
                  digest: nil,
                  last: %{revision: 1, status: "failed", description: "failed at 1"}
                }}
    end

    # eh-os D-268: `ehosctl local start` after an upgrade that stopped installs the release of
    # Helm's last revision, whose EHOS may have migrated the database, not the deployed one.
    test "stopped_release/1 reads the release of a last revision that is pending or failed", %{
      opts: opts,
      home: home
    } do
      newer = %{@installed | "version" => "0.6.0"}

      for status <- ["pending-upgrade", "failed"] do
        mock_helm([
          history([{4, "deployed"}, {5, status}]),
          values(@digest),
          {Jason.encode!(%{"installed" => newer, "image" => %{"digest" => @pending_digest}}), 0}
        ])

        assert Install.stopped_release(opts) ==
                 {:ok, %{revision: 5, status: status, running: newer, digest: @pending_digest}}

        assert for({:helm, args} <- drain(), do: args) ==
                 Enum.take(helm_reads(home, 4), 2) ++ [pending_values(home, 5)]
      end
    end

    test "stopped_release/1 is nil when the last revision runs, and unknown when it records none",
         %{opts: opts} do
      mock_helm([history([{3, "superseded"}, {4, "deployed"}]), values(@digest)])
      assert Install.stopped_release(opts) == {:ok, nil}

      mock_helm([history([{1, "pending-install"}]), {"{}", 0}])

      assert Install.stopped_release(opts) ==
               {:ok, %{revision: 1, status: "pending-install", running: :unknown, digest: nil}}
    end

    # ehos-tools#1253: a pending revision whose objects Helm applied, even in part, has a Deployment
    # that names its image, by digest; one Helm did not reach still names the deployed image.
    test "says whether a pending revision is applied, from the image each Deployment names", %{
      opts: opts,
      home: home
    } do
      for {deployments, applied} <- [
            {[deployment([@pending_digest]), deployment([@pending_digest, "busybox:1"])], true},
            # Stopped part of the way: newer EHOS may have migrated the database.
            {[deployment([@pending_digest]), deployment([@digest])], true},
            {[deployment([@digest]), deployment(["other@" <> @pending_digest <> "x"])], false},
            {[deployment([@digest]), deployment(["openbao:2"])], false},
            {[], false},
            {[deployment(["openbao:2"])], nil},
            # Neither digest: perhaps a revision between the two, whose EHOS may have migrated.
            {[deployment([@digest]), deployment([@failed_digest])], nil}
          ] do
        mock_runs([
          {"helm", history([{4, "deployed"}, {5, "pending-upgrade"}])},
          {"helm", values(@digest)},
          {"helm", manifest(nil)},
          {"helm", values(@pending_digest)},
          {"kubectl", {Jason.encode!(%{"items" => deployments}, pretty: true), 0}}
        ])

        assert Install.installed(opts) == {:ok, pending_upgrade(applied)}

        assert drain() ==
                 Enum.map(helm_reads(home, 4) ++ [pending_values(home, 5)], &{:helm, &1}) ++
                   [{:kubectl, deployments_read(home)}]
      end
    end

    # ehos-tools#1259: revision 5 failed after Helm applied part of it, so its EHOS may have
    # migrated the database, and 6 stopped before Helm applied any of it.
    test "cannot tell whether a pending revision is applied when a Deployment names a failed revision's image",
         %{opts: opts, home: home} do
      for deployments <- [
            [deployment([@digest]), deployment([@failed_digest])],
            [deployment([@failed_digest])]
          ] do
        mock_runs([
          {"helm", history([{4, "deployed"}, {5, "failed"}, {6, "pending-upgrade"}])},
          {"helm", values(@digest)},
          {"helm", manifest(nil)},
          {"helm", values(@pending_digest)},
          {"helm", values(@failed_digest)},
          {"kubectl", {Jason.encode!(%{"items" => deployments}, pretty: true), 0}}
        ])

        assert Install.installed(opts) ==
                 {:ok, pending_at_6(nil)}

        assert drain() ==
                 Enum.map(
                   helm_reads(home, 4) ++ [pending_values(home, 6), pending_values(home, 5)],
                   &{:helm, &1}
                 ) ++ [{:kubectl, deployments_read(home)}]
      end
    end

    # ehos-tools#1262: revision 5 was set by hand to a third repository, and failed after Helm
    # applied part of it; its image is told by the repository and digest its values name.
    test "tells the image of a revision between the deployed and the pending one, from its own values",
         %{opts: opts, home: home} do
      first = "registry-a.example.com/ehos"
      second = "registry-b.example.com/ehos"
      third = "registry-c.example.com/ehos"

      for {failed, deployments, applied} <- [
            {values(@failed_digest, second),
             [
               deployment([first <> "@" <> @digest]),
               deployment([second <> "@" <> @failed_digest])
             ], nil},
            # By its digest alone, whichever repository runs it.
            {values(@failed_digest, nil),
             [deployment([first <> "@" <> @digest]), deployment(["other@" <> @failed_digest])],
             nil},
            {values(@failed_digest, second), [deployment([first <> "@" <> @digest])], false}
          ] do
        mock_runs([
          {"helm", history([{4, "deployed"}, {5, "failed"}, {6, "pending-upgrade"}])},
          {"helm", values(@digest, first)},
          {"helm", manifest(nil)},
          {"helm", values(@pending_digest, third)},
          {"helm", failed},
          {"kubectl", {Jason.encode!(%{"items" => deployments}, pretty: true), 0}}
        ])

        assert Install.installed(opts) == {:ok, pending_at_6(applied)}

        assert drain() ==
                 Enum.map(helm_reads(home, 4) ++ [pending_values(home, 6)], &{:helm, &1}) ++
                   [{:helm, pending_values(home, 5)}, {:kubectl, deployments_read(home)}]
      end
    end

    # The pending image running, or no Deployment, says it without the revisions between, of which
    # one may be unreadable. It may have changed OpenBao's key, though.
    test "says whether a pending revision is applied without the revisions between, when its image runs or no Deployment is there",
         %{opts: opts, home: home} do
      for {deployments, applied} <- [
            {[deployment(["registry-c.example.com/ehos@" <> @pending_digest])], true},
            {[deployment([@digest]), deployment([@pending_digest])], true},
            {[], false}
          ] do
        mock_runs([
          {"helm", history([{4, "deployed"}, {5, "failed"}, {6, "pending-upgrade"}])},
          {"helm", values(@digest)},
          {"helm", manifest(nil)},
          {"helm", values(@pending_digest)},
          {"helm", {"Error: timed out\n", 1}},
          {"kubectl", {Jason.encode!(%{"items" => deployments}, pretty: true), 0}}
        ])

        assert Install.installed(opts) == {:ok, pending_at_6(applied, :unread)}

        assert drain() ==
                 Enum.map(helm_reads(home, 4) ++ [pending_values(home, 6)], &{:helm, &1}) ++
                   [{:helm, pending_values(home, 5)}, {:kubectl, deployments_read(home)}]
      end
    end

    # A revision between that names no digest may run any image.
    test "cannot tell whether a pending revision is applied when a revision between names no digest or cannot be read",
         %{opts: opts, home: home} do
      for {last, seal} <- [
            {{"helm",
              {Jason.encode!(%{"image" => %{"repository" => "registry-b.example.com/ehos"}}), 0}},
             nil},
            {{"helm", {"Error: timed out\n", 1}}, :unread}
          ] do
        mock_runs([
          {"helm",
           history([{4, "deployed"}, {5, "failed"}, {6, "failed"}, {7, "pending-upgrade"}])},
          {"helm", values(@digest)},
          {"helm", manifest(nil)},
          {"helm", values(@pending_digest)},
          {"helm", values(@failed_digest)},
          last,
          {"kubectl", {Jason.encode!(%{"items" => [deployment([@digest])]}, pretty: true), 0}}
        ])

        assert Install.installed(opts) ==
                 {:ok,
                  %{
                    pending_upgrade(nil)
                    | mark: mark(7, "pending-upgrade"),
                      last: %{
                        revision: 7,
                        status: "pending-upgrade",
                        description: "pending-upgrade at 7",
                        applied: nil,
                        seal: seal,
                        ei: seal
                      }
                  }}

        assert drain() ==
                 Enum.map(helm_reads(home, 4) ++ [pending_values(home, 7)], &{:helm, &1}) ++
                   Enum.map([pending_values(home, 5), pending_values(home, 6)], &{:helm, &1}) ++
                   [{:kubectl, deployments_read(home)}]
      end
    end

    test "reads as many as 20 revisions between, and says a pending revision is not applied when none of their images runs",
         %{opts: opts, home: home} do
      between = Enum.to_list(5..24)

      mock_runs(
        [
          {"helm",
           history(
             [{4, "deployed"}] ++
               for(revision <- between, do: {revision, "failed"}) ++ [{25, "pending-upgrade"}]
           )},
          {"helm", values(@digest)},
          {"helm", manifest(nil)},
          {"helm", values(@pending_digest)}
        ] ++
          for(_revision <- between, do: {"helm", values(@failed_digest)}) ++
          [{"kubectl", {Jason.encode!(%{"items" => [deployment([@digest])]}, pretty: true), 0}}]
      )

      assert Install.installed(opts) ==
               {:ok,
                %{
                  pending_upgrade(false)
                  | mark: mark(25, "pending-upgrade"),
                    last: %{
                      revision: 25,
                      status: "pending-upgrade",
                      description: "pending-upgrade at 25",
                      applied: false,
                      seal: nil,
                      ei: nil
                    }
                }}

      assert drain() ==
               Enum.map(helm_reads(home, 4) ++ [pending_values(home, 25)], &{:helm, &1}) ++
                 for(revision <- between, do: {:helm, pending_values(home, revision)}) ++
                 [{:kubectl, deployments_read(home)}]
    end

    # Helm removed the revisions past its history's limit, or there are too many to read.
    test "cannot tell whether a pending revision is applied when the history does not list each revision between, or lists too many",
         %{opts: opts, home: home} do
      too_many = for revision <- 5..25, do: {revision, "failed"}

      for {between, pending} <- [{[{6, "failed"}], 7}, {too_many, 26}] do
        mock_runs([
          {"helm", history([{4, "deployed"}] ++ between ++ [{pending, "pending-upgrade"}])},
          {"helm", values(@digest)},
          {"helm", manifest(nil)},
          {"helm", values(@pending_digest)},
          {"kubectl", {Jason.encode!(%{"items" => [deployment([@digest])]}, pretty: true), 0}}
        ])

        assert Install.installed(opts) ==
                 {:ok,
                  %{
                    pending_upgrade(nil)
                    | mark: mark(pending, "pending-upgrade"),
                      last: %{
                        revision: pending,
                        status: "pending-upgrade",
                        description: "pending-upgrade at #{pending}",
                        applied: nil,
                        seal: :unread,
                        ei: :unread
                      }
                  }}

        assert drain() ==
                 Enum.map(helm_reads(home, 4) ++ [pending_values(home, pending)], &{:helm, &1}) ++
                   [{:kubectl, deployments_read(home)}]
      end
    end

    test "tells the images of EHOS by the repository of either revision, and an applied one by its digest alone",
         %{opts: opts, home: home} do
      mirror = "registry.example.com/ehos"

      for {deployed, pending, deployments, applied} <- [
            # Moved to another registry: the failed revision's image is in the deployed one's.
            {values(@digest, mirror), values(@pending_digest),
             [
               deployment([mirror <> "@" <> @digest]),
               deployment([mirror <> "@" <> @failed_digest])
             ], nil},
            {values(@digest, mirror), values(@pending_digest),
             [deployment([mirror <> "@" <> @digest])], false},
            {values(@digest, nil), values(@pending_digest, nil), [deployment([@pending_digest])],
             true},
            # No repository says which images are EHOS's, so one of a failed revision may run.
            {values(@digest, nil), values(@pending_digest, nil),
             [deployment([@digest]), deployment([@failed_digest])], nil}
          ] do
        mock_runs([
          {"helm", history([{4, "deployed"}, {5, "pending-upgrade"}])},
          {"helm", deployed},
          {"helm", manifest(nil)},
          {"helm", pending},
          {"kubectl", {Jason.encode!(%{"items" => deployments}, pretty: true), 0}}
        ])

        assert Install.installed(opts) == {:ok, pending_upgrade(applied)}

        assert drain() ==
                 Enum.map(helm_reads(home, 4) ++ [pending_values(home, 5)], &{:helm, &1}) ++
                   [{:kubectl, deployments_read(home)}]
      end
    end

    test "says a pending first install is applied when a Deployment names its image, and not when none is there",
         %{opts: opts, home: home} do
      for {status, deployments, applied} <- [
            {"pending-install", {[deployment([@pending_digest])], 0}, true},
            {"pending-install", {[], 0}, false},
            {"pending-install", {[deployment(["openbao:2"])], 0}, nil},
            {"pending-rollback", {[], 1}, nil}
          ] do
        {items, exit_status} = deployments

        mock_runs([
          {"helm", history([{1, status}])},
          {"helm", values(@pending_digest)},
          {"kubectl", {Jason.encode!(%{"items" => items}, pretty: true), exit_status}}
        ])

        assert Install.installed(opts) ==
                 {:ok,
                  %{
                    installed(:none)
                    | mark: mark(1, status),
                      last: %{
                        revision: 1,
                        status: status,
                        description: "#{status} at 1",
                        applied: applied,
                        seal: nil,
                        ei: nil
                      }
                  }}

        assert drain() == [
                 {:helm, hd(helm_reads(home, 1))},
                 {:helm, pending_values(home, 1)},
                 {:kubectl, deployments_read(home)}
               ]
      end
    end

    # A change of the settings alone. The way out is the revision that the cluster has: it neither
    # starts a role that was stopped nor leaves the pods of one.
    test "tells by the Deployment of the role ei if a change of it is applied that keeps the image",
         %{opts: opts, home: home} do
      role = &{Jason.encode!(%{"image" => %{"digest" => @digest}, "ei" => %{"enabled" => &1}}), 0}
      ehos = deployment([@digest], "ehos-governance")
      with_role = [ehos, deployment([@digest], "ehos-ei")]

      for {deployed, pending, answer, applied} <- [
            {true, false, {%{"items" => with_role}, 0}, false},
            {true, false, {%{"items" => [ehos]}, 0}, true},
            {true, false, {%{"items" => []}, 0}, true},
            {false, true, {%{"items" => with_role}, 0}, true},
            {false, true, {%{"items" => [ehos]}, 0}, false},
            {nil, true, {%{"items" => [ehos]}, 0}, false},
            {true, false, {"Unable to connect", 1}, nil}
          ] do
        {body, status} = answer

        mock_runs([
          {"helm", history([{4, "deployed"}, {5, "pending-upgrade"}])},
          {"helm", role.(deployed)},
          {"helm", manifest(nil)},
          {"helm", role.(pending)},
          {"kubectl", {Jason.encode!(body, pretty: true), status}}
        ])

        assert {{^deployed, ^pending, ^answer}, {:ok, %{last: %{applied: ^applied, ei: 5}}}} =
                 {{deployed, pending, answer}, Install.installed(opts)}

        assert drain() ==
                 Enum.map(helm_reads(home, 4) ++ [pending_values(home, 5)], &{:helm, &1}) ++
                   [{:kubectl, deployments_read(home)}]
      end
    end

    test "cannot tell whether a pending revision is applied when it names the deployed image and keeps the role ei, or cannot be read",
         %{opts: opts, home: home} do
      for {answers, read_deployments?, seal} <- [
            {[{"helm", values(@digest)}], false, nil},
            {[{"helm", {Jason.encode!(%{"installed" => @installed}), 0}}], false, nil},
            {[{"helm", {"Error: timed out\n", 1}}], false, :unread},
            {[{"helm", {:error, :timeout}}], false, :unread},
            {[{"helm", values(@pending_digest)}, {"kubectl", {"Unable to connect\n", 1}}], true,
             nil},
            {[{"helm", values(@pending_digest)}, {"kubectl", {"[]\n", 0}}], true, nil}
          ] do
        mock_runs(
          [
            {"helm", history([{4, "deployed"}, {5, "pending-upgrade"}])},
            {"helm", values(@digest)},
            {"helm", manifest(nil)}
          ] ++ answers
        )

        assert Install.installed(opts) == {:ok, pending_upgrade(nil, seal)}

        kubectl = if read_deployments?, do: [{:kubectl, deployments_read(home)}], else: []

        assert drain() ==
                 Enum.map(helm_reads(home, 4) ++ [pending_values(home, 5)], &{:helm, &1}) ++
                   kubectl
      end
    end

    # ehos-tools#1811: OpenBao's data may be under either key.
    test "names each revision since the deployed one that has another key of OpenBao", %{
      opts: opts
    } do
      own = &Jason.encode!(%{"secrets" => %{"seal" => &1}})
      given = %{"existingSecret" => "office-seal", "currentKeyId" => "1"}
      other = %{"existingSecret" => "office-seal", "currentKeyId" => "2"}
      chart = %{"existingSecret" => "ehos-openbao-seal", "currentKeyId" => "ehos-1"}

      for {running, failed, pending, seal} <- [
            {given, given, given, nil},
            {%{}, chart, chart, nil},
            {given, given, other, [6]},
            {given, other, given, [5]},
            {given, other, other, [6]},
            {given, given, %{}, [6]},
            # OpenBao may have started with the key of either.
            {given, other, chart, [6, 5]}
          ] do
        mock_runs([
          {"helm", history([{4, "deployed"}, {5, "failed"}, {6, "pending-upgrade"}])},
          {"helm", {own.(running), 0}},
          {"helm", manifest(nil)},
          {"helm", {own.(pending), 0}},
          {"helm", {own.(failed), 0}}
        ])

        seal = seal && %{revisions: seal, all_read?: true}

        assert {:ok, %{last: %{revision: 6, seal: ^seal}, failed_seal: nil}} =
                 Install.installed(opts)
      end

      mock_runs([
        {"helm", history([{4, "deployed"}, {5, "failed"}, {6, "pending-upgrade"}])},
        {"helm", {own.(given), 0}},
        {"helm", manifest(nil)},
        {"helm", {own.(other), 0}},
        {"helm", {"Error: timed out\n", 1}}
      ])

      assert {:ok, %{last: %{seal: %{revisions: [6], all_read?: false}}}} =
               Install.installed(opts)
    end

    # A rollback to the deployed revision gives the role back what that revision has.
    test "names the newest revision since the deployed one that turned the role ei on or off", %{
      opts: opts
    } do
      values = &{Jason.encode!(%{"installed" => @installed, "ei" => %{"enabled" => &1}}), 0}

      for {running, failed, pending, ei} <- [
            {true, true, true, nil},
            {true, true, false, 6},
            {false, false, true, 6},
            {true, false, true, 5},
            {true, false, false, 6}
          ] do
        mock_runs([
          {"helm", history([{4, "deployed"}, {5, "failed"}, {6, "pending-upgrade"}])},
          {"helm", values.(running)},
          {"helm", manifest(nil)},
          {"helm", values.(pending)},
          {"helm", values.(failed)}
        ])

        assert {{^running, ^failed, ^pending}, {:ok, %{last: %{revision: 6, ei: ^ei}}}} =
                 {{running, failed, pending}, Install.installed(opts)}
      end

      # The one between cannot be read.
      for {pending, ei} <- [{true, :unread}, {false, 6}] do
        mock_runs([
          {"helm", history([{4, "deployed"}, {5, "failed"}, {6, "pending-upgrade"}])},
          {"helm", values.(true)},
          {"helm", manifest(nil)},
          {"helm", values.(pending)},
          {"helm", {"Error: timed out\n", 1}}
        ])

        assert {^pending, {:ok, %{last: %{ei: ^ei}}}} = {pending, Install.installed(opts)}
      end
    end

    test "names no other key of OpenBao for a first install, but one that failed before it had",
         %{
           opts: opts
         } do
      own = &{Jason.encode!(%{"secrets" => %{"seal" => %{"existingSecret" => &1}}}), 0}

      mock_runs([
        {"helm", history([{1, "pending-install"}])},
        {"helm", own.("office-seal")}
      ])

      assert {:ok, %{running: :none, last: %{seal: nil}}} = Install.installed(opts)

      mock_runs([
        {"helm", history([{1, "failed"}, {2, "pending-upgrade"}])},
        {"helm", own.("office-seal")},
        {"helm", own.("first-seal")}
      ])

      assert {:ok, %{running: :none, last: %{seal: %{revisions: [1], all_read?: true}}}} =
               Install.installed(opts)
    end

    # What `helm uninstall --keep-history` leaves: OpenBao's data can still need the keys.
    test "names what an uninstalled release's last revision set for its keys", %{
      opts: opts,
      home: home
    } do
      set = %{
        "ei" => %{
          "cursorKey" => %{"existingSecret" => "office-cursors"},
          "pseudonymKey" => %{"existingSecret" => "office-pseudonyms"}
        },
        "governance" => %{"secondFactorKey" => %{"existingSecret" => "office-key"}},
        "secrets" => %{"seal" => %{"existingSecret" => "office-seal"}}
      }

      chart = %{
        "ei" => %{"pseudonymKey" => %{"existingSecret" => "ehos-ei-pseudonym-key"}},
        "governance" => %{
          "secondFactorKey" => %{"existingSecret" => "ehos-governance-second-factor-key"},
          "signingKeys" => %{"existingSecret" => "ehos-governance-signing-keys"},
          "secretKeyBase" => %{"existingSecret" => "ehos-governance-secret-key-base"}
        },
        "secrets" => %{
          "seal" => %{"existingSecret" => "ehos-openbao-seal", "currentKeyId" => "ehos-1"}
        }
      }

      names = [
        "ei.cursorKey.existingSecret=office-cursors",
        "ei.pseudonymKey.existingSecret=office-pseudonyms",
        "governance.secondFactorKey.existingSecret=office-key",
        "secrets.seal.existingSecret=office-seal"
      ]

      for {values, removed} <- [
            {set, %{revision: 3, names: names}},
            {chart, nil},
            {%{}, nil}
          ] do
        mock_helm([
          history([{2, "superseded"}, {3, "uninstalled"}]),
          {Jason.encode!(values), 0}
        ])

        assert {:ok, %{running: :none, removed: ^removed}} = Install.installed(opts)

        assert drain() ==
                 Enum.map([hd(helm_reads(home, 3)), pending_values(home, 3)], &{:helm, &1})
      end

      mock_helm([history([{3, "uninstalled"}]), {"Error: timed out\n", 1}])
      assert {:error, message} = Install.installed(opts)
      assert to_string(message) =~ "timed out"
    end

    # ehos-tools#1850
    test "is an error, not none, when Helm does not answer in time", %{opts: opts} do
      for answers <- [
            [{:error, :timeout}],
            [history([{4, "deployed"}]), {:error, :timeout}],
            [
              history([{4, "deployed"}, {5, "failed"}]),
              values(@digest),
              manifest(nil),
              {:error, :timeout}
            ]
          ] do
        mock_helm(answers)

        assert Install.installed(opts) ==
                 {:error, @no_answer <> "\nIs the tunnel open? `ehosctl server tunnel` opens it."}
      end
    end

    test "does not say if four-eyes runs when Helm does not give the manifest in time",
         %{opts: opts} do
      mock_helm([history([{4, "deployed"}]), values(@digest), {:error, :timeout}])
      assert {:ok, %{revision: 4, four_eyes_runs: nil}} = Install.installed(opts)
    end

    test "is none where EHOS is not installed, or where no revision was ever deployed", %{
      opts: opts
    } do
      mock_helm([{"Error: release: not found\n", 1}])
      assert Install.installed(opts) == {:ok, installed(:none)}

      mock_helm([history([{1, "failed"}]), {"null\n", 0}])

      assert Install.installed(opts) ==
               {:ok,
                %{
                  installed(:none)
                  | mark: mark(1, "failed"),
                    last: %{revision: 1, status: "failed", description: "failed at 1"}
                }}
    end

    test "is unknown where the deployed revision recorded nothing, with the image's digest and host it runs",
         %{opts: opts} do
      for {output, digest, host} <- [
            {"null\n", nil, nil},
            {~s({"image":{"digest":"#{@digest}"},"governance":{"host":"#{@host}"}}\n), @digest,
             @host},
            {~s({"installed":{"version":1},"image":"x","governance":{"host":"no host!"}}), nil,
             nil},
            {~s({"image":{"digest":"sha256:short"}}), nil, nil}
          ] do
        mock_helm([history([{1, "deployed"}]), {output, 0}, manifest(nil)])

        assert Install.installed(opts) ==
                 {:ok, %{installed(:unknown) | digest: digest, host: host}}
      end
    end

    # eh-os D-113: the limits server/1 wrote, for `ehosctl upgrade` to keep; anything the chart
    # would not take is left to its default.
    test "reads the sign-in limits the deployed revision was given", %{opts: opts} do
      for {sign_in, expected} <- [
            {%{"absolute" => "30d", "idle" => "14d"}, %{"absolute" => "30d", "idle" => "14d"}},
            {%{"absolute" => "30d"}, %{"absolute" => "30d"}},
            {%{"absolute" => "30m", "idle" => 3600, "other" => "1h"}, nil},
            {"30d", nil}
          ] do
        mock_helm([
          history([{1, "deployed"}]),
          {Jason.encode!(%{"installed" => @installed, "governance" => %{"signIn" => sign_in}}),
           0},
          manifest(nil)
        ])

        assert Install.installed(opts) == {:ok, %{installed(@installed) | sign_in: expected}}
      end
    end

    # eh-os D-155: a list of names alone, which the next install keeps.
    test "reads the domains the deployed revision allows", %{opts: opts} do
      for {allowed, expected} <- [
            {["client.example", "client.co.uk"], ["client.example", "client.co.uk"]},
            {[], nil},
            {["client.example", 1], nil},
            {"client.example", nil}
          ] do
        mock_helm([
          history([{1, "deployed"}]),
          {Jason.encode!(%{
             "installed" => @installed,
             "environments" => %{"domains" => %{"allowed" => allowed}}
           }), 0},
          manifest(nil)
        ])

        assert Install.installed(opts) ==
                 {:ok, %{installed(@installed) | allowed_domains: expected}}
      end
    end

    # eh-os D-55: the prefixes besides EHOS's own, which the next install keeps.
    test "reads the image prefixes the deployed revision allows besides EHOS's own", %{opts: opts} do
      for {allowed, expected} <- [
            {["ghcr.io/empoweredhouse/", "ghcr.io/demo-org/"], ["ghcr.io/demo-org/"]},
            {["ghcr.io/empoweredhouse/"], nil},
            {["ghcr.io/empoweredhouse/", 1], nil},
            {"ghcr.io/demo-org/", nil},
            {nil, nil}
          ] do
        mock_helm([
          history([{1, "deployed"}]),
          {Jason.encode!(%{
             "installed" => @installed,
             "environments" => %{"allowedImagePrefixes" => allowed}
           }), 0},
          manifest(nil)
        ])

        assert Install.installed(opts) ==
                 {:ok, %{installed(@installed) | allowed_image_prefixes: expected}}
      end
    end

    # eh-os D-105: as the chart reads it, so a value set by hand with `helm --set` is kept too.
    test "reads whether the deployed revision's promotions need a second person", %{opts: opts} do
      for {promotion, expected} <- [
            {%{"fourEyes" => false}, false},
            {%{"fourEyes" => "false"}, false},
            {%{"fourEyes" => true}, true},
            {%{"fourEyes" => "no"}, true},
            {%{}, nil},
            {"false", nil}
          ] do
        mock_helm([
          history([{1, "deployed"}]),
          {Jason.encode!(%{
             "installed" => @installed,
             "governance" => %{"promotion" => promotion}
           }), 0},
          manifest(nil)
        ])

        assert Install.installed(opts) == {:ok, %{installed(@installed) | four_eyes: expected}}
      end
    end

    # eh-os D-36: the server server/1 wrote, for `ehosctl upgrade` to keep, never its password;
    # anything server/1 would not have written is none.
    test "reads the SMTP server the deployed revision was given", %{opts: opts} do
      smtp = %{"host" => "smtp.example.com", "port" => 587, "username" => "ehos"}

      for {mail, expected} <- [
            {%{
               "from" => "e@example.com",
               "smtp" => Map.put(smtp, "password", %{"secretName" => "ehos-smtp"})
             }, %{"from" => "e@example.com", "smtp" => smtp}},
            {%{
               "from" => "e@example.com",
               "smtp" => %{"host" => "h", "port" => 25, "username" => ""}
             }, %{"from" => "e@example.com", "smtp" => %{"host" => "h", "port" => 25}}},
            {%{"from" => "", "smtp" => %{"host" => "", "port" => 587}}, nil},
            {"mail", nil},
            # Set by hand with the chart's default port, which `helm get values` does not show.
            {%{"from" => "e@example.com", "smtp" => %{"host" => "h"}},
             %{"from" => "e@example.com", "smtp" => %{"host" => "h", "port" => 587}}},
            # Not what server/1 writes: said, never read as no mail.
            {%{"from" => "e@example.com", "smtp" => %{"host" => "h", "port" => "587"}},
             :unreadable},
            {%{"from" => "EHOS <e@example.com>", "smtp" => %{"host" => "h"}}, :unreadable},
            {%{"from" => "e@example.com", "smtp" => %{"host" => "h", "tls" => false}},
             :unreadable},
            {%{
               "from" => "e@example.com",
               "smtp" => %{
                 "host" => "h",
                 "username" => "u",
                 "password" => %{"secretName" => "mine"}
               }
             }, :unreadable},
            {%{"from" => "e@x\nBcc: y@z.com", "smtp" => %{"host" => "h", "port" => 587}},
             :unreadable}
          ] do
        mock_helm([
          history([{1, "deployed"}]),
          {Jason.encode!(%{"installed" => @installed, "governance" => %{"mail" => mail}}), 0},
          manifest(nil)
        ])

        assert Install.installed(opts) == {:ok, %{installed(@installed) | mail: expected}}
      end
    end

    # eh-os D-222: the client id server/1 wrote, for `ehosctl upgrade` to keep; never its secret.
    test "reads the GitHub App's client id the deployed revision was given", %{opts: opts} do
      for {github, expected} <- [
            {%{"app" => %{"clientId" => "Iv23liAbC"}}, "Iv23liAbC"},
            {%{"app" => %{"clientId" => ""}}, nil},
            {%{"app" => %{}}, nil},
            {"github", nil},
            # Not what server/1 writes: said, never read as no app.
            {%{"app" => %{"clientId" => "Iv23 \n liAbC"}}, :unreadable},
            {%{"app" => %{"clientId" => 12_345}}, :unreadable}
          ] do
        mock_helm([
          history([{1, "deployed"}]),
          {Jason.encode!(%{"installed" => @installed, "governance" => %{"github" => github}}), 0},
          manifest(nil)
        ])

        assert Install.installed(opts) == {:ok, %{installed(@installed) | github_app: expected}}
      end
    end

    # eh-os D-237: the owner server/1 wrote, for `ehosctl upgrade` to keep. The chart refuses
    # any other value, so no revision that deployed holds one.
    test "reads the organization that owns the GitHub App the deployed revision was given", %{
      opts: opts
    } do
      for {app, expected} <- [
            {%{"clientId" => "Iv23liAbC", "owner" => "Client-Org"}, "Client-Org"},
            {%{"clientId" => "Iv23liAbC", "owner" => ""}, nil},
            {%{"clientId" => "Iv23liAbC"}, nil},
            {%{"clientId" => "Iv23liAbC", "owner" => 1234}, nil}
          ] do
        mock_helm([
          history([{1, "deployed"}]),
          {Jason.encode!(%{
             "installed" => @installed,
             "governance" => %{"github" => %{"app" => app}}
           }), 0},
          manifest(nil)
        ])

        assert Install.installed(opts) ==
                 {:ok,
                  %{installed(@installed) | github_app: "Iv23liAbC", github_app_owner: expected}}
      end
    end

    # eh-os D-257: the Secret an installation names for the key of second factors, for the next
    # install to keep: without it, the chart makes a new key and refuses every code from an app.
    test "reads the Secret the deployed revision was given for the key of second factors", %{
      opts: opts
    } do
      for {given, expected} <- [
            {%{"existingSecret" => "ehos-second-factor-key-restored"},
             "ehos-second-factor-key-restored"},
            {%{"existingSecret" => ""}, nil},
            {%{"existingSecret" => 1234}, "1234"},
            {%{"existingSecret" => 0}, nil},
            {%{"existingSecret" => false}, nil},
            {%{"existingSecret" => true}, "true"},
            {%{"existingSecret" => 1.5}, "1.5"},
            # Helm stores a number as a 64-bit float: this one may have been another.
            {%{"existingSecret" => 12_345_678_901_234_567_890}, :unreadable},
            {%{"existingSecret" => 1.0e30}, :unreadable},
            {%{"existingSecret" => ["office-key"]}, :unreadable},
            {%{}, nil},
            {nil, nil}
          ] do
        mock_helm([
          history([{1, "deployed"}]),
          {Jason.encode!(%{
             "installed" => @installed,
             "governance" => %{"secondFactorKey" => given}
           }), 0},
          manifest(nil)
        ])

        assert Install.installed(opts) ==
                 {:ok, %{installed(@installed) | second_factor_key_secret: expected}}
      end
    end

    test "reads whether the deployed revision runs the role ei, and the Secrets it was given for its keys",
         %{opts: opts} do
      for {given, expected} <- [
            {%{
               "enabled" => true,
               "pseudonymKey" => %{"existingSecret" => "office-pseudonym-key"},
               "cursorKey" => %{"existingSecret" => 1234}
             },
             %{
               ei: true,
               own_secrets: %{
                 "ei.pseudonymKey.existingSecret" => "office-pseudonym-key",
                 "ei.cursorKey.existingSecret" => "1234"
               }
             }},
            {%{
               "enabled" => false,
               "pseudonymKey" => %{"existingSecret" => ""},
               "cursorKey" => %{}
             }, %{ei: false}},
            {%{"enabled" => "true"}, %{}},
            {%{}, %{}},
            {nil, %{}}
          ] do
        mock_helm([
          history([{1, "deployed"}]),
          {Jason.encode!(%{"installed" => @installed, "ei" => given}), 0},
          manifest(nil)
        ])

        assert Install.installed(opts) == {:ok, Map.merge(installed(@installed), expected)}
      end
    end

    # ehos-tools#1804: without them, the chart makes other keys, and gives OpenBao the id `ehos-1`.
    test "reads the installation's own Secrets and the ids of OpenBao's keys", %{opts: opts} do
      for {given, expected} <- [
            {%{
               "secrets" => %{
                 "seal" => %{
                   "existingSecret" => "office-seal",
                   "currentKeyId" => 2,
                   "previousKeyId" => "ehos-1"
                 }
               },
               "governance" => %{
                 "signingKeys" => %{"existingSecret" => "office-signing"},
                 "secretKeyBase" => %{"existingSecret" => "office-sessions"}
               },
               "mcp" => %{"requestState" => %{"existingSecret" => "office-mcp"}},
               "telemetry" => %{"store" => %{"existingSecret" => "office-logs"}}
             }, @own_secrets},
            {%{
               "secrets" => %{
                 "seal" => %{
                   "existingSecret" => "",
                   "currentKeyId" => 0,
                   "previousKeyId" => 1.0e30
                 }
               },
               "telemetry" => nil
             },
             %{
               "secrets.seal.currentKeyId" => "0",
               "secrets.seal.previousKeyId" => :unreadable
             }},
            {%{"secrets" => %{"seal" => %{"currentKeyId" => false}}},
             %{"secrets.seal.currentKeyId" => "false"}}
          ] do
        mock_helm([
          history([{1, "deployed"}]),
          {Jason.encode!(Map.put(given, "installed", @installed)), 0},
          manifest(nil)
        ])

        assert Install.installed(opts) ==
                 {:ok, %{installed(@installed) | own_secrets: expected}}
      end
    end

    # ehos-tools#1812: dropped, EHOS would start on the new, empty database its chart makes.
    test "reads the values that give EHOS a database or a database's Secret of its own", %{
      opts: opts
    } do
      off = "governance.database.cloudnativepg.enabled"

      for {given, expected} <- [
            {%{
               "cloudnativepg" => %{"enabled" => false},
               "secretName" => "office-db",
               "runtimeSecretName" => "office-db-runtime",
               "caSecretName" => "office-db-ca"
             },
             [
               off,
               "governance.database.secretName",
               "governance.database.runtimeSecretName",
               "governance.database.caSecretName"
             ]},
            {%{"cloudnativepg" => %{"runtimeRoleSecret" => "office-role"}},
             ["governance.database.cloudnativepg.runtimeRoleSecret"]},
            {%{"secretName" => 1.0e30}, ["governance.database.secretName"]},
            {%{"cloudnativepg" => %{"enabled" => 0}}, [off]},
            {%{"cloudnativepg" => %{"enabled" => ""}}, [off]},
            {%{"cloudnativepg" => %{"enabled" => nil}}, [off]},
            # The chart reads this text as on.
            {%{"cloudnativepg" => %{"enabled" => "false"}}, []},
            {%{"cloudnativepg" => %{"enabled" => true, "runtimeRoleSecret" => ""}}, []},
            {%{"cloudnativepg" => %{"instances" => 2}, "secretName" => "", "poolSize" => 20}, []},
            {%{}, []},
            {nil, []}
          ] do
        mock_helm([
          history([{1, "deployed"}]),
          {Jason.encode!(%{"installed" => @installed, "governance" => %{"database" => given}}),
           0},
          manifest(nil)
        ])

        assert Install.installed(opts) ==
                 {:ok, %{installed(@installed) | own_database: expected}}
      end
    end

    # ehos-tools#1805: the settings are the deployed revision's, so these are lost.
    test "warns of the names of Secrets that a later revision that failed set", %{
      opts: opts,
      home: home
    } do
      failed = %{
        "governance" => %{
          "secondFactorKey" => %{"existingSecret" => "office-key"},
          "signingKeys" => %{"existingSecret" => "office-signing"}
        },
        "secrets" => %{"seal" => %{"currentKeyId" => "no id\e[2J"}},
        "ei" => %{"pseudonymKey" => %{"existingSecret" => "office-pseudonyms"}}
      }

      mock_helm([
        history([{4, "deployed"}, {5, "failed"}]),
        {Jason.encode!(%{
           "installed" => @installed,
           "governance" => %{"signingKeys" => %{"existingSecret" => "office-signing"}}
         }), 0},
        manifest(nil),
        {Jason.encode!(failed), 0}
      ])

      assert {:ok, installed} = Install.installed(opts)

      assert installed.warnings == [
               {"A change to EHOS, revision 5 of Helm, did not succeed. ehosctl does not " <>
                  "keep what it set: ei.pseudonymKey.existingSecret=office-pseudonyms, " <>
                  "governance.secondFactorKey.existingSecret=office-key, " <>
                  "secrets.seal.currentKeyId, with a value not shown.",
                "ehosctl takes its settings from the last revision that Helm deployed. If EHOS " <>
                  "must use what that change set, set it again with Helm after this " <>
                  "command."}
             ]

      assert installed.failed_seal == 5

      assert for({:helm, args} <- drain(), do: args) ==
               helm_reads(home, 4) ++ [pending_values(home, 5)]
    end

    # An install of ehosctl's own that failed after it has the running names alone.
    test "warns of a name that an earlier one of the failed revisions set", %{opts: opts} do
      mock_helm([
        history([{4, "deployed"}, {5, "failed"}, {6, "failed"}]),
        {Jason.encode!(%{"installed" => @installed}), 0},
        manifest(nil),
        {Jason.encode!(%{
           "governance" => %{"signingKeys" => %{"existingSecret" => "office-signing"}}
         }), 0},
        {Jason.encode!(%{"installed" => @installed}), 0}
      ])

      assert {:ok, %{failed_seal: nil, warnings: [{head, _explanation}]}} =
               Install.installed(opts)

      assert head ==
               "A change to EHOS, revision 5 of Helm, did not succeed. ehosctl does not " <>
                 "keep what it set: governance.signingKeys.existingSecret=office-signing."
    end

    test "reads a change that a failed rollback left superseded", %{opts: opts} do
      mock_helm([
        history([{4, "deployed"}, {5, "superseded"}, {6, "failed"}]),
        {Jason.encode!(%{"installed" => @installed}), 0},
        manifest(nil),
        {Jason.encode!(%{"secrets" => %{"seal" => %{"currentKeyId" => "ehos-2"}}}), 0},
        {Jason.encode!(%{"installed" => @installed}), 0}
      ])

      assert {:ok, %{failed_seal: 5}} = Install.installed(opts)
    end

    test "takes the chart's own seal for the one that runs with none given", %{opts: opts} do
      seal = %{"existingSecret" => "ehos-openbao-seal", "currentKeyId" => "ehos-1"}

      mock_helm([
        history([{4, "deployed"}, {5, "failed"}]),
        {Jason.encode!(%{"installed" => @installed}), 0},
        manifest(nil),
        {Jason.encode!(%{"secrets" => %{"seal" => seal}}), 0}
      ])

      assert {:ok, %{failed_seal: nil, warnings: []}} = Install.installed(opts)
    end

    # OpenBao then used the chart's own Secret or id, or lost its previous key.
    test "reads a failed revision that left out OpenBao's Secret or an id as a change", %{
      opts: opts
    } do
      given = %{
        "existingSecret" => "office-seal",
        "currentKeyId" => "2",
        "previousKeyId" => "1"
      }

      for left_out <- Map.keys(given) do
        mock_helm([
          history([{4, "deployed"}, {5, "failed"}]),
          {Jason.encode!(%{"installed" => @installed, "secrets" => %{"seal" => given}}), 0},
          manifest(nil),
          {Jason.encode!(%{"secrets" => %{"seal" => Map.delete(given, left_out)}}), 0}
        ])

        assert {^left_out, {:ok, %{failed_seal: 5, warnings: []}}} =
                 {left_out, Install.installed(opts)}
      end
    end

    # Helm can have applied a change that failed, so the deployed revision does not say if the role
    # runs, through which production data leaves the installation.
    test "names the last later revision that turned the role ei on or off", %{opts: opts} do
      on = %{"enabled" => true}
      off = %{"enabled" => false}

      for {deployed, later, revision} <- [
            {on, [off], 5},
            {off, [on], 5},
            # With none given, the chart does not run the role.
            {on, [nil], 5},
            {nil, [on], 5},
            {on, [off, on], 5},
            {on, [off, nil], 6},
            {on, [on], nil},
            {nil, [off], nil}
          ] do
        values = &{Jason.encode!(%{"installed" => @installed, "ei" => &1}), 0}

        mock_helm(
          [
            history([{4, "deployed"} | later |> Enum.with_index(5) |> Enum.map(&failed_at/1)]),
            values.(deployed),
            manifest(nil)
          ] ++ Enum.map(later, values)
        )

        assert {{^deployed, ^later}, {:ok, %{failed_ei: ^revision, failed_seal: nil}}} =
                 {{deployed, later}, Install.installed(opts)}
      end
    end

    # Its migrations can have run, and an older EHOS can fail on the database then. A revision that
    # a person made with Helm can say no version.
    test "gives the newest EHOS of the later revisions", %{opts: opts} do
      for {later, newest} <- [
            {["0.52.0", "0.51.0"], "0.52.0"},
            {["0.9.0", "0.10.0"], "0.10.0"},
            {["0.51.0", nil], "0.51.0"},
            {["newest"], nil}
          ] do
        values = &{Jason.encode!(%{"installed" => %{@installed | "version" => &1}}), 0}

        mock_helm(
          [
            history([{4, "deployed"} | later |> Enum.with_index(5) |> Enum.map(&failed_at/1)]),
            values.("0.51.0"),
            manifest(nil)
          ] ++ Enum.map(later, values)
        )

        assert {^later, {:ok, %{failed_version: ^newest}}} = {later, Install.installed(opts)}
      end
    end

    test "names a first install that failed with the role ei", %{opts: opts} do
      mock_helm([
        history([{1, "failed"}]),
        {Jason.encode!(%{"installed" => @installed, "ei" => %{"enabled" => true}}), 0}
      ])

      assert {:ok, %{running: :none, ei: nil, failed_ei: 1}} = Install.installed(opts)
    end

    # Helm keeps 10 revisions by default, and one that is not read may have changed OpenBao's key.
    test "tells the later revisions that it did not read", %{opts: opts} do
      same = {Jason.encode!(%{"installed" => @installed}), 0}

      explanation =
        "Helm no longer has each of them, or there are too many to read. If a person changed " <>
          "the key of OpenBao in one, and that change did not succeed, OpenBao can use another " <>
          "key than ehosctl gives it. Finish that change with Helm first. If one of them was a " <>
          "change with --ei or --no-ei, give that flag to `ehosctl install`."

      for {listed, unchecked, said} <- [
            {6..6, [5], "revision 5 of Helm"},
            {8..9, [5, 6, 7], "3 revisions of Helm, from 5 to 7"},
            {5..26, [5, 6], "2 revisions of Helm, from 5 to 6"}
          ] do
        read = min(Enum.count(listed), 20)

        mock_helm(
          [history([{4, "deployed"} | Enum.map(listed, &{&1, "failed"})]), same, manifest(nil)] ++
            List.duplicate(same, read)
        )

        assert {:ok, %{failed_seal: nil, unchecked: ^unchecked, warnings: warnings}} =
                 Install.installed(opts)

        assert warnings == [{"ehosctl did not check #{said}.", explanation}]
      end
    end

    # It may have changed OpenBao's key: an install over it could keep OpenBao from its data.
    test "says why it could not read a later revision that failed", %{opts: opts} do
      mock_helm([
        history([{4, "deployed"}, {5, "failed"}]),
        {Jason.encode!(%{"installed" => @installed}), 0},
        manifest(nil),
        {"Error: release: not found", 1}
      ])

      assert {:error, message} = Install.installed(opts)
      assert to_string(message) =~ "release: not found"
    end

    test "takes only hosts, senders and users an SMTP server and a header take" do
      for host <- ["smtp.example.com", "mail", "smtp-1.eu.example.org"],
          do: assert(Install.mail_host?(host), host)

      for host <- [
            "a..b",
            "-a.b",
            "a-.b",
            "x_y.com",
            "a b",
            "",
            String.duplicate("a", 64) <> ".com"
          ],
          do: refute(Install.mail_host?(host), host)

      for address <- ["ehos@example.com", "o'brien@x.io", "a.b+c@d-e.f.com"],
          do: assert(Install.mail_address?(address), address)

      rlo = <<0xE2, 0x80, 0xAE>>

      for address <- [
            <<0xFF>> <> "@b.co",
            "a" <> <<0xC2, 0x85>> <> "@b.co",
            "a" <> rlo <> "@b.co",
            "a@b",
            "a b@c.de",
            "<a>@b.co",
            "a,b@c.de",
            "a@b@c.de",
            ".ehos@x.com",
            "ehos.@x.com",
            "a..b@x.com",
            "a\r\nBcc: x@y.com",
            String.duplicate("a", 65) <> "@b.co"
          ],
          do: refute(Install.mail_address?(address), inspect(address))

      assert Install.mail_username?("ehos@example.com")
      refute Install.mail_username?("u" <> <<0xE2, 0x80, 0x8B>>)
      refute Install.mail_username?("a b")
    end

    test "says why it could not read the release", %{opts: opts, home: home} do
      mock_helm([{"Error: Kubernetes cluster unreachable\n", 1}])

      assert Install.installed(opts) ==
               {:error,
                failed(
                  "helm",
                  "Error: Kubernetes cluster unreachable\n",
                  "\nIs the tunnel open? `ehosctl server tunnel` opens it."
                )}

      mock_helm([{"not json", 0}])

      assert Install.installed(opts) ==
               {:error,
                "`helm history` gave something other than the release's revisions:\nnot json"}

      mock_helm([{~s([{"revision":1}]), 0}])

      assert Install.installed(opts) ==
               {:error,
                ~s|`helm history` gave a revision without its number or status:\n[{"revision":1}]|}

      mock_helm([history([{1, "deployed"}]), {"[1]", 0}])

      assert Install.installed(opts) ==
               {:error, "`helm get values` gave something other than the release's values"}

      mock_helm([history([{1, "deployed"}]), {"Error: timeout\n", 1}])

      assert Install.installed(opts) ==
               {:error,
                failed(
                  "helm",
                  "Error: timeout\n",
                  "\nIs the tunnel open? `ehosctl server tunnel` opens it."
                )}

      kubeconfig = Path.join([home, "other", "kubeconfig"])

      assert Install.installed(
               Keyword.merge(opts, name: "other", server_command: "ehosctl server")
             ) ==
               {:error,
                "#{kubeconfig} is missing. Open the tunnel first: `ehosctl server tunnel`"}

      assert Install.installed(
               Keyword.merge(opts,
                 name: "other",
                 server_command: "ehosctl server",
                 name_option: "--installation",
                 name_in_commands: true
               )
             ) ==
               {:error,
                "#{kubeconfig} is missing. Open the tunnel first: " <>
                  "`ehosctl server tunnel --installation other`"}
    end
  end

  # ehos-tools#197: EHOS's release command (eh-os D-35), as an operator ran it with kubectl.
  describe "databases outside the installation" do
    setup %{tmp_dir: tmp_dir} do
      home = Path.join(tmp_dir, "ehos")
      File.mkdir_p!(Path.join(home, "acme"))
      File.write!(Path.join([home, "acme", "kubeconfig"]), "{}")

      opts = [
        server_command: "ehosctl server",
        name_option: "--name",
        runner: CommandRunnerMock,
        home: home,
        name: "acme",
        token: @token,
        username: "octocat"
      ]

      %{opts: opts, home: home}
    end

    # T-29: the chart's fields alone, each of its type; an entry whose Secret the installer did
    # not make is left out, with a sentence for the caller to say.
    test "installed/1 reads them back with the chart's fields alone, and says what it leaves out",
         %{opts: opts} do
      theirs = %{@external_entry | "name" => "other", "managingRoleSecret" => "other-admin"}

      for {under_development, expected} <- [
            {true, true},
            {"true", true},
            {false, false},
            {"yes", false},
            {%{"a" => 1}, false},
            {nil, nil}
          ] do
        mock_helm([
          history([{1, "deployed"}]),
          {Jason.encode!(%{
             "installed" => @installed,
             "dataResources" => %{
               "external" => [@external_entry, theirs],
               "externalUnderDevelopment" => under_development
             }
           }), 0},
          manifest(nil)
        ])

        assert Install.installed(opts) ==
                 {:ok,
                  %{
                    installed(@installed)
                    | external_databases: [@external_entry],
                      external_under_development: expected,
                      warnings: [
                        {"The install leaves out the database outside the installation other.",
                         "It keeps its managing role in the Secret other-admin, and the " <>
                           "installer keeps only ehos-external-other. Add the database again to " <>
                           "give it that Secret."}
                      ]
                  }}
      end
    end

    test "write_external_secret/4 makes the Secret from a file only this user reads, removed after",
         %{opts: opts, home: home} do
      test = self()

      stub(CommandRunnerMock, :run, fn "kubectl", args ->
        send(test, {:kubectl, args})

        case step(args) do
          ["get", "secret", "ehos-external-ledger" | _] ->
            {~s|Error from server (NotFound): secrets "ehos-external-ledger" not found\n|, 1}

          [
            "create",
            "-f",
            path,
            "--request-timeout=10s",
            "-o",
            "jsonpath={.metadata.resourceVersion}"
          ] ->
            send(test, {:file, Jason.decode!(File.read!(path)), File.stat!(path).mode})
            {"Warning: a line first\n42", 0}
        end
      end)

      assert Install.write_external_secret(opts, "ledger", "ehos_manager", "s3cret") ==
               {:ok, {:created, "42"}}

      cluster = [
        "--kubeconfig",
        Path.join([home, "acme", "kubeconfig"]),
        "--context",
        "ehos-acme"
      ]

      assert [
               {:kubectl, get},
               {:kubectl, create},
               {:file, written, mode}
             ] = drain()

      assert get ==
               cluster ++
                 [
                   "get",
                   "secret",
                   "ehos-external-ledger",
                   "-n",
                   "ehos-data",
                   "-o",
                   "json",
                   "--request-timeout=10s"
                 ]

      assert [
               _kubeconfig,
               _,
               _context,
               _,
               "create",
               "-f",
               path,
               "--request-timeout=10s",
               "-o",
               _version
             ] = create

      assert written == ExternalDatabases.secret("ledger", "ehos_manager", "s3cret")
      assert Bitwise.band(mode, 0o777) == 0o600
      refute File.exists?(path)
      refute Enum.any?(get ++ create, &(&1 =~ "s3cret" or &1 =~ Base.encode64("s3cret")))
    end

    test "write_external_secret/4 replaces its own Secret at the version it read", %{opts: opts} do
      test = self()

      held =
        put_in(
          ExternalDatabases.secret("ledger", "old", "old"),
          ["metadata", "resourceVersion"],
          "41"
        )

      stub(CommandRunnerMock, :run, fn "kubectl", args ->
        case step(args) do
          # kubectl prints the Secret indented, over many lines.
          ["get", "secret" | _] ->
            {"Warning: a line first\n" <> Jason.encode!(held, pretty: true), 0}

          ["replace", "-f", path | _version] ->
            send(test, {:replaced, Jason.decode!(File.read!(path))})
            # jsonpath ends no line, so a warning after it can follow on the same line.
            {"43Warning: a line after\n", 0}
        end
      end)

      assert Install.write_external_secret(opts, "ledger", "ehos_manager", "s3cret") ==
               {:ok, {:replaced, "43"}}

      assert_received {:replaced, replaced}
      assert replaced == ExternalDatabases.secret("ledger", "ehos_manager", "s3cret", "41")
    end

    # A command reads it before the platform's long steps, and writes it after: at what it read.
    test "write_external_secret/5 writes over what external_secret_held/2 read, not what is there now",
         %{opts: opts} do
      test = self()
      held = ExternalDatabases.secret("ledger", "old", "old", "41")

      stub(CommandRunnerMock, :run, fn "kubectl", args ->
        case step(args) do
          ["get", "secret" | _] ->
            {Jason.encode!(held), 0}

          ["create", "-f", _path | _version] ->
            {"Error from server (AlreadyExists): secrets exists\n", 1}

          ["replace", "-f", path | _version] ->
            send(test, {:replaced, Jason.decode!(File.read!(path))})
            {"42\n", 0}
        end
      end)

      assert Install.external_secret_held(opts, "ledger") == {:ok, Map.delete(held, "data")}

      # Read when none was there: one made since is refused.
      assert {:error, _made_since} =
               Install.write_external_secret(opts, "ledger", "ehos_manager", "s3cret", nil)

      refute_received {:replaced, _replaced}

      # Read at version 41: the replace names it, and Kubernetes refuses one changed since.
      assert Install.write_external_secret(opts, "ledger", "ehos_manager", "s3cret", held) ==
               {:ok, {:replaced, "42"}}

      assert_received {:replaced, replaced}
      assert replaced == ExternalDatabases.secret("ledger", "ehos_manager", "s3cret", "41")
    end

    test "external_secret_held/2 refuses a Secret of that name it did not make", %{opts: opts} do
      theirs =
        put_in(ExternalDatabases.secret("ledger", "u", "p", "41"), ["metadata", "labels"], %{})

      stub(CommandRunnerMock, :run, fn "kubectl", _args -> {Jason.encode!(theirs), 0} end)

      assert {:error, refusal} = Install.external_secret_held(opts, "ledger")

      assert refusal =~
               "The Secret ehos-data/ehos-external-ledger is there, and the installer did not make it for ledger"
    end

    # ehos-tools T-58: the delete names the uid and version read before the install, so a Secret
    # another command wrote since is kept.
    test "delete_external_secret/3 deletes its own Secret at the version read, and keeps another",
         %{opts: opts} do
      test = self()

      ours =
        put_in(ExternalDatabases.secret("ledger", "old", "old", "41"), ["metadata", "uid"], "u-1")

      theirs = put_in(ours, ["metadata", "labels"], %{})

      for {printed, expected} <- [
            {{~s|{"kind": "Secret", "data": {"password": "b2xk"}}\n|, 0}, {:ok, :deleted}},
            {{~s|Error from server (Conflict): Operation cannot be fulfilled on secrets "ehos-external-ledger": Precondition failed\n|,
              1}, {:ok, {:kept, "it changed since ehosctl read it"}}},
            {{~s|Error from server (NotFound): secrets "ehos-external-ledger" not found\n|, 1},
             {:ok, :absent}},
            # Cut off after the server answered: part of the Secret was printed, and is not said.
            {{~s|{"kind": "Secret", "data": {"password": "b2xk"\nerror: unexpected EOF\n|, 1},
             {:error, EhosPlatform.Failure.exited("kubectl", 1, "error: unexpected EOF")}},
            {{"Unable to connect to the server: net/http: request canceled\n", 1},
             {:error,
              EhosPlatform.Failure.exited(
                "kubectl",
                1,
                "Unable to connect to the server: net/http: request canceled"
              )}}
          ] do
        expect(CommandRunnerMock, :run, fn "kubectl", args ->
          path = value_of(args, "-f")

          send(
            test,
            {:deleted, step(args) -- ["-f", path], path |> File.read!() |> Jason.decode!()}
          )

          printed
        end)

        assert Install.delete_external_secret(opts, "ledger", ours) == expected

        assert_received {:deleted,
                         [
                           "delete",
                           "--request-timeout=10s",
                           "--raw",
                           "/api/v1/namespaces/ehos-data/secrets/ehos-external-ledger"
                         ],
                         %{
                           "apiVersion" => "v1",
                           "kind" => "DeleteOptions",
                           "preconditions" => %{"uid" => "u-1", "resourceVersion" => "41"}
                         }}
      end

      # Another's, or none, is not deleted: kubectl is not run.
      assert Install.delete_external_secret(opts, "ledger", theirs) ==
               {:ok, {:kept, "it does not have the label app.kubernetes.io/managed-by: ehosctl"}}

      assert Install.delete_external_secret(opts, "ledger", nil) == {:ok, :absent}
    end

    # ehos-tools T-58: a run that lost the Lease after the install deletes nothing.
    test "delete_external_secret/3 deletes nothing once the Lease is lost", %{opts: opts} do
      ours =
        put_in(ExternalDatabases.secret("ledger", "old", "old", "41"), ["metadata", "uid"], "u-1")

      held = fn -> {:error, "Another install took the Lease."} end

      assert Install.delete_external_secret(Keyword.put(opts, :held, held), "ledger", ours) ==
               {:error,
                "Another install took the Lease. The Secret ehos-data/ehos-external-ledger " <>
                  "was not deleted."}
    end

    test "external_secret/2 reads the Secret without its data, or none", %{opts: opts} do
      ours = ExternalDatabases.secret("ledger", "old", "old", "41")

      for {printed, expected} <- [
            {{Jason.encode!(ours), 0}, {:ok, Map.delete(ours, "data")}},
            {{~s|Error from server (NotFound): secrets "ehos-external-ledger" not found\n|, 1},
             {:ok, nil}}
          ] do
        expect(CommandRunnerMock, :run, fn "kubectl", args ->
          assert [
                   "get",
                   "secret",
                   "ehos-external-ledger",
                   "-n",
                   "ehos-data",
                   "-o",
                   "json",
                   "--request-timeout=10s"
                 ] ==
                   step(args)

          printed
        end)

        assert Install.external_secret(opts, "ledger") == expected
      end
    end

    test "write_external_secret/4 refuses a Secret of that name it did not make, and writes nothing",
         %{opts: opts} do
      ours = ExternalDatabases.secret("ledger", "old", "old", "41")

      for {held, why} <- [
            {put_in(ours, ["metadata", "ownerReferences"], [
               %{"kind" => "Cluster", "name" => "shared"}
             ]), "it belongs to the Cluster shared"},
            {put_in(ours, ["metadata", "labels"], %{}),
             "it does not have the label app.kubernetes.io/managed-by: ehosctl"},
            {put_in(ours, ["metadata", "annotations"], %{
               "ehos.empowered.house/external-database" => "other"
             }),
             "its annotation ehos.empowered.house/external-database does not name the " <>
               "database ledger"}
          ] do
        expect(CommandRunnerMock, :run, fn "kubectl", args ->
          assert ["get", "secret" | _] = step(args)
          {Jason.encode!(held), 0}
        end)

        assert Install.write_external_secret(opts, "ledger", "ehos_manager", "s3cret") ==
                 {:error,
                  "The Secret ehos-data/ehos-external-ledger is there, and the installer did " <>
                    "not make it for ledger: #{why}. Nothing was written. Remove that Secret " <>
                    "if nothing uses it, or give the database another name"}
      end
    end

    test "write_external_secret/4 says a failing kubectl without the password or its base64",
         %{opts: opts} do
      stub(CommandRunnerMock, :run, fn "kubectl", args ->
        case step(args) do
          ["get", "secret" | _] ->
            {~s|Error from server (NotFound): secrets "ehos-external-ledger" not found\n|, 1}

          ["create", "-f", _path | _version] ->
            {"error: s3cret is " <> Base.encode64("s3cret") <> " here\n", 1}
        end
      end)

      assert Install.write_external_secret(opts, "ledger", "ehos_manager", "s3cret") ==
               {:error, failed("kubectl", "error: [the password] is [the password] here\n")}
    end

    # T-29: the chart's own refusals come before anything is written.
    test "render_running/1 renders the running chart with its values and the list over them", %{
      opts: opts
    } do
      chart = "oci://ghcr.io/empoweredhouse/charts/ehos@sha256:" <> String.duplicate("c", 64)
      installed = %{@installed | "chart" => chart}
      values = %{"installed" => installed, "governance" => %{"host" => @host}}
      test = self()

      stub_runs(fn
        "helm", ["history" | _] ->
          history([{1, "deployed"}])

        "helm", ["get", "values" | _] ->
          {Jason.encode!(values), 0}

        "helm", ["pull", ^chart, "--destination", destination | _] = args ->
          send(test, {:helm, args})
          File.write!(Path.join(destination, "ehos-0.30.0.tgz"), "chart")
          {"Pulled\n", 0}

        "helm", ["template" | _] = args ->
          [path, external] = for {"-f", file} <- Enum.zip(args, tl(args)), do: file
          send(test, {:helm, args})
          send(test, {:values, Jason.decode!(File.read!(path)), path})
          send(test, {:values, Jason.decode!(File.read!(external)), external})
          {"---\nkind: ConfigMap\n", 0}
      end)

      assert Install.render_running(
               opts ++ [external_databases: [@external_entry], external_under_development: true]
             ) == {:ok, "---\nkind: ConfigMap\n"}

      assert [
               {:helm, ["pull" | _]},
               {:helm, template},
               {:values, ^values, path},
               {:values, external, external_path}
             ] = drain()

      assert external == %{
               "dataResources" => %{
                 "external" => [@external_entry],
                 "externalUnderDevelopment" => true
               }
             }

      refute File.exists?(path)
      refute File.exists?(external_path)

      assert pin_random({"helm", template}) ==
               {"helm",
                [
                  "template",
                  "ehos",
                  tmp("ehos-cluster", "chart/ehos-0.30.0.tgz"),
                  "--namespace",
                  "ehos-system",
                  "-f",
                  tmp("ehos-values", "secret.json"),
                  "-f",
                  tmp("ehos-external", "secret.json")
                ]}
    end

    test "render_running/1 refuses a recorded chart from another repository, and pulls nothing",
         %{opts: opts} do
      chart = "oci://elsewhere.example/charts/ehos@sha256:" <> String.duplicate("c", 64)
      values = %{"installed" => %{@installed | "chart" => chart}}
      test = self()

      stub_runs(fn
        "helm", ["history" | _] ->
          history([{1, "deployed"}])

        "helm", ["get", "values" | _] ->
          {Jason.encode!(values), 0}

        program, args ->
          send(test, {program, args})
          {"", 0}
      end)

      assert Install.render_running(opts) ==
               {:error,
                "The chart #{chart} is not in EHOS's repository, " <>
                  "oci://ghcr.io/empoweredhouse/charts/ehos. The installer takes a release's " <>
                  "chart only from that repository. Install a release of EHOS, whose chart is in that repository"}

      assert drain() == []
    end

    test "render_running/1 says so when nothing runs, or what runs recorded no release", %{
      opts: opts
    } do
      mock_helm([{"Error: release: not found\n", 1}])

      assert Install.render_running(opts) ==
               {:error, "No EHOS runs on the server: nothing was rendered"}

      mock_helm([history([{1, "deployed"}]), {"null\n", 0}])

      assert Install.render_running(opts) ==
               {:error,
                "The EHOS that runs recorded no chart of a release, so its chart cannot be " <>
                  "rendered. Install a release of EHOS first"}
    end
  end

  describe "invite/1" do
    setup %{tmp_dir: tmp_dir} do
      home = Path.join(tmp_dir, "ehos")
      File.mkdir_p!(Path.join(home, "acme"))
      File.write!(Path.join([home, "acme", "kubeconfig"]), "{}")

      opts = [
        server_command: "ehosctl server",
        name_option: "--name",
        runner: CommandRunnerMock,
        home: home,
        name: "acme",
        email: "ada@example.com",
        server_command: "ehosctl server"
      ]

      %{opts: opts, home: home}
    end

    test "runs EHOS's release command in the governance container, through the installation's " <>
           "kubeconfig and context, and returns the link it printed",
         %{opts: opts, home: home} do
      mock_kubectl_exec(
        {"12:00:01.123 [info] Some log line before\n" <>
           "Invited ada@example.com. This link signs them in once, within 15 minutes:\n" <>
           @link <>
           "\nNobody was administrator yet: ada@example.com is ehos.administrator now.\n", 0}
      )

      assert Install.invite(opts) ==
               {:ok,
                %{
                  invited:
                    "Invited ada@example.com. This link signs them in once, within 15 minutes:",
                  link: @link,
                  administrator:
                    "Nobody was administrator yet: ada@example.com is ehos.administrator now.",
                  interrupted: nil
                }}

      assert_received {:kubectl, args, timeout}
      assert timeout == :timer.minutes(2)

      assert args == [
               "--kubeconfig",
               Path.join([home, "acme", "kubeconfig"]),
               "--context",
               "ehos-acme",
               "--namespace",
               "ehos-system",
               "exec",
               "deployment/ehos-governance",
               "--container",
               "governance",
               "--",
               "bin/ehos",
               "eval",
               ~S|Ehos.Release.invite("ada@example.com")|
             ]
    end

    test "returns no administrator's line once someone is administrator, a joined person's " <>
           "included",
         %{opts: opts} do
      mock_kubectl_exec(
        {"Invited ada@example.com. This link signs them in once, within 15 minutes:\r\n" <>
           @link <> "\r\n", 0}
      )

      assert Install.invite(opts) ==
               {:ok,
                %{
                  invited:
                    "Invited ada@example.com. This link signs them in once, within 15 minutes:",
                  link: @link,
                  administrator: nil,
                  interrupted: nil
                }}
    end

    # An address EHOS takes may hold a quote, a backslash, `#{`, a parenthesis or a `#`: each
    # would end the string, interpolate or comment out the rest if it were pasted into the code.
    test "evaluates to that one call with that very address, whatever the address holds", %{
      opts: opts
    } do
      for email <- [
            ~S|a")<>throw(:injected)<>("@example.com|,
            ~S|a\")<>throw(:injected)<>(\"@example.com|,
            ~S|#{throw(:injected)}@example.com|,
            ~S|\#{throw(:injected)}@example.com|,
            ~S|a"<>throw(:injected)#@example.com|,
            ~S|a'<>throw(:injected)<>'@example.com|,
            ~S|"""@example.com|,
            ~S|a\@example.com|,
            "-o@example.com",
            "ådå@exämple.com"
          ] do
        mock_kubectl_exec(
          {"Invited x. This link signs them in once, within 15 minutes:\n#{@link}", 0}
        )

        assert Install.invite(Keyword.put(opts, :email, email)) ==
                 {:ok,
                  %{
                    invited: "Invited x. This link signs them in once, within 15 minutes:",
                    link: @link,
                    administrator: nil,
                    interrupted: nil
                  }}

        assert_received {:kubectl, args, _timeout}
        expression = List.last(args)

        assert expression |> Code.string_to_quoted!() |> without_meta() ==
                 {{:., [], [{:__aliases__, [], [:Ehos, :Release]}, :invite]}, [], [email]}

        # Evaluated against a stand-in for EHOS's module (test/support/ehos_release.ex): a
        # `throw/1` that got out of the string would end this test here.
        assert Code.eval_string(expression) == {:ok, []}
        assert_received {:invited, ^email}
      end
    end

    test "finds the link past a log line, and when kubectl failed after EHOS printed it", %{
      opts: opts
    } do
      mock_kubectl_exec(
        {"Invited ada@example.com. This link signs them in once, within 15 minutes:\n" <>
           "12:00:01.123 [info] a log line from stderr\n" <> @link <> "\n", 0}
      )

      assert Install.invite(opts) ==
               {:ok,
                %{
                  invited:
                    "Invited ada@example.com. This link signs them in once, within 15 minutes:",
                  link: @link,
                  administrator: nil,
                  interrupted: nil
                }}

      mock_kubectl_exec(
        {"Invited ada@example.com. This link signs them in once, within 15 minutes:\n" <>
           @link <> "\nerror: lost connection to pod\n", 1}
      )

      assert Install.invite(opts) ==
               {:ok,
                %{
                  invited:
                    "Invited ada@example.com. This link signs them in once, within 15 minutes:",
                  link: @link,
                  administrator: nil,
                  interrupted:
                    {"kubectl failed with exit status 1 after EHOS printed the link.",
                     "What EHOS said after the link may be missing. If nobody was the " <>
                       "administrator of the platform, this person is now."}
                }}
    end

    # ehos-tools#543, as for server/1.
    test "refuses a missing :email by its name", %{opts: opts} do
      assert_raise KeyError, "key :email not found", fn ->
        Install.invite(Keyword.delete(opts, :email))
      end
    end

    test "refuses before kubectl runs an address EHOS would refuse, or one that acts on the " <>
           "terminal",
         %{opts: opts} do
      for {email, refusal} <- [
            {"", :form},
            {"ada", :form},
            {"@example.com", :form},
            {"ada@", :form},
            {"ada@b@example.com", :form},
            {"ada @example.com", :printable},
            {"ada@example.com,alan@example.com", :form},
            {"ada@example.com;alan@example.com", :form},
            {"ada@example.com\nalan@example.com", :printable},
            {"ada" <> <<0xA0::utf8>> <> "@example.com", :printable},
            {"ada@example.com" <> <<0xA0::utf8>>, :printable},
            {"ada@example" <> <<0x3000::utf8>> <> ".com", :printable},
            {"ada\0@example.com", :printable},
            {"ada" <> <<0xAD::utf8>> <> "@example.com", :printable},
            {"ada\e[2J@example.com", :printable},
            {"ada" <> <<0x202E::utf8>> <> "@example.com", :printable},
            {"ada" <> <<0xFF>> <> "@example.com", :printable},
            {String.duplicate("a", 150) <> "@example.com", :long}
          ] do
        # No kubectl answer is expected: Mox fails the test if it is run.
        assert Install.invite(Keyword.put(opts, :email, email)) ==
                 {:error, not_taken(email, refusal)},
               email
      end
    end

    test "takes no link whose token was cut short or that carries more", %{opts: opts} do
      for link <- [
            String.slice(@link, 0..-5//1),
            @link <> "#fragment",
            @link <> "?a=b",
            String.replace(@link, "https", "ftp")
          ] do
        mock_kubectl_exec(
          {"Invited ada@example.com. This link signs them in once:\n#{link}\n" <>
             "error: lost connection to pod\n", 1}
        )

        assert Install.invite(opts) ==
                 {:error,
                  failed(
                    "kubectl",
                    "Invited ada@example.com. This link signs them in once:\n" <>
                      hidden(link) <> "\nerror: lost connection to pod\n",
                    "\nIs the tunnel open? `ehosctl server tunnel` opens it."
                  )}
      end
    end

    test "hides a sign-in link in what a failed kubectl printed", %{opts: opts} do
      mock_kubectl_exec(
        {"Invited ada@example.com. This link signs them in once:\n" <>
           "https://ehos.example.org/people/log-in/SFMyNTY.secret\u001B[2J\n" <>
           "error: lost connection to pod\n", 1}
      )

      assert Install.invite(opts) ==
               {:error,
                failed(
                  "kubectl",
                  "Invited ada@example.com. This link signs them in once:\n" <>
                    "https://ehos.example.org/people/log-in/[hidden]\nerror: lost connection to pod\n",
                  "\nIs the tunnel open? `ehosctl server tunnel` opens it."
                )}
    end

    test "says why EHOS did not invite, from the first line of what it raised", %{opts: opts} do
      mock_kubectl_exec(
        {~S|** (ArgumentError) cannot invite "ada@example.com": they are disabled; re-enable | <>
           "them in the console\n    (ehos 0.6.0) lib/ehos/release.ex:153: " <>
           "Ehos.Release.print_invitation/1\n", 1}
      )

      assert Install.invite(opts) ==
               {:error,
                "EHOS did not invite ada@example.com: (ArgumentError) cannot invite " <>
                  ~S|"ada@example.com": they are disabled; re-enable them in the console|}
    end

    test "says to open the tunnel when kubectl could not reach the cluster, or did not finish", %{
      opts: opts
    } do
      mock_kubectl_exec({"The connection to the server 127.0.0.1:16443 was refused\n", 1})

      assert Install.invite(opts) ==
               {:error,
                failed(
                  "kubectl",
                  "The connection to the server 127.0.0.1:16443 was refused\n",
                  "\nIs the tunnel open? `ehosctl server tunnel` opens it."
                )}

      mock_kubectl_exec({:error, :timeout})

      assert Install.invite(opts) ==
               {:error,
                "kubectl did not finish within 2 minutes, and no link reached ehosctl. EHOS may " <>
                  "still have invited them, and made them administrator if nobody was: run it " <>
                  "again for a link.\nIs the tunnel open? `ehosctl server tunnel` opens it."}

      mock_kubectl_exec({:error, :not_found})

      assert Install.invite(opts) ==
               {:error,
                "`kubectl` is not installed, or not at the version EHOS pins: `ehosctl doctor` " <>
                  "says what is missing (`mix ehos.doctor` in eh-os)"}
    end

    test "passes on what EHOS printed when it holds no link in the form this version knows", %{
      opts: opts
    } do
      for output <- [
            "Invited ada@example.com. This link signs them in once, within 15 minutes:\n" <>
              "javascript:alert(1)\n",
            "Invited ada@example.com. This link signs them in once:\n" <>
              "https://ehos.example.org/people/log-in/\n",
            "Invited ada@example.com. This link signs them in once:\n" <>
              "https://ehos.example.org/people/log-in/abc\e[2J\n",
            "Something else entirely\n"
          ] do
        mock_kubectl_exec({output, 0})

        assert Install.invite(opts) ==
                 {:error,
                  "EHOS ran the invitation of ada@example.com but printed no sign-in link in " <>
                    "the form this version knows. What it printed is below; a link in it is a " <>
                    "password, for that person alone:\n" <> output}
      end
    end

    test "says to open the tunnel when there is no kubeconfig, and refuses a name that is not one",
         %{opts: opts, home: home} do
      assert Install.invite(Keyword.put(opts, :name, "other")) ==
               {:error,
                "#{Path.join([home, "other", "kubeconfig"])} is missing. Open the tunnel first: " <>
                  "`ehosctl server tunnel`"}

      assert Install.invite(Keyword.put(opts, :name, "Not A Name")) ==
               {:error,
                "The installation's name is 2 to 16 lowercase letters, digits and hyphens"}
    end

    test "names the installation in the tunnel it says to open, when asked to", %{
      opts: opts,
      home: home
    } do
      opts =
        Keyword.merge(opts, name: "other", name_option: "--installation", name_in_commands: true)

      assert Install.invite(opts) ==
               {:error,
                "#{Path.join([home, "other", "kubeconfig"])} is missing. Open the tunnel first: " <>
                  "`ehosctl server tunnel --installation other`"}
    end
  end

  # Stubs every program with what a fresh cluster answers, letting `override` answer first (nil to
  # fall through), and returns a function listing the calls made, in order, each directory
  # TmpDir made pinned as `tmp/2` names it. `override` is a function of the program and its
  # arguments, or a list of `{{program, step}, answer}`: the answer to each call of `program`, a
  # step's `:kubectl` or `:helm` too, whose arguments, after the ones that point kubectl at the
  # cluster and with TmpDir's directories pinned, begin with `step`.
  defp record_calls(override \\ fn _program, _args -> nil end)

  defp record_calls(answers) when is_list(answers),
    do: record_calls(&answered(answers, &1, &2))

  defp record_calls(override) when is_function(override, 2) do
    {:ok, agent} = Agent.start_link(fn -> [] end)

    stub_runs(fn program, args ->
      Agent.update(agent, &[{program, args} | &1])

      case override.(program, args) do
        nil -> answer(program, args)
        result -> result
      end
    end)

    fn -> agent |> Agent.get(& &1) |> Enum.reverse() |> Enum.map(&pin_random/1) end
  end

  # Every program answered by `answer`, each call with the limit it must have.
  defp stub_runs(answer) do
    stub(CommandRunnerMock, :run, fn program, args ->
      assert {program, args, limit(program, args)} == {program, args, nil}
      answer.(program, args)
    end)

    stub(CommandRunnerMock, :run_bounded, fn program, args, timeout ->
      assert {program, args, limit(program, args)} == {program, args, timeout}
      answer.(program, args)
    end)
  end

  # ehos-tools#1850: a read of the cluster through Helm has a minute, a pull 5 minutes, and a change
  # has none, since Helm killed in the middle of one leaves the release pending.
  defp limit("helm", [read | _]) when read in ["history", "list", "get"], do: 60_000
  defp limit("helm", ["pull" | _]), do: 300_000
  defp limit(_program, _args), do: nil

  defp answered(answers, program, args) do
    {_program, pinned} = pin_random({program, args})

    Enum.find_value(answers, fn {{answering, step}, answer} ->
      if to_string(answering) == program and List.starts_with?(step(pinned), step),
        do: answer_with(answer)
    end)
  end

  # An answer, or a function that gives it when the call is made, nil to leave the call to the
  # default answers.
  defp answer_with(answer) when is_function(answer, 0), do: answer.()
  defp answer_with(answer), do: answer

  defp answer("kubectl", args) do
    case step(args) do
      # The pull credential ehos-system holds, past a warning.
      ["get", "secret", "ehos-pull-credential", "-n", "ehos-system", "--ignore-not-found" | _] ->
        held_secret(@held_credential)

      # OpenBao's key, the same before the chart and after it.
      [
        "get",
        "secret",
        "ehos-openbao-seal",
        "-n",
        "ehos-system",
        "--ignore-not-found",
        "--request-timeout=10s",
        "-o",
        "json"
      ] ->
        {Jason.encode!(@seal, pretty: true), 0}

      # The key of second factors, the same before the chart and after it.
      ["get", "secret", "ehos-governance-second-factor-key" | _] ->
        {Jason.encode!(@second_factor), 0}

      # The pseudonym key of the role ei, the same before the chart and after it.
      ["get", "secret", "ehos-ei-pseudonym-key" | _] ->
        {Jason.encode!(@pseudonym), 0}

      ["get", "secret", "ehos-local-ca" | _] ->
        {"Warning: a line first\n" <> Base.encode64(@ca_pem), 0}

      # As the API server answers for a Traefik confined to its namespaces.
      ["auth", "can-i" | _] ->
        {"no", 1}

      # No CloudNativePG cluster, and no pod of one.
      ["get", resource, "-n" | _] when resource in ["clusters.postgresql.cnpg.io", "pods"] ->
        {~s({"apiVersion":"v1","items":[],"kind":"List"}), 0}

      _other ->
        {"", 0}
    end
  end

  defp answer("helm", ["package" | _]),
    do: {"Successfully packaged chart and saved it to: /tmp/x/ehos-0.1.0.tgz\n", 0}

  # `helm pull` saves the chart where it is told.
  defp answer("helm", ["pull", _reference, "--destination", destination | _]) do
    File.write!(Path.join(destination, "ehos-0.5.0.tgz"), "chart")
    {"Pulled: ghcr.io/empoweredhouse/charts/ehos\n", 0}
  end

  # `helm pull --untar` unpacks the chart where it is told: Traefik's, with its CRDs and Hub's.
  defp answer("helm", ["pull", _reference, "--untar", "--untardir", dir | _]) do
    crds = Path.join(dir, "traefik/crds")
    File.mkdir_p!(crds)

    for name <- ["traefik.io_middlewares", "traefik.io_ingressroutes", "hub.traefik.io_apis"],
        do: File.write!(Path.join(crds, name <> ".yaml"), "kind: CustomResourceDefinition\n")

    {"Pulled: ghcr.io/traefik/helm/traefik\n", 0}
  end

  # Helm lists no release, as `--output json` says it: `[]`.
  defp answer("helm", ["list" | _]), do: {"[]", 0}

  # What the release of EHOS runs with, asked before the first install.
  defp answer("helm", ["get", "values", "ehos", "--namespace", "ehos-system", "--all" | _]),
    do: {"Error: release: not found\n", 1}

  defp answer(_program, _args), do: {"", 0}

  # A directory TmpDir makes ends in random characters, the one part of a call a test cannot
  # know: pinned to `<random>`, the rest of the call is compared whole.
  defp pin_random({program, args}) do
    random =
      Regex.compile!(
        "(" <>
          Regex.escape(Path.join(System.tmp_dir!(), "ehos-")) <>
          "[a-z-]+)\\." <>
          "[A-Za-z0-9_-]{16}\\.tmp(?=/|\\z)"
      )

    {program, Enum.map(args, &Regex.replace(random, &1, "\\1.<random>.tmp"))}
  end

  # The directory TmpDir makes with `prefix`, or a file in it, as `record_calls/1` pins it.
  defp tmp(prefix), do: Path.join(System.tmp_dir!(), prefix <> ".<random>.tmp")
  defp tmp(prefix, file), do: Path.join(tmp(prefix), file)

  # The calls `steps` are against a cluster: kubectl named it first, Helm last. A step that is
  # already a call, `{"helm", args}`, is one that names no cluster.
  defp on_cluster(steps, context, kubeconfig \\ nil) do
    kubeconfig_args = if kubeconfig, do: ["--kubeconfig", kubeconfig], else: []

    Enum.map(steps, fn
      {:kubectl, args} -> {"kubectl", kubeconfig_args ++ ["--context", context | args]}
      {:helm, args} -> {"helm", args ++ ["--kube-context", context | kubeconfig_args]}
      {program, args} when is_binary(program) -> {program, args}
    end)
  end

  # The calls `steps` are against the local cluster prerequisites/1 is given.
  defp local_calls(steps), do: on_cluster(steps, "k3d-ehos")

  # The calls `steps` are against the installation server/1 installs, through its kubeconfig.
  defp server_calls(dir, steps), do: on_cluster(steps, "ehos-trial", Path.join(dir, "kubeconfig"))

  # The shim's fields stay on a Certificate an Ingress owns; one the chart made has Helm's alone.
  defp mock_console_certificate(made_by, chart, fields \\ nil) do
    fields =
      fields ||
        if("Ingress" in String.split(made_by),
          do: @shim_fields,
          else: [%{"manager" => "helm", "operation" => "Apply"}]
        )

    record_calls(fn
      "kubectl", args ->
        case step(args) do
          [
            "get",
            "certificate",
            "ehos-governance-tls",
            "-n",
            "ehos-system",
            "--show-managed-fields" | _
          ] ->
            {"42 " <> Jason.encode!(fields), 0}

          ["get", "certificate", "ehos-governance-tls" | _] ->
            {"Warning: first\nehos-governance-tls=#{made_by}\n", 0}

          _other ->
            nil
        end

      "helm", ["template", "ehos" | _] ->
        {chart, 0}

      _program, _args ->
        nil
    end)
  end

  # eh-os D-117: EHOS installs its own Traefik; one k3s bundles would contend with it for the
  # ports 80 and 443.
  defp mock_bundled_traefik(crd, helmchart) do
    record_calls(fn
      "kubectl", args ->
        case step(args) do
          ["get", "crd", "helmcharts.helm.cattle.io" | _] ->
            {crd, 0}

          ["get", "helmchart", "traefik", "traefik-crd", "-n", "kube-system" | _] ->
            {helmchart, 0}

          _other ->
            nil
        end

      _program, _args ->
        nil
    end)
  end

  # eh-os#823: a server made before EHOS installed its own Traefik, switched. k3s's Traefik, its
  # HelmCharts and its CRDs, are installed until the server has been switched over SSH; the
  # first ask after finds the API server restarting, and they are gone after `gone_after` more.
  defp mock_server_with_bundled_traefik(
         dir,
         opts,
         ssh,
         gone_after,
         bundled \\ "traefik traefik-crd",
         crds_after \\ 0
       ) do
    File.write!(Path.join(dir, "server.tfvars.json"), "{}")
    File.write!(Path.join(dir, "installation.json"), ~s({"provider": "oci"}))
    Process.put(:switched, false)
    Process.put(:asked_after, 0)

    calls =
      record_calls(fn
        "ssh", args ->
          Process.put(:switched, true)
          ssh.(args)

        "kubectl", args ->
          switching_kubectl(step(args), gone_after, crds_after, bundled)

        _program, _args ->
          nil
      end)

    {opts
     |> Keyword.put(:passphrase, String.duplicate("p", 16))
     |> Keyword.put(:switch_traefik, true), calls}
  end

  defp switching_kubectl(
         ["get", "crd", "helmcharts.helm.cattle.io" | _],
         _gone,
         _crds,
         _bundled
       ),
       do: {"customresourcedefinition.apiextensions.k8s.io/helmcharts.helm.cattle.io", 0}

  defp switching_kubectl(
         ["get", "helmchart", "traefik", "traefik-crd" | _],
         gone_after,
         _crds,
         bundled
       ),
       do: bundled_until(gone_after, bundled)

  # The CRDs may outlast the HelmCharts, by `crds_after` asks.
  defp switching_kubectl(
         ["get", "crd", "--request-timeout=10s", "-o", "jsonpath=" <> _],
         gone_after,
         crds_after,
         _bundled
       ) do
    if Process.get(:asked_after, 0) > gone_after + crds_after,
      do: {"", 0},
      else: {"ingressroutes.traefik.io middlewares.traefik.io ", 0}
  end

  defp switching_kubectl(_other, _gone, _crds, _bundled), do: nil

  defp bundled_until(gone_after, bundled) do
    if Process.get(:switched) do
      asked = Process.get(:asked_after, 0) + 1
      Process.put(:asked_after, asked)

      cond do
        asked == 1 or Process.get(:refused_after_switch) ->
          {"The connection to the server 127.0.0.1:16443 was refused", 1}

        asked > gone_after ->
          {"", 0}

        true ->
          {bundled, 0}
      end
    else
      {"Warning: first\n" <> bundled, 0}
    end
  end

  # What prerequisites/1 says when Traefik's account may `what`.
  defp secrets_granted(what),
    do:
      "Traefik's service account system:serviceaccount:ehos-ingress:traefik may #{what}: some " <>
        "binding outside its release gives it Secrets, the keys that sign EHOS's credentials " <>
        "among them (eh-os D-117). Remove that binding"

  # Every prerequisite deployed at its pinned version with its values.
  defp mock_prerequisites_deployed, do: record_calls(&deployed/2)

  # Every prerequisite deployed at its pinned version, with the values `before` gives for it as
  # `helm get values` reports them: Helm prints `null` for none at all.
  defp mock_prerequisites_deployed_with(before) do
    record_calls(fn
      "helm", ["get", "values", release | _] -> helm_values(before.(prerequisite(release)))
      program, args -> deployed(program, args)
    end)
  end

  defp helm_values(values) when values == %{}, do: {"null\n", 0}
  defp helm_values(values), do: {Jason.encode!(values), 0}

  # A prerequisite's values as 0.28.0 installed them.
  defp before_limits(%{release: "traefik", values: values}), do: values

  defp before_limits(%{release: "cert-manager", values: values}) do
    values
    |> drop_in("resources", "limits")
    |> update_in(["cainjector"], &drop_in(&1, "resources", "limits"))
    |> update_in(["webhook"], &drop_in(&1, "resources", "limits"))
  end

  defp before_limits(%{values: values}), do: drop_in(values, "resources", "limits")

  # A prerequisite's values as an installation before ehos-tools#576 has them: Traefik's as below,
  # the others' without the requests, and without the image digests 0.13.0 did not set.
  defp before_requests(%{release: "traefik"} = traefik), do: before_digests(traefik)

  defp before_requests(prerequisite) do
    prerequisite
    |> before_digests()
    |> Map.delete("resources")
    |> drop_in("cainjector", "resources")
    |> drop_in("webhook", "resources")
  end

  # As 0.13.0 installed them: cert-manager's images by tag but its solver's, and trust-manager's.
  defp before_digests(%{release: release, values: values})
       when release in ["cert-manager", "trust-manager"] do
    values
    |> Map.delete("image")
    |> drop_in("cainjector", "image")
    |> drop_in("startupapicheck", "image")
    |> drop_in("webhook", "image")
  end

  # Traefik's, before EmpoweredHouse/eh-os#2438, with the 64Mi it requested and no memory limit.
  defp before_digests(%{release: "traefik", values: values}),
    do: Map.put(values, "resources", %{"requests" => %{"cpu" => "100m", "memory" => "64Mi"}})

  defp before_digests(%{values: values}), do: values

  # As before eh-os D-143 too: without the class as well.
  defp before_class(%{release: "traefik"} = traefik), do: before_requests(traefik)

  defp before_class(prerequisite) do
    prerequisite
    |> before_requests()
    |> Map.delete("priorityClassName")
    |> drop_in("global", "priorityClassName")
  end

  # `values` without `nested` under `key`, and without `key` once nothing else is under it.
  defp drop_in(values, key, nested) do
    kept = values |> Map.get(key, %{}) |> Map.delete(nested)
    if kept == %{}, do: Map.delete(values, key), else: Map.put(values, key, kept)
  end

  # The values each release was installed with whose name holds `part`.
  defp sets_matching(calls, part) do
    for {"helm", args} <- calls,
        ["upgrade", "--install", release | rest] <- [step(args)],
        into: %{} do
      set = for {"--set", value} <- Enum.zip(rest, tl(rest)), do: value
      {release, Enum.filter(set, &String.contains?(&1, part))}
    end
  end

  # The file provider's configuration Traefik's release was given, from its `--set` and
  # `--set-json` arguments, as Helm merges them.
  defp traefik_file_provider(calls) do
    [rest] =
      for {"helm", args} <- calls,
          ["upgrade", "--install", "traefik" | rest] <- [step(args)],
          do: rest

    prefix = "providers.file.content."

    rest
    |> Enum.zip(tl(rest))
    |> Enum.flat_map(fn
      {"--set", ^prefix <> set} -> [set |> String.split("=", parts: 2) |> List.to_tuple()]
      {"--set-json", ^prefix <> set} -> [set |> String.split("=", parts: 2) |> json_value()]
      _other -> []
    end)
    |> Enum.reduce(%{}, fn {path, value}, acc ->
      put_in(acc, path |> String.split(".") |> Enum.map(&Access.key(&1, %{})), value)
    end)
  end

  defp json_value([path, json]), do: {path, Jason.decode!(json)}

  defp uncapped_router(entry_point, rule, service),
    do: %{
      "entryPoints" => "{#{entry_point}}",
      "rule" => rule,
      "priority" => "100",
      "service" => service
    }

  defp tcp_router(entry_point, middleware, service),
    do: %{
      "entryPoints" => "{#{entry_point}}",
      "middlewares" => "{#{middleware}}",
      "rule" => "HostSNI(`*`)",
      "service" => service
    }

  defp loopback(address, nil), do: %{"loadBalancer" => %{"servers" => [%{"address" => address}]}}

  defp loopback(address, version),
    do: %{
      "loadBalancer" => %{
        "proxyProtocol" => %{"version" => "#{version}"},
        "servers" => [%{"address" => address}]
      }
    }

  # Traefik's release still holding its ClusterRole and ClusterRoleBinding, every prerequisite
  # deployed or none.
  defp mock_traefik_cluster_rights(installed?) do
    record_calls(fn
      "kubectl", args ->
        if match?(["get", "clusterrole,clusterrolebinding" | _], step(args)),
          do:
            {"clusterrole.rbac.authorization.k8s.io/traefik-ehos-ingress\n" <>
               "clusterrolebinding.rbac.authorization.k8s.io/traefik-ehos-ingress\n", 0}

      program, args when installed? ->
        deployed(program, args)

      _program, _args ->
        nil
    end)
  end

  # Helm's answers for a prerequisite deployed at its pinned version with the values it is
  # installed with; nil for any other call.
  defp deployed("helm", ["list", "--namespace", namespace, "--filter", "^" <> release | _]) do
    [prerequisite] =
      Enum.filter(
        Install.prerequisite_releases(),
        &(&1.namespace == namespace and "^#{&1.release}$" == "^" <> release)
      )

    {Jason.encode!([
       %{"chart" => "#{prerequisite.name}-#{prerequisite.version}", "status" => "deployed"}
     ]), 0}
  end

  defp deployed("helm", ["get", "values", release | _]),
    do: {Jason.encode!(prerequisite(release).values), 0}

  defp deployed(_program, _args), do: nil

  # Helm's answers, in the order they are asked: the history, then a revision's values.
  defp mock_helm(answers) do
    test_pid = self()

    for answer <- answers do
      expect(CommandRunnerMock, :run_bounded, fn "helm", args, 60_000 ->
        send(test_pid, {:helm, args})
        answer
      end)
    end
  end

  defp mock_runs(answers) do
    test_pid = self()

    for {program, answer} <- answers, do: expect_run(program, answer, test_pid)
  end

  defp expect_run("helm", answer, test_pid) do
    expect(CommandRunnerMock, :run_bounded, fn "helm", args, 60_000 ->
      send(test_pid, {:helm, args})
      answer
    end)
  end

  defp expect_run(program, answer, test_pid) do
    expect(CommandRunnerMock, :run, fn ^program, args ->
      send(test_pid, {String.to_existing_atom(program), args})
      answer
    end)
  end

  # A revision's values as server/1 writes them, with the image of EHOS it runs by `digest`.
  defp values(digest, repository \\ "ghcr.io/empoweredhouse/ehos") do
    image =
      if repository,
        do: %{"repository" => repository, "digest" => digest},
        else: %{"digest" => digest}

    {Jason.encode!(%{"installed" => @installed, "image" => image}), 0}
  end

  # What installed/1 reads with revision 4 deployed and 5 left pending-upgrade. No revision has
  # another role `ei`, so that is `:unread` exactly where the key of OpenBao is.
  defp pending_upgrade(applied, seal \\ nil),
    do: %{
      installed(@installed)
      | digest: @digest,
        revision: 4,
        last: %{
          revision: 5,
          status: "pending-upgrade",
          description: "pending-upgrade at 5",
          applied: applied,
          seal: seal,
          ei: seal
        },
        mark: mark(5, "pending-upgrade")
    }

  # What installed/1 reads with revision 4 deployed, 5 failed and 6 left pending-upgrade.
  defp pending_at_6(applied, seal \\ nil),
    do: %{
      pending_upgrade(nil)
      | mark: mark(6, "pending-upgrade"),
        last: %{
          revision: 6,
          status: "pending-upgrade",
          description: "pending-upgrade at 6",
          applied: applied,
          seal: seal,
          ei: seal
        }
    }

  # A Deployment of `ehos-system` as kubectl gives it, its pods running `images`, an image of
  # EHOS named by digest as the chart names it.
  defp failed_at({_values, revision}), do: {revision, "failed"}

  defp deployment(images, name \\ "d") do
    named =
      for image <- images,
          do:
            if(String.starts_with?(image, "sha256:"),
              do: "ghcr.io/empoweredhouse/ehos@" <> image,
              else: image
            )

    %{
      "metadata" => %{"name" => name},
      "spec" => %{
        "replicas" => 2,
        "template" => %{
          "spec" => %{
            "initContainers" => [%{"name" => "migrate", "image" => List.first(named)}],
            "containers" => Enum.map(named, &%{"name" => "c", "image" => &1})
          }
        }
      }
    }
  end

  defp pending_values(home, revision),
    do:
      ["get", "values", "ehos", "--namespace", "ehos-system", "--kube-context", "ehos-acme"] ++
        ["--kubeconfig", Path.join([home, "acme", "kubeconfig"])] ++
        ["--output", "json", "--revision", "#{revision}"]

  defp deployments_read(home),
    do: [
      "--kubeconfig",
      Path.join([home, "acme", "kubeconfig"]),
      "--context",
      "ehos-acme",
      "get",
      "deployments",
      "-n",
      "ehos-system",
      "--request-timeout=10s",
      "-o",
      "json"
    ]

  defp history(revisions) do
    listed =
      for listed <- revisions do
        {revision, status, updated} =
          with {revision, status} <- listed, do: {revision, status, "2026-10-12T12:40:00+00:00"}

        %{
          "revision" => revision,
          "updated" => updated,
          "status" => status,
          "chart" => "ehos-0.5.0",
          "app_version" => "0.5.0",
          "description" => "#{status} at #{revision}"
        }
      end

    {Jason.encode!(listed) <> "\n", 0}
  end

  # The revision's manifest, with the governance plane's four eyes as it renders it, or without.
  defp manifest(nil), do: {"---\nkind: Deployment\n", 0}

  # As the chart renders it: a Secret's data first, then the migrations' container, which gets
  # the server's value, then the server's.
  defp manifest(on) do
    {"""
     ---
     kind: Secret
     data:
       secret-key-base: c2VjcmV0
     ---
     kind: Deployment
     spec:
       template:
         spec:
           initContainers:
             - name: migrate
               env:
                 - name: EHOS_PROMOTION_FOUR_EYES
                   value: "#{on}"
           containers:
             - name: governance
               env:
                 - name: EHOS_PROMOTION_FOUR_EYES
                   value: "#{on}"
     """, 0}
  end

  # kubectl's answer to the release command, and the arguments it was run with, for the test.
  defp mock_kubectl_exec(answer) do
    test_pid = self()

    expect(CommandRunnerMock, :run_bounded, fn "kubectl", args, timeout ->
      send(test_pid, {:kubectl, args, timeout})
      answer
    end)
  end

  # The pull credential's Secret looked for in the cluster `pull_credential/1`'s test names.
  defp mock_pull_credential(answer) do
    expect(CommandRunnerMock, :run, fn "kubectl",
                                       [
                                         "--kubeconfig",
                                         "/k",
                                         "--context",
                                         "ehos-acme",
                                         "get",
                                         "secret",
                                         "ehos-pull-credential",
                                         "-n",
                                         "ehos-system",
                                         "-o",
                                         "name"
                                       ] ->
      answer
    end)
  end

  # What GHCR answers of each package it is asked to give without a token, and the packages asked.
  defp mock_registry(answer) do
    {:ok, asked} = Agent.start_link(fn -> [] end)

    stub(RegistryMock, :anonymous_pull, fn repository ->
      Agent.update(asked, &[repository | &1])
      answer.(repository)
    end)

    fn -> asked |> Agent.get(& &1) |> Enum.reverse() end
  end

  # A release's chart pulled with no registry configuration, before anything changes.
  defp chart_pull_step(chart),
    do: {"helm", ["pull", chart, "--destination", tmp("ehos-cluster", "chart")]}

  defp no_pull_credential,
    do: {~s|Error from server (NotFound): secrets "ehos-pull-credential" not found|, 1}

  defp without_pull_credential(report),
    do: %{report | secrets: Enum.reject(report.secrets, &(&1.kind == :pull_credential))}

  # The chart's values when the cluster holds no pull credential: none names one.
  defp anonymous_values(dir),
    do:
      chart_values(Path.join(dir, "ca.crt"), @host) ++
        ["--set-json", ~s(installation={"name":"trial"})]

  # What installed/1 reads where `running` runs and nothing else was given.
  defp installed(running),
    do: %{
      running: running,
      digest: nil,
      host: nil,
      sign_in: nil,
      four_eyes: nil,
      four_eyes_runs: nil,
      mail: nil,
      github_app: nil,
      github_app_owner: nil,
      second_factor_key_secret: nil,
      own_secrets: %{},
      ei: nil,
      own_database: [],
      allowed_domains: nil,
      allowed_image_prefixes: nil,
      external_databases: nil,
      external_under_development: nil,
      warnings: [],
      failed_seal: nil,
      failed_ei: nil,
      failed_version: nil,
      removed: nil,
      unchecked: [],
      revision: if(running != :none, do: 1),
      last: nil,
      mark: if(running != :none, do: mark(1, "deployed"))
    }

  # history/1's answer, each revision updated at `updated`.
  defp history_at(revisions, updated) do
    {output, 0} = history(revisions)
    {String.replace(output, "2026-10-12T12:40:00+00:00", updated), 0}
  end

  # The mark installed/1 and mark/1 read from history/1's revision.
  defp mark(revision, status),
    do: %{revision: revision, status: status, updated: "2026-10-12T12:40:00+00:00"}

  # What installed/1 asks Helm through the installation's kubeconfig and context: the history,
  # then the deployed `revision`'s values and manifest.
  defp helm_reads(home, revision) do
    cluster = [
      "--kube-context",
      "ehos-acme",
      "--kubeconfig",
      Path.join([home, "acme", "kubeconfig"])
    ]

    [
      ["history", "ehos", "--namespace", "ehos-system"] ++ cluster ++ ["--output", "json"],
      ["get", "values", "ehos", "--namespace", "ehos-system"] ++
        cluster ++ ["--output", "json", "--revision", "#{revision}"],
      ["get", "manifest", "ehos", "--namespace", "ehos-system"] ++
        cluster ++ ["--revision", "#{revision}"]
    ]
  end

  # Why invite/1 refuses `email` before kubectl runs: `:printable`, `:form` or `:long`.
  defp not_taken(email, :printable),
    do:
      "#{inspect(email)} is not an email address EHOS takes: it holds bytes that are not " <>
        "UTF-8, a control or formatting character, or a space"

  defp not_taken(email, :form),
    do:
      "#{inspect(email)} is not an email address EHOS takes: one @ with something on each " <>
        "side, and no space, comma or semicolon"

  defp not_taken(_email, :long),
    do: "The email address is longer than the 160 characters EHOS takes"

  # A sign-in link as a failure says it, its token hidden.
  defp hidden(link), do: String.replace(link, ~r{/people/log-in/.*}, "/people/log-in/[hidden]")

  # Code without its metadata, the lines and columns it was read at.
  defp without_meta(quoted), do: Macro.prewalk(quoted, &Macro.update_meta(&1, fn _meta -> [] end))

  # Records the calls as `record_calls/1` does, answering by `answers`, and sends the test each
  # Secret applied from a file as it was when applied: `{:secret, name, contents, mode, path}`.
  defp mock_secret_files(answers \\ []) do
    test = self()

    record_calls(fn program, args ->
      with "kubectl" <- program,
           ["apply", "--server-side", "--force-conflicts", "-f", path] <- step(args) do
        contents = File.read!(path)
        %{"items" => [_namespace, %{"metadata" => %{"name" => name}}]} = Jason.decode!(contents)
        send(test, {:secret, name, contents, File.stat!(path).mode, path})
      end

      answered(answers, program, args)
    end)
  end

  # Records the calls as `record_calls/1` does, and sends the test the registry configuration
  # `chart` is pulled with, `{:registry, path, contents, mode}`, and whether the package it is
  # installed from is there then, `{:package, there?}`.
  defp mock_chart_pull(chart) do
    test = self()

    record_calls(fn
      "helm", ["pull", ^chart, "--destination", _destination | args] = all ->
        path = value_of(args, "--registry-config")
        send(test, {:registry, path, File.read!(path), File.stat!(path).mode})
        answer("helm", all)

      "helm", ["upgrade", "--install", "ehos", package | _] ->
        send(test, {:package, File.exists?(package)})
        nil

      _program, _args ->
        nil
    end)
  end

  # The installation's CA as `before` when read before its apply and once after it, then as it is
  # issued again.
  defp mock_ca_issued_again(before) do
    {:ok, reads} = Agent.start_link(fn -> 0 end)

    record_calls(fn
      "kubectl", ["--kubeconfig", _, "--context", _, "get", "secret", "ehos-local-ca" | _] ->
        case Agent.get_and_update(reads, &{&1, &1 + 1}) do
          read when read < 2 -> {Base.encode64(before), 0}
          _later -> {Base.encode64(@ca_pem), 0}
        end

      _program, _args ->
        nil
    end)
  end

  # A CloudNativePG cluster as kubectl gives it, with the priority class its spec gives.
  defp cnpg_cluster(name, class, phase \\ "Cluster in healthy state", instances \\ 1),
    do: %{
      "metadata" => %{"name" => name},
      "spec" => maybe_class(%{"instances" => instances}, class),
      "status" => %{"phase" => phase}
    }

  # An instance pod of `cluster`, running as `class`, ready or not.
  defp instance_pod(cluster, class, ready \\ "True", number \\ 1),
    do: %{
      "metadata" => %{
        "name" => "#{cluster}-#{number}",
        "labels" => %{"cnpg.io/cluster" => cluster}
      },
      "spec" => maybe_class(%{}, class),
      "status" => %{"conditions" => [%{"type" => "Ready", "status" => ready}]}
    }

  defp maybe_class(spec, nil), do: spec
  defp maybe_class(spec, class), do: Map.put(spec, "priorityClassName", class)

  defp kubectl_list(items), do: {Jason.encode!(%{"kind" => "List", "items" => items}), 0}
  defp cnpg_json(cluster), do: {Jason.encode!(cluster), 0}

  # kubectl's answers for the clusters and instance pods `listed` holds in each namespace and,
  # after a cluster's restart, for each check of it in order, `{cluster, pods}`: the last is given
  # to every check after it. Asked just before its restart, a cluster answers as `before` gives,
  # or as it was listed.
  defp mock_databases(listed, checks \\ %{}, before \\ %{}) do
    clusters =
      for {_namespace, {clusters, _pods}} <- listed,
          %{"metadata" => %{"name" => name}} = cluster <- clusters,
          into: %{},
          do: {name, cluster}

    checks =
      Map.new(checks, fn {name, answers} ->
        {name, [{cnpg_json(Map.get(before, name, clusters[name])), nil} | answers]}
      end)

    {:ok, agent} = Agent.start_link(fn -> %{checks: checks, pods: %{}} end)

    record_calls(fn
      "kubectl", args -> database_answer(step(args), listed, agent)
      _program, _args -> nil
    end)
  end

  defp database_answer(["get", "clusters.postgresql.cnpg.io", "-n", namespace | _], listed, _),
    do: listed |> Map.get(namespace, {[], []}) |> elem(0) |> kubectl_list()

  defp database_answer(
         ["get", "pods", "-n", namespace, "-l", "cnpg.io/podRole=instance" | _],
         listed,
         _
       ),
       do: listed |> Map.get(namespace, {[], []}) |> elem(1) |> kubectl_list()

  defp database_answer(["get", "clusters.postgresql.cnpg.io", name | _], _listed, agent) do
    Agent.get_and_update(agent, fn %{checks: checks, pods: pods} ->
      [{cluster, pods_answer} | rest] = Map.fetch!(checks, name)
      left = if rest == [], do: [{cluster, pods_answer}], else: rest
      {cluster, %{checks: Map.put(checks, name, left), pods: Map.put(pods, name, pods_answer)}}
    end)
  end

  defp database_answer(
         ["get", "pods", "-n", _, "-l", "cnpg.io/cluster=" <> selector | _],
         _,
         agent
       ) do
    [name | _] = String.split(selector, ",")
    Agent.get(agent, &Map.fetch!(&1.pods, name))
  end

  defp database_answer(_step, _listed, _agent), do: nil

  defp stub_now, do: stub(ClockMock, :utc_now, fn -> ~U[2026-10-31 09:15:42.123456Z] end)

  # No program is run.
  defp mock_nothing_runs,
    do: expect(CommandRunnerMock, :run, 0, fn _program, _args -> {"", 0} end)

  # What server/1 says once EHOS runs, its CA in `dir`; `:ei` as `installed_secrets/2`'s.
  defp running(dir, opts \\ []) do
    host = Keyword.get(opts, :host, @host)
    invite = Keyword.get(opts, :invite, "ehosctl server invite EMAIL")
    role = if opts[:ei], do: [{"Role ei", "https://ei.#{host}/"}], else: []

    %Report{
      outcome: "EHOS is running at https://#{host}.",
      values:
        [
          {"Image", "ghcr.io/empoweredhouse/ehos@#{@digest}"},
          {"Certificate",
           "Signed by the CA of the installation. A browser and a pipeline trust it once given " <>
             "the CA file."}
        ] ++ role,
      next: [invite],
      secrets: installed_secrets(dir, opts)
    }
  end

  # The values of a release that names the Secret `name` for the key of second factors.
  defp second_factor_named(name),
    do: {Jason.encode!(%{"governance" => %{"secondFactorKey" => %{"existingSecret" => name}}}), 0}

  defp without_second_factor(report),
    do: Enum.reject(report.secrets, &(&1.kind == :second_factor_key))

  # What an installation under its own CA keeps (ehos-tools T-30): the pull credential, new when
  # `:pull_new?` says, the SMTP password when `:smtp?`, OpenBao's key, new when `:seal_new?`, the
  # key of second factors, new when `:second_factor_new?`, and, with `:ei`, the pseudonym key, in
  # the Secret of its `:name`, new when its `:new?`.
  defp installed_secrets(dir, opts) do
    [
      %Secret{
        kind: :pull_credential,
        place: "ehos-system/ehos-pull-credential",
        new?: Keyword.get(opts, :pull_new?, true)
      }
    ] ++
      if(Keyword.get(opts, :smtp?, false),
        do: [%Secret{kind: :smtp_password, place: "ehos-system/ehos-smtp"}],
        else: []
      ) ++
      if(Keyword.get(opts, :github_app?, false),
        do: [%Secret{kind: :github_app_client_secret, place: "ehos-system/ehos-github-app"}],
        else: []
      ) ++
      [
        %Secret{kind: :ca_key, place: "cert-manager/ehos-local-ca"},
        %Secret{kind: :console_tls_key, place: "ehos-system/ehos-governance-tls"},
        %Secret{kind: :ca_certificate, place: Path.join(dir, "ca.crt")},
        %Secret{
          kind: :openbao_key,
          place: "ehos-system/ehos-openbao-seal",
          new?: Keyword.get(opts, :seal_new?, false)
        },
        %Secret{
          kind: :second_factor_key,
          place: @second_factor_place,
          new?: Keyword.get(opts, :second_factor_new?, false)
        }
      ] ++ pseudonym_secret(opts[:ei])
  end

  defp pseudonym_secret(nil), do: []

  defp pseudonym_secret(role),
    do: [
      %Secret{
        kind: :ei_pseudonym_key,
        place: "ehos-system/" <> Keyword.get(role, :name, "ehos-ei-pseudonym-key"),
        new?: Keyword.get(role, :new?, false)
      }
    ]

  # What server/1 runs on a cluster that answers as a fresh one does, part by part, in order: its
  # checks, the SMTP password looked for, the pull credential written, the SMTP password written,
  # the server switched from k3s's Traefik, the prerequisites, the CA and the host's name in the
  # cluster, the chart, the databases whose pods are not on their spec restarted, and the
  # governance plane restarted. An option named for a part replaces
  # its steps; `:k3s` says the cluster is k3s's, so its Traefik is looked for; `:ei`, as
  # `installed_secrets/2`'s, that the role ei runs, so its pseudonym key is read; `:host` and the
  # rest are `ehos_values/2`'s.
  defp server_steps(dir, opts \\ []) do
    host = Keyword.get(opts, :host, @host)
    k3s? = Keyword.get(opts, :k3s, false)

    [
      checks: checked_steps(k3s?),
      public: [console_issuer_step()],
      smtp: [],
      github_app: [],
      credential: [held_credential_step() | pull_credential_steps()],
      earlier_service: [earlier_service_step()],
      switch: [],
      prerequisites: prerequisite_steps(k3s?),
      ca: ca_steps() ++ [abandoned_step()] ++ seal_steps(opts[:ei]),
      # After the last read of the release before the cluster's names change.
      smtp_written: [],
      github_app_written: [],
      names: name_steps(host) ++ [ca_secret_step()],
      chart:
        chart_steps(ehos_values(dir, opts), Keyword.get(opts, :adopt, [])) ++
          seal_steps(opts[:ei]),
      databases: database_list_steps(),
      restart: []
    ]
    |> Enum.flat_map(fn {part, steps} -> Keyword.get(opts, part, steps) end)
  end

  # ehos-tools#887: the wait for ServiceLB's pod of acme-dns's Service to go.
  defp servicelb_gone_step,
    do:
      {:kubectl,
       [
         "wait",
         "--for=delete",
         "pods",
         "-n",
         "kube-system",
         "-l",
         "svccontroller.k3s.cattle.io/svcname=acme-dns,svccontroller.k3s.cattle.io/svcnamespace=ehos-acme-dns",
         "--timeout=60s"
       ]}

  # ehos-tools#887: acme-dns's Service, read for a type of LoadBalancer before anything pulls.
  defp earlier_service_step,
    do:
      {:kubectl,
       [
         "get",
         "service",
         "acme-dns",
         "-n",
         "ehos-acme-dns",
         "--ignore-not-found",
         "--request-timeout=10s",
         "-o",
         "jsonpath={.spec.type}"
       ]}

  # The issuer of the console's Certificate, which says whether EHOS runs, and with public
  # certificates (eh-os D-158).
  defp console_issuer_step,
    do:
      {:kubectl,
       [
         "get",
         "crd",
         "certificates.cert-manager.io",
         "--ignore-not-found",
         "--request-timeout=10s",
         "-o",
         "name"
       ]}

  # The console's Certificate, read once cert-manager's kind is there.
  defp console_certificate_read_step,
    do:
      {:kubectl,
       [
         "get",
         "certificates.cert-manager.io",
         "ehos-governance-tls",
         "-n",
         "ehos-system",
         "--ignore-not-found",
         "--request-timeout=10s",
         "-o",
         "jsonpath={.spec.issuerRef.name} {.spec.dnsNames[0]}"
       ]}

  # The console's Certificate with public certificates, read when the first is not there.
  defp public_certificate_read_step,
    do:
      {:kubectl,
       [
         "get",
         "certificates.cert-manager.io",
         "ehos-governance-public-tls",
         "-n",
         "ehos-system",
         "--ignore-not-found",
         "--request-timeout=10s",
         "-o",
         "jsonpath={.spec.issuerRef.name} {.spec.dnsNames[0]}"
       ]}

  # The CPUs and memory the nodes have (eh-os D-241).
  defp capacity_step,
    do:
      {:kubectl,
       [
         "get",
         "nodes",
         "-o",
         "jsonpath={.items[*].status.capacity.cpu}/{.items[*].status.capacity.memory}"
       ]}

  # The nodes' size, then whether k3s's Traefik is there to switch.
  defp checked_steps(k3s? \\ false),
    do: [
      capacity_step(),
      version_step(),
      uncapped_step()
      | bundled_traefik_steps(k3s?)
    ]

  # Traefik's release, listed for the addresses its routers pass by its bounds (eh-os D-229); the
  # default answer lists none, so its values are not read.
  defp uncapped_step,
    do:
      {:helm,
       [
         "list",
         "--namespace",
         "ehos-ingress",
         "--filter",
         "^traefik$",
         "--deployed",
         "--failed",
         "--pending",
         "--superseded",
         "--uninstalling",
         "--uninstalled",
         "--output",
         "json"
       ]}

  # The API server's own version, asked so an older Kubernetes is warned about (eh-os D-148).
  defp version_step, do: {:kubectl, ["get", "--raw", "/version", "--request-timeout=10s"]}

  # Whether the cluster is k3s's, and, on one that is, whether its Traefik's HelmCharts are there.
  defp bundled_traefik_steps(false), do: [helmcharts_crd_step()]

  defp bundled_traefik_steps(true),
    do: [
      helmcharts_crd_step(),
      {:kubectl,
       [
         "get",
         "helmchart",
         "traefik",
         "traefik-crd",
         "-n",
         "kube-system",
         "--ignore-not-found",
         "--request-timeout=10s",
         "-o",
         "jsonpath={.items[*].metadata.name}"
       ]}
    ]

  # k3s's Traefik switched out over SSH, at the tunnel's address: k3s's configuration given a
  # drop-in that adds to its `disable` list, and k3s restarted, not waited for; then the cluster
  # asked `polls` times whether its HelmCharts and their CRDs are gone.
  defp switch_steps(dir, polls, key \\ Path.join(@system_home, ".ssh/ehos_oci")) do
    ssh =
      {"ssh",
       ssh_options(key, dir) ++
         [
           "ubuntu@152.70.8.238",
           ~S|sudo -n sh -c 'set -eu; mkdir -p /etc/rancher/k3s/config.yaml.d; umask 077; | <>
             ~S|printf "disable+:\n  - traefik\n" > /etc/rancher/k3s/config.yaml.d/ehos-traefik.yaml; | <>
             ~S|systemctl restart --no-block k3s'|
         ]}

    crds =
      {:kubectl,
       [
         "get",
         "crd",
         "--request-timeout=10s",
         "-o",
         ~S|jsonpath={range .items[?(@.spec.group=="traefik.io")]}{.metadata.name} {end}|
       ]}

    [ssh | List.flatten(List.duplicate(bundled_traefik_steps(true) ++ [crds], polls))]
  end

  defp helmcharts_crd_step,
    do:
      {:kubectl,
       [
         "get",
         "crd",
         "helmcharts.helm.cattle.io",
         "--ignore-not-found",
         "--request-timeout=10s",
         "-o",
         "name"
       ]}

  defp pull_credential_steps, do: secret_steps("ehos-pull-credential")

  # Whether the cluster holds the pull credential.
  defp pull_credential_step,
    do: {:kubectl, ["get", "secret", "ehos-pull-credential", "-n", "ehos-system", "-o", "name"]}

  # A Secret applied from a file only this user reads, and the copy a client-side apply kept in
  # its annotation removed.
  defp secret_steps(name, namespace \\ "ehos-system"),
    do: [
      secret_apply_step(name),
      {:kubectl,
       [
         "annotate",
         "secret",
         name,
         "-n",
         namespace,
         "kubectl.kubernetes.io/last-applied-configuration-"
       ]}
    ]

  # eh-os D-171: the pull credential ehos-system holds copied into ehos-data, which is applied with
  # it as the chart makes it.
  defp data_credential_steps,
    do: [held_credential_step() | secret_steps("ehos-pull-credential", "ehos-data")]

  defp unsure_seal(name),
    do:
      {:warning,
       "ehosctl cannot tell if OpenBao's key in ehos-system/#{name} is new, because it could not read the key before.",
       "Without this key, nobody can read the secret values in OpenBao or in its snapshots. " <>
         "Make sure that your recovery kit holds it. If you are not sure, write a new recovery kit with `ehosctl server recovery-kit --installation trial`."}

  # The answers to OpenBao's Secret `name`, as `key_answers/3` gives them.
  defp seal_answers(before, after_, name \\ "ehos-openbao-seal"),
    do: key_answers(before, after_, name)

  # The answers to the Secret of the key of second factors, as `key_answers/3` gives them.
  defp second_factor_answers(before, after_),
    do: key_answers(before, after_, "ehos-governance-second-factor-key")

  # The key of second factors with the value `value`.
  defp second_factor(value),
    do: put_in(@second_factor, ["data", "second-factor-key"], Base.encode64(value))

  # The answers to the Secret `name`: `before` until Helm installs the chart, `after` since; nil
  # for none, and `:failed` for a kubectl that cannot read it.
  defp key_answers(before, after_, name) do
    Process.delete(:charted)

    read = [
      "get",
      "secret",
      name,
      "-n",
      "ehos-system",
      "--ignore-not-found",
      "--request-timeout=10s"
    ]

    answer = fn
      nil -> {"", 0}
      :failed -> {"The connection to the server was refused", 1}
      secret -> {Jason.encode!(secret, pretty: true), 0}
    end

    [
      {{:kubectl, read}, fn -> answer.(if Process.get(:charted), do: after_, else: before) end},
      {{:helm, ["upgrade", "--install", "ehos"]},
       fn ->
         Process.put(:charted, true)
         nil
       end}
    ]
  end

  # OpenBao's key and the key of second factors, read before the chart and after it (ehos-tools
  # T-30): the names the release's values give, and the Secrets of those names; with `role`, as
  # `installed_secrets/2`'s `:ei`, also the pseudonym key.
  defp seal_steps(role \\ nil)

  defp seal_steps([_ | _] = role),
    do: seal_steps() ++ [pseudonym_step(Keyword.get(role, :name, "ehos-ei-pseudonym-key"))]

  defp seal_steps([]), do: seal_steps() ++ [pseudonym_step()]

  defp seal_steps(nil),
    do: [
      {:helm, ["get", "values", "ehos", "--namespace", "ehos-system", "--all", "-o", "json"]},
      {:kubectl,
       [
         "get",
         "secret",
         "ehos-openbao-seal",
         "-n",
         "ehos-system",
         "--ignore-not-found",
         "--request-timeout=10s",
         "-o",
         "json"
       ]},
      second_factor_step()
    ]

  # The release's values, with the Secret of the pseudonym key that they name, nil for none.
  defp pseudonym_named(name),
    do: {Jason.encode!(%{"ei" => %{"pseudonymKey" => %{"existingSecret" => name}}}), 0}

  defp second_factor_step(name \\ "ehos-governance-second-factor-key"), do: key_step(name)
  defp pseudonym_step(name \\ "ehos-ei-pseudonym-key"), do: key_step(name)

  defp key_step(name),
    do:
      {:kubectl,
       [
         "get",
         "secret",
         name,
         "-n",
         "ehos-system",
         "--ignore-not-found",
         "--request-timeout=10s",
         "-o",
         "json"
       ]}

  defp held_credential_step,
    do:
      {:kubectl,
       [
         "get",
         "secret",
         "ehos-pull-credential",
         "-n",
         "ehos-system",
         "--ignore-not-found",
         "--request-timeout=10s",
         "-o",
         "json"
       ]}

  # The pull credential's Secret as kubectl prints it with `-o json`, past a warning.
  defp held_secret(encoded),
    do:
      {"Warning: a line first\n" <>
         Jason.encode!(%{"kind" => "Secret", "data" => %{".dockerconfigjson" => encoded}},
           pretty: true
         ), 0}

  defp secret_apply_step(name),
    do:
      {:kubectl, ["apply", "--server-side", "--force-conflicts", "-f", tmp(name, "secret.json")]}

  # Whether the cluster holds the SMTP password, the one it holds, and whether a run before left a
  # restart owing.
  defp smtp_held_step,
    do: {:kubectl, ["get", "secret", "ehos-smtp", "-n", "ehos-system", "-o", "name"]}

  defp smtp_password_step,
    do:
      {:kubectl,
       ["get", "secret", "ehos-smtp", "-n", "ehos-system", "-o", "jsonpath={.data.password}"]}

  # The client id the GitHub App's Secret was written for, and its client secret, read together.
  defp github_app_held_step,
    do:
      {:kubectl,
       [
         "get",
         "secret",
         "ehos-github-app",
         "-n",
         "ehos-system",
         "-o",
         ~S"jsonpath={.metadata.annotations.ehos\.empowered\.house/github-app-client-id}" <>
           ~S|{" "}{.data.clientSecret}|
       ]}

  defp restart_pending_step(name \\ "ehos-smtp"),
    do:
      {:kubectl,
       [
         "get",
         "secret",
         name,
         "-n",
         "ehos-system",
         "-o",
         ~S"jsonpath={.metadata.annotations.ehos\.empowered\.house/restart}"
       ]}

  # Each namespace's CloudNativePG clusters listed, and the instance pods of one that has any.
  defp database_list_steps(pods_in \\ []),
    do:
      Enum.flat_map(["ehos-system", "ehos-data"], fn namespace ->
        [
          {:kubectl,
           [
             "get",
             "clusters.postgresql.cnpg.io",
             "-n",
             namespace,
             "--request-timeout=10s",
             "-o",
             "json"
           ]}
        ] ++
          if namespace in pods_in,
            do: [
              {:kubectl,
               [
                 "get",
                 "pods",
                 "-n",
                 namespace,
                 "-l",
                 "cnpg.io/podRole=instance",
                 "--request-timeout=10s",
                 "-o",
                 "json"
               ]}
            ],
            else: []
      end)

  # A cluster asked whether it is still healthy, then restarted, marked with the time
  # `stub_now/0` gives, to the second.
  defp database_restart_steps(namespace, name),
    do: [hd(database_poll_steps(namespace, name)), database_annotate_step(namespace, name)]

  defp database_annotate_step(namespace, name),
    do:
      {:kubectl,
       [
         "annotate",
         "clusters.postgresql.cnpg.io",
         name,
         "-n",
         namespace,
         "kubectl.kubernetes.io/restartedAt=2026-10-31T09:15:42Z",
         "--overwrite",
         "--request-timeout=10s"
       ]}

  # A restarted cluster asked about, then its instance pods.
  defp database_poll_steps(namespace, name),
    do: [
      {:kubectl,
       [
         "get",
         "clusters.postgresql.cnpg.io",
         name,
         "-n",
         namespace,
         "--request-timeout=10s",
         "-o",
         "json"
       ]},
      {:kubectl,
       [
         "get",
         "pods",
         "-n",
         namespace,
         "-l",
         "cnpg.io/cluster=#{name},cnpg.io/podRole=instance",
         "--request-timeout=10s",
         "-o",
         "json"
       ]}
    ]

  defp governance_restart?({_program, args}),
    do: "rollout" in args and "restart" in args and "deployment/ehos-governance" in args

  # The governance plane restarted, waited for, and the restart no longer owed on each of `names`.
  defp restart_steps(names \\ ["ehos-smtp"]),
    do: [
      {:kubectl,
       [
         "rollout",
         "restart",
         "deployment/ehos-governance",
         "-n",
         "ehos-system",
         "--request-timeout=10s"
       ]},
      {:kubectl,
       [
         "rollout",
         "status",
         "deployment/ehos-governance",
         "-n",
         "ehos-system",
         "--timeout",
         "10m"
       ]}
      | for name <- names do
          {:kubectl,
           [
             "annotate",
             "secret",
             name,
             "-n",
             "ehos-system",
             "ehos.empowered.house/restart-",
             "--request-timeout=10s"
           ]}
        end
    ]

  # The prerequisites on a cluster that has none: the ExternalName policy, then each release
  # installed, then Traefik's rights checked.
  defp prerequisite_steps(k3s? \\ false, releases \\ fresh_release_steps()),
    do: policy_steps(k3s?) ++ releases ++ traefik_rights_steps()

  # k3s's Traefik looked for, the ExternalName policy applied, the ExternalName Services looked
  # for, and ehos-addresses made.
  defp policy_steps(k3s? \\ false),
    do:
      bundled_traefik_steps(k3s?) ++
        [
          external_names_policy_step(),
          external_names_step(),
          # eh-os#846: before Traefik, whose chart makes its Role there.
          {:kubectl, ["apply", "-f", tmp("ehos-install", "addresses-namespace.yaml")]}
        ]

  defp external_names_policy_step,
    do: {:kubectl, ["apply", "-f", tmp("ehos-install", "external-names.yaml")]}

  defp external_names_step,
    do:
      {:kubectl,
       [
         "get",
         "services",
         "--all-namespaces",
         "--field-selector",
         "spec.type=ExternalName",
         "--request-timeout=10s",
         "-o",
         ~S|jsonpath={range .items[*]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}|
       ]}

  # Each prerequisite looked for, and installed.
  defp fresh_release_steps,
    do:
      release_steps("cnpg") ++
        release_steps("cert-manager") ++
        release_steps("trust-manager") ++ release_steps("traefik")

  # A prerequisite looked for, its values read when `values_read?`, and installed.
  defp release_steps(release, values_read? \\ false) do
    namespace = prerequisite(release).namespace
    read = if values_read?, do: [release_values_step(namespace, release)], else: []
    [release_list_step(namespace, release)] ++ read ++ release_install_steps(release)
  end

  # A prerequisite deployed at its pinned version with its values, waited for, not installed.
  defp deployed_release_steps(release) do
    %{namespace: namespace} = prerequisite = prerequisite(release)

    [
      release_list_step(namespace, release),
      release_values_step(namespace, release),
      {:kubectl,
       [
         "wait",
         "--for=condition=Available",
         "deployment",
         "--selector",
         "app.kubernetes.io/instance=#{Map.get(prerequisite, :instance, release)}",
         "--namespace",
         namespace,
         "--timeout=5m"
       ]}
    ]
  end

  defp release_install_steps("cnpg"),
    do: [
      {:helm,
       ["upgrade", "--install", "cnpg", chart_of("cnpg")] ++
         release_args("cnpg-system", [
           "--set",
           "priorityClassName=system-cluster-critical",
           "--set",
           "resources.limits.memory=208Mi",
           "--set",
           "resources.requests.cpu=20m",
           "--set",
           "resources.requests.memory=80Mi"
         ]) ++ ["--wait"]}
    ]

  defp release_install_steps("cert-manager"),
    do: [
      {:helm,
       ["upgrade", "--install", "cert-manager", chart_of("cert-manager")] ++
         release_args("cert-manager", [
           "--set",
           "acmesolver.image.digest=" <>
             "sha256:699b40d622211ab7accad8a21b04c5fbaa1841ef7a12621e8de492dbe27b2503",
           "--set",
           "cainjector.image.digest=" <>
             "sha256:c85268c64f2e0e76684bf5fe8906caff34b82523561c6affe0fae3546bd87562",
           "--set",
           "cainjector.resources.limits.memory=176Mi",
           "--set",
           "cainjector.resources.requests.cpu=10m",
           "--set",
           "cainjector.resources.requests.memory=48Mi",
           "--set",
           "crds.enabled=true",
           "--set",
           "dns01RecursiveNameserversOnly=true",
           "--set",
           "enableCertificateOwnerRef=true",
           "--set",
           "global.priorityClassName=system-cluster-critical",
           "--set",
           "image.digest=" <>
             "sha256:70f532fd9cfde0b09d55687200942399d89838bc2d5d5b45152eb799a15912b8",
           "--set",
           "resources.limits.memory=304Mi",
           "--set",
           "resources.requests.cpu=20m",
           "--set",
           "resources.requests.memory=112Mi",
           "--set",
           "startupapicheck.image.digest=" <>
             "sha256:46e75b6866359ffb5d82624f41e3ed1c70b2994982702ced547ce5edb418a8f5",
           "--set",
           "webhook.image.digest=" <>
             "sha256:a60e2dac46dbb8a7f3df95c54ce941012f54c2fe022f0ee55aaa1ab40ed957ae",
           "--set",
           "webhook.resources.limits.memory=176Mi",
           "--set",
           "webhook.resources.requests.cpu=10m",
           "--set",
           "webhook.resources.requests.memory=48Mi"
         ]) ++ ["--wait"]}
    ]

  defp release_install_steps("trust-manager"),
    do: [
      {:helm,
       ["upgrade", "--install", "trust-manager", chart_of("trust-manager")] ++
         release_args("cert-manager", [
           "--set",
           "app.trust.namespace=cert-manager",
           "--set",
           "defaultPackage.enabled=false",
           "--set",
           "image.digest=" <>
             "sha256:0521921c2a46d14d0417336b20bcde69215ef3164f2977cc939d53c6e5224a17",
           "--set",
           "priorityClassName=system-cluster-critical",
           "--set",
           "resources.limits.memory=176Mi",
           "--set",
           "resources.requests.cpu=10m",
           "--set",
           "resources.requests.memory=48Mi",
           "--set",
           "secretTargets.enabled=false"
         ]) ++ ["--wait"]}
    ]

  defp release_install_steps("traefik"), do: traefik_install_steps()

  # Traefik's chart pulled by its digest, its CRDs applied, not Traefik Hub's, and none taken from
  # a manager that holds them otherwise, then the chart installed without them.
  defp traefik_install_steps do
    [
      traefik_pull_step(),
      traefik_crds_step(),
      {:helm,
       ["upgrade", "--install", "traefik", tmp("ehos-traefik", "traefik")] ++
         release_args("ehos-ingress", traefik_values()) ++ ["--skip-crds", "--wait"]}
    ]
  end

  defp traefik_pull_step,
    do: {:helm, ["pull", chart_of("traefik"), "--untar", "--untardir", tmp("ehos-traefik")]}

  defp traefik_crds_step,
    do:
      {:kubectl,
       [
         "apply",
         "--server-side",
         "--field-manager=ehos-installer",
         "-f",
         tmp("ehos-traefik", "traefik/crds/traefik.io_ingressroutes.yaml"),
         "-f",
         tmp("ehos-traefik", "traefik/crds/traefik.io_middlewares.yaml")
       ]}

  defp traefik_values do
    [
      # eh-os D-244: an access line for each request, in JSON, with no header and no query string.
      "--set",
      "accessLog.enabled=true",
      "--set",
      "accessLog.fields.headers.defaultMode=drop",
      "--set",
      "accessLog.fields.queryParameters.defaultMode=drop",
      "--set",
      "accessLog.format=json",
      # eh-os D-229: 8 HTTP/2 streams on the entrypoints that hold the routes.
      "--set",
      "additionalArguments={--entryPoints.web.http2.maxConcurrentStreams=8,--entryPoints.websecure.http2.maxConcurrentStreams=8}",
      "--set",
      "api.dashboard=false",
      "--set",
      "global.checkNewVersion=false",
      "--set",
      "image.registry=docker.io",
      "--set",
      "image.repository=traefik",
      "--set",
      "image.tag=v3.7.15@sha256:0f6150202bc1fed72a7bd2107460eaa510e5b8a905f3fdb5b84f2c8619c33368",
      # eh-os#846: Roles in its two namespaces, never a ClusterRole, and no IngressClass.
      "--set",
      "ingressClass.enabled=false",
      # eh-os D-244: its own lines in JSON too, which the collector reads field by field.
      "--set",
      "log.format=json",
      # eh-os D-229: the public entrypoints, and the ones on loopback behind them.
      "--set",
      "ports.edge.expose.default=true",
      "--set",
      "ports.edge.exposedPort=443",
      "--set",
      "ports.edge.port=8443",
      "--set",
      "ports.edge-web.expose.default=true",
      "--set",
      "ports.edge-web.exposedPort=80",
      "--set",
      "ports.edge-web.port=8000",
      "--set",
      "ports.mid.expose.default=false",
      "--set",
      "ports.mid.hostIP=127.0.0.1",
      "--set",
      "ports.mid.port=8445",
      "--set",
      "ports.mid-web.expose.default=false",
      "--set",
      "ports.mid-web.hostIP=127.0.0.1",
      "--set",
      "ports.mid-web.port=8002",
      "--set",
      "ports.web.asDefault=true",
      "--set",
      "ports.web.expose.default=false",
      "--set",
      "ports.web.hostIP=127.0.0.1",
      "--set",
      "ports.web.port=8001",
      "--set",
      "ports.web.proxyProtocol.trustedIPs={127.0.0.1/32}",
      "--set",
      "ports.websecure.asDefault=true",
      "--set",
      "ports.websecure.expose.default=false",
      "--set",
      "ports.websecure.hostIP=127.0.0.1",
      "--set",
      "ports.websecure.port=8444",
      "--set",
      "ports.websecure.proxyProtocol.trustedIPs={127.0.0.1/32}",
      "--set",
      "priorityClassName=system-cluster-critical",
      # A route names only a Service of its own namespace, the console's `ExternalName` too.
      # eh-os D-229: the routers that bound the connections, per address and in total.
      "--set",
      "providers.file.content.tcp.middlewares.edge-address.inFlightConn.amount=64",
      "--set",
      "providers.file.content.tcp.middlewares.edge-web-address.inFlightConn.amount=16",
      "--set",
      "providers.file.content.tcp.middlewares.mid-total.inFlightConn.amount=280",
      "--set",
      "providers.file.content.tcp.middlewares.mid-web-total.inFlightConn.amount=64",
      "--set",
      "providers.file.content.tcp.routers.edge.entryPoints={edge}",
      "--set",
      "providers.file.content.tcp.routers.edge.middlewares={edge-address}",
      "--set",
      "providers.file.content.tcp.routers.edge.rule=HostSNI(`*`)",
      "--set",
      "providers.file.content.tcp.routers.edge.service=mid",
      "--set",
      "providers.file.content.tcp.routers.edge-web.entryPoints={edge-web}",
      "--set",
      "providers.file.content.tcp.routers.edge-web.middlewares={edge-web-address}",
      "--set",
      "providers.file.content.tcp.routers.edge-web.rule=HostSNI(`*`)",
      "--set",
      "providers.file.content.tcp.routers.edge-web.service=mid-web",
      "--set",
      "providers.file.content.tcp.routers.mid.entryPoints={mid}",
      "--set",
      "providers.file.content.tcp.routers.mid.middlewares={mid-total}",
      "--set",
      "providers.file.content.tcp.routers.mid.rule=HostSNI(`*`)",
      "--set",
      "providers.file.content.tcp.routers.mid.service=websecure",
      "--set",
      "providers.file.content.tcp.routers.mid-web.entryPoints={mid-web}",
      "--set",
      "providers.file.content.tcp.routers.mid-web.middlewares={mid-web-total}",
      "--set",
      "providers.file.content.tcp.routers.mid-web.rule=HostSNI(`*`)",
      "--set",
      "providers.file.content.tcp.routers.mid-web.service=web",
      "--set",
      "providers.file.content.tcp.services.mid.loadBalancer.proxyProtocol.version=2",
      "--set-json",
      ~s|providers.file.content.tcp.services.mid.loadBalancer.servers=[{"address":"127.0.0.1:8445"}]|,
      "--set",
      "providers.file.content.tcp.services.mid-web.loadBalancer.proxyProtocol.version=2",
      "--set-json",
      ~s|providers.file.content.tcp.services.mid-web.loadBalancer.servers=[{"address":"127.0.0.1:8002"}]|,
      "--set-json",
      ~s|providers.file.content.tcp.services.web.loadBalancer.servers=[{"address":"127.0.0.1:8001"}]|,
      "--set-json",
      ~s|providers.file.content.tcp.services.websecure.loadBalancer.servers=[{"address":"127.0.0.1:8444"}]|,
      "--set",
      "providers.file.enabled=true",
      "--set",
      "providers.kubernetesCRD.allowExternalNameServices=true",
      "--set",
      "providers.kubernetesCRD.crossProviderNamespaces={ehos-ingress}",
      "--set",
      "providers.kubernetesIngress.allowExternalNameServices=true",
      "--set",
      "providers.kubernetesIngress.namespaces={ehos-addresses,ehos-ingress}",
      "--set",
      "providers.kubernetesIngress.publishedService.enabled=true",
      "--set",
      "rbac.namespaced=true",
      "--set",
      "resources.limits.memory=512Mi",
      "--set",
      "resources.requests.cpu=100m",
      "--set",
      "resources.requests.memory=128Mi",
      "--set",
      "service.spec.externalTrafficPolicy=Local"
    ]
  end

  defp release_list_step(namespace, release),
    do:
      {:helm, ["list", "--namespace", namespace, "--filter", "^#{release}$", "--output", "json"]}

  defp release_values_step(namespace, release),
    do: {:helm, ["get", "values", release, "--namespace", namespace, "--output", "json"]}

  # ehos-tools#429: Helm refuses --force-conflicts alone on a release Helm 3 applied client-side.
  defp release_args(namespace, values),
    do:
      ["--namespace", namespace, "--create-namespace", "--server-side=true", "--force-conflicts"] ++
        values

  # The chart a prerequisite is pulled from, by its digest, and the chart's version.
  defp chart_of(release), do: prerequisite(release).chart
  defp version_of(release), do: prerequisite(release).version

  defp prerequisite(release),
    do: Enum.find(Install.prerequisite_releases(), &(&1.release == release))

  # What server/1 says of an API server older than Kubernetes 1.37 (eh-os D-148).
  defp kubernetes_warning(version),
    do:
      {:warning, "The cluster runs Kubernetes #{version}, older than 1.37.",
       "On it, when the isolation policy of EHOS is deleted and made again, it refuses the pods " <>
         "of each new environment until the API server restarts. Move a server that " <>
         "`ehosctl server up` made to 1.37 by hand one time, with the gateway-api-crd of k3s " <>
         "disabled beside its Traefik. The owner of any other cluster upgrades it."}

  # The API server's `/version` answer, as `kubectl get --raw /version` prints it.
  defp version_json(major, minor, git_version) do
    Jason.encode!(
      %{
        "major" => major,
        "minor" => minor,
        "gitVersion" => git_version,
        "platform" => "linux/arm64"
      },
      pretty: true
    )
  end

  defp cpu_warning(millicores),
    do:
      {:warning,
       "The nodes of the cluster have #{millicores}m of CPU, and EHOS needs at least 2000m.",
       "Kubernetes may then never schedule the grants Job of an application and its rollouts. " <>
         "Give the server 2 CPUs or more. On Oracle, run `ehosctl server up --ocpus 2`."}

  defp memory_warning(mib),
    do:
      {:warning,
       "The nodes of the cluster have #{mib} MiB of memory, and EHOS needs at least 4952 MiB.",
       "The memory may then run out during an upgrade or a deployment, and Kubernetes stops " <>
         "pods. Give the server 6 GB of memory or more. On Oracle, run " <>
         "`ehosctl server up --memory-gb 6`."}

  defp cpu_and_memory_warning(millicores, mib),
    do:
      {:warning,
       "The nodes of the cluster have #{millicores}m of CPU and #{mib} MiB of memory, and EHOS " <>
         "needs at least 2000m and 4952 MiB.",
       "Kubernetes may then never schedule the grants Job of an application and its rollouts. " <>
         "The memory may then run out during an upgrade or a deployment, and Kubernetes stops " <>
         "pods. Give the server 2 CPUs or more and 6 GB of memory or more. On Oracle, run " <>
         "`ehosctl server up --ocpus 2 --memory-gb 6`."}

  # What server/1 says as it goes, part by part, in order, as `server_steps/2` runs it. An option
  # named for a part replaces its lines; `:host` is the console's.
  defp server_progress(opts) do
    host = Keyword.get(opts, :host, @host)

    [
      checks: [],
      credential: ["Writing the pull credential for ghcr.io (ehos-pull-credential)"],
      switch: [],
      prerequisites: [
        "Installing CloudNativePG (chart #{version_of("cnpg")})",
        "Installing cert-manager (chart #{version_of("cert-manager")})",
        "Installing trust-manager (chart #{version_of("trust-manager")})",
        "Installing Traefik (chart #{version_of("traefik")})"
      ],
      ca: [
        "Creating the installation's CA for #{host} (local-ca.yaml)",
        "Waiting for the certificate cert-manager/ehos-local-ca"
      ],
      name: ["Giving pods the name #{host} (coredns-custom.yaml)"],
      chart: [
        "Copying the pull credential into ehos-data/ehos-pull-credential",
        "Installing EHOS and waiting until it is ready",
        "Waiting for the certificate ehos-system/ehos-governance-tls"
      ]
    ]
    |> Enum.flat_map(fn {part, lines} -> Keyword.get(opts, part, lines) end)
    |> Enum.map(&said_step/1)
  end

  # A line of `server_progress/1` is a step; an event given in its place stays as it is.
  defp said_step(line) when is_binary(line), do: {:step, line}
  defp said_step(event), do: event

  # Asked whether Traefik's release still has cluster-wide objects, and whether its account may
  # read the cluster's Secrets: as that account, with a deadline.
  defp traefik_rights_steps,
    do: [
      {:kubectl,
       [
         "get",
         "clusterrole,clusterrolebinding",
         "--selector",
         "app.kubernetes.io/instance=traefik-ehos-ingress",
         "--request-timeout=10s",
         "-o",
         "name"
       ]},
      {:kubectl,
       [
         "auth",
         "can-i",
         "list",
         "secrets",
         "--all-namespaces",
         "--as=system:serviceaccount:ehos-ingress:traefik",
         "--request-timeout=10s"
       ]},
      {:kubectl,
       [
         "auth",
         "can-i",
         "get",
         "secrets",
         "--namespace",
         "ehos-system",
         "--as=system:serviceaccount:ehos-ingress:traefik",
         "--request-timeout=10s"
       ]}
    ]

  # The installation's CA, rendered for the host and applied, waited for and read back, and
  # `:renewed`, issued again, as `cmctl renew` does, when what it permits is not the host alone,
  # until it is; the one a cluster made before D-62 kept in ehos-system removed.
  defp ca_steps(renewed \\ nil),
    do:
      [
        ca_secret_step(),
        {:kubectl, ["apply", "-f", tmp("ehos-install", "local-ca.yaml")]},
        {:kubectl,
         [
           "wait",
           "--for=condition=Ready",
           "certificate/ehos-local-ca",
           "-n",
           "cert-manager",
           "--timeout=2m"
         ]},
        ca_secret_step()
      ] ++
        if(renewed, do: [renew_step()], else: []) ++
        [
          ca_secret_step(),
          {:kubectl,
           [
             "delete",
             "issuer/ehos-local-ca",
             "issuer/ehos-local-selfsigned",
             "certificate/ehos-local-ca",
             "secret/ehos-local-ca",
             "-n",
             "ehos-system",
             "--ignore-not-found"
           ]}
        ]

  # What a move that was abandoned may have left, looked for once the installation's CA is there.
  defp abandoned_step,
    do:
      {:kubectl,
       [
         "get",
         "certificate.cert-manager.io/ehos-governance-public-tls",
         "secret/ehos-governance-public-tls",
         "clusterissuer.cert-manager.io/ehos-acme-console",
         "clusterissuer.cert-manager.io/ehos-acme-addresses",
         "validatingadmissionpolicybinding.admissionregistration.k8s.io/ehos-acme-issuers",
         "validatingadmissionpolicy.admissionregistration.k8s.io/ehos-acme-issuers",
         "namespace/ehos-acme-dns",
         "-n",
         "ehos-system",
         "--ignore-not-found",
         "-o",
         "name",
         "--request-timeout=10s"
       ]}

  # Its key and name stay, so what it signed still verifies.
  defp renew_step,
    do:
      {:kubectl,
       [
         "patch",
         "certificate/ehos-local-ca",
         "-n",
         "cert-manager",
         "--subresource=status",
         "--type=merge",
         "-p",
         ~s({"status":{"conditions":[{"message":"Its name constraints permit its host alone ) <>
           ~s(and no IP address","reason":"ManuallyTriggered","status":"True","type":"Issuing"}]}})
       ]}

  defp ca_secret_step,
    do:
      {:kubectl,
       [
         "get",
         "secret",
         "ehos-local-ca",
         "-n",
         "cert-manager",
         "-o",
         ~S"jsonpath={.data.ca\.crt}"
       ]}

  # The CoreDNS rule, rendered for the host, applied, and CoreDNS rolled out by the rule's hash,
  # the same for the same rule.
  defp name_steps(host) do
    hash =
      Map.fetch!(%{@host => "1522a2964c636605", "ehos.example.org" => "6b4bf20829b43c14"}, host)

    [
      {:kubectl, ["apply", "-f", tmp("ehos-install", "coredns-custom.yaml")]},
      {:kubectl,
       [
         "patch",
         "--type=merge",
         "-p",
         ~s({"spec":{"template":{"metadata":{"annotations":{"ehos.empowered.house/coredns-rule":"#{hash}"}}}}}),
         "-n",
         "kube-system",
         "deployment/coredns"
       ]},
      {:kubectl, ["rollout", "status", "--timeout=2m", "-n", "kube-system", "deployment/coredns"]}
    ]
  end

  # A checkout's chart packaged here, the console's Certificate looked for and, by `adopt`,
  # handed over, the chart installed with `values`, and the console's certificate waited for.
  defp chart_steps(values, adopt),
    do:
      [package_step(), console_certificate_step()] ++
        adopt ++ install_chart_steps(values, "/tmp/x/ehos-0.1.0.tgz")

  # A release's chart pulled by its digest, with `registry` the registry configuration it is
  # pulled with, the console's Certificate looked for, and the chart installed from what was
  # pulled.
  defp pulled_chart_steps(chart, values, registry),
    do:
      [
        {"helm", ["pull", chart, "--destination", tmp("ehos-cluster", "chart") | registry]},
        console_certificate_step()
      ] ++ install_chart_steps(values, tmp("ehos-cluster", "chart/ehos-0.5.0.tgz"))

  defp package_step,
    do:
      {"helm", ["package", "/src/eh-os/deploy/charts/ehos", "--destination", tmp("ehos-cluster")]}

  # The package installed, rendered with the values it is installed with, in the same order.
  defp render_step(values),
    do:
      {"helm",
       ["template", "ehos", "/tmp/x/ehos-0.1.0.tgz", "--namespace", "ehos-system" | values]}

  # Handed to the release: marked as its, and freed from the Ingress.
  defp hand_over_step,
    do:
      {:kubectl,
       [
         "patch",
         "certificate",
         "ehos-governance-tls",
         "-n",
         "ehos-system",
         "--type=merge",
         "-p",
         ~s({"metadata":{"annotations":{"meta.helm.sh/release-name":"ehos",) <>
           ~s("meta.helm.sh/release-namespace":"ehos-system"},) <>
           ~s("labels":{"app.kubernetes.io/managed-by":"Helm"},"ownerReferences":null}})
       ]}

  # Its managed fields read, and, given `fields`, replaced with them at the version read.
  defp managed_fields_steps(fields \\ nil) do
    read =
      {:kubectl,
       [
         "get",
         "certificate",
         "ehos-governance-tls",
         "-n",
         "ehos-system",
         "--show-managed-fields",
         "-o",
         "jsonpath={.metadata.resourceVersion} {.metadata.managedFields}"
       ]}

    replaced =
      {:kubectl,
       [
         "patch",
         "certificate",
         "ehos-governance-tls",
         "-n",
         "ehos-system",
         "--type=json",
         "-p",
         ~s([{"op":"test","path":"/metadata/resourceVersion","value":"42"},) <>
           ~s({"op":"replace","path":"/metadata/managedFields","value":#{fields}}])
       ]}

    if fields, do: [read, replaced], else: [read]
  end

  defp console_certificate_step,
    do:
      {:kubectl,
       [
         "get",
         "certificate",
         "ehos-governance-tls",
         "-n",
         "ehos-system",
         "--ignore-not-found",
         "-o",
         "jsonpath={.metadata.name}={.metadata.ownerReferences[*].kind}"
       ]}

  # With EHOS's own pods pulling with the credential, ehos-data is given it first.
  defp install_chart_steps(values, package) do
    data =
      if "imagePullSecrets[0].name=ehos-pull-credential" in values,
        do: data_credential_steps(),
        else: []

    data ++ chart_install_steps(values, package)
  end

  defp chart_install_steps(values, package),
    do: [
      {:helm,
       [
         "upgrade",
         "--install",
         "ehos",
         package,
         "--namespace",
         "ehos-system",
         "--create-namespace",
         "--wait",
         "--timeout",
         "10m"
       ] ++ values},
      {:kubectl,
       [
         "wait",
         "--for=condition=Ready",
         "certificate/ehos-governance-tls",
         "-n",
         "ehos-system",
         "--timeout=2m"
       ]}
    ]

  # The values server/1 installs the chart with, for `:host`, the installation described as
  # `:installation` and the values `:extra` after it.
  defp ehos_values(dir, opts \\ []) do
    host = Keyword.get(opts, :host, @host)
    # D-90: an installation `up` did not make says only its name.
    installation = Keyword.get(opts, :installation, ~s({"name":"trial"}))

    chart_values(Path.join(dir, "ca.crt"), host) ++
      [
        "--set",
        "environments.imagePullSecret=ehos-pull-credential",
        "--set-json",
        "installation=#{installation}"
      ] ++
      Keyword.get(opts, :extra, []) ++ ["--set", "imagePullSecrets[0].name=ehos-pull-credential"]
  end

  # The values the chart is installed with on any installation: the image, the console's host,
  # and environments given the installation's CA, `ca_file`.
  defp chart_values(ca_file, host) do
    [
      "--set",
      "image.repository=ghcr.io/empoweredhouse/ehos",
      "--set",
      "image.digest=#{@digest}",
      "--set",
      "governance.host=#{host}",
      "--set",
      "governance.ingress.tls.secretName=ehos-governance-tls",
      "--set",
      ~S"governance.ingress.annotations.cert-manager\.io/cluster-issuer=ehos-local-ca",
      "--set",
      ~S"environments.ingress.annotations.cert-manager\.io/cluster-issuer=ehos-local-ca",
      "--set",
      "environments.ingress.tls=true",
      # eh-os D-117: environments admit Traefik from where EHOS installs it, whatever the chart
      # says.
      "--set",
      "environments.ingressController.namespace=ehos-ingress",
      "--set",
      "environments.allowedImagePrefixes={ghcr.io/empoweredhouse/}",
      "--set-file",
      "environments.caCertificate=#{ca_file}"
    ]
  end

  # What a server-side apply wrote, sent to `test` before its file is removed.
  defp applied(test, "kubectl", ["apply", "--server-side", "--force-conflicts", "-f", path]) do
    send(test, {:applied, path |> File.read!() |> Jason.decode!()})
    {"", 0}
  end

  defp applied(_test, _program, _args), do: nil

  # The arguments after the ones that point kubectl at the cluster.
  defp step(["--kubeconfig", _, "--context", _ | rest]), do: rest
  defp step(["--context", _ | rest]), do: rest
  defp step(args), do: args

  defp value_of(args, flag), do: args |> Enum.drop_while(&(&1 != flag)) |> Enum.at(1)

  # What `program` printed before it ended with exit status 1, as the error holds it, with `more`
  # added to what failed.
  defp failed(program, printed, more \\ ""),
    do:
      EhosPlatform.Failure.new(
        "`#{program}` failed with exit status 1." <> more,
        program,
        printed
      )

  # The refusal of a run that lost the Lease before `before`: after Helm, it names what did not
  # run and is marked applied (ehos-tools#1700).
  defp stopped(message, before, notice \\ nil) do
    case left_after_helm(before) do
      nil ->
        "#{message} The install stopped before #{before}; what came before it stays."

      left ->
        EhosPlatform.Failure.applied(
          "#{message} Helm installed the chart, and the install stopped before #{before}. " <>
            "These steps did not run: #{left}. What came before them stays." <>
            if(notice, do: " " <> notice, else: "")
        )
    end
  end

  @restarts_left "the restarts this install needs, of each PostgreSQL whose pods do not match " <>
                   "the chart and of the governance plane for the Secrets this install wrote"

  defp left_after_helm("the removal of the installation's CA"),
    do:
      "the removal of the installation's CA, its issuer and the old host's admission policy, " <>
        "and " <> @restarts_left

  defp left_after_helm("the restarts"), do: @restarts_left
  defp left_after_helm("the restart of PostgreSQL ehos-data/shared"), do: @restarts_left

  defp left_after_helm("the governance plane's restart"),
    do:
      "the governance plane's restart, after which it reads the Secrets this install wrote, " <>
        "and the removal of the restart's marks"

  defp left_after_helm("the removal of the restart's marks"),
    do:
      "the removal of the restart's marks, so the next install restarts the governance plane again"

  defp left_after_helm(_before_helm), do: nil
end
