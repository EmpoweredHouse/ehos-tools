# Two-factor authentication (2FA) that EHOS requires

A password alone does not protect an account well. An administrator of EHOS can require
two-factor authentication (2FA) of every person from a day. `ehosctl second-factor` shows the
requirement, sets or moves its day, and turns it off. The console's tab **2FA** of the
installation does the same.
The [glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page, and
[`docs/installation-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/installation-api.md)
describes the API that the commands use.

```sh
ehosctl second-factor show
ehosctl second-factor show --json
ehosctl second-factor require --from 2030-02-01
ehosctl second-factor off
```

## Before you start

- You must hold the role `ehos.administrator` for the whole platform. Without it, EHOS refuses
  each command and records the refusal.
- To set the day, your own account must have 2FA. Set it up on the tab **2FA** of your account in
  the console.
- To turn the requirement on, or to bring the day earlier, the installation needs an Enterprise
  license that turns on the feature `required_second_factor`.
  [The license of the installation](license.md) tells how to get one.

## What the requirement does

- When the day is set or moves, EHOS mails each person whom the requirement covers and who has no
  2FA, if the installation sends mail. EHOS does not mail them again when the same day is sent again.
- Before the day, EHOS asks each person whom the requirement covers and who has no 2FA to set it
  up at each sign-in.
- From the day, a person without 2FA can open only the page that sets it up. EHOS refuses
  the sign-in of their terminal, and does not renew its credential.
- The day starts at 00:00 UTC. A day of today puts the requirement in force at once.
- While the Enterprise license is in force, the requirement applies to every person. It has no
  groups and no exceptions.
- While a day is set, a person whom the requirement covers cannot remove their last passkey or
  authenticator app.

## What occurs when the Enterprise license ends

The Enterprise license ends at its end date, or when the installation learns that it was revoked.
A gap before a license that you bought ahead is not an end.

- If the day had come, the requirement stays in force for each person whose account existed when
  the license ended.
- A person who joins later is not covered. They can sign in without 2FA, and can set it up for
  their own account.
- If the day had not come, the requirement does not start.
- A new Enterprise license covers everyone again. Each person that it adds gets at least 7 days:
  they need 2FA from the day, or from 7 days after the license is installed if that
  is later. EHOS mails them, and asks them at each sign-in.
- You can turn the requirement off, or move the day later, with no license. A later day does not
  change whom the requirement covers.

`ehosctl second-factor show` then says when the license ended, and how many people the
requirement does not cover:

```text
Required                  from 15 January 2030, 00:00 UTC
In force                  yes
License ended             25 January 2030
Not covered               3 people, who joined after the license ended
Without 2FA               2 people
```

## See the requirement

Run `ehosctl second-factor show`. It prints the day, if the requirement is in force, and the number
of enabled people whom the requirement covers and who have no 2FA:

```text
Required                  from 1 February 2030, 00:00 UTC
In force                  no
Without 2FA               12 people
```

`ehosctl second-factor show --json` prints the same as one JSON object: `starts_on`, the day or
`null`; `in_force`; and `without_second_factor`. An EHOS that covers only some people after the
license ends also gives these fields:

- `lapsed_on`: the day on which the license ended, or `null`.
- `started`: `false` if the license ended before the day.
- `not_covered`: the number of people whom the requirement does not cover.

## Require 2FA from a day

1. Tell the people of the company about the day.
2. Run `ehosctl second-factor require --from DAY`. Give the day as `YYYY-MM-DD`, today or later.

The same command moves a day that is set.
EHOS records each change, allowed or refused.

If your account has no 2FA, EHOS refuses the command as `no_second_factor`. If the license in
force does not turn on `required_second_factor`, EHOS refuses as `enterprise_required`. To move the
day later, the installation needs no license.

## Turn the requirement off

Run `ehosctl second-factor off`. `ehosctl` asks first, because the installation needs an Enterprise
license to turn the requirement on again. Give `--yes` to turn it off without a question. Without
a terminal and without `--yes`, `ehosctl` sends no change.

People keep the passkeys and authenticator apps that they added.

## Next steps

- [Managing people](people.md): reset the 2FA of a person after a lost phone
- [The license of the installation](license.md)
- [How a command answers](output.md)
