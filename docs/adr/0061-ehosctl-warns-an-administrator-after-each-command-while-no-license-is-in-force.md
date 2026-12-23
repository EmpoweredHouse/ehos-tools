---
status: accepted
date: 2026-12-23
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1777]
---

# T-61 · `ehosctl` warns an administrator after each command while no license is in force, from the state its notice reads once a day with the cached credential

## In short

An administrator can install EHOS and use it for weeks with no license. The console shows the
fact only on its Home page, and an administrator who works in the terminal does not see it. With
this decision, `ehosctl` shows a warning after each command while no license is in force and the
installation has a license server. The warning gives the command `ehosctl license register` and
the address of the License page in the console. It shows only to a person who can register the
installation. Scripts and CI do not see it. `ehosctl` reads the state once a day and again after a
`license` command, so the warning stops after the registration.

## Context and problem statement

EHOS runs in full without a license, and a license turns on the Enterprise features it names
([installation-api.md](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/installation-api.md),
"The license"). While the chart sets the address of a license server and no license is in force,
the console's Home starts with "No license is in force" for everyone, with a button to
Installation › License for whoever may open it
([console-map.md](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/console-map.md)).
`ehosctl` says nothing: an administrator who installs EHOS with `ehosctl install` and works in the
terminal learns of the state only from `ehosctl license show`.

Only `GET /api/v1/license` gives the state, as `unregistered`, `ce`, `ee` or `ee_lapsed`, with the
license server (`server`, `null` when there is none) and the registration in progress. It needs
`ehos.license.manage` at the whole platform, which only `ehos.administrator` grants, and EHOS
records a refused read as `license.read`. No call that every signed-in person may make gives the
state: `GET /api/v1` gives the version and the interfaces, and `GET /api/v1/installation` needs a
platform capability.

`Ehosctl.Notice` already speaks after a command (eh-os
[D-91](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0091-every-component-releases-the-same-way-and-says-which-interfaces-it-produces-and-accepts.md),
[ehos-tools#97](https://github.com/EmpoweredHouse/ehos-tools/issues/97)): on stderr, at most
once a day, silent in CI, under `--json`, when stderr is not a terminal and when
`EHOSCTL_NO_UPDATE_NOTICE` is set. It asks the installation `GET /api/v1` once a day with the
credential the command left cached, never renewing a sign-in, within 2 seconds, and keeps what it
learned in `notice.json`. This record decides how the license state joins it.
Decided under [#1777](https://github.com/EmpoweredHouse/ehos-tools/issues/1777).

## Decision drivers

- A command's stdout, its `--json` and its exit code do not change, and nothing is said in CI.
- No command waits longer, or fails, because the state cannot be read: offline, signed out, or
  refused.
- The advice is one a person can follow: the command acts on the installation the warning names.
- `ehosctl` says what the console says, in its words, where the console says it.
- A person who may not read the license does not fill the audit record with refused reads.

## Considered options

1. **Who sees it**
   1. The people who may read `GET /api/v1/license`, through the notice, now; later, on the
      maintainer's go, an eh-os issue asks for the state in `GET /api/v1` for everyone.
   2. Everyone, after EHOS reports the state in `GET /api/v1` first.
   3. The people who may read it, for good.
2. **How often**
   1. On every command, from the cache, which the notice refreshes once a day and after every
      `license` command; the other notices keep their once a day.
   2. Once a day, with the other notices.
3. **Where**
   1. After the command's output, in the notice.
   2. Before it, under the line that names the installation.
4. **`ehosctl doctor`**
   1. Unchanged.
   2. A License field, read live with the cached credential, or from the cache.
5. **The text**
   1. The head "No license is in force" with the installation, the command to run, and the address
      of the console's License page.
   2. The command alone.
6. **An installation with no license server**
   1. No warning, as the console gives none.
   2. A warning that says `ehosctl license install FILE`, with a switch of its own to silence it.

## Decision outcome

Chosen: **1.1, 2.1, 3.1, 4.1, 5.1 and 6.1.** The advice, to register, is one only a person who may
read the license can follow, since registering needs the same capability; that person can be told
now, with no change to EHOS. The console already decided when the fact is worth saying, so
`ehosctl` follows it.

The notice keeps, for each installation, beside what it keeps of `GET /api/v1`, a license part
for each sign-in, under the sign-in's `signed_in_at` from `config.json` (`licenses`):

- the state, whether a license server is set, until when a registration waits, and when it was
  read;
- or that the sign-in was refused (`forbidden`).

A sign-in that does not name its `signed_in_at` is never asked. A sign-in's part not read for a
week is forgotten, as an installation is.

It reads `GET /api/v1/license` as a request of its own within the same 2 seconds:

- for each sign-in, once a day and after any `license` command, unless a 403 is kept for it;
- a 403 is kept as `forbidden` for that sign-in, and the notice asks again only after a new
  sign-in, which lasts at most 7 days, not after a `license` command;
- a 403 or a 404 clears the state; a timeout or a missing credential keeps it, except after a
  `license` command, which may have changed it: then it is cleared.

It warns when, and only when, the state is `unregistered`, a license server is set, no
registration waits, in the current sign-in's part, read less than 2 days ago. It says nothing
after `ehosctl logout`, which ended that sign-in. It says nothing either when the state is due to
be read again and the notice cannot write the cache, so cannot read it: after a `license` command,
or once the state is a day old. The warning is printed on every
command from the cache. It does not move `noticed_at`, which keeps the other
notices to once a day, and printing from the cache writes nothing:

```text
! No license is in force on staging.
  Run `ehosctl license register --installation staging` to get its Community license, or open https://ehos.example.com/installation/license.
```

The command is `Config.command/2`'s, with `--installation NAME`, so it reaches the installation
the warning names whichever is current. When the name cannot be pasted, the warning gives the
address alone. The address is the installation's URL with `/installation/license`, where the
console serves the License page. `EHOSCTL_NO_UPDATE_NOTICE` silences the warning, with every
other notice.

### Consequences

- Good, because an administrator who works in the terminal learns that no license is in force on
  the next command, and is told the command that fixes it.
- Good, because nothing changes for a script: stdout, `--json`, the exit code and CI stay as they
  are, and the notice's errors are swallowed as before.
- Good, because the warning stops on the command after a registration: the `license` command
  makes the notice read the state again.
- Bad, because a person who may not read the license sees nothing in the terminal, though the
  console tells them. This holds until eh-os reports the state in `GET /api/v1`; the issue for it
  is filed on the maintainer's go.
- Bad, because such a person leaves one refused `license.read` in the audit record per
  installation and sign-in, and one more the first time they run a `license` command, which EHOS
  also refuses. A sign-in lasts at most 7 days.
- Bad, because `signed_in_at` is the identity provider's time of the sign-in. A new
  `ehosctl login` within a session that the provider keeps is the same sign-in, so a person made
  an administrator meanwhile is warned only after that session ends.
- Bad, because after `ehosctl license … --json`, which is silent, the next command may show the
  old state until the daily read.
- Bad, because an older `ehosctl` that rewrites `notice.json` drops the license part. The next
  newer run asks again; the file's `version` stays 1.
- Bad, because the first warning after `ehosctl install` comes only after `ehosctl login` and a
  governed command: no installation reaches the notice after a platform command or `login`, and
  no credential is cached before the sign-in.
- Neutral: an installation with no license server, and an EHOS that does not report one, get no
  warning, as in the console. Enterprise's end and `ee_lapsed` stay with the console's own notice.

### Confirmation

`Ehosctl.NoticeTest` runs each case through the CLI with the notice on, so the output-shapes
judge (`Ehosctl.Case.ehosctl/2`, `assert_shaped/2`) reads the warning:

- the warning for `unregistered` with a server, and again from the cache with no request;
- the installation and `--installation` for an installation that is not current;
- no warning for `ce`, `ee`, `server: null`, no `server` key, a waiting registration, a 403, a
  404, a timeout, and a state older than 2 days;
- no second request after a 403 until a new sign-in, also after a `license` command;
- nothing said to another sign-in from what one sign-in read, and a new read for it;
- no warning when the read after a `license` command fails;
- no warning that says `register` after `ehosctl license register --no-wait`;
- the update notice on day 1 and again 25 hours later, but not 1 hour later, while the license
  warning prints each time;
- stderr under `--json` and `CI=1` the same as without the notice.

## Pros and cons of the options

### 1. Who sees it

- 1.1 Good, because it needs no change to EHOS and reaches the people who can act. Bad, because
  the others see nothing yet, and leave a refused read once a sign-in.
- 1.2 Good, because everyone is told, the others with "an administrator registers the
  installation". Bad, because it waits for an eh-os record and release, and `ehosctl` still could
  not tell who may register.
- 1.3 Bad, because the console tells everyone, and `ehosctl` would not.

### 2. How often

- 2.1 Good, because it is hard to miss while the state lasts. Bad, because an administrator who
  chose to run without a license hears it each time; only `EHOSCTL_NO_UPDATE_NOTICE` silences it.
- 2.2 Good, because it adds no rhythm to the notice. Bad, because one warning a day is easy to
  miss.

### 3. Where

- 3.1 Good, because the notice already has the silences, the 2 seconds and the cache. Bad, because
  the warning, not `Next:`, may be the last line on the screen.
- 3.2 Good, because it stands beside the installation's name. Bad, because it needs a second path
  that reads the cache before the command, changes the installation's line, and scrolls away
  under a long output.

### 4. `ehosctl doctor`

- 4.1 Good, because `doctor` checks this machine, and the warning after the next governed command
  says the rest. Bad, because `doctor` does not show the state.
- 4.2 Good, because the state is in the report. Bad, because `doctor` would make its first call
  to EHOS's API.

### 5. The text

- 5.1 Good, because the person can register in the terminal or in the console. Bad, because the
  second line is long.
- 5.2 Good, because it is short. Bad, because a person who prefers the console must find the page.

### 6. An installation with no license server

- 6.1 Good, because `ehosctl` and the console agree, and an installation that runs with no license
  on purpose is not warned on every command. Bad, because nobody is warned there.
- 6.2 Good, because the administrator is told how to install a license. Bad, because it says what
  the console chose not to, and adds a switch to document.

## More information

Decided under [#1777](https://github.com/EmpoweredHouse/ehos-tools/issues/1777). The red team's
report on the plan, which this record follows, is
[its first comment](https://github.com/EmpoweredHouse/ehos-tools/issues/1777#issuecomment-7972819058).

Revisit when EHOS reports the license state in `GET /api/v1`: then the notice reads it there,
tells everyone, and stops reading `GET /api/v1/license`.
