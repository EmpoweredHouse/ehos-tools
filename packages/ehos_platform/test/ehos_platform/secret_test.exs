defmodule EhosPlatform.SecretTest do
  use ExUnit.Case, async: true

  alias EhosPlatform.Secret

  doctest Secret

  @share "https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#share-an-installation-with-another-installation-administrator"
  @openbao "https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#backing-up-and-restoring-openbao"
  @second_factor "https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#back-up-the-key-of-second-factors"
  @pseudonym "https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#back-up-the-pseudonym-key-of-the-role-ei"

  test "has the kinds of secret of the inventory on ehos-tools#1013, each with a label, a weight and a keeper" do
    assert Secret.kinds() == [
             :state_passphrase,
             :encrypted_state,
             :ssh_key,
             :shared_ssh_key,
             :kubeconfig,
             :k3s_kubeconfig,
             :ca_key,
             :ca_certificate,
             :acme_account_key,
             :acme_dns_account,
             :pull_credential,
             :smtp_password,
             :github_app_client_secret,
             :openbao_key,
             :second_factor_key,
             :ei_pseudonym_key,
             :ei_key_file,
             :console_tls_key,
             :refresh_token,
             :cached_credentials,
             :printed_credential,
             :data_session_password,
             :invitation_link,
             :external_database_role,
             :application_secret,
             :trusted_ca
           ]

    for kind <- Secret.kinds() do
      assert Secret.label(kind) =~ ~r/^\S/
      assert Secret.weight(kind) =~ ~r/^[A-Z].*\.$/

      assert Secret.keeper(kind) in [
               :shared,
               :shared_and_owner,
               :owner,
               :own,
               :one_person,
               :cluster,
               :none,
               :public
             ]
    end
  end

  test "labels each kind with a name of its own" do
    assert Map.new(Secret.kinds(), &{&1, Secret.label(&1)}) == %{
             state_passphrase: "State passphrase",
             encrypted_state: "Encrypted state",
             ssh_key: "SSH key",
             shared_ssh_key: "Shared SSH key",
             kubeconfig: "Kubeconfig",
             k3s_kubeconfig: "Kubeconfig of k3s",
             ca_key: "CA key",
             ca_certificate: "CA",
             acme_account_key: "Let's Encrypt account key",
             acme_dns_account: "acme-dns account",
             pull_credential: "Pull credential",
             smtp_password: "SMTP password",
             github_app_client_secret: "GitHub App client secret",
             openbao_key: "OpenBao's key",
             second_factor_key: "Key of second factors",
             ei_pseudonym_key: "Pseudonym key",
             ei_key_file: "Key file",
             console_tls_key: "Console TLS key",
             refresh_token: "Sign-in",
             cached_credentials: "Cached credentials",
             printed_credential: "Credential",
             data_session_password: "Password",
             invitation_link: "Link",
             external_database_role: "Managing role",
             application_secret: "Application secret",
             trusted_ca: "Trusted CA"
           }
  end

  test "gives each kind the keeper of records T-30, T-36 and T-37" do
    keepers = Map.new(Secret.kinds(), &{&1, Secret.keeper(&1)})

    assert keepers == %{
             state_passphrase: :shared_and_owner,
             encrypted_state: :shared_and_owner,
             shared_ssh_key: :shared,
             openbao_key: :owner,
             second_factor_key: :owner,
             ei_pseudonym_key: :owner,
             ssh_key: :own,
             kubeconfig: :own,
             k3s_kubeconfig: :own,
             refresh_token: :own,
             pull_credential: :shared_and_owner,
             invitation_link: :one_person,
             ei_key_file: :one_person,
             ca_key: :cluster,
             acme_account_key: :cluster,
             acme_dns_account: :cluster,
             smtp_password: :cluster,
             github_app_client_secret: :cluster,
             external_database_role: :cluster,
             console_tls_key: :cluster,
             application_secret: :cluster,
             data_session_password: :none,
             printed_credential: :none,
             cached_credentials: :none,
             ca_certificate: :public,
             trusted_ca: :public
           }
  end

  test "warns on a run new for a secret that a person keeps, with the keeper's sentence and the guide" do
    assert warning(:state_passphrase) ==
             {"Without the state passphrase, ehosctl cannot change or remove the server.",
              "Keep it in the password manager that the installation administrators share, and give a copy to the recovery kit of the company that owns the installation.\nThe installation guide says how: " <>
                @share}

    assert warning(:encrypted_state) ==
             {"Without a current copy of the state, ehosctl cannot change or remove the server.",
              "Keep it in the password manager that the installation administrators share, and give a copy to the recovery kit of the company that owns the installation. " <>
                "Copy it again after each `ehosctl server up`.\nThe installation guide says how: " <>
                @share}

    assert warning(:openbao_key) ==
             {"Without OpenBao's key, nobody can read the secret values in OpenBao or in its snapshots.",
              "Give it to the recovery kit of the company that owns the installation. Do not keep it in the password manager that the installation administrators share. " <>
                "`ehosctl server recovery-kit` writes it in the encrypted file of the recovery kit. Keep it in another place than the snapshots. The command needs EHOS 0.48.0 or later. With an earlier one, first back up the key by hand, then upgrade EHOS.\nThe installation guide says how: " <>
                @openbao}

    assert warning(:second_factor_key) ==
             {"If you restore the governance database without the key of second factors, EHOS refuses every code from an app.",
              "Give it to the recovery kit of the company that owns the installation. Do not keep it in the password manager that the installation administrators share. " <>
                "`ehosctl server recovery-kit` writes it in the encrypted file of the recovery kit. Keep it in another place than the copies of the database: a person who has both can make the codes. " <>
                "If you named a Secret of your own for this key, make sure first that EHOS still uses that Secret.\nThe installation guide says how: " <>
                @second_factor}

    assert warning(:ei_pseudonym_key) ==
             {"If the pseudonym key is lost after a recipient has read, EHOS refuses every read of every recipient.",
              "Give it to the recovery kit of the company that owns the installation. Do not keep it in the password manager that the installation administrators share. " <>
                "`ehosctl server recovery-kit` writes it in the encrypted file of the recovery kit. " <>
                "Do not give it to a recipient: a person who has the key and a list of identifiers can tell who is behind each pseudonym. " <>
                "An earlier kit can hold another pseudonym key, and so can the Secret that the role used before, or an earlier revision of Helm. If one does, and nobody replaced that key on purpose, keep the role `ei` off until it is back. " <>
                "Without that key, EHOS refuses every read, or it takes the new key and each recipient gets new pseudonyms.\nThe installation guide says how: " <>
                @pseudonym}

    assert warning(:ei_key_file) ==
             {"The key file is a password for the person who connects the recipient: with it, a system reads what production applications export, until its key ends.",
              "Give it only to that person. Then remove it from this computer. " <>
                "EHOS gives it one time. If you lose it, remove the key and add another one."}

    assert warning(:shared_ssh_key) ==
             {"The shared SSH key gives a shell on the server, as root, to each person who holds it.",
              "Keep it in the password manager that the installation administrators share. " <>
                "Move to keys of your own: `ehosctl server admin add` for each person, then `ehosctl server admin remove shared`.\nThe installation guide says how: " <>
                @share}

    assert warning(:pull_credential) ==
             {"The cluster pulls the images of EHOS with this GitHub token until `ehosctl install` or `ehosctl upgrade` gives it another token.",
              "Keep it in the password manager that the installation administrators share, and give a copy to the recovery kit of the company that owns the installation. " <>
                "Use the token of a machine account, not a token of your own. Give the account access only to the packages of the installation. Anyone who may read Secrets in an environment can read the token.\n" <>
                "The installation guide says how: https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#a-token-for-the-cluster"}

    assert warning(:invitation_link) ==
             {"The link is a password: it signs in as that person one time, within 15 minutes.",
              "Give it only to that person."}
  end

  test "warns on a value the cluster keeps only when the run read it from a file" do
    assert warning(:external_database_role) == nil

    assert Secret.warning(%Secret{
             kind: :smtp_password,
             place: "ehos-system/ehos-smtp",
             read_from: "smtp.password"
           }) ==
             {"With the SMTP password, a person can send mail as the installation.",
              "The cluster now keeps a copy of the value from smtp.password. The file is yours to keep or remove."}

    assert Secret.warning(%Secret{
             kind: :external_database_role,
             place: "ehos-data/ehos-external-ledger",
             new?: true,
             read_from: "ledger.password"
           }) ==
             {"With the password of the managing role, a person can manage that database.",
              "The cluster now keeps a copy of the value from ledger.password. The file is yours to keep or remove."}
  end

  test "does not warn on a secret that ends with its session, that anyone may have, or that the run did not change" do
    for kind <- [
          :data_session_password,
          :printed_credential,
          :cached_credentials,
          :ca_certificate,
          :trusted_ca
        ],
        do: assert(warning(kind) == nil)

    for kind <- Secret.kinds(),
        do: assert(Secret.warning(%Secret{kind: kind, place: "here"}) == nil)
  end

  defp warning(kind), do: Secret.warning(%Secret{kind: kind, place: "here", new?: true})
end
