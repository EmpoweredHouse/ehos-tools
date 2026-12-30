# ehosctl

`ehosctl` is the command-line tool for [EHOS](https://github.com/EmpoweredHouse/eh-os). It
creates an application, checks it, deploys it and calls it. It also manages environments, people
and roles, and installs EHOS on a server. It uses the same API and the same authorization as the
console of EHOS.

`ehosctl` is part of EHOS, with the application template `ehos_app` and the contract engine
`ehos_contract`.
The [README of ehos-tools](https://github.com/EmpoweredHouse/ehos-tools), in "Where ehos-tools
fits in EHOS", tells what each repository does.

`ehosctl init` needs no EHOS. It creates a Phoenix application that is ready for EHOS:

```sh
ehosctl init shop
```

With an installation of EHOS, the first deployment of an application has more steps. The
[golden path](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/golden-path.md) gives
each step, from an empty machine to an application deployed and in use. After the first
deployment, you deploy the newest build that CI registered to an ephemeral environment:

```sh
ehosctl login https://ehos.example.com
ehosctl deploy shop --env shop-try --create-env --build latest --ref refs/heads/main
```

## Installing

`ehosctl` is a single binary that carries its own Erlang runtime, so it needs nothing installed to
run. It does need [mise](https://mise.jdx.dev/installing-mise.html), which `init` uses to provide
the generated project's toolchain, and `verify` to run an application under its own. It runs on
macOS and Linux, on arm64 and x64. On Windows, try the Linux binary in WSL 2. Nobody has tested
this yet: see [Windows](#windows).

There are two ways to install it:

- **With mise**, on macOS and Linux. mise picks the binary for the machine from the release:

  ```sh
  mise use -g github:EmpoweredHouse/ehos-tools
  ```

  It is on your `PATH` if mise is active in your shell (`mise activate`, or its shims directory on
  the `PATH`); with asdf, see [With asdf](#with-asdf). If GitHub refuses mise, give mise a token:
  see [A GitHub token for mise](#a-github-token-for-mise). `ehosctl --version` prints its version and
  what `init` creates an application from: the template's version and commit, and the Erlang,
  Elixir and generators it pins.

- **By hand.** Download `ehosctl_<target>` for your platform from the
  [release](https://github.com/empoweredhouse/ehos-tools/releases), check it against the release's
  `SHA256SUMS` (`sha256sum --check --ignore-missing SHA256SUMS`, or
  `shasum -a 256 --check --ignore-missing SHA256SUMS` on macOS), make it executable and put it on
  your `PATH` as `ehosctl`.

Homebrew is not one of them yet. The formula,
[`packaging/homebrew/ehosctl.rb`](https://github.com/EmpoweredHouse/ehos-tools/blob/main/packaging/homebrew/ehosctl.rb),
is in no tap yet.

- `macos_arm64`, macOS on Apple silicon: Supported. Tested end to end by hand; CI's end-to-end job
  runs on `macos-15`.
- `macos_x64`, macOS on Intel: Supported. CI's end-to-end job runs on `macos-15-intel`, the last
  Intel image GitHub offers, which it retires in August 2027.
- `linux_arm64`, Linux on arm64: Supported. Tested end to end in an Ubuntu 24.04 arm64 container;
  CI's end-to-end job runs on Ubuntu 24.04. Other distributions: see [Linux](#linux).
- `linux_x64`, Linux on x86_64: Supported. CI's end-to-end job runs on Ubuntu 24.04. Other
  distributions: see [Linux](#linux).

To run the code of a branch instead, [build it from source](#building-the-binary).

## Commands

`ehosctl --help` lists the commands in five groups:

<!-- ehosctl --help -->
```text
START:
    init            Create an application, or the files of a utility service.
    verify          Check the application in this directory as its CI does.

SIGN IN:
    login           Sign in to an installation in your browser.
    logout          Sign out of an installation.
    whoami          Show who you are signed in as, and until when.
    terminals       List your signed-in terminals, and sign one out.
    assistants      List your sign-ins from AI assistants, and end one.
    installations   List the installations this machine knows, and choose one.
    link            Link this project to an installation, or show its link.
    unlink          Remove the link of this project to an installation.
    credential      Print a credential for an application.

APPLICATIONS:
    apps            List your applications, and register and review versions.
    builds          Register and list the builds of an application.
    deploy          Deploy a build to an environment.
    promotions      List promotions, and show the review of one.
    promote         Ask to promote a candidate to production, or withdraw it.
    approve         Approve a promotion after you read its review.
    refuse          Refuse a promotion, with a reason.
    call            Run a command, make a recording, or ask a query.
    logs            Print the logs of an application, or of EHOS.
    secrets         List, set and delete the secrets of an application.
    db              Open, list and end your data sessions.
    domains         List, map and remove the domains of production applications.
    mail            List, give and withdraw mail agreements.
    services        List, give and withdraw service agreements.
    env             List, create and remove environments.
    resources       List the resources that environments can bind.
    landscape       Show which applications publish and subscribe to each fact.
    graph           List or print the graph documents of a deployment.

PEOPLE AND ACCESS:
    people          Invite, rename, disable and enable people.
    agents          List and create your agents.
    roles           List the roles that you and your agents hold.
    role-bindings   List, bind and remove role bindings.
    assistant-clients  List, add and remove AI assistant clients.
    ei-recipients   List, add and remove the recipients of the role ei.
    ei-exports      List what applications in production export to recipients.
    trusts          Let the GitHub Actions jobs of a repository deploy.
    github          Link, list and remove your GitHub accounts.
    audit           List the newest decisions in the audit record.
    activity        List the decisions made in your name.

INSTALLATION:
    status          Show where the installation runs and what it uses.
    versions        Show the version in use and the newest of each component.
    license         Show, install and get the licenses of the installation.
    second-factor   Require a second factor of every person from a day.
    changelog       Print what changed in the releases newer than yours.
    doctor          Check that this machine has what the platform commands need.
    server          Make, reach, read and remove the server of an installation.
    install         Install a release of EHOS on the server.
    upgrade         Move EHOS on the server to another release.
```
<!-- /ehosctl --help -->

`ehosctl help COMMAND` prints the options of a command. [The commands of ehosctl](docs/commands.md)
lists each command with its options and its plane, and links the page that describes it.
[Output and exit codes](docs/commands/output.md) tells what a command prints, and what `--json`
gives.

## Environment variables

- `EHOSCTL_TEMPLATE_SOURCE`: Replaces the pinned `ehos_app` source, for working on the template:
  `path:/abs/path/to/packages/ehos_app` for a local checkout, or `ref:<commit, branch or tag>` for
  another ref of ehos-tools.
- `MISE_GITHUB_TOKEN`, else `GITHUB_TOKEN`: The token `versions`, `changelog` and the update notice
  read GitHub's releases with.
- `EHOSCTL_NO_UPDATE_NOTICE`: Set to anything, turns the update notice off.
- `CI`: Set to anything but nothing, turns the update notice off.
- `EHOSCTL_URL`: An installation's address, `https://host[:port]`, for a GitHub Actions job:
  commands talk to it with the job's own token, exchanged for each credential, and keep nothing
  ([T-18](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0018-in-a-github-actions-job-ehosctl-talks-to-the-installation-ehosctl-url-names-and-exchanges-the-job-s-token-for-each-credential-keeping-nothing.md)).

## More about installing

These sections are for a machine where the two ways above are not enough.

### A GitHub token for mise

ehos-tools is a public repository, so mise installs `ehosctl` with no token. Without a token,
GitHub allows 60 requests an hour from one address, and then refuses mise. If GitHub refuses
mise, give mise a token. mise reads one from `GITHUB_TOKEN` or `MISE_GITHUB_TOKEN`, or from
`gh`'s `~/.config/gh/hosts.yml` (`github.gh_cli_tokens`, on by default). `gh` keeps its token in
the system's keyring instead, unless it was signed in with `--insecure-storage`, and mise does not
read the keyring. Prefer a fine-grained token with access to public repositories alone:

```sh
(unset v; set +ax; printf 'GitHub token: ' && IFS= read -rs v && echo && [ -n "$v" ] && MISE_GITHUB_TOKEN="$v" mise use -g github:EmpoweredHouse/ehos-tools)
```

Paste the command. If `GitHub token:` does not show, press Enter. When it shows, paste the token,
then press Enter. The terminal does not show the token, and the shell does not keep it in its
history. Only this `mise` command gets the token. If the token is empty, mise does not start: run
the command again.

`MISE_GITHUB_TOKEN=$(gh auth token)` works too, for the one command. That token can usually write to
every repository you can, so do not export it in a shell profile, where every process you start, a
dependency's build script included, would read it.

### Upgrading

After a command, at most once a day, `ehosctl` says when a newer one is released, with the command
that moves to it ([The update notice](docs/commands/versions.md#the-update-notice)); `ehosctl
versions` prints the same command, and says whether the installation you use accepts that release.
Both read the releases from GitHub, with `MISE_GITHUB_TOKEN`, else `GITHUB_TOKEN`, when one is
set. A token given to `mise use` alone does not reach them. If GitHub refuses the request,
`versions` says why, and the notice says nothing.

```sh
mise use -g github:EmpoweredHouse/ehos-tools@<the new version>
```

It names the version on purpose. mise knows the tool as `github:EmpoweredHouse/ehos-tools`, not as
`ehosctl`, so `mise upgrade ehosctl` answers that all tools are up to date; and mise hides a release
younger than its `minimum_release_age` from `mise use` and `mise upgrade` without a version.
`mise ls-remote github:EmpoweredHouse/ehos-tools` then warns that newer releases are hidden.

### With asdf

If you manage Erlang and Elixir with asdf and never set mise up in the shell, `mise use -g` installs
`ehosctl` and the shell still answers `command not found`. Add mise's shims to the end of the
`PATH`, once, so that asdf's come first for the tools both know. In zsh (`~/.zshrc`) or bash
(`~/.bashrc`, or `~/.bash_profile` on macOS):

```sh
export PATH="$PATH:$HOME/.local/share/mise/shims"
```

In fish, add `fish_add_path --path --append ~/.local/share/mise/shims` to
`~/.config/fish/config.fish`: with `--path` it changes only the running shell's `PATH`, so it has to
run in every new one. `mise doctor` prints the shims directory yours uses (`shims:`) and whether
it is on the `PATH` (`shims_on_path`).

With asdf's shims first, `init` still generates under the versions it pins. In the generated
project, though, `mix` and `elixir` are then asdf's, even under `mise exec`. Ask mise to put its
tools first, for one command (`MISE_ACTIVATE_AGGRESSIVE=1 mise exec -- mix setup`) or for
every `mise exec` in the shell (`export MISE_ACTIVATE_AGGRESSIVE=1`).

### Linux

The binary runs on any x64 or arm64 Linux, since it carries its own runtime. The toolchain it
installs for the generated project comes from mise. Whether that is fast depends on the
distribution:

- Ubuntu 22.04, 24.04: precompiled, detected automatically. CI tests 24.04.
- Ubuntu 20.04: compiled from source, because builds.hex.pm has no build of the pinned Erlang for it.
- Ubuntu 26.04: precompiled once you set `MISE_ERLANG_PRECOMPILED_OS=ubuntu-26.04`.
- any other glibc distribution (Debian, Fedora, Arch, …): compiled from source with kerl on first
  use: several minutes, and it needs a C toolchain, `make`, `autoconf`, and the ncurses and OpenSSL
  headers.
- musl (Alpine): not available, because mise refuses to install Erlang there.

Elixir is precompiled everywhere. Docker has to be running for `mix setup`, as on macOS: it starts
the project's PostgreSQL.

### Windows

No Windows binary of `ehosctl` is built. On Windows, try the Linux binary in WSL 2. Nobody has
tested this yet. The steps, and why there is no Windows binary, are in
[Try ehosctl on Windows in WSL 2](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/windows.md).

## Building the binary

You need the toolchain in [`.tool-versions`](https://github.com/EmpoweredHouse/ehos-tools/blob/main/packages/ehosctl/.tool-versions) (for example, run `mise install` here),
plus [Zig](https://ziglang.org) 0.16.0 exactly and `xz`. With Homebrew: `brew install zig xz`.

```sh
mix deps.get
MIX_ENV=prod BURRITO_TARGET=macos_arm64 mix release
burrito_out/ehosctl_macos_arm64 --version
```

The targets are `macos_arm64`, `macos_x64`, `linux_arm64` and `linux_x64`. Without
`BURRITO_TARGET`, all four are built. Any of them builds from macOS or Linux: CI cross-builds each of
them on Linux. The names matter: mise chooses a release asset by the OS and architecture words in
it, and reads a bare `x86` as 32-bit and a bare `arm` as armv7.

Two things to know:

- **The build's OTP version.** Burrito bundles the ERTS of exactly the build host's OTP version,
  from its CDN. The CDN lags the newest patch release, so `.tool-versions` here pins a version that
  exists there. It is independent of the Erlang the template pins for generated projects.
- **Each build unpacks its own payload.** A `prod` binary unpacks its payload once per release
  version, into `ehosctl_erts-<erts>_<version>` in the application data folder of your system. A
  build that is not a release's has a release version of its own, with the time of the build and
  the commit, such as `0.56.0-dev.1795973793.g0335d521d480`. It runs its own code, and removes
  the folders of older builds and older releases when it starts. A release of the same or a later
  version removes them too. So do not start another build or the installed `ehosctl` while a
  build runs a long command, such as `server up`: the build can lose files it reads. The second
  line of `ehosctl --version` names the commit of the code that runs.

## Development

```sh
mix check
```

The gate audits the dependencies (it needs the network), checks the formatting, compiles with
warnings as errors, runs Credo, the tests with warnings as errors and Dialyzer, and builds the
documentation with warnings as errors. The tests never start mise, Mix or the network:
`Ehosctl.Init` builds its steps as data and runs them through an injected runner, and the
configuration is read from a temporary directory.
[`AGENTS.md`](https://github.com/EmpoweredHouse/ehos-tools/blob/main/AGENTS.md#trying-a-change-end-to-end)
describes the end-to-end run, from the binary to a generated project passing `mix precommit`.

`mix docs` builds the reference into `doc/` with ExDoc, the command pages included. A new
command is a module implementing `Ehosctl.Command`, added to `Ehosctl.CLI`'s list and, with its
plane, to the list in `Ehosctl.CommandTest`, which fails until it is. It is described in a page of
`docs/commands/`, and has a row in [`docs/commands.md`](docs/commands.md). `Ehosctl.DocsTest`
fails while a command has no row there, or while the help in "Commands" above is not what
`ehosctl --help` prints.

Changes are recorded in [CHANGELOG.md](CHANGELOG.md).

## Background

- [T-06](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0006-ehosctl-reads-its-command-line-with-optimus-and-writes-to-the-terminal-with-owl.md):
  ehosctl reads its command line with Optimus, and each help comes from the declaration of its
  command.
- [eh-os D-87](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0087-ehosctl-is-one-tool-for-the-developer-and-the-operator-with-a-governed-plane-through-the-api-and-a-platform-plane-outside-it.md):
  each command belongs to one plane, and its help names that plane.
