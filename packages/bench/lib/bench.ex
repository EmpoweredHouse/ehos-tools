defmodule Bench do
  @moduledoc """
  The benchmark that judges a change to a procedure of the way of working (T-33, "A judge for the
  method", T-55): it runs the procedure before and after a change on a sample of cases from this
  repository's history, has a judge score each report, and says what each side caught and what
  the run cost.

  A run reads its settings and its cases from the base commit alone, never from the working tree,
  so a change cannot choose the cases or the budget it is judged by. The two sides are the base
  and the head: each is checked out in a worktree of its own, and the procedure is loaded from
  there with `--plugin-dir`, with no other plugin and no settings of the machine. Each case is
  checked out at its `head`, and the review reads the range `base..head` there.

  `plan/3` builds what a run would do, as data; `run/2` does it, in the repository its `:dir`
  option names. Both take the collaborators in `opts`: `:git` (`Bench.GitImpl`) and `:claude`
  (`Bench.ClaudeImpl`).
  """

  alias Bench.{Case, Outcome, Prompt, Sample, Settings, Verdict}

  @settings "packages/bench/settings.yaml"

  # What a review may use: reading, and its skills and subagents. No Bash: no allow or deny list of
  # commands keeps git and a shell from running a program or reaching the network, so the run
  # writes the range's log and diff to files the review reads (T-55). It reads only its checkout,
  # its range and its side's plugins (`reads/3`): the side's tree holds every case, and the
  # reports the other side's answer.
  @tools "Read,Grep,Glob,Skill,Agent"
  @reading ~w(Read Grep Glob)

  # The most one judge may spend. It reads one report with no tool, which cost about $0.02 in the
  # first runs; the ceiling's remainder bounds it further.
  @judge_budget_usd 1

  # What a plugin can carry that runs outside the permissions: hooks, MCP and LSP servers, and
  # the hooks and servers of a skill's or an agent's front matter. Names are compared in lower
  # case, since a Mac's file system finds `Hooks` as `hooks`.
  @runs ~w(hooks .mcp.json .lsp.json)
  @runs_keys ~w(hooks mcpServers lspServers)
  @front_matter "^(hooks|mcpServers|lspServers)[[:space:]]*:"

  @cases "packages/bench/cases"

  defmodule Side do
    @moduledoc """
    One side of a run: `:before`, the base, or `:after`, the head; the commit, the skill's id as
    its plugin names it there, and the plugins loaded, by their path in the side's tree.
    """
    @enforce_keys [:name, :commit, :skill_id, :plugins]
    defstruct @enforce_keys

    @typedoc "A side of a run."
    @type t :: %__MODULE__{
            name: :before | :after,
            commit: String.t(),
            skill_id: String.t(),
            plugins: [String.t()]
          }
  end

  defmodule Plan do
    @moduledoc "What a run will do: its settings, its two sides, its sample and its seed."
    @enforce_keys [:settings, :base, :sides, :cases, :seed, :runs, :work]
    defstruct @enforce_keys

    @typedoc "A run, before it runs."
    @type t :: %__MODULE__{
            settings: Bench.Settings.t(),
            base: String.t(),
            sides: [Bench.Side.t()],
            cases: [Bench.Case.t()],
            seed: non_neg_integer(),
            runs: pos_integer(),
            work: Path.t()
          }
  end

  defmodule Result do
    @moduledoc "One review of one case on one side, its judge's verdict, and what both cost."
    @enforce_keys [:case, :side, :run, :review, :judge, :verdict]
    defstruct @enforce_keys

    @typedoc "One review and its verdict."
    @type t :: %__MODULE__{
            case: Bench.Case.t(),
            side: :before | :after,
            run: pos_integer(),
            review: Bench.Outcome.t() | nil,
            judge: Bench.Outcome.t() | nil,
            verdict: Bench.Verdict.t() | :skipped
          }
  end

  @typedoc "The collaborators and the choices of a run."
  @type option ::
          {:git, module()}
          | {:claude, module()}
          | {:clock, module()}
          | {:base, String.t()}
          | {:head, String.t()}
          | {:runs, pos_integer()}
          | {:cases, [String.t()]}
          | {:dir, Path.t()}

  @doc """
  Plans a run in the repository at `dir`, its worktrees and reports under `work`.

  The options `:base` (default `origin/main`) and `:head` (default `HEAD`) name the two sides;
  `:runs` replaces the settings' runs for each case on each side, and `:cases` the sample with the
  cases it names, to try one case or to look again at one; the ceiling still bounds the run.
  Returns `{:error, message}` when `:runs` is not a whole number above 0, the base has no settings or no case for the skill, `:cases`
  names a case the base does not have, or a side has the skill in none of the settings'
  plugins.
  """
  @spec plan(Path.t(), Path.t(), [option()]) :: {:ok, Plan.t()} | {:error, String.t()}
  def plan(dir, work, opts \\ []) do
    git = Keyword.get(opts, :git, Bench.GitImpl)
    base = git.commit(dir, Keyword.get(opts, :base, "origin/main"))
    head = git.commit(dir, Keyword.get(opts, :head, "HEAD"))

    with {:ok, runs} <- runs(Keyword.get(opts, :runs)),
         {:ok, settings} <- settings(git, dir, base),
         {:ok, cases} <- cases(git, dir, base, settings.skill),
         {:ok, cases} <- chosen(cases, Keyword.get(opts, :cases), settings, Sample.seed(base)),
         {:ok, before} <- side(git, dir, :before, base, settings),
         {:ok, later} <- side(git, dir, :after, head, settings) do
      seed = Sample.seed(base)

      {:ok,
       %Plan{
         settings: settings,
         base: base,
         sides: [before, later],
         cases: cases,
         seed: seed,
         runs: runs || settings.runs,
         work: work
       }}
    end
  end

  @doc """
  The arguments of `claude` for a review of `bench_case` on `side`, the side's tree checked out
  at `tree` and the case at `checkout`, with `budget` the most it may spend.

  Only the side's plugins load: no settings of the machine (`--setting-sources ""`), so no other
  plugin, hook or permission. The review reads files and runs its skills and subagents, and
  nothing else: no Bash, so it reads the range from the files `run/2` writes, and it reads only
  the case's checkout, its range and the side's plugins. Anything else is refused without a
  prompt (`--permission-mode dontAsk`). `plan/3` refuses a side whose plugins
  carry hooks or servers, which would run outside these permissions.
  """
  @spec review_args(Plan.t(), Side.t(), Path.t(), Path.t(), Case.t(), number()) :: [String.t()]
  def review_args(
        %Plan{settings: settings} = plan,
        %Side{} = side,
        tree,
        checkout,
        %Case{} = bench_case,
        budget
      ) do
    plugin_dirs = Enum.flat_map(side.plugins, &["--plugin-dir", Path.join(tree, &1)])

    prompt =
      Prompt.review(
        side.skill_id,
        checkout,
        bench_case.base,
        bench_case.head,
        range(plan, bench_case)
      )

    ["-p", prompt] ++
      common(settings.model) ++
      plugin_dirs ++
      [
        "--tools",
        @tools,
        "--allowedTools",
        reads([checkout, range(plan, bench_case) | Enum.map(side.plugins, &Path.join(tree, &1))]),
        "--permission-mode",
        "dontAsk",
        "--max-budget-usd",
        usd(budget)
      ]
  end

  @doc """
  The arguments of `claude` for the judge of a report on `bench_case`: no tool, no plugin, and
  `budget` the most it may spend.
  """
  @spec judge_args(Plan.t(), Case.t(), String.t(), number()) :: [String.t()]
  def judge_args(
        %Plan{settings: settings},
        %Case{} = bench_case,
        report,
        budget
      ) do
    prompt =
      case bench_case.expect do
        :found -> Prompt.judge(bench_case, report)
        :clean -> Prompt.count(report)
      end

    ["-p", prompt] ++
      common(settings.judge_model) ++ ["--tools", "", "--max-budget-usd", usd(budget)]
  end

  @doc """
  Runs `plan`: checks each side and each case out under the plan's `work`, reviews each case on
  each side, and has each report judged, while the ceiling allows. A review or a judge that would
  start once the run has spent the ceiling is skipped, and so is everything after it. Each call
  starts with its budget or what is left under the ceiling, whichever is less, and one stopped
  past its time counts as all of it; less than a cent left is the ceiling reached.

  Each case's log and diff are written to `work/ranges/<id>/`, for the review to read, and the
  case is checked out at `work/cases/<id>`: `<id>` is a hash of its name, so that the paths the
  review reads do not name it. Each report is written to `work/reports/<case>-<side>-<run>.md`,
  which the review cannot read, with the tool calls its permissions refused, so a person can read
  what the judge read. The worktrees are removed at the end, whatever happened.
  """
  @spec run(Plan.t(), [option()]) :: [Result.t()]
  def run(%Plan{} = plan, opts \\ []) do
    git = Keyword.get(opts, :git, Bench.GitImpl)
    dir = Keyword.fetch!(opts, :dir)
    trees = for side <- plan.sides, into: %{}, do: {side.name, tree(plan, side)}
    checkouts = for c <- plan.cases, into: %{}, do: {c.name, checkout(plan, c)}
    File.mkdir_p!(Path.join(plan.work, "reports"))

    try do
      for {name, path} <- trees,
          side = side(plan, name),
          do: git.add_worktree(dir, path, side.commit)

      for c <- plan.cases do
        git.add_worktree(dir, checkouts[c.name], c.head)
        write_range(range(plan, c), git.range(dir, c.base, c.head))
      end

      plan
      |> reviews()
      |> Enum.map_reduce(0, &review(plan, &1, &2, trees, checkouts, opts))
      |> elem(0)
    after
      for path <- Map.values(trees) ++ Map.values(checkouts), do: git.remove_worktree(dir, path)
    end
  end

  @doc "What a run cost in all, from its results: US dollars, milliseconds and tokens."
  @spec cost([Result.t()]) :: %{usd: number(), ms: non_neg_integer(), tokens: non_neg_integer()}
  def cost(results) do
    outcomes = for r <- results, o <- [r.review, r.judge], o != nil, do: o

    %{
      usd: outcomes |> Enum.map(& &1.cost_usd) |> Enum.sum(),
      ms: outcomes |> Enum.map(& &1.duration_ms) |> Enum.sum(),
      tokens: outcomes |> Enum.map(& &1.tokens) |> Enum.sum()
    }
  end

  defp reviews(plan) do
    for c <- plan.cases, side <- plan.sides, run <- 1..plan.runs//1, do: {c, side, run}
  end

  defp review(plan, {c, side, run}, spent, _trees, _checkouts, _opts)
       when plan.settings.ceiling_usd - spent < 0.01,
       do: {skipped(c, side, run), spent}

  defp review(plan, {c, side, run}, spent, trees, checkouts, opts) do
    claude =
      {Keyword.get(opts, :claude, Bench.ClaudeImpl), Keyword.get(opts, :clock, Bench.ClockImpl)}

    timeout = plan.settings.run_timeout_minutes * 60_000
    budget = allowance(plan.settings.run_budget_usd, plan, spent)
    args = review_args(plan, side, trees[side.name], checkouts[c.name], c, budget)
    outcome = claude |> call(args, checkouts[c.name], timeout) |> charged(timeout, budget)
    File.write!(report_path(plan, c, side, run), report_text(outcome))
    spent = spent + outcome.cost_usd

    {judge, verdict} = judge(plan, c, outcome, spent, claude, timeout)

    result = %Result{
      case: c,
      side: side.name,
      run: run,
      review: outcome,
      judge: judge,
      verdict: verdict
    }

    {result, spent + if(judge, do: judge.cost_usd, else: 0)}
  end

  defp judge(_plan, _case, %Outcome{error: error}, _spent, _claude, _timeout) when error != nil,
    do: {nil, {:error, error}}

  defp judge(plan, _case, _outcome, spent, _claude, _timeout)
       when plan.settings.ceiling_usd - spent < 0.01,
       do: {nil, :skipped}

  defp judge(plan, c, outcome, spent, claude, timeout) do
    budget = allowance(@judge_budget_usd, plan, spent)

    judge =
      claude
      |> call(judge_args(plan, c, outcome.text, budget), plan.work, timeout)
      |> charged(timeout, budget)

    verdict =
      if judge.error, do: {:error, judge.error}, else: Verdict.parse(c.expect, judge.text)

    {judge, verdict}
  end

  # What a call may spend: its own budget, or what is left under the ceiling if that is less, so
  # that no call starts with more than the run may still spend. In whole cents, rounded down:
  # `claude` refuses a budget of 0, and less than a cent left skips the call.
  defp allowance(budget, plan, spent),
    do: min(budget, Float.floor((plan.settings.ceiling_usd - spent) * 1.0, 2))

  # A call stopped past its time printed no cost, and may have spent up to its allowance: the
  # ceiling and the line count that, so that failures cannot run past them. One that failed before
  # its time with no cost, as when `claude` is missing, spent nothing.
  defp charged(%Outcome{error: error, cost_usd: cost, duration_ms: ms} = outcome, timeout, budget)
       when error != nil and cost == 0 and ms >= timeout,
       do: %{
         outcome
         | cost_usd: budget,
           error: "#{error}; counted at its budget, $#{usd(budget)}"
       }

  defp charged(outcome, _timeout, _budget), do: outcome

  defp reads(paths),
    do:
      Enum.join(
        ~w(Skill Agent) ++ for(tool <- @reading, path <- paths, do: "#{tool}(/#{path}/**)"),
        ","
      )

  defp usd(amount) when is_integer(amount), do: Integer.to_string(amount)
  defp usd(amount), do: :erlang.float_to_binary(amount * 1.0, decimals: 2)

  defp report_text(%Outcome{refused: []} = outcome), do: outcome.text

  defp report_text(outcome),
    do:
      outcome.text <>
        "\n\n## Tool calls refused\n\n" <> Enum.map_join(outcome.refused, "\n", &"- #{&1}")

  # The time of the call as the clock measured it, subagents included, in place of the one
  # `claude` reports.
  defp call({claude, clock}, args, cd, timeout) do
    started = clock.monotonic_ms()

    outcome =
      case claude.run(args, cd, timeout) do
        {:ok, json} -> Outcome.parse(json)
        {:error, message} -> Outcome.failed(message)
      end

    %{outcome | duration_ms: clock.monotonic_ms() - started}
  end

  defp skipped(c, side, run),
    do: %Result{case: c, side: side.name, run: run, review: nil, judge: nil, verdict: :skipped}

  defp common(model),
    do: [
      "--output-format",
      "json",
      "--model",
      model,
      "--setting-sources",
      "",
      "--no-session-persistence"
    ]

  defp runs(nil), do: {:ok, nil}
  defp runs(runs) when is_integer(runs) and runs > 0, do: {:ok, runs}
  defp runs(_runs), do: {:error, "--runs must be a whole number above 0"}

  defp settings(git, dir, base) do
    case git.file(dir, base, @settings) do
      nil -> {:error, "#{short(base)} has no #{@settings}: the benchmark is not on the base yet"}
      text -> Settings.parse(text)
    end
  end

  defp cases(git, dir, base, skill) do
    loaded =
      for file <- git.list(dir, base, @cases),
          String.ends_with?(file, ".yaml"),
          do: Case.parse(Path.rootname(file), git.file(dir, base, Path.join(@cases, file)))

    case Enum.find(loaded, &match?({:error, _message}, &1)) do
      nil -> for_skill(Enum.map(loaded, &elem(&1, 1)), skill, base)
      error -> error
    end
  end

  defp chosen(cases, nil, settings, seed), do: {:ok, Sample.take(cases, settings.sample, seed)}

  defp chosen(cases, names, settings, _seed) do
    case Enum.reject(names, fn name -> Enum.any?(cases, &(&1.name == name)) end) do
      [] ->
        {:ok, Enum.filter(cases, &(&1.name in names))}

      unknown ->
        {:error, "the base has no case #{Enum.join(unknown, ", ")} for #{settings.skill}"}
    end
  end

  defp for_skill(cases, skill, base) do
    case Enum.filter(cases, &(&1.skill == skill)) do
      [] -> {:error, "#{short(base)} has no case for #{skill} in #{@cases}"}
      cases -> {:ok, cases}
    end
  end

  defp side(git, dir, name, commit, %Settings{skill: skill, plugins: plugins}) do
    present = Enum.filter(plugins, &(git.list(dir, commit, "plugins/#{&1}") != []))
    owner = Enum.find(present, &(skill in git.list(dir, commit, "plugins/#{&1}/skills")))
    running = Enum.find(present, &runs?(git, dir, commit, "plugins/#{&1}"))

    cond do
      running ->
        {:error,
         "#{short(commit)}'s plugin #{running} carries hooks or servers, which would run " <>
           "outside a review's permissions: the benchmark does not run it"}

      owner ->
        {:ok,
         %Side{
           name: name,
           commit: commit,
           skill_id: "#{owner}:#{skill}",
           plugins: Enum.map(present, &"plugins/#{&1}")
         }}

      true ->
        {:error, "#{short(commit)} has #{skill} in none of #{Enum.join(plugins, ", ")}"}
    end
  end

  defp runs?(git, dir, commit, path) do
    entries = dir |> git.list(commit, path) |> Enum.map(&String.downcase/1)

    Enum.any?(@runs, &(&1 in entries)) or
      (".claude-plugin" in entries and
         manifest_runs?(git.file(dir, commit, "#{path}/.claude-plugin/plugin.json"))) or
      git.grep(dir, commit, path, @front_matter) != []
  end

  # A manifest that is not a JSON object, a link to one among them, is taken to run something.
  defp manifest_runs?(json) when is_binary(json) do
    case JSON.decode(json) do
      {:ok, %{} = manifest} -> Enum.any?(@runs_keys, &Map.has_key?(manifest, &1))
      _other -> true
    end
  end

  defp manifest_runs?(nil), do: true

  defp side(plan, name), do: Enum.find(plan.sides, &(&1.name == name))

  defp tree(plan, side), do: Path.join([plan.work, "sides", Atom.to_string(side.name)])

  # The directories the review sees are named by a hash of the case, not by its name, which can
  # say what the defect is, or that the case is a control.
  defp checkout(plan, c), do: Path.join([plan.work, "cases", blind(c)])

  defp range(plan, c), do: Path.join([plan.work, "ranges", blind(c)])

  defp blind(c),
    do: :sha256 |> :crypto.hash(c.name) |> Base.encode16(case: :lower) |> binary_part(0, 12)

  defp write_range(path, %{log: log, diff: diff}) do
    File.mkdir_p!(path)
    File.write!(Path.join(path, "log.txt"), log)
    File.write!(Path.join(path, "diff.patch"), diff)
  end

  defp report_path(plan, c, side, run),
    do: Path.join([plan.work, "reports", "#{c.name}-#{side.name}-#{run}.md"])

  defp short(commit), do: binary_part(commit, 0, 12)
end
