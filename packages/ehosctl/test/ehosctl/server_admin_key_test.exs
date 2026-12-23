defmodule Ehosctl.ServerAdminKeyTest do
  # `ehosctl server admin key` (T-45): the person's SSH key for one installation, made at their
  # terminal when it is not there. Not async: capture_io(:stderr) captures stderr for every
  # process.
  use Ehosctl.Case, async: false

  alias EhosPlatform.Server.AuthorizedKeys

  doctest Ehosctl.ServerAdminKey

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    stub_home(dir)
    Hammox.stub(Ehosctl.OSMock, :find_executable, fn "ssh-keygen" -> "/usr/bin/ssh-keygen" end)
    %{key: Path.join(dir, ".ssh/ehos_office_admin")}
  end

  test "makes the key at the terminal, and prints its public key and fingerprint", %{key: key} do
    line = public_line()

    Hammox.expect(Ehosctl.RunnerMock, :foreground, fn "/usr/bin/ssh-keygen", args, [] ->
      assert args == ["-t", "ed25519", "-f", key, "-C", "ehos-office-admin"]
      File.write!(key, "private")
      File.write!(key <> ".pub", line <> "\n")
      0
    end)

    assert ehosctl(~w(server admin key --installation office), []) ==
             {0,
              """
              ✓ You have a new SSH key for the installation office: ~/.ssh/ehos_office_admin.
                Public key    ~/.ssh/ehos_office_admin.pub
                Fingerprint   #{fingerprint(line)}

              The public key, which you can also send as this line:
                #{line}

              Send the public key to the installation administrator who gives you the installation. Tell them the fingerprint by another channel, such as a call, so that they can compare it.

              They add you to the server and export the installation to you. NAME is your name as an installation administrator:
                ehosctl server admin add NAME --public-key ehos_office_admin.pub --installation office
                ehosctl server export --installation office --to ehos_office_admin.pub

              The private key stays on this computer. Do not send it.
              """, ""}

    assert File.stat!(Path.dirname(key)).mode |> Bitwise.band(0o777) == 0o700
  end

  test "prints a key that is there, and makes none", %{key: key} do
    line = write_key(key)

    {0, stdout, ""} = ehosctl(~w(server admin key --installation office --json), [])

    assert JSON.decode!(stdout) == %{
             "installation" => "office",
             "private_key" => "~/.ssh/ehos_office_admin",
             "public_key_file" => "~/.ssh/ehos_office_admin.pub",
             "public_key" => line,
             "fingerprint" => fingerprint(line),
             "made" => false
           }
  end

  test "says how to write the public key when only the private key is there", %{key: key} do
    File.mkdir_p!(Path.dirname(key))
    File.write!(key, "private")

    {code, "", stderr} = ehosctl(~w(server admin key --installation office), [])

    assert code == Ehosctl.Output.code(:failed)
    assert stderr =~ "~/.ssh/ehos_office_admin is there, but ~/.ssh/ehos_office_admin.pub is not."
    assert stderr =~ "ssh-keygen -y -f #{key} > ~/.ssh/ehos_office_admin.pub"
  end

  test "refuses a key that is not ssh-ed25519", %{key: key} do
    File.mkdir_p!(Path.dirname(key))
    File.write!(key, "private")
    File.write!(key <> ".pub", ecdsa_line())

    {code, "", stderr} = ehosctl(~w(server admin key --installation office), [])

    assert code == Ehosctl.Output.code(:failed)

    assert stderr =~
             "~/.ssh/ehos_office_admin is a key of the type ecdsa-sha2-nistp256. An installation can be " <>
               "exported only to an ssh-ed25519 key."
  end

  test "says that ssh-keygen failed, and prints no key", %{key: key} do
    Hammox.expect(Ehosctl.RunnerMock, :foreground, fn _ssh_keygen, _args, [] -> 1 end)

    {code, "", stderr} = ehosctl(~w(server admin key --installation office), [])

    assert code == Ehosctl.Output.code(:failed)
    assert stderr =~ "ssh-keygen stopped with status 1. ~/.ssh/ehos_office_admin was not made."
    refute File.exists?(key)
  end

  test "refuses a name that cannot be an installation's, and makes nothing" do
    {code, "", stderr} = ehosctl(["server", "admin", "key", "--installation", "Office!"], [])

    assert code == Ehosctl.Output.code(:invalid)
    assert stderr =~ ~s("Office!" cannot be the name of an installation)
  end

  defp write_key(key) do
    line = public_line()
    File.mkdir_p!(Path.dirname(key))
    File.write!(key, "private")
    File.write!(key <> ".pub", line <> "\n")
    line
  end

  defp public_line do
    {public, _private} = :crypto.generate_key(:eddsa, :ed25519)
    blob = <<11::32, "ssh-ed25519", 32::32, public::binary>>
    "ssh-ed25519 #{Base.encode64(blob)} ehos-office-admin"
  end

  defp ecdsa_line do
    {<<4, _xy::binary-size(64)>> = point, _private} = :crypto.generate_key(:ecdh, :prime256v1)
    blob = <<19::32, "ecdsa-sha2-nistp256", 8::32, "nistp256", 65::32, point::binary>>
    "ecdsa-sha2-nistp256 #{Base.encode64(blob)}"
  end

  defp fingerprint(line) do
    [type, blob | _comment] = String.split(line)
    AuthorizedKeys.fingerprint({type, blob})
  end
end
