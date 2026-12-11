# Run hashd in the background

## Run the server in the background

On a machine that runs its own server, the installer first registers the
server as your user service `hashd`, so it starts at boot and is started again
when hashd-server or the Temporal sidecar exits on its own: a systemd user
service with lingering on Linux and WSL2
(`~/.config/systemd/user/hashd.service`, which keeps running after you log
out), and on macOS a launchd agent (`~/Library/LaunchAgents/hashd.plist`) that
runs only while you are logged in. It covers the Temporal sidecar, hashd-server
with its local runner, the web UI, and the Telegram bot of every project with a
bot token. A client paired to a server elsewhere never registers one. Its
output is appended to `<ops root>/server/hashd.log` (for example
`~/.hashd/server/hashd.log`), and `hashd status` shows whether it is installed
and running and where that file is. With the service installed, `hashd start`,
`hashd stop` and `hashd restart` start, stop and restart it, with the same
restart hold, wait and upgrade backup; after `hashd stop` it stays stopped
until the next `hashd start`, `hashd restart`, boot or login.
When registering needs an administrator or a machine setting (lingering, or
systemd on WSL2), the installer stops with that exact step before it restarts
anything ([Server and runner services](TROUBLESHOOTING.md#server-and-runner-services)).
An install run as root, or on Linux without systemd, registers no service,
prints why, and still starts the server.
The service sees only its own environment: the `PATH` and
`XDG_CONFIG_HOME` of the shell that ran the installer, not your login shell's
other variables. Give agents
anything else they need with `hashd project env set`.
At each start the server, and every runner, also asks your login shell for its
`PATH` and appends the folders it searches that the service's own `PATH` lacks,
so a tool installed later into a new folder (such as `~/go/bin`) is found after
`hashd restart`; its own entries and their order are kept, and if the shell
cannot be read (one read, bounded by `timeouts.cli.login_shell_path_read`) it
says so once in its log and starts with what it has.
`hashd doctor` shows the search path in use (**search path**).

To leave the server out of your service manager, install with
`--without-service`. `hashd service install` registers it later, and `hashd
service uninstall` (after `hashd stop`) removes it.

## Run the runner in the background

`hashd runner start` starts the runner in the background and `hashd runner
stop` stops it, but neither brings it back after a reboot. To keep a runner
running, install it as a service. As the runner user, after connecting:

```bash
hashd runner service install
```

On Linux and WSL2 this writes the systemd user unit `hashd-runner`
(`~/.config/systemd/user/hashd-runner.service`), turns on lingering for the user
so the unit starts at boot and keeps running after logout, enables it and starts
it. The unit runs `hashd runner start --foreground` with the `hashd` binary that
ran the command, this runner's storage (`HASHD_OPS_ROOT`, or `~/.hashd`) as an
absolute path, the server the runner is connected to, and the `PATH` of the
shell that ran the command: run it from a
shell where git and the agent CLIs are found, since the unit does not read your
shell's profile. A runner `hashd runner start` started in the background is
stopped first, so two never run. Run the command again after changing any of
these (connecting the runner to another server included), or to repair the
registration: it replaces the unit with one correct one.
A unit named `hashd-runner` written by hand is replaced the same way.
On macOS the service is the launchd agent `hashd-runner`
(`~/Library/LaunchAgents/hashd-runner.plist`), which runs only while its user
is logged in, so a Mac runner must stay logged in.

The runner's output is appended to `<storage>/runner/runner.log` (for example
`~/.hashd/runner/runner.log`), the same file `hashd runner start` names, and the
command prints its path. With the service installed, `hashd runner start` and
`hashd runner stop` start and stop the service instead of a background process.
`hashd status` on the runner's machine says whether the runner is running,
whether it is installed as a service, and where its output is.

When installing stops on a step only an administrator or a machine setting can
give, see [Server and runner services](TROUBLESHOOTING.md#server-and-runner-services).

A refused credential or a release that does not match the server's stops the
runner with a Diagnostic, as in the foreground, and systemd starts it again
every 10 seconds, so a server that is not yet up at boot is reached once it is.
Read why it stops in the output file; once it is fixed, the next restart picks
it up.

To remove the service:

```bash
hashd runner service uninstall
```

It stops the service and removes its unit, and succeeds when none is installed.
