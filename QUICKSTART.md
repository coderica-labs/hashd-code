# Quickstart

## Install

**Prerequisites**

- **Git 2.46 or newer** — hashd refuses an older Git.
  - Supported: macOS, Arch Linux, Ubuntu 26.04 LTS, Fedora (current release).
  - Best effort: Ubuntu 24.04 LTS (ships Git 2.43; add `ppa:git-core/ppa`,
    then upgrade git), Debian 12 (ships Git 2.39.5; build a newer Git from
    source), and any distribution whose own packages lack Git 2.46.
  - The installer prints the commands for your system;
    [docs/INSTALL.md](docs/INSTALL.md) lists them all.
- **Node.js 20 or newer** — the agent CLIs are npm packages; that is the
  agent's prerequisite, not hashd's. `hashd doctor` prints the exact
  OS-correct install commands.
- **A coding agent** — Claude Code by default
  (`npm i -g @anthropic-ai/claude-code`), or Codex, Antigravity, OpenCode,
  Kimi, Qwen, or Copilot.
- **Your project's own tools** — hashd builds and tests your project on this
  machine, so everything a fresh checkout needs must already work here: the
  compiler or runtime, the package manager and any code generators, on your
  login `PATH`. If `git clone` followed by your build and test commands does
  not pass in a plain terminal on this machine, it will not pass in hashd.

hashd installs everything else — Python, the forge CLIs (`gh`/`glab`/`bkt`/`tea`), diff tools — on its own.

**Install**

```bash
curl -fsSL https://raw.githubusercontent.com/coderica-labs/hashd-code/main/install.sh | bash
```

The installer puts `hashd` on your PATH, fetches the forge CLIs, starts the
local hashd services, and finishes by running `hashd doctor`. It updates your
shell startup files but cannot change the shell it ran in, so open a new
terminal (or `source ~/.bashrc` / `~/.zshrc`) to get `~/.local/bin` on PATH
before the next step.

**Sign your agents in**

hashd runs every agent from its own profile. The agent's own login on your
machine is not used, so sign each agent in for hashd once.

| You have | Solo, one machine | Team server, or more than one runner |
|---|---|---|
| A Claude or ChatGPT subscription | `hashd agents login claude` | `hashd agents login claude --push` |
| Your own API key | `hashd agents login claude --method api-key` | the same |
| One key for everybody | not needed | `hashd agents login claude --scope server --method api-key` (administrator) |
| A gateway in front of the provider | add `--scope server --method api-key --base-url <url>` | the same (administrator) |

Use `codex` in place of `claude` for Codex. Other agents, and what each choice
means: [Sign your agents in](docs/AGENT_MANAGEMENT.md#authentication).

*Solo.* Run `hashd agents login claude`. Claude's own sign-in opens in your
browser and stays on this machine; hashd never sees it. `hashd doctor` prints
this command when the sign-in is missing.

*Team.* Each person runs `hashd agents login claude --push` once, from a
machine that has Claude installed and where they have joined the server
(`hashd join`). The server keeps the sign-in encrypted and
every runner can use it, so nobody signs in runner by runner. A person with no
account of their own runs on the project's key or the team's key, when an
administrator has set one. A run uses the first that exists: the person's own
sign-in, the project key, the team key.

Claude handles every stage out of the box. To use a different agent as your
only one, sign it in the same way and point every stage at it — a sign-in
alone does not change which agent the stages use:

```bash
hashd agents login codex
hashd config stages-use codex
```

**Add a project**

```bash
hashd project add /path/to/your/repo
```

Scripted, clone and multi-repo forms: [Project Setup](#project-setup) below.

**Open the Web UI**

```bash
hashd status
```

The `Server:` line prints the Web address. Open `/ui` at that address in a
browser. The browser warns that the site is not trusted — hashd generates the
server's certificate itself. Accept the warning and continue.

### Your first project

Before you add your first project, make sure its compiler, runtime and package
manager are installed and working on this machine. hashd automatically creates
the default home cache directories declared by its build adapters (such as
`~/.m2`, `~/.npm`, `~/.nuget` and Go's caches) before running stage commands,
so you do not need to run a manual build first just to create those folders.
If your project relies on another tool that creates its own folder directly in
`$HOME`, create that folder once first. `hashd project add` names the tools it
finds missing.

After installation, choose the interface you prefer:

- **CLI:** run `hashd` in a terminal. With no projects registered, it shows the
  first-project command and team connection instructions. `hashd --help` always
  shows command help; scripts and redirected output retain normal help output.
- **TUI:** `hashd watch` requires a selected project, so add one first with
  `hashd project add /path/to/your/repo` (or the Web form below), then run
  `hashd watch` to open the dashboard.
- **Web:** open `/ui` at the Web address `hashd status` prints on its
  `Server:` line (see [Install](#install); the browser's certificate warning
  is expected). With no projects, hashd asks who will use it and which tools
  you use, sets up an agent, and adds your first project from your code host,
  a URL or a folder on the server. Choosing **A team** also makes your owner
  account and restarts hashd in team mode. You can leave setup at any page and
  carry on later. Existing projects take you straight to the dashboard.

Joining an existing team? Use its server address and access from your
administrator; follow [Connect to a Server](#going-remote-connect-to-a-server).
You do not need to register the team's projects again. Web's existing-repository
path is on the server; the CLI's local-repository and upload paths are on the
computer running the client.

## Project Setup

Add a project only once its build and tests pass by hand on this machine (see
[Prerequisites](#install)).

```bash
# Register an existing local repo with the wizard
hashd project add /path/to/your/repo

# Agent / script flow: investigate first, then execute from stored defaults
hashd project add /path/to/your/repo --no-interview --suggest
hashd project add /path/to/your/repo --no-interview

# Add a repository that lives on a runner, by its path there. The add runs on
# that runner as you, with its output and prompts in this terminal; on a These
# projects runner it also puts the project on the runner's list.
hashd project add /srv/code/service --runner build-box

# Or clone and register in one step (works with any https git host).
# The server clones into ~/.hashd/repos/<name>; no local path is needed.
# The command shows the clone's progress and waits as long as the server's
# timeouts.reqs.ingest_clone_timeout allows.
hashd project add --clone https://github.com/user/repo --name myrepo
hashd project add --clone https://gitlab.com/user/repo --name myrepo
hashd project add --clone https://bitbucket.org/team/repo --name myrepo
# A repository's web page address (its front page, or a branch, folder or file
# page) is accepted on github.com, gitlab.com, bitbucket.org, gitea.com and
# Azure DevOps: the command shows the git address it clones. On a remote
# server, without --name, it names the project after the repository (a local
# clone takes its name from the target folder).
hashd project add --clone https://github.com/user/repo/tree/main/docs

# Multi-repo/container onboarding controls
hashd project add /path/to/platform --primary backend --active frontend
hashd project add /path/to/platform --all-active --repo-skip-test docs --repo-skip-build docs
# Per-repo commands, fully scripted (NAME=CMD; --repo-config NAME=FILE.yaml
# sets the same keys from a file, and a flag beats the file)
hashd project add /path/to/platform --no-interview --primary backend --all-active \
  --repo-test-cmd backend='go test ./...' --repo-test-cmd frontend='pnpm test' \
  --repo-build-cmd frontend='pnpm build' --repo-merge-gate-test-cmd backend='task test:all'

# The investigate pass prints canonical settings output such as:
#   Running project add with the following settings:
#     --name demo
#     --description "Demo trading platform"  # AI-inferred
#     --primary backend
#     --active frontend
#     --git-name "Alice"
#     --git-email "alice@example.com"
#
# It also stores those defaults in the project-add cache. The second
# command reuses them, applies any explicit flag overrides, prints the
# same canonical settings block again, and then executes project add.
#
# The wizard path still:
# - Auto-detects forge from git remote (GitHub, Bitbucket, GitLab, Gitea,
#   Azure Repos)
# - Auto-detects build systems (Makefile, package.json, Taskfile, etc.)
# - Prefills description, tech preferences, and repo settings from
#   stored defaults or fresh AI investigation when requested
# - Sets the new project as the current project on success
```

### Projects with Code Generation

If your project uses code generation (sqlc, templ, protobuf, OpenAPI, etc.), wire generation as a dependency in your build system so it runs before tests:

```yaml
# Taskfile example
tasks:
  generate:
    cmds:
      - sqlc generate
      - templ generate
  test:
    deps: [generate]
    cmds:
      - go test ./...
```

Then enter `task test` when prompted during project setup.

## Option A: CLI Workflow

```bash
# Write your requirements in a file outside the managed repo. hashd copies
# it into the repository's REQS.md and commits it, creating REQS.md if the
# repository has none:
hashd project reqs set --file ~/REQS.md   # or: hashd project reqs set < ~/REQS.md
# To edit interactively, use the requirements editor in the TUI
# (Artifacts menu) or the Web (REQS.md tab of the Plan page).

# Inspect the configured requirements artifact
hashd project reqs show

# Discover stories from REQS.md
hashd plan

# View suggestions
hashd plan list

# Quick mode (skip REQS.md)
hashd plan story "add user authentication"

# Review and approve story
hashd show STORY-0001
hashd approve STORY-0001

# Start implementation
hashd run STORY-0001

# Monitor progress
hashd show <workstream-id>
hashd log <workstream-id>

# Handle gates as needed
hashd approve <workstream-id>
hashd reject <workstream-id> -f "feedback"
hashd answer list

# Complete
hashd merge <workstream-id>
```

## Option B: TUI Workflow (hashd watch)

`hashd watch` is a viewer: it connects to running hashd services and never
starts or restarts them. The installer brings the local stack up for you; if
the services are ever down (say, after a reboot), `hashd watch` tells you
exactly what is down and the fix is one command:

```bash
hashd restart        # brings up all local hashd services
```

If work is running when you restart, `hashd restart` holds new work and waits
for running stages to reach a stopping point before it stops anything, printing
what it is waiting on. Ctrl-C cancels and stops nothing; `hashd restart --force`
interrupts instead. `--yes` does not force.

```bash
# Launch TUI
hashd watch

# Dashboard (home screen):
#   1-9           - Select workstream (opens detail view)
#   a-i           - Select story (opens story detail)
#   p             - Open plan screen
#   m             - Change autonomy mode
#   /             - Command palette
#   ?             - Help (context-aware)
#   q             - Quit

# Workstream Detail:
#   G             - Run workstream
#   a             - Approve (human review gate)
#   r             - Reject with feedback
#   R             - Reset workstream
#   d             - View diff
#   l             - View log
#   v             - View review
#   t             - View timeline
#   P             - Create PR/MR
#   m             - Merge
#   C             - Open chat
#   Esc           - Back to dashboard

# Story Detail:
#   A             - Approve story (draft -> approved)
#   E             - AI edit story
#   G             - Create workstream and run
#   C             - Close/abandon story
#   Esc           - Back to dashboard

# Plan Screen:
#   d             - Discover stories from REQS.md
#   1-9           - Create story from suggestion
#   s             - New story
#   b             - New bug
#   Esc           - Back to dashboard
```

## Autonomy Modes

Hashd supports three autonomy modes, configurable per-project:

| Mode | Behavior |
|------|----------|
| **supervised** | Human approves at each gate |
| **gatekeeper** (default) | Auto-continue if AI confidence >= 90%, human approves at merge |
| **autonomous** | Auto-continue commits + auto-merge if thresholds met |

Set during project setup or change anytime:

```bash
hashd project config set autonomy gatekeeper
hashd project config show autonomy
hashd project config diff
```

Override per-run: `hashd run --supervised`, `hashd run --gatekeeper`, or `hashd run --autonomous`

## Telegram Bot

Manage your full workflow from mobile:

```bash
# 1. Create a bot via @BotFather on Telegram, copy the token
hashd connector telegram bot <YOUR_TOKEN>

# 2. Start the bot
hashd connector telegram start

# 3. Pair your account, then open the bot privately, tap Start and send the code
hashd connector telegram connect
```

The bot also auto-starts when you run `hashd run`. Send `/` for the button menu.

Each user runs `hashd connector telegram connect`, opens the project’s bot privately, taps Start, and sends the code. Notifications go to that recipient’s bound account only while they can still read the project. Unbound users receive no Telegram notifications; there is no shared-chat fallback. This applies in solo mode too.

## Shell Completion

```bash
# Bash (managed automatically by setup.sh and dist/install.sh)
source <(hashd completion bash)

# Zsh (managed automatically by setup.sh for source installs)
autoload -Uz compinit && compinit
source <(hashd completion zsh)

# Fish
hashd completion fish > ~/.config/fish/completions/hashd.fish
```

## Multi-Project Setup

```bash
# Register another project
hashd project add /path/to/another/repo

# List projects (* = current)
hashd project list

# Show, switch, or clear the current project
hashd project use
hashd project use <project-name>
hashd project use --clear

# Or use --project flag
hashd plan list --project <project-name>

# Inspect configured project artifacts
hashd project reqs show
hashd project spec show
```

## Going Remote: Connect to a Server

Everything above sets up **local mode** -- client and server on your machine, one implicit user, no auth. If you're a solo developer on your own box, you're done; skip this section.

To drive a `hashd-server` running on another machine (a box in the closet, or a shared team server), join a client to it with a one-time link. The link carries the server's certificate authority pin, so there's no separate certificate step.

```bash
# --- Solo: on the server host, open it to your other devices ---
hashd network on
hashd pair                         # prints a one-time join link (send it privately)

# --- Team: on the server host, invite a teammate ---
hashd invite alice@example.com     # prints Alice's one-time join link to send her

# --- On the client machine: join and use ---
hashd join '<join-link>'           # first time on a Team server: choose a password
                                   # (without a terminal, pipe it on stdin)
hashd status             # shows the server, your identity, and health
hashd agents login claude --push   # your agent sign-in, kept by the server for every runner
hashd list -p <project>
hashd list --mine -p <project>   # only the stories and workstreams you own
hashd list --needs-me -p <project>   # only what waits on your decision or answer
hashd watch -p <project>

# Return to local behavior:
hashd server unset
```

Full trust model, team mode and the password-login alternative: **[docs/REMOTE.md](docs/REMOTE.md)**; troubleshooting: **[docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md#network-and-remote-connections)**.

## Quick Reference

| Task | CLI | TUI |
|------|-----|-----|
| Discover stories | `hashd plan` | Plan screen (`p`), press `d` |
| Create story | `hashd plan story "title"` | Plan screen (`p`), press `1-9` |
| Quick story | `hashd plan story "title"` | Plan screen (`p`), press `s` |
| Quick bug | `hashd plan bug "title"` | Plan screen (`p`), press `b` |
| Approve story | `hashd approve STORY-xxx` | Story Detail, press `A` |
| View REQS/SPEC | `hashd project reqs show`, `hashd project spec show` | - |
| Run implementation | `hashd run STORY-xxx` | Workstream Detail, press `G` |
| View progress | `hashd show <ws>` | Select workstream `1-9` |
| Approve work | `hashd approve <ws>` | Workstream Detail, press `a` |
| Reject work | `hashd reject <ws> -f "..."` | Workstream Detail, press `r` |
| Merge | `hashd merge <ws>` | Workstream Detail, press `m` |
| Chat with AI | `hashd chat` | Any screen, press `C` |
| Search | `hashd search "query"`; `project:all` or `project:a,b` searches several projects (by project name, newest first within each; unreadable ones are named), `-project:a` leaves one out | Dashboard, press `/` |
| Diagnose issues | `hashd doctor` | -- |

Search accepts words and quoted prefix phrases, qualifiers, AND, OR, NOT and nested parentheses. AND, OR and implicit AND evaluate left to right with equal precedence; NOT binds to the following term or group. Parentheses override that order. Comma values are alternatives within one qualifier; a leading - excludes the whole list and is only supported on qualifiers. For example, `alpha OR beta AND gamma` means `(alpha OR beta) AND gamma`. `--kind` restricts every alternative. Without project qualifiers, searches stay in the current project; project expressions range over visible projects. Positive and leading `-` story qualifiers require a story association; Boolean NOT complements its operand.

## Further Reading

Learn the system:

- **[docs/how-hashd-works.md](docs/how-hashd-works.md)** -- the mental model: entities, gates, the event log, and provenance
- **[docs/walkthrough.md](docs/walkthrough.md)** -- one feature start-to-finish, spec to merged commit
- **[docs/glossary.md](docs/glossary.md)** -- canonical term definitions
- **[docs/watch.md](docs/watch.md)** -- the `hashd watch` TUI: the three views and the keys that move between them
- **[docs/provenance.md](docs/provenance.md)** -- the audit/lineage story (`hashd lineage`, SLSA/in-toto export, hash-chain verify)

Reference:

- **[WF.md](WF.md)** -- Workflow states, guards and recovery; [command reference](docs/walkthrough.md#command-reference) for interface usage
- **[RELEASE_NOTES.md](docs/RELEASE_NOTES.md)** -- Version-by-version release notes
- **[docs/INSTALL.md](docs/INSTALL.md)** -- Install the server: requirements, forge and agent sign-in, updating
- **[docs/AGENT_MANAGEMENT.md](docs/AGENT_MANAGEMENT.md)** -- Agent switching, auth, per-project overrides
- **[docs/REMOTE.md](docs/REMOTE.md)** -- Remote and team servers: TLS trust, accounts, tokens, pairing
- **[TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)** -- Common issues and fixes
- **[CONNECTORS.md](docs/CONNECTORS.md)** -- External integrations (GitHub Issues, Figma)

