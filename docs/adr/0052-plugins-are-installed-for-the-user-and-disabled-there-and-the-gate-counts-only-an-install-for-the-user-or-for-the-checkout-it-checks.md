---
status: accepted
date: 2026-12-08
decision-makers: [emil]
consulted: []
---

# T-52 · The plugins are installed for the user and disabled there, and the gate counts only an install for the user or for the checkout it checks

## In short

The review gate tells a person how to install the plugins that a repository asks for. Its advice installed them for one folder. Claude Code starts each desktop session in a new folder. The next session did not have the skills, and the gate did not see it. Now the gate tells the person to install each plugin for their whole machine and to switch it off there. Each repository then switches on only the plugins that it asks for. The gate also refuses a plugin that the repository asks for when the machine has no install that its sessions load.

## Context and problem statement

[T-22](0022-a-session-is-told-and-a-pull-request-refused-when-the-machine-holds-an-older-tag-of-a-pinned-marketplace.md)
made the review gate compare the plugins a repository pins with what the machine has, and print
the commands that move the machine. Its message told the person to run
`claude plugin install <id> --scope project` "in this checkout", and it counted a plugin installed
for any checkout, because "a session in a checkout with no install of its own still loads the
plugin".

That is not what Claude Code does. Each desktop session runs in a new worktree,
`.claude/worktrees/<name>`, and an install with scope `project` or `local` is recorded for one
path. On 8 December 2026, after `claude plugin marketplace remove ehos-tools` and `add`, the only
installs of `ehos-dev`, `ehos-core` and `diagram-design` were for one eh-os worktree
(`claude plugin list --json`). Sessions in new worktrees of ehos-tools and eh-os did not know
`ehos-core:plan`, and the gate passed them. The removal had also uninstalled every earlier install
of the marketplace's plugins, in every project on the machine, which the message did not say. The
same check did not look at a plugin the tag does not name, so a machine without `ehos-core` passed
too ([#1232](https://github.com/EmpoweredHouse/ehos-tools/issues/1232)).

## Decision drivers

- A new worktree has the plugins the repository enables, with no step for each worktree.
- A repository loads only the plugins it enables: `ehos-dev` not in an application, `ehos-app`
  not in eh-os, as T-22's pins assume.
- The gate refuses what it can see is wrong: a plugin the repository enables that no session here
  would load.
- Nothing changes the person's Claude Code configuration without them (T-22).

## Considered options

1. **Install for the user**: `claude plugin install <id> --scope user`.
2. **Install for the user, then disable it there**: `claude plugin install <id> --scope user`,
   then `claude plugin disable <id> --scope user`.
3. **Install for the project, in each worktree**: T-22's advice, repeated in every new worktree.

## Decision outcome

Chosen option: **"Install for the user, then disable it there"**, because it is the only option
that gives every worktree the plugin and still leaves each repository to enable its own.

An install for the user makes the plugin available at every path on the machine, and
`claude plugin install --scope user` also writes `"<id>": true` into the user's
`~/.claude/settings.json`, which enables it in every repository. `claude plugin disable --scope
user` writes `false` there instead. A repository's `.claude/settings.json` takes precedence over
the user's, so the plugin is enabled where the repository enables it, and only there. Checked in
an isolated `HOME` on 8 December 2026: after the two commands, `claude plugin list --json` reports
`ehos-core@ehos-tools` enabled in a repository that enables it, and disabled in one that does not;
a session started with `claude -p` in the first lists `ehos-core:plan` and `ehos-core:retro`, and
one in the second lists neither.

The gate (`EhosApp.Plugins`) changes in four ways:

- **What counts.** A plugin is installed when `claude plugin list --json` reports it with scope
  `user` or `managed` (an install an administrator manages, which loads at every path), or with a
  `projectPath` equal to the working tree the gate checks. An install for another
  checkout no longer counts. This replaces T-22's rule that any checkout's install counts.
- **An enabled plugin with no such install refuses**, also one whose name the tag does not carry
  (`ehos-core`, `diagram-design`). Its version is not compared, since the tag names one version
  only.
- **The advice** for a missing plugin is the two commands of the chosen option. For a plugin
  installed at an older version than the tag names, it is `claude plugin update <id> --scope user`
  when the plugin is installed for the user, and otherwise the two commands of the chosen option.
- **The removal step** says that `claude plugin marketplace remove` uninstalls the marketplace's
  plugins in every project on the machine, and the message says that a later tag than the pin
  passes, so a machine moves only forward.

The same check runs in every application's gate (`EhosApp.Review`), with `ehos-app`, so
applications get the same advice with the next `ehos_app`.

### Consequences

- Good, because a new worktree loads the plugins its repository enables, with no step.
- Good, because the gate now refuses the state that started this record: a machine whose new
  sessions run without the skills.
- Bad, because a machine that has only installs for a project or a checkout is refused once, until
  the person runs the two commands. The message names them.
- Bad, because the advice relies on a repository's settings taking precedence over the user's for
  `enabledPlugins`, which a session showed on 8 December 2026 but which no test here holds. If Claude Code
  changes it, the plugins load nowhere, and sessions say a skill is unknown. The check is manual
  and dated, since it needs a signed-in Claude Code: a later release that changes the precedence
  is caught by nobody until a session misses a skill.
- Bad, because a person who wants a plugin of these marketplaces in a repository that does not
  enable it now enables it there themselves.
- Neutral: the version of a plugin the tag does not name is still not compared. T-33's
  Confirmation keeps that check for later.

### Confirmation

- `EhosApp.PluginsTest`: an install for the user passes; a managed install passes; an install for this tree passes; an
  install for another checkout alone refuses; an enabled plugin with no install refuses, with the
  two commands; the removal step warns that every project loses the plugins.

## Pros and cons of the options

### Install for the user

- Good, because it is one command, and every worktree has the plugin.
- Bad, because it enables every plugin in every repository: `ehos-dev` and `ehos-core` in each
  application, `ehos-app` in eh-os, two `elixir` and two `pull-request` skills side by side in one
  session.

### Install for the user, then disable it there

- Good, because every worktree has the plugin, and only a repository that enables it loads it.
- Bad, because it is two commands for each plugin, and it relies on the precedence above.

### Install for the project, in each worktree

- Good, because it is what T-22 said, and changes nothing.
- Bad, because every new session starts without the skills until someone runs the command again.

## More information

Decided under [#1530](https://github.com/EmpoweredHouse/ehos-tools/issues/1530), decisions 1, 2
and 8. Amends
[T-22](0022-a-session-is-told-and-a-pull-request-refused-when-the-machine-holds-an-older-tag-of-a-pinned-marketplace.md).
Closes [#1232](https://github.com/EmpoweredHouse/ehos-tools/issues/1232) in its smaller form.
The red team of #1530's plan read this record; its report is on that issue.
