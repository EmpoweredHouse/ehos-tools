defmodule Mix.Tasks.EhosApp.InstallTest.LinkedFiles do
  # A file the installer replaces while it is still what a generator wrote, or creates, reached
  # through a symbolic link: Igniter would write through the link into another checkout. The links
  # are real ones, in a directory the test changes into, since the installer reads them relative
  # to the working directory, as it runs in the project's root. The test project is Igniter's,
  # which writes nothing to disk, so each test reads what the run would do from it. The module is
  # not async: ExUnit runs it after every async module, so no other test sees the changed working
  # directory.
  use Mix.Tasks.EhosApp.InstallCase, async: false

  @moduletag :tmp_dir

  @ci ".github/workflows/ci.yml"
  @review ".github/workflows/review.yml"
  @pull_request_template ".github/pull_request_template.md"

  describe "a file reached through a symbolic link" do
    # ehos-tools#1518: the sentence that names ehos-app's retro is not changed through a link.
    test "leaves a linked docs/platform-issues.md that names ehos-app's retro, and says to change it",
         %{tmp_dir: dir} do
      earlier = "# Platform issues\n\nWhat changes here. `/ehos-app:retro` keeps it.\n"
      File.mkdir_p!(Path.join(dir, "shared"))
      File.write!(Path.join(dir, "shared/platform-issues.md"), earlier)
      File.mkdir_p!(Path.join(dir, "shop"))
      File.ln_s!("../shared", Path.join(dir, "shop/docs"))

      File.cd!(Path.join(dir, "shop"), fn ->
        igniter =
          phx_test_project() |> with_file("docs/platform-issues.md", earlier) |> run_installer()

        assert content(igniter, "docs/platform-issues.md") == earlier

        assert notices_on(igniter, "docs/platform-issues.md") == [
                 """
                 docs/platform-issues.md names `/ehos-app:retro`, a skill the ehos-app plugin no longer has. Name
                 `/ehos-core:retro` in its place: it keeps that file now.
                 """
               ]
      end)
    end

    # ehos-tools#1930: Phoenix's line on streams is not corrected through a link.
    test "leaves a linked docs/phoenix.md that calls an append a prepend, and says to change it",
         %{tmp_dir: dir} do
      earlier = "  - prepend to stream - `stream(socket, :messages, [new_msg], at: -1)`\n"
      File.mkdir_p!(Path.join(dir, "shared"))
      File.write!(Path.join(dir, "shared/phoenix.md"), earlier)
      File.mkdir_p!(Path.join(dir, "shop"))
      File.ln_s!("../shared", Path.join(dir, "shop/docs"))

      File.cd!(Path.join(dir, "shop"), fn ->
        igniter = phx_test_project() |> with_file("docs/phoenix.md", earlier) |> run_installer()

        assert content(igniter, "docs/phoenix.md") == earlier

        assert notices_on(igniter, "docs/phoenix.md") == [
                 """
                 docs/phoenix.md calls `stream(…, at: -1)` a prepend, and it appends. The file is reached through a
                 symbolic link, so the installer did not change it: write `at: 0` on that line of the file
                 the link points to.
                 """
               ]
      end)
    end

    # ehos-tools#1402: the marker's name is not changed through a link.
    test "leaves a linked conventions test that asks for the former marker, and says to change it",
         %{tmp_dir: dir} do
      earlier =
        "defmodule ConventionsTest do\n  def kind(m), do: m.__eh_os_implementation__().kind\nend\n"

      File.mkdir_p!(Path.join(dir, "shared"))
      File.write!(Path.join(dir, "shared/conventions_test.exs"), earlier)
      File.mkdir_p!(Path.join(dir, "shop"))
      File.ln_s!("../shared", Path.join(dir, "shop/test"))

      File.cd!(Path.join(dir, "shop"), fn ->
        igniter =
          phx_test_project() |> with_file("test/conventions_test.exs", earlier) |> run_installer()

        assert content(igniter, "test/conventions_test.exs") == earlier

        assert notices_on(igniter, "test/conventions_test.exs") == [
                 """
                 test/conventions_test.exs asks for `__eh_os_implementation__/0`, which ehos_contract names
                 `__ehos_implementation__/0` since 0.16.0, so it takes each read model and query that uses
                 Ecto.Query for a stray. The file is reached through a symbolic link, so the installer
                 did not change it: change the name in the file the link points to.
                 """
               ]
      end)
    end

    test "leaves a CI workflow an earlier version wrote, linked to another file, and says so",
         %{tmp_dir: dir} do
      earlier = File.read!("test/fixtures/ci_workflows/0.38.0.yml")
      File.mkdir_p!(Path.join(dir, "other/.github/workflows"))
      File.write!(Path.join(dir, "other/#{@ci}"), earlier)
      File.mkdir_p!(Path.join(dir, "shop/.github/workflows"))
      File.ln_s!("../../../other/#{@ci}", Path.join(dir, "shop/#{@ci}"))

      File.cd!(Path.join(dir, "shop"), fn ->
        igniter = phx_test_project() |> with_file(@ci, earlier) |> run_installer()

        assert content(igniter, @ci) == earlier
        assert notices_on(igniter, @ci) == [linked(@ci, "an earlier version of ehos_app")]

        again = igniter |> apply_igniter!() |> run_installer()
        assert content(again, @ci) == earlier
        assert notices_on(again, @ci) == [linked(@ci, "an earlier version of ehos_app")]
      end)
    end

    test "leaves files an earlier version wrote in a linked directory, and says so",
         %{tmp_dir: dir} do
      workflow = File.read!("test/fixtures/ci_workflows/0.38.0.yml")
      template = File.read!("test/fixtures/pull_request_template_0.27.0.md")
      review = File.read!("test/fixtures/review_workflows/0.42.0.yml")
      File.mkdir_p!(Path.join(dir, "shared/workflows"))
      File.write!(Path.join(dir, "shared/workflows/ci.yml"), workflow)
      File.write!(Path.join(dir, "shared/workflows/review.yml"), review)
      File.write!(Path.join(dir, "shared/pull_request_template.md"), template)
      File.mkdir_p!(Path.join(dir, "shop"))
      File.ln_s!("../shared", Path.join(dir, "shop/.github"))

      File.cd!(Path.join(dir, "shop"), fn ->
        igniter =
          phx_test_project()
          |> with_file(@ci, workflow)
          |> with_file(@review, review)
          |> with_file(@pull_request_template, template)
          |> run_installer()

        paths = [@ci, @review, @pull_request_template]
        assert Enum.map(paths, &content(igniter, &1)) == [workflow, review, template]

        assert Enum.flat_map(paths, &notices_on(igniter, &1)) == [
                 linked(@ci, "an earlier version of ehos_app"),
                 linked(@review, "an earlier version of ehos_app"),
                 linked(@pull_request_template, "an earlier version of ehos_app")
               ]
      end)
    end

    test "writes no workflow and no pull request template into a linked directory that " <>
           "lacks them, and says so",
         %{tmp_dir: dir} do
      File.mkdir_p!(Path.join(dir, "shared"))
      File.mkdir_p!(Path.join(dir, "shop"))
      File.ln_s!("../shared", Path.join(dir, "shop/.github"))

      File.cd!(Path.join(dir, "shop"), fn ->
        igniter = run_installer(phx_test_project())

        paths = [@ci, @review, @pull_request_template]
        assert Enum.filter(paths, &Igniter.exists?(igniter, &1)) == []

        assert Enum.flat_map(paths, &notices_on(igniter, &1)) == [
                 unwritten(@ci),
                 unwritten(@review),
                 unwritten(@pull_request_template)
               ]
      end)
    end

    test "writes no CI workflow through a link that points to nothing, and says so",
         %{tmp_dir: dir} do
      File.mkdir_p!(Path.join(dir, "other/.github/workflows"))
      File.mkdir_p!(Path.join(dir, "shop/.github/workflows"))
      File.ln_s!("../../../other/#{@ci}", Path.join(dir, "shop/#{@ci}"))

      File.cd!(Path.join(dir, "shop"), fn ->
        igniter = run_installer(phx_test_project())

        refute Igniter.exists?(igniter, @ci)
        assert notices_on(igniter, @ci) == [unwritten(@ci)]

        again = igniter |> apply_igniter!() |> run_installer()
        refute Igniter.exists?(again, @ci)
        assert notices_on(again, @ci) == [unwritten(@ci)]
      end)
    end

    test "leaves Phoenix's home page when it is linked, and says so", %{tmp_dir: dir} do
      home = "lib/test_web/controllers/page_html/home.html.heex"
      page = phx_test_project() |> content(home)
      File.mkdir_p!(Path.join(dir, "other"))
      File.write!(Path.join(dir, "other/home.html.heex"), page)
      File.mkdir_p!(Path.join(dir, "shop/#{Path.dirname(home)}"))
      File.ln_s!(Path.join(dir, "other/home.html.heex"), Path.join(dir, "shop/#{home}"))

      File.cd!(Path.join(dir, "shop"), fn ->
        igniter = run_installer(phx_test_project())

        assert content(igniter, home) == page
        assert notices_on(igniter, home) == [linked(home, "Phoenix")]
      end)
    end

    test "leaves Phoenix's header in a linked layout, and says so", %{tmp_dir: dir} do
      layouts = "lib/test_web/components/layouts.ex"
      phoenix = phx_test_project() |> content(layouts)
      File.mkdir_p!(Path.join(dir, "other"))
      File.write!(Path.join(dir, "other/layouts.ex"), phoenix)
      File.mkdir_p!(Path.join(dir, "shop/#{Path.dirname(layouts)}"))
      File.ln_s!(Path.join(dir, "other/layouts.ex"), Path.join(dir, "shop/#{layouts}"))

      File.cd!(Path.join(dir, "shop"), fn ->
        # A logo of the project's own changes nothing in that: the header is the other checkout's.
        igniter =
          phx_test_project()
          |> replace_file("priv/static/images/logo.svg", "<svg>Shop</svg>\n")
          |> run_installer()

        assert content(igniter, layouts) == phoenix
        assert notices_on(igniter, "#{layouts} still") == []

        assert notices_on(igniter, "The header in #{layouts}") == [
                 linked("The header in #{layouts}", "Phoenix")
               ]
      end)
    end
  end

  defp run_installer(igniter), do: Igniter.compose_task(igniter, "ehos_app.install", [])

  defp notices_on(igniter, path),
    do: Enum.filter(igniter.notices, &String.starts_with?(&1, path <> " "))

  defp linked(path, written_by),
    do: """
    #{path} is still as #{written_by} wrote it, but it is reached through a
    symbolic link, so the installer did not replace it: the file the link points to can be
    another checkout's. To take this version's file, replace the link with a copy of what it
    points to, then run `mix ehos_app.install` again.
    """

  defp unwritten(path),
    do: """
    #{path} was not written: it is reached through a symbolic link, so the file would be
    written where the link points, which can be another checkout. To have this version's
    file, remove a link at the file, or replace a linked directory above it with a directory
    of the project's own, then run `mix ehos_app.install` again.
    """
end
