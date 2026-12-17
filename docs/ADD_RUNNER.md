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
- **systemd**, for `hashd runner service install` (step 4): turn it on as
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

## 3. Connect

Run the returned link on the runner machine:

```bash
hashd runner connect '<join-link>'
```

For a shared terminal, `hashd runner connect -` reads the link from stdin,
keeping it out of shell history and process arguments. The runner connects
outward to the server; no inbound runner port is required.

## 4. Keep it running

As the runner user, after connecting:

```bash
hashd runner service install
```

This leaves the runner running as a service. On Linux and WSL2 it starts at
boot; on macOS it runs only while the runner user is logged in. What it
writes, where its output goes, and how to stop or remove it:
[Run the runner in the background](BACKGROUND.md#run-the-runner-in-the-background).

## 5. Sign your agents in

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

## 6. Confirm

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
