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

- [eh-os](https://github.com/EmpoweredHouse/eh-os) is the platform. It deploys, secures, records
  and connects the applications of a company. The repository is private for now.
- [ehos-tools](https://github.com/EmpoweredHouse/ehos-tools), this repository, holds the tools to
  build on EHOS: `ehosctl`, the application template `ehos_app` and the design system `ehos_design`.
- [ehos_contract](https://github.com/EmpoweredHouse/ehos_contract) is the contract language and
  its engine. It also holds `ehos_contract_auth`, which verifies the credentials that EHOS issues.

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

## Build with an AI agent

To get help from [Claude Code](https://code.claude.com/docs) before and after `ehosctl init`,
install the `ehos-app` plugin:

```sh
claude plugin marketplace add EmpoweredHouse/ehos-tools
claude plugin install ehos-app@ehos-tools
```

If Claude Code already has the marketplace `ehos-tools`, because you trusted eh-os, ehos-tools or
ehos_contract in it, run only the second command.

The agent then knows the order of the golden path, and the page of each step and each `ehosctl`
command. It reads `ehosctl <command> --help` before it runs a command. In a generated application,
the project's own settings use the version of the plugin that the template pins. `init` prints how
to install it.

## Next steps

- [The golden path](docs/golden-path.md): deploy the application to EHOS and use it, step by step.
- [Deploy your first application from the console](docs/deploy-from-the-console.md): the same, in the
  browser, once CI of the application passes.
- [Try an application on a local EHOS](docs/local-ehos.md): sign in to the application on your own
  computer.
- [What a generated application gets](packages/ehos_app/README.md#what-a-generated-application-gets):
  the files of the project, and what each one does.
- [The commands of `ehosctl`](packages/ehosctl/docs/commands.md): what each command does.
- [How ehos-tools works](docs/how-it-works.md): how `init` builds a project, and why.

## What is in this repository

Each package has its own README and its own changelog. A developer of an application uses these:

- [`ehosctl`](packages/ehosctl/README.md): the command-line tool. It creates, checks, deploys and
  calls applications, and installs EHOS on a server.
- [`ehos_app`](packages/ehos_app/README.md): the application template. It is an
  [Igniter](https://hexdocs.pm/igniter/readme.html) installer that makes a Phoenix project into an
  EHOS application.
- [`ehos_design`](packages/ehos_design/README.md): the design system. It gives tokens, fonts,
  Tailwind and daisyUI styles, and LiveView components.
- [`ehos_bus`](packages/ehos_bus/README.md): the adapter through which an application publishes
  events to other applications, and takes theirs.
- [`ehos-core`](plugins/ehos-core/skills) and [`ehos-app`](plugins/ehos-app/skills): the Claude
  Code plugins that each generated application enables, to plan, review and ship a change.

The other packages serve EHOS itself and this repository, such as the installer of EHOS on a
server and the release workflow. [CONTRIBUTING.md, "Where things are"](CONTRIBUTING.md#where-things-are)
lists each of them.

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

## The generated project's CI

The CI of a generated application reads `ehos_contract` and `ehos_design` from public
repositories, and installs `ehosctl` from the public releases of ehos-tools. It uses only the token
that GitHub gives each job. A new repository needs no secret before its first run. If the CI of an
older application asks for the secrets `EHOS_CI_APP_ID` and `EHOS_CI_APP_PRIVATE_KEY`, take a later
`ehos_app`, as [its README](packages/ehos_app/README.md#on-an-existing-project-and-running-it-again)
says. [The application's CI](packages/ehos_app/README.md#the-applications-ci) tells what the
workflow does.

## License

ehos-tools is licensed under the [Apache License 2.0](LICENSE). Two parts keep their own terms:

- The fonts in `packages/ehos_design` are under the SIL Open Font License 1.1. Their licenses are
  beside them.
- The `elixir-anti-patterns-review` skills keep their Apache-2.0 license and the notices of the
  Elixir Team, as [NOTICE](NOTICE) says.

An application that `ehosctl init` generates gets its own `LICENSE`, Apache-2.0. The application
owns that file and can change it.
