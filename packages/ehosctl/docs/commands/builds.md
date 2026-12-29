# Builds

A build lets EHOS know each version of an application before anyone deploys it. The pipeline of
the application registers the image, by its digest, with the bundle written beside it and the
commit that it came from. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page, and
[`docs/builds-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/builds-api.md) of
eh-os describes the API that these commands use.

```sh
mix ehos_contract.bundle --output-dir bundle
ehosctl builds register bundle --image ghcr.io/example/ledger@sha256:<digest>
ehosctl builds list ledger --ref refs/heads/main
ehosctl builds openapi invoice-pdf <build>
ehosctl deploy ledger --env try-42 --build latest --ref refs/heads/main
```

## Register a build

`ehosctl builds register <dir> --image <image>` reads the bundle in `<dir>`. It checks each file
against the size and SHA-256 that `bundle.json` gives, and reads no file that `bundle.json` does
not name. Then it sends the files with the image, as a build of the application that the
application manifest names. If the bundle changed after it was written, `ehosctl` sends nothing.

The command needs the credential of a pipeline, or `ehos.application.deploy` on the application.

If the bundle holds the OpenAPI file of a utility service, `register` sends it too, as it is.

If the same run attempt registers the same bundle again, EHOS gives back the build that it
registered before. EHOS refuses another bundle from the same run attempt. EHOS takes at most 60
registrations of an application in a minute, and says when to try again.

### The assistant document and the export document

The bundle of an application can hold two more documents. `register` sends each of them after the
graph documents, if the EHOS of the installation reads the version of the bundle that added it:

| Document | What it says | Added in |
| --- | --- | --- |
| The assistant document, `ehos.assistant.json` | What the application opens to an AI assistant | `ehos.bundle/v3` |
| The export document, `ei_export.json` | Which data of the application a recipient outside the installation can read | `ehos.bundle/v4` |

If EHOS does not read that version yet, `register` leaves the document out and writes a warning,
also when EHOS then refuses the build. Under `--json`, the warning is in `warnings`, beside the
build or in the error. If EHOS reads neither version, both documents stay
out, each with its warning. An upgrade of EHOS adds nothing to a build that EHOS already keeps.
After the upgrade, register the bundle again. In a job, that needs a new run attempt.

An EHOS that does not read a version refuses its index. So `register` then sends an index of the
earliest version that names every other file of the bundle, with the same size and SHA-256. The
build that EHOS keeps has the digest of that index, not of the `bundle.json` in the directory. A
bundle of such a version that names neither document goes the same way, with no warning.

For a bundle of `ehos.bundle/v3` or `v4`, `register` asks EHOS whether it reads that version before
it sends anything. If EHOS gives no clear answer, for example because it is unavailable, `register`
sends nothing and fails, so that a build never loses a document by chance. Run the command again.

EHOS checks what the two documents say. If it refuses the assistant document, it refuses the
build. If it refuses the export document, it keeps the build, and you can deploy it. But a recipient
outside the installation then reads no rows from an environment that runs the build.

When EHOS refused the export document, `register` writes a warning with the reasons of EHOS, and
exits with 0. Correct what the reasons name, then register a new build. Under `--json`, the field
`ei_export` of the build has a `state` and `reasons`:

| `state` | What it means |
| --- | --- |
| `exported` | The build has an export document, and EHOS took it. |
| `paused` | EHOS refused the export document. `reasons` says why. |
| `none` | The build has no export document. |

An older EHOS gives no `ei_export`.

### What a GitHub Actions job states

In a GitHub Actions job, EHOS takes the repository, the ref, the commit and the run from the token
of the job. `register` also states what it reads of the checkout and of the event:

- the first line of the commit, its author and its time;
- the number, the head and the title of a pull request;
- up to 100 commits before it, along first parents, each with its first line.

On a pull request, the commit is the head of the pull request, not the test merge of GitHub.

`register` removes control characters, and the marks that set the direction of text, from a title or
a name. It cuts each to 256 characters. It leaves out a commit time that is later than the clock of
the runner. It also leaves out what it cannot read, for example from a shallow checkout. The details
of a commit never make a pipeline fail.

Give the checkout that history: `fetch-depth: 101` on a push, and `fetch-depth: 102` on a pull
request. The test merge of a pull request is one more commit.

### Register a build outside a job

Outside a GitHub Actions job, `register` states nothing, because the checkout of a person has no
tie to the image. You can deploy such a build only by its id.

## List the builds of an application

`ehosctl builds list <app>` lists the builds, newest first, with the ref, the commit and the title
of each. It shows 50 builds unless you give `--limit`, up to 200.

`--ref` shows only the builds of one full ref, as GitHub names it, such as `refs/heads/main`. A
build that a person registered has no such ref. For it, the list shows the ref that the person
stated, marked `(stated)`.

The command needs `ehos.application.deploy`, `ehos.application.register` or `ehos.release.approve`
in the application.

## Download the OpenAPI file of a utility service

`ehosctl builds openapi <service> <build>` downloads the OpenAPI file that the build of a utility
service holds, as it came. It writes the file into the current directory, with the name that EHOS
gives it, such as `invoice-pdf-openapi.yaml`. `--output <file>` gives another name. The command
writes over no file: if the file exists, it writes nothing, and exits with 2.

The command needs what `list` needs. If the build holds no OpenAPI file, EHOS says so, and the
command exits with 1.

## Deploy a build

`ehosctl deploy <app> --env <env> --build <build>` deploys a build by its id, by a commit, or as
`latest` of a full ref. EHOS finds a commit and `latest` only among the builds that a pipeline
registered. If builds of more than one repository match, give `--repository owner/name`.
[Deploying](deploy.md) tells more.

For an application that you build outside CI, use
`ehosctl deploy APPLICATION --env ENVIRONMENT --image IMAGE --bundle DIR`. It sends the
application manifest, the graph documents, the assistant document and the export document of a
bundle, in place of `--manifest` and `--graph`.

## Next steps

- [Deploying](deploy.md): deploy a build and wait until it is active.
- [Checking an application](verify.md): write the bundle with the checks of CI.

## Background

- [eh-os D-146](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0146-a-build-is-a-record-of-its-own-registered-by-ci-with-the-commit-it-came-from-a-deployment-names-a-build-and-a-promotion-s-review-links-to-what-changed.md):
  a build is a record of its own.
- [ehos-tools T-19](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0019-ehosctl-builds-register-states-what-a-github-actions-job-s-checkout-and-event-say-of-its-commit-and-elsewhere-nothing.md):
  what `builds register` states in a GitHub Actions job.
