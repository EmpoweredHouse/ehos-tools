---
status: accepted
date: 2026-12-08
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1519]
---

# T-52 · A platform command with no installation named or current uses the only server on the computer, and every command at a terminal says its installation and where it came from; amends T-13

## Context and problem statement

[T-13](0013-ehosctl-runs-the-platform-plane-s-tools-pinned-through-mise-and-keeps-an-installation-s-server-under-the-name-its-governed-commands-use.md)
gives a platform command (`server *`, `install`, `upgrade`) the installation `--installation`
names, else `EHOSCTL_INSTALLATION`, else the current one, else `trial`. Only `ehosctl login` and
`ehosctl installations use` make an installation current, and only one that `config.json` knows,
with a URL. An installation administrator who received a copy with `ehosctl server import` has a
server in `~/.ehos/<name>/` and nothing current until they sign in. Every command then fell back to
`trial`, found no server under it, and was refused with "Run the command again with
`--installation NAME`" (ehos-tools#194), on a computer that has that one server.

Nothing said which installation a command acted on, or why. A governed command printed
`Installation: NAME (URL)` before it ran
([T-07](0007-ehosctl-keeps-installations-as-named-contexts-in-a-json-file-in-the-users-config-directory.md)'s
order, `Ehosctl.CLI`), with no source; a platform command printed nothing. A person who works with
several installations, or in several projects that use different ones through
`EHOSCTL_INSTALLATION`, learned the installation only from the result.

A link from a project's directory to an installation, kept in `config.json`, was considered and
left for later: it changes the file's contract and adds commands, before these two smaller changes
show whether it is needed.

## Decision drivers

1. **One name, one installation, on both planes** (T-13's driver 3) is kept.
2. **A command never acts on a name the person did not type or choose**, against the one they did
   choose (ehos-tools#194).
3. **The person sees the installation before the command changes anything**, and where it came
   from, without a change to what a script reads.
4. **`server down` names its installation in the person's own words** (ehos-tools#430) whatever the
   default.

## Considered options

1. **The only server, when nothing is named or current**, and the installation and its source on
   stderr for every command at a terminal.
2. **The only server also when the current installation has none here**, and the same line.
3. **No new default**: the line alone, and `EHOSCTL_INSTALLATION` for a person with one server.

## Decision outcome

Chosen option: **"The only server, when nothing is named or current"**, because it removes the
refusal on a computer with one server, and never overrides a current installation the person chose.

- **The order of a platform command** is `--installation`, else `EHOSCTL_INSTALLATION`, else the
  current installation, else the one installation whose server's state is in `~/.ehos`, else
  `trial`. With several servers and nothing current it is `trial`, refused as before unless `trial`
  is one of them. `up` does not take the only server: with no name given, it takes the current
  installation or `trial` as before. After `down` the installation's folder stays, so a bare `up`
  would make again the server that `down` removed. `adopt` still needs `--installation`, and
  `down --yes` still takes only `--installation` from the command line.
- **The order of a governed command** is T-07's and does not change.
- **The line.** Before it acts, every command that talks to an installation prints on stderr the
  installation and where it came from: `--installation`, `EHOSCTL_INSTALLATION`, `EHOSCTL_URL`, the
  current installation, the only server on this computer, or `trial` when no installation is named
  or current. A platform command prints it once its name is settled; a governed command that
  chooses its installation itself (`verify`, `changelog`, `versions`) prints it when one is chosen.
  `login` does not, since the person gives it the installation. It is printed only at a terminal,
  and not under `--json` or in CI (`CI` set), as the governed line was.

### Consequences

- Good, because after `server import` on a computer with no other server, `ehosctl server tunnel`
  needs no flag.
- Good, because a person who keeps a different installation per project in an untracked
  `mise.local.toml` (`EHOSCTL_INSTALLATION`) sees which one applies, and why, on every command.
- Bad, because a second server on the computer changes what a bare command does: it is refused, and
  names the servers. Mitigation: the refusal says to give `--installation`, as before.
- Bad, because `up` still needs `--installation` on a computer with one server and nothing current.
  It is the one command that can make a server again after `down`, so it does not take the only
  server of another installation: a bare `up` makes again only the current installation's server, or
  `trial`'s, as before.
- Neutral: the line is one more line on stderr at a terminal; output on stdout, `--json` and exit
  codes do not change.

### Confirmation

- `Ehosctl.ServerTest`, "installation/2": the only server when nothing is named or current; not it
  when another installation is current; `trial` with none or several; not it for `up`, which
  refuses as before but for `trial`'s server.
- `Ehosctl.ServerTest`, `Ehosctl.GovernedTest`: the line and its source for each case, and none
  under `--json`, `CI` or without a terminal; `Ehosctl.ServerExportTest`: none under `--json` for
  a command that is not governed, as `Ehosctl.CLI` hands `--json` to every such command.

## Pros and cons of the options

### The only server, when nothing is named or current

- Good, because the common case, one server and no sign-in yet, needs no flag, but for `up`.
- Good, because a current installation always wins, as ehos-tools#194 asks.
- Bad, because a person who signed in under another name than their server's still gives
  `--installation`.

### The only server also when the current installation has none here

- Good, because a server made before `login` named installations (under `trial`) needs no flag
  either.
- Bad, because the command acts on a name the person neither typed nor chose, against the one they
  chose: the case ehos-tools#194 made a refusal.

### No new default

- Good, because nothing changes what a command acts on.
- Bad, because every command on a computer with one server and no sign-in is refused until the
  person gives the name, which the refusal itself already knows.

## More information

Decided under [ehos-tools#1519](https://github.com/EmpoweredHouse/ehos-tools/issues/1519), by Emil
on 7 December 2026. The installation per project, kept by `ehosctl` itself, was set aside there;
revisit it if `EHOSCTL_INSTALLATION` per directory and this line prove not enough.
