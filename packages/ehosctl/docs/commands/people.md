# Managing people

`ehosctl people` lists, invites, renames, disables and enables the people of the company, resets
their passwords, sends invitations again, gives codes in place of a lost mailbox, resets
two-factor authentication (2FA) after a lost phone and signs out their terminals. These commands do what the people page
of the console does, through the API of EHOS. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page, and
[`docs/people-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/people-api.md)
describes the API that they use.

```sh
ehosctl people list --state invited,joined,disabled --q ada
ehosctl people show ada@example.com
ehosctl people invite alan@example.com --name "Alan Turing"
ehosctl people rename ada@example.com "Ada Lovelace"
ehosctl people disable 6f1c…
ehosctl people reset-password ada@example.com
ehosctl people resend-invitation alan@example.com
ehosctl people sign-out ada@example.com
ehosctl people mailbox-code ada@example.com --for email-change
ehosctl people remove-second-factors ada@example.com
ehosctl people allow-codes ada@example.com
```

`list` and `show` need `ehos.people.read`. `invite`, `rename`, `disable`, `enable`,
`reset-password`, `resend-invitation`, `sign-out`, `mailbox-code`, `remove-second-factors` and
`allow-codes` need `ehos.people.manage`. EHOS records each of these commands, as
it records the actions in the console.

## Name a person

Give the id or the email of the person. A word with an `@` is an email. `ehosctl` looks it up with
the `--q` option of `list`.

`show` looks for an email only among the invited and the joined people. A list of disabled people
needs `ehos.people.manage`, so to show a disabled person, give their id.

## List the people

`list` reads each page that EHOS gives, in the order of the email. Without `--state`, it shows the
invited and the joined people.

`--limit N` stops after `N` people. If more people match, `ehosctl` says so. With `--json`, the
output is `{"people": [...], "more": true}`.

## Invite a person

`invite` says if EHOS mailed a sign-in link to the person. `ehosctl` never shows a link, because
the API never gives one: a person who reads the link can sign in as that person.

If the installation does not send mail, give the person a link in one of these ways:

- A people manager invites the person again in the console, and gives the link to the person.
- The installation administrator runs `ehosctl server invite`. See
  [Inviting a person as the operator](server-invite.md).

### Invite a person that an application invited

An application can invite a person too. Then EHOS mails a link that opens that application. If you
invite this person with `invite`, these things change:

- The person can open the console of EHOS.
- The link from the application stops working.
- The new link opens the console, not the application.

So `ehosctl` prints the warning of EHOS and asks before it invites the person. Answer `y` to invite
them. Give `--yes` to invite them without a question, for example in a script. Without a terminal
and without `--yes`, `ehosctl` invites nobody.

To send the link to the application again, and change nothing else, use `resend-invitation`.

## Send the invitation of an application again

`resend-invitation` makes EHOS mail the person a new invitation link to the application that
invited them. Use it when the first mail did not arrive or its link expired.

- The new link opens the same application as the link before it.
- The roles of the person do not change, and the link before it still works.
- EHOS sends the link only to the person. `ehosctl` never shows it.
- If the installation does not send mail, EHOS refuses the request.
- If the person has joined, or is disabled, EHOS refuses the request.
- If no application invited the person, or a later invitation ended its link, EHOS refuses the
  request. Invite the person, or ask the application to give them their role again.
- EHOS refuses a fourth request for one person in one hour by people managers.
- With `--json`, the output is `{"person": {...}, "delivery": "mailed"}`.

Do not run the command again when the answer does not arrive. EHOS possibly mailed the link, and
each run mails another one. Ask the person first.

## Give a code in place of a lost mailbox

A person who changes their email address confirms the change from the present address and from the
new address. If the person cannot open the present mailbox, give them a code with `mailbox-code`.
The person enters the code on their profile page in the console.

```sh
ehosctl people mailbox-code ada@example.com --for email-change
```

`--for` names what the code is for. With `email-change`, the person asks for the change first: a
code confirms only a change that waits, and a new request ends the code. For `second-factor`, see
the next section.

- `ehosctl` prints the code once. EHOS does not show it again. Tell it to the person yourself, for
  example by telephone, after you make sure that it is them.
- The code works within 1 hour. A new code ends the code before it.
- EHOS refuses a code for yourself. Ask another people manager.
- Only another administrator of the platform gives a code to an administrator of the platform.
- If the person is disabled, EHOS refuses the code.

For `email-change`:

- The code works one time.
- If the installation does not send mail, EHOS refuses the code.
- If no change of the email address waits for the present mailbox, EHOS refuses the code. Ask the
  person to ask for the change first.

## Help a person who lost their phone

A person who lost the phone with their authenticator app, and their recovery codes, cannot sign
in. Make sure that it is them who asks. Then reset their 2FA. EHOS removes their passkeys,
authenticator apps and recovery codes:

```sh
ehosctl people remove-second-factors ada@example.com
```

EHOS signs the person out everywhere. Their old password alone no longer signs them in: they set a
new password first. Where the installation sends mail, they select "Forgot your password?" on the
sign-in page. Where it sends no mail, give them a code:

```sh
ehosctl people mailbox-code ada@example.com --for second-factor
```

The person enters the code and a new password after their old password. Then they set up 2FA
again on their account page with the same code, within the hour that it works. That uses the code
up. EHOS refuses a code for a
person who still has 2FA, and refuses `second-factor` where the installation sends
mail: EHOS mails the person a link instead.

`show` and `list` say whether a person has 2FA. They do not say which kind.

After many wrong codes in a row, EHOS accepts no code from the app of the person, and a recovery
code still signs them in. If it was them who typed the codes, let them enter codes again:

```sh
ehosctl people allow-codes ada@example.com
```

- EHOS refuses both commands for yourself. Ask another people manager, or change your own 2FA on
  your account page.
- Only another administrator of the platform changes the 2FA of an administrator of the platform.
- EHOS refuses both commands for a person who has no 2FA.

## Reset the password of a person

`reset-password` makes EHOS mail the person a link that sets a new password. The link works once,
for 1 hour. The password of the person works until they set a new one. A person who has not joined
gets a new invitation link instead. The new link names no application and works for 7 days. An
earlier invitation link of the person works until it expires. For a person whom an application
invited, `resend-invitation` sends the link of that application again.

- EHOS sends the link only to the person. `ehosctl` never shows it.
- If the installation does not send mail, EHOS refuses the reset.
- If the person is disabled, EHOS refuses the reset. Enable the person first.
- EHOS refuses a fourth reset of one person in one hour by people managers. Each reset that EHOS
  accepts counts: also one whose answer did not arrive, and one whose mail the mail server did not
  take.
- If the mail server does not take the mail, EHOS says so. You can run the command again.
- With `--json`, the output is `{"person": {...}, "delivery": "mailed"}`.

Do not run the command again when the answer does not arrive. EHOS possibly mailed the link, and
each run mails another one. Ask the person first.

## Sign out all terminals of a person

`sign-out` signs out each terminal of a person, as the people page does when a person loses a
laptop. The person stays enabled.

- The terminals cannot renew their sign-in, so their commands stop within 10 minutes.
- A sign-in that the person started a moment before cannot finish.
- `ehosctl` says how many terminals were signed in. This can be none. With `--json`, the output is
  `{"signed_out": <count>}`.

`sign-out` needs `ehos.people.manage`, also for your own terminals. To sign out your own terminals
one at a time, run `ehosctl terminals sign-out`.

## Rename a person

`rename` with an empty name, `""`, removes the name. Only the person can change their email, in the
console.

## Set a password

No command of `ehosctl` sets or resets a password.

## Next steps

- [Agreements](agreements.md): agree that an application can read the people, everyone in the
  company or the people with a role in it, with `ehosctl people agree`.
- [Signing in](login.md): sign in, and sign out your own terminals.
- [Role bindings](role-bindings.md): give a role to a person.

## Background

- [eh-os D-80](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0080-ehos-s-api-lists-people-to-ehos-people-read-and-manages-them-for-ehos-people-manage.md):
  why the API lists people and never gives a sign-in link.
