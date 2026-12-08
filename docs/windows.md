# Try ehosctl on Windows in WSL 2

This page is for a developer on Windows who wants to use `ehosctl`. No Windows binary of `ehosctl`
is built. Run the Linux binary in WSL 2, the Linux that Windows runs in a light virtual machine.
Nobody has tested this route end to end yet. If a step fails, open an
[issue](https://github.com/EmpoweredHouse/ehos-tools/issues). The
[glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
defines the words of this page.

## Install ehosctl in WSL 2

Prerequisites:

- Windows 10 version 2004 or later, or Windows 11.
- Administrator rights.
- Hardware virtualization turned on in the firmware (BIOS or UEFI).

1. In PowerShell, as an administrator, install WSL 2 with Ubuntu 24.04:

   ```powershell
   wsl --install -d Ubuntu-24.04
   ```

   If Windows asks you to restart it, restart it. The Ubuntu terminal opens and asks for a new
   user name and password.
   CI tests `ehosctl` on Ubuntu 24.04, and mise installs a precompiled Erlang there.

2. In the Ubuntu terminal, install the file watcher that Phoenix uses on Linux:

   ```sh
   sudo apt update && sudo apt install -y inotify-tools
   ```

   Without it, Phoenix does not reload the page when a file changes.

3. Give git your name and email address. `init` makes the first commit of the project, and git
   stops without them:

   ```sh
   git config --global user.name "Your Name"
   git config --global user.email you@example.com
   ```

4. [Install mise](https://mise.jdx.dev/installing-mise.html) and activate it in your shell.

5. Install `ehosctl` with mise, as on Linux:

   ```sh
   mise use -g github:EmpoweredHouse/ehos-tools
   ```

   mise picks `linux_x64` on an x64 PC and `linux_arm64` on an arm64 PC.

6. Make Docker available in Ubuntu. Use one of these:

   - Docker Desktop for Windows, with its WSL integration turned on for Ubuntu-24.04.
   - Docker Engine, installed in Ubuntu as on any Ubuntu server.

   `docker info` in the Ubuntu terminal then shows the server.

7. Keep your projects in the Ubuntu home directory, for example `~/projects`. Do not put them on
   the Windows disk, under `/mnt/c`. WSL reads the Windows disk slowly, and the file watchers of
   Phoenix do not see the changes that Windows programs make there.

8. Run `ehosctl init shop` in that directory, as on Linux. Replace `shop` with the name of your
   application.

## If something does not work

The browser on Windows opens the application at `http://localhost:4000`. WSL 2 forwards the
connections to `localhost` on Windows into WSL. This is on by default. If `localhost:4000` does
not open, look in `%UserProfile%\.wslconfig`. Remove `localhostForwarding=false` from its `[wsl2]`
section, then run `wsl --shutdown` in PowerShell.

`ehosctl login` opens the sign-in page with `xdg-open`, which Ubuntu in WSL may not have. If no
browser opens, open the URL that `ehosctl login` prints in the browser on Windows. EHOS then sends
the browser back to `127.0.0.1` in WSL, which needs the same forwarding. If the browser cannot
reach `127.0.0.1`, turn localhost forwarding on as above. If it is on, run the same `ehosctl login`
command again, with the same address and options. ehosctl then listens on another port.

Ubuntu in WSL usually has no keychain that ehosctl can use. ehosctl then keeps the sign-in in a
file in your home directory that only you can read. With no keychain, `ehosctl server import`
cannot keep the state passphrase, and prints how to read it from the copy. Give the passphrase to
each command that needs it, such as `ehosctl server up` and `ehosctl doctor --installation <name>`.
In bash, the shell of Ubuntu, with the name of the installation in place of `<name>`:

```sh
(unset v; set +ax; IFS= read -rsp 'State passphrase: ' v && echo && EHOS_STATE_PASSPHRASE="$v" ehosctl server up --installation <name>)
```

`read -rsp` waits for you to paste the passphrase. It does not show it, and your shell does not keep
it in its history. The parentheses start a subshell, which ends with the command. No other
command of your shell gets the passphrase. `unset v` and `set +ax` keep the variable `v` out of the
environment of ehosctl and out of a trace. `IFS=` keeps the spaces at the start and end of the
passphrase.

An editor on Windows can open the project in WSL: Visual Studio Code does this with its WSL
extension.

## Background: why there is no Windows binary

- **ehosctl cannot give the terminal to a step.** `init` and `verify` run each step through an
  Erlang port. ehosctl reads what the step prints, and keeps its own stdin for the step, so that
  the step can ask a question. On Windows, the program of a port always gets pipes for stdin and
  stdout
  ([`erts/emulator/sys/win32/sys.c`](https://github.com/erlang/otp/blob/OTP-28.5.0.7/erts/emulator/sys/win32/sys.c)).
  A step that asks a question then waits for an answer that nobody can give.
- **x64 only.** Burrito has one Windows target, x64, and OTP publishes no Windows arm64 build.
- **The toolchain is not tested.** mise installs Erlang and Elixir on Windows from their official
  zips, and `mix` is `mix.bat` there. Nobody has run this end to end. Nobody has tried the
  generated project on Windows either: Phoenix with its asset tools, and `phx.gen.release`.

A Windows binary needs these changes:

- a solution to the first point;
- a `windows_x64` target;
- a `windows-2025` job in the `e2e` workflow of CI;
- `7z` on the build machine, which Burrito needs for Windows targets.

## Next steps

- [The golden path](golden-path.md): from an empty machine to a deployed application.
- [`ehosctl`'s README](../packages/ehosctl/README.md): the commands, and the notes for
  [Linux](../packages/ehosctl/README.md#linux), which apply in WSL too.
