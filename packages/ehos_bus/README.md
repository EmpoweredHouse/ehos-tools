# ehos_bus

An application on EHOS sends events to other applications and takes events from them through a
bus proxy of its own. This package is the part of the application that talks to that proxy. The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
and the
[glossary of ehos_contract](https://github.com/EmpoweredHouse/ehos_contract/blob/main/packages/ehos_contract/docs/glossary.md)
define the words of this page.

`EhosBus` is an adapter of `ehos_contract`'s `EhosContract.Bus`. The relay of the engine gives it
the events that a contract publishes, and it sends them to the proxy. The inbox of a contract gets
from it the events that the contract subscribes to. The proxy holds the credential for the events
server and checks each message against what EHOS approved for the application. So the application
holds no credential and names no subject of the events server.

The template of `ehos_app` configures an application to use this package from the first release of
`ehos_app` that pins it.

## What it does

| Module | For |
| --- | --- |
| `EhosBus` | The adapter. `publish/2` sends a batch to the proxy. `consumer/2` takes the messages of a durable consumer and acknowledges each message after the inbox commits it. |
| `EhosBus.Error` | The error that the adapter raises when the proxy refuses a request with `4xx`. A new try gets the same answer. |
| `EhosBus.Proxy` | The three calls of the proxy: publish, fetch and acknowledge. |
| `EhosBus.ProxyImpl` | The three calls over HTTP, with `Req`. |

If the proxy answers `503`, another `5xx`, or does not answer, the adapter tries again later. A
message that the handler does not acknowledge comes again after the acknowledgement wait of the
events server, 30 seconds on EHOS. If the proxy refuses a poll with `4xx`, the adapter writes an
error to the log and asks again after 30 seconds. The other names of the consumer go on.

## Depending on it

Tags `ehos_bus-vX.Y.Z` release the package, each with a GitHub release. Its `CHANGELOG.md` tells
what each release changed. The package is not on Hex: a project depends on the commit that a tag
names, from this repository's subdirectory.

```elixir
{:ehos_bus, "~> 0.1.0",
 github: "EmpoweredHouse/ehos-tools",
 sparse: "packages/ehos_bus",
 ref: "<the commit ehos_bus-v0.1.0 names>"}
```

It needs `ehos_contract` and `Req`. The project's own `ehos_contract` must have `override: true`,
so that the project's pin of `ehos_contract` is the one it builds.

## Configure the adapter

EHOS gives the address of the proxy to the application as `EHOS_BUS_URL`, only when the
application publishes or subscribes. Set the adapter in `config/runtime.exs`, in the block for
production:

```elixir
if bus_url = System.get_env("EHOS_BUS_URL") do
  config :ehos_contract, bus: {EhosBus, url: bus_url}
end
```

If production has no address, no bus is configured. The relay of the engine then keeps its
position and publishes nothing, and the engine writes a warning at start. No event is lost.

On a developer's computer and in tests, use `EhosContract.Bus.Local`, which keeps the events in
memory.

The options of `EhosBus` are in its documentation. The defaults are correct for EHOS.

## Test a caller

An application's tests use `EhosContract.Bus.Local`, not this package.

The tests of this package run `EhosContract.Bus.Suite` through the adapter, over HTTP, against a
proxy of the tests that keeps the messages in memory. The CI of eh-os runs the same suite through
a proxy of EHOS and the events server.

## Background

- [eh-os D-206](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0206-events-between-applications-travel-over-nats-jetstream-which-the-chart-installs-through-a-bus-proxy-of-each-application-s-own-that-holds-its-credential-and-checks-what-it-publishes.md):
  events between applications go through a bus proxy of each application.
- [eh-os D-210](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0210-an-application-s-adapter-talks-to-its-bus-proxy-in-json-over-http-under-v1-with-a-batch-to-publish-a-long-poll-per-durable-consumer-and-an-opaque-acknowledgement.md):
  the HTTP interface of the proxy.

## Next steps

- [The bus proxy's HTTP interface](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/bus-proxy.md)
  gives each call, each answer and each refusal.
- [`EhosContract.Bus`](https://github.com/EmpoweredHouse/ehos_contract/blob/main/packages/ehos_contract/lib/ehos_contract/bus.ex)
  tells what an adapter promises to the engine.
