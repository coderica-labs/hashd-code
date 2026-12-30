# Add a runner

A runner runs a server's stories on another machine. Add one in this order;
it ends with the runner running as a service.

## 1. Register the runner

From Network access, choose **Add a runner**, or register it from the CLI:

```bash
hashd runner add build-box
```

With no access flags (or `--access private`), the runner is private to you: it
runs only your work, from any project you can work on. A server administrator
can also register:

- `--access anyone`: accepts any project's work (Anyone).
- `--project <name>` (repeatable): accepts only those projects' work (These
  projects).
- `--owner <email>` (optionally with `--access private`): private to that
  active user instead of yourself.

Do not combine `--project` with `--access` or `--owner`, or `--access anyone`
with `--owner`. In every level the work's owner must still have access to its
project; runner access never grants project access.

The server decides whether a runner may be added and which projects it may
execute. To change the access level later, see
[Change a runner's access](REMOTE.md#change-a-runners-access).

## 2. Prepare a WSL2 host

Skip this step unless the runner machine is WSL2. hashd treats WSL2 as Linux.
A runner there needs:

- **Its storage on the Linux filesystem.** Set `HASHD_OPS_ROOT` to a path on the
  distro's own ext4 filesystem, never under `/mnt/<drive>`. The Windows drives
  are DrvFs mounts, which are slow and by default keep no POSIX permissions,
  and the runner's storage depends on them (its saved connection is 0600, a
  stage's file secrets 0400). hashd warns about a project repository on such a
  mount for the same reason.
- **Landlock ABI 3 or later** for the stage fence. Agent stages need the fence
  by default (`stage_isolation.require_ops_fence`). hashd asks the kernel for
  its Landlock ABI itself, so `/sys/kernel/security/lsm`, which WSL2 does not
  mount, is not needed to tell. `hashd runner show <runner>` reports it in the
  `fence` setup check: the driver and the kernel's ABI when the fence works,
  or why it cannot be applied. Microsoft's WSL2 kernel
  6.6.114.1-microsoft-standard-WSL2 reports ABI 3.
- **systemd**, for `hashd runner service install` (step 5): turn it on as
  [Server and runner services](TROUBLESHOOTING.md#server-and-runner-services)
  shows. Without it, the command stops and names those steps. The service runs
  only while the distro's WSL instance runs; neither the service nor lingering
  keeps the instance running. When the instance stops (`wsl
  --shutdown`, a Windows restart, or WSL stopping it), the runner disconnects,
  and it reconnects once the distro and the unit start again. What happens to
  its work is described under [Upgrade a server and its runners](REMOTE.md#upgrade-a-server-and-its-runners):
  work waiting for the runner keeps waiting, and a stage running on it is
  stopped and can end as failed.

**What the fence does not hide.** The fence keeps a stage out of hashd's own
storage; it does not confine the stage to its checkout. On a default WSL2
distro, an agent can therefore read your Windows files under `/mnt/c` and start
Windows programs through interop. A distro that runs only the runner can turn
both off in `/etc/wsl.conf`:

```ini
[boot]
systemd=true

[automount]
enabled=false   # no /mnt/c: Windows files are out of reach, for you too in this distro

[interop]
enabled=false   # no Windows programs from Linux: explorer.exe and code . stop working here
```

Run `wsl --shutdown` from Windows for the change to take effect. Each setting
trades a convenience of that distro for isolation. Keep the repositories and
the runner's storage inside the distro.

## 3. Install hashd as the runner user

On every remote runner, run the installer as the user who will run the runner,
without `sudo`:

```bash
curl -fsSL https://raw.githubusercontent.com/coderica-labs/hashd-code/main/install.sh | bash -s -- --without-service --without-start
export PATH="$HOME/.local/bin:$PATH"
```

This installs hashd into `~/.local/bin` without registering or starting a local
server service. Keep using this shell to connect and install the runner service
in steps 4 and 5. The user-owned binary must come before any system copy on
PATH: otherwise a copy in `/usr/local/bin` can be selected instead. Service
installation saves this shell's PATH for subsequent service starts, as shown
in step 5.

A standard installer-managed, user-owned installation avoids the ownership
refusal that a root-owned `/usr/local/bin/hashd` can cause when the runner user
tries to upgrade it. Self-upgrades still require an eligible installation and
the existing authorization and protection checks; see
[Upgrade a server and its runners](REMOTE.md#upgrade-a-server-and-its-runners).

Fleet agent updates also run as the runner user, without `sudo`, so agent CLI
installations must be writable by that user. For npm installations of Claude
Code or Codex, set the global prefix to `~/.local` before installing the agent:

```bash
npm config set prefix "$HOME/.local"
```

Their executables then use the same `~/.local/bin` PATH entry. A root-owned
global installation under `/usr/local/lib/node_modules` can instead fail Fleet
updates with a permission error.

## 4. Connect

Run the returned link on the runner machine:

```bash
hashd runner connect '<join-link>'
```

For a shared terminal, `hashd runner connect -` reads the link from stdin,
keeping it out of shell history and process arguments. The runner connects
outward to the server; no inbound runner port is required.

## 5. Keep it running

As the runner user, after connecting:

```bash
hashd runner service install
```

This leaves the runner running as a service. On Linux and WSL2 it starts at
boot; on macOS it runs only while the runner user is logged in. What it
writes, where its output goes, and how to stop or remove it:
[Run the runner in the background](BACKGROUND.md#run-the-runner-in-the-background).

The service runs with the PATH of the shell you installed it from. The install
prints that saved PATH, every entry in order. Beneath an entry it notes a
directory that does not exist, and any runner tool (an agent, bash or git) the
service would run from that entry out of a system temporary directory:

```text
Installed and started the runner as the user service hashd-runner. Its output is written to /home/runner/.hashd/runner/runner.log.
Saved PATH:
  /home/runner/.local/bin
  /home/runner/old-sdk/bin
    Missing directory
  /tmp/session-1234/bin
    Claude Code runs from a temporary directory (/tmp/session-1234/bin/claude).
  /usr/local/bin
  /usr/bin
  /bin
Use hashd runner service path to inspect or change the saved PATH.
```

To see the saved PATH again later, whatever your current shell's PATH is, run
this on the runner machine as the runner user:

```bash
hashd runner service path
```

A tool that an earlier entry already provides is not reported for a later
entry, because the service never runs that later copy.

To change the saved PATH one directory at a time, without reinstalling:

```bash
hashd runner service path add /home/runner/.local/share/sdk/bin
hashd runner service path remove /tmp/session-1234/bin
```

`add` appends the directory as the last entry, and refuses a directory the
saved PATH already lists. `remove` deletes every entry that is exactly that
directory, and refuses one the saved PATH does not list. Either takes one
directory, written as the saved PATH lists it, and keeps every other entry and
its order. Before saving, it shows the Resulting PATH with its findings, then
asks:

```text
Resulting PATH:
  /home/runner/.local/bin
  /home/runner/old-sdk/bin
    Missing directory
  /usr/local/bin
  /usr/bin
  /bin
Save this PATH? [y/N]: y
PATH saved. The running service is unchanged.
```

Add `-y` to save without the question; without a terminal, `-y` is required.
The command changes nothing else in the registration, and it neither starts,
stops nor restarts the runner, so the running service keeps the PATH it
started with until its next start.

## 6. Sign your agents in

A runner runs each person's work on that person's own agent sign-in, and a new
runner has none.

- **Once for every runner.** From a machine that has the agent installed and
  where you have joined the server as yourself (`hashd join`; a runner's own
  connection is not enough):

  ```bash
  hashd agents login claude --push
  ```

  The server keeps the sign-in and every runner uses it, this one included. A
  person who has already done this has nothing to do here.
- **On this runner only.** Use **Sign in** on the runner's row on the Web or
  TUI Fleet page. On a private runner you can also run
  `hashd agents login claude` on the runner machine; a shared runner has no
  single owner and refuses that command.

A person with no sign-in runs on the project's key or the team's key, when an
administrator has set one. All the ways:
[Sign your agents in](AGENT_MANAGEMENT.md#authentication).

## 7. Confirm

On the runner machine:

```bash
hashd status
```

It says whether the runner is running, whether it is installed as a service,
and where its output is.

Inspect the resulting registration and its observations with:

```bash
hashd runner list
hashd runner show build-box
```

`hashd runner list` shows only runners eligible to run your work in at least
one project you can access; `hashd runner show` reads any runner you can see by
its ID or name. A built-in runner that did not start at server startup shows as
`not started` with its cause.

Each remote runner's `Access:` line shows its level: `Anyone`,
`These projects: <projects>` (only the projects you can view, followed by
`; others not visible to you` when some are hidden), or
`Private (owner <name>)`.

## Next

- [Runner guide](REMOTE.md#runner-guide): what hashd does with a runner's work,
  including when it drops out or comes back.
- [Upgrade a server and its runners](REMOTE.md#upgrade-a-server-and-its-runners).

CLI and TUI matching and manual remote `hashd upgrade` can coordinate a paired
runner's shared installer-managed installation through protected replacement.
The existing user service, operations root, tools directory and pairing must match; admitted work
drains and settles before installation, and completion requires the runner's
verified compatible return. Failures retain recovery Diagnostics and restore
the previous runnable build when needed. Client matching needs its own consent;
runner maintenance permission never supplies it. Separate client installations
remain independently eligible. Competing owners or unavailable protection keep
the actionable `upgrade.runner_service` refusal. Server upgrades remain an
operator action on the server host.
