# How ehos-tools works

This page tells how `ehosctl init` builds a new application, which rules the design keeps, and
where the work on ehos-tools is recorded. It is for a developer who wants to know what the tools
do before they trust them, and for a contributor.

## What `ehosctl init` does

`ehosctl init shop` runs standard generators under a pinned toolchain, then installs the
application template `ehos_app` in the new project:

![ehosctl init installs the generators, generates a Phoenix project and installs the application
template in it, under the pinned Erlang and Elixir, then commits it](img/init.svg)

1. `ehosctl` installs Hex and the generators `phx_new` and `igniter_new` into a directory of
   its own.
2. `mix igniter.new` generates the Phoenix project, with PostgreSQL, through `phx.new`.
3. `ehosctl` installs the application template `ehos_app` in the new project, at the commit
   that `ehosctl` pins.
4. The application template runs the installer of Oban, which writes the config, the migration
   and the supervision child of Oban.
5. It adds `ehos_contract` and `ehos_contract_auth`, with their config, their migrations and
   their supervision children.
6. It writes `ehos.yaml`, the health endpoints, the runtime config, the CI workflow,
   `.tool-versions` and the layer of `ehos_design`.
7. It writes the agent harness: `AGENTS.md`, the other docs, the plugin settings and a test
   that checks them.
8. `mix phx.gen.release` writes the release and the Dockerfile.
9. `ehosctl` formats the project through mise, then makes its first commit, on the branch
   `main`, with git alone.

First, `ehosctl` runs `mise install` for the pinned Erlang and Elixir. mise does nothing when
they are installed. Then `ehosctl` runs each Mix command through `mise exec`, under these
versions. Only the commit runs outside mise.

Each release of `ehosctl` pins one application template:

- [`template.ex`](../packages/ehosctl/lib/ehosctl/template.ex) pins the Erlang and Elixir versions,
  and the `phx_new` and `igniter_new` archives.
- [`pins.json`](../packages/ehosctl/priv/pins.json) pins the commit of `ehos_app`.

So one version of `ehosctl` generates the same project on each machine, as `phx_new` does.
[What a generated application gets](../packages/ehos_app/README.md#what-a-generated-application-gets)
lists the files of the project.

## The rules that the design keeps

- **Standard tools, composed.** Phoenix generates the application, and Igniter changes it. Oban
  installs itself through its own installer. Burrito packages the command-line tool, and mise
  gives the toolchain. The code in this repository is only what is specific to EHOS.
- **One toolchain from the laptop to the image.** `init` writes into `.tool-versions` the versions
  that it runs under. The generated Dockerfile builds with the same versions.
- **No global change.** The archives of the generators are in a directory that `ehosctl` owns. The
  toolchain is in the directory of mise. Your own `~/.mix` and the defaults of your version manager
  do not change.
- **Idempotent and upgradable.** A second run of the installer changes nothing, and a test checks
  this. An existing project takes a later template when it moves its `ehos_app` dependency and runs
  `mix ehos_app.install` again.

Where these packages are in EHOS as a whole is in the
[architecture of EHOS](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/ARCHITECTURE.md).

## Where the work is recorded

ehos-tools has no roadmap of its own. The maintainers plan its work in the stages of EHOS, in the
[roadmap of EHOS](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/ROADMAP.md). In this
repository:

- [GitHub issues](https://github.com/EmpoweredHouse/ehos-tools/issues) hold the part of a step that
  is done here, and the follow-ups that a review left.
- [`docs/adr/`](adr/README.md) holds the decisions about how ehos-tools is built.
- [`research.md`](research.md) tells why the stack is Burrito, Igniter, mise and a Homebrew tap.
  [`spike.md`](spike.md) records the first spike of September 2026.
- The `CHANGELOG.md` of each package tells what changed for its user, version by version.

[CONTRIBUTING.md, "Where the work is recorded"](../CONTRIBUTING.md#where-the-work-is-recorded) tells
which question each place answers, and when it changes.

## Background

- [T-02](adr/0002-a-project-takes-a-later-ehos-app-by-running-the-installer-again.md): a project
  takes a later `ehos_app` when it runs the installer again.

## Next steps

- [The golden path](golden-path.md): from an empty machine to an application deployed on EHOS.
- [CONTRIBUTING.md](../CONTRIBUTING.md): how to change ehos-tools.
