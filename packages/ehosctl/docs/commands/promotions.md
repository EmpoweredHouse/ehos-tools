# Promotions

A version of an application gets to production only by a promotion. This page is for a developer
and a process owner. It tells how to ask for a promotion, read its review, and approve or
refuse it. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page, and
[`docs/promotions-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/promotions-api.md)
of eh-os describes the API that these commands use.

```sh
ehosctl promotions ledger
ehosctl promotions --waiting
ehosctl promote ledger --candidate 1f0c2b3a-0000-4000-8000-000000000001 --env production
ehosctl promotions show 4c7a6b5e-0000-4000-8000-000000000004
ehosctl approve 4c7a6b5e-0000-4000-8000-000000000004
ehosctl refuse 4c7a6b5e-0000-4000-8000-000000000004 --reason "Wait for the audit"
ehosctl promote --withdraw 4c7a6b5e-0000-4000-8000-000000000004
```

A promotion has these steps:

1. A person or a pipeline deploys the version to an ephemeral environment of the application.
2. When that deployment is active, it is a *candidate*. People try it at its address.
3. A person who can deploy to production asks for a promotion of the candidate.
4. A person who can approve promotions there approves or refuses it. This person is the process
   owner of the application, or an administrator.
5. If the person approves, EHOS deploys the image and the manifest of the candidate to production.

The console shows the same promotions on the page of the application, and on its Approvals page.

## Prerequisites

- Sign in with `ehosctl login`.
- To read the promotions of an application, hold `ehos.application.deploy`,
  `ehos.application.register` or `ehos.release.approve` in the application.
- To ask for a promotion, hold `ehos.application.deploy` for the application in that production
  environment.
- To approve or refuse a promotion, hold `ehos.release.approve` in that production environment. To
  approve one of these promotions, also hold `ehos.application.register` there:
  - a promotion that changes the authority of the application;
  - a promotion that opens a capability of the application to AI assistants;
  - a promotion that lets a value start to leave the installation, when the value is personal data;
  - a promotion that lets an identifier leave as it is, when recipients knew it as a pseudonym.

## List the candidates and promotions of an application

`ehosctl promotions <app>` shows:

- for each production environment, the step that the newest attempt is at, as in the list above;
- if four eyes is on;
- the candidates, each with its id, its environment, its image, who deployed it, and its address;
- where each candidate came from, if EHOS knows it;
- the 50 newest promotions, each with its id, its state, who asked for it and who decided it.

If the person who decided a promotion also deployed the candidate or asked for the promotion, the
list marks the promotion `self-approved`. This occurs only when four eyes is off.

EHOS shows the step of a production environment only to a person who can deploy, register or
approve there. For anyone else, the command says so.

## List the promotions that wait for you

`ehosctl promotions --waiting` lists the promotions that you can approve, in each application,
the oldest first. If four eyes is on, the list does not show a promotion that you asked for or
whose candidate you deployed.

## Ask for a promotion

1. Find the id of the candidate with `ehosctl promotions <app>`.
2. Run `ehosctl promote <app> --candidate <id> --env <production>`.

The command prints the id of the promotion and its state, `requested`. Production does not change
until a person approves the promotion.

One request waits for each application in a production environment:

- If you ask again for the same candidate, EHOS gives back the request that waits.
- If you asked before for another candidate, your new request withdraws your older one.
- If another person's request waits, EHOS refuses yours as `already_requested`, exit 1. The
  command prints the id of that request. Read it with `ehosctl promotions show <id>`. To withdraw
  it and ask for yours, run the command again with `--replace <id>`. EHOS records the withdrawal as
  yours.

EHOS refuses the request as `would_be_refused`, exit 1, if production does not accept the
candidate now. The message gives each reason. A reason that starts with `publishes:` names a name
that another application in production reads and that the candidate stops publishing. To break
those applications on purpose, run the command again with `--break <reason>`. Only a person who
can approve the promotions of each of those applications can approve yours.

## Withdraw a promotion

Run `ehosctl promote --withdraw <id>`. You can withdraw a promotion that you asked for. With
`ehos.application.deploy` in that production environment, you can withdraw any promotion that
waits there. Production does not change.

EHOS also withdraws a promotion when its candidate stops being active. For example, a later
deployment replaces the candidate, or a person removes its ephemeral environment.

## Read the review of a promotion

Read the review before you approve or refuse a promotion. `ehosctl promotions show <id>` shows
the same parts as the review in the console, in this order:

1. What the approval promotes, on a line that starts with `·`: the image of the candidate, from
   its environment to production.
2. What you must know before you decide. For example, production changed after the request, or
   production does not accept the candidate now. A warning is a line that starts with `!`,
   yellow on a terminal, with the explanation under it. There are three warnings:
   - EHOS did not check what the candidate does.
   - EHOS could not check some points about the applications that read from it.
   - The candidate can reach a mail server of the installation.

   For a utility service, this part says what you confirm for a program with no contract. While
   the promotion waits, it lists the applications that ask to call the service in that production
   environment or have a service agreement for it, each with its service agreement, as
   `ehosctl services list` shows them. EHOS gives this list only to a person who can deploy,
   register or approve in that production environment. For a utility service that adds
   a host, this part also lists the applications that the approval agrees for, and the hosts
   that each application then reaches. For an application that starts to call a utility service,
   it lists the hosts of that service.
3. The record of the promotion: its id, its state, the address of the candidate, its image, its
   manifest, and where it came from. Each label is at the left edge, and the values are aligned.
4. What it changes in production, under its name: the current version, a link to the changes
   of the code on GitHub, and the changes of authority. For a utility service, which has
   no capability or role, it lists the hosts outside the installation that it adds or removes.
   While the promotion waits, it also lists each capability whose exposure to AI assistants,
   confirmation or guidance differs from production. For each one, it shows the guidance before
   and after, and if the contract or the domain opens the capability.
5. Under a heading of its own,
   [what the promotion changes for recipients](#what-a-promotion-changes-for-recipients).

EHOS shows the part about production only to a person who can deploy, register or approve in that
production environment. For anyone else, the review says so.

If you can decide the promotion now, the review ends with the commands under `Next:`. If nobody
can approve the promotion now, `Next:` gives only `ehosctl refuse`.

```text
Next:
  ehosctl approve 4c7a6b5e-… --installation office
  ehosctl refuse 4c7a6b5e-… --reason REASON --installation office
```

### What a promotion changes for recipients

A recipient is a system outside the installation that reads the views of applications in
production. A view is a read model that the contract of the application lets leave. While the
promotion waits, the review compares the views of the candidate with the views that production had
at the request. It shows each view that changes. Under it, the review shows each value that starts to
leave, no longer leaves, or leaves in another way:

```text
What it changes for recipients in production
- orders: already leaves the installation.
  Label: "Orders".
  Recipients will also read it as documents: each row with a title and the labels of its fields.
  1 value starts to leave as it is, with no mark. EHOS marks only what the contracts say of a value.
  - contact_email: starts to leave as it is. Personal data.
    Label: "Contact's email".
  - seller_id: leaves as a pseudonym of seller, no longer as it is.
    Label: "Seller".
  - note: starts to leave as it is. Free text: names inside it leave as they are.
    Label: "Note".
  - discount: starts to leave as it is.
    Label: "Discount".
```

The label is the text that the application gives to the view or the value. `ehosctl` cuts a label
that takes more than 60 columns of the terminal. So a label stays in one row of a terminal with 80
columns or more. `--json` gives the whole label.

A value leaves as it is or as a pseudonym. A pseudonym is a code that EHOS puts in place of the
value, the same one each time. A recipient can tell that rows are about the same person or thing, but
not which one. The review says whose pseudonym it is:

- For a person or a thing of the application, it gives the word of the contract, such as `seller`.
- For a person who signs in through EHOS, it says so. This pseudonym is the same in every application.
  So a recipient can join what the applications let out about that person. If such an identifier
  starts to leave as it is, a recipient can see who the person is, also in the rows of other
  applications.
- If the contract does not say what the identifier names, the review gives the mark for that.

Read the values that have a mark first:

| Mark | What it means |
| --- | --- |
| Personal data | The contract marks the value as data about a person, and lets it leave. |
| Free text | A person can type anything in it. EHOS removes no names from it. |
| This identifier | The contract does not say what it names. If it leaves as it is, it can identify a person. |

Then read the values that start to leave as they are with no mark. The review counts them for each
view. The count leaves out 2 kinds of value: one that takes the place of another value, and an
identifier that recipients know as a pseudonym. The line of each one says so. EHOS marks only what the
contracts say of a value, so a value with no mark can still tell something about a person.

The review also names a value that leaves as before, when the contract now marks it as personal
data, or no longer does.

An identifier can leave as it is when recipients knew it as a pseudonym until now. The review then
says so:

```text
  - customer_id: leaves as it is. Until now, recipients knew it as a pseudonym of customer. If you approve, a recipient can see whom or what it names.
    Label: "Customer".
```

Recipients can also know the identifier from another view, field or version of the application. The
value then starts to leave from this place:

```text
  - author_id: starts to leave as it is. From another view, field or deployment, recipients know it as a pseudonym of customer. If you approve, a recipient can see whom or what it names.
    Label: "Author".
```

EHOS looks for the pseudonym in every view of these versions of the application:

- the last version that was active in production and brought an export document that EHOS accepted;
- each version that people deployed to production after it, also one that failed.

EHOS does not look in earlier versions. It knows the identifier again by the person or thing that it
names, or by the same field of the same view. In these cases, EHOS does not know it again. The review
then shows it as a value that starts to leave, and says nothing of a pseudonym:

- The identifier leaves from another field or view, and none of these versions let out one of the same
  person or thing. For example, that person or thing has another name in the contract now.
- The view did not leave from these versions, and no other view let out such an identifier.
- The contract does not say what the identifier names, and the field has another name now.
- The contract does not say what the identifier names, and the view has another name now. Its read
  model, or the contract of the read model, has another name too.

So a recipient can still hold a pseudonym of such an identifier.

If a view stops, the review shows all its values, and how each one left.

Another read model can take the place of a view and keep its name. The review then shows 2 views of
that name: the old view, which stops, and the new view, which starts. Each one has all its values, so
that you can compare them:

```text
- orders: no longer leaves the installation. Another read model takes its place, under the same name.
  Label: "Orders".
  In the code, this view is the read model orders of the contract sales.
  - id: it used to leave as it is.
    Label: "Order".
  - customer_id: it used to leave as a pseudonym of customer.
    Label: "Customer".
- orders: starts to leave the installation. It is another read model than before, under the same name.
  Label: "Orders".
  In the code, this view is the read model orders_by_day of the contract sales.
  1 value starts to leave as it is, with no mark. EHOS marks only what the contracts say of a value.
  - id: as it is.
    Label: "Order".
  - customer_id: as it is. From another view, field or deployment, recipients know it as a pseudonym of customer. If you approve, a recipient can see whom or what it names.
    Label: "Customer".
```

This also occurs when the team of the application only gave the contract or the read model another
name. The same data can then leave as before. Personal data in the new view still counts as data that
starts to leave. If the contract no longer marks a value of the old view as personal data, only the
old view shows the mark. The old view does not show the other 2 marks. `--json` gives the contract and
the read model of every view.

Another value can take the place of a value in the same way, in a view that keeps its read model. It
is another value when one of these is different:

- its type in the contract, such as a list of words that becomes text;
- the person or the thing that it names;
- if the 2 values leave the same way: whose pseudonym they are, or the mark for free text or for an
  identifier.

There is one exception: if the old value left as a pseudonym and the new one leaves as it is, the
review shows one value, as above. In all other cases, it shows the old value and, right after it, the
new value:

```text
  - seller_id: it used to leave as a pseudonym of seller. Another value takes its place, under the same name.
    Label: "Seller".
  - seller_id: starts to leave as a pseudonym of company. It is another value than before, under the same name.
    Label: "Seller".
```

Read the new value as a value that starts to leave.

For some of these changes, the person who approves the promotion must hold both
`ehos.release.approve` and `ehos.application.register` in production. The review then names each
value that is a reason:

- personal data that starts to leave;
- an identifier that leaves as it is, when recipients knew it as a pseudonym.

The business description of the application leaves only with a view. It starts to leave with the first
view that leaves, and stops with the last one. The review says when it starts and when it stops:

```text
The business description of ledger starts to leave the installation from production. It is about the whole application. Recipients can also read each earlier change of it that EHOS recorded.
```

If you approve the promotion, you approve this too. The review does not show the description. While a
view leaves, recipients also read each later change of the description. The review does not name such
a change.

If the candidate has no export document, or EHOS refused it, no view and no business description
leaves with this version. The review says that no view leaves. If EHOS refused the document, the
review also gives the reasons. Recipients see that the export is paused, but not the reasons.

The review compares the export documents, not the contracts. A value can start to leave because its
contract no longer marks it as personal data. The review then shows it without that mark. To find such a
change, read the changes of the code.

Read them also to find a change that the review does not show. EHOS sees the same value if only these
change:

- its label, its unit, its limits, the words that it can be, or whether it can be empty;
- whether it is 1 value or a list of values;
- what it holds, if its type, its marks and the person or thing that it names stay the same. An example
  is one text in place of another.

The review shows nothing about recipients for a utility service. It also shows nothing if the EHOS
of the installation does not compare the views yet.

### An approval does not check the image

EHOS did not check that the image of the candidate does what its manifest says. A person tried
the candidate in its ephemeral environment. If you approve, you confirm that the candidate does
what it must do.

## Approve or refuse a promotion

1. Run `ehosctl approve <id>`. The command prints the review of the promotion, then an empty
   line, then the question.
2. Read the review.
3. Answer `y` to approve the promotion. Any other answer approves nothing.

The question comes after the whole review, on a line of its own:

```text
In production
Current version                sha256:c3c3c3c3c3c3…
Code changes                   https://github.com/example/ledger/compare/fedcba987654...0123456789ab
What it changes in authority   capabilities added: ledger.post

Approve promotion 4c7a6b5e-…? EHOS then deploys the candidate to production. [y/N]
```

When the command asks, it prints the review on standard error, with the question. When it does
not ask, as with `--yes` or in a job, it prints the review on standard output.

When you approve, EHOS deploys the candidate to production. The command then waits until the
deployment is active, for at most 10 minutes, and prints each state. If the deployment fails, the
command prints the failure and exits with code 1. To return when EHOS decides the deployment, give
`--no-wait`.

If the review says that you cannot approve the promotion, the command does not ask and sends
nothing. For example, production changed after the request, or four eyes is on and you deployed
the candidate. The review says what to do.

To approve without the question, as in a script, give `--yes`. Where nobody can answer, such as in
a job, the command approves nothing without `--yes`.

To refuse a promotion, run `ehosctl refuse <id> --reason <text>`. The reason has 1 to 1024
characters. The person who asked for the promotion reads it. Production does not change.

## JSON and exit codes

With `--json`, each command writes one JSON document with the fields that `ehosctl` reads.
`promotions <app>` writes `four_eyes`, `candidates`, `production`, `way` and `promotions`.
`promotions --waiting` writes `promotions`. `promotions show` writes `review`, with the keys that
EHOS gave. `promote` and `refuse` write `promotion`.

`approve --json` needs `--yes`. It writes `review`, the approved `promotion`, the id of the
`deployment` in production, and its last `state` and `failure`. When it waits, it also writes the
`outcome` and the `addresses`, as `deploy --json` does.

A process owner who holds only `ehos.release.approve` cannot read the deployments in production.
For this person, `approve` does not wait. It says so, and exits 0, because the approval is made.
With `--json`, the `outcome` is `not_followed`.

Some refusals have more fields beside `code`. `already_requested` has `waiting`, the id of the
request that waits. `would_be_refused` has `refusals`, the list of reasons.

If EHOS refuses the request, the command exits with the code of the refusal. For an id that EHOS
does not know, EHOS answers `not_found`, exit 1. For a person who cannot read the promotions, EHOS
answers `forbidden`, exit 3. [Output and exit codes](output.md) lists the codes.

## Next steps

- [Deploying](deploy.md): deploy a candidate to an ephemeral environment.
- [Builds](builds.md): deploy a build that the pipeline of the application registered.

## Background

- [eh-os D-105](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0105-production-is-reached-only-by-promoting-a-candidate-and-a-promotion-is-a-record-of-its-own-approved-by-the-application-s-process-owner.md):
  production gets a version only by a promotion.
- [eh-os D-132](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0132-a-promotion-is-refused-when-it-would-stop-publishing-a-name-another-application-in-that-environment-subscribes-to-read-from-the-graph-documents-its-deployments-carry.md):
  a promotion that stops publishing a name that another application reads.
- [eh-os D-128](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0128-four-eyes-on-promotions-is-off-unless-an-installation-turns-it-on-and-an-installation-that-had-it-keeps-it.md):
  four eyes on promotions.
- [eh-os D-146](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0146-a-build-is-a-record-of-its-own-registered-by-ci-with-the-commit-it-came-from-a-deployment-names-a-build-and-a-promotion-s-review-links-to-what-changed.md):
  the review links to what changed in the code.
- [eh-os D-175](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0175-a-utility-service-is-an-application-with-no-contract-deployed-to-environments-as-any-other-and-another-application-reaches-it-only-once-the-service-s-side-agrees.md):
  an approval of a utility service that adds a host also agrees for the applications that call it.
