# AI assistant clients

People can sign in to EHOS from an AI assistant, such as claude.ai or Claude Code, only when the
installation lists the client of that AI assistant. These commands list, add and remove such
clients. They do what the AI assistant clients page of the console does, through the API that
[eh-os `docs/installation-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/installation-api.md)
describes. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

```sh
ehosctl assistant-clients
ehosctl assistant-clients add claude
ehosctl assistant-clients add https://claude.ai/oauth/mcp-oauth-client-metadata
ehosctl assistant-clients add https://claude.ai/oauth/claude-code-client-metadata --on-computer
ehosctl assistant-clients remove https://claude.ai/oauth/mcp-oauth-client-metadata
```

An AI assistant client is named by a URL. At that URL, the provider of the AI assistant publishes
a short document about its client: its name and the addresses that receive a sign-in. EHOS reads
the document when a person signs in, and refuses the sign-in when the document is not correct.

## What you need

- The host of the URL in the chart value `governance.assistants.clientHosts` of the installation.
  EHOS reaches only these hosts. See the
  [guide of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/INSTALLING.md#allow-an-ai-assistant).
- `ehos.assistant_client.manage` at the whole platform. Only `ehos.administrator` grants it.

## Add a known AI assistant

EHOS knows some AI assistants and the URLs of their clients:

| Name | AI assistant | Kind |
| --- | --- | --- |
| `claude` | claude.ai | web |
| `claude-code` | Claude Code | program on the computer |
| `chatgpt` | ChatGPT | web |

Run `ehosctl assistant-clients add NAME`, for example `ehosctl assistant-clients add claude`. EHOS
lists the URL of that AI assistant, with its kind. Do not give `--on-computer` with a name:
`ehosctl` refuses it.

By default, the chart of EHOS names the hosts of these AI assistants. If the installation does not
name the host of the AI assistant, EHOS refuses it. The operator must
add the host to the chart value `governance.assistants.clientHosts` first.

## Add a client by its URL

Run `ehosctl assistant-clients add URL`. The URL must use `https` and port 443, and have a path.

If the AI assistant is a program on the person's computer, such as Claude Code, give
`--on-computer`. Such a program receives the sign-in on a port of the computer, so EHOS accepts any
port there. Any program on that computer can use the same URL. EHOS tells the person this at each
sign-in.

An AI assistant sends what it reads in an application to its provider. Add a client only when your
company accepts that.

## List the clients

`ehosctl assistant-clients` lists each client with its URL, its kind, the person who listed it, and
when. After the clients, it shows the AI assistants that EHOS knows and that are not listed, with
their names, and if the installation names their hosts. `--json` gives the fields that `ehosctl`
knows, as EHOS gives them: `assistant_clients`, and `known_assistants` when EHOS gives it.

If `ehosctl` cannot read the list of known AI assistants, it shows the clients and a warning.
`--json` then gives no `known_assistants`, and gives the warning in `warnings`. If EHOS is newer
than `ehosctl`, [install a later version of `ehosctl`](../../README.md#installing).

## Remove a client

Run `ehosctl assistant-clients remove URL`. People can no longer sign in from the client, and
EHOS ends each sign-in from it within 10 minutes. `ehosctl` asks first. `--yes` removes without a
question. You can add the client again later. A person must then sign in again.

## Next steps

- [Signing in](login.md)
- [Role bindings](role-bindings.md)
