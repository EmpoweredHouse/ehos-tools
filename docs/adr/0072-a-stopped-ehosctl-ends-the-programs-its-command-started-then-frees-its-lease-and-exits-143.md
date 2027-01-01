---
status: proposed
date: 2027-01-01
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1821]
---

# T-72 · A stopped `ehosctl` ends the programs its command started, then frees its Lease and exits 143

## In short

A script stops `ehosctl install` with `kill`. Today the command seems to stop, but the install
goes on where nobody sees it. Helm, the tool that installs EHOS, runs on too. The next install is
refused until the hidden one ends. We decided that every command answers a stop in the same way.
`ehosctl` stops the command, asks each program that the command started to end, and waits for it.
It waits 10 seconds for most programs, and up to 30 minutes for OpenTofu, which must save the
state of a server. Then it frees the hold on the installation and exits with code 143. The next
command can start at once.

## Context and problem statement

`ehosctl` is a Burrito release. Its launcher starts the VM as its child and passes on no signal,
so `kill $!` in a script ends the launcher alone, and the VM runs on with its parent gone. A
SIGTERM to the VM itself ends it through OTP's handler, with no cleanup
([#1821](https://github.com/EmpoweredHouse/ehos-tools/issues/1821)).
[T-62](0062-ehosctl-db-cleans-up-on-a-stop-in-the-vm-which-handles-sigterm-and-watches-its-parent.md)
made `Ehosctl.Stop`, which turns SIGTERM, and the end of the launcher, into a message to a process
of the command. Only `db tunnel`, `db connect` and `server backup` use it.

Every other command leaves what it started:

- `install`, `upgrade` and `local up` go on in the orphaned VM, whose renewer keeps the
  installation's Lease
  ([T-58](0058-every-ehosctl-command-that-installs-ehos-s-chart-holds-one-lease-of-the-installation-renewed-while-it-runs.md)),
  so the next install is refused until the hidden one ends.
- Every program a port starts gets a session of its own from `erl_child_setup`, which calls
  `setsid()`. A signal to the process group of `ehosctl` does not reach Helm, OpenTofu, kubectl
  or a step of `init`.

A message does not reach a command that waits for a program: `EhosPlatform.CommandRunnerImpl`
runs Helm, OpenTofu and kubectl through `System.cmd/3`, which reads nothing else until the program
ends, up to 31 minutes for Helm.

OpenTofu 1.13 ends gently on its first SIGTERM or SIGINT: it starts no other operation, waits for
the ones its providers run, and saves its state. A second signal ends it at once, and it warns that
data may be lost. Its providers run in its process group. Helm 4.3's `install` and `upgrade` cancel
their operation on SIGTERM, and mark the release failed (`pkg/cmd/install.go`, `upgrade.go`).

## Decision drivers

- A stop must not leave a program that writes to an installation after its Lease is freed: the
  Lease is freed only once no program the command started runs (T-58).
- OpenTofu must never lose the state of a server that costs money.
- One answer for every command, which a new command gets without thinking of it.
- `ehos_platform`, which other work changes at the same time, should not change.

## Considered options

1. One answer in the VM for every command: the command is suspended, its programs are ended, the
   Lease is freed, and the VM exits 143.
2. Each command answers for itself: every `System.cmd/3` in `ehos_platform` becomes a port that
   reads a stop, and each command checks for a stop between its steps and unwinds.

## Decision outcome

Chosen option: 1, one answer in the VM.

`Ehosctl.Application` starts `Ehosctl.StoppingImpl` before the command. It arms `Ehosctl.Stop`,
which now tells a stop to the last process that armed it and still lives, so a command that
answers a stop itself, such as `db tunnel`, takes it over while it runs. On a stop, the answer:

1. suspends the command's process and the tasks that name it among their callers, but not a
   process that keeps what the command holds, the Lease's renewer;
2. sends SIGTERM to the process group of each program a suspended process started, found through
   `Port.list/0`: to the program that `script` runs, where the program is `script`, so that
   `script` gives the person's terminal back; and to OpenTofu's own process, once, not its group;
3. waits up to 10 seconds for the programs but OpenTofu, then sends SIGKILL to the group of each
   that still runs and waits up to 5 seconds for it to end, and waits up to 30 minutes for
   OpenTofu, and says so;
4. frees the Lease through its holder, `Ehosctl.InstallLease`, which tells the answer when it takes
   and frees it, once no program runs; an OpenTofu that still runs after 30 minutes is left
   running, said with its process id, and the Lease is left to expire, as it is when a program
   still runs 5 seconds after SIGKILL;
5. exits 143.

The two limits, and OpenTofu's one signal with no SIGKILL, were settled with the user on
#1821.

### Consequences

- Good, because `kill` on `install`, `upgrade` or `local up` ends Helm within seconds and frees
  the Lease, so the next command does not wait for it. Helm marks its change failed, which the
  next command ends with no wait for a Helm that may still run.
- Good, because every command, also a new one, has the same answer, and `ehos_platform` does not
  change.
- Good, because OpenTofu gets one SIGTERM and never SIGKILL from `ehosctl`, so its state is saved.
- Bad, because a command says nothing of its own after a stop: it is suspended. The answer prints
  one line for every command. Mitigation: `local up`, `upgrade` and `start` say before they install
  to run the same command again (T-70).
- Bad, because a stop of a command that runs OpenTofu can take up to 30 minutes. An OpenTofu that
  runs longer goes on without `ehosctl`, and the person must wait for it before the next command.
- Bad, because `:erlang.suspend_process/1` is meant for debugging. It is used here only on the way
  to exit, and on processes that no other process waits for, but the renewer and the answer.
- Bad, because a program that gives itself another process group, or a program of a process that
  does not name the command among its callers, is not found. None of ehosctl's does today.
- Bad, because a stop while the command takes the Lease, before it tells the answer, leaves the
  Lease to expire after 2 minutes.
- Bad, because a Helm that does not end within 10 seconds gets SIGKILL and leaves its revision
  pending, and the next command then refuses until Helm's longest run has passed, as after Ctrl-C.
- Neutral, because SIGKILL, which no process catches, still leaves what it left. A second change
  will let the next command see from a record of each Helm that it has ended (#1821).
- Neutral, because Ctrl-C keeps T-70: it ends `ehosctl` at once with 130, and Helm can run on.

### Confirmation

- `Ehosctl.StoppingTest` starts a command in a VM of its own, stops it with SIGTERM, and checks for
  each kind of program: one that the platform runs, a step that `Runner.streamed/5` streams, a
  program that ignores SIGTERM, the program of `Runner.foreground/3` under `script`, an OpenTofu
  that saves its state, and one that runs past the wait. It checks that what the command holds is
  freed once its program ended, and that a command that arms its own answer gets the stop.
- `Ehosctl.StopTest` keeps T-62's checks of `Ehosctl.Stop`.
- The `e2e-local` job of `.github/workflows/ci.yml`, its step "A second cluster, with ehosctl
  local up killed twice", sends SIGTERM to the launcher of the real binary during Helm, and fails
  unless the VM and Helm end within 60 seconds, the answer's line is printed, the Lease has no
  holder, and Helm left no revision pending. A Helm that had not ended within 10 seconds would have
  got SIGKILL and left its revision pending, so the step fails then too. The launcher's status is
  its own death by the signal, and the VM's cannot be read once its parent is gone, so only
  `Ehosctl.StoppingTest` checks 143.

## Pros and cons of the options

### One answer in the VM

- Good, because it is one module, and every command gets it.
- Good, because no step runs after a stop: the command is suspended, so it starts no program.
- Bad, because the command cannot say what to do next after a stop.

### Each command answers for itself

- Good, because each command can say what it did and what to do next.
- Bad, because it changes every call of a program in `ehos_platform` and every long command of
  `ehosctl`, and a command that forgets a check goes on after a stop.

## More information

Decided under [#1821](https://github.com/EmpoweredHouse/ehos-tools/issues/1821), the first of its
two pull requests. The second records each Helm's process id and start time, so that the next
command can prove that a Helm killed with `ehosctl` has ended.
