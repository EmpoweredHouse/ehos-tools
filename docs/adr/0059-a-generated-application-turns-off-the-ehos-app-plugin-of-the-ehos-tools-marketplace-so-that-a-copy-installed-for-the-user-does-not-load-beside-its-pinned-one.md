---
status: accepted
date: 2026-12-21
decision-makers: [emil]
consulted: []
---

# T-59 · A generated application turns off the `ehos-app` plugin of the `ehos-tools` marketplace, so that a copy installed for the user does not load beside its pinned one

## In short

A developer who finds EHOS on GitHub can install its assistant plugin before they make an
application. The plugin then tells the assistant how to start and deploy. But each application
that `ehosctl init` makes already turns on the same plugin, at the version its template pins.
Without a change, the assistant in that application has two copies of the same instructions,
and one of them is not the pinned version. After this decision, the template turns off the copy
from the developer's own install in each application it writes. The developer keeps the plugin
for the work before an application exists. In the application, only the pinned copy loads.

## Context and problem statement

The README of ehos-tools gains a section on how to work with an AI agent. It tells the developer to
add this repository's marketplace and install the plugin of applications:
`claude plugin marketplace add EmpoweredHouse/ehos-tools`, then
`claude plugin install ehos-app@ehos-tools`. That install is for the user, which is the default
scope of `claude plugin install`. The plugin then loads in every folder, before `ehosctl init` too,
where its skill `golden-path` says how to start.

A generated project does not take the plugin from that marketplace. Its `.claude/settings.json`
enables `ehos-app@ehos-app`, from the marketplace `ehos-app` at the tag of the plugin's release,
read from `.claude-plugin/ehos-app.json` with `path:`
([T-16](0016-applications-take-the-ehos-app-plugin-from-a-marketplace-of-its-own-name.md)). The
command line cannot add a marketplace with `path:`, so the README cannot name that marketplace. In
a generated project the plugin would load twice: `ehos-app@ehos-app` at the pin, and
`ehos-app@ehos-tools` at the tag the user's marketplace holds, `main` by default. Both have the
name `ehos-app`, so their skills have the same names.

T-16 settles a developer's own `ehos-tools` marketplace in the project's settings: the installer
then turns `ehos-app@ehos-app` off. It says nothing about an install for the user.
[T-53](0053-plugins-are-installed-for-the-user-and-disabled-there-and-the-gate-counts-only-an-install-for-the-user-or-for-the-checkout-it-checks.md)
installs the project's plugins for the user and disables them there, so that a repository loads
only what it enables. It does not cover a plugin the user enabled for every folder.

Claude Code merges `enabledPlugins` key by key, and the project's settings come after the user's:
"For each plugin id, the value that applies is the one from the highest-precedence source that
mentions the id" ([how plugins load](https://code.claude.com/docs/en/plugins/loading),
[settings precedence](https://code.claude.com/docs/en/settings)). So a project's `false` turns off a
plugin the user enabled, and a developer's `.claude/settings.local.json` can turn it on again.

## Decision drivers

- In a generated project, the skills of `ehos-app` are the version its template pins (T-15, T-16).
- A developer can have the plugin before an application exists, with two commands they can type.
- What the developer wrote in the project's settings stays theirs.

## Considered options

1. The installer writes `"ehos-app@ehos-tools": false` into the project's settings
2. The README tells the developer to turn the plugin off in each application by hand
3. The README installs nothing; the plugin arrives only with a generated project

## Decision outcome

Chosen option: **"The installer writes `"ehos-app@ehos-tools": false`"**, because it is the only one
that gives the plugin before `init` and keeps the pinned copy alone in the application, with no
step for the developer.

- The installer adds `"ehos-app@ehos-tools": false` to `enabledPlugins`, after the entries of the
  template's plugins, when the settings have no entry for that id.
- An entry the developer wrote for that id stays as it is. So does the case of T-16, where the
  project declares an `ehos-tools` marketplace of the developer's and enables the plugin from it.
- The project declares no `ehos-tools` marketplace for it. The entry names a plugin only to turn
  it off.

### Consequences

- Good, because a developer who followed the README sees each skill of `ehos-app` once in an
  application, at the pinned version.
- Good, because an install for the user, the default of `claude plugin install`, needs no step
  after `init`.
- Bad, because the settings of every project name a marketplace they do not declare. Claude Code
  reports a plugin of a marketplace it does not know when that plugin is on; that it says nothing
  for one that is off is what the documentation implies, not what was run. If it reports one, this
  record is revisited.
- Bad, because 0.9 gave the plugin the same id, `ehos-app@ehos-tools`, and the installer reads a
  `false` under it as the developer's decline (T-16). It reads it so only while the project
  declares a marketplace `ehos-tools`. In a project that declares one, the installer cannot tell
  this entry from 0.9's: if the developer deletes the entry of `ehos-app@ehos-app` there, the next
  install writes it back turned off.
- Bad, because the copy the README installs follows the default branch of ehos-tools, not a
  release tag: a skill merged and not yet released reaches the agent of every developer who
  installed it, in every folder. There is no project before `init` to pin it from. The plugin
  holds skills alone, with no hook or server, so it runs nothing outside Claude Code's own
  permission prompts.
- Bad, because a machine where Claude Code trusted eh-os, ehos-tools or ehos_contract has the
  marketplace `ehos-tools` already, at an `ehos-dev` tag, and Claude Code keeps one marketplace
  per name. What a second `claude plugin marketplace add` of that name does was not tried: if it
  moves the marketplace to the default branch, the review gate of those repositories refuses
  until the person moves it back. The README tells such a reader to run the second command alone.
- Bad, because the copy installed for the user loads in eh-os, ehos-tools and ehos_contract too,
  beside `ehos-dev`'s skills of the same names. ehos-tools' own settings turn it off in the same
  pull request; eh-os and ehos_contract take the same line in a change of their own.
- Bad, because `ehos-core@ehos-tools` installed for the user would still load beside
  `ehos-core@ehos-app`. The README installs only `ehos-app`; a second plugin it names takes an
  entry here too.
- Neutral: `EhosApp.Plugins` reads only the plugins a project turns on, so the review gate does
  not change.

### Confirmation

`Mix.Tasks.EhosApp.InstallTest.AgentHarness` (`packages/ehos_app/test/ehos_app_install/agent_harness_test.exs`)
checks that a new project's settings turn off `ehos-app@ehos-tools`, that a second install changes
nothing, and that the developer's `true` for that id stays.

## Pros and cons of the options

### The installer writes `"ehos-app@ehos-tools": false`

- Good, because nothing depends on the developer remembering a step.
- Bad, because it names, in each project, a plugin the developer may never have installed.

### The README tells the developer to turn it off by hand

- Good, because the template does not change.
- Bad, because `claude plugin disable … --scope local` holds for one checkout, and each worktree is a
  new one (T-53). The duplicate returns in each new session.

### The README installs nothing

- Good, because there is never a second copy.
- Bad, because before `init` the assistant has no plugin, and the developer who found EHOS on GitHub
  asks it how to start with nothing to read.

## More information

Decided under [#1726](https://github.com/EmpoweredHouse/ehos-tools/issues/1726). The case for the section in the
README: an index of documents that an agent always loads did better than a skill it must choose,
which is why the generated `AGENTS.md` names the golden path too, and the skill is the second path.
