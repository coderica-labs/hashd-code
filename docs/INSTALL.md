# Install hashd

This page installs a hashd server on your machine and leaves it running. To
add a runner on another machine, see [Add a runner](ADD_RUNNER.md).

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/coderica-labs/hashd-code/main/install.sh | bash
```

The installer provides a Python 3.11+ runtime (bootstrapping [uv](https://github.com/astral-sh/uv) when your system has none, so PEP-668 "externally-managed-environment" boxes like fresh Arch and Homebrew Python just work), puts `hashd` on your PATH, fetches SHA-verified forge CLIs, and, unless `--without-start` is given, starts the local hashd services and finishes by running `hashd doctor`.

The server service the installer registers: [BACKGROUND.md](BACKGROUND.md#run-the-server-in-the-background). In a container, hashd runs with `hashd start --foreground` as the main process: only the ops root (`HASHD_OPS_ROOT`) needs to persist, and `hashd start` prepares an empty one.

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
runners").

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
secret. The same settings are on the Web's Server > Company sign-in page.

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
device code (`hashd login --sso --device-code`, and what `hashd login --sso`
uses over SSH or where no browser can open) is off until
`hashd config set sso.login.device_code true`; pair that with an Entra
Conditional Access policy for the device code flow. How it works:
docs/ARCHITECTURE.md, **Company sign-in to hashd**.

If your tenant does not let users consent to apps, a tenant administrator
grants consent once under the app's **API permissions** > **Grant admin
consent**, or at
`https://login.microsoftonline.com/<tenant>/adminconsent?client_id=<application-client-id>`.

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
