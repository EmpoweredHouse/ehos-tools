defmodule Review.EhOsTest do
  # A session started in ehos-tools that opens a pull request in a checkout of eh-os: the gate
  # runs its own checks, then hands the input to eh-os's gate, here `Review.CheckoutMock`. The
  # repositories are real, so that the gate tells eh-os's tree from ehos-tools' as git does.
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  setup {Hammox, :verify_on_exit!}

  @eh_os "git@github.com:EmpoweredHouse/eh-os.git"
  @other_branch "the review mark covers the checked-out HEAD alone; open the pull request from " <>
                  "a checkout of its branch, without --head, --repo or GH_REPO"

  setup %{tmp_dir: tmp_dir} do
    project = new_repo!(tmp_dir, "ehos-tools")
    tree = new_repo!(tmp_dir, "eh-os-worktree")
    main = Path.join(tmp_dir, "eh-os")
    File.mkdir_p!(Path.join(main, "tools/ehos_dev"))
    File.write!(Path.join(main, "tools/ehos_dev/mix.exs"), "")
    %{project: project, tree: tree, main: main}
  end

  test "lets the pull request through when eh-os's gate does", %{
    project: project,
    tree: tree,
    main: main
  } do
    json = hook(project, "cd #{tree} && gh pr create --fill")
    mock_checkout(tree, main, @eh_os)
    mock_gate(main, json, :ok)

    assert gate(json, project) == :ok
  end

  test "refuses it when eh-os's gate does, and says where to see why, not what it printed", %{
    project: project,
    tree: tree,
    main: main
  } do
    json = hook(project, "cd #{tree} && gh pr create --fill")
    mock_checkout(tree, main, "https://github.com/EmpoweredHouse/eh-os")
    mock_gate(main, json, :refused)

    assert gate(json, project) ==
             {:error,
              "eh-os's review gate refused this pull request. To see why, run " <>
                "`mix ehos.review check` and `mix ehos.review plugins` in #{tree}, then open " <>
                "it again."}
  end

  test "refuses it when eh-os's gate does not answer in time, or fails to run", %{
    project: project,
    tree: tree,
    main: main
  } do
    json = hook(project, "cd #{tree} && gh pr create --fill")

    for {answer, refusal} <- [
          {{:error, :timeout},
           "eh-os's review gate, `mix ehos.review gate` in #{main}, did not answer within 60 " <>
             "seconds. Build it there first (`mix deps.get && mix compile`), with Elixir " <>
             "#{System.version()} if neither asdf nor mise has its shims in `PATH`, then open " <>
             "the pull request again."},
          {{:error, {:exit, 1}},
           "eh-os's review gate, `mix ehos.review gate` in #{main}, failed to run (exit status " <>
             "1). Run it there to see the error, then open the pull request again."},
          {{:error, :not_installed}, "`env` is not installed, so eh-os's review gate cannot run"}
        ] do
      mock_checkout(tree, main, @eh_os)
      mock_gate(main, json, answer)

      assert gate(json, project) == {:error, refusal}
    end
  end

  test "refuses, without asking eh-os, what eh-os's gate would let through unchecked", %{
    project: project,
    tree: tree
  } do
    for {command, refusal} <- [
          {"cd #{tree} && gh pr new --fill",
           "eh-os's review gate checks a command that names `gh pr create` alone; open the " <>
             "pull request in #{tree} with `gh pr create`"},
          {"cd #{tree} && gh pr --draft create",
           "eh-os's review gate checks a command that names `gh pr create` alone; open the " <>
             "pull request in #{tree} with `gh pr create`"},
          {"cd #{tree} && gh pr create --fill -R EmpoweredHouse/eh-os", @other_branch}
        ] do
      assert gate(hook(project, command), project) == {:error, refusal}, command
    end
  end

  test "refuses a checkout of any repository but eh-os", %{
    project: project,
    tree: tree,
    main: main
  } do
    json = hook(project, "cd #{tree} && gh pr create --fill")

    for origin <- ["git@github.com:EmpoweredHouse/ehos_contract.git", nil] do
      mock_checkout(tree, main, origin)

      assert gate(json, project) ==
               {:error,
                "#{main} is a checkout of another repository than this session's, and not of " <>
                  "EmpoweredHouse/eh-os: this gate hands a checkout of another repository only " <>
                  "to eh-os's review gate"}
    end
  end

  test "refuses a checkout of eh-os whose main working tree holds no tools/ehos_dev", %{
    project: project,
    tree: tree,
    tmp_dir: tmp_dir
  } do
    json = hook(project, "cd #{tree} && gh pr create --fill")
    elsewhere = Path.join(tmp_dir, "elsewhere")
    mock_checkout(tree, elsewhere, @eh_os)

    assert gate(json, project) ==
             {:error,
              "#{elsewhere} is a checkout of another repository than this session's, and not " <>
                "of EmpoweredHouse/eh-os: this gate hands a checkout of another repository only " <>
                "to eh-os's review gate"}
  end

  test "is the gate ehos-tools gives a tree of another repository, read with git", %{
    project: project,
    tree: tree
  } do
    # The tree's repository has no origin: not eh-os.
    assert Review.gate(hook(project, "cd #{tree} && gh pr create --fill"), project: project) ==
             {:error,
              "#{real(tree)} is a checkout of another repository than this session's, and not of " <>
                "EmpoweredHouse/eh-os: this gate hands a checkout of another repository only to " <>
                "eh-os's review gate"}
  end

  describe "Review.CheckoutImpl" do
    test "names the main working tree of any worktree, and the origin", %{
      project: project,
      tree: tree,
      tmp_dir: tmp_dir
    } do
      git!(tree, ["remote", "add", "origin", @eh_os])
      worktree = Path.join(tmp_dir, "second")
      git!(tree, ["worktree", "add", "--quiet", "-b", "second", worktree])

      assert Review.CheckoutImpl.main_worktree(worktree) == {:ok, real(tree)}
      assert Review.CheckoutImpl.origin(worktree) == @eh_os
      assert Review.CheckoutImpl.origin(project) == nil
    end

    test "says so for a bare repository", %{tmp_dir: tmp_dir} do
      bare = Path.join(tmp_dir, "bare.git")
      {_output, 0} = System.cmd("git", ["init", "--quiet", "--bare", bare])

      assert Review.CheckoutImpl.main_worktree(bare) ==
               {:error, "#{real(bare)} is a bare repository, with no working tree to judge"}
    end

    test "runs the gate of the checkout with the input, gives its verdict, and leaves no input",
         %{tmp_dir: tmp_dir} do
      main = fake_eh_os!(tmp_dir)
      before = inputs()

      assert Review.CheckoutImpl.gate(main, "pass") == :ok
      assert Review.CheckoutImpl.gate(main, "refuse") == :refused
      assert Review.CheckoutImpl.gate(main, "fail") == {:error, {:exit, 5}}
      assert inputs() -- before == []
    end

    test "on a timeout, stops the gate and the programs it started", %{tmp_dir: tmp_dir} do
      main = fake_eh_os!(tmp_dir)
      # Compiled first, so that the gate starts its program well before the timeout.
      :ok = Review.CheckoutImpl.gate(main, "pass")

      assert Review.CheckoutImpl.gate(main, "hang", 3_000, System.get_env()) == {:error, :timeout}

      child = main |> Path.join("child.pid") |> File.read!() |> String.trim()
      assert gone?(child)
    end

    test "stops a gate that keeps writing, at its deadline", %{tmp_dir: tmp_dir} do
      main = fake_eh_os!(tmp_dir)
      :ok = Review.CheckoutImpl.gate(main, "pass")

      # A line every 100 ms: a wait that starts again with each message would never end.
      assert Review.CheckoutImpl.gate(main, "trickle", 5_000, System.get_env()) ==
               {:error, :timeout}
    end

    # What asdf leaves in a run it started: the versions it chose, then its shims.
    test "runs the gate through the shims, not with the Elixir of this run", %{tmp_dir: tmp_dir} do
      main = fake_eh_os!(tmp_dir)
      shims = programs!(tmp_dir, "shims", ["mix", "erl"])
      File.write!(Path.join(shims, "mix"), "#!/bin/sh\nexit 7\n")
      elixir = Path.expand("../../bin", :code.lib_dir(:elixir))
      erlang = Path.join(:code.root_dir(), "bin")
      path = Enum.join([erlang, elixir, shims, System.get_env("PATH")], ":")

      assert Review.CheckoutImpl.gate(main, "pass", 30_000, %{"PATH" => path}) ==
               {:error, {:exit, 7}}
    end

    test "takes the versions of this run out, and the homes asdf set in them", %{tmp_dir: tmp_dir} do
      erlang = programs!(tmp_dir, "erlang/1/bin", ["erl"])
      elixir = programs!(tmp_dir, "elixir/1/bin", ["mix", "elixir"])
      # Another version's directory, and one in the same place with none of its programs.
      other = programs!(tmp_dir, "elixir/10/bin", ["mix"])
      shared = programs!(tmp_dir, "elixir/1/shared", ["git"])
      shims = programs!(tmp_dir, "shims", ["mix", "erl"])
      # asdf's own plugin for Elixir has such a directory, whose `mix` cannot be run.
      plugin = programs!(tmp_dir, "plugin/shims", ["mix"])
      File.chmod!(Path.join(plugin, "mix"), 0o644)

      variables = %{
        "PATH" => Enum.join([erlang, elixir, plugin, shared, shims, other], ":"),
        "MIX_HOME" => Path.join(tmp_dir, "elixir/1/.mix"),
        "MIX_ARCHIVES" => "/home/me/archives"
      }

      installs = [Path.join(tmp_dir, "erlang/1"), Path.join(tmp_dir, "elixir/1")]

      assert Review.CheckoutImpl.toolchain(variables, installs) == [
               "-u",
               "MIX_HOME",
               "PATH=" <> Enum.join([plugin, shared, shims, other], ":")
             ]
    end

    test "leaves the environment as it is when no shim chooses the version, or no erl is left",
         %{tmp_dir: tmp_dir} do
      run = programs!(tmp_dir, "run/bin", ["mix", "elixir", "erl"])
      system = programs!(tmp_dir, "bin", ["mix", "erl"])
      without_erlang = programs!(tmp_dir, "shims", ["mix"])

      for rest <- ["/nowhere", system, without_erlang] do
        variables = %{"PATH" => "#{run}:#{rest}", "MIX_HOME" => Path.join(tmp_dir, "run/.mix")}
        assert Review.CheckoutImpl.toolchain(variables, [Path.join(tmp_dir, "run")]) == [], rest
      end
    end

    test "fails to run a gate in a directory that is not there", %{tmp_dir: tmp_dir} do
      assert Review.CheckoutImpl.gate(Path.join(tmp_dir, "missing"), "{}") ==
               {:error, {:exit, 3}}
    end
  end

  # A checkout whose `mix ehos.review gate` answers what its input says.
  defp fake_eh_os!(tmp_dir) do
    main = Path.join(tmp_dir, "eh-os")
    File.mkdir_p!(main)

    File.write!(Path.join(main, "mix.exs"), """
    defmodule FakeEhOs.MixProject do
      use Mix.Project

      def project, do: [app: :fake_eh_os, version: "0.1.0", aliases: ["ehos.review": &review/1]]

      defp review(["gate"]) do
        case IO.binread(:eof) do
          "pass" -> System.halt(0)
          "refuse" -> System.halt(2)
          "fail" -> System.halt(5)
          "hang" -> hang()
          "trickle" -> Stream.interval(100) |> Stream.each(fn _ -> IO.puts("x") end) |> Stream.run()
        end
      end

      # A program of the gate's own, which outlives it unless it is killed too.
      defp hang do
        port = Port.open({:spawn_executable, System.find_executable("sleep")}, args: ["600"])
        {:os_pid, pid} = Port.info(port, :os_pid)
        File.write!("child.pid", Integer.to_string(pid))
        Process.sleep(:infinity)
      end
    end
    """)

    main
  end

  # A directory `name` that holds `programs`, each executable and empty.
  defp programs!(tmp_dir, name, programs) do
    dir = Path.join(tmp_dir, name)
    File.mkdir_p!(dir)

    for program <- programs do
      File.write!(Path.join(dir, program), "")
      File.chmod!(Path.join(dir, program), 0o755)
    end

    dir
  end

  # Whether the process `pid` has exited, within a second: a killed child is an orphan until
  # the system reaps it.
  defp gone?(pid, tries \\ 20)
  defp gone?(pid, 0), do: not running?(pid)

  defp gone?(pid, tries) do
    if running?(pid) do
      Process.sleep(50)
      gone?(pid, tries - 1)
    else
      true
    end
  end

  defp running?(pid), do: match?({_, 0}, System.cmd("kill", ["-0", pid], stderr_to_stdout: true))

  defp inputs, do: Path.wildcard(Path.join(System.tmp_dir!(), "ehos-tools-review-gate-*"))

  defp gate(json, project),
    do:
      Review.gate(json,
        project: project,
        other_repository: {Review.EhOs, checkout: Review.CheckoutMock}
      )

  defp mock_checkout(tree, main, origin) do
    Hammox.expect(Review.CheckoutMock, :main_worktree, fn ^tree -> {:ok, main} end)
    Hammox.expect(Review.CheckoutMock, :origin, fn ^main -> origin end)
  end

  defp mock_gate(main, json, answer),
    do: Hammox.expect(Review.CheckoutMock, :gate, fn ^main, ^json -> answer end)

  # git names a directory by its real path, which a temporary one's may not be.
  defp real(dir) do
    {output, 0} = System.cmd("pwd", ["-P"], cd: dir)
    String.trim(output)
  end

  defp hook(cwd, command),
    do:
      JSON.encode!(%{
        "cwd" => cwd,
        "tool_name" => "Bash",
        "tool_input" => %{"command" => command}
      })

  defp new_repo!(tmp_dir, name) do
    repo = Path.join(tmp_dir, name)
    File.mkdir_p!(repo)
    git!(repo, ["init", "--quiet", "--initial-branch=main"])
    File.write!(Path.join(repo, "file.txt"), name)
    git!(repo, ["add", "file.txt"])

    git!(repo, [
      "-c",
      "user.name=Test",
      "-c",
      "user.email=test@example.com",
      "commit",
      "--quiet",
      "-m",
      "first"
    ])

    repo
  end

  defp git!(repo, args) do
    {output, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)
    String.trim(output)
  end
end
