---
name: golden-path
description: Use when a person asks how to start a new application on EHOS, how to deploy or promote one, how to sign in, make an environment or let people in, or how to use ehosctl or the EHOS console, before or after `ehosctl init`. Says what EHOS, the console and ehosctl are, the order of the golden path, and the page that holds each step and each command. Not for writing the application's code or contracts (DEVELOPMENT.md and the ehos-contract skills).
---

# The golden path

This skill is a map. It says where each answer is, and holds none of them: the pages it links are
the source, and they change with each release. Read the page before you answer or run a command.

## What the parts are

- **EHOS** runs a company's applications, and checks that each one still does what the company
  agreed in its contracts. One company's EHOS, on its own server, is an *installation*. The
  [glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
  defines the words of the platform.
- **The console** is the web interface of an installation: people, applications, environments,
  deployments and promotions.
- **`ehosctl`** is the command-line tool. It makes and installs a server, generates an
  application, and does what the console does, with the same authorization.
- **The three repositories:**
  [eh-os](https://github.com/EmpoweredHouse/eh-os), the platform;
  [ehos-tools](https://github.com/EmpoweredHouse/ehos-tools), `ehosctl`, the template
  (`ehos_app`) and the design system;
  [ehos_contract](https://github.com/EmpoweredHouse/ehos_contract), the engine in which an
  application writes its contracts.

## The order

The [golden path](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/golden-path.md)
goes from an empty machine to a deployed application that people use. It gives one command for
each step, what it prints when it works, and what to do when it does not. The list below gives
its steps, numbered as the page numbers them, and the pages of their commands in
[`packages/ehosctl/docs/commands/`](https://github.com/EmpoweredHouse/ehos-tools/tree/main/packages/ehosctl/docs/commands).
[The index of commands](https://github.com/EmpoweredHouse/ehos-tools/blob/main/packages/ehosctl/docs/commands.md)
names the page of every command, also the commands that the list does not name.

0. An installation and an account on it: `server.md`, `install.md`, `server-invite.md`,
   `people.md`.
1. Install `ehosctl`: the
   [README of `ehosctl`](https://github.com/EmpoweredHouse/ehos-tools/blob/main/packages/ehosctl/README.md).
2. Generate the application: `init.md`.
3. Set it up, open it, and run the gates: the generated `DEVELOPMENT.md`. In this step the person
   makes the database, starts the application on their computer, and signs in to it with its
   development sign-in, before `mix precommit` runs the gates.
4. The repository and CI: `github-actions.md`, `builds.md`.
5. Sign in: `login.md`.
6. Have EHOS check the application: `verify.md`.
7. The environment and its database: `env.md`, `env-template.md`, `db.md`.
8. Deploy a candidate and promote it: `apps.md`, `deploy.md`, `promotions.md`.
9. Let people in: `role-bindings.md`.
10. Use it: `call.md`.
11. Later, new versions: `versions.md`, `upgrade.md`.

After the first deployment, the generated `DEVELOPMENT.md` is the guide to the next change.

## Never guess a command

1. Before you run or suggest an `ehosctl` command, read `ehosctl <command> --help` or the page of
   the command.
2. If neither names a command or a flag, say that it does not exist. Do not make one up.
3. If `ehosctl` refuses, read what it prints under `What to do:`, then the page of the command.
4. If the installed `ehosctl` is older than a page, `ehosctl versions` says which version is new.

A step that needs the administrator of the installation says so on its page. Send the command to
the administrator, unless the person is the administrator.
