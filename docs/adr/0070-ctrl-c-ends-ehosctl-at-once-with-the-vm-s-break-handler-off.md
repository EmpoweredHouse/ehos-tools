---
status: accepted
date: 2026-12-31
decision-makers: [Emil Wojtaszek]
consulted: [EmpoweredHouse/ehos-tools#2000]
---

# T-70 · Ctrl-C ends `ehosctl` at once, with the VM's break handler off, and a long command says before what to do after it

## In short

A person presses Ctrl-C while `ehosctl local up` installs EHOS. A menu of the Erlang runtime opens
in place of the shell. In a script, the same command stops with code 0, and the script reads it as
a success. We decided that Ctrl-C stops every `ehosctl` command at once, with code 130, as it stops
most programs. `ehosctl` cannot say anything after Ctrl-C. So before `up`, `upgrade` or `start`
installs EHOS, it says to run the same command again after Ctrl-C. The person gets the shell back,
a script sees a failure, and the next run finishes the install.

## Context and problem statement

`ehosctl` is a Burrito release ([`docs/research.md`](../research.md)). Burrito's launcher starts
the VM as its child, in the same process group, and installs no signal handler
(`deps/burrito/src/erlang_launcher.zig`, `launch`). Ctrl-C sends SIGINT to the terminal's
foreground process group: the launcher and the VM. The launcher ends. The VM runs OTP's break
handler, the default of `erl`, and prints its menu, `BREAK: (a)bort (A)bort with dump (c)ontinue …`,
which reads the terminal beside the shell. With no terminal, the menu reads the end of standard
input and the VM halts with 0. When the launcher had SIGINT ignored, as a shell does for a command
it starts in the background of a script, the launcher passes that 0 on
([#2000](https://github.com/EmpoweredHouse/ehos-tools/issues/2000)). Reproduced on a built macOS
binary of 0.79.0: no terminal and SIGINT ignored by the parent, exit 0 and the menu on stdout;
SIGINT not ignored, the launcher ends with SIGINT and the VM halts behind it.

OTP gives SIGINT to no handler of an application's own: `os:set_signal(sigint, handle)` raises
`badarg` on OTP 29, and `erl_signal_server` never sees it. The VM chooses only among the break
handler's modes, at boot (`erl`'s `+B`): the menu (default), `+Bc` (the menu with no shell),
`+Bd` (no handler: SIGINT keeps the disposition the VM inherited), and `+Bi` (SIGINT ignored).

`ehosctl local up`, `upgrade` and `start` install EHOS through Helm under the installation's Lease
([T-58](0058-every-ehosctl-command-that-installs-ehos-s-chart-holds-one-lease-of-the-installation-renewed-while-it-runs.md)).
Every program a port starts runs in a session of its own (`erl_child_setup` calls `setsid()`), so
SIGINT from the terminal never reaches Helm. The next run already refuses while the Lease holds,
and while Helm's revision is pending until Helm's longest run has passed, and then ends the change
that stopped (eh-os D-268). The flag in `vm.args` applies to every command.

## Decision drivers

- Ctrl-C gives the shell back, and a stopped command exits non-zero, with and without a terminal.
- No command handles Ctrl-C worse than today: `psql`, the wait of `db tunnel`, the questions of
  `age`, the questions `ehosctl` asks itself.
- The guard against a Helm that still runs, and the Lease, stay as T-58 and eh-os D-268 made them.
- Nothing outside this repository to maintain (T-62 refused a fork of Burrito for the same reason).

## Considered options

1. `+Bd`: SIGINT ends the VM as it ends most programs; a long command says before what to do after
   Ctrl-C
2. `+Bi` and every command watches its parent: the VM ignores SIGINT, Ctrl-C ends the launcher
   alone, and each command notices that within a second, cleans up and says what to do

## Decision outcome

Chosen option: **"`+Bd`"**, because it is one flag, gives the behaviour a person expects of a
program on Unix, and keeps every guard that a stopped install relies on.

`rel/vm.args.eex` gives `+Bd`. SIGINT then keeps the disposition the VM inherited: by default it
ends the VM, which a shell reports as 130, the code the launcher also ends with; a SIGINT that the
parent ignores stays ignored, as the shell meant. `Ehosctl.Local.Installing`, which `up`, `start`
and `upgrade` install through, prints once the Lease is held and before the cluster changes: "If
you stop this with Ctrl-C, run the same command again to finish it." The same command ends the
change that stopped: `up` and `start` with its own release, `upgrade` with that release or a later
one.

What Ctrl-C does now, by where it comes:

- **A question of `ehosctl`** (`Ehosctl.Terminal.confirm/1`): the VM ends, 130. The terminal stays
  in canonical mode with echo, since `ehosctl` changes neither; it reads no hidden input at a
  terminal (`Ehosctl.SecretInput`).
- **`psql`, the wait of `db tunnel`, a question of `age` or `ssh-keygen`**: these run under `script`, which puts
  the terminal in raw mode, so Ctrl-C is a key for the program, as before. The VM gets no SIGINT.
- **A step that runs a program through a port** (Helm, kubectl, k3d, mise): the VM ends; the
  program, in its own session, goes on until it ends or writes to the pipe of the ended VM. The
  Lease expires 120 seconds after its last renewal; the next install refuses until then, and while
  Helm's revision is pending, as after a SIGKILL.

### Consequences

- Good, because Ctrl-C gives the shell back at once, with no menu, and a script sees 130.
- Good, because the stop after Ctrl-C is the stop after SIGKILL, which the e2e of `ehosctl local`
  already holds: the Lease and the refusal of a pending revision are unchanged.
- Good, because a command in the background of a script keeps SIGINT ignored, as every C program
  without a handler does.
- Bad, because nothing runs after Ctrl-C: no `after` frees the Lease, and the next install of
  `local` refuses for 2 minutes at most. Mitigation: the refusal names the time, and the hint said
  before tells the person to run the command again.
- Bad, because SIGINT to `db tunnel` or `db connect` outside `script`, such as `kill -INT` or
  Ctrl-C while EHOS opens the session, ends `ehosctl` without its cleanup: the session lasts until
  it expires, and its files stay. Before, the break menu did the same and exited 0. SIGTERM still
  cleans up (T-62), and `docs/commands/db.md` says to use it.
- Bad, because a script that starts `ehosctl` in the background and sends it SIGINT stops nothing:
  the shell ignored SIGINT for it. Before, the break menu ended it with 0. The e2e of `local`
  resets the disposition with `env --default-signal=INT`.
- Bad, because a SIGINT to the process group while `script` runs a program at the terminal, such
  as from `kill -INT` or an editor's stop button, ends the VM and not `script`, which runs in a
  session of its own. Under `foreground/3`, `script` dies at its next write to the launcher's
  ended pipe and leaves the terminal raw. Under `foreground_on_stderr/3`, as the wait of
  `db tunnel --json`, `script` writes to the terminal and runs on, reading it, until its program
  ends. Ctrl-C typed at that terminal is a key and does neither. `docs/commands/db.md` says to
  close the terminal or end `script`, then run `stty sane`. Behind the break menu, `script` ran on
  the same way.
- Bad, because eh-os's reference traffic tool ends the `db tunnel` it started with SIGINT, and
  expects the data session to end. It did not end behind the break menu either; SIGTERM ends it
  (T-62). Filed as [eh-os#3092](https://github.com/EmpoweredHouse/eh-os/issues/3092).
- Neutral: the temporary directories that `ehos_platform` renders Secrets and values into for
  Helm (`EhosPlatform.TmpDir`) stay after Ctrl-C, readable by the user alone, until a later command
  removes those older than a day. The break menu left them too.
- Bad, because a program `ehosctl` started, such as `mise` in `init` or Helm in `local up`, can
  outlive Ctrl-C. That was true before too, behind the menu.
- Neutral: `+Bd` also turns off the menu for a person who wanted it to inspect a hung VM; SIGQUIT
  still ends the VM, and SIGUSR1 still halts it with a message.

### Confirmation

- `Ehosctl.VmArgsTest`: a VM with the flags of `rel/vm.args.eex` and empty standard input ends
  with 130 on SIGINT and prints nothing; one whose parent ignores SIGINT halts by itself with its
  own code. Each fails without `+Bd`, with 0 and the menu.
- `Ehosctl.LocalTest`: `up`, `start` and `upgrade` print the hint before they install, and not
  when they refuse once the Lease is held.
- The `e2e-local` job of `.github/workflows/ci.yml`, step "A second cluster, with ehosctl local up
  killed twice": SIGINT to the process group of the real binary during Helm, with a standard
  input that stays open, ends the launcher with 130 and the VM within 10 seconds, with no
  `BREAK:` in its output, after it printed the hint; the next `up` then finishes the install.
  The launcher alone would end with 130 under the break menu too, so the step checks the VM.

## Pros and cons of the options

### `+Bd`

- Good, because it is one line, tested in the VM and on the binary.
- Good, because the shell sees the VM's end and the launcher's at the same moment.
- Bad, because the command cannot say anything after Ctrl-C, or clean up.

### `+Bi` and every command watches its parent

- Good, because each command could clean up and say what to do after Ctrl-C, and free the Lease
  once it knows that no Helm runs.
- Bad, because the shell gets its prompt back when the launcher ends, and the command's words come
  a second later, under the prompt.
- Bad, because every command, `ehosctl --version` too, would fork a shell loop that reads its
  parent each second, and a command that forgot to handle the stop would run on unseen.
- Bad, because it widens T-62 to every command, more code for the same guards.

## More information

Decided under [#2000](https://github.com/EmpoweredHouse/ehos-tools/issues/2000), with the
maintainer, before the change was built. Revisit when OTP lets an application handle SIGINT,
when Burrito's launcher passes signals on to the VM, or when every command watches for a stop
([#1821](https://github.com/EmpoweredHouse/ehos-tools/issues/1821)): then `+Bi` would make Ctrl-C
the launcher's end, which that stop sees, so a command could clean up, at the cost of its words
coming after the shell's prompt.
