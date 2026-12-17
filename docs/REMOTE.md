# Network access

hashd runs locally by default in Solo mode. **Network access** lets other
devices connect to the same installation. It is off by default in Solo and on
by default in Team. The server detects its reachable addresses; no adapter or
IP address needs to be chosen.

Use **Settings → Network access** in the TUI, or **Settings → Server → Network
access** in the Web. Both show the server's current settings, reachable addresses,
paired devices, runners, and the actions available to the signed-in person.

## Open a Solo installation to another device

On the server machine:

```bash
hashd network on
hashd network status
hashd pair
```

Turning Network access on or off restarts the managed server and Web processes.
The command and settings screen show the restart notice before applying the
change. The server runs that restart as `hashd restart` would; on Linux with a
systemd user manager it runs in its own scope, so a server run by the user
service `hashd` is stopped and started again by it. A Network access or
outbound proxy change made while that restart is still running is refused and
nothing is saved; make it again once the restart finishes. hashd-server serves HTTPS whether access is on or off; with access on it
listens on all interfaces. Requests from another device require authentication. Managed hashd-web stays
on loopback in every mode; browsers reach it through hashd-server's HTTPS
`/ui` and `/join` relay.

`hashd pair` returns a one-time join link and its expiry. Send that link through
a private channel. A paired device acts fully as the Solo owner; it is not a
read-only viewer. Its access can be revoked independently later.

On the other device, open the link in a browser, or run:

```bash
hashd join '<join-link>'
hashd status
hashd watch -p <project>
```

The client tries the addresses carried by the link in order, verifies the
server, and saves its connection and sign-in. Each link can be redeemed once;
create a new link for each device. Links carry credentials: keep them out of
shared logs, screenshots, and issue reports.

To close network access again, run this on the server machine:

```bash
hashd network off
```

hashd-server returns to a localhost-only HTTPS listener; managed hashd-web
remains on loopback. Existing pairings can be managed from Network access; turning the
listener off is not a replacement for revoking an unwanted device.

## Invite someone to a Team server

From an authorized account on the server:

```bash
hashd invite alice@example.com
```

Send the returned join link to that person. The invitation belongs to that
account; first-time setup lets the person choose a password. The email is
matched ignoring case, so inviting `Alice@example.com` again sends a new link
to the same person rather than adding a second one. Inviting the email of a
removed person brings them back (see below). They open the link
in a browser or use `hashd join '<join-link>'` on their machine.

With company sign-in on and passwords for the server owner only
(`sso.login.password owner_only`), the person does not use the join link:
they sign in with **Sign in with Microsoft** on the Web login page, which
activates them. Invite the name the person signs in to Microsoft with (their
UPN); a first sign-in is matched to the invited email by that name.
`hashd login --sso` signs the command line in through the browser on the
person's machine and saves the server with the token. Over SSH, or where no
browser can open, it needs a device code, which an administrator turns on
with `sso.login.device_code` (off by default). The setup is
in [INSTALL.md](INSTALL.md) and the Web's Server > Company sign-in page.
A person whose company sign-in is refused because they were not invited, or
because their invitation expired, is told to ask an administrator, who invites
them with `hashd invite`. A removed person is told to ask an administrator
about their access. On a server where company sign-in is not enabled, a
person who tries it is told to sign in with their password (`hashd login
<email>`).

Team mode keeps per-person identity and ownership. Only a story's owner may
change it, and assignment remains open-grab. Unassigned work does not run and
takes no change until someone takes it with `hashd assign`; closing it takes it
for the person closing. Work in flight cannot be unassigned.
Server settings are available only when the server offers their actions. The
TUI and Web do not grant permissions independently.

Each person signs their agent in once, from a machine that has the agent
installed and where they have joined this server (`hashd join`). Without a sign-in, their work runs only on a project key or team
key that an administrator has set.

```bash
hashd agents login claude --push
```

The server keeps that sign-in for every runner. Use the agent the stages are
set to. The other ways to sign in, and shared keys:
[Sign your agents in](AGENT_MANAGEMENT.md#authentication).

## Runner guide

| Topic | How it works |
|---|---|
| Which account a run uses | Every launch walks one automatic credential ladder on the server host and on remote runners alike: the work owner's (or requester's) sign-in on that runner first (a live personal registration, or the owner's harness login on that machine when nothing is registered or the registration is set to `manual`), then the project's shared API key, then the team's server-wide API key. A dead owner registration or signed-out login moves on to the shared rungs, while an unreadable sign-in probe refuses immediately instead of falling through. A missing or dead shared key, or an agent/transport without an API-key proxy form, skips that shared rung. Project and team keys never leave the server: they are served only through the server's agent proxy via a loopback forwarder and placeholder key. In Solo mode, host-environment and profiled-agent project credential-variable fallbacks apply only after both shared keys are unavailable; otherwise a launch with no usable rung fails with sign-in instructions. See [Shared project and server API keys](AGENT_MANAGEMENT.md#shared-project-and-server-api-keys) and [Agent credentials and auth preflight](ARCHITECTURE.md#agent-credentials-and-auth-preflight). |
| Runner drops out | The stage stops on the runner, which keeps its checkout, edits, session, journal and any finished result. The story keeps its runner assignment, the attempt stays open, and CLI, TUI and Web show the work waiting for the runner by name. The stage's existing deadline still bounds the wait, and when it passes the existing deadline-expired failure and its next steps apply. |
| Runner comes back | Waiting owners re-read at once, including after a server restart or a reconnect of the same process. A kept finished result lands once. A stopped stage resumes on the same runner from what it kept, and implementation resumes its agent session. Work not yet started is offered again. If a story moved off this runner while it was away, the old attempt is fenced and its result cannot land. On every connection the runner asks the server which of the stories it holds are still its own, and removes what it holds of the others. |
| What a runner holds | A clone per person, project and repository; a checkout per story; and each story's workspace state, operation and run records and retained consoles. Each item carries a note naming its project, and its story or the address it was cloned from; an item with no note is never deleted. A runner owns the open stories placed on it and the stories whose archive is unfinished. When it connects, and again whenever the server tells a connected runner that a story it holds has moved off it, closed or finished its archive, it names every story it holds and the server answers for each: still its own, no longer its own, or cannot say. For a story no longer its own the runner stops any attempt of it, then removes its checkout (uncommitted changes included) and its branch unless the story's close kept it. A story moved to another runner keeps its other records; a closed, abandoned or removed story loses them too. A story whose checkout is in use, or that the server cannot speak for, is kept for a later connection. The runner also names its clones and the projects it keeps code maps for: it removes a clone once its project or repository is removed and no checkout is registered in it, removes a removed project's code maps, and keeps only the code maps of an existing project's open stories. What the runner could not remove, and the changes a removal discarded, are recorded on the story, or on the runner when no story applies. Agent sign-ins, sessions and tools are never touched. |
| Runner drops out during Merge | A Merge leaves the chute immediately. Hashd withdraws its request or grant and releases its merge lock. The story keeps its runner and checkout, and shows a merge stop naming the offline runner. |
| Runner comes back after a Merge stopped | Run `hashd merge` again. It checks whether the work landed, finishes any outstanding archive, or queues a fresh merge against the current target. The stopped attempt stays closed. |
| Refine a story | The story's runner performs agent routing, browser classification, drafting and sequencing. A story can refine before its first workstream exists. The server keeps the project planning and requirements locks and applies the answer. |
| Edit a story | The story's runner runs the editing and sequencing turns for a revision, an answer to an edit question, the edit after the final answer, and an edit of a story that holds an Arc proposal. The edit gets its runner and is refused as a refine is. The server keeps the project planning and requirements locks and applies the answer. |
| Split a story | The story's runner runs the plan_split agent for a split the operator requested, a revised split an answer asks for, and the autonomous size take's split. The split gets its runner and is refused as a refine is. The server keeps the project planning lock and stores the proposal as the story's pending breakdown clarification. |
| Propose an Arc | The story's runner runs the plan_split agent in Arc mode for every Arc proposal attempt: the first request, a revision, a retry, and the attempt that resumes after a round of questions is answered. The attempt gets its runner and is refused as a refine is; a refusal fails the attempt with its reason. The server keeps the project planning lock and stores the runner's proposal, or the questions it asks, on the story's Arc proposal. |
| Return a descoped criterion's prose | Descoping a draft's criterion runs the planner that matches the criterion to its REQS prose on the story's runner. The return gets its runner and is refused as a refine is; a refusal leaves the criterion live and unchanged. The server keeps the project planning and requirements locks, checks the runner's answer against the REQS text it sent, and writes the returned prose to REQS. |
| Rule on a requirements conflict | The workstream's runner runs the acceptance-criteria amendment deriver for the ruling, in the workstream's checkout; the server reads its input, decides the result and posts the yes/no proposal, or applies the ruling as guidance. A ruling given while the runner is offline is refused at once (`runner.offline`), and one on a workstream with no runner is refused (`runner.unassigned`): the ruling is not saved and the question stays open. Reconnect the runner or move the story, then answer again. A yes or no on a posted proposal is recorded as other answers are. |
| Suggest a repository's settings | `hashd project repo edit <repo> --suggest` and `hashd project interview --suggest` on a registered project detect each registered repository on one runner the requester may use, chosen as a new story's runner is, on the requester's clone there (made when they have none) at the repository's default branch, with their sign-in on that runner. The server renders the detect prompt from its own checkout of the repository, with its prompt templates and the project's overrides, and the runner gets only the rendered text. The prompt's manifest, README and file listing come from the server's checkout; the files the agent reads come from the repository's published default branch. With no eligible runner the request is refused (`placement.no_eligible_runner`). If the runner is lost, or its launch fails, that repository's detection fails naming the runner; ask again. The add-project wizard's detection runs on the server, and a failure it cannot recover from by retrying is recorded as a failed result carrying its Diagnostic, so the waiting command reports it at once. A detection whose server worker dies, or that is cancelled, ends without a result, and the waiting command says so; ask again. |
| Suggest a description or tech stack | `hashd project describe --suggest`, `hashd project tech --suggest` and `hashd project repo edit <repo> --suggest` run the pm_describe agent on one runner the requester may use, chosen as a new story's runner is, on the requester's clone there at the repository's default branch, using the requester's sign-in on that runner when available, otherwise a usable shared API key for the project or the server. With no usable account the request ends with the sign-in Diagnostic. With no eligible runner the request is refused (`placement.no_eligible_runner`). If the runner is lost while it works, the request fails naming the runner and no further step is launched; ask again. A multi-repository project's description and tech read every non-ignored registered repository's view on that runner. The server keeps the describe's events, transcripts and agent calls, and the proposals are reviewed there. The add-project wizard still runs on the server. |
| Propose a directives revision | `hashd directives ai-edit` and `hashd directives ai-edit project` run the pm_edit agent on one runner the requester may use, chosen as a new story's runner is, in the requester's clone there of the project's root at its default branch (a view of every non-ignored registered repository for a multi-repository project), using the requester's sign-in on that runner. The server renders the prompt from the level's current text and the instruction, and the runner gets only the rendered text. With no eligible runner the request is refused (`placement.no_eligible_runner`) and nothing is dispatched. The agent is launched once per request; if the runner is lost, or its launch fails, the request fails naming the runner; ask again. The server keeps the edit's events, transcripts and agent calls, and nothing is saved until the person confirms the proposal, whose save is refused if the directives have changed since. `hashd directives ai-edit workstream <ws>` runs the same way on the story's assigned runner, acting as the story's owner, refused when the story has no runner (`runner.unassigned`), its runner is offline (`runner.offline`, with the move step) or the owner may not use it. If that runner is lost, or the story moves to another runner while the proposal is drafted, the request fails naming the runner; ask again. |
| Where a chat turn runs | A conversation whose story is placed on a runner runs each turn there, as the person sending. Any other conversation goes back to the runner its last turn ran on, while that runner is connected and admits the sender. A first turn, or one whose last runner cannot be used, runs on the server's own runner when it is connected, admits the sender and the sender can run the chat agent there; otherwise on a runner the sender may use, chosen as a new story's runner is. With no eligible runner the send is refused (`placement.no_eligible_runner`) and nothing is written. A chat never assigns a story to a runner. |
| What a chat turn reads | When the conversation's story has a checkout on its runner, the agent reads that checkout: the story's current files, uncommitted changes included. It reads them without taking the checkout's lock or the clone's, so a turn never waits on the story's running work, and it cannot write there. In a project with one repository the checkout is the agent's working directory; in a project with several, the checkout stands in a directory of the story's own under its repository's name, beside the sender's chat views of the other repositories that are not ignored. A checkout not there yet, or still being set up, is not used. Otherwise, in a project with one repository, the agent reads the sender's chat view of it on that runner at its default branch. In a project with several, the agent reads one directory per person and project on that runner, holding the sender's chat view of each repository that is not ignored under the repository's name, at its default branch; it is the same directory every turn, so the conversation's agent session continues in it. A view is one checkout per person, project and repository, brought to the default branch's current commit at the start of each turn and left in place between turns, so another turn reading it may see it advance; it is removed with its clone. The agent cannot write there. The turn's attachments and referenced stored sources travel with it, once; a later turn sends no earlier file's contents, and names each by where the runner keeps it. When that runner does not hold one -- the conversation has moved there from another runner -- the agent asks for it with its `get_conversation_file` tool, and a copy fetched that way lasts for the turn. A turn whose own message and files exceed the delivery limit is refused before the message is saved. |
| A chat's agent session | A conversation continues its agent session only while its turns run on the runner and in the working directory the session was saved in. A turn anywhere else -- another runner, or the story's checkout after the chat view, or the directory holding the story's checkout after the project's plain directory, or the other way round -- starts again from the conversation's history. That fresh start carries the last question and its reply, then the first message and the most recent messages up to `stages.chat.restart_history_chars` (default 16000 characters), each whole; the prompt names the messages it leaves out, and the agent reads them with its `read_conversation` tool. Only a turn whose prompt and own files exceed the delivery limit is refused, before its message is saved. |
| Runner offline or lost during a chat | A conversation on a story whose runner is not connected is refused when the message is sent (`runner.offline`), naming the runner and showing how to move the story; chat never moves it. A runner lost during a turn, or a story moved to another runner while it runs, fails the turn naming the runner, and nothing from that runner lands. Stopping a turn keeps the text already streamed. A stopped or lost turn still keeps its record of the prompt and the output that arrived. |
| Discover work | `hashd plan discover`, with or without `--resume`, and the same dispatch from the TUI and Web, run the discovery scan on one runner the requester may use, chosen as a new story's runner is, on the requester's clones there of the project's root and of every primary, active and reference repository at their default branches, using the requester's sign-in on that runner. The agent has the same tools as before: hashd's own MCP tools under a run token for the requester, and the project's repository MCP servers with the requester's accounts. The server brings the requirements up to date, renders the prompt and sends the requirements it read; a local SPEC is sent as content. With no eligible runner the request is refused (`placement.no_eligible_runner`) and nothing is dispatched. If the runner is lost while the scan works, the discovery fails naming the runner, offers no resume, and keeps the existing suggestions; ask again. The tech tree then runs on the same runner, continuing the scan's session there (or starting fresh when that session is gone). If the runner is lost while the tree works, the new suggestions stay and the discovery completes reporting the tree as failed, naming the runner. The server keeps both legs' transcripts and agent calls, saves the suggestions and stores the tree. |
| Runner drops out during an edit | Hashd ends the edit as failed and records the offline runner on the story. The project planning and requirements locks are released and the feedback is kept. An answer from the returning runner is never applied. Reconnect the runner or move the story, then edit again; the edit is redone from the current story, the saved feedback and any saved answers. |
| Runner drops out during a split or Arc proposal | Hashd ends the split or Arc proposal attempt as failed and records the offline runner on the story. The project planning lock is released, so other stories can plan. An answer from the returning runner is never applied. Reconnect the runner or move the story, then request the split again or retry the Arc proposal attempt. |
| Runner drops out during a criterion return | Hashd ends the return as failed and records the offline runner on the story. The project planning lock is released, so other stories can plan, and the criterion stays live and unchanged. An answer from the returning runner is never applied. Reconnect the runner or move the story, then descope the criterion again; the return is prepared from scratch. |
| Runner drops out during an acceptance-criteria amendment | Hashd ends the derivation at once and applies the ruling as guidance only, with a note naming the offline runner: the run resumes with the ruling, the requirements-conflict question is closed, and a declined amendment outcome naming the runner stays on the workstream and story until a later amendment replaces it. A proposal already posted, or a resume already underway, finishes instead. An answer from the returning runner is never applied. The resumed run waits for its runner; reconnect it or move the story. |
| Runner drops out during refinement | Hashd ends the attempt and records the offline runner on the story. A server write already underway finishes first. The story stays assigned. Reconnect the runner or move the story, then use `hashd story retry`. A returning runner settles the ended attempt from the server record. |
| Where a story runs | Runner access applied to the story's owner is the only rule — there is no project runner preference. Every new story receives its runner assignment when it is created. When a story is closed, reopened, or run again (including a run that creates a new workstream for it), the story stays on the runner it was assigned. `hashd story runner set <story> <runner>` and the story's runner picker can move it before or after it starts. A run that names another runner with `--runner` is refused and names the assigned runner. |
| Which repository Go runs in | The story's recorded repository: Go launches no agent to choose one, since a story's repository is chosen when the story is planned. A story with no recorded repository is refused and planned again; a project with no primary or active repository is refused too. |
| Creating a story with a named runner | Run `hashd plan story --runner <runner>` or `hashd plan bug --runner <runner>` (by runner ID or unique name; `--arc` children use the same named runner), or choose a runner on the Web Plan page's quick-create form or the TUI new-story/bug form (leave it empty for the automatic choice), to assign the new story to that runner at creation. Hashd admits the runner by access, version, and connection for the story's owner and project; an unknown name or refused runner stops creation without writing a story or dispatching planning. |
| Creating a story without a named runner | Hashd chooses automatically among the connected, compatible runners whose access admits the story owner's work for the project, picking the runner with the lowest load ratio across all projects (nonterminal workstreams assigned to that runner divided by its configured capacity, `runners.capacity.<runner-id>`, default 4), breaking ties by lower runner ID. Split children, Arc children, accepted suggestions, copies, and tracker pull-ins always use this automatic choice for each new story's own owner and do not inherit a source or parent story's runner. |
| No eligible runner | Story creation (or the first refine or run of an older unassigned story) is refused (`placement.no_eligible_runner`), naming the story's owner and project, and nothing is written or dispatched. Register and connect a private runner (`hashd runner add <name> --access private`), or ask a server administrator to register a runner open to the project (`hashd runner add <name> --project <project>`), then retry once a compatible runner is connected and admits the project. |
| Move off an offline runner | Use `hashd story runner set <story> <runner>` or the runner picker. Before the story has a workstream, the move changes its assignment with no checkout to transfer. For started stories, Hashd ends the old run if it was interrupted in a stage or was waiting between stages. It asks before discarding unpublished work. Use Go on the destination to rebuild from the published story branch or the recorded base. A published gate decision stays on the story. |
| Action started while the runner is offline | A verb that needs the assigned runner refuses immediately, naming it and showing how to move the story when the workstream is movable. Reopen instead asks you to reconnect the runner holding the closed story's checkout. |
| Run started while assigned runner is offline | The run is refused immediately (`runner.offline`), naming the offline runner, before any workstream is claimed or started. Hashd does not fall back to another runner or to the server. Reconnect the runner, or move the story with `hashd story runner set <story> <runner> -y`. |
| Upgrading the server to this release | Each story whose work was placed on a runner keeps that runner and epoch. Every other story is unassigned: a story without a workstream gets its runner, by the same rule (the named runner, else the least-loaded connected, compatible runner that admits the owner's work), when its first refine or run starts, or can be assigned with `hashd story runner set`. A story that already has a workstream and no runner is refused its run until a runner is set with `hashd story runner set`. Work in flight continues on its runner; runners are not probed and checkouts are not moved. |

## Add a runner

See [Add a runner](ADD_RUNNER.md).

## Change a runner's access

Change an active runner's access level after registration with:

```bash
hashd runner access build-box --access anyone
hashd runner access build-box --project alpha --project beta
hashd runner access build-box --access private
hashd runner access build-box --access private --owner alice@example.com
```

`hashd runner access` accepts the same `--access anyone|private`, `--project`
(repeatable) and `--owner <email>` flags as `hashd runner add`, requires a
selection, and never prompts:

- **Private runner**: only its owner may change its access (even a server
  administrator who is not the owner cannot). Its owner may widen it to
  `--access anyone` or `--project <name>` without administrator approval. A
  Private runner keeps its current owner; naming another `--owner` is refused.
- **Shared runner** (`Anyone` or `These projects`): only a server administrator
  (owner or admin role) may change its access. Converting a shared runner to
  Private takes an active `--owner` and defaults to yourself.
- **Local runner**: `hashd runner access local` accepts `--access anyone` or
  `--project`; Private is refused, since the server's own runner is shared and
  has no owner.

Work already placed on the runner drains to completion under its current
placement; only new placements follow the new access level.

To rejoin an existing runner after a CA change, its owner or a server
administrator issues a fresh link:

```bash
hashd runner join-link build-box
```

Pass that private link to `hashd runner connect -` on the same runner, then
restart its runner process. This preserves its ID, project grants, placements,
assignment journal and agent homes. Do not register a replacement with `runner
add`. Issuance replaces any earlier unused link; the current session stays valid
until redemption. The link expires one hour after issuance, regardless of when
the runner was registered. Drain running stages before restarting the process.

## Reachable addresses and trust

`hashd network status` and Network access settings show the same ranked list:
Public URL, Tailscale MagicDNS with a working browser-trusted certificate, a resolvable `hostname.local`, the default-route
LAN address, and other eligible interface addresses. Unavailable candidates
are omitted. Loopback, link-local, and container bridge addresses are not
advertised. A listed interface address does not open a firewall or establish a
route from another network; allow access only from the devices or networks
that should reach the server.

Direct HTTPS connections use a persisted hashd certificate authority. Join
links carry its CA pin, and the client saves the CA trust separately from its
sign-in. Server certificates cover the detected names and addresses. A changed
address can get a new serving certificate without replacing the CA or breaking
existing pairings.

Local connections use HTTPS too. Every automatically generated serving
certificate covers `localhost`, `127.0.0.1` and `::1`, and the CA persists
across restarts; a supplied certificate covers the names it was issued for. A local `http://`
address, from the built-in default, `HASHD_SERVER_URL`, `--server` or a saved
connection, is dialled as `https://` with the same host, port and path, and
keeps the sign-in and CA trust saved for it. A loopback address without a
port keeps its port 80 (`http://127.0.0.1` dials `https://127.0.0.1:80`); a
remote `http://` address is left as given.
Saved connections record the `https://` address: `hashd server set`, `hashd
restart` and a runner's start save it.

CLI join saves trust for hashd clients; it does not install the CA into the
operating system or browser. A browser opening a direct hashd HTTPS address
needs the installation's CA trusted by that browser. The server's public CA
certificate is `~/.hashd/tls/ca.crt` (under the configured ops root); distribute
only that certificate, never `ca.key`. A Public URL with a system-trusted
certificate avoids this browser trust setup.

Clients also accept a certificate trusted by the system trust store for the
URL's hostname. This supports a TLS-terminating load balancer, Tailscale HTTPS,
or a corporate certificate. A failed certificate check is a refusal, not a
reason to disable verification; re-join with a fresh trusted link if the
installation's CA changed.
A CLI command against a server whose certificate no authority the machine
trusts has signed (`server.certificate.untrusted`) sends nothing and says how
to trust it: set `HASHD_SERVER_CA_CERT` to the text of the server's
`tls/ca.crt`, use the server's public address if its certificate comes from a
trusted authority, or join with a link from an administrator
(`hashd join '<link>'`).

Old tokens containing a serving-certificate fingerprint and the old
`hashd server set --token` pairing flow are not supported. Existing remote
clients and runners must re-join using new links.

### Browser-trusted HTTPS over Tailscale

With Network access on, hashd asks the local tailscaled for a certificate when
a client connects to this machine's discovered `*.ts.net` name. Tailscaled
issues, caches, and renews it; hashd has no certificate setting or renewal job.
Other names and IP addresses keep the installation's configured certificate.
CLI, TUI, and Web Network access status report whether the Tailscale certificate
works, with the reason and recovery steps when it does not. Join links prefer
the Tailscale name over other detected addresses only while its certificate
works; an explicit Public URL remains first.

Enable **DNS > HTTPS Certificates** in the Tailscale admin console. Tailscale
shows its Certificate Transparency disclosure there: the certificate's machine
name becomes public. If tailscaled refuses hashd's user, set
`TS_PERMIT_CERT_UID=<hashd-server user>` in `/etc/default/tailscaled` and restart
tailscaled. Refresh Network access afterwards; hashd needs no restart.

On failure hashd keeps serving its configured certificate, so a browser may
still need the hashd CA. This integration uses tailscaled's Linux Unix socket;
it does not use Tailscale Serve, which makes tailnet connections appear local
and would bypass solo mode's loopback boundary.

Self-hosted tailnets are version-dependent: Headscale 0.29.7 cannot issue node
certificates; 0.30.0 adds support with a DNS challenge provider. This integration
selects only the local `*.ts.net` name. For a self-hosted domain use your own
certificate and Public URL.

### Private certificate authorities

Install the private CA into the client's system trust store. Python clients,
including the TUI and Telegram bot, also honor `SSL_CERT_FILE`:

```bash
SSL_CERT_FILE=/path/to/company-ca-bundle.pem hashd watch -p <project>
```

The file must contain the CA certificates needed to verify the server. Keep
hostname verification enabled.

## Public URL and load balancers

Set **Public URL** to the HTTPS address people and runners use. It is advertised
first and used in join links; it does not provision DNS, a load balancer, or a
certificate at that load balancer.

```bash
hashd network url https://hashd.example.com
hashd network status
```

To return to automatically detected addresses:

```bash
hashd network url --clear
```

For an AWS Application Load Balancer with an ACM certificate:

1. Create an HTTPS listener for the Public URL's hostname, using its ACM
   certificate, and point DNS at the ALB.
2. Enable Network access on hashd and restrict backend ingress to the load
   balancer. Configure an **HTTPS** target group for hashd-server's port. ALB
   accepts the target's hashd-issued certificate; clients verify the ACM
   certificate at the listener.
3. Route both API and browser requests, including `/ui`, `/ui/*` and `/join`,
   to that **HTTPS** target group. hashd-server relays browser requests to
   managed hashd-web over loopback HTTP. Managed Web has no external listener
   or separate ALB target group; clients use one HTTPS origin.
4. For hashd-server health checks, use `/health` and allow **200 and 401** as
   success codes. An authenticated server can answer a tokenless probe with
   401; that does not mean its listener is unhealthy.
5. Set the idle timeout **longer than 30 seconds**. Event streams and log/chat
   streams send heartbeats every 30 seconds. The runner's separate check-in
   does not keep an idle event-stream connection alive. Preserve streaming;
   do not buffer responses until completion.
6. If AWS WAF uses the managed core rule set, exclude
   **SizeRestrictions_BODY** on hashd-server API paths. Runner result bodies
   exceed 8 KB. Scope that exception to the API paths rather than unrelated
   applications behind the same load balancer.
7. Set the Public URL, then create fresh join links through that address.

Keep authentication enabled on the backend. Proxy headers do not grant
localhost access. Do not place a public proxy in front of a localhost-only Solo
listener and treat its loopback exemption as remote authentication.

## Outbound connections

hashd calls these outside addresses, and only when the named condition holds:

| Address | When |
|---|---|
| The project's git remotes | Fetch, push, rebase and merge of a project's repository, from the server or the runner that holds the worktree |
| The forge's API (GitHub, GitLab, Gitea, Bitbucket, Azure DevOps), through its CLI (`gh`, `glab`, `tea`, `bkt`) or REST | Opening, reading, updating and merging pull requests, review threads and forge sign-ins |
| Each agent's provider endpoint (for example `api.anthropic.com`, `api.openai.com`, or a configured `base_url`) | An agent hashd launches calls its provider; the server calls it itself when it forwards an agent's requests with a shared key, and when it checks a shared key |
| Each installed agent's declared hosts (`network_hosts`): `api.anthropic.com` and `platform.claude.com` for Claude Code; `auth.openai.com` for Codex. An API host is contacted only when every run of the agent on that runner uses it, not when runs on that runner go to another endpoint | A runner reports its setup: one unauthenticated `HEAD /` to each, to report a host it cannot reach |
| The address a stage's own environment (a project's included) sends its agent to, when it is not a declared host | A stage's preflight, before the agent launches: one unauthenticated `HEAD /`, through the proxy that environment names |
| AWS STS and the Bedrock endpoint of the configured region | A shared agent credential names an IAM role |
| `models.dev`, `raw.githubusercontent.com` (LiteLLM prices) and `pricing.us-east-1.amazonaws.com` | Pricing agent usage for cost reports. Set `pricing.litellm_url`, `pricing.models_dev_url` or `pricing.bedrock_base_url` (system scope, administrators only) to fetch that catalogue from an internal mirror instead; a region's Bedrock catalogue is fetched from the base followed by `/<region>/index.json`. Set `pricing.catalogue_fetch` to `false` to turn all three catalogue fetches off; usage is then priced from `pricing.overrides` and any catalogue snapshot already under `<ops>/cache/`. |
| Connector endpoints: Jira and Confluence (`api.atlassian.com`, the Atlassian site), Linear (`api.linear.app`), ClickUp (`api.clickup.com`), Figma (`api.figma.com`, and each SVG export URL Figma returns when an uncached frame is resolved, which can be on another host), GitHub, Azure Boards (`dev.azure.com`, `almsearch.dev.azure.com`) | A project enables that connector |
| Remote MCP servers a repository declares, and their OAuth endpoints | An agent run that is granted such a server |
| `api.telegram.org` | A project has a Telegram bot token |
| `login.microsoftonline.com` | Company sign-in to a Team server: redeeming a browser or device-code sign-in (`sso.login.enabled`), and renewing each bound account at each housekeeping sweep whether or not sign-in is on; Azure DevOps and Azure Boards forge sign-in and token renewal, in Solo and Team |
| The forge's SSH host, port 22 (`ssh.dev.azure.com` for Azure DevOps), over a direct TCP connection | Registering a forge SSH key scans the host key, even without a project remote |
| The configured npm registry, normally `registry.npmjs.org` | A runner reports its setup: it runs each installed agent's `latest_version_cmd` (`npm view ...`) to find its newest release |
| The configured OTLP endpoints | OTLP export is configured |

Tailscale is reached only through the local `tailscaled`, which makes its own
connections under its own settings.

`hashd project add --clone` shows the server-side clone's progress as it
runs and waits as long as the server's `timeouts.reqs.ingest_clone_timeout`
allows.

Every HTTP(S) call follows `HTTPS_PROXY`, `HTTP_PROXY` and `NO_PROXY` (and
their lower-case forms) of the process that makes it. Cloning a project
from an address (`hashd project add --clone`) and the pushes of
`hashd project set-remote` go through hashd's address guard, which selects
each destination it is asked to CONNECT to -- the remote, and any host a
redirect lands on -- with that same environment matching: a destination the
proxy rules cover is asked of the upstream proxy by its original name and
port, over an `http` or `https` CONNECT tunnel (git still does end-to-end
TLS with the remote's own name); any other destination is connected to
directly, resolved and checked before the dial. The git child itself never
sees any of the proxy variables -- they are stripped from its environment
and from the environment its credential is chosen under, so git's HTTP
stack cannot bypass the guard, and only the guard holds the upstream
proxy's address and credentials. An upstream proxy decides the final
address a name resolves to; hashd's local non-public-address checks stay in
force (a non-public destination is refused, and a proxy failure is reported
with the proxy's address and user name, never its password), but they cannot
pin the address the proxy resolves, and a proxied connection never falls
back to direct. SSH connections do not follow
the proxy either: git over an SSH remote and the forge SSH host-key scan
connect directly. `hashd service install` and
`hashd runner service install` copy those variables from the installing shell
into the service. A `hashd start` or `hashd restart` that registers the
service again keeps the service's proxy when the shell it runs in sets none
of those variables, and `hashd service install` replaces it with exactly the
installing shell's, so running that from a shell with none is how the proxy
is removed.

hashd's own Go HTTP clients take the upper-case name over the lower-case one
when both are set non-empty. git, the forge CLIs and agent CLIs receive the
variables unchanged and apply their own rules: libcurl, which git uses, reads
only the lower-case `http_proxy` for `http` and prefers the lower-case
`https_proxy` over `HTTPS_PROXY`. Set both cases of each variable to the same
value.

A server administrator can instead set the server's proxy in hashd:
`hashd network proxy <address> [--direct <hosts>]`, or the Outbound proxy
section of Network access on the Web, which has the address, the direct
hosts and a masked password field with Set and Clear, or the Set outbound
proxy and Clear outbound proxy rows of Network access in `hashd watch`,
which ask for the address, the direct hosts and, when the address names a
user, the masked password. The address may name
a user; the CLI prompts for its password (or reads it from piped stdin),
never taking it as an argument, and it is stored encrypted and never shown. `--direct` sets the hosts that go direct, in `NO_PROXY` syntax:
leaving it out keeps the current list, and `--direct ''` empties it.
`hashd network proxy --clear` removes the address, the direct hosts and the
password. A change restarts the server through the managed restart. A change
made while that restart is still running is refused and nothing is saved; make
it again once the restart finishes. At
start the setting wins over the proxy variables of the server's environment
and replaces all six of them for the server and its children, including the
runner inside the server; with no setting the environment is used as
before. `hashd network status`, Network access and `hashd doctor` mark the
proxy in use (setting) or (environment) and say when the setting overrides
a different proxy from the environment. Remote runners keep their own
environment. List every internal host that must not go through the proxy
in the direct hosts: hashd does not add them.

## Revoke a device or runner

Network access settings list paired devices and runners with the revoke actions
the server allows. Revoke an unwanted registration there, or use its ID:

```bash
hashd auth delete <device-id>
hashd runner remove <runner-id>
```

A revoked device must join again to regain access. Runner removal revokes the
registration while retaining its history. Removing a Team user is broader:
`hashd admin user remove <email>` revokes their access and sign-ins while keeping
work attributed to them.
Anyone but the owner can be removed: an invited person, one whose invitation
expired, or an active one. A removed person is no longer listed, and their
name still shows on their work. `hashd invite <email>` brings a removed person
back: they return as invited, with a new join link to send them, and take a
seat again. Their role, their access to projects and teams, and their past
work come back; their sign-ins, keys, tokens and runners do not. If their
company directory had ended their company sign-in, that stays: they can come
back only by signing in with that company account, once the directory allows
it.
A server administrator can also invite, reinvite and remove users from Web
Settings > Users, where every signed-in user sees the names and an
administrator sees whether each person is active or invited, and when an
invitation expires or that it expired.

## Scrape metrics with Prometheus

`GET /metrics` serves the server's state in the Prometheus text exposition
format. It reports the whole server, every project included, and reads each
value when it is scraped. In Team mode only an owner or an administrator may
read it, so scrape with an owner's or admin's token; any other user is refused.
In Solo mode the owner reads it as any other endpoint.

| Series | Value |
|---|---|
| `hashd_engine_degraded` | 1 while the workflow engine is degraded (the engine indicator `hashd status` shows), otherwise 0. |
| `hashd_build_info{version, schema_version}` | Always 1; the labels carry the server version and its database schema version. |
| `hashd_workstreams{project, stage}` | Workstreams in each project by stage, terminal stages included. Every stage is served; a stage with none reads 0. |
| `hashd_runners{connection_state}` | Runners registered on the server by connection state (`connected`, `offline`, `revoked`), every runner included. Every state is served; a state with none reads 0. |
| `hashd_runner_slots_in_use{connection_state}` | The sum of those runners' active load (`active_load` on `GET /runners`). |
| `hashd_runner_slots_total{connection_state}` | The sum of those runners' capacity (`capacity` on `GET /runners`). |
| `hashd_alerts_active{item_kind, condition_kind}` | Active standing alerts (shown, not dismissed, not expired) on the server, each active condition counted once, whatever its recipients, not only the scraping user's. `item_kind` is what the alert is about (`story`, `chat`, `account`, `watch`, `system`); `condition_kind` is the kind of condition that raised it, the part of its key before the first `:`. Only pairs with at least one active alert are served. |
| `hashd_scrape_error{source}` | 1 when the scrape could not read a source, otherwise 0; the server log names the cause. `source="workstreams"`: the project list, a project's database or its counts could not be read; a project that could not be read serves no `hashd_workstreams` series. `source="runners"`: the runner registry could not be read; none of the three runner families is served. `source="runner_slots"`: some runner's capacity and load could not be read; `hashd_runners` is still served, but neither slot family is. `source="alerts"`: the active alerts could not be read; no `hashd_alerts_active` series is served. |

All series are gauges. The Go runtime and process series are not served.

```yaml
scrape_configs:
  - job_name: hashd
    scheme: https
    metrics_path: /metrics
    authorization:
      type: Bearer
      credentials: <owner-or-admin-token>
    # Add tls_config.ca_file when the server's certificate is not publicly
    # trusted; see "Reachable addresses and trust".
    static_configs:
      # One of the addresses `hashd network status` reports.
      - targets: ["hashd.example.com:443"]
```

## Run the server as a service

See [Run the server in the background](BACKGROUND.md#run-the-server-in-the-background).

## Run the runner as a service

See [Run the runner in the background](BACKGROUND.md#run-the-runner-in-the-background).

## WSL2 as a runner host

See [Prepare a WSL2 host](ADD_RUNNER.md#2-prepare-a-wsl2-host).

## Upgrade a server and its runners

Server, runners and clients must run the **same release**. There is no
compatibility window between releases, and no server-driven runner update yet.
A runner on another release than the server's stops with a Diagnostic naming
which side needs updating, and does not reconnect. `hashd runner list` and
`hashd runner show` print each runner's version, the server's version and
`compatible: true` or `false`.
`hashd upgrade` (with `--server <url>` to name the server): Bring this machine to its server's release, or to the newest release when it is its own server.

**What happens to work when a runner is not connected** (stopped, on another
release, or its machine or WSL instance is down):

- **Work waiting for that runner keeps waiting.** It does not start
  elsewhere: it waits at its next boundary, shown as `waiting`, not failed, and
  resumes when the runner reconnects on the server's release.
- **A stage running on it when it disconnects is stopped.** The runner stops
  the stage when its connection to the server ends, and the server can close
  that attempt as failed with its outcome unknown ("The runner disconnected
  before reporting completion."). The story's checkout on the runner and the
  edits in it are kept. Once the runner is back, run the story again with
  `hashd run <story>`. This is why step 1 below lets running stages finish
  first.

Nothing moves work off a runner automatically. To continue it elsewhere, move
the story with `hashd story runner set <story> <runner>` while its work is
stopped. The move ends a run waiting for its first slot. Start it on the
destination with `hashd run <story>`.

**An order that loses no placed work:**

1. **Let running stages finish.** There is no runner drain command. `hashd
   runner show <runner>` lists its load and queue. To stop a workstream at its
   next stop point, use `hashd workstream pause <workstream>`: its run stops
   there and the story waits for you; Go starts it again.
2. **Upgrade the server.** Before installing a new release on a team server's host,
   `hashd` on that host must be signed in to the server only when the release being
   upgraded from is 0.11.0 or earlier (run `hashd login <email>` to store a client
   token, or mint one with `hashd admin user token <email>` and pass it in
   `HASHD_TOKEN` before installing); with no sign-in the upgrade restart cannot
   hold running work and stops, and once the new release is installed `hashd admin
   user token <email>` refuses the old database. From later releases the host needs
   no sign-in. Re-run the installer
   on the server host. Its restart holds running work, waits for every workflow to
   reach a stopping point, and writes an upgrade backup before migrating
   (docs/BACKUP.md, "Automatic backup before restart").
3. **Upgrade each runner.** On each runner machine, run:

   ```bash
   hashd upgrade --server https://<server>:<port>
   ```

   It installs the server's release and pairs the machine with that server as
   it installs, so the installer's restart does not start a local server and
   Temporal there.

   Then restart its runner: `hashd runner stop` then `hashd runner start`, which
   restart its service when it is installed as one. Until a runner is
   done, its work waits as described above.
4. **Check.** `hashd runner list` shows every runner `compatible: true`, and the
   waiting work resumes by itself. A workstream paused in step 1 waits for its
   Go.

**No downgrade.** An upgrade is one way. A release refuses a database a later
release migrated, and a backup written by a later hashd is refused on restore
(docs/BACKUP.md, "Versions"). Going back to an earlier release is not supported.

### Replace the server from a new image

For a team that builds its server as an image and replaces the machine at each
release, instead of re-running the installer on it.

1. **Build the image with the next release.** A release starts only from the
   database of the release before it, and a restored backup is upgraded the
   same way (docs/BACKUP.md, "Versions"), so an image may not skip a release.
   When one was skipped, deploy each release in between in order.
2. **Stop hashd on the old host:** `hashd stop --yes`. It runs on the server's
   own host, holds new work, waits with no time limit until every running
   workflow has reached a stopping point, printing progress, and then stops the
   server. `--yes` answers its question, so it runs without a terminal. It never
   interrupts running work; only `--force` does. As in step 2 above, the host
   needs a sign-in only when it runs 0.11.0 or earlier.
3. **Take the backup:** `hashd backup create` (docs/BACKUP.md), or a snapshot of
   the volume that holds the ops directory. The server is stopped, so nothing
   changes under it. When the store key comes from `HASHD_SECRET_KEY`, the
   backup does not hold it: give the new host the same key.
4. **Restore on the new host** as docs/BACKUP.md, "Restore onto a new host"
   describes. A freshly installed image already holds data and a restore
   refuses a target that is not empty: stop hashd there, move the ops directory
   aside, create an empty one, copy the `tools` folder from the one you moved
   aside into it, then `hashd backup restore -y <file>`. The backup does not hold the project
   repositories; run the `git clone` line the restore prints for each. Then
   `hashd start`: the first start migrates the database.
5. **Bring each runner to the same release** (step 3 above).

## License

hashd reads an installation's license from one file at the top of the ops
root (`license.jwt`), so it survives restarts and rides every whole-install
backup and restore (docs/BACKUP.md). Install one from the license file you
were issued, and read it back:

```bash
hashd license install <file>
hashd license status
```

`hashd status` also shows the license beside the mode, for example
`License:   pro for Example Inc, valid until 2027-01-25`. With no license
installed, a solo-mode server runs the free plan and both that line and
`hashd license status` say `License:   Free plan (solo mode)`, while on a
team-mode server the status line says `none installed` and
`hashd license status` answers `No license installed.`

Checking is entirely offline: the license is a signed token verified
against the public keys built into the hashd build, never against a
network service, and every read re-verifies the stored file -- so what
status reports is the current time's verdict: valid, not yet valid (with
its start), expired (with its expiry), or signed by a key this build does
not carry, for example a development-key license on a release build. An
install replaces the stored license only after every check passes, so a
refused file leaves the previous license byte-for-byte unchanged.

A team-mode server with no license that includes team mode runs for 14
days from its first start in team mode; `hashd status` and
`hashd license status` show the date the period ends. Once it ends, the
server starts no new runs and adds or invites no users until a license is
installed; work already running finishes and everything stays readable.
Solo mode needs no license.

A team license is sold per seat, and its `seats` count is enforced on a
team-mode server. Everyone on the server who has not been removed takes a
seat: the owner, admins, members, and invited people who have not joined
yet, so an invitation takes its seat when it is sent. When every seat is
taken, adding a new person with `hashd admin user add` and inviting an
email that is not on the server yet are refused, naming the license's
seats and how many people hold them, and so is inviting a removed person,
who would take a seat again. Removing someone with
`hashd admin user remove <email>` frees their seat at once; installing a
license with more seats also lifts the refusal. Re-inviting someone already
on the server, invited or active, is never refused for seats. Installing a license with fewer seats than
there are people locks nobody out: everyone keeps working, and only new
adds and invites are refused until enough people are removed.

`hashd license status` shows the seats in use against the license's seats,
for example `Seats:     7 of 10 used`, or `12 of 10 used` after a smaller
license was installed. `hashd admin user list` prints the same line under
its table whenever an installed license verifies, and Web Settings > Users
shows it under the users list.

## Production baseline

A shared VM or container deployment meets the production baseline when:

- **Team mode.** The server runs with `deployment_mode` set to `team`, so
  every REST request carries a per-user bearer token.
- **Non-root.** `hashd-server` runs as an unprivileged user, even inside a
  recognised sandbox.
- **Store-key custody.** The store key comes from `HASHD_SECRET_KEY` in the
  server's environment, not from the key file on the ops volume beside the
  secrets it seals.
- **Ops volume.** The ops root is writable and has at least 512 MiB free.

Two more items hold by construction, so nothing checks them at runtime:

- `hashd-server` serves HTTPS on every listener, including a loopback
  listener behind a TLS-terminating proxy.
- The managed web UI binds loopback only, whatever `HASHD_WEB_ADDR` says;
  remote browsers reach it through `hashd-server`'s authenticated `/ui`
  relay.

`hashd doctor --production` reports these checks; a refusal fails the
command. Set `HASHD_REQUIRE_PRODUCTION_BASELINE=1` in `hashd-server`'s
environment to run the same checks at startup: a refusal stops the server
before it serves a request, and `hashd start` / `hashd restart` show every
failed check with its next steps. Unset, empty or `0` skips the startup check;
any other value refuses startup. In both places the store-key custody item is
only a warning: it is reported (and logged at startup) but never refuses.
`GET /doctor?production=true` also fails when the built-in runner did not
start, and the startup gate does not check this.

## Troubleshooting

See [Network and remote connections](TROUBLESHOOTING.md#network-and-remote-connections).

## Runner observations

### Runner setup observations

Before accepting work, each runner reports hashd's own setup checks through
its existing check-in: Git 2.46 or newer (including the authenticated URL-reset
capability), writable
runner storage, directory/file creation under the actual stage fence, and
every installed agent at or above its `minimum_version` in
`server/internal/config/defaults.yaml` (an agent whose version output names
no release is not judged), an agent installed as a snap -- the program the
launch path finds, or the `#!` interpreter it runs on -- as the `agent_snap`
warning, which names the agent and its snap on the shared explanation that a
snap cannot start inside hashd's fence and has to be installed another way
(`server/internal/runflow/snap.go`), whether this machine reaches the API and
sign-in hosts its installed agents declare, as the `agent_network` warning,
which names each host it could not reach and why
(`server/internal/agents/network.go`, bounded by
`timeouts.external_service_check`), and the browser: the managed browser runtime in the
runner user's tools directory, diagnosed with the same reasons and remedies as
`hashd doctor`'s Playwright CLI row, each remedy naming the runner's machine.
Its Node and its headless shell's start are each bounded by
`timeouts.browser_command`; one that does not finish fails only that check.
Each check has a level: warning when hashd can work without it, error when it
cannot. The browser check is warning: a stage on a runner without a browser
runs and notes that browser validation was unavailable. `agent_snap` is
warning too: a runner with a snap agent still takes work, and so is
`agent_network`. Every other check
listed here is error. A level changes nothing about
placement or eligibility; `hashd doctor` shows a failed check at its level, a
warning as a warning and an error as an error, each with its Diagnostic.
`hashd runner list` prints every failed check under its runner, and
`hashd runner show` lists every check, a failed one at its level; the Web
Fleet page and the TUI Fleet screen show every failed check under its runner,
a stale report labelled as the last one. Each gives the failed check's name, level and Diagnostic,
whose help is the fix.
New commits take both author and committer from the assignment: the project's
`git_name`/`git_email` in Solo, and the story owner's account on a Team server.
The same report carries agent-tool facts: one per agent in the runner's own
embedded agent declarations that has a `version_cmd`, found the way the launch
path finds it. Each fact names the agent and gives the version hashd would run,
or missing; whether a newer release exists, or unknown with the reason; and the
installer that owns the binary, or why hashd will not act on it (pinned, not
writable by the runner's user, or installer unknown) with the reason. The
newer and installer facts come from the agent's own `latest_version_cmd` and
`installers` declarations, run on the runner against the binary the launch
path finds (docs/AGENT_MANAGEMENT.md, **Tool release declarations**); an agent
that declares neither reads newer unknown and installer unknown. Agent
versions appear only here; the `tool versions` check names Git. On every
runner read the server composes, for each tool hashd will not act on, the
command a person runs on that machine from its own declaration: the proven
installer's `update` when that installer has it pinned or cannot write it,
otherwise the agent's `install`. It keeps a
missing tool only when a project the runner takes names it for a stage (every
project for Anyone, the granted projects for These projects, the projects its
owner can work on for Private). Present tools are always shown.
The runner reports again on reconnect, and while connected it observes again
on its own after `timeouts.runnerconnect.agent_tools_interval` (6 hours
shipped; 0 observes only at connect), sending the whole report on its next
heartbeat check-in. `hashd doctor` and `hashd runner show` ask each connected
runner they report to observe its setup at once and read the report its
check-in carries; doctor asks its runners together. A runner that has not
answered after `timeouts.api.runner_head_observation` (10 seconds shipped)
is shown with its last report, and its observation still lands through the
check-in for the next read. These observations do not install tools,
set an identity, change placement eligibility, or describe a project's build tools.

Use `hashd runner show <id>` or `hashd doctor` to see the machine, observation
time and exact corrective commands. No report means unknown. A disconnected
or revoked runner's report is labelled stale; reconnection reports the current
state. Startup also prints each failed check locally. A journal or layout migration
failure is reported before the scratch probe runs, preserving migration order.

The fence does not allow a stage to create a new entry directly in any directory
containing the ops dir. Existing sibling directories remain usable. If a project
needs such a directory, create it as the runner user outside the stage before
running the project, or configure that project to use an existing writable
directory. Setup checks do not enumerate project caches or weaken the fence.

### Runner machine observations

`hashd runner list` and `hashd runner show <id>` also report the live connection
state, unfinished placed-story count across projects, and the last CPU/memory
observation. A revoked registration takes precedence over a still-closing
connection. An unreadable project makes the count unavailable rather than
silently reporting a partial total.

CPU is a percentage of total host capacity; memory reports bytes in use and
total bytes. Runners report on bootstrap, reconnect and every 60 seconds while
connected, through the same check-in. Two missed beats (120 seconds) remove
that connection from the live registry, including a silently dead idle stream.
Each beat names its own connection; an old stream cannot keep a replacement
alive. Offline registrations retain their last values and observation
times, marked historical. Missing or unreadable measurements are unavailable,
not zero. The server's `/status` read measures its own host with the same probe.

Remote link timings show the preceding successful check-in, timed from before the runner's stage-journal reconciliation to the end of reply handling, and the
latest successful forwarded response, each with its measurement time. Failed
or cancelled reads do not replace a successful timing. Same-machine link
timings are not applicable to the local runner.

### Fleet login observations

Fleet reads machine-local sign-in metadata through the runner's existing
connection, including before its first story. `GET /agents/{agent}/login`
accepts `runner_id` and `owner_id` for this observation; without them it retains
its existing acting-owner local login-management reply. The runner's list/show
read supplies the eligible owners and supported agents, so clients do not infer
access from the runner's registrant or its filesystem.

Server owners and administrators may inspect all eligible active owners on
runners they can see; members may inspect only themselves. Eligibility follows
the runner's access level, the local runner's included. Authority is rechecked when the answer arrives. The response never
contains login files, tokens, or the remote home path. It does not sign in,
refresh, copy, or remove credentials, and registered credentials retain their
existing launch precedence.

Fleet also offers the acting person's own `sign_in` and `complete_sign_in`
actions through `POST /agents/{agent}/login` and `/login/complete`. The runner
owns the transient attempt over this same connection; only its owner receives
the URL/code instructions. Closing Fleet does not cancel it. A new press
supersedes it; failure, connection loss or the five-minute timeout stops its
process group and removes its temporary home. The previous login stays in place
until a successful attempt is confirmed by the agent and promoted.

Fleet's `sign_out` action is `DELETE /agents/{agent}/login?runner_id=<id-or-name>`.
The runner selector is required, and the login is always the acting person's:
an administrator who can see another owner's metadata is offered no sign-out
for it. The runner runs the agent's own declared sign-out (`logout_args`) in that
person's hashd login folder over the same connection, and the same attempt
record serves it through `GET /agents/{agent}/login`: progress, an outcome
(`signed_out` once the agent's status command confirms it, `logout_failed`,
`unconfirmed`) and a Diagnostic for a failure. It never removes or changes a
registered credential, and `DELETE /agents/{agent}/credentials` keeps its
meaning. When the person still has a registered credential that runs receive
(any method, unless set to manual or in a state the credential policy
refuses), the read's `notice` says so in one line and names
`hashd agents logout <agent>`. `sign_out` is offered only for an agent with its
own sign-out, on a connected runner on the server's version, after a fresh
readable observation (its login expiry included), and while no sign-in or
sign-out attempt runs; the DELETE reads the login first and accepts only what
that read offers, and the runner's own check refuses a race. A reply lost on
the way back, or a connection lost after the request was sent, answers 503:
the sign-out may have started, so refresh and read, never repeat it blind.

The agent's own status command supplies sign-in state. Capability-declared
`login_expiry` names a relative login file, a JSON field path, its `unix_ms` or
`jwt_exp` encoding, and what expires. Claude's declared field is its access
expiry; Codex's is the access token's expiry, not the identity token's. No file
age stands in for expiry. Expired tokens override a positive status probe;
valid sign-ins within 24 hours of expiry are marked close to expiry. Missing
expiry remains explicitly unknown. Malformed or unreadable data is not reported
as signed out.

Reads use the existing 30-second login-status budget. Offline, revoked or
unanswering runners retain the last metadata observation and its original time,
marked stale with a reason; stale metadata is never a current signed-in claim.
The response names the machine and account to use with `hashd agents login`.
Session contents and login material are never stored in the Fleet observation
cache. Schema 159 retains only this metadata across down/up migrations.

Runner registry reads accept an exact ID or a unique visible active name, so
`hashd runner show ea-1` names the same runner as its ID. Duplicate visible
names require an ID; revoked registrations remain readable by ID.
