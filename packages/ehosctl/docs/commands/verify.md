# Checking an application

`ehosctl verify` checks the application in the current directory as its CI does, before you push
or deploy. In the directory of a utility service, it checks `ehos.yaml` and writes the bundle. If
an installation is chosen, EHOS then checks the `ehos.yaml` and the application manifest.
`ehosctl verify` submits nothing. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

```sh
cd shop
ehosctl verify
ehosctl verify --no-test
ehosctl verify --json
```

## Before you start

- Run `verify` in the directory that holds `mix.exs`, `ehos.yaml` and `.tool-versions` of the
  application, each a regular file. For a utility service, run it in the directory that holds
  `ehos.yaml` and no `mix.exs` ([Check a utility service](#check-a-utility-service)). In another
  directory, `verify` exits with 2.
- `verify` runs the code of the project, as `mix test` does. Run it only in a checkout that you
  trust.
- The first gate needs the network, and access to the git dependencies of the application.

## What `verify` runs

`verify` runs the gates that the CI of the application template runs, in the same order. It stops
at the first gate that fails, and exits with 1.

1. `mix deps.get --only test --check-locked`. It fails if `mix.lock` is behind `mix.exs`, and
   fetches what is missing, as CI does.
2. `mix hex.audit`. It fails if a package in `mix.lock` is retired or has a security advisory.
   `mix deps.get` only prints these. `verify` refuses a Hex before 2.6.0, as `mix precommit` of
   `ehos_app` after 0.24.0 does. Before 2.6, an audit passed when it could not fetch the registry,
   and did not check the packages. Before 2.5, an audit checked only retirements. To acknowledge an
   advisory, add it under `hex: [ignore_advisories: [...]]` in `mix.exs`. The audit needs the
   network. `HEX_OFFLINE=1` audits against the cache of Hex.
3. `mix format --check-formatted`.
4. `mix compile --warnings-as-errors`.
5. `mix credo`, if Credo is among the packages in `mix.lock`. `verify` gives it no flags of its own:
   the `.credo.exs` of the application decides what it checks. Without Credo, `verify` says that it
   skipped the lint, and still passes. Give Credo `only: [:dev, :test]`, because the gates fetch
   only the dependencies of the test environment. `mix help credo` runs first. It fails if Credo is
   in the lock but is not a task there. For example, Credo is only for `:dev`, or `mix.exs` no
   longer has it and the lock still does.
6. `mix test`. `--no-test` skips it, for a check without a database.
7. `mix ehos_contract.check`.
8. `mix ehos_contract.schema --check`, if the application keeps an `ehos_contract.lock`. It
   checks that each event still reads the rows that the lock records.
9. `mix ehos_contract.bundle`, into `_build/ehos.bundle/`, outside the source tree, if the
   `ehos_contract` of the application has it. The bundle holds the application manifest and the
   graph documents with their `bundle.json`. `ehosctl builds register` and `ehosctl deploy --bundle`
   read it ([Builds](builds.md)). `verify` empties the directory first, and then reads the bundle
   back as those commands do. With an older `ehos_contract`, `verify` runs
   `mix ehos_contract.manifest` into `_build/ehos.manifest.json` instead.

The gates run with the `.tool-versions` of the application, through `mise exec`, with
`MIX_ENV=test`, as in CI.

### What `verify` checks of the bundle

The bundle can also hold an assistant document and an export document
([Builds](builds.md#the-assistant-document-and-the-export-document)). `verify` checks the form of
each file of the bundle, and fails if EHOS would refuse it:

- `bundle.json` is of a version that can name the file, and gives it the path of that version, such
  as `ei_export.json`.
- The file is a regular file of 1 byte to 1 MiB, with the size and SHA-256 that `bundle.json` gives.
- The file is UTF-8, unless it is an OpenAPI file.

Only EHOS checks what the assistant document and the export document say. It does so when it gets
the build or the deployment, so `verify` can pass with a document that EHOS then refuses.

## What `verify` prints

`verify` prints the progress on stderr. Each gate starts with a line such as
`==> Gate 3 of 7: mix format --check-formatted`. What Mix prints for the gate follows that line,
indented, and a line gives the time of the gate when it passes.

When every gate passes, and EHOS accepts both files or is not asked, stdout holds the result:

- An outcome: `✓` when EHOS accepts both files, `!` when EHOS did not check them.
- A table with the result and the time of each gate. A gate that `--no-test` or the lack of Credo
  skips has the result `skipped`.
- What EHOS said, as labelled values, and the place of the bundle.
- The next commands, under `Next:`.

When a gate fails, `verify` prints the table on stderr, and then the error. The gates after the
failed gate have the result `not run`. If EHOS refuses a file or does not answer after every gate
passed, `verify` prints only the error, on stderr.

With `--json`, stdout holds one JSON document. It gives each gate with its result, its exit
status and its time in milliseconds, the bundle, and what EHOS said. When a gate fails, or the
directory of the bundle cannot be emptied, the error object on stderr holds the gates. Under
`--json`, `verify` prints no warning, and the progress stays on stderr.

## What EHOS checks

If an installation is chosen, EHOS checks the `ehos.yaml` and the application manifest
([`docs/ehos-yaml.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/ehos-yaml.md) of
eh-os, "Checking a file"). `verify` prints each error that EHOS finds, with its path and line.
`verify` chooses the installation as each governed command does, the link of the project included
([How a command chooses the installation](installations.md#how-a-command-chooses-the-installation)).

If no installation is chosen, `verify` says that EHOS did not check, and still passes. CI has no
sign-in. In a GitHub Actions job, EHOS does not check either, because the credential of the job can
only deploy. There, `ehosctl deploy --preview` checks the application manifest, and with `--bundle` also the
assistant document. It does not check the export document.

## Check a utility service

A utility service is a program with no contract, in any language, that the applications of an
environment share. Its repository holds `ehos.yaml` with `kind: service`, and no Elixir project.

```sh
cd invoice-pdf
ehosctl verify
```

In such a directory, `verify` runs no gate, because the language of the service is the choice of
its author. It does not start the image either. `verify` does these steps:

1. It reads `ehos.yaml` and checks it against the schema of its version, `ehos.yaml/v8` or
   `ehos.yaml/v9`, as EHOS reads a file. The check works without the network: `ehosctl` holds a
   copy of each schema of EHOS. For a utility service, the two versions take the same keys. A file
   in `ehos.yaml/v8` also works with an earlier EHOS.
2. It refuses each key that a utility service cannot give, with the reason of EHOS. For example,
   `needs.database` gets "is not for a utility service, which keeps no data of its own: remove
   it". Then `verify` writes no bundle, and exits with 2.
3. It writes the bundle into `_build/ehos.bundle/`: `bundle.json` and `ehos.manifest.json`, with no
   graph documents. The manifest holds each key of `ehos.yaml` as the file has it, and `ehos_yaml`
   set to the version of the file. Its `schema` is `ehos.manifest/v9` for a file in `ehos.yaml/v8`,
   and `ehos.manifest/v11` for a file in `ehos.yaml/v9`. It is the manifest that EHOS writes
   from the same file
   ([`docs/manifest.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/manifest.md) of
   eh-os).
4. If the directory holds an OpenAPI file, `openapi.json`, `openapi.yaml` or `openapi.yml`, `verify`
   puts it into the bundle as it is, and the bundle is `ehos.bundle/v2`. The OpenAPI file describes
   the API of the service, for the developers of the applications that call it. Neither `ehosctl`
   nor EHOS reads the file. `verify` refuses two OpenAPI files, an empty one, and one of more than
   1 MiB.

EHOS also checks rules that the schema cannot give, such as two entries of `serves` with one
port. `ehosctl` does not check these rules. If an installation is chosen, EHOS checks the file and
the manifest as for an application. Then `verify` reads the versions of the name in EHOS:

| EHOS says | `verify` |
| --- | --- |
| It has no application with the name | Says that the first registered build makes the name a utility service. |
| It knows the name as a utility service | Says so, and passes. |
| It knows the name as an application | Exits with 1. EHOS refuses a utility service with the name of an application. |
| You cannot read the versions of the name | Says that it cannot tell, and passes. |

If EHOS does not answer, `verify` exits with 5. The message says that EHOS did not check the file,
and that the bundle is written.

## Exit codes

| Code | When |
| --- | --- |
| 0 | Each gate passed, and EHOS accepted both files or did not check. For a utility service, `ehos.yaml` passed the check of `ehosctl` and the bundle is written. |
| 1 | A gate failed, the application manifest was not written or is larger than EHOS takes, or EHOS refused a file. For a utility service, EHOS knows the name as an application. |
| 2 | The directory has no `mix.exs`, `ehos.yaml` or `.tool-versions` as a regular file. For a utility service, `ehosctl` refused `ehos.yaml`. |
| 5 | EHOS did not answer. |
| 4 | The installation that you named is unknown, before a gate runs. Or your sign-in expired, after the gates. |

## Next steps

- [Builds](builds.md): register the bundle that `verify` wrote.
- [Deploying](deploy.md): deploy the application.
