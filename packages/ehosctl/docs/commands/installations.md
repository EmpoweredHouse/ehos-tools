# Installations

`ehosctl` keeps the installations of EHOS that you know under names that you give them. One of them
is current, as kubectl keeps its contexts. A project can have a link to one of them. This page says
how a command chooses an installation, and where `ehosctl` keeps them. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

```sh
ehosctl installations list
ehosctl installations use staging
ehosctl installations remove office
ehosctl link --installation staging
```

## How a command chooses the installation

A governed command talks to the first installation in this list:

1. the installation that `--installation <name>` names;
2. the installation that `EHOSCTL_INSTALLATION` names;
3. the address that `EHOSCTL_URL` gives, from a GitHub Actions job (see
   [Deploying from GitHub Actions](github-actions.md));
4. the installation that the project of the current directory is linked to (see
   [Link a project to an installation](#link-a-project-to-an-installation));
5. the current installation.

The installation `local`, the EHOS that [`ehosctl local`](local.md) runs on this computer, is
never the current installation. A command reaches it only from the first, second or fourth item.

A platform command (`ehosctl server`, `install`, `upgrade`) uses the same order, without
`EHOSCTL_URL`. If no installation is named, linked or current, it uses the only installation that
has a server on this computer. Otherwise it uses `trial`. `ehosctl server up` does not use the only
server: give its name. [Servers](server.md#choose-the-installation) tells more.

## See which installation a command uses

Before a command acts on an installation, it writes one line on stderr: the installation, and
where the name came from. In the directory of an application, the line also names the
application. In a project with no link, a second line says so. An empty line follows, and then
the output of the command. `ehosctl login` does not write the line, because you give it the
installation.

```text
Installation: staging (https://ehos.staging.example.com), from EHOSCTL_INSTALLATION
Installation: office (https://ehos.office.example.com), from this project, for the application shop
Installation: acme (https://ehos.acme.example.com), the current installation
This project has no link to an installation; `ehosctl link` makes one.
Installation: office, the only server on this computer
```

The command writes the line only to a terminal. It does not write the line with `--json`, or when
`CI` is set. So the output that a script reads does not change.

## Link a project to an installation

If your projects use different installations, link each project to its installation. Each command
in the project then uses that installation, and you do not type `--installation`.

1. In the directory of the project, link it to an installation that `ehosctl` knows:

   ```sh
   ehosctl link --installation staging
   ```

   Without `--installation`, `ehosctl link` links the project to the current installation.
2. Run a command in the project. The line on stderr says `from this project`.

`ehosctl` keeps the link in its own `config.json`, not in the project, because the names of the
installations are your own. It knows a project by its git repository:

- by the `origin` remote, as host and path, such as `github.com/acme/shop`, so each clone of the
  repository has the link, over SSH or HTTPS;
- else by the git directory of the repository, which each worktree of the repository shares.

These commands show and remove the link:

- `ehosctl link --show` shows the project, its link and its application.
- `ehosctl unlink` removes the link. Commands in the project then use the current installation.
- `ehosctl installations use <name>` does not change a link. In a linked project, it says that the
  link still applies.
- `ehosctl installations remove <name>` also removes the links to that installation.

A link that you make before the repository has an `origin` is kept under the git directory. After
you add `origin`, run `ehosctl link` again. A new project from `ehosctl init` has no `origin` yet,
so `init` does not link it.

### The application of a project

`ehosctl` knows the application of a directory from the manifest that `ehosctl verify` last wrote in
its Mix project: the nearest directory with a `mix.exs`, from the directory up to the top of the
repository. A Mix project in a subdirectory, such as a service, has its own application. A command
that needs `--app`, such as `ehosctl secrets list`, uses that application when you leave `--app`
out. Before the first `ehosctl verify`, give `--app`. A command whose `--app` is optional, such as
`ehosctl roles`, does not use it.

## Where ehosctl keeps them

`ehosctl` keeps them in `config.json`, in `$EHOSCTL_CONFIG_DIR`, else `$XDG_CONFIG_HOME/ehosctl`,
else `~/.config/ehosctl`, also on macOS. The file holds no secret:

```json
{
  "version": 2,
  "current": "staging",
  "installations": {
    "local": {"url": "https://ehos.localhost"},
    "staging": {"url": "https://ehos.staging.example.com"}
  },
  "links": {"github.com/acme/shop": "staging"}
}
```

The file has `"version": 2` when it holds a link, and `"version": 1` when it holds none. An older
`ehosctl` refuses a file of version 2, and says to install a later version. To use an older
`ehosctl` again, run `ehosctl unlink` in each linked project. For a project that is no longer on
your computer, remove its key from `"links"` in the file. A link follows the installation's name:
when you sign in under that name at another address, the link goes to the new address.

- `ehosctl` writes the whole file and renames it into place.
- It creates the directory readable only by you, and refuses a directory that others can write to.
- If `config.json` is a link, as a dotfiles manager makes it, `ehosctl` writes the file through the
  link.

## Add, choose and forget an installation

- `ehosctl login <url>` adds an installation. `ehosctl login` signs in to one again.
- `installations use <name>` makes an installation the current one.
- `installations remove <name>` forgets an installation, and the links of projects to it. It does
  not end its sign-in: run `ehosctl logout` first.

## Background

- [T-07: ehosctl keeps installations as named contexts in a JSON file](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0007-ehosctl-keeps-installations-as-named-contexts-in-a-json-file-in-the-users-config-directory.md)
- [T-52: a platform command uses the only server on the computer, and every command says its installation](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0052-a-platform-command-with-no-installation-named-or-current-uses-the-only-server-on-the-computer-and-every-command-says-its-installation-and-where-it-came-from.md)
- [T-56: ehosctl keeps a link from each repository to an installation](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/adr/0056-ehosctl-keeps-a-link-from-each-repository-to-an-installation-in-config-json-and-a-command-in-a-linked-repository-uses-it.md)

## Next steps

- [Sign in](login.md)
- [Where the installation runs, and what it uses](status.md)
