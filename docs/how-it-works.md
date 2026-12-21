# How ehos-tools works

This page tells how `ehosctl init` builds a new application, which rules the design keeps, and
where the work on ehos-tools is recorded. It is for a developer who wants to know what the tools
do before they trust them, and for a contributor.

## What `ehosctl init` does

`ehosctl init shop` runs standard generators under a pinned toolchain, then runs the installer of
the application template `ehos_app` in the new project:

```mermaid
flowchart LR
  A["ehosctl init shop"] --> B["mise exec<br/>pinned Erlang + Elixir"]
  B --> C["mix igniter.new<br/>--with phx.new"]
  C --> D["phx.new<br/>Phoenix + Postgres"]
  C --> E["mix ehos_app.install"]
  E --> F["oban.install"]
  E --> G["ehos_contract, ehos_design<br/>config · migrations · children"]
  E --> H["ehos.yaml · docs · CI<br/>Dockerfile · plugin settings"]
```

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
