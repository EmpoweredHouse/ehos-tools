---
status: accepted
date: 2026-12-27
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#1817]
---

# T-62 · `ehosctl db` cleans up on a stop in the VM, which takes SIGTERM from OTP and watches its parent, not in a fork of Burrito's launcher

## In short

A script starts `ehosctl db tunnel` in the background and stops it later with `kill`. The stop
reaches only a small starter program, which ends at once. The real `ehosctl` continues to run,
and the data session stays open until it expires. We decided that `ehosctl` itself sees a stop
in two ways: it takes the signal itself, and it sees that its starter program has gone. Then it
ends the data session and removes its files, as after Ctrl-C. We did not change the starter
program, because it is code of another project. Other commands of `ehosctl` still continue to
run after such a stop.

## Context and problem statement

`ehosctl` is a Burrito release ([`docs/research.md`](../research.md)). Burrito's launcher, the
process a shell's `$!` and a process manager hold, starts the VM as its child with stdout piped
(`deps/burrito/src/erlang_launcher.zig`, in `maybe_launch`) and installs no signal handler. So
`kill -TERM <launcher>` ends the launcher alone: on a built binary the VM went on with PPID 1. And
`kill -TERM <VM>` reaches OTP's `erl_signal_handler`, which calls `init:stop/0`: the VM exits 0
without the cleanup that `Ehosctl.Db` runs after its wait.

For `ehosctl db tunnel` and `ehosctl db connect` that cleanup matters. It ends the data session at
EHOS, closes the tunnel and removes the password file and the CA file
([#1817](https://github.com/EmpoweredHouse/ehos-tools/issues/1817)). `ehosctl db tunnel --json`
is made for scripts, and a script stops what it started with `kill $!`.

## Decision drivers

- `kill $!` on the launcher, SIGTERM on the VM and a whole group's SIGTERM each end in the cleanup.
- Nothing outside this repository to maintain.
- A stop while `ehosctl` cleans up, or a second stop, does not cut the cleanup short.
- Code a test can reach: every way out is a behaviour (T-20).

## Considered options

1. The VM handles the stop: it swaps its own handler into OTP's signal server and watches its
   parent's pid
2. A fork of Burrito whose launcher passes SIGTERM, SIGINT and SIGHUP on to the VM
3. Documentation alone: stop the whole process group, `kill -- -PGID`

## Decision outcome

Chosen option: **"The VM handles the stop"**, because it fixes `kill $!` with no outside code to
keep, and the commands that hold something open are the only ones that need it.

`Ehosctl.Stop.arm/0`, called by `Ehosctl.Db` before EHOS opens a session, starts a process that:

- swaps `Ehosctl.StopImpl.Handler` for `erl_signal_handler` in `erl_signal_server` with
  `:gen_event.swap_sup_handler/3`, so SIGTERM becomes a message, and a failure of the handler
  reaches the process and counts as a stop; SIGUSR1 and SIGQUIT keep OTP's behaviour;
- runs a shell loop that reads the VM's parent each second (`/proc/<pid>/stat` on Linux, `ps` on
  macOS) and ends when it changes, or when the VM is gone. A first parent of 1 is watched like any
  other, since the launcher is process 1 in a container. `kill -0 <launcher>` would not do: a
  launcher that ended stays a zombie, which `kill -0` finds, until its own parent reaps it;
- tells the command `{Ehosctl.Stop, :stopped}` on either, and gives OTP's handler back when the
  command ends: it adds `erl_signal_handler` again before it deletes its own, since a swap would
  keep the watcher as the handler's supervisor, and OTP would drop the handler with the watcher.

At a terminal, `Ehosctl.RunnerImpl` ends the program that waits under `script` (`sleep` or
`psql`) with SIGTERM to its process group, never `script` first, and SIGKILL after 5 seconds; then
`script` gives the terminal back, and the stop is left for the command.

The command ends its wait on that message and exits 143 after the cleanup, as a shell gives for a
program that SIGTERM stopped. The update notice stays silent after a stop.

### Consequences

- Good, because `kill $!` and a process manager's SIGTERM both end the data session at once.
- Good, because the handler stays from before the session opens until the VM halts, so a second
  stop, or one during the cleanup, does nothing.
- Bad, because other commands (`init`, `deploy`, `logs` …) still leave a VM running when only the
  launcher is killed. Arming the same stop in them, or a launcher that passes signals on in
  Burrito itself, would fix that; this repository keeps no fork of Burrito.
- Bad, because after `kill $!` the VM notices within about 1 second, and the shell sees the
  launcher's own death, not the VM's 143.
- Bad, because a stop that comes while EHOS opens the session is acted on only when that request
  returns, within its timeout.
- Bad, because SIGTERM to a whole process group while a wait runs at a terminal on macOS also ends
  `script`, which leaves the terminal raw; `stty sane` restores it. util-linux's `script` 2.41
  gives the terminal back on SIGTERM. Accepted in the plan's red team.
- Bad, because a launcher that ends before the command arms the stop looks like a launcher that is
  process 1, as in a container, so that stop is missed. The window is the VM's start, before the
  session opens; the session then lasts until its time to live, as without this decision.
- Neutral: the loop forks `ps` or `sed` and `sleep` once a second while a data session is open.

### Confirmation

- `Ehosctl.StopTest`: in a VM of its own whose parent is a shell, SIGTERM to the VM and the end of
  the shell are each a stop, and the loop ends with the VM; a VM whose parent is 1 from the start
  is not stopped until SIGTERM. Each case fails without its part, the last where an orphan's
  parent is 1 and not a subreaper, as on macOS.
- `Ehosctl.RunnerTest`: in a pseudo-terminal, a stop ends the program, also one that ignores
  SIGTERM or has not started yet, and the terminal is back in canonical mode.
- `Ehosctl.DbConnectTest`: a stop during the wait, before it, or while `psql` runs, ends the
  session, removes the files and exits 143.

## Pros and cons of the options

### The VM handles the stop

- Good, because all of it is code in this repository, tested by `Ehosctl.StopTest`.
- Good, because it also sees a stop that never reaches the VM as a signal: the launcher's end.
- Bad, because it fixes only the commands that arm it.
- Bad, because it swaps a handler of OTP's own signal server, an interface OTP documents but few
  programs use.

### A fork of Burrito

- Good, because every command would get SIGTERM in the VM, and the shell would see the VM's code.
- Bad, because the fork must follow Burrito's releases and its Zig toolchain, outside the
  repository's languages, and the maintainer will not keep one.
- Bad, because the VM would still need a handler for SIGTERM, since OTP's stops the VM with no
  cleanup: the fork adds to this option, it does not replace it.

### Documentation alone

- Good, because it costs nothing.
- Bad, because `kill $!`, the way a script stops what it started, would still leave the session
  open.

## More information

Decided under [#1817](https://github.com/EmpoweredHouse/ehos-tools/issues/1817), whose plan
holds the red team of these decisions and the two risks accepted there. Revisit when Burrito's
launcher passes signals on to the VM upstream, or when another command needs to clean up on a
stop.
