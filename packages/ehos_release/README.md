# ehos_release

`ehos_release` releases a component of eh-os, ehos-tools or ehos_contract through one pull
request. A component is a part of a repository that has its own version, tags and changelog, such
as `ehosctl` or `ehos_design`. A shared workflow in ehos-tools runs this package. The workflow
collects the changelog fragments, computes the version, checks the pins into the three
repositories, and opens the release pull request. After an administrator merges that pull request,
the workflow checks the merge again and tags it.

This page is for a maintainer of one of the three repositories.

## How a release goes

A repository calls the release in three stages. Each stage is a reusable workflow of ehos-tools:
`.github/workflows/ehos-release-open.yml`, `ehos-release-merged.yml` and `ehos-release-tag.yml`. The repository runs its own costly checks, such as its tests, between the second stage and
the third.

1. **Open.** A maintainer starts the release of one component on `main`. A job with no key runs
   this package. The package reads the changie fragments, computes the version and writes the
   changelog and the version files. A second job checks that change with `git` and `jq`. Then it
   opens the pull request `release/<component>-X.Y.Z` with the token of the release App of the
   repository.
2. **Merged.** An administrator merges the pull request. On the push of the merge, the workflow
   finds the release pull request of the commit. This package checks the merge commit again: who
   merged it, what it changed, the fragments that are left, the pins and the workflows.
3. **Tag.** The repository gives the workflow the result of its own checks. If all checks passed,
   a job checks the pull request again through the GitHub API. Then it tags the merge commit with
   the token of the App. If a check failed, the workflow opens an issue that says why. It does not
   tag the commit.

The release adds no commit after the merge. `main` keeps the version of the last release, and the
next release raises it.

## Take the current main into a release pull request

Only the release App can push to the branch of a release pull request. So GitHub does not offer
**Update branch**, and the pull request keeps the `main` that the release started from. A run of
its checks again tests the same merge. If the release needs a later change of `main` to pass,
refresh it:

1. Start the release workflow on `main` with the action `refresh` and the component.
2. The workflow finds the open release pull request of the component. It computes the release again
   on the current `main`, at the version of the branch.
3. The workflow checks the change as it does for a new release. Then it force-pushes the branch as
   the App.

The checks of the pull request then test the current `main`. If the branch protection of `main`
dismisses stale approvals, GitHub dismisses the approvals of the earlier head.

If the new description differs, the workflow writes it into the pull request and adds a comment
about it. For example, the description differs when `main` has new fragments of the component,
when the date of the notes moved, or when an issue that a fragment names changed its state. If new fragments
need a higher version than the branch has, the refresh fails. Close the pull request, delete its
branch, and open the release again.

## How the version is chosen

The kinds of the fragments give the lowest version that the release can take. The `auto` field of
each kind in `.changie.yaml` says which part of the version it raises. The release also refuses a
version that is not above the highest tag of the component. To release a higher version, give it
when you start the release.

## What a pin is

A pin is a reference from one repository to a commit or a tag of another. The three repositories
keep pins in these places:

- the git dependencies in a `mix.lock`;
- the `uses:` lines of the GitHub workflows;
- the marketplace `ref` in `.claude/settings.json`;
- a JSON file that a package reads, which maps a name to a repository, a path and a ref.

Between two releases, a pin can name any commit on the main branch of the repository that it pins.
A release accepts a pin only when a protected release tag names it. A release tag is protected
when an active tag ruleset of its repository refuses an update and a deletion of it. That ruleset
includes the pattern `<prefix>*` of the component, excludes none of its tags, and its bypass list
is empty.

## Check the pins of a pull request

The workflow `.github/workflows/ehos-pins.yml` runs the check on a pull request. To run the same
check on your computer, run it in this package, with the checkout of the repository and the commit
of the base:

```sh
mix ehos_release.pins --repo ../../ 0123abc…
```

The check reads `.github/ehos-release.json` in the repository. It compares the pins of the checkout
with the pins of the base. For each pin that the pull request adds or moves, GitHub must show the
commit on the main branch of the pinned repository. If a pin fails, the check prints why and exits
with 1.

The check reads `GH_TOKEN` for GitHub, if it is set. eh-os, ehos-tools and ehos_contract are public,
so the check needs no token to read them. Without a token, GitHub allows 60 requests an hour from
one address.

## Describe the components of a repository

`.github/ehos-release.json` lists the components that the repository releases. `EhosRelease.Config`
gives the fields, with an example. `.changie.yaml` must have the changie projects that each
component names in `changie_projects`, and the changelogs of the two files must agree. `EhosRelease.ChangieConfig` gives the
keys of `.changie.yaml` that a release accepts.

A component gives all its changie projects one version, unless it names a `tag_project`: then each
project keeps its own version, and the tag follows that project's ([set it up](docs/set-up-a-repository.md#a-component-of-several-packages-each-at-its-own-version)).

## Next steps

- [Set up a repository to release with ehos_release](docs/set-up-a-repository.md): the GitHub App,
  its environment, the rulesets and the files.
- [CHANGELOG.md](CHANGELOG.md): what changed, version by version.

## Background

- [eh-os D-205](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0205-a-release-is-one-pull-request-a-workflow-opens-from-changelog-fragments-and-tags-on-its-merge-main-keeps-the-last-released-version-and-a-component-pins-another-by-a-commit.md): a release is one pull request.
- [T-34](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0034-d-205-s-release-workflow-is-ehos-release-a-package-and-a-reusable-workflow-tagged-ehos-release-v-that-a-repository-calls-around-its-own-costly-checks.md): how the workflow and this package are built.
- [T-50](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0050-a-release-pull-request-takes-the-current-main-through-the-action-refresh-which-computes-it-again-and-force-pushes-its-branch-as-the-app.md): why a release pull request takes the current `main` through the action `refresh`.
