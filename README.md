# ehos-tools

[![CI](https://github.com/EmpoweredHouse/ehos-tools/actions/workflows/ci.yml/badge.svg)](https://github.com/EmpoweredHouse/ehos-tools/actions/workflows/ci.yml)
[![Latest release of ehosctl](https://img.shields.io/github/v/release/EmpoweredHouse/ehos-tools?label=ehosctl)](https://github.com/EmpoweredHouse/ehos-tools/releases/latest)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

ehos-tools holds `ehosctl`, the command-line tool for EHOS, and the Elixir template and libraries
that an EHOS application is built from. EHOS is a platform that deploys and governs the internal
applications of a company, such as billing, approvals or equipment. An application on EHOS is a
Phoenix project. Its business rules are contracts: the commands that people can give, and the
events that follow. The [glossary of ehos_contract](https://github.com/EmpoweredHouse/ehos_contract/blob/main/packages/ehos_contract/docs/glossary.md)
defines these words.

> **Status: in use, before version 1.0.** Applications in production use were generated with
> `ehosctl` and run on EHOS. Commands and the template can change between minor versions. Read the
> [changelog of `ehosctl`](packages/ehosctl/CHANGELOG.md) before you upgrade.

## Where ehos-tools fits in EHOS

EHOS is made of three repositories:

| Repository | What it holds | License |
| --- | --- | --- |
| [eh-os](https://github.com/EmpoweredHouse/eh-os) | The platform: the console, the API and the Kubernetes operator that deploy, secure, record and connect the applications of a company. The repository is private for now. | Elastic License 2.0 |
| ehos-tools, this repository | The tools to build on EHOS: `ehosctl`, the command-line tool; `ehos_app`, the application template; `ehos_design`, the design system. It also holds the libraries that EHOS and its applications share, listed below. | Apache License 2.0 |
| [ehos_contract](https://github.com/EmpoweredHouse/ehos_contract) | The contract language and its engine. A team describes one part of its business as commands, events and queries, and the application runs that contract. It also holds `ehos_contract_auth`, which verifies the credentials that EHOS issues, and signs people in to an application. | Apache License 2.0 |

The three work together:

1. A developer generates an application with `ehosctl`, from the template `ehos_app`.
2. The application describes its business as contracts, in `ehos_contract`.
3. EHOS deploys the application, and controls which person may give each command of its contracts.

## Get started

You need [mise](https://mise.jdx.dev) and Docker. You do not need Erlang or Elixir: `ehosctl`
carries its own runtime, and mise installs the runtime of the project.

1. Install `ehosctl`:

   ```sh
   mise use -g github:EmpoweredHouse/ehos-tools
   ```

   If GitHub refuses mise, give mise a token, as
   [A GitHub token for mise](packages/ehosctl/README.md#a-github-token-for-mise) says.

2. Generate an application:

   ```sh
   ehosctl init shop
   ```

   After about a minute and a half, `init` makes the first commit and prints:

   ```text
   ✓ ehosctl created the application shop in shop/.
   ```

   Under that line, it gives the directory, the Erlang and Elixir versions that the project pins,
   and the name of the application in EHOS.

3. Start Docker, then run the checks of the application:

   ```sh
   cd shop
   mix setup
   mix precommit
   ```

   `mix setup` starts PostgreSQL in Docker. `mix precommit` runs the tests and the other checks.

The application is now ready to change and to deploy. Its own `README.md` and `DEVELOPMENT.md`
are the guide from here.

`ehosctl` runs on macOS and Linux, on arm64 and x64. [`ehosctl`'s README](packages/ehosctl/README.md#installing)
tells how to install it without mise, with asdf, or on Windows.

## Next steps

| If you want to | Read |
| --- | --- |
| Deploy the application to EHOS and use it, step by step | [The golden path](docs/golden-path.md) |
| Sign in to the application on your own computer | [Try an application on a local EHOS](docs/local-ehos.md) |
| Know what a generated application holds | [What a generated application gets](packages/ehos_app/README.md#what-a-generated-application-gets) |
| Know what each command of `ehosctl` does | [The commands of `ehosctl`](packages/ehosctl/docs/commands.md) |
| Know how `init` builds a project, and why | [How ehos-tools works](docs/how-it-works.md) |
| See what changed in a release | The `CHANGELOG.md` of each package, in the tables below |

## The generated project's CI

The CI of a generated application reads `ehos_contract` and `ehos_design` from public
repositories, and installs `ehosctl` from the public releases of ehos-tools. It uses only the token
that GitHub gives each job. A new repository needs no secret before its first run. If the CI of an
older application asks for the secrets `EHOS_CI_APP_ID` and `EHOS_CI_APP_PRIVATE_KEY`, take a later
`ehos_app`, as [its README](packages/ehos_app/README.md#on-an-existing-project-and-running-it-again)
says. [The application's CI](packages/ehos_app/README.md#the-applications-ci) tells what the
workflow does.

## What is in this repository

Each package is a Mix project of its own, with its own README and changelog. Each released package
has its own version and tags.

### For the developer of an application

| Part | What it is | Released as |
| --- | --- | --- |
| [`packages/ehosctl`](packages/ehosctl/README.md) | The command-line tool. It creates, checks, deploys and calls applications, and installs EHOS on a server. | `vX.Y.Z`, installed with mise |
| [`packages/ehos_app`](packages/ehos_app/README.md) | The application template: an [Igniter](https://hexdocs.pm/igniter/readme.html) installer that makes a Phoenix project into an EHOS application. | `ehos_app-vX.Y.Z` |
| [`packages/ehos_design`](packages/ehos_design/README.md) | The EmpoweredHouse design system: tokens, fonts, Tailwind and daisyUI styles, and LiveView components. | `ehos_design-vX.Y.Z` |
| [`packages/ehos_bus`](packages/ehos_bus/README.md) | The adapter through which an application publishes events to other applications, and takes theirs. | `ehos_bus-vX.Y.Z` |
| [`plugins/ehos-core`](plugins/ehos-core/skills), [`plugins/ehos-app`](plugins/ehos-app/skills) | The Claude Code plugins that each generated application enables: plan, review and ship a change. | `ehos-core-vX.Y.Z`, `ehos-app-vX.Y.Z` |

### For EHOS and this repository

| Part | What it is | Released as |
| --- | --- | --- |
| [`packages/ehos_platform`](packages/ehos_platform/README.md) | The code that makes the server of an installation with OpenTofu, and installs EHOS on it. | `ehos_platform-vX.Y.Z` |
| [`packages/ehos_tunnel`](packages/ehos_tunnel/README.md) | The wire of the data tunnel, through which a person opens a session on the database of an application. | `ehos_tunnel-vX.Y.Z` |
| [`packages/ehos_diagrams`](packages/ehos_diagrams/README.md) | The generator of the diagrams in the documentation of EHOS. | `ehos_diagrams-vX.Y.Z` |
| [`packages/ehos_release`](packages/ehos_release/README.md) | The release of a component through one pull request, and its reusable workflows. | `ehos_release-vX.Y.Z` |
| [`plugins/ehos-dev`](plugins/ehos-dev/skills) | The Claude Code plugin of the maintainers of EHOS's repositories. | `ehos-dev-vX.Y.Z` |
| [`packages/review`](packages/review/README.md) | The review gate for the pull requests of this repository. | Not released |
| [`packages/bench`](packages/bench/README.md) | The benchmark of the review that each pull request gets. | Not released |
| [`packaging/homebrew`](packaging/homebrew/ehosctl.rb) | The draft Homebrew formula of `ehosctl`. | Not yet in a tap |

## Develop ehos-tools

You need the tools in [`.tool-versions`](.tool-versions) (run `mise install`) and Docker. Each
package has a gate, which CI runs for each package that a pull request changes:

```sh
cd packages/ehosctl
mix check
```

[CONTRIBUTING.md](CONTRIBUTING.md) tells how code, tests, commits, pull requests and releases must
look, and how to send a pull request from outside the team. Coding agents start at
[AGENTS.md](AGENTS.md). You do not need Claude Code to contribute.

## Community and support

- Ask a question in [GitHub Discussions](https://github.com/EmpoweredHouse/ehos-tools/discussions).
- Report a bug or ask for a feature in a [new issue](https://github.com/EmpoweredHouse/ehos-tools/issues/new/choose).
- Report a vulnerability privately, as [SECURITY.md](SECURITY.md) says. Do not open a public issue
  for it.
- Each person who takes part follows the [code of conduct](CODE_OF_CONDUCT.md).

[SUPPORT.md](SUPPORT.md) tells which place to use for each question.

## License

ehos-tools is licensed under the [Apache License 2.0](LICENSE). Two parts keep their own terms:

- The fonts in `packages/ehos_design` are under the SIL Open Font License 1.1. Their licenses are
  beside them.
- The `elixir-anti-patterns-review` skills keep their Apache-2.0 license and the notices of the
  Elixir Team, as [NOTICE](NOTICE) says.

An application that `ehosctl init` generates gets its own `LICENSE`, Apache-2.0. The application
owns that file and can change it.
