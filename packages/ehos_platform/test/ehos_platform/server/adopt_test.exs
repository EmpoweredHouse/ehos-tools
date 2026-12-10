defmodule EhosPlatform.Server.AdoptTest do
  use ExUnit.Case, async: true

  import Hammox

  alias EhosPlatform.ClockMock
  alias EhosPlatform.CommandRunnerMock
  alias EhosPlatform.EnvMock
  alias EhosPlatform.Report
  alias EhosPlatform.Secret
  alias EhosPlatform.Server
  alias EhosPlatform.Server.Adopt
  alias EhosPlatform.Source

  doctest Adopt

  setup :verify_on_exit!

  @moduletag :tmp_dir

  @passphrase "a new passphrase of the owner"
  @project "office-project"
  @tenancy "ocid1.tenancy.oc1..tenancy"
  @key "ssh-ed25519 AAAAold builder"
  @now "2026-11-19T12:00:00Z"

  # What a refusal for a list of oci that failed ends with: the policy that gives the rights.
  @oci_rights " If `oci` says that the user is not authorized, add these statements to a " <>
                "policy of the root compartment. `<group>` is a group that the user of the " <>
                "profile is a member of. If the group is in an identity domain other than " <>
                "`Default`, write `'<domain>'/'<group>'` in its place:\n" <>
                "  Allow group <group> to inspect compartments in tenancy\n" <>
                "  Allow group <group> to read virtual-network-family in tenancy\n" <>
                "  Allow group <group> to read instance-family in tenancy\n" <>
                "  Allow group <group> to inspect volume-family in tenancy\n" <>
                "Then run `adopt` again"
  @compute "https://www.googleapis.com/compute/v1/projects/#{@project}"

  # What every adoption warns of.
  @found_warning {"Check the addresses that SSH admits and the provisioning key that the server " <>
                    "has now.",
                  "A person who left can have added an address or a key. Compare them with the " <>
                    "audit log of the account. The next `up` admits only the address of this " <>
                    "computer, unless you give --ssh-from, and the provisioning key that you give."}

  @gcp_module """
  resource "google_compute_network" "this" {}
  resource "google_compute_subnetwork" "this" {}
  resource "google_compute_firewall" "ssh" {}
  resource "google_compute_firewall" "web" {}
  resource "google_compute_firewall" "dns" {}
  resource "google_compute_address" "server" {}
  resource "google_compute_instance" "server" {}
  """

  @oci_module """
  resource "oci_core_vcn" "this" {}
  resource "oci_core_internet_gateway" "this" {}
  resource "oci_core_route_table" "this" {}
  resource "oci_core_security_list" "this" {}
  resource "oci_core_subnet" "this" {}
  resource "oci_core_instance" "server" {}
  resource "oci_core_public_ip" "server" {}
  """

  setup %{tmp_dir: tmp_dir} do
    src = Path.join(tmp_dir, "src")
    write_module(src, "gcp", @gcp_module)
    write_module(src, "oci", @oci_module)

    config = Path.join(tmp_dir, "oci-config")

    File.write!(config, """
    [DEFAULT]
    user=ocid1.user.oc1..user
    fingerprint=aa:bb
    tenancy=#{@tenancy}
    region=eu-frankfurt-1
    key_file=~/.oci/oci_api_key.pem
    """)

    stub(EnvMock, :get, fn _name -> nil end)
    stub(EnvMock, :user_home, fn -> tmp_dir end)
    stub(ClockMock, :utc_now, fn -> ~U[2026-11-19 12:00:00Z] end)

    home = Path.join(tmp_dir, "ehos")

    opts = [
      name: "office",
      home: home,
      runner: CommandRunnerMock,
      source: Source.checkout(src),
      passphrase: @passphrase,
      ssh_key: Path.join(tmp_dir, "office_owner"),
      oci_config: config,
      env: EnvMock,
      clock: ClockMock,
      progress: &send(self(), {:progress, &1}),
      command: "ehosctl server",
      name_option: "--name"
    ]

    %{opts: opts, dir: Path.join(home, "office"), src: src}
  end

  describe "adopt/1 on GCP" do
    test "imports each resource of the module into a new state, and records the server", %{
      opts: opts,
      dir: dir
    } do
      mock_gcloud(gcp_account())

      mock_tofu(
        plan: [
          {"google_compute_instance.server", ["update"],
           %{"metadata" => %{"ssh-keys" => "ubuntu:a\nmallory:b"}, "name" => "ehos-office"},
           %{"metadata" => %{"ssh-keys" => "ubuntu:a"}, "name" => "ehos-office"}}
        ]
      )

      assert Server.adopt([provider: "gcp", gcp_project: @project] ++ opts) ==
               {:ok,
                %Report{
                  outcome:
                    "A new state describes the server ehos-office, from the 6 resources of its " <>
                      "module in the account.",
                  values: [
                    {"Imported",
                     "google_compute_network.this, google_compute_subnetwork.this, " <>
                       "google_compute_firewall.ssh, google_compute_firewall.web, " <>
                       "google_compute_address.server, google_compute_instance.server"},
                    {"SSH admitted from", "192.0.2.10/32"},
                    {"Provisioning key", "ssh-ed25519 builder"}
                  ],
                  next: [
                    "ehosctl server up --provisioning-key PUBLIC_KEY --administrator NAME"
                  ],
                  secrets: [
                    %Secret{kind: :state_passphrase, place: "EHOS_STATE_PASSPHRASE", new?: true},
                    %Secret{
                      kind: :encrypted_state,
                      place: Path.join(dir, "terraform.tfstate"),
                      new?: true
                    }
                  ],
                  warnings: [
                    @found_warning,
                    {"The next `up` changes these resources in place: " <>
                       "google_compute_instance.server (metadata).",
                     "The module sets them otherwise. Compare each one with the audit log of " <>
                       "the account before you run `up`: a person who left can have changed it, " <>
                       "such as the keys in the metadata of the instance."}
                  ]
                }}

      assert dir |> Path.join("server.tfvars.json") |> File.read!() |> Jason.decode!() == %{
               "name" => "office",
               "project" => @project,
               "region" => "europe-west3",
               "availability_domain" => 1,
               "machine_type" => "e2-standard-4",
               "ssh_public_key" => @key,
               "ssh_from" => ["192.0.2.10/32"]
             }

      assert dir |> Path.join("installation.json") |> File.read!() |> Jason.decode!() == %{
               "provider" => "gcp",
               "project" => @project,
               "region" => "europe-west3",
               "ssh_key" => "~/office_owner"
             }

      # eh-os D-208: no entry, so the next `up` admits the address of the company that got in
      # alone, never one that a person who left added (T-48).
      assert dir |> Path.join("ssh_from.json") |> File.read!() |> Jason.decode!() == %{
               "entries" => []
             }

      assert tofu_calls() == [
               "init",
               "import google_compute_network.this projects/#{@project}/global/networks/ehos-office",
               "import google_compute_subnetwork.this " <>
                 "projects/#{@project}/regions/europe-west3/subnetworks/ehos-office",
               "import google_compute_firewall.ssh " <>
                 "projects/#{@project}/global/firewalls/ehos-office-ssh",
               "import google_compute_firewall.web " <>
                 "projects/#{@project}/global/firewalls/ehos-office-web",
               "import google_compute_address.server " <>
                 "projects/#{@project}/regions/europe-west3/addresses/ehos-office",
               "import google_compute_instance.server " <>
                 "projects/#{@project}/zones/europe-west3-b/instances/ehos-office",
               "plan",
               "show",
               "apply"
             ]

      refute File.exists?(Path.join(dir, "adopt.tfplan"))
    end

    test "gives the passphrase to OpenTofu in its environment, never on its command line", %{
      opts: opts
    } do
      mock_gcloud(gcp_account())
      mock_tofu([])

      assert {:ok, _report} = Server.adopt([provider: "gcp", gcp_project: @project] ++ opts)

      for {args, env} <- tofu_runs() do
        assert {"TF_VAR_state_passphrase", @passphrase} in env
        refute Enum.any?(args, &(&1 =~ @passphrase))
      end
    end

    test "sets public_certificates when the account has the DNS firewall", %{opts: opts, dir: dir} do
      account = gcp_account()
      dns = firewall("ehos-office-dns", ["0.0.0.0/0"])
      mock_gcloud(%{account | firewalls: account.firewalls ++ [dns]})
      mock_tofu([])

      assert {:ok, _report} = Server.adopt([provider: "gcp", gcp_project: @project] ++ opts)

      assert dir
             |> Path.join("server.tfvars.json")
             |> File.read!()
             |> Jason.decode!()
             |> Map.take(["public_certificates"]) ==
               %{"public_certificates" => true}

      assert ("import google_compute_firewall.dns[0] " <>
                "projects/#{@project}/global/firewalls/ehos-office-dns") in tofu_calls()
    end

    test "refuses two keys of the user ubuntu in the metadata", %{opts: opts, dir: dir} do
      account = gcp_account()
      [instance] = account.instances

      two =
        put_in(instance, ["metadata", "items"], [
          %{"key" => "ssh-keys", "value" => "ubuntu:ssh-ed25519 AAAAx mallory\nubuntu:#{@key}"}
        ])

      mock_gcloud(%{account | instances: [two]})
      expect(CommandRunnerMock, :run_env, 7, &gcloud_only/3)

      assert Server.adopt([provider: "gcp", gcp_project: @project] ++ opts) ==
               {:error,
                "ehosctl wrote nothing. The instance has no one key of the user ubuntu in its " <>
                  "metadata (ssh-keys), where the module puts the provisioning key. Put one key " <>
                  "there with the console of the provider, then run `adopt` again"}

      refute File.exists?(dir)
    end

    test "takes the addresses SSH admits from --ssh-from when given", %{opts: opts, dir: dir} do
      mock_gcloud(gcp_account())
      mock_tofu([])

      assert {:ok, %Report{values: [_imported, admitted, planned, _key]}} =
               Server.adopt(
                 [provider: "gcp", gcp_project: @project, ssh_from: ["198.51.100.4"]] ++ opts
               )

      assert {admitted, planned} ==
               {{"SSH admitted from", "192.0.2.10/32"}, {"SSH planned from", "198.51.100.4/32"}}

      assert dir
             |> Path.join("server.tfvars.json")
             |> File.read!()
             |> Jason.decode!()
             |> Map.get("ssh_from") ==
               ["198.51.100.4/32"]

      assert dir |> Path.join("ssh_from.json") |> File.read!() |> Jason.decode!() == %{
               "entries" => [%{"blocks" => ["198.51.100.4/32"], "changed_at" => @now}]
             }
    end

    test "refuses a resource that the account does not have, and writes nothing", %{
      opts: opts,
      dir: dir
    } do
      mock_gcloud(%{gcp_account() | addresses: []})
      expect(CommandRunnerMock, :run_env, 6, &gcloud_only/3)

      assert Server.adopt([provider: "gcp", gcp_project: @project] ++ opts) ==
               {:error,
                "ehosctl wrote nothing. The cloud account does not hold the server as its " <>
                  "module makes it.\n" <>
                  "The module makes these, and the account does not have them:\n" <>
                  "  - google_compute_address.server (ehos-office)\n" <>
                  "Compare them with the audit log of the account. Remove or rename what " <>
                  "nobody made for the installation, then run `adopt` again"}

      refute File.exists?(dir)
    end

    test "refuses a second server of the same name, and a firewall the module does not make", %{
      opts: opts
    } do
      account = gcp_account()

      second = %{
        instance("europe-west3-c")
        | "selfLink" => "#{@compute}/zones/europe-west3-c/instances/ehos-office"
      }

      open = firewall("allow-all", ["0.0.0.0/0"])

      mock_gcloud(%{
        account
        | instances: account.instances ++ [second],
          firewalls: account.firewalls ++ [open]
      })

      expect(CommandRunnerMock, :run_env, 6, &gcloud_only/3)

      assert Server.adopt([provider: "gcp", gcp_project: @project] ++ opts) ==
               {:error,
                "ehosctl wrote nothing. The cloud account does not hold the server as its " <>
                  "module makes it.\n" <>
                  "The account has these too, and the module does not make them:\n" <>
                  "  - projects/#{@project}/global/firewalls/allow-all\n" <>
                  "  - projects/#{@project}/zones/europe-west3-b/instances/ehos-office\n" <>
                  "  - projects/#{@project}/zones/europe-west3-c/instances/ehos-office\n" <>
                  "Compare them with the audit log of the account. Remove or rename what " <>
                  "nobody made for the installation, then run `adopt` again"}
    end

    test "counts no instance on a shared VPC of another project with the same name", %{
      opts: opts
    } do
      account = gcp_account()

      shared = %{
        instance("europe-west3-a")
        | "name" => "billing",
          "networkInterfaces" => [
            %{
              "network" =>
                "https://www.googleapis.com/compute/v1/projects/host/global/networks/ehos-office"
            }
          ]
      }

      mock_gcloud(%{account | instances: account.instances ++ [shared]})
      mock_tofu([])

      assert {:ok, %Report{}} = Server.adopt([provider: "gcp", gcp_project: @project] ++ opts)
    end

    test "refuses a network interface of the server on another network", %{opts: opts} do
      account = gcp_account()
      [server] = account.instances
      theirs = "#{@compute}/global/networks/theirs"

      two =
        Map.update!(server, "networkInterfaces", &(&1 ++ [%{"network" => theirs}]))

      mock_gcloud(%{account | instances: [two]})
      expect(CommandRunnerMock, :run_env, 6, &gcloud_only/3)

      assert Server.adopt([provider: "gcp", gcp_project: @project] ++ opts) ==
               refused([
                 "a network interface of projects/#{@project}/zones/europe-west3-b/instances/" <>
                   "ehos-office on projects/#{@project}/global/networks/theirs"
               ])
    end

    test "refuses a network firewall policy that applies to the network", %{opts: opts} do
      account = gcp_account()

      effective = %{
        "firewallPolicys" => [
          %{"name" => "open-ssh", "type" => "NETWORK", "rules" => []},
          %{"name" => "regional-ssh", "type" => "NETWORK_REGIONAL", "rules" => []},
          %{"name" => "123456", "type" => "HIERARCHY", "rules" => []}
        ]
      }

      mock_gcloud(%{account | effective: effective})
      expect(CommandRunnerMock, :run_env, 7, &gcloud_only/3)

      assert Server.adopt([provider: "gcp", gcp_project: @project] ++ opts) ==
               {:error,
                "ehosctl wrote nothing. These firewall policies apply to the network of the " <>
                  "server, and the module makes none:\n" <>
                  "  - the network firewall policy open-ssh\n" <>
                  "  - the regional network firewall policy regional-ssh\n" <>
                  "Compare them with the audit log of the account. Remove the association of " <>
                  "each one with the network, then run `adopt` again"}
    end

    test "refuses a firewall policy of a type it does not know, or of none", %{opts: opts} do
      account = gcp_account()

      effective = %{
        "firewallPolicys" => [%{"name" => "new", "type" => "UNSPECIFIED"}, %{"rules" => []}]
      }

      mock_gcloud(%{account | effective: effective})
      expect(CommandRunnerMock, :run_env, 7, &gcloud_only/3)

      assert {:error, message} = Server.adopt([provider: "gcp", gcp_project: @project] ++ opts)

      assert message =~
               "  - the firewall policy new of type UNSPECIFIED\n" <>
                 "  - the firewall policy without a name of type none\n"
    end

    test "warns of a hierarchical firewall policy, and counts no system one", %{opts: opts} do
      account = gcp_account()

      allow_ssh = %{
        "direction" => "INGRESS",
        "action" => "allow",
        "priority" => 1000,
        "match" => %{
          "srcIpRanges" => ["0.0.0.0/0"],
          "layer4Configs" => [%{"ipProtocol" => "tcp", "ports" => ["22", "6443"]}]
        }
      }

      effective = %{
        "firewalls" => account.firewalls,
        "firewallPolicys" => [
          %{
            "name" => "123456",
            "type" => "HIERARCHY",
            "rules" => [
              allow_ssh,
              %{allow_ssh | "action" => "goto_next"},
              %{allow_ssh | "direction" => "EGRESS"}
            ]
          },
          %{
            "name" => "789",
            "type" => "HIERARCHY",
            "rules" => [
              %{
                "direction" => "INGRESS",
                "action" => "apply_security_profile_group",
                "priority" => 5,
                "match" => %{"srcFqdns" => ["example.com"], "srcRegionCodes" => ["US"]}
              },
              %{allow_ssh | "priority" => 6} |> Map.put("disabled", true)
            ],
            "packetMirroringRules" => [
              %{"priority" => 7, "action" => "mirror"},
              %{"priority" => 8, "action" => "do_not_mirror"}
            ]
          },
          %{"name" => "quiet", "type" => "HIERARCHY", "rules" => []},
          %{"name" => "gke", "type" => "SYSTEM_GLOBAL", "rules" => [allow_ssh]}
        ]
      }

      mock_gcloud(%{account | effective: effective})
      mock_tofu([])

      assert {:ok, %Report{warnings: warnings}} =
               Server.adopt([provider: "gcp", gcp_project: @project] ++ opts)

      assert warnings == [
               @found_warning,
               {"Check the rules of the hierarchical firewall policies that let traffic in to " <>
                  "the server: the policy with the id 123456, rule 1000, lets tcp:22,6443 in " <>
                  "from 0.0.0.0/0; the policy with the id 789, rule 5, lets all traffic in from " <>
                  "the domain names it names and the regions it names; the policy with the id " <>
                  "789, rule 7, mirrors traffic.",
                "The folder or the organisation of the project sets these policies, not the " <>
                  "project, so `adopt` does not refuse them. Their rules apply before the " <>
                  "firewalls of the server, and a person who left can have added one."}
             ]
    end

    test "refuses a server in another region than the one given", %{opts: opts} do
      mock_gcloud(gcp_account())
      expect(CommandRunnerMock, :run_env, 6, &gcloud_only/3)

      assert Server.adopt(
               [provider: "gcp", gcp_project: @project, region: "europe-west1"] ++ opts
             ) ==
               {:error,
                "ehosctl wrote nothing. The server is in europe-west3, not in europe-west1: " <>
                  "give --region europe-west3, or leave it out"}
    end

    test "deletes the new state, and refuses, when the plan would replace a resource", %{
      opts: opts,
      dir: dir
    } do
      mock_gcloud(gcp_account())
      mock_tofu(plan: [{"google_compute_instance.server", ["delete", "create"]}])

      assert Server.adopt([provider: "gcp", gcp_project: @project] ++ opts) ==
               {:error,
                "ehosctl wrote nothing. With the new state, the module would change the server " <>
                  "in a way that `up` does not do in place:\n" <>
                  "  - google_compute_instance.server (delete and create)\n" <>
                  "The server is not as the module of this release makes it. Give the release " <>
                  "that made the server with --version, or compare the resources with the module"}

      assert File.ls!(dir) == []
    end

    test "refreshes with -refresh-only, which changes only the state, once the plan keeps all", %{
      opts: opts
    } do
      mock_gcloud(gcp_account())
      mock_tofu([])

      assert {:ok, _report} = Server.adopt([provider: "gcp", gcp_project: @project] ++ opts)

      assert [{apply, _env}] =
               Enum.filter(tofu_runs(), fn {args, _env} -> "apply" in args end)

      assert Enum.take(apply, 4) == ["apply", "-input=false", "-auto-approve", "-refresh-only"]
    end

    test "deletes what it wrote when an import fails", %{opts: opts, dir: dir} do
      mock_gcloud(gcp_account())
      mock_tofu(failing: "google_compute_address.server")

      assert Server.adopt([provider: "gcp", gcp_project: @project] ++ opts) ==
               {:error,
                EhosPlatform.Failure.exited(
                  "tofu import",
                  1,
                  "Error: Cannot import non-existent remote object"
                )}

      assert File.ls!(dir) == []
    end

    test "refuses a gcloud that prints no list", %{opts: opts} do
      expect(CommandRunnerMock, :run_env, fn "gcloud", _args, _env ->
        {"WARNING: a newer version is available\n", 0}
      end)

      assert Server.adopt([provider: "gcp", gcp_project: @project] ++ opts) ==
               {:error,
                "`gcloud compute networks list` did not print a list that `adopt` can read. Run " <>
                  "it yourself to see why"}
    end

    test "names gcloud when it is not installed", %{opts: opts} do
      expect(CommandRunnerMock, :run_env, fn "gcloud", _args, _env -> {:error, :not_found} end)

      assert Server.adopt([provider: "gcp", gcp_project: @project] ++ opts) ==
               {:error,
                "`gcloud` is not installed. `adopt` lists the resources of the server with it: " <>
                  "install it, and sign in with it to the cloud account"}
    end
  end

  describe "adopt/1 refuses before it reads the account" do
    test "a folder that holds a state, or SSH entries", %{opts: opts, dir: dir} do
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "ssh_from.json"), ~s({"entries": []}))
      expect(CommandRunnerMock, :run_env, 0, fn _program, _args, _env -> {"", 0} end)

      assert Server.adopt([provider: "gcp", gcp_project: @project] ++ opts) ==
               {:error,
                "ehosctl wrote nothing. #{dir} holds ssh_from.json already, and `adopt` " <>
                  "writes a new state only in a folder without them. Move the folder aside, " <>
                  "such as `mv #{dir} #{dir}.old`, then run `adopt` again"}

      File.rm!(Path.join(dir, "ssh_from.json"))
      File.write!(Path.join(dir, "terraform.tfstate"), "old")
      expect(CommandRunnerMock, :run_env, 0, fn _program, _args, _env -> {"", 0} end)

      assert Server.adopt([provider: "gcp", gcp_project: @project] ++ opts) ==
               {:error,
                "ehosctl wrote nothing. #{dir} holds terraform.tfstate already, and `adopt` " <>
                  "writes a new state only in a folder without them. Move the folder aside, " <>
                  "such as `mv #{dir} #{dir}.old`, then run `adopt` again"}

      assert File.read!(Path.join(dir, "terraform.tfstate")) == "old"
    end

    test "a state in plain text that a stopped adopt left, a link included", %{
      opts: opts,
      dir: dir,
      tmp_dir: tmp_dir
    } do
      File.mkdir_p!(dir)
      pulled = Path.join(dir, "adopt.tfstate")
      expect(CommandRunnerMock, :run_env, 0, fn _program, _args, _env -> {"", 0} end)

      for leftover <- [
            fn -> File.write!(pulled, "{}") end,
            fn -> File.ln_s!(Path.join(tmp_dir, "elsewhere"), pulled) end
          ] do
        leftover.()

        assert Server.adopt([provider: "oci"] ++ opts) ==
                 {:error,
                  "ehosctl wrote nothing. #{pulled} is a copy of a state in plain text, which " <>
                    "an `adopt` that stopped left. Delete it, such as `rm #{pulled}`, then run " <>
                    "`adopt` again"}

        File.rm!(pulled)
      end
    end

    test "a folder that holds the data of OpenTofu, which it leaves as it was", %{
      opts: opts,
      dir: dir
    } do
      File.mkdir_p!(Path.join(dir, "tofu"))
      File.write!(Path.join([dir, "tofu", "kept"]), "kept")
      expect(CommandRunnerMock, :run_env, 0, fn _program, _args, _env -> {"", 0} end)

      assert Server.adopt([provider: "gcp", gcp_project: @project] ++ opts) ==
               {:error,
                "ehosctl wrote nothing. #{dir} holds tofu already, and `adopt` writes a new " <>
                  "state only in a folder without them. Move the folder aside, such as " <>
                  "`mv #{dir} #{dir}.old`, then run `adopt` again"}

      assert File.read!(Path.join([dir, "tofu", "kept"])) == "kept"
    end

    test "a provider on which a new key makes the server again", %{opts: opts} do
      expect(CommandRunnerMock, :run_env, 0, fn _program, _args, _env -> {"", 0} end)

      assert Server.adopt([provider: "aws"] ++ opts) == Adopt.supported(:aws)
    end

    test "a module with a resource that adopt cannot find", %{opts: opts, src: src} do
      write_module(src, "gcp", @gcp_module <> ~s(resource "google_dns_managed_zone" "this" {}\n))
      expect(CommandRunnerMock, :run_env, 0, fn _program, _args, _env -> {"", 0} end)

      assert Server.adopt([provider: "gcp", gcp_project: @project] ++ opts) ==
               Adopt.known(:gcp, Adopt.addresses(:gcp) ++ ["google_dns_managed_zone.this"])
    end

    test "no provider", %{opts: opts} do
      assert Server.adopt(opts) ==
               {:error,
                "Name the cloud to make ehos-office in with --provider aws, gcp, oci, ovh; EHOS " <>
                  "does not choose one for you. The server stays there: every later command " <>
                  "reads it from the installation"}
    end
  end

  describe "adopt/1 on Oracle Cloud" do
    test "imports each resource, without the VCN's defaults, and reads port 53 and the key", %{
      opts: opts,
      dir: dir
    } do
      mock_oci(oci_account())
      mock_tofu([])

      assert {:ok, %Report{values: [{"Imported", imported} | _], warnings: [@found_warning]}} =
               Server.adopt([provider: "oci"] ++ opts)

      assert imported ==
               "oci_core_vcn.this, oci_core_internet_gateway.this, oci_core_route_table.this, " <>
                 "oci_core_security_list.this, oci_core_subnet.this, oci_core_instance.server, " <>
                 "oci_core_public_ip.server"

      assert dir |> Path.join("server.tfvars.json") |> File.read!() |> Jason.decode!() == %{
               "name" => "office",
               "tenancy_ocid" => @tenancy,
               "region" => "eu-frankfurt-1",
               "oci_profile" => "DEFAULT",
               "availability_domain" => 2,
               "ocpus" => 4,
               "memory_gbs" => 24,
               "ssh_public_key" => @key,
               "ssh_from" => ["192.0.2.10/32"],
               "public_certificates" => true
             }

      # The profile that read the account is not the one `up` changes the server with.
      assert dir |> Path.join("installation.json") |> File.read!() |> Jason.decode!() == %{
               "provider" => "oci",
               "tenancy_ocid" => @tenancy,
               "region" => "eu-frankfurt-1",
               "ssh_key" => "~/office_owner"
             }

      assert tofu_calls() == [
               "init",
               "import oci_core_vcn.this ocid.vcn",
               "import oci_core_internet_gateway.this ocid.igw",
               "import oci_core_route_table.this ocid.rt",
               "import oci_core_security_list.this ocid.sl",
               "import oci_core_subnet.this ocid.subnet",
               "import oci_core_instance.server ocid.instance",
               "import oci_core_public_ip.server ocid.ip",
               "state pull",
               "state push",
               "plan",
               "show",
               "apply"
             ]
    end

    test "records the VNIC without a public IP of its own when that IP is the reserved one", %{
      opts: opts,
      dir: dir
    } do
      mock_oci(oci_account())
      mock_tofu([])

      assert {:ok, %Report{}} = Server.adopt([provider: "oci"] ++ opts)

      assert_received {:pushed, pushed, 0o600}
      {:ok, expected} = Adopt.kept_address(imported_state())
      assert pushed == expected
      refute File.exists?(Path.join(dir, "adopt.tfstate"))
    end

    test "leaves the state as imported when the VNIC's public IP is an ephemeral one", %{
      opts: opts
    } do
      mock_oci(oci_account())
      mock_tofu(state: imported_state(lifetime: "EPHEMERAL"))

      assert {:ok, %Report{}} = Server.adopt([provider: "oci"] ++ opts)

      refute_received {:pushed, _state, _mode}
      assert "state push" not in tofu_calls()
    end

    test "refuses a plan that would take the reserved address, and keeps nothing", %{
      opts: opts,
      dir: dir
    } do
      mock_oci(oci_account())

      mock_tofu(
        plan: [
          {"oci_core_instance.server", ["update"],
           %{
             "public_ip" => "203.0.113.20",
             "create_vnic_details" => [%{"assign_public_ip" => "true"}]
           }, %{"create_vnic_details" => [%{"assign_public_ip" => "false"}]}},
          {"oci_core_public_ip.server", ["no-op"], %{"ip_address" => "203.0.113.20"},
           %{"ip_address" => "203.0.113.20"}}
        ]
      )

      assert Server.adopt([provider: "oci"] ++ opts) ==
               {:error,
                "ehosctl wrote nothing. With the new state, the next `up` would take the " <>
                  "reserved public address from ehos-office, and the provider would delete it:\n" <>
                  "  - oci_core_instance.server (create_vnic_details)\n" <>
                  "The server is not as the module of this release makes it. Compare the " <>
                  "instance's VNIC and the reserved public IP with the module"}

      assert File.ls!(dir) == []
    end

    test "removes the state in plain text when the push stops with an exception", %{
      opts: opts,
      dir: dir
    } do
      mock_oci(oci_account())
      mock_tofu(raising: "push")

      assert_raise RuntimeError, "push stopped", fn -> Server.adopt([provider: "oci"] ++ opts) end
      refute File.exists?(Path.join(dir, "adopt.tfstate"))
    end

    test "refuses when the corrected state cannot be pushed, and keeps nothing", %{
      opts: opts,
      dir: dir
    } do
      mock_oci(oci_account())
      mock_tofu(failing: "push")

      assert Server.adopt([provider: "oci"] ++ opts) ==
               {:error,
                %EhosPlatform.Failure{
                  said: "`tofu state push` failed with exit status 1.",
                  tool_output: [
                    {"tofu state push", "Error: Cannot import non-existent remote object"}
                  ]
                }}

      assert File.ls!(dir) == []
    end

    test "lists each compartment under the root that is not deleted, where a person can add", %{
      opts: opts
    } do
      account = oci_account()

      compartments = [
        %{"id" => "ocid.child", "lifecycle-state" => "ACTIVE"},
        %{"id" => "ocid.leaving", "lifecycle-state" => "DELETING"},
        %{"id" => "ocid.deleted", "lifecycle-state" => "DELETED"}
      ]

      nsg = %{
        "id" => "ocid.nsg",
        "display-name" => "ssh",
        "lifecycle-state" => "AVAILABLE",
        "compartment-id" => "ocid.child"
      }

      gone = %{nsg | "id" => "ocid.nsg.gone", "compartment-id" => "ocid.deleted"}
      kept = %{nsg | "id" => "ocid.nsg.kept", "compartment-id" => "ocid.leaving"}

      other = %{
        "instance-id" => "ocid.other",
        "subnet-id" => "ocid.subnet",
        "lifecycle-state" => "ATTACHED",
        "compartment-id" => "ocid.child"
      }

      mock_oci(%{
        account
        | compartments: compartments,
          nsgs: [nsg, gone, kept],
          attachments: account.attachments ++ [other]
      })

      assert Server.adopt([provider: "oci"] ++ opts) ==
               refused([
                 "ssh (ocid.nsg)",
                 "ssh (ocid.nsg.kept)",
                 "an instance on the subnet (ocid.other)"
               ])
    end

    test "names the policy that lets the user list the compartments when the list fails", %{
      opts: opts
    } do
      mock_oci(%{oci_account() | failing: @tenancy})

      assert Server.adopt([provider: "oci"] ++ opts) ==
               {:error,
                %EhosPlatform.Failure{
                  said:
                    "`oci` failed with exit status 1. `adopt` could not list the compartments " <>
                      "of the tenancy." <> @oci_rights,
                  tool_output: [{"oci", "ServiceError: NotAuthorizedOrNotFound"}]
                }}
    end

    test "names the compartment whose list fails, and the policy that lets the user read it", %{
      opts: opts
    } do
      account = oci_account()

      mock_oci(%{
        account
        | compartments: [%{"id" => "ocid.closed", "lifecycle-state" => "ACTIVE"}],
          failing: "ocid.closed"
      })

      assert Server.adopt([provider: "oci"] ++ opts) ==
               {:error,
                %EhosPlatform.Failure{
                  said:
                    "`oci` failed with exit status 1. It failed in the compartment ocid.closed. " <>
                      "`adopt` reads the network and compute resources of every compartment of " <>
                      "the tenancy." <> @oci_rights,
                  tool_output: [{"oci", "ServiceError: NotAuthorizedOrNotFound"}]
                }}
    end

    test "names no policy when the compartment list fails with nothing printed", %{opts: opts} do
      mock_oci(%{oci_account() | failing: @tenancy} |> Map.put(:failing_says, ""))

      assert Server.adopt([provider: "oci"] ++ opts) ==
               {:error, "`oci` failed with exit status 1."}
    end

    test "names the compartment, and no policy, when its list fails with nothing printed", %{
      opts: opts
    } do
      account = oci_account()

      mock_oci(
        %{
          account
          | compartments: [%{"id" => "ocid.closed", "lifecycle-state" => "ACTIVE"}],
            failing: "ocid.closed"
        }
        |> Map.put(:failing_says, "")
      )

      assert Server.adopt([provider: "oci"] ++ opts) ==
               {:error,
                "`oci` failed with exit status 1. It failed in the compartment ocid.closed."}
    end

    test "refuses two VCNs of the same name", %{opts: opts} do
      account = oci_account()
      vcn = hd(account.vcns)
      mock_oci(%{account | vcns: [vcn, %{vcn | "id" => "ocid.vcn2"}]})

      assert Server.adopt([provider: "oci"] ++ opts) ==
               refused(["ehos-office (ocid.vcn)", "ehos-office (ocid.vcn2)"])
    end

    test "counts no terminated instance, and refuses a route table the module does not make", %{
      opts: opts
    } do
      account = oci_account()
      gone = %{hd(account.instances) | "id" => "ocid.gone", "lifecycle-state" => "TERMINATED"}
      extra = %{"id" => "ocid.rt2", "display-name" => "by hand", "lifecycle-state" => "AVAILABLE"}

      mock_oci(%{
        account
        | instances: [gone | account.instances],
          tables: account.tables ++ [extra]
      })

      assert Server.adopt([provider: "oci"] ++ opts) ==
               refused(["ehos-office (ocid.rt)", "by hand (ocid.rt2)"])
    end

    test "refuses a network security group in the VCN, and an instance on its subnet", %{
      opts: opts
    } do
      account = oci_account()
      nsg = %{"id" => "ocid.nsg", "display-name" => "ssh", "lifecycle-state" => "AVAILABLE"}

      other = %{
        "instance-id" => "ocid.other",
        "subnet-id" => "ocid.subnet",
        "lifecycle-state" => "ATTACHED"
      }

      mock_oci(%{account | nsgs: [nsg], attachments: account.attachments ++ [other]})

      assert Server.adopt([provider: "oci"] ++ opts) ==
               refused(["ssh (ocid.nsg)", "an instance on the subnet (ocid.other)"])
    end

    test "refuses a VNIC of the server on a subnet that the module does not make", %{opts: opts} do
      account = oci_account()

      second = %{
        "instance-id" => "ocid.instance",
        "subnet-id" => "ocid.theirs",
        "lifecycle-state" => "ATTACHED"
      }

      mock_oci(%{account | attachments: account.attachments ++ [second]})

      assert Server.adopt([provider: "oci"] ++ opts) ==
               refused(["a VNIC of the server on another subnet (ocid.theirs)"])
    end

    test "refuses a second VNIC of the server on its subnet", %{opts: opts} do
      account = oci_account()

      second = %{
        "id" => "ocid.va2",
        "instance-id" => "ocid.instance",
        "subnet-id" => "ocid.subnet",
        "lifecycle-state" => "ATTACHED"
      }

      mock_oci(%{account | attachments: account.attachments ++ [second]})

      assert Server.adopt([provider: "oci"] ++ opts) ==
               refused([
                 "a VNIC of the server on the subnet (ocid.va1)",
                 "a VNIC of the server on the subnet (ocid.va2)"
               ])
    end

    test "counts no detached attachment of an instance made before", %{opts: opts} do
      account = oci_account()

      detached = %{
        "instance-id" => "ocid.old",
        "subnet-id" => "ocid.subnet",
        "lifecycle-state" => "DETACHED"
      }

      mock_oci(%{account | attachments: account.attachments ++ [detached]})
      mock_tofu([])

      assert {:ok, %Report{}} = Server.adopt([provider: "oci"] ++ opts)
    end

    test "counts every rule that lets SSH in among the addresses SSH admits", %{
      opts: opts,
      dir: dir
    } do
      account = oci_account()
      [list] = Enum.filter(account.lists, &(&1["id"] == "ocid.sl"))

      wide =
        Map.update!(list, "ingress-security-rules", fn rules ->
          rules ++
            [
              %{"source" => "203.0.113.9/32", "protocol" => "all"},
              %{
                "source" => "198.51.100.0/24",
                "protocol" => "6",
                "tcp-options" => %{"destination-port-range" => %{"min" => 20, "max" => 30}}
              },
              %{"source" => "198.51.100.77/32", "protocol" => "6"},
              %{"source" => "192.0.2.10/32", "protocol" => "all"},
              %{"source" => "0.0.0.0/0", "protocol" => "1"}
            ]
        end)

      mock_oci(%{account | lists: [hd(account.lists), wide]})
      mock_tofu([])

      assert {:ok, _report} = Server.adopt([provider: "oci"] ++ opts)

      assert dir
             |> Path.join("server.tfvars.json")
             |> File.read!()
             |> Jason.decode!()
             |> Map.get("ssh_from") == [
               "192.0.2.10/32",
               "203.0.113.9/32",
               "198.51.100.0/24",
               "198.51.100.77/32"
             ]
    end

    test "refuses a rule that lets SSH in from the whole internet, naming its source", %{
      opts: opts
    } do
      account = oci_account()
      [list] = Enum.filter(account.lists, &(&1["id"] == "ocid.sl"))

      open =
        Map.update!(
          list,
          "ingress-security-rules",
          &(&1 ++ [%{"source" => "0.0.0.0/0", "protocol" => "all"}])
        )

      mock_oci(%{account | lists: [hd(account.lists), open]})

      assert Server.adopt([provider: "oci"] ++ opts) ==
               {:error,
                "ehosctl wrote nothing. The firewall of the server admits SSH from " <>
                  "192.0.2.10/32, 0.0.0.0/0, which the module refuses: the source 0.0.0.0/0 " <>
                  "admits the whole internet; give the addresses SSH comes from. Give the " <>
                  "addresses that it should admit with --ssh-from"}
    end

    test "shows no comment of the key that a terminal would act on", %{opts: opts} do
      account = oci_account()
      [instance] = account.instances

      marked =
        put_in(
          instance,
          ["extended-metadata", "ehos-provisioning-key"],
          "ssh-ed25519 AAAAold \e]0;owner\a"
        )

      mock_oci(%{account | instances: [marked]})
      mock_tofu([])

      assert {:ok, %Report{values: [_imported, _admitted, key]}} =
               Server.adopt([provider: "oci"] ++ opts)

      assert key == {"Provisioning key", "ssh-ed25519"}
    end

    test "refuses a key in the metadata that is not one SSH public key", %{opts: opts, dir: dir} do
      account = oci_account()
      [instance] = account.instances
      broken = put_in(instance, ["extended-metadata", "ehos-provisioning-key"], "ssh-ed25519")
      mock_oci(%{account | instances: [broken]})

      assert Server.adopt([provider: "oci"] ++ opts) ==
               {:error,
                "The key in the metadata of the instance does not hold an SSH public key: a " <>
                  "type and a key in base64, such as `ssh-ed25519 AAAAC3Nza…`"}

      refute File.exists?(Path.join(dir, "server.tfvars.json"))
    end

    test "reads an empty list where the CLI prints only a warning", %{opts: opts} do
      account = oci_account()
      mock_oci(%{account | public_ips: :warning})

      assert Server.adopt([provider: "oci"] ++ opts) ==
               {:error,
                "ehosctl wrote nothing. The cloud account does not hold the server as its " <>
                  "module makes it.\n" <>
                  "The module makes these, and the account does not have them:\n" <>
                  "  - oci_core_public_ip.server (ehos-office)\n" <>
                  "Compare them with the audit log of the account. Remove or rename what " <>
                  "nobody made for the installation, then run `adopt` again"}
    end
  end

  describe "kept_address/1" do
    test "records the VNIC without a public IP of its own, one serial later" do
      state = imported_state()

      assert Adopt.kept_address(state) ==
               {:ok,
                %{
                  state
                  | "serial" => 9,
                    "resources" =>
                      List.update_at(
                        state["resources"],
                        1,
                        &put_in(
                          &1,
                          ["instances", Access.at(0), "attributes", "create_vnic_details"],
                          [
                            %{
                              "assign_public_ip" => "false",
                              "assign_private_dns_record" => true,
                              "hostname_label" => "ehos",
                              "subnet_id" => "ocid.subnet"
                            }
                          ]
                        )
                      )
                }}
    end

    test "leaves a state whose VNIC has no public IP of its own" do
      assert Adopt.kept_address(imported_state(assign_public_ip: "false")) == :unchanged
    end

    test "leaves a state whose VNIC has an ephemeral public IP, which the next up removes" do
      assert Adopt.kept_address(imported_state(lifetime: "EPHEMERAL")) == :unchanged
    end

    test "leaves a state whose reserved IP is not the VNIC's" do
      state =
        put_in(
          imported_state(),
          ["resources", Access.at(2), "instances", Access.at(0), "attributes", "ip_address"],
          "198.51.100.4"
        )

      assert Adopt.kept_address(state) == :unchanged
    end

    test "leaves what is not a state" do
      assert Adopt.kept_address(%{"resources" => "none"}) == :unchanged
    end
  end

  describe "known/2" do
    test "accepts a module that makes the resources adopt finds", %{src: src} do
      for provider <- ["gcp", "oci"] do
        {:ok, parsed} = EhosPlatform.Server.Provider.parse(provider)
        assert Adopt.known(parsed, Source.resources(Source.checkout(src), provider)) == :ok
      end
    end
  end

  defp write_module(src, provider, contents) do
    module = Path.join([src, "deploy/tofu", provider])
    File.mkdir_p!(module)
    File.write!(Path.join(module, "main.tf"), contents)
  end

  defp gcp_account do
    network = "#{@compute}/global/networks/ehos-office"

    %{
      networks: [%{"name" => "ehos-office", "selfLink" => network}],
      subnets: [
        %{
          "name" => "ehos-office",
          "network" => network,
          "region" => "#{@compute}/regions/europe-west3",
          "selfLink" => "#{@compute}/regions/europe-west3/subnetworks/ehos-office"
        },
        %{
          "name" => "default",
          "network" => "#{@compute}/global/networks/default",
          "region" => "#{@compute}/regions/europe-west3"
        }
      ],
      firewalls: [
        firewall("ehos-office-ssh", ["192.0.2.10/32"]),
        firewall("ehos-office-web", ["0.0.0.0/0"]),
        %{
          "name" => "default-allow-ssh",
          "network" => "#{@compute}/global/networks/default",
          "sourceRanges" => ["0.0.0.0/0"]
        }
      ],
      addresses: [
        %{
          "name" => "ehos-office",
          "region" => "#{@compute}/regions/europe-west3",
          "selfLink" => "#{@compute}/regions/europe-west3/addresses/ehos-office"
        }
      ],
      instances: [instance("europe-west3-b")],
      effective: %{"firewalls" => []},
      zones:
        for zone <- ["europe-west3-c", "europe-west3-a", "europe-west3-b", "europe-west1-b"] do
          region = String.replace(zone, ~r/-[a-z]\z/, "")
          %{"name" => zone, "region" => "#{@compute}/regions/#{region}"}
        end
    }
  end

  defp firewall(name, sources) do
    %{
      "name" => name,
      "network" => "#{@compute}/global/networks/ehos-office",
      "sourceRanges" => sources,
      "selfLink" => "#{@compute}/global/firewalls/#{name}"
    }
  end

  defp instance(zone) do
    %{
      "name" => "ehos-office",
      "zone" => "#{@compute}/zones/#{zone}",
      "machineType" => "#{@compute}/zones/#{zone}/machineTypes/e2-standard-4",
      "networkInterfaces" => [%{"network" => "#{@compute}/global/networks/ehos-office"}],
      "metadata" => %{
        "items" => [
          %{"key" => "ssh-keys", "value" => "ubuntu:#{@key}"},
          %{"key" => "block-project-ssh-keys", "value" => "TRUE"}
        ]
      },
      "selfLink" => "#{@compute}/zones/#{zone}/instances/ehos-office"
    }
  end

  defp oci_account do
    live = %{"lifecycle-state" => "AVAILABLE"}

    %{
      compartments: [],
      failing: nil,
      vcns: [
        Map.merge(live, %{
          "id" => "ocid.vcn",
          "display-name" => "ehos-office",
          "default-route-table-id" => "ocid.rt.default",
          "default-security-list-id" => "ocid.sl.default"
        })
      ],
      gateways: [Map.merge(live, %{"id" => "ocid.igw", "display-name" => "ehos-office"})],
      tables: [
        Map.merge(live, %{"id" => "ocid.rt.default", "display-name" => "Default Route Table"}),
        Map.merge(live, %{"id" => "ocid.rt", "display-name" => "ehos-office"})
      ],
      lists: [
        Map.merge(live, %{"id" => "ocid.sl.default", "display-name" => "Default Security List"}),
        Map.merge(live, %{
          "id" => "ocid.sl",
          "display-name" => "ehos-office",
          "ingress-security-rules" => [
            tcp_rule("192.0.2.10/32", 22),
            tcp_rule("0.0.0.0/0", 443),
            %{
              "source" => "0.0.0.0/0",
              "protocol" => "17",
              "udp-options" => %{"destination-port-range" => %{"min" => 53, "max" => 53}}
            }
          ]
        })
      ],
      subnets: [Map.merge(live, %{"id" => "ocid.subnet", "display-name" => "ehos-office"})],
      nsgs: [],
      attachments: [
        %{
          "id" => "ocid.va1",
          "instance-id" => "ocid.instance",
          "subnet-id" => "ocid.subnet",
          "lifecycle-state" => "ATTACHED"
        }
      ],
      instances: [
        %{
          "id" => "ocid.instance",
          "display-name" => "ehos-office",
          "lifecycle-state" => "RUNNING",
          "availability-domain" => "Uocm:EU-FRANKFURT-1-AD-3",
          "shape-config" => %{"ocpus" => 4.0, "memory-in-gbs" => 24.0},
          "metadata" => %{"ssh_authorized_keys" => "ssh-ed25519 AAAAfirst"},
          "extended-metadata" => %{"ehos-provisioning-key" => @key}
        }
      ],
      public_ips: [
        %{"id" => "ocid.ip", "display-name" => "ehos-office", "lifecycle-state" => "ASSIGNED"}
      ],
      domains: for(n <- 1..3, do: %{"name" => "Uocm:EU-FRANKFURT-1-AD-#{n}"})
    }
  end

  defp tcp_rule(source, port) do
    %{
      "source" => source,
      "protocol" => "6",
      "tcp-options" => %{"destination-port-range" => %{"min" => port, "max" => port}}
    }
  end

  # The tofu subcommands run, each import with its address and id.
  defp tofu_calls do
    for {args, _env} <- tofu_runs() do
      case Enum.drop_while(args, &String.starts_with?(&1, "-")) do
        ["import" | rest] ->
          Enum.join(["import" | Enum.reject(rest, &String.starts_with?(&1, "-"))], " ")

        ["state", command | _] ->
          "state #{command}"

        [command | _] ->
          command
      end
    end
  end

  defp tofu_runs do
    receive do
      {:tofu, args, env} -> [{args, env} | tofu_runs()]
    after
      0 -> []
    end
  end

  defp gcloud_only("gcloud", args, env), do: gcloud(args, env)

  defp gcloud(args, _env), do: {Jason.encode!(Process.get(:gcloud).(args)), 0}

  defp mock_gcloud(account) do
    Process.put(:gcloud, fn
      ["compute", "networks", "subnets", "list" | _] ->
        account.subnets

      ["compute", "networks", "list" | _] ->
        account.networks

      ["compute", "firewall-rules", "list" | _] ->
        account.firewalls

      ["compute", "addresses", "list" | _] ->
        account.addresses

      ["compute", "instances", "list" | _] ->
        account.instances

      ["compute", "zones", "list" | _] ->
        account.zones

      [
        "compute",
        "network-firewall-policies",
        "get-effective-firewalls",
        "--network",
        "ehos-office",
        "--region",
        "europe-west3" | _
      ] ->
        account.effective
    end)
  end

  # Each list of Oracle's CLI, by its service and kind, and the key of the account that answers it;
  # a kind with no key answers an empty list.
  @oci_lists %{
    {"network", "nsg"} => :nsgs,
    {"compute", "vnic-attachment"} => :attachments,
    {"network", "vcn"} => :vcns,
    {"network", "internet-gateway"} => :gateways,
    {"network", "route-table"} => :tables,
    {"network", "security-list"} => :lists,
    {"network", "subnet"} => :subnets,
    {"compute", "instance"} => :instances,
    {"network", "public-ip"} => :public_ips,
    {"iam", "availability-domain"} => :domains,
    {"iam", "compartment"} => :compartments
  }

  defp mock_oci(account) do
    failing = Map.get(account, :failing)

    stub(CommandRunnerMock, :run, fn "oci",
                                     [
                                       "--config-file",
                                       _config,
                                       "--profile",
                                       "DEFAULT",
                                       "--region",
                                       "eu-frankfurt-1",
                                       "--output",
                                       "json" | args
                                     ] ->
      [service, kind, "list" | rest] = args
      items = Map.get(account, Map.get(@oci_lists, {service, kind}), [])
      # Each item is in the root compartment unless it names another.
      compartment = rest |> Enum.drop_while(&(&1 != "--compartment-id")) |> Enum.at(1)

      # The compartments of the whole tree, not the root's children alone.
      if kind == "compartment",
        do:
          assert(
            rest == ["--compartment-id", @tenancy, "--compartment-id-in-subtree", "true", "--all"]
          )

      case items do
        _items when compartment == failing ->
          {Map.get(account, :failing_says, "ServiceError: NotAuthorizedOrNotFound"), 1}

        :warning ->
          {"WARNING: Permissions on the config file are too open\n", 0}

        items ->
          in_it = Enum.filter(items, &(Map.get(&1, "compartment-id", @tenancy) == compartment))
          {Jason.encode!(%{"data" => in_it}), 0}
      end
    end)
  end

  defp refused(more),
    do:
      {:error,
       "ehosctl wrote nothing. The cloud account does not hold the server as its module makes " <>
         "it.\nThe account has these too, and the module does not make them:\n" <>
         Enum.map_join(more, "", &"  - #{&1}\n") <>
         "Compare them with the audit log of the account. Remove or rename what nobody made " <>
         "for the installation, then run `adopt` again"}

  # OpenTofu: each run is sent to the test; `show` prints a plan of `plan`'s changes, `state pull`
  # prints `state` (by default the import's), `state push` sends the file it pushes and its mode,
  # a run with `failing` among its arguments fails, and one with `raising` raises.
  defp mock_tofu(opts) do
    changes = Keyword.get(opts, :plan, [])
    failing = Keyword.get(opts, :failing)
    state = Keyword.get(opts, :state, imported_state())
    raising = Keyword.get(opts, :raising)

    stub(CommandRunnerMock, :run_env, fn
      "gcloud", args, env ->
        gcloud(args, env)

      "tofu", ["-chdir=" <> _module | args], env ->
        send(self(), {:tofu, args, env})

        cond do
          failing != nil and failing in args ->
            {"Error: Cannot import non-existent remote object", 1}

          raising != nil and raising in args ->
            raise "push stopped"

          "show" in args ->
            {Jason.encode!(%{"resource_changes" => Enum.map(changes, &resource_change/1)}), 0}

          "pull" in args ->
            {Jason.encode!(state), 0}

          "push" in args ->
            pushed = Enum.find(args, &String.ends_with?(&1, ".tfstate"))
            %File.Stat{mode: mode} = File.stat!(pushed)

            send(
              self(),
              {:pushed, pushed |> File.read!() |> Jason.decode!(), Bitwise.band(mode, 0o777)}
            )

            {"", 0}

          true ->
            {"", 0}
        end
    end)
  end

  # The state that `tofu state pull` prints after the import of a server that eh-os's module made
  # with a reserved public IP: the provider reads the VNIC as having a public IP of its own. Each
  # resource keeps the attributes that matter here, as the provider writes them.
  defp imported_state(opts \\ []) do
    assign = Keyword.get(opts, :assign_public_ip, "true")
    lifetime = Keyword.get(opts, :lifetime, "RESERVED")

    %{
      "version" => 4,
      "terraform_version" => "1.13.1",
      "serial" => 8,
      "lineage" => "a1b2c3d4-0000-4000-8000-000000000000",
      "outputs" => %{},
      "resources" => [
        %{
          "mode" => "data",
          "type" => "oci_core_vnic_attachments",
          "name" => "server",
          "provider" => "provider[\"registry.opentofu.org/oracle/oci\"]",
          "instances" => [%{"schema_version" => 0, "attributes" => %{"id" => "attachments"}}]
        },
        %{
          "mode" => "managed",
          "type" => "oci_core_instance",
          "name" => "server",
          "provider" => "provider[\"registry.opentofu.org/oracle/oci\"]",
          "instances" => [
            %{
              "schema_version" => 0,
              "attributes" => %{
                "id" => "ocid.instance",
                "display_name" => "ehos-office",
                "public_ip" => "203.0.113.20",
                "private_ip" => "10.0.1.2",
                "create_vnic_details" => [
                  %{
                    "assign_public_ip" => assign,
                    "assign_private_dns_record" => true,
                    "hostname_label" => "ehos",
                    "subnet_id" => "ocid.subnet"
                  }
                ]
              },
              "sensitive_attributes" => []
            }
          ]
        },
        %{
          "mode" => "managed",
          "type" => "oci_core_public_ip",
          "name" => "server",
          "provider" => "provider[\"registry.opentofu.org/oracle/oci\"]",
          "instances" => [
            %{
              "schema_version" => 0,
              "attributes" => %{
                "id" => "ocid.ip",
                "display_name" => "ehos-office",
                "ip_address" => "203.0.113.20",
                "lifetime" => lifetime,
                "private_ip_id" => "ocid.privateip"
              },
              "sensitive_attributes" => []
            }
          ]
        }
      ]
    }
  end

  defp resource_change({address, actions}),
    do: %{"address" => address, "change" => %{"actions" => actions}}

  defp resource_change({address, actions, before, after_}),
    do: %{
      "address" => address,
      "change" => %{"actions" => actions, "before" => before, "after" => after_}
    }
end
