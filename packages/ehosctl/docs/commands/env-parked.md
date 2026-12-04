# Messages an application did not take

```sh
ehosctl env parked list staging
ehosctl env parked deliver staging office_sledger --sequence 3
ehosctl env parked drop staging office_sledger --all --yes
```

An application can fail to take a message of an event, for example after a defect in its code.
The server for events delivers the message 10 times, with more time between each delivery. Then
EHOS parks the message in the environment, so that the application takes the next messages. These
commands do what the console's environment page does for parked messages
([eh-os `docs/environments-api.md`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/environments-api.md),
"Messages an application did not take").

- **`list`** shows the parked messages of the applications that you can see in the environment:
  the number of each message, its application, event, durable consumer, id, and when EHOS parked
  it. EHOS does not show the content of a message. `list` also shows the messages that the stream
  dropped before EHOS could park them, the requests that EHOS has not done yet, and the number
  of messages that EHOS did not see in time to park. If EHOS cannot read the status of the
  environment, `list` says so.
- **`deliver`** asks EHOS to deliver a message again to its durable consumer alone. Correct the
  application first. If the application still does not take the message, EHOS parks it again
  after 10 more deliveries. The message keeps its id, so the application drops it if it took it
  already.
- **`drop`** asks EHOS to drop a message. The application does not get it. You cannot undo this,
  so `drop` asks first on a terminal. Give `--yes` to drop without a question. Without a terminal
  and without `--yes`, `drop` sends nothing.
- **`--sequence N`** names one message, as `list` gives its number. **`--all`** names each parked
  message of the durable consumer. Give one of the two.

EHOS does a request on its next pass. Run `list` again to see the result. A request needs
`ehos.application.deploy` on the application in the environment, and EHOS records each request
as `parked_message.deliver` or `parked_message.drop`. Without it, EHOS refuses the request,
`forbidden`, exit 3.
