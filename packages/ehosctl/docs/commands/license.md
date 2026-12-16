# The license of the installation

A license turns on the Enterprise features that it names. EHOS runs in full without a license.
`ehosctl license show` shows the licenses of the installation, and `ehosctl license install`
installs a license from the file that EmpoweredHouse gave you. The console's **License** page does
the same. The [glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

```sh
ehosctl license show
ehosctl license show --json
ehosctl license install kestrow.license
cat kestrow.license | ehosctl license install -
```

## Before you start

You must hold the role `ehos.administrator` for the whole platform. Without it, EHOS refuses each
command and records the refusal.

## See the license in force

`ehosctl license show` prints:

- the identifier of the installation. A license names it, so a license works on one installation
  only;
- the state: unregistered, Community or Enterprise. After the last Enterprise license ends, the
  state is Community, and the Enterprise features are off;
- the license in force: the organization, the features, the end and how often the installation
  reports;
- a table of each license that the installation holds.

The license in force is the newest Enterprise license whose period includes the current time. If
there is none, it is the newest Community license.

## Install a license

1. Get the license file from EmpoweredHouse. Give EmpoweredHouse the identifier that
   `ehosctl license show` prints.
2. Run `ehosctl license install FILE`.

EHOS checks the license on the installation, with no connection to EmpoweredHouse. If the check
holds, EHOS keeps the license, and `ehosctl` says if it is in force. A license with a later start
date is kept, and takes over on that date with nothing to do.

If EHOS refuses the license, `ehosctl` prints the reason and what to do, in the words of EHOS. For
example, a license for another installation is refused: ask EmpoweredHouse for a license for the
identifier of this installation.

## Next steps

- [What is in use, and what is newer](versions.md)
- [How a command answers](output.md)
