defmodule Ehosctl.LinkTest do
  # Not async: `ehosctl/2` captures stderr, which every process shares.
  use Ehosctl.Case, async: false

  alias Ehosctl.Config

  @moduletag :tmp_dir

  @shop "github.com/acme/shop"

  setup %{tmp_dir: dir} do
    :ok =
      Config.write(
        %Config{
          current: "dev",
          installations: %{
            "dev" => %{"url" => "http://ehos.localhost"},
            "staging" => %{"url" => "https://ehos.staging.example.com"}
          }
        },
        dir
      )

    here(@shop, nil)
    :ok
  end

  describe "link" do
    test "links the project to the installation --installation names", %{tmp_dir: dir} do
      assert ehosctl(["link", "--installation", "staging"], config_dir: dir) ==
               {0,
                "✓ The project github.com/acme/shop is linked to the installation staging.\n  " <>
                  "Each command in this project uses staging, unless you name another " <>
                  "installation.\n", ""}

      assert {:ok, %Config{current: "dev", links: %{@shop => "staging"}}} = Config.read(dir)
    end

    test "links it to the current installation without --installation, and says so in JSON",
         %{tmp_dir: dir} do
      {0, stdout, ""} = ehosctl(["link", "--json"], config_dir: dir)

      assert JSON.decode!(stdout) == %{"project" => @shop, "installation" => "dev"}
      assert {:ok, %Config{links: %{@shop => "dev"}}} = Config.read(dir)
    end

    test "replaces the link the project had", %{tmp_dir: dir} do
      {0, _stdout, ""} = ehosctl(["link"], config_dir: dir)
      {0, _stdout, ""} = ehosctl(["link", "--installation", "staging"], config_dir: dir)

      assert {:ok, %Config{links: %{@shop => "staging"}}} = Config.read(dir)
    end

    test "does not take local for the current installation, which an older ehosctl could make it",
         %{tmp_dir: dir} do
      :ok =
        Config.write(
          %Config{
            current: "local",
            installations: %{"local" => %{"url" => "https://ehos.localhost"}}
          },
          dir
        )

      assert {2, "", stderr} = ehosctl(["link"], config_dir: dir)
      assert stderr =~ "No installation is named or current."

      assert {0, stdout, ""} = ehosctl(["link", "--show"], config_dir: dir)

      assert stdout =~
               "Commands here use the current installation, and no installation is current."
    end

    test "runs as the refusal to make local current writes it", %{tmp_dir: dir} do
      {:ok, config} = Config.read(dir)
      :ok = config |> Config.put("local", Config.local_url()) |> Config.write(dir)

      assert {:error, :invalid, %Ehosctl.Failure{to_do: ["ehosctl " <> command]}} =
               Config.make_current(config, "local")

      assert {0, _stdout, ""} = ehosctl(String.split(command), config_dir: dir)
      assert {:ok, %Config{links: %{@shop => "local"}}} = Config.read(dir)
    end

    test "refuses an installation it does not know, and changes nothing", %{tmp_dir: dir} do
      before = File.read!(Config.path(dir))

      assert ehosctl(["link", "--installation", "nope"], config_dir: dir) ==
               {2, "",
                ~s(ehosctl: No installation is named "nope".\nWhat to do:\n  See the names, or sign in to a new installation with its address:\n  ehosctl installations list\n  ehosctl login URL\n)}

      assert File.read!(Config.path(dir)) == before
    end

    test "refuses to choose when no installation is named or current", %{tmp_dir: dir} do
      none = Path.join(dir, "none")

      assert ehosctl(["link"], config_dir: none) ==
               {2, "",
                "ehosctl: No installation is named or current.\nWhat to do:\n  Name the " <>
                  "installation to link this project to:\n  ehosctl link --installation NAME\n"}

      refute File.exists?(none)
    end

    test "refuses a directory in no git repository", %{tmp_dir: dir} do
      stub(Ehosctl.HereMock, :here, &Ehosctl.Here.nowhere/0)

      for argv <- [["link"], ["link", "--show"], ["unlink"]] do
        assert ehosctl(argv, config_dir: dir) ==
                 {2, "",
                  "ehosctl: This directory is not in a git repository that ehosctl can link. ehosctl " <>
                    "links a project by its repository, and cannot link one whose path has a " <>
                    "control character.\nWhat to do:\n  Run the command in the directory of the project.\n"},
               inspect(argv)
      end
    end

    test "keeps an installation another command added while it waited", %{tmp_dir: dir} do
      holder =
        change_config_while_locked(dir, fn ->
          {:ok, config} = Config.read(dir)
          Config.put(config, "qa", "https://ehos.qa.example.com")
        end)

      assert {0, _stdout, ""} = ehosctl(["link", "--installation", "staging"], config_dir: dir)
      assert Task.await(holder) == :ok

      assert {:ok,
              %Config{
                installations: %{"qa" => %{"url" => "https://ehos.qa.example.com"}},
                links: %{@shop => "staging"}
              }} = Config.read(dir)
    end

    test "links to the installation another command made current while it waited",
         %{tmp_dir: dir} do
      holder =
        change_config_while_locked(dir, fn ->
          {:ok, config} = Config.read(dir)
          {:ok, config} = Config.make_current(config, "staging")
          config
        end)

      assert {0, "✓ The project github.com/acme/shop is linked to the installation staging." <> _,
              ""} = ehosctl(["link"], config_dir: dir)

      assert Task.await(holder) == :ok
      assert {:ok, %Config{links: %{@shop => "staging"}}} = Config.read(dir)
    end

    test "refuses the installation another command removed while it waited", %{tmp_dir: dir} do
      holder =
        change_config_while_locked(dir, fn ->
          {:ok, config} = Config.read(dir)
          {:ok, config} = Config.remove(config, "staging")
          config
        end)

      assert {2, "", "ehosctl: No installation is named \"staging\"." <> _what_to_do} =
               ehosctl(["link", "--installation", "staging"], config_dir: dir)

      assert Task.await(holder) == :ok
      assert {:ok, %Config{links: links}} = Config.read(dir)
      assert links == %{}
    end
  end

  describe "link --show" do
    test "shows the link, and the application", %{tmp_dir: dir} do
      here(@shop, "shop")
      {0, _stdout, ""} = ehosctl(["link", "--installation", "staging"], config_dir: dir)

      assert ehosctl(["link", "--show"], config_dir: dir) ==
               {0,
                "Project        github.com/acme/shop\nInstallation   staging, linked\n" <>
                  "Application    shop\n", ""}

      {0, stdout, ""} = ehosctl(["link", "--show", "--json"], config_dir: dir)

      assert JSON.decode!(stdout) == %{
               "project" => @shop,
               "installation" => "staging",
               "application" => "shop"
             }
    end

    test "shows that the project has no link, and which installation it uses", %{tmp_dir: dir} do
      assert ehosctl(["link", "--show"], config_dir: dir) ==
               {0,
                "Project        github.com/acme/shop\nInstallation   none linked. Commands here " <>
                  "use the current installation, dev.\nApplication    not known. ehosctl " <>
                  "knows it after `ehosctl verify` ran in the application's directory.\n", ""}

      assert ehosctl(["link", "--show"], config_dir: Path.join(dir, "none")) ==
               {0,
                "Project        github.com/acme/shop\nInstallation   none linked. Commands here " <>
                  "use the current installation, and no installation is current.\n" <>
                  "Application    not known. ehosctl knows it after `ehosctl verify` ran in the " <>
                  "application's directory.\n", ""}
    end

    test "takes no --installation, and changes nothing", %{tmp_dir: dir} do
      before = File.read!(Config.path(dir))

      assert ehosctl(["link", "--show", "--installation", "staging"], config_dir: dir) ==
               {2, "",
                "ehosctl: --show changes nothing, so it takes no --installation. Give one of " <>
                  "them.\n"}

      assert File.read!(Config.path(dir)) == before
    end
  end

  describe "unlink" do
    test "removes the link of the project, and keeps the others", %{tmp_dir: dir} do
      {:ok, config} = Config.read(dir)
      {:ok, config} = Config.link(config, @shop, "staging")
      {:ok, config} = Config.link(config, "github.com/acme/notes", "staging")
      :ok = Config.write(config, dir)

      assert ehosctl(["unlink"], config_dir: dir) ==
               {0,
                "✓ The project github.com/acme/shop is no longer linked to the installation " <>
                  "staging.\n  Commands in this project use the current installation.\n", ""}

      assert {:ok, %Config{links: %{"github.com/acme/notes" => "staging"}}} = Config.read(dir)
    end

    test "changes nothing for a project with no link", %{tmp_dir: dir} do
      before = File.read!(Config.path(dir))
      {0, stdout, ""} = ehosctl(["unlink", "--json"], config_dir: dir)

      assert JSON.decode!(stdout) == %{"project" => @shop, "removed" => nil}
      assert File.read!(Config.path(dir)) == before
    end

    test "says no link when another command removed it while it waited", %{tmp_dir: dir} do
      {:ok, config} = Config.read(dir)
      {:ok, linked} = Config.link(config, @shop, "staging")
      :ok = Config.write(linked, dir)
      holder = change_config_while_locked(dir, fn -> config end)

      assert ehosctl(["unlink"], config_dir: dir) ==
               {0,
                "· The project github.com/acme/shop has no link to an installation.\n  ehosctl " <>
                  "changed nothing.\n", ""}

      assert Task.await(holder) == :ok
    end
  end

  defp here(project, application),
    do: stub(Ehosctl.HereMock, :here, fn -> %{project: project, application: application} end)
end
