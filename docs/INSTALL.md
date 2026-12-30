# Install hashd

This page installs a hashd server on your machine and leaves it running. To
add a runner on another machine, see [Add a runner](ADD_RUNNER.md).

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/coderica-labs/hashd-code/main/install.sh | bash
```

The installer provides a Python 3.11+ runtime (bootstrapping [uv](https://github.com/astral-sh/uv) when your system has none, so PEP-668 "externally-managed-environment" boxes like fresh Arch and Homebrew Python just work), puts `hashd` on your PATH, fetches SHA-verified forge CLIs, and, unless `--without-start` is given, starts the local hashd services and finishes by running `hashd doctor`.

The server service the installer registers: [BACKGROUND.md](BACKGROUND.md#run-the-server-in-the-background). In a container, hashd runs with `hashd start --foreground` as the main process: only the ops root (`HASHD_OPS_ROOT`) needs to persist, and `hashd start` prepares an empty one (for Kubernetes, see [KUBERNETES.md](KUBERNETES.md)).

To install without the managed browser runtime (browser validation stays
disabled; an existing runtime is kept, not upgraded):

```bash
curl -fsSL https://raw.githubusercontent.com/coderica-labs/hashd-code/main/install.sh | bash -s -- --without-browser
```

Without that flag, a browser runtime that could not be installed (a missing
system library, for example) ends the install with exit status 75 after every
other step has run. The last line names the reason:
`browser runtime: not installed (<reason>); browser validation disabled`.
Fix the reason and re-run the installer, or re-run it with `--without-browser`.
If an upgrade fails while a previous runtime is installed, that runtime is kept
and the install still exits 75; the last line reads
`browser runtime: previous runtime kept at <path>; the upgrade failed (<reason>)`.

To install everything without starting the server -- the option for fresh
installs, image builds, and remote clients, so no secret key or TLS keys are
created until the first `hashd start` (`hashd start --foreground` in a
container):

```bash
curl -fsSL https://raw.githubusercontent.com/coderica-labs/hashd-code/main/install.sh | bash -s -- --without-start
```

Combine it with `--without-service` to skip registering the user service too
(`hashd service install` starts nothing on its own). Upgrades of an existing
local server installation (single-step or multi-step) refuse `--without-start`
before replacing anything, because an upgrade has to restart the server to
migrate its databases and finish; re-run the installer without
`--without-start`.

Rerun the installer for normal updates; the installation's operations root is retained.
Replacing a competing installation requires explicit authorization:

```bash
curl -fsSL https://raw.githubusercontent.com/coderica-labs/hashd-code/main/install.sh | bash -s -- --replace-install
```

The installer reports both installations and stops before changes without that
flag. Replacement does not migrate projects, settings or authentication; a fresh
installation defaults to solo mode.

The installer installs the latest release. To install a named release instead,
pass its tag as published, leading `v` included:

```bash
curl -fsSL https://raw.githubusercontent.com/coderica-labs/hashd-code/main/install.sh | bash -s -- --version v<version>
```

`hashd upgrade`: Bring this machine to its server's release, or to the newest
release when it is its own server (docs/REMOTE.md, "Upgrade a server and its
runners"). For a browser-free upgrade, including installations whose receipts
record no browser preference, run:

```bash
hashd upgrade --without-browser --without-service
```

Both switches work independently and without a terminal. `--without-browser`
skips browser installation and keeps an existing runtime without upgrading it.
`--without-service` skips server service registration. On a local server it
still performs the required migrations and restart; add `--yes` to authorize
the installer's unattended local setup. Remote upgrades always skip service
registration and server startup, regardless of this switch. These options apply
to this manual invocation, including coordinated shared-runner replacement;
they do not save installation preferences or change runner service management.

On a machine paired with another server, `hashd upgrade` replaces only the
client installation the installer manages and this `hashd` runs: the launcher
in `~/.local/bin` (or `UV_TOOL_BIN_DIR`) whose `.hashd-install` receipt names
this executable and its operations root, and whose executable is the one uv
replaces (under `UV_TOOL_DIR`, by default `~/.local/share/uv/tools`). Before
anything changes it refuses,
naming the installation it keeps and how its owner upgrades it, when:

- the machine has a server database (`hashd.db` in its operations root), or
  its server's user service `hashd` runs this `hashd`; its operator upgrades
  that server with `hashd upgrade` run against the server itself, with the
  service's `HASHD_OPS_ROOT`;
- a runner shares this `hashd` and its service, operations root, pairing or
  work protection cannot be safely coordinated. The refusal retains concrete
  owner recovery steps (docs/REMOTE.md, "Upgrade a server and its runners").
  A proven paired user service sharing this installation and operations root
  must use the same effective tools directory and uses the same protected
  replacement as the runner: admitted work drains,
  journal settlement precedes installation, and success waits for a fresh
  compatible return or failure restores the retained build. Client matching
  requires its own consent independently of runner authorization.
  A client installed separately from the runner's installation
  stays eligible. Executable aliases and service registrations are resolved
  to their physical installation; a different operations root does not make
  a shared installation independent;
- this `hashd` was built from source, installed by another tool, or replaced
  outside the installer;
- `HASHD_OPS_ROOT` names another installation's operations root;
- another `hashd` launcher has no receipt from this installer, or pipx manages
  a `hashd`;
- the installed `hashd` (the launcher's `hashd --version`, not the `hashd`
  process running the command) is on a release newer than the server's, or one
  it cannot read. It never installs an older release.

When the installed `hashd` already reports the server's release, no installer
runs. `hashd upgrade` first confirms with github.com that the tag is a
published release and verifies the installation as below, then prints `This
machine already runs the server's release (<tag>), verified. Nothing was
replaced.` A tag that is not published is refused, and so is a check that
cannot reach github.com. An earlier or concurrent `hashd upgrade` that has
already installed the release ends the same way.

Before remote replacement, the installer checks every selected wheel and constraint
file against that exact release's published `SHA256SUMS.txt`. It checks the core
wheel before executing its read-only upgrade probe, and stages hashd, hashd-web,
codebase-memory-mcp and external tools away from the runnable installation.
The staged executables must report the target release or its companion pins;
CBM's applicable binary checksum and delta's release-specific version must match.
Companion download, checksum and executable-validation failures that only warn
in standalone tool installation stop protected preparation before admission.
A release whose tool installer cannot report those failures is refused; ask the
server operator to publish a supporting release and retry.
Browser preparation keeps candidate runtimes under the live tools directory's
existing AppArmor authorization. It stages their launcher and outcome privately
until replacement is admitted, retaining the live runtime throughout. A release
whose browser installer lacks this preparation support is refused before any
replacement; ask the server operator to publish a supporting release and retry.
Companion executables are published by destination-local staging and rename,
so a running tool can finish on its previous executable.

After preparation, both manual remote `hashd upgrade` and automatic matches
recheck the installed build, effective destinations, and service and process
ownership at the installer's mutation gate. Manual upgrades re-read the exact
target from the trusted server; matches require fresh authorization for the same
peer build and target. Protected runner matches also recheck admission draining
and journal settlement while their existing replacement protection stays held.
A failed preparation or refused gate leaves the runnable installation unchanged.
Follow the reported release-asset, credential, ownership or runner recovery, then
retry `hashd upgrade` against the same server. Installer consent and remote
`--without-service --without-start` flags still apply. A remote client or runner
never performs an intermediate step that needs local server startup or database
migration: its server operator must complete that procedure on the server.

A successful installer exit is not success. `hashd upgrade` succeeds only once
it has verified the installation, with or without an installer run: it
resolves it again from the `.hashd-install` receipt (which must name the
executable uv replaces and this operations root), the launcher, and the first
`hashd` on the PATH the command was invoked with, which must all be that one
executable; that `hashd --version` reports the server's release, and so does
the `hashd-web` beside it; the `codebase-memory-mcp` beside it reports the
version, and outside macOS has the binary checksum, that the release's own
`vendor/cbm.lock` pins for this platform (on macOS the installer checks the
checksum before it re-signs the binary, which changes its bytes); and the
`delta` in the tools directory (`HASHD_TOOLS_DIR`, by default
`~/.hashd/tools/bin`) reports the version the release's own
`scripts/install-tools.sh` pins. It then prints `This machine now runs the
server's release (<tag>), verified.` The installer's own output and warnings
are shown as it prints them; a tool the installer warned it could not install
then fails the verification.

A failed check is reported as `upgrade.verification_failed`, naming what was
checked, what was expected and what was found. For a client-only installation,
after an installer run, what it changed stays in place. Shared runner replacement
instead retains and restores the previous runnable build on failure, without
reversing migrations. To recover a client-only installation, remove or reorder a
`hashd` that shadows the launcher on PATH, run the installer by hand with the
command the report shows (it keeps the server, the release,
`--without-service`, `--without-start` and any requested `--without-browser`),
and run `hashd upgrade` again with the same manual options to verify. When no installer ran and a runner runs this
installation, the failed check is reported instead as the runner refusal
above, `upgrade.runner_service`, whose steps stop the runner before the
installer runs by hand. A failed installer run is reported as
`upgrade.installer_failed`, with the same by-hand command and retry.

Concurrent `hashd upgrade` runs against one physical installation take turns.
Each holds a lock beside the resolved installation uv replaces
(`.<installation-directory>-upgrade.lock`, normally `.hashd-upgrade.lock`
in `~/.local/share/uv/tools`) from before it reads the server's release until
verification ends. The receipt identifies that destination even while the
installer removes and replaces its package; replacing the executable cannot
change the lock. A run that
finds the lock held prints `Waiting for another hashd upgrade (PID <pid>) of
<installation> to finish.` and waits. When its turn comes it reads the server's
release, resolves ownership again and reads the effective installed build,
applying all the checks above, so after a
completed replacement it reports the release current and does not install it
again. Every path to the same installation shares the lock, including a
symlinked tool directory, chains of directory aliases (including relative links)
even while the final package is absent, executable aliases such as `wf`, and
different operations roots. The installer receives the protected physical tool
directory, so uv replaces that installation rather than removing an alias and
creating a copy.
Source-install receipts do not redirect protection to the checkout; their
ownership refusal keeps the source or server recovery instructions.
Waiting grants no ownership or replacement consent: a receipt for
another operations root, a shared server or a competing runner still refuses
the operation. Independent installations in separate physical tool directories
have their own locks and can be upgraded independently. The lock is released
when the run ends, whether it succeeds or fails, and when its process exits.

`--replace-install` is never passed. `--yes` is not passed either, so neither
it nor an unattended run grants consent to replace anything. The installer runs
with `--without-service --without-start`, so it registers and starts no
service, and the machine stays paired with its server. It runs in a session of
its own, with no terminal to ask its questions on, so it never runs `sudo`.
When the browser needs `hashd browser setup` as root, the installer stops before
replacing anything, and `hashd upgrade` shows the installer command to run by
hand, which keeps the server, the release, `--without-service` and
`--without-start` and any requested `--without-browser`. Answer its setup
question, then run `hashd upgrade` again with the same manual options. To keep
a browser-free installation, use `hashd upgrade --without-browser` instead of
provisioning browser dependencies. On a machine that is its own server,
`--without-service` skips registration but still requires migrations and restart;
`--yes` retains its existing local installer authorization.

The system-only `upgrade.auto_match` setting records whether this server's
paired runners and CLI/TUI clients are to follow its hashd release. It is on by
default, on new and existing servers alike: unset and reset both turn it on,
and only an explicit `false` turns it off, kept across reads, restarts and
upgrades.

```bash
hashd config get upgrade.auto_match
hashd config set upgrade.auto_match false
hashd config set upgrade.auto_match true
hashd config reset upgrade.auto_match   # back to the default, on
```

The value is `true` or `false`; any other value is refused, and so is a
project-scope write (`hashd project config set`): one server-wide answer
applies to every runner and client. As for every system setting, only the solo
user, or an active owner or admin on a team server, may set or reset it. It
covers hashd's own releases only; agent tools on runners have their own
setting, `upgrade.auto_harnesses`, which is off by default and which reset
turns off ([Agent Tools](AGENT_TOOLS.md), step 5). Neither setting changes the
other.

The server decides afresh, on every authenticated `GET /status` that reports the
caller's build (`client_version`), whether that CLI or TUI may be brought to the
server's running release; `hashd status` shows the decision on its `Matching:`
line. The target is always the exact release the server runs now, never one the
client names. A client already on an equivalent build needs nothing. The server
refuses, with the reason and the manual recovery, a server build between releases
or one not published as a release, a client build it cannot order against the
server's, and a client newer than the server: a release is never replaced with an
older one. While the policy is on, an eligible, signed-in client is authorized
unattended, with no terminal and no prompt; with the policy off, or a setting the
server cannot read, or a request that names no signed-in user, it is not. Each
refusal keeps `hashd upgrade` as the manual way to the server's release. The public
`GET /health` reports the server's version for information only and grants
nothing. After an operator-run server `hashd upgrade`, these decisions follow
through the connections that come after it, without delaying the upgrade: they
target only the release that actually started, an explicit `false` stays off,
and an installation that was offline or absent gets a fresh decision when it
signs in or its runner checks in again on a trusted connection
([Network access](REMOTE.md), `upgrade.auto_match`).

An eligible paired runner uses protected replacement independently of Fleet:
it drains and settles admitted work, retains its runnable installation and tools,
and verifies hashd, hashd-web and pinned companions. Success requires a fresh
authenticated compatible heartbeat on the same pairing's live work stream. A
detached coordinator keeps exclusive installation protection across service exit
and starts a registered runner through its existing user service without changing
its saved environment or PATH. Failure restores the retained installation;
the initiating service waits for independent coordinator startup before exiting.
A prepared attempt superseded by a new server target is settled without changing
the installation, retaining its refusal evidence so startup can recheck authorization.
Interrupted recovery resumes from the private handoff beside the journal while
an installed successor remains running to confirm return, without replaying completed
installation or restoration steps. Journals, queued
assignments, saved results and pairing stay in place. A restored incompatible
runner cannot take ordinary work. If the target was already installed and this operation retained no previous build,
a startup failure remains pending compatible return; correct the startup refusal and
start the same service or supervisor again. Recovery never reverses database migrations;
server upgrades remain operator-only. For pending recovery, inspect the handoff
and installer log named in the recovery Diagnostic, resolve its failure, and
start the existing runner user service or supervisor as its existing user with
its saved environment. If the installed binary is missing, use the retained
`replacement-handoff.json.hashd` executable beside the handoff with the existing
supervisor's `runner start --foreground` invocation and saved environment to resume
recovery. Do not change the service registration. Restoration retains the displaced
candidate's evidence, reports the verified previous build as installed, and is distinct
from verified compatible return. Coordinator reports retain the actual runner's
last observed running build, including when service stop or restored startup fails.
Recovery reconciles authenticated return evidence before restoring files, including
a confirmed heartbeat whose reply was lost. The original failure Diagnostic is
saved before restoration starts and retained across interruption.
Preparation and coordinator-launch failures remain visible as failed recovery
with the phase that failed; restart through the same service or supervisor to resume.
See [runner recovery](REMOTE.md#upgrade-a-server-and-its-runners).

This authorization is the server's policy, not the installer's consent:
`upgrade.auto_match` does not pass `--yes` or `--replace-install`, and the
installer's own questions still apply. A successful `hashd login` acts on it:
with the policy on, the CLI asks the server it signed in to for the decision
on this build and, when that decision authorizes, brings this machine to the
server's release unattended — the same installation lock, installer
boundaries and verification as `hashd upgrade`, with everything the match
does and any refusal reported on stderr, and nothing on stdout beyond the
sign-in result. It replaces only while a fresh decision read under the
installation lock still authorizes the same exact target, so an
authorization withdrawn, lost or moved to another release while it waited
replaces nothing: an explicit `upgrade.auto_match false` keeps every sign-in
from matching, and a refused or failed match leaves the sign-in successful
with its reason and the manual recovery on stderr. The match replaces only
the client installation `hashd upgrade` may replace: a server installation
keeps its own procedure, a safely coordinated shared runner uses protected
replacement, and the server itself is upgraded only by its operator; no
client or runner upgrades it. A sign-in is never restarted by matching: the
sign-in's own trigger follows it.

Paired runners report their actual installation eligibility after establishing
certificate trust, credentials and paired identities. Their retained
`upgrade_installation` assessment includes the exact intended server release,
installation paths and complete recovery Diagnostics; offline assessments are
last-known evidence, not permission. Only installer-managed installations whose
receipts, destinations and service ownership pass the existing checks support
protected replacement. Missing support and externally managed or protected
installations stay unchanged. Follow [runner recovery](REMOTE.md#upgrade-a-server-and-its-runners)
on that host, preserving its service environment and installation method.
Installer consent is unchanged, and server upgrades remain operator-only.

Offline registrations wait for check-in and compatible attachment without
holding up independent installations. Their last reported version and complete
installation Diagnostics survive server restarts. A last-known matching version
(`version_compatible`) is historical while disconnected; `version_confirmed`
requires a live compatible runner stream. Neither installer success nor a saved
assessment proves which release is running. On return the authenticated runner
rechecks current policy, the current exact published server release and actual
installation eligibility. Missing legacy support calls for the owner's original
installation method and supervisor, following the retained recovery guidance;
it grants no permission to replace a server or bypass installer consent.

Runner replacement rechecks the authenticated paired identity and revocation,
current authorization, release eligibility and exact target, and the actual
installation at the installer's replacement gate. A withdrawn policy, changed
target, out-of-scope maintenance or newly unsupported installation withholds permission
and leaves the installation unchanged. The retained assessment's
`replacement_refusal` keeps that evaluation's complete Diagnostic and recovery;
`diagnostic` describes the host installation itself. Host support alone grants
no consent, and an omitted assessment cannot reuse historical support.

Scoped manual runner maintenance is reserved for STORY-1288/1289: it must name
the authenticated runner, its exact starting build and the exact running server
release. No such authorization is stored or accepted from runner input today;
only effective automatic policy can authorize an unattended runner match.
Runner maintenance never authorizes unattended clients. Client authorization
continues through its own authenticated `GET /status` decision; runner
maintenance is never included there. Neither path authorizes latest, a downgrade,
competing installations, replacement overrides, elevated privileges or server
replacement.

Every CLI command acts on the same decision when it finds the mismatch before
it has submitted anything, attended or not, with no prompt and no flag: it
asks for the decision with the credentials its own request would carry — the
selected server, its flag/environment/saved-connection precedence, the saved
token and certificate trust included — and, when the decision authorizes,
brings this machine to the server's release under the same boundaries, then
runs the command once on the verified build with its own arguments and
environment. What the command prints, fails with and exits as is the resumed
build's alone; the run that handed it over writes matching's progress and any
refusal to stderr and puts nothing on stdout. A command that has already
submitted its request — a response that came back, or one a transport failure
left uncertain — keeps the version-mismatch notice with its manual recovery
and finishes its own work; so does a command whose input stdin has already
been read. A file the command has read (`--file`, `--from-file`, a
license or credential file) counts as read input, and so does a provider sign-in
or a join already done. A match against a server chosen by `--server` or
`HASHD_SERVER_URL` leaves the saved connection and its credentials untouched. Nothing submitted is ever replayed, and a resumed run matches no
more: one mismatch resolves to one replacement. A resumed run that does not report the
installed release, or finds the saved server, token, project or workstream
changed since the command started, refuses before submitting anything, and so
does the command itself when that context changes while the match runs; run the
command again.

`hashd watch` matches on its first event-stream connection and on every
reconnect, including one refused for a newer release's event contract: when the
TUI's own `GET /status` finds the server on another release and the decision
authorizes, the TUI lets running actions finish and waits until no screen
over the dashboard is open, then exits, and its `hashd
watch` runs the same match and starts watch again on the verified build with the
same server, identity and trust, on the project and with the notifications the
TUI was showing. Only the connection resumes: nothing the previous TUI did is
replayed, and the new TUI's own read confirms the match and clears the mismatch
banner. A connection, token or trust that changed while the TUI ran ends watch
without matching. A match that does not hand over starts the TUI again on its
own build with the banner and the match's whole Diagnostic, and watch asks again
only for a later release. Sign-ins,
commands, watches and concurrent upgrades replace the installation under one
installation lock, so a mismatch is replaced at most once: the later ones find
the installation already on the server's release. A separately installed
client matches the same way; a supported shared runner installation uses the
same recoverable operation and confirms the runner's return before continuation.
Competing owners or unavailable coordination retain `upgrade.runner_service`.
`hashd upgrade` itself stays
as the manual way, usable on its own whatever matching did.

A tag that is not a published release is refused before anything is downloaded
or installed; the installer never installs the latest release in its place.
Releases before v0.11.1 published no dependency constraints file, so they are
installed without one, as their own installer installed them.

Before it replaces anything, the installer asks the release whether it can
upgrade this machine's databases. If they are older than that release can
upgrade, it asks each older release in turn, lists the releases in between it
will install in order, and asks once before upgrading through them. Pass
`--yes` to answer for an unattended run; without a terminal and without
`--yes`, it stops with nothing changed and prints the one command, with `--yes`
and `--version`, that runs the whole upgrade.
A multi-step upgrade takes one backup, before its first step, and the later
steps skip their own, so a later step that fails is not rolled back
automatically: recover by hand from that backup while it still exists, and the
failure report names it ([Backing Up hashd](BACKUP.md)); when retention has
removed it, the report says no pre-upgrade archive remains. A release in between that cannot skip
its backup takes its own, and the list says so.

> **Working on hashd itself?** This page is the user install. Building from
> source is a contributor path that needs access to the hashd source repository;
> its `DEVELOPMENT.md` covers the Go/Task/sqlc toolchain and `setup.sh`.
> (No link here on purpose: this page ships in the public hashd-code release,
> while the source repo is private, so a relative link would 404 for readers.)

### Requirements

#### System Tools

The only OS-level prerequisite is **git 2.46 or newer**; hashd refuses an older Git, and the installer stops before downloading anything when it finds one, printing the commands below for your system. Python is handled by the installer.

- **Supported:** macOS, Arch Linux, Ubuntu 26.04 LTS, Fedora (current release).
- **Best effort:** Ubuntu 24.04 LTS (ships Git 2.43), Debian 12 (ships Git 2.39.5), and any distribution whose own packages lack Git 2.46.

| Tool | Required | Purpose |
|------|----------|---------|
| git 2.46+ | yes | Version control, worktrees |
| [gh (GitHub CLI)](https://cli.github.com/) | for GitHub | PR workflow, repo operations; auto-installed by `install.sh`, link is the manual fallback |
| [bkt (Bitbucket CLI)](https://github.com/avivsinai/bitbucket-cli) | for Bitbucket | PR workflow, repo operations; auto-installed by `install.sh`, link is the manual fallback |
| [glab (GitLab CLI)](https://gitlab.com/gitlab-org/cli) | for GitLab | PR workflow, repo operations; auto-installed by `install.sh`, link is the manual fallback |
| [tea (Gitea CLI)](https://about.gitea.com/products/tea/) | for Gitea | PR workflow, repo operations; auto-installed by `install.sh`, link is the manual fallback |
| [delta](https://github.com/dandavison/delta) | bundled | TUI side-by-side, syntax-highlighted, word-level diffs; auto-installed by `install.sh` |

> **Node.js** is the prerequisite for the AI agent CLIs (they are npm
> packages), not for hashd itself. Install it alongside your agent --
> see [AI Coding Agents](#ai-coding-agents) below.

> **No snaps.** Install the tools your project's commands call (Go, Node.js and the like) and the AI agent CLIs some other way than as a snap: a snap cannot start inside hashd's stage fence, which sets `no_new_privs`.

> **git-delta** and **gitleaks** do NOT need to be installed by
> hand. The curl installer above (wheel users) and `setup.sh`
> (source checkouts) both fetch pinned binaries into
> `~/.hashd/tools/bin/`. If a tool install fails (e.g. offline),
> `hashd` will retry on first use.

**Install git 2.46 or newer by platform:**

```bash
# --- macOS (Homebrew) ---
# No Homebrew yet: install it, then put it on this shell's PATH with the line for your Mac
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
eval "$(/opt/homebrew/bin/brew shellenv)"   # Apple silicon
eval "$(/usr/local/bin/brew shellenv)"      # Intel
brew install git

# --- Arch Linux ---
sudo pacman -S --noconfirm git

# --- Ubuntu 26.04 LTS ---
sudo apt-get install -y git

# --- Fedora ---
sudo dnf install -y git

# --- Ubuntu 24.04 LTS (best effort; ships 2.43): add the git-core PPA, then upgrade ---
sudo apt-get update && sudo apt-get install -y software-properties-common
sudo add-apt-repository ppa:git-core/ppa
sudo apt update && sudo apt install git

# --- Debian 12 (best effort; ships 2.39.5, and bookworm-backports carries no git): build 2.56.1 (it carries the fix for CVE-2026-111760) from source ---
sudo apt-get update && sudo apt-get install -y build-essential gettext libcurl4-gnutls-dev libexpat1-dev libssl-dev zlib1g-dev
curl -fsSL https://www.kernel.org/pub/software/scm/git/git-2.56.1.tar.gz | tar -xz
cd git-2.56.1 && make prefix=/usr/local NO_TCLTK=YesPlease all && sudo make prefix=/usr/local NO_TCLTK=YesPlease install
```

Any other Linux distribution (the installer prints this line for every distribution not named above, since its own packages may lack Git 2.46): Install Git 2.46 or newer from your distribution's backports or from source: https://git-scm.com/downloads/linux

Check with `git --version`.

The installer fetches pinned prebuilt forge CLIs for GitHub, GitLab,
Bitbucket, and Gitea. A workstream's forge operations (opening, watching and
merging its PR) never use a CLI's own login: they act as the workstream's
owner, with the credential that owner stored for the host. Store yours before
the first PR (a fresh install ends by naming this command; an upgrade does not):

```bash
hashd forge login --host github.com   # or your GitLab, Bitbucket or Gitea host
```

For Bitbucket Cloud, store an Atlassian API token with scopes, created at https://id.atlassian.com/manage-profile/security/api-tokens with Bitbucket as the app, that has `read:repository:bitbucket`, `write:repository:bitbucket`, `read:pullrequest:bitbucket` and `write:pullrequest:bitbucket`. A repository, project or workspace access token with `repository:write` and `pullrequest:write` also works. Store it under the Bitbucket host:

```bash
hashd forge login --host bitbucket.org
```

Azure Repos needs no CLI. Sign in to your organisation with Microsoft Entra:

```bash
hashd forge login --host dev.azure.com --scope <organisation>
# no browser on this machine:
hashd forge login --host dev.azure.com --scope <organisation> --device-code
```

The server looks up the organisation's tenant. If you already hold an account
in that tenant it is used without asking (`--new-account` chooses another);
otherwise the sign-in opens in your browser, or prints an address and a code
to enter on any device when no browser can open or `--device-code` is passed.
The server keeps the tokens, and a completed sign-in replaces a token stored
for the same organisation. To store a personal access token with Code (Read &
write) scope instead, pipe it:

```bash
printf '%s' "$PAT" | hashd forge login --host dev.azure.com --scope <organisation>
```

Inside a project, `hashd forge login` with no `--host` (and no token piped)
goes through the project's credential keys: it signs in to, or stores a token
for, each key that lacks a usable credential, and skips keys that are already
usable. `--device-code` and `--new-account` apply to each of its Entra
sign-ins. A key that cannot be given a credential is reported with its
explicit command, and the command exits 0 only when every key ends usable.
A token piped with no `--host` inside a project is stored for the one key that
lacks a usable credential; when several keys lack one, or none does, nothing is
stored and the command is refused, listing each key's command that pipes its
token.

`hashd forge status --host dev.azure.com --scope <organisation>` shows the
organisation's credential and its source. For an Entra-backed key that is the
bound account, its state and, when it needs a sign-in, the reason. Inside a
project, `hashd forge status` with no `--host` lists the project's credential
keys, each with the repos using it and its state, so you can see which
organisations still need a sign-in.
`hashd forge logout --host dev.azure.com --scope <organisation>` removes the
key's credential, a stored token or an Entra binding. Inside a project,
`hashd forge logout` with no `--host` removes the project's credential key when
it has exactly one; when it has several, it removes nothing and refuses,
listing the `hashd forge logout --host <host> --scope <organisation>` command
for each key.

If a forge refuses a stored token during a Git operation (for example because
the token expired, was revoked, or no longer has access), hashd stops that
operation on the first refusal without retrying it automatically and reports
the owner, host (and scope, when applicable), Git's redacted error, and the
`hashd forge login` command for that key. hashd remembers that refusal against
the stored token and reports it in both the personal and project
`hashd forge status` listings and in `hashd doctor` until the token is replaced
with `hashd forge login` or removed with `hashd forge logout`. Unlike an Entra
sign-in wait, a refused stored token is not retried automatically after login:
store a new token with `hashd forge login --host <host>` (plus
`--scope <organisation>` where applicable), then retry the stopped operation.

**Sign in with GitHub** on the Web's first-run setup needs a GitHub OAuth app
with **Enable Device Flow** on and token expiration off. A server administrator
names it once; its client ID is not a secret, and there is no client secret:

```bash
hashd config set sso.github.client_id <client-id>
```

The sign-in ends in a token stored as the person's github.com credential, the
same as one stored with `hashd forge login`. Without the setting, setup offers
a token only.

Entra sign-in needs an app registration, set once by a server administrator:
register an application in the Entra admin center with the **Mobile and
desktop applications** redirect URI `http://localhost`, set **Allow public
client flows** to Yes (for the device code flow), and add the **Azure DevOps**
delegated permission **vso.code_write** (plus **vso.work_write** and
**vso.code** when the Azure Boards connector uses the Entra sign-in). Then
replace the shipped `coderica-hashd` placeholder:

```bash
hashd config set sso.entra.client_id <application-client-id>
hashd config set sso.entra.tenant <tenant-id, domain, or organizations>
```

To let people sign in to a Team server with their company account, add
`https://<web host>/ui/login/sso/callback` as a second redirect URI under the
same **Mobile and desktop applications** platform, set `sso.entra.tenant` to
your tenant ID or domain (not `organizations`), and turn it on (it is refused,
naming what is missing, until it can work). The registration needs no client
secret. The same settings are on the Web's **Settings > Server > Company sign-in** page.
Save the Microsoft app registration, then use its company-account switch to
enable sign-in. Saving registration details preserves the current enablement.

```bash
hashd config set web.public_url https://<web host>
hashd config set sso.login.enabled true
hashd config set sso.login.password owner_only   # optional: passwords for the owner only
```

Invite each person by the email that is their UPN; they sign in with **Sign in
with Microsoft** on the Web login page, or with `hashd login --sso`, which
signs the command line in through their browser. That needs nothing more in
the registration: it returns to `http://localhost`, which is already there.
People who only use a password are not checked against the directory. A
device code (`hashd login --sso --provider entra --device-code`, also used
when Entra is selected over SSH or where no browser can open) is off until
`hashd config set sso.login.device_code true`; pair that with an Entra
Conditional Access policy for the device code flow. How it works:
docs/ARCHITECTURE.md, **Company sign-in to hashd**.

For CLI company sign-in, choose a provider explicitly when both are available:

```bash
hashd login --sso --provider google
hashd login --sso --provider entra
```

`hashd login --sso` uses the sole available provider automatically. With no
available provider it explains that an administrator must enable company
sign-in; with both available it lists the two choices and exits without
prompting. Availability comes from the selected server's `/auth/methods`.
`--provider` implies `--sso`. Google requires a browser on the machine running
the CLI: it never switches to Entra or offers device-code recovery. Explicit
`--device-code` selects Entra if no provider was given and remains subject to
the server's opt-in policy; combining it with `--provider google` is refused.

The same Entra sign-in can also give each person their Azure Repos credential
and Azure Boards account, for every Azure DevOps organisation in your tenant,
with no `hashd forge login` or `hashd connector login`. Add the three Azure
DevOps permissions above to the registration, have a tenant administrator
consent to them, and turn it on with company sign-in already on:

```bash
hashd config set sso.login.azure_devops true
```

The answer says whether it works for you; so do `hashd doctor`, the Web's
Server > Company sign-in page and the TUI's Settings > Server. It speaks for
your own sign-in only: hashd cannot see whether consent covers the whole
tenant. A credential is made the first time a person's work needs one. One a
person stores themselves is used instead, and never replaced. Organisations in
other tenants still need `hashd forge login`.

Turning the setting off makes no more credentials and keeps those already made,
so running stories go on. To remove them all, on the same Web and TUI pages or:

```bash
hashd forge logout --company-sign-ins --yes
```

If your tenant does not let users consent to apps, a tenant administrator
grants consent once under the app's **API permissions** > **Grant admin
consent**, or at
`https://login.microsoftonline.com/<tenant>/adminconsent?client_id=<application-client-id>`.

Google Workspace can be configured independently on a Team server, by a server
administrator, in **Settings > Server > Company sign-in > Google Workspace**. This is
configuration for browser sign-in and unattended directory verification.
Save Workspace setup, then use **Sign in with a company Google account** to
enable it, or run `hashd config set sso.google.enabled true`. Saving setup
preserves enablement; the Google and Microsoft switches independently enable
or disable their provider without clearing registration details. Enablement
is refused until local readiness checks pass. Google needs no Entra configuration: `sso.login.enabled`
continues to enable Entra only, preserving existing installations. Each provider
is advertised only while independently enabled and ready; one unavailable
provider does not hide the other. Existing Google bindings are verified on
the housekeeping sign-in refresh schedule. Ready Microsoft sign-in continues to work, and
`sso.login.password` remains the shared password policy.

In the Google Cloud console, configure the OAuth consent screen for the
Workspace organization and create two OAuth clients: a **Web application**
for browser sign-in and a **Desktop app** for CLI sign-in. Copy each client's
ID and secret into its matching Web or desktop fields in Company sign-in
(`sso.google.web` and `sso.google.desktop`). Set `sso.google.web.redirect_uri` to
`https://<web host>/ui/login/sso/google/callback`, including any path prefix in
`web.public_url`, and register that exact authorized redirect on the Web
client. Microsoft keeps its existing Web callback at
`https://<web host>/ui/login/sso/callback` (also including any public path
prefix). The Web login page offers a direct sign-in action for each advertised
provider: Google, Microsoft, or both. With no available browser provider it
offers ordinary password sign-in; owner password recovery remains available
when `sso.login.password` is `owner_only`.
For a first Google sign-in, invite exactly one existing user with the verified
Google email (case is ignored). Later sign-ins use the provider and stable
account ID even if the email changes; users are never created or relinked by
email at login. Every Google admission also requires a successful live Directory
check. Inconclusive membership refuses new sign-ins without activating the
invitation, binding an account or issuing a token. With either provider ready
and enabled, `sso.login.password owner_only` also prevents non-owner invitation
redemption by password; owner recovery and signed-in device pairing remain
available.

Set `sso.google.desktop.redirect_uri` to an HTTP
loopback address such as `http://127.0.0.1`; `http://[::1]` is also accepted
as a setting. Use the **Desktop app** client type rather than adding this
address to the Web client's authorized redirects. At sign-in, the CLI listens
on `127.0.0.1` at an available port and sends `http://localhost:<port>/` as
the redirect. The configured loopback setting is a setup prerequisite, not a
fixed runtime port. The browser must run on the CLI machine. Google offers
no device-code flow; **Sign in with a device code** and
`sso.login.device_code` apply only to Entra.

Set `sso.google.hosted_domains` to comma-separated accepted Workspace domain
names and `sso.google.customer_id` to the one immutable customer ID shown in
the Workspace Admin console (beginning with `C`, never `my_customer`). Hosted
domains describe accepted identities; the customer ID identifies the directory
whose membership must be authoritative.

Prepare a service account with domain-wide delegation and enable the Admin
SDK API in its Google Cloud project. A Workspace super administrator must
authorize the service account's numeric OAuth client ID for
`https://www.googleapis.com/auth/admin.directory.user.readonly` in the Admin
console's domain-wide delegation settings. Save its service account key JSON
as `sso.google.service_account_json` and set `sso.google.impersonated_admin` to
an administrator email with the **Users > Read** Admin console privilege
covering the users being verified. The impersonated administrator need not be
a super administrator: super-administrator authority is required to authorize
domain-wide delegation. These are
server credentials for unattended verification, independent of employee
credentials; local setup readiness does not prove Google has granted access.

The server obtains short-lived tokens with service-account JWT bearer
assertions (RS256), impersonating that administrator and requesting only
`https://www.googleapis.com/auth/admin.directory.user.readonly`. Neither an
employee token nor an administrator refresh token is needed. It calls Admin
SDK Directory `users.get` by the binding's stable Google user ID, never an
email address. Success requires the same ID in the configured customer with
`suspended` and `archived` both false. Only success advances the last verified
time. A confirmed suspension, archive, missing user (Directory 404), or a
response identifying another customer ends access and alerts administrators
as Google Workspace, preserving unrelated Entra, forge and connector credentials.

An inconclusive response, outage, 401/403 or OAuth `invalid_grant` preserves
access and the last verified time; the existing sweep retries. A token timeout
requires restoring connectivity to `oauth2.googleapis.com`; HTTP 429/5xx
requires retrying after the rate limit or outage clears. For
`unauthorized_client`, have a super administrator check the service account's
numeric client ID, exact scope authorization and impersonated administrator.
For `invalid_grant`, check the saved key, impersonated administrator, administrator
status and server clock. An `interaction_required` refusal asks a Workspace
administrator to complete Google's required interaction and reauthorize
delegation; it never ends employee access or asks for an employee token.
The administrator's sign-in refresh health alert retains this corrective
guidance until a successful sweep clears it.
For an otherwise unusable delegated token, check delegation, the saved key,
impersonated administrator and server clock. For a Directory authorization Diagnostic,
enable Admin SDK API and check the impersonated administrator's Users > Read
privilege and its organizational-unit coverage. Restore connectivity to
`oauth2.googleapis.com` and `admin.googleapis.com` after an outage. A changed
configured customer is inconclusive: compare it with the binding's original
customer before correcting configuration. Incomplete or mismatched identity
responses require a stable-ID lookup with those privileges, not a lookup by
email. Confirmed directory loss requires an administrator to restore active
membership; the person then signs in with the same Google account to restore
access. A different account cannot replace an active or revoked binding.

All these keys can also be written with the existing `hashd config set`
command. Prefer the Web's protected replacement inputs for secrets so they
do not enter shell history. Empty protected inputs keep saved credentials.
The server seals both client secrets and the service account JSON using its
credential-store key; direct reads refuse them, section and aggregate reads
omit them, and the Web never pre-fills them. Keep the server credential-store
key with the ops directory when moving or restoring the server.

The page reports each provider's setup Diagnostic separately, including its
full explanation and every corrective step in server order.
Supply the named registration, redirect, hosted domains, customer ID or
delegated credential and save again. A redirect refusal requires the Google
Web redirect to match `web.public_url` plus `/ui/login/sso/google/callback`
exactly. A
credential-store refusal requires restoring the store and restarting the
server, or replacing the named credential with the current store key.
`hashd config show sso.google` and `hashd config show sso.entra` expose the
same setup Diagnostic through the existing configuration read. Company
sign-in setup remains unavailable in solo mode.

#### AI Coding Agents

Hashd uses AI agents for planning, implementation, and review. Claude is the default agent for every stage; any other supported agent can be swapped in per stage. You only need Claude to get started.

The agent CLIs are npm packages, so they need **Node.js 20+** -- the agent's prerequisite, not hashd's. Install Node for your OS first:

```bash
# --- macOS (Homebrew) ---
brew install node

# --- Linux (any distro): nvm, no root ---
#   https://github.com/nvm-sh/nvm
#   nvm install 20 && nvm use 20
# Debian/Ubuntu alternative: NodeSource 20.x
#   curl -fsSL https://deb.nodesource.com/setup_20.x | sudo -E bash - && sudo apt install nodejs
# Arch: sudo pacman -S nodejs npm
```

Then install an agent:

```bash
# Claude Code >= 2.1.220 (required - the default agent for every stage)
npm i -g @anthropic-ai/claude-code

# Codex CLI >= 0.145.0 (optional - swap in per stage if you want it)
npm i -g @openai/codex
```

Each agent needs either a **sign-in for hashd** or an **API key**. hashd runs every agent from its own profile and never uses the agent CLI's own login on this machine, so signing the CLI in yourself (`claude auth login`, `codex login`) is not enough. If both are configured, the agent CLI's own precedence rules apply, and hashd preserves API-key env vars unless you explicitly force OAuth mode:

```bash
# Option A: sign in for hashd (runs the agent's own sign-in into hashd's profile, no API key needed)
hashd agents login claude
hashd agents login codex

# Option B: API keys (add to your shell profile)
export ANTHROPIC_API_KEY="sk-ant-..."    # for Claude Code
export OPENAI_API_KEY="sk-..."           # for Codex CLI
```

Claude already handles every stage out of the box. To use a different agent:

```bash
# Scan installed agents and apply a default for all stages:
hashd agents --suggest

# Or use Codex for everything:
hashd config stages-use codex

# Or split roles per project:
hashd project config set planner claude
hashd project config set coder codex
```

Run `hashd agents` to see all seven supported agents and their install status. See [AGENT_MANAGEMENT.md](AGENT_MANAGEMENT.md) for agent switching, auth configuration, and per-project overrides.

Hashd bundles cbm for symbol-aware code inspection. See [CODE_TOOLS.md](CODE_TOOLS.md) for the `hashd code` command reference and troubleshooting.
For source checkouts, `setup.sh` fetches the pinned `codebase-memory-mcp`
binary and smoke-checks it with `codebase-memory-mcp --version`; setup
fails immediately if the binary cannot be fetched or executed.

#### Optional Tools

```bash
# Desktop notifications (Linux only, freedesktop-compliant)
# Arch: sudo pacman -S libnotify
# Debian/Ubuntu: sudo apt install libnotify-bin
```

### Browser

The installer puts a private browser (Chromium's headless shell, driven by
Playwright) in hashd's tools directory. Agents use it to check web pages. On
Linux it can also need things from the system that only root can install.
`hashd browser setup`, run with sudo, gives your hashd browser exactly
those things and changes nothing else:

- the shared libraries the browser links and the host lacks, installed with
  the host's package manager;
- a font from the host's package manager, when the host has none, so pages
  render text;
- on hosts that restrict unprivileged user namespaces through AppArmor
  (Ubuntu 23.10 and later, where the browser prints `No usable sandbox`), the
  AppArmor profile `/etc/apparmor.d/hashd-chrome-headless-shell-<id>`, one
  for each tools directory, so each account and each tools directory gets its
  own. It lets your hashd browser's headless shell, in your tools directory,
  start its sandbox. Setup writes `/etc/apparmor.d/hashd-chrome-headless-shell-<id>`
  for your tools directory when it is missing, or leaves it as it is when it
  is present, and loads it in both cases. It reads and changes no other file
  there. It fails if the host has no `/etc/apparmor.d`. Remove an AppArmor
  profile you wrote by hand that names the browser by the same path as
  hashd's own profile before you run setup, because AppArmor refuses the
  sandbox when two profiles name one program by the identical path; a
  profile that reaches the browser through `@{HOME}`, as earlier hashd
  documentation gave it, can stay.

For the default tools directory, `~/.hashd/tools/bin`:

```bash
sudo "$(command -v hashd)" browser setup
```

For a tools directory set through `HASHD_TOOLS_DIR` (an absolute path), which
sudo would otherwise drop:

```bash
sudo HASHD_TOOLS_DIR="$HASHD_TOOLS_DIR" "$(command -v hashd)" browser setup
```

The installer and `hashd doctor` print the exact command, with absolute paths
and `HASHD_TOOLS_DIR` when your tools directory is not the default. Run it as
the user who runs hashd: under sudo it sets up that user's browser. It prints
each system command before running it, needs no answers, and can be run again
safely. It reports what it installed, wrote and loaded; whether the browser
then starts is checked by the installer's start check after setup and by
`hashd doctor`. It never turns the browser's sandbox off. macOS needs none of this.

`sudo hashd browser setup` runs the hashd installed in your own account and
the package install that hashd recorded there. Allowing a user to run it
through sudoers is therefore the same as giving that user root.

The AppArmor profile lets programs in that account's hashd tools directory
create user namespaces, as they can on a distribution that has no such
restriction.

The installer starts the browser with its sandbox on, as hashd runs it. When
the browser is installed but cannot start, the installer names one of three
reasons and what to do, without the browser's own launch output (`hashd doctor`
shows it):

| Reason | What to do |
|---|---|
| Libraries missing: the host lacks shared libraries the browser links. | Run the `hashd browser setup` command the installer shows. |
| Sandbox refused by the system: the host does not allow the sandbox's user namespace for a program with no AppArmor profile (Ubuntu 23.10 and later; the browser prints `No usable sandbox`). | Run the `hashd browser setup` command the installer shows. It installs a profile for hashd's browser only. Where AppArmor does not restrict user namespaces, setup cannot change the refusal and is not offered: the installer stops, saying the sandbox was refused, and `hashd doctor` says the same. |
| hashd running as root: the browser's sandbox does not start for root. | Run hashd as an ordinary user: install it as that user. `hashd browser setup` cannot fix this, and hashd never turns the sandbox off. |

A start that fails for any other reason shows the browser's error once.

For the first two, when `sudo` is available, the installer asks on the
terminal whether to run the command now, `[Y/n]`: Enter or yes runs it, any
other answer declines (`-y` or `--yes` answers yes). On yes
it runs exactly the command it showed, once, then installs the browser again
and carries on. Otherwise it stops with exit status 75. A stop comes before
anything is replaced: an installed hashd, its tools and its running server are
left as they were. The command it shows runs the hashd of the release being
installed, which the installer keeps in the tools directory only while it
runs: a run that stops or is declined removes it, and a later run removes
any a killed run left. To run it after a stop, re-run the installer with
`--yes`, or answer yes when it asks.

Each runner's setup check reports its own browser, as the runner's user, with
the same reasons and remedies as `hashd doctor`, each remedy naming the
runner's machine. It is a warning, shown by `hashd doctor`,
`hashd runner list`, `hashd runner show` and the Web and TUI Fleet pages: see
[Runner setup observations](REMOTE.md#runner-setup-observations).

### Verify Setup

```bash
hashd doctor
```

This checks all required tools, API connectivity, and configuration.

## Updating

```bash
# Re-run the installer to get the latest version
curl -fsSL https://raw.githubusercontent.com/coderica-labs/hashd-code/main/install.sh | bash
```

An upgrade replaces hashd's Python environment. To keep your own connector
packages across it, list them in `~/.hashd/config/connector-packages.sha256`
([Install a private connector](CONNECTORS.md#install-a-private-connector)). The
upgrade stops before it replaces anything if one is missing, has changed or
cannot be installed beside the new release.

Runner replacement failures before mutation remain retryable through the existing runner service or supervisor after resolving the refusal. A verified replacement with a failed service restart retains verification and the complete startup Diagnostic; resolve it and start the existing runner service with its saved environment. See [runner recovery](REMOTE.md#upgrade-a-server-and-its-runners).

## Confirm the server is running

The installer leaves the server running as your user service `hashd`. Confirm
it:

```bash
hashd status
```

It shows the server, its health, and whether the service is installed and
running.

The running release and schema version are on the Release line of
`hashd status`, in the Server health row of the Web's Settings > Diagnostics
and at the foot of its main navigation, and on the Release line of the TUI's
Diagnostics report from Settings.

## Next

- [Run hashd in the background](BACKGROUND.md): start, stop and restart the
  server service, where its output goes, and the environment it sees.
- [Upgrade a server and its runners](REMOTE.md#upgrade-a-server-and-its-runners).
