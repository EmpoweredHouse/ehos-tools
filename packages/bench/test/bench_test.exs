defmodule BenchTest do
  use ExUnit.Case, async: true

  import Hammox

  setup :verify_on_exit!

  @base "b" <> String.duplicate("0", 39)
  @head "c" <> String.duplicate("0", 39)
  @dir "/repo"
  @work "/work"
  @settings File.read!(Path.expand("../settings.yaml", __DIR__))
  @runs_outside "c00000000000's plugin ehos-dev carries hooks or servers, which would run " <>
                  "outside a review's permissions: the benchmark does not run it"

  @front_matter "^(hooks|mcpServers|lspServers)[[:space:]]*:"

  # No plugin's front matter declares hooks or servers, unless a test says so.
  setup do
    stub(Bench.GitMock, :grep, fn @dir, _commit, "plugins/" <> _path, @front_matter ->
      []
    end)

    :ok
  end

  describe "plan/3" do
    test "reads the settings and cases of the base, and finds the skill on each side" do
      mock_base()
      mock_plugins(@base, ["ehos-dev"])
      mock_plugins(@head, ["ehos-core", "ehos-dev"], "ehos-core")

      assert {:ok, plan} = Bench.plan(@dir, @work, git: Bench.GitMock)

      assert plan.base == @base
      assert plan.seed == Bench.Sample.seed(@base)
      assert plan.runs == 1
      assert Enum.map(plan.cases, & &1.name) |> Enum.sort() == ["control", "miss"]

      assert plan.sides == [
               %Bench.Side{
                 name: :before,
                 commit: @base,
                 skill_id: "ehos-dev:pre-pr-review",
                 plugins: ["plugins/ehos-dev"]
               },
               %Bench.Side{
                 name: :after,
                 commit: @head,
                 skill_id: "ehos-core:pre-pr-review",
                 plugins: ["plugins/ehos-core", "plugins/ehos-dev"]
               }
             ]
    end

    test "refuses a side whose plugin carries hooks or servers, whatever their case" do
      mock_base()
      mock_plugins(@base, ["ehos-dev"])

      for entries <- [
            ["hooks", "skills"],
            ["Hooks", "skills"],
            [".mcp.json", "skills"],
            [".lsp.json"]
          ] do
        mock_plugins(@head, ["ehos-dev"], "ehos-dev", entries)

        assert Bench.plan(@dir, @work, git: Bench.GitMock) == {:error, @runs_outside},
               inspect(entries)
      end
    end

    test "refuses a side whose skill or agent declares hooks in its front matter" do
      mock_base()
      mock_plugins(@base, ["ehos-dev"])
      mock_plugins(@head, ["ehos-dev"])

      stub(Bench.GitMock, :grep, fn
        @dir, @head, "plugins/ehos-dev", @front_matter ->
          ["plugins/ehos-dev/skills/x/SKILL.md"]

        @dir, @base, "plugins/ehos-dev", @front_matter ->
          []
      end)

      assert Bench.plan(@dir, @work, git: Bench.GitMock) == {:error, @runs_outside}
    end

    test "refuses a side whose manifest declares hooks or servers, or cannot be read as JSON" do
      mock_base()
      mock_plugins(@base, ["ehos-dev"])
      mock_plugins(@head, ["ehos-dev"], "ehos-dev", [".claude-plugin", "skills"])

      for manifest <- [
            ~s({"name": "ehos-dev", "hooks": "./h.json"}),
            ~s({"name": "ehos-dev", "mcpServers": {}}),
            ~s({"name": "ehos-dev", "lspServers": {}}),
            "../elsewhere/plugin.json",
            nil
          ] do
        mock_manifest(manifest)

        assert Bench.plan(@dir, @work, git: Bench.GitMock) == {:error, @runs_outside},
               inspect(manifest)
      end
    end

    test "runs a side whose manifest declares neither hooks nor servers" do
      mock_base()
      mock_plugins(@base, ["ehos-dev"])
      mock_plugins(@head, ["ehos-dev"], "ehos-dev", [".claude-plugin", "skills"])
      mock_manifest(~s({"name": "ehos-dev", "version": "1.0.0", "description": "hooks: none"}))

      assert {:ok, plan} = Bench.plan(@dir, @work, git: Bench.GitMock)

      assert Enum.map(plan.sides, & &1.skill_id) == [
               "ehos-dev:pre-pr-review",
               "ehos-dev:pre-pr-review"
             ]
    end

    test "refuses runs that are not a whole number above 0" do
      mock_commits()

      for runs <- [0, -1] do
        assert Bench.plan(@dir, @work, git: Bench.GitMock, runs: runs) ==
                 {:error, "--runs must be a whole number above 0"}
      end
    end

    test "takes the runs of the options in place of the settings'" do
      mock_base()
      mock_plugins(@base, ["ehos-dev"])
      mock_plugins(@head, ["ehos-dev"])

      assert {:ok, %Bench.Plan{runs: 3}} = Bench.plan(@dir, @work, git: Bench.GitMock, runs: 3)
    end

    test "takes the cases the options name in place of the sample" do
      mock_base()
      mock_plugins(@base, ["ehos-dev"])
      mock_plugins(@head, ["ehos-dev"])

      assert {:ok, plan} = Bench.plan(@dir, @work, git: Bench.GitMock, cases: ["miss"])
      assert Enum.map(plan.cases, & &1.name) == ["miss"]

      assert Bench.plan(@dir, @work, git: Bench.GitMock, cases: ["miss", "nothing"]) ==
               {:error, "the base has no case nothing for pre-pr-review"}
    end

    test "refuses a base without the benchmark" do
      mock_commits()
      stub(Bench.GitMock, :file, fn @dir, @base, "packages/bench/settings.yaml" -> nil end)

      assert Bench.plan(@dir, @work, git: Bench.GitMock) ==
               {:error,
                "b00000000000 has no packages/bench/settings.yaml: the benchmark is " <>
                  "not on the base yet"}
    end

    test "refuses a side whose plugins do not hold the skill" do
      mock_base()
      mock_plugins(@base, ["ehos-dev"])
      mock_plugins(@head, ["ehos-dev"], nil)

      assert Bench.plan(@dir, @work, git: Bench.GitMock) ==
               {:error, "c00000000000 has pre-pr-review in none of ehos-core, ehos-dev"}
    end

    test "refuses a case that does not parse, naming it" do
      mock_commits()
      stub(Bench.GitMock, :list, fn @dir, @base, "packages/bench/cases" -> ["bad.yaml"] end)

      stub(Bench.GitMock, :file, fn
        @dir, @base, "packages/bench/settings.yaml" -> @settings
        @dir, @base, "packages/bench/cases/bad.yaml" -> "pull_request: 1\n"
      end)

      assert Bench.plan(@dir, @work, git: Bench.GitMock) ==
               {:error, "case bad: skill must be a name"}
    end
  end

  describe "review_args/6 and judge_args/4" do
    test "a review loads only the side's plugins, reads only its case and plugins, and has no Bash" do
      plan = %{plan() | work: "/w"}
      [side | _after] = plan.sides
      [miss | _rest] = plan.cases

      assert ["-p", prompt | rest] =
               Bench.review_args(plan, side, "/t/before", "/t/case", miss, 5)

      assert prompt =~ "`/ehos-dev:pre-pr-review`"
      assert prompt =~ "`#{miss.base}..#{miss.head}`"
      assert prompt =~ "`/w/ranges/#{blind("miss")}/log.txt`"
      assert prompt =~ "`/w/ranges/#{blind("miss")}/diff.patch`"
      refute prompt =~ miss.defect
      refute prompt =~ "miss/"

      assert rest == [
               "--output-format",
               "json",
               "--model",
               "claude-opus-5-5",
               "--setting-sources",
               "",
               "--no-session-persistence",
               "--plugin-dir",
               "/t/before/plugins/ehos-dev",
               "--tools",
               "Read,Grep,Glob,Skill,Agent",
               "--allowedTools",
               "Skill,Agent," <>
                 Enum.map_join(~w(Read Grep Glob), ",", fn tool ->
                   "#{tool}(//t/case/**),#{tool}(//w/ranges/#{blind("miss")}/**)," <>
                     "#{tool}(//t/before/plugins/ehos-dev/**)"
                 end),
               "--permission-mode",
               "dontAsk",
               "--max-budget-usd",
               "5"
             ]
    end

    test "a judge has no tool, the judge's model, and the case" do
      plan = plan()
      [miss | _rest] = plan.cases

      assert ["-p", prompt | rest] = Bench.judge_args(plan, miss, "REPORT TEXT", 1)
      assert prompt =~ miss.defect
      assert prompt =~ "REPORT TEXT"

      assert rest == [
               "--output-format",
               "json",
               "--model",
               "claude-sonnet-5-5",
               "--setting-sources",
               "",
               "--no-session-persistence",
               "--tools",
               "",
               "--max-budget-usd",
               "1"
             ]
    end
  end

  describe "run/2" do
    @describetag :tmp_dir

    test "reviews each case on each side, judges each report, and removes the worktrees",
         %{tmp_dir: work} do
      plan = %{plan() | work: work}
      mock_worktrees(work)
      mock_clock()

      expect(Bench.ClaudeMock, :run, 8, fn
        ["-p", "Run the `/" <> _rest | _args], _cd, 1_200_000 -> {:ok, answer("a report", 2.0)}
        ["-p", "You grade" <> _rest | _args], ^work, _timeout -> {:ok, verdict_found()}
        ["-p", "You read" <> _rest | _args], ^work, _timeout -> {:ok, verdict_count(1)}
      end)

      results =
        Bench.run(plan,
          dir: @dir,
          git: Bench.GitMock,
          claude: Bench.ClaudeMock,
          clock: Bench.ClockMock
        )

      assert Enum.map(results, &{&1.case.name, &1.side, &1.verdict}) == [
               {"miss", :before, {:found, "the line", "it does"}},
               {"miss", :after, {:found, "the line", "it does"}},
               {"control", :before, {:findings, 1}},
               {"control", :after, {:findings, 1}}
             ]

      assert File.read!(Path.join(work, "reports/miss-before-1.md")) == "a report"
      assert Bench.cost(results) == %{usd: 9.0, ms: 480_000, tokens: 80}

      assert Bench.Report.line(plan, results) ==
               "Benchmark: pre-pr-review, cases and settings of b00000000000, sample 2 " <>
                 "(seed #{plan.seed}), claude-opus-5-5: caught 1 of 1 before, 1 of 1 after; " <>
                 "control findings 1 before, 1 after; n=1; 8 min, 0.0 M tokens, $9.00 at API list price."
    end

    test "gives each call its budget, or what is left under the ceiling if that is less",
         %{tmp_dir: work} do
      plan = %{plan() | work: work, cases: Enum.take(plan().cases, 1)}
      mock_worktrees(work, 3)
      mock_clock()
      test = self()

      expect(Bench.ClaudeMock, :run, 3, fn args, _cd, _timeout ->
        send(test, {:budget, args |> Enum.drop_while(&(&1 != "--max-budget-usd")) |> Enum.at(1)})

        case args do
          ["-p", "Run the `/" <> _rest | _args] -> {:ok, answer("a report", 38.5)}
          ["-p", "You grade" <> _rest | _args] -> {:ok, verdict_found()}
        end
      end)

      Bench.run(plan,
        dir: @dir,
        git: Bench.GitMock,
        claude: Bench.ClaudeMock,
        clock: Bench.ClockMock
      )

      # $5 for the first review; $1 for its judge, with $1.50 left; $1.25 for the second review,
      # once the judge spent $0.25; then nothing is left for its judge, which is skipped.
      assert_received {:budget, "5"}
      assert_received {:budget, "1"}
      assert_received {:budget, "1.25"}
      refute_received {:budget, _budget}
    end

    test "skips a call with less than a cent left under the ceiling, which claude would refuse",
         %{tmp_dir: work} do
      plan = %{plan() | work: work, cases: Enum.take(plan().cases, 1)}
      mock_worktrees(work, 3)
      mock_clock()

      expect(Bench.ClaudeMock, :run, 1, fn ["-p", "Run the `/" <> _rest | _args], _cd, _timeout ->
        {:ok, answer("a report", 39.995)}
      end)

      results =
        Bench.run(plan,
          dir: @dir,
          git: Bench.GitMock,
          claude: Bench.ClaudeMock,
          clock: Bench.ClockMock
        )

      assert Enum.map(results, & &1.verdict) == [:skipped, :skipped]
    end

    test "counts a judge stopped past its time as its whole budget", %{tmp_dir: work} do
      plan = %{
        plan()
        | work: work,
          cases: Enum.take(plan().cases, 1),
          sides: Enum.take(plan().sides, 1)
      }

      mock_worktrees(work, 2)
      mock_clock(20 * 60_000)

      expect(Bench.ClaudeMock, :run, 2, fn
        ["-p", "Run the `/" <> _rest | _args], _cd, _timeout ->
          {:ok, answer("a report", 2.0)}

        ["-p", "You grade" <> _rest | _args], _cd, _timeout ->
          {:error, "claude ran past its time, and was stopped"}
      end)

      [result] =
        Bench.run(plan,
          dir: @dir,
          git: Bench.GitMock,
          claude: Bench.ClaudeMock,
          clock: Bench.ClockMock
        )

      assert result.judge.cost_usd == 1

      assert result.verdict ==
               {:error, "claude ran past its time, and was stopped; counted at its budget, $1"}
    end

    test "skips every review once the run has spent its ceiling", %{tmp_dir: work} do
      plan = %{plan() | work: work}
      mock_worktrees(work)
      mock_clock()

      expect(Bench.ClaudeMock, :run, 2, fn
        ["-p", "Run the `/" <> _rest | _args], _cd, _timeout -> {:ok, answer("a report", 39.9)}
        ["-p", "You grade" <> _rest | _args], _cd, _timeout -> {:ok, verdict_found()}
      end)

      results =
        Bench.run(plan,
          dir: @dir,
          git: Bench.GitMock,
          claude: Bench.ClaudeMock,
          clock: Bench.ClockMock
        )

      assert Enum.map(results, & &1.verdict) == [
               {:found, "the line", "it does"},
               :skipped,
               :skipped,
               :skipped
             ]

      assert Bench.Report.line(plan, results) ==
               "Benchmark: pre-pr-review, cases and settings of b00000000000, sample 2 (seed 2952790016), " <>
                 "claude-opus-5-5: caught 1 of 1 before, 0 of 1 after; control findings none before, none after; n=1; 3 skipped at the ceiling; " <>
                 "2 min, 0.0 M tokens, $40.15 at API list price."
    end

    test "a review stopped past its time is not judged, is said, and counts as its whole budget",
         %{tmp_dir: work} do
      plan = %{plan() | work: work, cases: Enum.take(plan().cases, 1)}
      mock_worktrees(work, 3)
      mock_clock(20 * 60_000)

      expect(Bench.ClaudeMock, :run, 2, fn ["-p", "Run the `/" <> _rest | _args], _cd, _t ->
        {:error, "claude ran past its time, and was stopped"}
      end)

      results =
        Bench.run(plan,
          dir: @dir,
          git: Bench.GitMock,
          claude: Bench.ClaudeMock,
          clock: Bench.ClockMock
        )

      stopped = "claude ran past its time, and was stopped; counted at its budget, $5"
      assert Enum.map(results, & &1.verdict) == [{:error, stopped}, {:error, stopped}]
      assert Enum.map(results, & &1.review.cost_usd) == [5, 5]

      assert Bench.Report.line(plan, results) ==
               "Benchmark: pre-pr-review, cases and settings of b00000000000, sample 1 (seed 2952790016), " <>
                 "claude-opus-5-5: caught 0 of 1 before, 0 of 1 after; control findings none before, none after; n=1; 2 failed; " <>
                 "40 min, 0.0 M tokens, $10.00 at API list price."
    end

    test "a review that fails before its time spent nothing, and counts as nothing",
         %{tmp_dir: work} do
      plan = %{plan() | work: work, cases: Enum.take(plan().cases, 1)}
      mock_worktrees(work, 3)
      mock_clock()

      expect(Bench.ClaudeMock, :run, 2, fn ["-p", "Run the `/" <> _rest | _args], _cd, _t ->
        {:error, "claude is not installed, or not on the PATH"}
      end)

      results =
        Bench.run(plan,
          dir: @dir,
          git: Bench.GitMock,
          claude: Bench.ClaudeMock,
          clock: Bench.ClockMock
        )

      missing = {:error, "claude is not installed, or not on the PATH"}
      assert Enum.map(results, & &1.verdict) == [missing, missing]
      assert Enum.map(results, & &1.review.cost_usd) == [0, 0]
    end

    test "writes each case's log and diff for the review to read", %{tmp_dir: work} do
      plan = %{plan() | work: work, cases: Enum.take(plan().cases, 1)}
      mock_worktrees(work, 3)
      mock_clock()

      expect(Bench.ClaudeMock, :run, 2, fn ["-p", "Run the `/" <> _rest | _args], _cd, _t ->
        assert File.read!(Path.join([work, "ranges", blind("miss"), "log.txt"])) == "LOG"
        assert File.read!(Path.join([work, "ranges", blind("miss"), "diff.patch"])) == "DIFF"
        {:error, "claude is not installed, or not on the PATH"}
      end)

      Bench.run(plan,
        dir: @dir,
        git: Bench.GitMock,
        claude: Bench.ClaudeMock,
        clock: Bench.ClockMock
      )
    end

    test "removes the worktrees when a review raises", %{tmp_dir: work} do
      plan = %{plan() | work: work}
      mock_worktrees(work)
      mock_clock()
      expect(Bench.ClaudeMock, :run, fn _args, _cd, _timeout -> raise "boom" end)

      assert_raise RuntimeError, "boom", fn ->
        Bench.run(plan,
          dir: @dir,
          git: Bench.GitMock,
          claude: Bench.ClaudeMock,
          clock: Bench.ClockMock
        )
      end
    end
  end

  defp plan do
    {:ok, settings} = Bench.Settings.parse(@settings)

    %Bench.Plan{
      settings: settings,
      base: @base,
      sides: [
        %Bench.Side{
          name: :before,
          commit: @base,
          skill_id: "ehos-dev:pre-pr-review",
          plugins: ["plugins/ehos-dev"]
        },
        %Bench.Side{
          name: :after,
          commit: @head,
          skill_id: "ehos-dev:pre-pr-review",
          plugins: ["plugins/ehos-dev"]
        }
      ],
      cases: [bench_case("miss", :found), bench_case("control", :clean)],
      seed: Bench.Sample.seed(@base),
      runs: 1,
      work: @work
    }
  end

  defp bench_case(name, expect) do
    {:ok, c} = Bench.Case.parse(name, case_yaml(expect))
    c
  end

  defp case_yaml(expect) do
    fix = if expect == :found, do: "fix: #{String.duplicate("f", 40)}\n", else: ""

    """
    pull_request: 7
    skill: pre-pr-review
    expect: #{expect}
    base: #{String.duplicate("a", 40)}
    head: #{String.duplicate("d", 40)}
    #{fix}class: a class
    file: lib/a.ex
    defect: The defect only the judge reads.
    found_when: It says so.
    """
  end

  defp answer(text, usd) do
    JSON.encode!(%{
      "result" => text,
      "is_error" => false,
      "total_cost_usd" => usd,
      "duration_ms" => 1000,
      "modelUsage" => %{"m" => %{"inputTokens" => 10}}
    })
  end

  defp verdict_found do
    answer(~s({"found": true, "finding": "the line", "why": "it does"}), 0.25)
  end

  defp verdict_count(n), do: answer(~s({"findings": #{n}}), 0.25)

  # Each reading is `step` after the one before, a minute unless given, so each call takes it.
  defp mock_clock(step \\ 60_000) do
    counter = :counters.new(1, [])

    stub(Bench.ClockMock, :monotonic_ms, fn ->
      :counters.add(counter, 1, 1)
      :counters.get(counter, 1) * step
    end)
  end

  defp mock_commits do
    stub(Bench.GitMock, :commit, fn
      @dir, "origin/main" -> @base
      @dir, "HEAD" -> @head
    end)
  end

  defp mock_base do
    mock_commits()

    stub(Bench.GitMock, :list, fn
      @dir, @base, "packages/bench/cases" -> ["miss.yaml", "control.yaml", "README.md"]
    end)

    stub(Bench.GitMock, :file, fn
      @dir, @base, "packages/bench/settings.yaml" -> @settings
      @dir, @base, "packages/bench/cases/miss.yaml" -> case_yaml(:found)
      @dir, @base, "packages/bench/cases/control.yaml" -> case_yaml(:clean)
    end)
  end

  # The plugins a commit has, the one of them whose skills hold pre-pr-review, and what each holds. Each call adds
  # its clauses to the stub of `list/3` the earlier ones set.
  defp mock_plugins(commit, plugins, owner \\ "ehos-dev", entries \\ ["skills"]) do
    previous = Process.get({__MODULE__, :list}, [])
    clauses = [{commit, plugins, owner, entries} | previous]
    Process.put({__MODULE__, :list}, clauses)

    stub(Bench.GitMock, :list, fn
      @dir, @base, "packages/bench/cases" ->
        ["miss.yaml", "control.yaml", "README.md"]

      @dir, rev, "plugins/" <> path ->
        list_plugin(clauses, rev, path)
    end)
  end

  defp list_plugin(clauses, rev, path) do
    {^rev, plugins, owner, entries} = List.keyfind(clauses, rev, 0)

    case String.split(path, "/") do
      [plugin] -> if plugin in plugins, do: entries, else: []
      [^owner, "skills"] -> ["pre-pr-review"]
      [_plugin, "skills"] -> ["elixir"]
    end
  end

  # The directory name a case gets in place of its own: the first 12 hex digits of its SHA-256.
  defp blind(name),
    do: :sha256 |> :crypto.hash(name) |> Base.encode16(case: :lower) |> binary_part(0, 12)

  defp mock_manifest(manifest) do
    stub(Bench.GitMock, :file, fn
      @dir, @head, "plugins/ehos-dev/.claude-plugin/plugin.json" -> manifest
      @dir, @base, "packages/bench/settings.yaml" -> @settings
      @dir, @base, "packages/bench/cases/miss.yaml" -> case_yaml(:found)
      @dir, @base, "packages/bench/cases/control.yaml" -> case_yaml(:clean)
    end)
  end

  defp mock_worktrees(work, count \\ 4) do
    paths = [
      Path.join([work, "sides", "before"]),
      Path.join([work, "sides", "after"]),
      Path.join([work, "cases", blind("miss")]),
      Path.join([work, "cases", blind("control")])
    ]

    expect(Bench.GitMock, :add_worktree, count, fn @dir, path, _commit ->
      assert path in paths
      :ok
    end)

    expect(Bench.GitMock, :remove_worktree, count, fn @dir, path ->
      assert path in paths
      :ok
    end)

    stub(Bench.GitMock, :range, fn @dir, _base, _head -> %{log: "LOG", diff: "DIFF"} end)
  end
end
