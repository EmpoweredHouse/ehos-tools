defmodule EhosApp.Review do
  @moduledoc """
  Records that an application's commit was reviewed, and checks it before a pull request is
  opened.

  Every change to an application `ehos_app` generated is reviewed by its author before its pull
  request is opened (the `ehos-app:pre-pr-review` skill). Once the findings are settled and
  `mix precommit` passes, `MIX_ENV=dev mix ehos_app.review record` marks `HEAD` as reviewed
  (`ehos_app` is a dependency in `:dev` alone). A Claude Code hook, which the installer writes
  into the application's `.claude/settings.json`, runs
  `mix ehos_app.review gate` before `gh pr create` and refuses to go on when `HEAD` carries no
  mark. Where the pull request lands, the `review` workflow runs `mix ehos_app.review
  pull_request`, which checks that its description records the review.

  A mark is an empty file named after the commit, under `ehos-app-review/` in the repository's
  common git directory. It is never committed, every worktree of the repository sees it, and any
  new commit, amend or rebase leaves the new `HEAD` unmarked, so a review always covers what is
  sent.

  ehos-tools' own gate, its `packages/review`, is this one too: it passes `t:option/0`s of its
  own, which name its marks' directory and what its messages tell the author to do, and keeps the
  rest here (ehos-tools T-17). Ported from EHOS's `Ehos.Dev.Review`
  ([eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/lib/ehos/dev/review.ex)), without its
  injected command runner: the tests run `git` on repositories of their own.
  """

  @typedoc """
  What a repository other than an application says through the gate:

    * `:marks` - the directory, in the common git directory, the marks go in
    * `:unreviewed` - what the author does about a commit with no mark, after
      "<commit> has not been reviewed. "
    * `:no_section` - what the author writes when a description has no `## Review` section, after
      "the pull request's description has no `## Review` section. "
    * `:env` - the `EhosApp.Env` that `run_task/3`'s `pull_request` reads `PULL_REQUEST_BODY`
      through, `EhosApp.EnvImpl` unless given
    * `:project` - the directory of the session's project, whose `.claude/settings.json` the
      gate reads the pins from: `.`, where the hook runs the gate after it changes into
      `$CLAUDE_PROJECT_DIR`, unless given
    * `:harness` - `:codex` verifies installed marketplace plugins instead of Claude's cache
    * `:command` - the `EhosApp.Command` used by the Codex plugin check
    * `:claude` - the `EhosApp.Claude` that `EhosApp.Plugins.check/2` asks, `EhosApp.ClaudeImpl`
      unless given
    * `:other_repository` - `{module, opts}`, an `EhosApp.Review.OtherRepository` that `gate/2`
      asks about a working tree of another repository than the session's project, with `opts`;
      unless given, the gate looks for the tree's mark there as for any other
  """
  @type option ::
          {:marks, String.t()}
          | {:unreviewed, String.t()}
          | {:no_section, String.t()}
          | {:env, module()}
          | {:project, Path.t()}
          | {:claude, module()}
          | {:harness, :codex}
          | {:command, module()}
          | {:other_repository, {module(), keyword()}}

  @defaults [
    marks: "ehos-app-review",
    unreviewed:
      "Follow the ehos-app:pre-pr-review skill: review the change, settle what the reviews " <>
        "find, pass `mix precommit`, then run `MIX_ENV=dev mix ehos_app.review record`, and open the " <>
        "pull request again.",
    no_section:
      "Follow the ehos-app:pre-pr-review skill: list what each of its reviews found and what " <>
        "became of each finding, or say the change is documentation alone, under `## Review`."
  ]
  # Marks older than this are removed when a new one is recorded: their commits were long since
  # sent, amended or rebased away.
  @mark_lifetime_days 90

  # A flag that points the pull request at another branch or repository than the checkout's, in
  # any form gh accepts: `--head x`, `--head=x`, `-H x`, `-Hx`, a bundle like `-fH x`. Read in
  # everything after the command starts, so a body that names one is refused too.
  @other_branch_or_repo ~r/(?:^|\s)(?:--head\b|--repo\b|-[A-Za-z]*[HR])/

  @doc """
  Marks the commit checked out in `dir` as reviewed, and returns
  `{:ok, "<commit> is marked as reviewed"}`, the commit's first 12 characters. Removes, on the
  way, marks older than 90 days.

  Refuses with `{:error, message}` when the working tree has uncommitted changes, which the mark
  would not cover, when `git` is not installed, and when `dir` is not in a git repository or
  git fails, with git's own output. Refuses, too, while this machine holds older plugins than the
  working tree's `.claude/settings.json` pins, or no install that a session in the working tree
  loads of a plugin it enables (`EhosApp.Plugins.check/2`, ehos-tools T-22, T-53): the reviews ran
  with older skills than the ones the repository asks for, or without some of them. With `harness:
  :codex`, verifies marketplace plugins with `EhosApp.CodexPlugins.check/2` instead.
  """
  @spec record(Path.t(), [option()]) :: {:ok, String.t()} | {:error, String.t()}
  def record(dir \\ ".", opts \\ []) do
    with {:ok, ""} <- dir |> git(["status", "--porcelain"]) |> clean(),
         {:ok, _notes} <- plugins(dir, opts),
         {:ok, commit} <- git(dir, ["rev-parse", "HEAD"]),
         {:ok, path} <- mark(dir, commit, opts) do
      File.mkdir_p!(Path.dirname(path))
      :ok = prune(Path.dirname(path))
      File.write!(path, "")
      {:ok, "#{short(commit)} is marked as reviewed"}
    end
  end

  # What is not the description's text, removed in one pass from the left, so that whichever
  # starts first wins: a `<!--` in code opens no comment, and a fence in a comment opens no code.
  #
  # - A fenced code block, which may hold a heading that is not one: opened by ``` (whose info
  #   string has no backtick, or the line is inline code) or ~~~, and closed, as CommonMark has
  #   it, by a fence of the same character at least as long, or by the end of the text.
  # - An inline code span.
  # - A comment, closed or not.
  @not_text ~r/
      ^\ {0,3} (?: (`{3,}) [^`\n]* | (~{3,}) [^\n]* ) \n
        .*? (?: ^\ {0,3} (?: \1`* | \2~* ) [ \t]* $ | \z)
    | (`+) [^`\n] [^\n]*? \3
    | <!-- .*? (?: --> | \z)
  /msx
  # A level-2 heading whose first word is Review, and what follows it up to the next level-1 or
  # level-2 heading, an empty one (`##` alone) included.
  @review_section ~r/^ {0,3}\#\#[ \t]+\**review\b[^\n]*$(.*?)(?=^ {0,3}\#{1,2}(?:[ \t]|$)|\z)/msi
  # Lines that are Markdown's structure and say nothing: a sub-heading, a thematic break, an empty
  # list item or quote.
  @structure ~r/
      ^\ {0,3} \#{3,6} (?:[ \t].*)? $
    | ^\ {0,3} (?: (?:-[ \t]*){3,} | (?:\*[ \t]*){3,} | (?:_[ \t]*){3,} ) $
    | ^[ \t]* (?: (?: [-*+] | \d{1,9}[.)] ) (?=[ \t]|$) [ \t]* | > [ \t]* )+ $
  /mx
  @rerun "Then edit the description: re-running the job reads the description it had."

  @doc ~S"""
  Returns `:ok` when a pull request's description records its author's review, or says what is
  missing.

  The local mark (`record/2`) is seen only on the author's machine. Where the pull request lands,
  CI reads its description instead (as ehos-tools' T-03 has it): a `## Review` section, with
  something in it before the next `#` or `##` heading, saying what each review found and what
  became of it, or that the change is documentation alone. The heading may carry more after the word
  (`## Review ✅`, `## review:`); `## Reviews` is another heading. A comment (`<!-- … -->`,
  closed or not), code, a sub-heading, a thematic break and an empty list item are not
  something, and a heading inside a code block or a comment is not the section. Of several
  `## Review` sections, one with something in it is enough. That is all CI can check: what the
  something says is for whoever reads the pull request.

      iex> EhosApp.Review.pull_request_body("## What\n\nA fix.\n\n## Review\n\nNothing found.\n")
      :ok

      iex> {:error, message} = EhosApp.Review.pull_request_body("## What\n\nA fix.\n")
      iex> message =~ "no `## Review` section"
      true
  """
  @spec pull_request_body(String.t() | nil, [option()]) :: :ok | {:error, String.t()}
  def pull_request_body(body, opts \\ []) do
    sections = review_sections(body)

    cond do
      sections == [] ->
        {:error,
         "the pull request's description has no `## Review` section. " <>
           option(opts, :no_section) <> " " <> @rerun}

      Enum.any?(sections, fn [section] -> says_something?(section) end) ->
        :ok

      true ->
        {:error,
         "the pull request's `## Review` section is empty: say what each review found and " <>
           "what became of each finding, or that the change is documentation alone. " <> @rerun}
    end
  end

  @doc ~S"""
  Whether a description, or a pull request template, has a `## Review` section as
  `pull_request_body/2` reads it, empty or not: a heading in a comment or in code is not one.

      iex> EhosApp.Review.review_section?("## What\n\n## Review\n\n<!-- Fill this in. -->\n")
      true

      iex> EhosApp.Review.review_section?("## What\n\n<!--\n## Review\n-->\n")
      false
  """
  @spec review_section?(String.t() | nil) :: boolean()
  def review_section?(body), do: review_sections(body) != []

  defp review_sections(body) do
    body =
      (body || "")
      |> String.replace(~r/\r\n?/, "\n")
      # A mark where the text was, so that what follows it cannot begin a line and read as
      # a heading GitHub does not show; `says_something?/1` reads the mark as nothing.
      |> String.replace(@not_text, "\0")

    Regex.scan(@review_section, body, capture: :all_but_first)
  end

  defp says_something?(section) do
    section
    |> String.replace(~r/[\x{0}\x{200B}\x{200C}\x{200D}\x{2060}\x{FEFF}]/u, "")
    |> String.replace(@structure, "")
    |> String.trim()
    |> Kernel.!=("")
  end

  @doc """
  Returns `:ok` when the commit checked out in `dir` was marked as reviewed (`record/2`).
  With `harness: :codex`, also requires a clean tree and verified marketplace plugins.

  Otherwise `{:error, message}`: for a commit with no mark, "<commit> has not been reviewed. "
  and what the author does about it (`t:option/0`'s `:unreviewed`); when `git` is not installed,
  or `dir` is not in a git repository or git fails, what failed, with git's own output.
  """
  @spec check(Path.t(), [option()]) :: :ok | {:error, String.t()}
  def check(dir \\ ".", opts \\ []) do
    with :ok <- codex_plugins(dir, opts),
         {:ok, commit} <- git(dir, ["rev-parse", "HEAD"]),
         {:ok, path} <- mark(dir, commit, opts) do
      if File.exists?(path),
        do: :ok,
        else: {:error, "#{short(commit)} has not been reviewed. " <> unreviewed_instruction(opts)}
    end
  end

  @doc """
  Decides a Claude Code `PreToolUse` hook for a Bash command, given the hook's JSON input.

  A command that does not open a pull request passes. One that does, as `gh pr create` or its
  alias `gh pr new`, passes only when the working tree it runs in has its `HEAD` marked as
  reviewed. The gate reads a word without the quotes and backslashes in it, so `gh pr cre''ate`
  opens a pull request too, and it reads a word after `gh pr` that is neither a flag nor one of
  gh's subcommands as an opening, since the shell may build `create` from it (`cr$()eate`). One
  that names a branch or a repository other than that tree's (`--head`, `--repo`, `GH_REPO`) is
  refused, since the mark covers the tree's `HEAD` alone; so is one where anything
  after the command opens names such a flag, a later command or the body's text included.
  Anything the gate cannot understand is refused rather than let through: the hook exists to stop
  unreviewed pull requests, not to guess.

  Text that a command only writes does not open a pull request: a comment, and a quoted word or
  the body of a quoted heredoc (`<<'EOF'`) of `cat`, `tee` or `echo` whose output goes to no
  other command, when no program in the command may run text or a file and the shell expands
  nothing in it (`EhosApp.Review.Shell.mask/1`). Any other text, such as `bash -c '…'` or an
  unquoted heredoc, is read as a command.

  With `:other_repository`, a working tree of another repository than the session's project
  (another git common directory) is not checked for a mark: once the command passes every other
  check here, the option's module decides, as `EhosApp.Review.OtherRepository` says. ehos-tools
  hands a checkout of eh-os to eh-os's own gate this way.

  A command that opens a pull request is refused, too, while the machine holds older plugins than
  the `.claude/settings.json` of the session's project pins, or no install that a session there
  loads of a plugin it enables (`EhosApp.Plugins.check/2`, ehos-tools T-22, T-53): the reviews
  would run with older skills than the ones it asks for, or without some of them. The gate
  reads the pins of the project the session started in (`:project`), not of the session's current
  directory or one the command changes into: the session trusted that project's settings, and the
  message the check prints reaches an assistant as commands (ehos-tools#848). The check reads what
  the machine holds, not what a session loaded: a session that started before the machine moved
  keeps its older skills, and passes.

  One that moves HEAD before it opens the pull request (a commit, a checkout, a rebase…), or sets
  `GIT_DIR` or `GIT_WORK_TREE`, is refused too: the gate reads HEAD before the command runs. So
  is one that names `gh` and is longer than 64 KiB, or too intricate for its regexes to read.

  A `gh api` call that POSTs to a repository's `pulls`, or sends a `createPullRequest` mutation
  written in the command, is refused whatever the mark: it names its branch itself, which the mark
  of HEAD does not cover. A mutation read from a file (`-F query=@file`, `--input`) is not seen.

  The gate reads shell text, so it guards against an honest mistake, not an adversary: a pull
  request opened by a tool other than Bash, and a push to an open pull request, are not seen.
  """
  @spec gate(String.t(), [option()]) :: :ok | {:error, String.t()}
  def gate(json, opts \\ []) do
    with {:ok, input} <- decode(json),
         {:ok, command} <- command(input) do
      readable(fn -> gate_command(json, input, command, opts) end)
    end
  end

  defp gate_command(json, input, command, opts) do
    with :ok <- not_too_long(command),
         :ok <- not_through_api(command) do
      gate_opening({json, input}, command, openings(command), opts)
    end
  end

  # A pull request opened through gh's REST or GraphQL API names its branch itself, so the mark
  # of the checked-out HEAD says nothing about it (ehos-tools#1832): a `gh api` call that POSTs to
  # a repository's `pulls`, or sends a `createPullRequest` mutation, is refused, reviewed or not.
  # The words are read per line, not per simple command: a value such as `--jq '.a | .b'` holds a
  # `|` in quotes, and the fields after it are still gh's.
  defp not_through_api(command) do
    lines =
      command
      |> EhosApp.Review.Shell.mask()
      |> String.replace("\\\n", "  ")
      |> String.split("\n")

    if Enum.any?(lines, &api_opening?/1),
      do:
        {:error,
         "a pull request opened through `gh api` names its branch itself, so the review mark " <>
           "of HEAD does not cover it; open it with `gh pr create` from a checkout of its branch"},
      else: :ok
  end

  defp api_opening?(line) do
    ~r/[^\s;&|()`<>]+/
    |> Regex.scan(line)
    |> Enum.map(fn [word] -> bare(word) end)
    |> api_calls()
    |> Enum.any?(&posts_pull_request?/1)
  end

  # The arguments after each `gh api`, gh by any path.
  defp api_calls([gh, "api" | rest]) do
    if Path.basename(gh) == "gh", do: [rest | api_calls(rest)], else: api_calls(["api" | rest])
  end

  defp api_calls([_word | rest]), do: api_calls(rest)
  defp api_calls([]), do: []

  # A GraphQL query written in the command is split into words at its spaces, so the mutation's
  # name is looked for in each word of a call to `graphql`. A REST endpoint is a repository's
  # `pulls` itself, not a pull request's comments under it, nor a word of a body that names it.
  defp posts_pull_request?(args) do
    ("graphql" in args and Enum.any?(args, &String.contains?(&1, "createPullRequest"))) or
      (Enum.any?(
         args,
         &matches?(~r{^(https?://[^/]+(/api/v3)?)?/?repos/[^/]+/[^/]+/pulls/?(\?.*)?$}, &1)
       ) and
         posts?(args))
  end

  # gh sends a GET unless `--method` names another, or a field or an input gives a body.
  defp posts?(args) do
    case method(args, nil) do
      nil -> Enum.any?(args, &matches?(~r/^(-[fF]|--field|--raw-field|--input)/, &1))
      method -> String.upcase(method) == "POST"
    end
  end

  # The last method given, as gh takes it; `-X=POST` is `POST`.
  defp method(["-X", method | rest], _method), do: method(rest, method)
  defp method(["--method", method | rest], _method), do: method(rest, method)
  defp method(["--method=" <> method | rest], _method), do: method(rest, method)

  defp method(["-X" <> method | rest], _method),
    do: method(rest, String.trim_leading(method, "="))

  defp method([_arg | rest], method), do: method(rest, method)
  defp method([], method), do: method

  defp gate_opening(_hook, _command, [], _opts), do: :ok

  defp gate_opening({json, input}, command, [start | _later], opts) do
    if names_other_branch_or_repo?(command, start) do
      {:error,
       "the review mark covers the checked-out HEAD alone; open the pull request from " <>
         "a checkout of its branch, without --head, --repo or GH_REPO"}
    else
      before = before_last_opening(command)

      with :ok <- head_stays(before),
           {:ok, dir} <- dir_before(input["cwd"], before),
           {:ok, _notes} <- plugins(Keyword.get(opts, :project, "."), opts),
           do: check_tree(dir, json, opts)
    end
  end

  # The tree's mark, or, for a tree of another repository than the session's project, the
  # answer of the caller's `:other_repository`, when it gives one.
  defp check_tree(dir, json, opts) do
    case Keyword.get(opts, :other_repository) do
      nil -> check(dir, opts)
      other -> check_tree(dir, json, other, opts)
    end
  end

  # Two working trees are of one repository when they share git's common directory, as every
  # worktree of a repository does.
  defp check_tree(dir, json, {module, other_opts}, opts) do
    with {:ok, theirs} <- git(dir, ["rev-parse", "--path-format=absolute", "--git-common-dir"]),
         {:ok, ours} <-
           git(Keyword.get(opts, :project, "."), [
             "rev-parse",
             "--path-format=absolute",
             "--git-common-dir"
           ]) do
      if theirs == ours, do: check(dir, opts), else: module.check(dir, json, other_opts)
    end
  end

  # `GH_REPO` names the repository from anywhere in the command, as an assignment or an export
  # before it.
  defp names_other_branch_or_repo?(command, start) do
    matches?(@other_branch_or_repo, binary_part(command, start, byte_size(command) - start)) or
      matches?(~r/\bGH_REPO=/, command)
  end

  @doc """
  The working tree a hook's command runs in: the session's `cwd`, or the directory the command
  first changes into, as in `cd ../worktree && gh pr create`.

  A command that changes directory in any other way before it opens its last pull request is
  refused, because the gate would check the wrong tree. What follows that, such as its `--body`,
  is not read.

      iex> EhosApp.Review.hook_dir(%{"cwd" => "/repo", "tool_input" => %{"command" => "gh pr create"}})
      {:ok, "/repo"}

      iex> command = "cd ../wt && gh pr create"
      iex> EhosApp.Review.hook_dir(%{"cwd" => "/repo", "tool_input" => %{"command" => command}})
      {:ok, "/wt"}
  """
  @spec hook_dir(map()) :: {:ok, String.t()} | {:error, String.t()}
  def hook_dir(%{"cwd" => cwd, "tool_input" => %{"command" => command}})
      when is_binary(cwd) and is_binary(command) do
    readable(fn -> dir_before(cwd, before_last_opening(command)) end)
  end

  def hook_dir(_input), do: {:error, "the hook's input has no `cwd` or command"}

  @doc """
  Runs one of the gate's commands, `record`, `check`, `gate`, `pull_request` or `plugins`, as the
  Mix task named `task` does: `mix ehos_app.review`, and ehos-tools' `mix review`, with its
  options.

  Prints what it did and returns `:ok`, and raises `Mix.Error` with the refusal's message when
  the gate refuses, which exits with status 1, or 2 for `gate`, which is how a Claude Code
  PreToolUse hook blocks a command. Any other `args` raise `Mix.Error` with how to use `task`.

  `record --harness codex` and `check --harness codex` verify installed marketplace plugins
  instead of Claude's plugin cache. The default commands retain their Claude checks.

  `gate` reads the hook's input from standard input. `pull_request` reads the description from
  `PULL_REQUEST_BODY`, which the workflow sets from the event, so it never passes through a
  shell; it reads the variable through the `EhosApp.Env` in `opts[:env]`, the process's own
  unless given.

  `plugins` checks that this machine holds the plugins the repository pins, or later ones, with an
  install that a session in the checkout loads (`EhosApp.Plugins.check/2`), and prints the commands
  that move it when it does not, or a note for each marketplace it holds at a later tag. ehos-tools'
  `SessionStart` hook runs it, so a session that is behind says so at its start.
  """
  @spec run_task([String.t()], String.t(), [option()]) :: :ok
  def run_task(args, task, opts \\ [])

  def run_task([command, "--harness", "codex"], task, opts) when command in ["record", "check"] do
    run_task([command], task, Keyword.put(opts, :harness, :codex))
  end

  def run_task(["record"], _task, opts) do
    case record(".", opts) do
      {:ok, message} -> Mix.shell().info(message)
      {:error, message} -> Mix.raise(message)
    end
  end

  def run_task(["check"], _task, opts) do
    case check(".", opts) do
      :ok -> Mix.shell().info("HEAD is marked as reviewed")
      {:error, message} -> Mix.raise(message)
    end
  end

  def run_task(["gate"], _task, opts) do
    case :stdio |> IO.read(:eof) |> to_string() |> gate(opts) do
      :ok -> :ok
      # Its stderr reaches Claude.
      {:error, message} -> Mix.raise(message, exit_status: 2)
    end
  end

  def run_task(["pull_request"], _task, opts) do
    env = Keyword.get(opts, :env, EhosApp.EnvImpl)

    case "PULL_REQUEST_BODY" |> env.get() |> pull_request_body(opts) do
      :ok -> Mix.shell().info("The pull request's description records its review")
      {:error, message} -> Mix.raise(message)
    end
  end

  def run_task(["plugins"], _task, opts) do
    case plugins(".", opts) do
      {:ok, []} -> Mix.shell().info("This machine holds the plugins this repository pins")
      {:ok, notes} -> Enum.each(notes, fn note -> Mix.shell().info(note) end)
      {:error, message} -> Mix.raise(message)
    end
  end

  def run_task(_args, task, _opts),
    do: Mix.raise("Usage: mix #{task} record | check | gate | pull_request | plugins")

  # Erlang's `re` gives up at a match limit, and then reports no match unless asked to report
  # the error: a regex looking for something to refuse would let the command through. Every
  # regex the gate uses that can backtrack runs through `re/3`, which reports it, and the gate
  # then refuses; the word readers split on character classes, which cannot.
  # `pull_request_body/1`'s do not: no description GitHub accepts comes near the limit, and CI,
  # not a hook, runs them.
  defp re(regex, subject, opts) do
    case :re.run(subject, regex.re_pattern, [:report_errors | opts]) do
      {:error, reason} -> throw({:unreadable, reason})
      result -> result
    end
  end

  defp matches?(regex, subject), do: re(regex, subject, capture: :none) == :match

  defp readable(fun) do
    fun.()
  catch
    {:unreadable, _reason} ->
      {:error,
       "this command is too intricate for the gate to read; open the pull request with a " <>
         "command of its own, its body in a file"}
  end

  # Some of these regexes take time that grows faster than the text on some inputs, and a hook
  # that runs past its timeout lets the command through. A command that names `gh` and is longer
  # than any an agent writes by hand is refused before they run; one that does not name it
  # opens no pull request, however long.
  @max_command_bytes 65_536

  defp not_too_long(command) do
    if byte_size(command) > @max_command_bytes and matches?(~r/\bgh\b/, command),
      do:
        {:error,
         "this command is longer than #{@max_command_bytes} bytes, more than the gate reads; " <>
           "open the pull request with a command of its own, its body in a file"},
      else: :ok
  end

  # Where each command that opens a pull request starts: `gh pr create`, or its alias
  # `gh pr new`. Read word by word, in each simple command (between `;`, `&`, `|` and newlines;
  # a `\` continuation joins lines), rather than by a regex, whose readings of gh's flags either
  # missed an opening or took seconds. gh takes a flag before the subcommand as the
  # subcommand's, with the words after it as its value (`gh pr --title "review it" create`), so
  # the subcommand cannot be told from a value without parsing the shell. So the first word
  # after `pr` is gh's subcommand only when no flag comes before it and it is one of gh's
  # (`create`, `new`, `checkout`, `view`, …). A first word that is no flag and none of gh's
  # subcommands opens one, since the shell may build `create` from it. After a flag, the command
  # opens a pull request if `create` or `new` comes anywhere after `gh pr` in it. That errs
  # towards refusing. Text the
  # command only writes, such as a quoted heredoc that `cat` writes to a file, is blanked first
  # (`EhosApp.Review.Shell.mask/1`, ehos-tools#1803), at the same positions.
  # gh's own aliases included: `new`, `co` and `ls`.
  @pr_subcommands ~w(create new checkout co view list ls status diff merge close reopen edit
                     comment review ready checks lock unlock revert update-branch help)

  defp openings(command) do
    for words <- command |> EhosApp.Review.Shell.mask() |> simple_commands(),
        {at, after_pr, last} <- gh_pr(words, ["create", "new"]),
        subcommand?(after_pr, ["create", "new"], at, last),
        do: at
  end

  # `gh pr checkout`, or its alias `gh pr co`, which checks out the pull request's branch. As for
  # an opening, a first word after `gh pr` that gh does not know reads as one, since the shell may
  # build `checkout` from it: text that only names `gh pr` and a word before the opening, as a
  # commit's message may, is refused too.
  defp pr_checkout?(text) do
    Enum.any?(simple_commands(text), fn words ->
      Enum.any?(gh_pr(words, ["checkout", "co"]), fn {at, after_pr, last} ->
        subcommand?(after_pr, ["checkout", "co"], at, last)
      end)
    end)
  end

  # Each `gh pr` in a simple command, gh by any path: where it starts, the words after `pr`,
  # and where the last of `names` in the command is, found once, so that a command of many is
  # read in time that grows with it.
  defp gh_pr(words, names) do
    last =
      Enum.reduce(words, -1, fn {at, word}, last -> if word in names, do: at, else: last end)

    gh_pr_from(words, last)
  end

  defp gh_pr_from(words, last) do
    case Enum.drop_while(words, fn {_at, word} -> Path.basename(word) != "gh" end) do
      [{at, _gh}, {_, "pr"} | rest] -> [{at, rest, last} | gh_pr_from(rest, last)]
      [_gh | rest] -> gh_pr_from(rest, last)
      [] -> []
    end
  end

  # Whether gh's subcommand, after the `gh pr` at `at`, is one of `names`: the first word, when
  # it is one of gh's subcommands; after a flag, or with no word, whether one of `names` comes
  # after `at` (`last`, the position of the last one, is past it).
  defp subcommand?([{_at, sub} | _rest], names, _at_pr, _last) when sub in @pr_subcommands,
    do: sub in names

  defp subcommand?([{_at, "-" <> _flag} | _rest], _names, at, last), do: last > at

  # A first word that is neither a flag nor one of gh's subcommands is one gh refuses, or one the
  # shell builds from what it expands, as `cr$()eate`, `$'cre\x61te'` or `cre` on a line that a
  # `\` continues: read as one of `names` (ehos-tools#1832).
  defp subcommand?([_word | _rest], _names, _at, _last), do: true

  defp subcommand?([], _names, at, last), do: last > at

  # The words of each simple command, with where each starts in the command. A word is read
  # without the quotes in it, the `$(`, parentheses and backticks around it, and a `\` before
  # any of its bytes.
  defp simple_commands(command) do
    # Same length: a `\` continuation becomes two spaces, so positions stay the command's.
    text = String.replace(command, "\\\n", "  ")

    ~r/[^\s;&|()`<>]+|[;&|\n]/
    |> Regex.scan(text, return: :index)
    |> Enum.map(fn [{at, length}] -> {at, binary_part(text, at, length)} end)
    |> Enum.chunk_by(fn {_at, word} -> word in [";", "&", "|", "\n"] end)
    |> Enum.reject(fn [{_at, word} | _] -> word in [";", "&", "|", "\n"] end)
    |> Enum.map(fn words -> Enum.map(words, fn {at, word} -> {at, bare(word)} end) end)
  end

  # The shell joins the parts of a word, quoted or not, so `cre''ate` and `cr\eate` run
  # `create` (ehos-tools#1832). Quotes inside a word are dropped, and a `\` before a byte keeps
  # the byte alone; a `\` inside single quotes, which the shell keeps, is dropped too, which can
  # only read more words as gh's.
  defp bare(word) do
    word
    |> unquote_word()
    |> strip_quotes()
    |> String.reverse()
    |> strip_quotes()
    |> String.reverse()
  end

  defp unquote_word(word), do: unquote_word(word, [])
  defp unquote_word(<<?\\, c, rest::binary>>, acc), do: unquote_word(rest, [acc, c])
  defp unquote_word(<<c, rest::binary>>, acc) when c in ~c"'\"", do: unquote_word(rest, acc)
  defp unquote_word(<<c, rest::binary>>, acc), do: unquote_word(rest, [acc, c])
  defp unquote_word(<<>>, acc), do: IO.iodata_to_binary(acc)

  # The command up to the last one that opens a pull request: a directory change, or a move of
  # HEAD, anywhere before it decides where that one, or an earlier one, runs, and what it sends.
  defp before_last_opening(command) do
    case openings(command) do
      [] -> command
      starts -> binary_part(command, 0, List.last(starts))
    end
  end

  # The gate reads HEAD before the command runs. A git command before the pull request opens
  # that makes a commit or checks out another one would send what the mark does not cover, and
  # `GIT_DIR` or `GIT_WORK_TREE` point gh at another repository's HEAD. A `stash` or a `push`
  # leaves HEAD where it is. The subcommand is git's first word after its own options: those
  # that take a value (`-C dir`, `-c key=value`, `--work-tree x`, quoted or not) and those that
  # do not (`--no-pager`), so `git push origin revert-x` or `git log --grep merge` pass. A line
  # continued with `\` is read as one line. gh's own commands that check out are refused too:
  # `gh pr checkout`, after `-R x` or not, and `gh repo sync`. Each option is read one way only
  # (a possessive loop, a value that does not start with `-`), so no input makes the regex try
  # its options in more than one order.
  @moves_head ~r/
    (?<![\w.-])git
      (?: (?:\s|\\\n)+ (?: -[cC] | --(?:git-dir|work-tree|namespace|config-env|super-prefix) )
            # Never the word `git`, or every `git` in `git -c git -c …` would read to the end.
            (?:\s|\\\n)+ (?!git(?:\s|\\\n|$)) (?: "[^"]*" | '[^']*' | [^\s;&|"'-][^\s;&|]* )
        | (?:\s|\\\n)+ -[^\s;&|]+
      )*+
      (?:\s|\\\n)+
      (?: commit|checkout|switch|rebase|pull|merge|reset|am|cherry-pick|revert|bisect|filter-branch
        # Plumbing that moves HEAD: `update-ref HEAD …`, and `symbolic-ref HEAD <ref>`, the
        # writing form, not the reading one (`git symbolic-ref --short HEAD`).
        | update-ref
            (?: (?:[ \t]|\\\n)+ -[^\s;&|]+
                (?: (?:[ \t]|\\\n)+ (?!["']?HEAD["']?(?![\w-]))
                    (?: "[^"]*" | '[^']*' | [^\s;&|"'\\-][^\s;&|]* ) )? )*+
            # HEAD quoted or not.
            (?:[ \t]|\\\n)+ ["']?HEAD["']? (?![\w-])
        # `update-ref --stdin`, whose updates come in on stdin, HEAD's perhaps.
        | update-ref (?: (?:[ \t]|\\\n)+ (?!--stdin\b|git\b) [^\s;&|]+ )*+ (?:[ \t]|\\\n)+ --stdin
        | symbolic-ref (?: (?:[ \t]|\\\n)+ -[^\s;&|]+ )*+
            (?:[ \t]|\\\n)+ [^\s;&|<>-][^\s;&|<>]*
            (?:[ \t]|\\\n)+ (?![0-9]*[<>]) [^\s;&|<>-][^\s;&|]* )
      (?![\w-])
    | \bgh (?:\s|\\\n)+ repo (?:\s|\\\n)+ sync (?![\w-])
    | \bGIT_(?:DIR|WORK_TREE)=
  /x

  @changes_directory ~r/(?:^|[\s;&|('"`])(?:cd|pushd|popd)(?:\s|$)/

  # `env -C dir`, `env -iC dir` or `env --chdir=dir` (GNU takes `--c` for it), anywhere in a
  # simple command after `env`, quoted, as `$(env …)` or by its path (`/usr/bin/env`), on one
  # line or continued with `\`. Read word by word rather than by a regex, which tried again from
  # every `env` and took seconds on a command of many. Fails closed: a later program's `-C`
  # (`env FOO=1 git -C . status`) is read as env's.
  defp env_changes_directory?(text) do
    text
    |> String.replace(["\\\n", "$(", "`", "(", ")"], " ")
    |> String.split(["\n", ";", "&", "|"])
    |> Enum.any?(fn command ->
      words =
        command
        |> String.split()
        |> Enum.map(
          &(&1
            |> strip_quotes()
            |> String.reverse()
            |> strip_quotes()
            |> String.reverse())
        )

      case Enum.drop_while(words, &(Path.basename(&1) != "env")) do
        [_env | after_env] -> Enum.any?(after_env, &chdir_flag?/1)
        [] -> false
      end
    end)
  end

  # GNU env takes any prefix of a long option, and `--chdir` is its only one with a `c`.
  defp chdir_flag?("--c" <> _rest), do: true
  defp chdir_flag?("--" <> _rest), do: false
  defp chdir_flag?("-" <> flags), do: flags |> String.split("", trim: true) |> Enum.member?("C")
  defp chdir_flag?(_word), do: false

  # Quotes around a word, and a `\` before it (`\env`), dropped byte by byte, in time that
  # grows with it.
  defp strip_quotes(<<c, rest::binary>>) when c in ~c"'\"\\", do: strip_quotes(rest)
  defp strip_quotes(word), do: word

  defp head_stays(before) do
    if matches?(@moves_head, before) or pr_checkout?(before) do
      {:error,
       "this command moves HEAD (a commit, a checkout, a rebase…) or points git elsewhere " <>
         "before it opens the pull request, so the review mark would not cover what is sent; " <>
         "run that first, review the commit it makes, then open the pull request on its own"}
    else
      :ok
    end
  end

  defp dir_before(cwd, before) when is_binary(cwd) do
    {dir, rest} =
      case re(
             ~r/^\s*cd\s+(?:--\s+)?(?:"([^"]+)"|'([^']+)'|([^\s;&]+))\s*(?:&&|;)(.*)$/s,
             before,
             [{:capture, :all_but_first, :binary}]
           ) do
        :nomatch ->
          {cwd, before}

        {:match, groups} ->
          {groups |> Enum.take(3) |> Enum.find(&(&1 != "")) |> Path.expand(cwd),
           List.last(groups)}
      end

    # Any other `cd`, `pushd` or `popd`, a quoted one as in `bash -c 'cd ..'` included, and
    # `env -C`.
    if matches?(@changes_directory, rest) or env_changes_directory?(rest) do
      {:error,
       "cannot tell which working tree this command opens a pull request from; " <>
         "run it as `cd <worktree> && gh pr create ...`"}
    else
      {:ok, dir}
    end
  end

  defp dir_before(_cwd, _before), do: {:error, "the hook's input has no `cwd`"}

  defp decode(json) do
    case JSON.decode(json) do
      {:ok, input} when is_map(input) -> {:ok, input}
      _other -> {:error, "the hook's input is not a JSON object"}
    end
  end

  defp command(%{"tool_input" => %{"command" => command}}) when is_binary(command),
    do: {:ok, command}

  defp command(_input), do: {:error, "the hook's input has no command"}

  defp prune(marks) do
    cutoff = System.os_time(:second) - @mark_lifetime_days * 86_400

    # Another worktree may record, and prune, at the same time: a mark that is gone, or anything
    # but a mark, is left to it.
    for name <- File.ls!(marks),
        path = Path.join(marks, name),
        {:ok, %File.Stat{type: :regular, mtime: mtime}} <- [File.stat(path, time: :posix)],
        mtime < cutoff do
      _ = File.rm(path)
    end

    :ok
  end

  defp mark(dir, commit, opts) do
    with {:ok, git_dir} <- git(dir, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) do
      {:ok, Path.join([git_dir, option(opts, :marks), commit])}
    end
  end

  defp unreviewed_instruction(opts) do
    instruction = option(opts, :unreviewed)

    if opts[:harness] == :codex,
      do:
        String.replace(
          instruction,
          "mix ehos_app.review record",
          "mix ehos_app.review record --harness codex"
        ),
      else: instruction
  end

  defp option(opts, key),
    do: Keyword.get_lazy(opts, key, fn -> Keyword.fetch!(@defaults, key) end)

  defp clean({:ok, ""}), do: {:ok, ""}

  defp clean({:ok, _changes}),
    do: {:error, "the working tree has uncommitted changes; commit them, review, then record"}

  defp clean(error), do: error

  defp git(dir, args) do
    case System.find_executable("git") do
      nil ->
        {:error, "`git` is not installed"}

      git ->
        case System.cmd(git, ["-C", dir | args], stderr_to_stdout: true) do
          {output, 0} -> {:ok, String.trim(output)}
          {output, _status} -> {:error, "`git #{Enum.join(args, " ")}` failed:\n" <> output}
        end
    end
  end

  defp short(commit), do: String.slice(commit, 0, 12)

  # The pins are in `.claude/settings.json` at the top of the working tree, whichever directory
  # of it the task runs in: ehos-tools runs it from `packages/review`. A session outside any
  # repository has its settings where it runs.
  defp plugins(dir, opts) do
    case opts[:harness] do
      :codex -> dir |> top() |> EhosApp.CodexPlugins.check(Keyword.take(opts, [:command]))
      _claude -> dir |> top() |> EhosApp.Plugins.check(Keyword.take(opts, [:claude]))
    end
  end

  defp codex_plugins(dir, opts) do
    if opts[:harness] == :codex do
      with {:ok, ""} <- dir |> git(["status", "--porcelain"]) |> clean(),
           {:ok, _notes} <- plugins(dir, opts),
           do: :ok
    else
      :ok
    end
  end

  defp top(dir) do
    case git(dir, ["rev-parse", "--show-toplevel"]) do
      {:ok, root} -> root
      {:error, _message} -> dir
    end
  end
end
