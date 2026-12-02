---
status: accepted
date: 2026-11-30
decision-makers: [Emil Wojtaszek]
consulted: []
---

# T-41 · Renovate moves every third-party pin of ehos-tools but Mix, whose manager waits until `main` requires an approving review

## Context and problem statement

[eh-os D-165](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0165-each-ehos-repository-keeps-its-dependencies-current-with-renovate-run-under-a-github-app-of-its-own-a-weekly-scan-checks-what-installations-run-and-a-generated-application-uses-dependabot.md)
(accepted 30 November 2026) decides that each EHOS repository keeps its dependencies current with
Renovate, under a GitHub App of its own, through a shared preset in
[EmpoweredHouse/.github](https://github.com/EmpoweredHouse/.github/tree/main/renovate). Its phase 3 is
ehos-tools: Mix, `.tool-versions`, npm, ehos_contract's tags, and a regex manager that moves
`Ehosctl.Template`'s pins and the root `.tool-versions` in one pull request. The record says that
ehos-tools records what it does about it in a `T-xx` of its own.

Until now, Renovate here read acme-dns's image alone
([T-24](0024-acme-dns-s-image-is-kept-current-by-renovate-run-in-a-workflow-of-ehos-tools-under-a-github-app-of-its-own.md)).
Every other pin moved only when a person looked: the actions of most workflows (two of them by tag,
not commit), the Erlang and Elixir a new project is generated under, `ehosctl`'s own build
toolchain, changie, Playwright, each package's `mix.lock`, and the commits that
`packages/ehosctl/priv/pins.json` and `packages/ehos_app/priv/pins.json` pin by a tag.

Renovate's Mix manager runs `mix` on the repository and on the new release of a dependency, in the
job that holds the App's write token. D-165 turns it on in a repository only when one of two
conditions holds there ("More information"):

- (a) `mix` runs in a job that does not hold the write token, and a later job that holds it only
  commits the result;
- (b) a workflow on a branch the write token can push gets no secret, and cannot start a workflow on
  `main` that gives it a token;

and in both cases the preset delays a security fix (`vulnerabilityAlerts.minimumReleaseAge`).

## Decision drivers

- Every pin moves by a pull request that runs CI, and a person merges it (D-165).
- Upstream code runs next to the write token only where it cannot reach the keys on `main`.
- A pull request Renovate opens passes the `changelog` and `review section` checks, or says what
  the person who merges it must add.
- The template's toolchain moves in one pull request, since `Ehosctl.TemplateTest` holds the root
  `.tool-versions` equal to `Ehosctl.Template`.

## Considered options

1. Every manager but Mix now, and Mix once `main` requires an approving review
2. Every manager, Mix included, under condition (b)
3. Every manager but Mix now, and Mix once `renovate.yml` runs `mix` in a job without the token
   (condition (a))

## Decision outcome

Chosen option: **"Every manager but Mix now, and Mix once `main` requires an approving review"**,
because condition (b) holds by its letter, but the token can still reach `main` by another path,
which a required review closes.

What was checked on 30 November 2026:

- **(a) does not hold.** `renovate.yml` has one job: it mints the App's token and runs Renovate,
  which would run `mix`, in the same job.
- **(b) holds.** No repository or organisation secret exists. The environments `renovate` and
  `release-app` admit the branch `main` alone, and `release` admits release tags alone
  (`v*`, `ehos_app-v*` and the other packages'). The ruleset "Only admins create release tags" lets
  only administrators and the release App create those tags, so the Renovate App cannot make one.
  The workflows on `main` that a `workflow_dispatch` can start (`acme-dns.yml`,
  `acme-dns-scan.yml`, `acme-dns-node.yml`, `ci.yml`, `release-package.yml`,
  `release-pull-request.yml`, `renovate.yml`) keep each token in the job that uses it and hand
  none to the run that started them; `release-package.yml`'s `publish` job runs on a tag's push
  alone. No workflow listens to `workflow_run` or `repository_dispatch`.
- **The path (b) does not cover.** The App may write contents and pull requests, and `main`
  requires status checks but no approving review. Code that `mix` runs could take the token, push
  a workflow to a branch, open a pull request and merge it once its checks pass, within the token's
  hour. That workflow then runs on `main` and reads the keys of `renovate` and `release-app`.

`.github/renovate.json5` therefore reads:

- **asdf**: `packages/ehosctl/.tool-versions`, ehosctl's build toolchain, in one pull request whose
  text asks for a check of Burrito's ERTS CDN.
- **npm**: the browser test's Playwright. `config:recommended` ignores every `test/` directory, so
  `ignorePaths` keeps `node_modules` alone.
- **github-actions**: every workflow.
- **Regex managers**: Erlang and Elixir in the root `.tool-versions`, in `Ehosctl.Template` and in
  the table of `packages/ehosctl/docs/commands/init.md`, grouped as "template toolchain"; the
  archives `phx_new` and `igniter_new`, in `Ehosctl.Template` and that table; the `ehos_app` that
  `packages/ehosctl/priv/pins.json` pins; the ehos_contract that `packages/ehos_app/priv/pins.json`
  pins; changie in `packages/ehos_release/.tool-versions` and `mise.toml`. A pin of a tag with a prefix
  (`ehos_app-v0.41.0`, `v0.18.0`) holds the whole tag as its value, because Renovate looks the
  commit up by the value, and writes the version back without the prefix
  (`autoReplaceStringTemplate`).
- Erlang's versions have up to four parts (`28.5.0.7`), and Elixir's carry their OTP
  (`1.20.4-otp-28`): package rules give both a versioning that keeps them so.

Two kinds of update wait on the Dependency Dashboard until a person asks for their pull request
(`dependencyDashboardApproval`):

- ehos_contract: a new release is a change to the installer, whose tests name the pinned commit
  and the notice of the move, and `ehos_bus` pins it too.
- A new commit for a full version's tag (`v4.3.0`) that a third-party action already had: the tag
  was moved or the release replaced. The 3-day delay reads a date the tag's author sets, so it
  does not guard this. A major tag (`v8`) moves with each release, and its new commit is proposed
  as usual.

The pins of ehos-tools' own releases (the `ehos_design`, `ehos_bus` and plugin pins of
`ehos_app`'s `priv/pins.json`, `.claude/settings.json`'s plugins) are not read: they move with
those releases.

The App also writes commit statuses. With a `minimumReleaseAge`, Renovate sets a status on each
branch it creates, `renovate/stability-days`, and stops the whole run when it cannot. Before the App
had the permission, every run stopped after its first branch, with no pull request. The token that
`renovate.yml` mints asks for it, and for the Dependabot alerts that the App may read.

A pull request says no `No changelog:`. The `changelog` check fails only when the update changes
a path a package's user gets, and then the header asks for a fragment of each package the check
names. acme-dns's image keeps T-24's `No changelog:`, now in its group's rule.

None of these managers runs code of the dependency it moves, so the preset needs no change: the
delay of a security fix that D-165 asks for comes with the Mix manager.

### Consequences

- Good, because every third-party pin of ehos-tools but the Hex packages has a pull request when
  it can move, and the Dependency Dashboard lists the rest.
- Good, because the template's Erlang and Elixir move in one pull request in the three files that
  `Ehosctl.TemplateTest` holds equal.
- Good, because no upstream code runs next to the App's token.
- Bad, because the App may write commit statuses, which D-165 does not list: a leaked key can show
  a commit of ehos-tools as passing a check, and read the open Dependabot alerts. Mitigation: `main`
  requires its 3 checks from GitHub Actions alone (app 15368), so such a status can mislead a
  reader, not the merge; and the same key already writes the repository's contents.
- Bad, because each package's `mix.lock` still moves only by hand, and a Hex advisory is seen only
  through GitHub's alerts once D-165's dependency submission runs. Mitigation: `mix check` runs
  `deps.audit` and `hex.audit` on each CI run.
- Bad, because a pull request that moves `ehosctl`'s `ehos_app` fails `Ehosctl.TemplateTest` until
  `@ehos_contract_version` and the rows of init's page follow it: its text asks the person to do
  so.
- Bad, because the 3-day delay reads a release's date from its source: for a tag, the commit's or
  the tagger's, which whoever pushed it sets. A new tag dated in the past is proposed at once.
  Mitigation: actions are pinned by commit; a moved tag waits for a person on the Dashboard; and
  whoever merges an update of an action that runs next to a key (`create-github-app-token`,
  `renovatebot/github-action`, those in `ehos-release.yml`) checks the release's date on GitHub.
- Bad, because each pull request carries upstream release notes, which an agent may read before it
  merges. The rule for such text is [eh-os #1395](https://github.com/EmpoweredHouse/eh-os/issues/1395)'s,
  as D-165 says.
- Bad, because a major OTP opens a pull request of its own, which moves Erlang alone: Elixir's
  versioning keeps its OTP, and a person moves it.
- Neutral: Renovate's PR limits (2 an hour, 10 open) spread the first run's pull requests over
  several weekly runs.

### Confirmation

- `npx -y --package renovate@44.264.1 -- renovate-config-validator --strict .github/renovate.json5`
  passes, and `enabledManagers` has no `mix`.
- The `Renovate` workflow's run on `main` succeeds, and the Dependency Dashboard lists updates for
  the actions, the template toolchain and Playwright.
- A pull request of the "template toolchain" group changes the root `.tool-versions`,
  `packages/ehosctl/lib/ehosctl/template.ex` and `packages/ehosctl/docs/commands/init.md`
  together, and `Ehosctl.TemplateTest` passes on it.

## Pros and cons of the options

### Every manager but Mix now, and Mix once `main` requires an approving review

- Good, because no upstream code runs next to a token that can reach `main`.
- Good, because the preset needs no change now.
- Bad, because the lock files keep waiting for a person.

### Every manager, Mix included, under condition (b)

- Good, because the lock files move from the first run.
- Bad, because code of a new release could merge a workflow to `main` and read every key there.
- Bad, because the preset's delay of a security fix is forced over every package rule and holds
  only at the top level, so it would delay every ecosystem's fixes, not Mix's alone.

### Mix under condition (a)

- Good, because `mix` would never run next to a write token.
- Bad, because Renovate's action runs lookup, `mix` and the push in one process: a job that only
  commits would mean a second tool or a job of our own that applies a patch Renovate wrote, which
  "Compose, don't copy" (`AGENTS.md`) argues against.

## More information

No issue: phase 3 of eh-os D-165. Related: [T-24](0024-acme-dns-s-image-is-kept-current-by-renovate-run-in-a-workflow-of-ehos-tools-under-a-github-app-of-its-own.md)
and [eh-os #1393](https://github.com/EmpoweredHouse/eh-os/issues/1393), which decides how `main` is
protected.

Read in Renovate 44.264.1's source: `vulnerabilityAlerts` is accepted only at the top level of a
configuration and is forced over every package rule. A git dependency with `ref:` and no `tag:`,
as `ehos_bus` pins ehos_contract, is a digest with no value, which `github-tags` would move to the
default branch's head, so the Mix manager needs a rule that leaves it to a person.

Revisit this record when `main` requires an approving review that the Renovate App cannot give or
bypass: then the Mix manager goes on, with the preset's delay of a security fix.
