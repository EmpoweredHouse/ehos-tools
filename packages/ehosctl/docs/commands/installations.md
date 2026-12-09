# Installations

`ehosctl` keeps the installations of EHOS that you know under names that you give them. One of them
is current, as kubectl keeps its contexts. This page says how a command chooses an installation, and
where `ehosctl` keeps them. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

```sh
ehosctl installations list
ehosctl installations use staging
ehosctl installations remove local
```

## How a command chooses the installation

A governed command talks to the first installation in this list:

1. the installation that `--installation <name>` names;
2. the installation that `EHOSCTL_INSTALLATION` names;
3. the address that `EHOSCTL_URL` gives, from a GitHub Actions job (see
   [Deploying from GitHub Actions](github-actions.md));
4. the current installation.

A platform command (`ehosctl server`, `install`, `upgrade`) uses the same order, without
`EHOSCTL_URL`. If no installation is named or current, it uses the only installation that has a
server on this computer. Otherwise it uses `trial`. `ehosctl server up` does not use the only
server: give its name. [Servers](server.md#choose-the-installation) tells more.

## See which installation a command uses

Before a command acts on an installation, it writes one line on stderr: the installation, and
where the name came from. `ehosctl login` does not write the line, because you give it the
installation.

```text
Installation: staging (https://ehos.staging.example.com), from EHOSCTL_INSTALLATION
Installation: local (https://ehos.localhost), the current installation
Installation: office, the only server on this computer
```

The command writes the line only to a terminal. It does not write the line with `--json`, or when
`CI` is set. So the output that a script reads does not change.

## Use a different installation in each project

If your projects use different installations, set `EHOSCTL_INSTALLATION` in each project's
directory. mise sets it when you enter the directory, if your shell activates mise
(`mise activate`).

1. In the directory of the project, write `mise.local.toml`:

   ```toml
   [env]
   EHOSCTL_INSTALLATION = "staging"
   ```

2. Add `mise.local.toml` to the project's `.gitignore`. The name is your own, so it is not for
   other people.
3. Run a command in the directory. The line says `from EHOSCTL_INSTALLATION`.

This has limits:

- Each git worktree and each clone has its own directory, so each needs its own `mise.local.toml`.
- A command that runs without mise, outside the directory, or in a shell that does not activate
  mise, uses the current installation. The line on stderr says which one.

## Where ehosctl keeps them

`ehosctl` keeps them in `config.json`, in `$EHOSCTL_CONFIG_DIR`, else `$XDG_CONFIG_HOME/ehosctl`,
else `~/.config/ehosctl`, also on macOS. The file holds no secret:

```json
{
  "version": 1,
  "current": "staging",
  "installations": {
    "local": {"url": "https://ehos.localhost"},
    "staging": {"url": "https://ehos.staging.example.com"}
  }
}
```

- `ehosctl` writes the whole file and renames it into place.
- It creates the directory readable only by you, and refuses a directory that others can write to.
- If `config.json` is a link, as a dotfiles manager makes it, `ehosctl` writes the file through the
  link.

## Add, choose and forget an installation

- `ehosctl login <url>` adds an installation. `ehosctl login` signs in to one again.
- `installations use <name>` makes an installation the current one.
- `installations remove <name>` forgets an installation. It does not end its sign-in: run
  `ehosctl logout` first.

## Background

- [T-07: ehosctl keeps installations as named contexts in a JSON file](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0007-ehosctl-keeps-installations-as-named-contexts-in-a-json-file-in-the-users-config-directory.md)
- [T-52: a platform command uses the only server on the computer, and every command says its installation](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0052-a-platform-command-with-no-installation-named-or-current-uses-the-only-server-on-the-computer-and-every-command-says-its-installation-and-where-it-came-from.md)

## Next steps

- [Sign in](login.md)
- [Where the installation runs, and what it uses](status.md)
