---
status: accepted
date: 2026-12-10
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1555]
---

# T-56 · `ehosctl` keeps a link from each repository to an installation in `config.json`, and a command in a linked repository uses it; amends T-07, T-13 and T-52

## Context and problem statement

A developer often works on several applications on one computer, each on its own installation.
[T-07](0007-ehosctl-keeps-installations-as-named-contexts-in-a-json-file-in-the-users-config-directory.md)
gives a governed command the installation `--installation` names, else `EHOSCTL_INSTALLATION`,
else the current one, and
[T-13](0013-ehosctl-runs-the-platform-plane-s-tools-pinned-through-mise-and-keeps-an-installation-s-server-under-the-name-its-governed-commands-use.md)
gives a platform command the same order. The current installation is one setting for the whole
computer: `ehosctl installations use` or `ehosctl login` in one project changes what every other
directory uses. A developer who moves to another project acts on the wrong installation unless they
type `--installation` or keep `EHOSCTL_INSTALLATION` in an untracked file of each project.

[T-52](0052-a-platform-command-with-no-installation-named-or-current-uses-the-only-server-on-the-computer-and-every-command-says-its-installation-and-where-it-came-from.md)
made every command say its installation and where it came from, and set a link per project aside
until those two changes showed whether it is needed. The user decided its shape on 7 December 2026,
in ehos-tools#1555, "Decided": the link is kept in `config.json`, a project is known by its
repository, and the link comes after the two names a person gives and before the current
installation. This record holds that shape and the decisions taken on 10 December 2026 to build it.

## Decision drivers

1. **Each project acts on its own installation with nothing typed**, in every worktree and clone of
   its repository.
2. **No file of the project holds the link.** An installation's name is each person's own (T-07),
   so it cannot be committed, and an untracked file is missing from every new worktree and clone.
3. **A name the person gives still wins**, and the person sees on every command where the
   installation came from (T-52).
4. **`config.json` is never read in part or written back without what was not understood** (T-07),
   also by an older `ehosctl` on the same computer.
5. **No secret reaches `config.json`**, which holds none (T-07, T-08).

## Considered options

1. **A link per repository in `config.json`**, the repository known by its `origin`, else by git's
   common directory.
2. **A file in the project**, such as `.ehosctl.json`, untracked.
3. **No link**: `EHOSCTL_INSTALLATION` per directory in an untracked `mise.local.toml`, and T-52's
   line.

## Decision outcome

Chosen option: **"A link per repository in `config.json`"**, because every worktree and clone of a
repository shares it with nothing to do, and no file of the project holds a person's names.

- **The key of a repository** is its `origin` as `host/path`: no scheme, no user, password or
  token, no `.git`, no trailing `/`, the host in lower case and the path as it is. A clone over SSH
  and one over HTTPS share the link, and a token in a URL never reaches the file. An `origin` that
  is a path on the disk, and a repository with no `origin`, are known by the absolute path of
  `git rev-parse --git-common-dir`, which every worktree of the repository shares. The application's
  name is not the key: two companies can each have an application of the same name.
- **The order of a governed command** is `--installation`, `EHOSCTL_INSTALLATION`, the address
  `EHOSCTL_URL` gives (T-18), the repository's link, the current installation. A variable the person
  or a job sets wins over a link kept on the computer, as `EHOSCTL_INSTALLATION` does.
- **The order of a platform command** (`server *`, `install`, `upgrade`) is `--installation`,
  `EHOSCTL_INSTALLATION`, the repository's link, the current installation, then T-52's only server
  (not for `up`), then `trial`. Where this computer has servers, `up` makes a new server only for
  a name the person gives, so it refuses a linked installation that has no server here, as it
  refuses the current one. Where it has none, the link names the first server, as the current
  installation does.
- **`ehosctl login` with no address** signs in again to the installation the order of a governed
  command names, the link included, so that it signs in to the installation a refusal in the
  project came from. A sign-in to the link's installation leaves the current installation as it
  was: the link holds in its project alone.
- **The line** says "from this project" for a link. In a repository with no link, when the
  installation is the current one, the only server or `trial`, it says that the project has no link
  and names `ehosctl link`. In an application's directory it names the application the command
  acts on: the one the command was given, else the directory's.
- **The application** of a directory is the `"application"` of the manifest that `ehosctl verify`
  last wrote in its Mix project, the nearest directory with a `mix.exs` up to the top of the
  repository: the name EHOS reads in a deployment. A Mix project in a subdirectory, such as a
  service, never takes the application of the top. Before the first `verify` it is not known. A
  required `--app` (`domains`, `secrets`, `template entries`, `template service-entries`) takes it
  when it is left out. An optional `--app` keeps its meaning when left out, and a positional
  `<application>` stays required.
- **The commands** are `ehosctl link [--installation NAME]`, which links the repository to the named
  or the current installation, `ehosctl link --show`, and `ehosctl unlink`, on the local plane, each
  a change through `Ehosctl.Config.update/2` under the file's lock. `installations use` stays
  global, and says in a linked repository that the link wins. `installations remove` removes the
  links to the installation it removes, and says how many. `ehosctl init` does not link: it chooses
  no installation, and a new project has no `origin` yet, so a link by its git directory would be
  lost when the developer adds one.
- **The file.** `config.json` keeps the links under `"links"`, a key to an installation's name, and
  says `"version": 2` when it holds one, `1` when it holds none. A link names an installation the
  file knows, as `"current"` does, and follows that name, also when a sign-in moves the name to
  another address. A key with a control character is not kept: such a repository has no link. An
  older `ehosctl` refuses a file of version 2 and says to install a later one; with version 1 it
  would read the file and drop every link at its next write, with no message.

### Consequences

- Good, because a developer with two projects on two installations types no flag and sets no
  variable, and a new worktree has the link of its repository.
- Good, because the line says which installation and which application before the command acts,
  and says when a project has no link.
- Bad, because an older `ehosctl` on the same computer refuses `config.json` once it holds a link.
  Mitigation: it says to install a later version. `ehosctl unlink` in each linked repository, or
  `installations remove` of each linked installation, brings the file back to version 1, and so
  does removing `"links"` from the file by hand for a repository that is gone.
- Bad, because a link made before the repository has an `origin` is kept under its git directory,
  and is not found once `origin` is added. Mitigation: the line says the project has no link, and
  `ehosctl link` makes it again.
- Bad, because two repositories whose paths differ only in case are two projects, also on a host
  that reads paths without case.
- Neutral: `--env` is not part of the link.

### Confirmation

- `Ehosctl.ConfigTest`: the links are read and written, version 2 with a link and 1 without, a link
  to an unknown installation is refused, and `remove/2` removes the links to its installation.
- `Ehosctl.ProjectKeyTest`: the key of `origin` in its forms, with no secret, and of a repository
  with no `origin`, from a worktree too, with the real git.
- `Ehosctl.GovernedTest`, `Ehosctl.ServerTest`: the order, and the line for a link and for a
  repository with no link.
- `Ehosctl.CommandTest` lists `link` and `unlink` on the local plane.

## Pros and cons of the options

### A link per repository in `config.json`

- Good, because every worktree and clone shares it, and the project holds nothing of the person's.
- Bad, because the file changes its contract, and an older `ehosctl` refuses it once a link is
  there.

### A file in the project

- Good, because the link is beside the code, and the file of `ehosctl` does not change.
- Bad, because it is missing from each new worktree and clone, and a person who commits it by
  mistake commits their own names.

### No link

- Good, because nothing changes in `ehosctl`.
- Bad, because each project of each developer needs a file by hand, again in every worktree, and
  `installations use` in one project still changes what every project without that file uses.

## More information

Decided under [ehos-tools#1555](https://github.com/EmpoweredHouse/ehos-tools/issues/1555): its
"Decided" by the user on 7 December 2026, and the decisions of its plan on 10 December 2026.
Revisit if `--env` per project is asked for, or if a positional `<application>` should take the
project's application too.
