# The license of the installation

A license turns on the Enterprise features that it names. EHOS runs in full without a license.
`ehosctl license show` shows the licenses of the installation, and `ehosctl license install`
installs a license from the file that EmpoweredHouse gave you. `ehosctl license register`
registers the installation with the license server of EmpoweredHouse, and `ehosctl license refresh`
sends the report of the installation now. The console's **License** page does the same. The [glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

```sh
ehosctl license show
ehosctl license show --json
ehosctl license install kestrow.license
cat kestrow.license | ehosctl license install -
ehosctl license register
ehosctl license refresh
ehosctl license report off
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
- a table of each license that the installation holds;
- the license server that the installation calls, if the chart names one;
- the last registration;
- the content of the report: full, or only its minimum;
- the last report, exactly as EHOS sent it.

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

## Register the installation

The chart of EHOS must name the license server. If it names none, EHOS refuses the command, and you
install each license from its file.

1. Run `ehosctl license register`. `ehosctl` prints an address and a code.
2. Open the address, and sign in.
3. Enter the code.
4. Compare the identifier of the installation on that page with the one that
   `ehosctl license show` prints, then choose Community.

`ehosctl` waits until the registration ends, and then prints the licenses. It waits 65 minutes
at most. The installation now
holds a Community license, which never ends. With `--no-wait`, `ehosctl` prints the address and the
code, and does not wait. With `--json`, `ehosctl` prints the address and the code on stderr. Run `ehosctl license show` later to see the registration, and check that it shows your code: another administrator can start a new registration, which replaces yours.

## Get a new license now

The installation sends a report to the license server at the interval that its license sets. The
answer brings new licenses and revocations. If EmpoweredHouse gave you a new license, run
`ehosctl license refresh` to get it now. If the license server does not answer within 10 seconds,
`ehosctl` says so, and the licenses that the installation holds stay in force.

## Send only the minimum of the report

The full report gives the license, the version of EHOS, the number of applications, utility
services and environments, and the Enterprise features in use. Run `ehosctl license report off` to
send only the identifier of the installation, the license and the version of EHOS. The answer still brings licenses and revocations.
Run `ehosctl license report on` to send the full report again. EHOS records each change.

## Next steps

- [What is in use, and what is newer](versions.md)
- [How a command answers](output.md)
