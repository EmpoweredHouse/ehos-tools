# The license of the installation

A license turns on the Enterprise features that it names. EHOS runs in full without a license.
`ehosctl license show` shows the licenses of the installation, and `ehosctl license install`
installs a license from the file that EmpoweredHouse gave you. `ehosctl license register`
registers the installation with the license server of EmpoweredHouse, and `ehosctl license refresh`
sends the report of the installation now. `ehosctl license request-enterprise` asks
EmpoweredHouse for an Enterprise license. The console's **License** page does the same. The [glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

```sh
ehosctl license show
ehosctl license show --json
ehosctl license install kestrow.license
cat kestrow.license | ehosctl license install -
ehosctl license register
ehosctl license refresh
ehosctl license report off
ehosctl license request-enterprise --legal-name "Kestrow sp. z o.o." --country PL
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
- the state of the last request for Enterprise, with its dates, and the Enterprise license or the
  reason for the close;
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

1. Run `ehosctl license register`. `ehosctl` prints an address and a code, and when the code
   ends. At a terminal, the address, the code and its end are bold:

   ```text
   Open the address, sign in and enter the code.

     Address   https://get-license.empowered.house/register?code=KQTR-WMZB
     Code      KQTR-WMZB
     Ends      16 December 2026, 10:15 UTC

   Compare the installation identifier on that page with the one that `ehosctl license show --installation local` prints.
   ```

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

## Ask for an Enterprise license

An Enterprise license turns on the Enterprise features. EmpoweredHouse issues it after it checks
the legal name of the company and agrees the terms with you. The installation must be registered.
Its license must allow a report: the state of the request and the Enterprise license come only in
the answer to a report. If the license allows no report, EHOS refuses the request.

1. Run `ehosctl license request-enterprise`. At a terminal, `ehosctl` asks for the legal name of
   the company, the country where it is registered and an email to contact. It offers the company
   that you gave at the registration as the legal name.
2. Read the question, and answer `y`. EHOS signs the request with the key of the installation, and
   sends it to the license server.

`ehosctl` then prints the state of the request and the date by which EmpoweredHouse promises a
decision: 2 days after the request. If you give no contact, EmpoweredHouse writes to the email of
the registration.

In a script, give each value as a flag: `--legal-name`, `--country`, such as `PL`, and `--contact`,
which you can leave out. `ehosctl` then sends the request without a question. At a terminal,
`--yes` sends it without a question.

The installation has one open request at most. If it has one, `ehosctl` refuses a new request and
prints the state of the open one. You can ask again when the request is licensed or closed.

`ehosctl license show` shows the state of the request:

| State | What it means |
| --- | --- |
| waiting for a decision | EmpoweredHouse received the request. It promises a decision by the date shown. |
| accepted | EmpoweredHouse accepted the request. When you agree the terms, it promises the license within 1 day. |
| licensed | EmpoweredHouse issued the Enterprise license. The next report brings it, or run `ehosctl license refresh`. |
| closed with no license | EmpoweredHouse closed the request. The reason says why. |

The state comes in the answer to each report. Run `ehosctl license refresh` to see a new state now.

## Send only the minimum of the report

The minimum of the report gives these items:

- the identifier of the installation and the license;
- the version of EHOS;
- the digest of the image that runs, and the commit that EmpoweredHouse built the image from.

The full report also gives the number of applications, utility services and environments, and the
Enterprise features in use. An installation that runs EHOS 0.45.0 or older sends no digest and no
commit.

Run `ehosctl license report off` to send only the minimum. The answer still brings licenses and
revocations. Run `ehosctl license report on` to send the full report again. EHOS records each
change.

## Next steps

- [What is in use, and what is newer](versions.md)
- [How a command answers](output.md)
