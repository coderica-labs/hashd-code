# Hashd Architecture Notes

This document captures architecture rules that affect product behavior and distribution: component boundaries, who owns which data and decision, the guarantees each part keeps, and why. It is the public reference for rules that customer-facing docs, developer docs and release artifacts may cite.

It does not walk through the code call by call, and it does not describe screens. States and transitions are in [WF.md](../WF.md); each topic with its own document is linked from its section; the code is the reference for anything finer than this.

## Client And Server Boundary

`hashd` is a thin Go client. Operator-visible diagnostics, queries, and mutations
go through the hashd-server REST API. Local mode means the client and server
run on the same host. Remote mode means the client runs elsewhere. Both modes
use the same code path.

UI clients, including the TUI and Telegram bot, do not directly mutate entity
state. They dispatch through server endpoints and react to published events.

Two clients run inside the server and carry out operator verbs with no REST
request of their own: the assistant's acting tools on `/mcp`
(`server/internal/api/mcp.go`) and the Approve, Reject, Answer and Merge
controls on a story alert's Slack direct message
(`server/internal/api/slack_actions.go`). Each takes the route's ownership
decision first and then calls the route's own function as the person it acts
for, so every guard, refusal and event attribution is the route's.

Managed REQS/SPEC editing takes no lock while typing: an editor works on a
private copy. A save takes the per-document lock under a token of its own, and
the server renews the lease for the whole write. The save names its base
(`base_head_sha`, a commit on the document's own history) and the server
three-way merges the draft with the document as it is now
(`api/document_merge.go`). Non-overlapping edits are combined and committed;
overlapping ones are refused (409 `project.document.merge_conflict`), nothing
is written, and the editor keeps the draft and its base. The merged result
passes the same checks a direct save does. SPEC writes document implemented
behavior and do not modify requirements or story ACs.

## Team License

Team-license state applies to every team-mode server
(`server/internal/license/standing.go`, `server/internal/api/license.go`);
solo mode reports no license state and refuses nothing. The state (`ok`,
`expiring`, `grace`, `lapsed`) is derived on every read from the re-verified
stored license and the recorded start, so a newly installed license takes
effect at once. A license that includes team mode, expired or not, anchors
the 14-day grace period at its own expiry. With no such license the period
counts from `license_grace_start`, recorded once beside `license.jwt` in the
ops root at the first start of a team server and never overwritten. Turning
team mode on is never refused for lack of a license.

A `lapsed` team server refuses three actions with a 403 Diagnostic (source
`license.lapsed`): starting a new run, inviting a user, and adding a user
after the owner. One helper, `Server.licenseLapsedRefusal`, serves the routes
and the action rows that offer them, so nothing is offered that the server
would refuse. `hashd admin user add` sends the add to the configured server
(`POST /users`), so that server's mode and license decide it; only the first
owner, written on the server host before the listener starts, is exempt.
Never gated: reads, planning, running workflows,
continuations of work already running, administrator sign-in and
`PUT /license`.

The seat limit is the `seats` claim of an installed license that verifies
against this build's keys, whatever its dates; with no such license there is
no seat limit. Every user whose status is not `removed` holds a seat, invited
users who have not joined included. At the limit, adding a user and inviting
an email that holds no seat are refused (source `license.seats`). Both ask
`license.SeatsRefusal` and count the seat holders in the same database write
that inserts the user, so two adds at once cannot both take the last seat. A
license with fewer seats than people locks nobody out; only new adds and
invites are refused.

## Forges

Core has one forge-neutral model and vocabulary, and a forge backend under `server/internal/forge/` is the only place that knows its forge's API, words, enums and rules. The principle and the adapter contract a backend implements: [FORGES.md](FORGES.md).

## Build And Test Systems

hashd core has no built-in semantics for any build or test system. Core knows two commands per repo, the build command and the test command, and what their exit codes mean: zero is green; non-zero, a timeout or an unreadable result is red, never green. Core keeps the full output and gives it to the agent as is. Core also applies the generic policies that need no tool knowledge: side-effect paths the operator declares per repo (never staged, restored or cleaned after a run), and one runner for every project command.

Core reads a failed project command's output for one thing only: the system's own reports that a program could not be found, printed by a POSIX shell, env, make or the OS exec (`runflow.MissingProgramsInOutput`).

Tool knowledge lives only in build adapters:

- **Selection.** Per repo, `build.adapters` is `[auto]`, `[none]` or a list. `auto`, the default, detects them on every run from marker files in the worktree and from signatures in a command's output. `none` is the generic contract above. A list is exactly those adapters. A repo can have several. Every run records which it used and why.
- **Boundary.** One interface and a registry, like connectors. Core depends only on the interface; an adapter is added or changed without touching core.
- **Capabilities, a closed and versioned set.** Failure facts read from structured report files, or from the command's kept output where that is the tool's structured report; default side-effect paths; default home-relative cache directories; detection, by marker file and by output signature. A new capability is an explicit interface change with its own design.
- **Facts inform, never steer.** An adapter returns data. It has no access to run control and cannot stop a run, skip the fix loop, classify a cause or choose a transition. Core decides from exit codes and its own rules.
- **Structured syntax only.** No adapter parses free-text console output itself. It may run the tool's own official converter on that tool's output (for example `go tool test2json`). An output signature only switches an adapter on; its facts still come from what it reads.
- **Libraries.** Third-party formats are read with established libraries (JUnit XML through one shared reader that every adapter uses).
- **Commit hooks.** hashd runs a repo's commit hook if one is installed, and never installs hooks on runners.
- **No project change.** An adapter never requires a plugin, reporter or CI change. hashd adds no flag and no environment variable to the project's commands; an adapter reads only what the command, as the operator configured it, already produces.
- **Provenance.** Every failure fact records the adapter, reader and file it came from.
- **Extensions.** Where a tool's output is poor, hashd defines a documented, versioned results format that any build can write (`build.results_format`). It is reserved until designed, and a value for it is refused until then.

Two operator-authorized exceptions, neither a precedent:

- hashd's own configured gates may request structured reports and keep Go events before console filtering (`scripts/test-report.py`, which writes one execution directory with a manifest whose `complete` flag certifies the reports independently of pass or fail).
- `server/internal/childenv` sets `UseSharedCompilation=false`, `MSBUILDDISABLENODEREUSE=1` and `DOTNET_CLI_USE_MSBUILD_SERVER=0` for every child inside an active stage fence, because shared .NET compiler and MSBuild servers started in one workstream's fence are otherwise reused by another workstream's build and fail it. A project environment entry of the same name replaces the default.

**Execution evidence.** One run record carries the command, commit, suite, process outcome (the ending signal included), structured failing tests, a bounded console tail and a reference to the complete log, which the owning runner keeps beside the individual test inventory. The server records the invocation, the tested revision, the outcome and the decision evidence; merge-gate evidence pairs the branch and base run records. Test counts are informational and never a prerequisite for a decision. A missing complete log is reported with a reason; the bounded view is never presented as complete. Agents read a kept console through hashd (`GET /test-executions/{id}/log`, forwarded from the owning runner), never as a runner file. Closing a story retires the runner's console and inventory and the server-held bulk evidence no active record still references.

**The failing-test reader** (the `failing_tests` agent stage) is not an adapter. Failure naming uses adapter reports first; when no adapter names a failure, the reader's exact `(file, test)` pairs become ordinary failure entries, labelled "named by model", used exactly as returned with no fuzzy matching. hashd checks each name against the output and only annotates a mismatch; verification never drops a name. The reader also names the failure's kind (tests, build or environment); an environment failure stops for a person instead of taking a code-fix round. A re-run reads its own new output: a failing verdict is never reused.

Design: https://github.com/codr1/hashd/issues/2273.

### Build adapters

The package is `server/internal/buildadapter`. A run hands each adapter the worktree, the command's start time, the command's kept stdout and stderr, the command as configured and the repo's `build.junit_reports` globs, to read and never to change.

- **Per repo.** Each repo row carries its own adapter list and its own `build.junit_reports` override: worktree-relative globs of JUnit XML reports for a report path set only in the tool's own config, read through the shared reader after the adapters, and never under `[none]`. A report an adapter reads is left to that adapter, so its cases are counted once. An invalid value is refused when written and again when a run resolves the repo.
- **Detection (auto).** The run's first stage with nothing carried for the repo switches on every adapter whose marker file the worktree holds. The result travels with the run as a field on the stage inputs and results (`buildadapter.Carried`, per repo, across continue-as-new). An adapter whose output signature appears in a command's output is read for that command too and carried from then on. Nothing is stored between runs.
- **What core does with the facts.** Core asks the adapters after each baseline, test-stage, merge-gate, post-rebase fast check and committed-breakage probe run, before the side-effect policy runs, so a report the policy would clean is read first. Every failure an adapter reads is added to the run's failure list; no failure is read from console text.
- **Incomplete facts fail closed.** The facts are incomplete when a matched report could not be read, when one is stale (older than the run), when part of the build that holds tests wrote no report this run, or when the adapter names something its failures may not cover. Incomplete facts never let a baseline exclusion pass, and they reach the run's failure feedback as a Diagnostic naming each cause and its fix. An adapter may also report that its failures cannot prove the whole build compiled; a baseline exclusion on such failures applies only beside a build command that passed earlier in the same test-stage run.
- **Default side-effect paths** fill only the lists a repo's own `build_side_effects` leaves empty.
- **Default home cache directories.** Before any repository stage child starts, core creates the missing directories the active adapters declare in the runner account's real home, before the child's ops-dir fence is built and also when isolation is disabled. They are preserved across stages and never touched by side-effect policies. A directory that cannot be created refuses the launch with a Diagnostic.

| Adapter | Reads | Detected by | Default home caches |
|---|---|---|---|
| maven | Surefire and Failsafe XML | `pom.xml`; Surefire banner | `.m2` |
| gradle | `**/build/test-results/*/TEST-*.xml` | `build.gradle`, `build.gradle.kts` | `.gradle` |
| jest | `**/jest-results.json`, else jest-junit XML | `package.json` dependency; summary line | `.npm` |
| karma | karma-junit-reporter XML (`**/TESTS-*.xml`) | `karma.conf.*`, Angular Karma builder; start line | `.npm` |
| cypress | mocha-junit-reporter XML | `cypress.config.*`, `cypress.json`; run header | `.npm`, Cypress cache |
| vitest | the JSON or JUnit report the command's `--outputFile` names | `package.json` dependency | `.npm` |
| playwright | the JSON or JUnit report the command's `PLAYWRIGHT_*_OUTPUT_*` names, or its whole stdout | `package.json` dependency, `playwright.config.*` | `.npm`, Playwright cache |
| go | `go test -json` events, or console output through `go tool test2json` | `go.mod`; `go test` result lines | `go/pkg/mod`, Go build cache |
| pytest | the JUnit XML the command's `--junitxml` names | pytest config files, `conftest.py`; session lines | none |
| dotnet | TRX files (`**/TestResults/**/*.trx`) | solution and project files, `global.json`; summary lines | `.nuget`, `.dotnet`, `.local/share/NuGet` |

Only dotnet has a default side-effect path beyond maven's `**/target/**` (`ignore`): `**/TestResults/**` as `clean`, because each run writes a new timestamped TRX that the next run would read as stale. Each adapter's naming of a test, the commands it covers and the cases that make its facts incomplete are in its own file, `server/internal/buildadapter/<adapter>.go`.

## Agent harnesses

A harness is its declaration under `agents:` in `server/internal/config/defaults.yaml`: how hashd launches it, signs it in, isolates its home and talks to it. Core reads the declaration and never branches on which harness is running. A harness that speaks a protocol core already understands needs no code: an ACP harness (`kind: acp`) is launched, prompted, permissioned and resumed by `agents/acp.go` from its declaration alone.

What neither the protocol nor the declaration can express lives in that harness's adapter, one file per harness in `server/internal/agents/harness/`, registered under its harness id (its registry name). The package never imports `agents`. Each capability is a small interface core asks for with `harness.For(id)`; a harness without the capability, or without an adapter, gets core's default:

| Capability | Fact | Core's default |
|---|---|---|
| `SessionReader` | the session id a finished run's output names | none captured |
| `ResponseReader`, `StageResponseReader` | the answer in the harness's own output shape; the second chooses by the command's declared format rather than the content | stdout as written |
| `MessageReader` | the harness's own assistant messages, and whether stdout was a message stream | no stream |
| `OutputRetainer` | the part of stdout a transcript, result and failure message keep, when a format carries activity frames kept apart | all of it |
| `FinalResultReader` | the resolved final result is the whole answer, even when empty | other text may stand in |
| `ACPInstructionReader` | the runtime takes instructions in the session's system prompt (`acp.instructions_path`) | yes when the path is declared |
| `ACPToolNameReader` | the runtime's own name for a supplied MCP server's tool, when it rewrites the declared `acp.mcp_tool_name` rendering (Qwen Code's provider-safe normalization) | the declared rendering as written |
| `FailureReader` | which events in stdout state a failed call and the HTTP status they carry, whether such an event states the failure whole, and the harness's own words for a rejection and a passing fault | the declared `error_event`, then the generic words |
| `ACPTurnWatcher` | a turn failed upstream although the protocol reply was ordinary, with the provider's status, message and reset time | no evidence beyond the reply |
| `ACPUsageReader` | the turn's `session/prompt` usage normalized into priceable parts with the provider and model it bills under, and deferred `usage_update` wake-up evidence incorporated into the attempt's accounting (`ACPWakeUpUsage`) | unpriced raw totals (`acp_usage_semantics_unqualified`); missing or unqualified wake-up usage records `acp_wakeup_turn_usage_not_captured`, downgrading complete accounting to partial while leaving unavailable accounting unavailable |
| `ReleaseReader` | the newest release the harness's own authoritative source publishes for this host, validated, for a harness whose declaration names no `latest_version_cmd` (Antigravity's release manifest); core times it, compares it and reports it | newer unknown: no newest-release source |
| `EndpointReader` | whether the launch's environment sends model calls somewhere other than the native provider, and the billing provider and region when that endpoint states them (Claude on Bedrock) | native endpoint: the reported provider prices the call |
| `RuntimeConfigComposer` | the runtime configuration composed over the one the launch inherits: hashd's MCP servers, and the launch's delivered input directories opened to the harness's own permission layer, as variables and, where the harness reads it only from files, files in a directory of the launch's own | MCP servers through core's injection for the harness; nothing for delivered inputs |

An adapter contributes facts only. Core decides every verdict, retry and transition from them with its own rules: an ACP turn failure, for example, is classified by the same status rules as any other harness's structured error. An adapter reads only the harness's own structured evidence, never agent text, so a time or status the agent merely quotes cannot decide anything.

**Delivered inputs.** A stage's selected input files reach its agent as read-only copies, each in a directory of its own under `<TranscriptRoot>/inputs/`, which the prompt names in place of the original (`server/internal/agents/delivery.go`). Two layers open the same selection and nothing beside it: the stage fence opens those directories read-only, and the harness's own permission layer is given them through `RuntimeConfigComposer`. The adapter writes no permission rule, so every rule the harness's config sets still holds, a configured denial included.

**ACP declarations.** For an ACP harness (`kind: acp`) the declaration says how a stage's model, effort and permission mode are applied (a fixed config-option id, or the config category whose advertised option carries the value), where instructions go, how a session is resumed and which sign-in methods it has. The rules core keeps for every ACP harness:

- A configured model or effort with no way to be applied fails the attempt before `session/prompt`; the prompt is never sent with the setting dropped.
- Resume uses the declared method, or negotiates one from the capabilities `initialize` advertised, and refuses when the runtime offers none. Notifications sent before `session/prompt`, such as resume replay, add nothing to the turn's response, stream events or recorded usage.
- A declaration whose sign-in methods are all environment variables is signed in by `authenticate` before `session/new` and offers no interactive sign-in; its credential registers through the ordinary credential form. A refused `authenticate` fails the turn as an authentication failure, so the registered credential's health records it. A file credential is materialized at 0600 in the owner's agent home, never inside a kept owner path, and removed on the last release of that home.
- hashd's answer to `session/request_permission` enforces the stage shape's read, write and shell capabilities, the same decision whether or not a tool allowlist is declared. A request is treated as an MCP tool call only when it names a server supplied for that launch.
- An attempt ends when its protocol turn and any wake-up turns it triggered have settled; the runtime is not kept alive between stages. Waiting past `end_turn` for backgrounded work is an opt-in declaration option (`defer_end_turn`).

The declaration fields and each harness's own configuration: [AGENT_MANAGEMENT.md](AGENT_MANAGEMENT.md).

Harness-specific code still outside adapters (launch controls, failure classification, usage accounting, credentials, MCP configuration) is to be moved into its harness's declaration or behind its adapter, never extended (AGENTS.md, **Architecture: Agent Harnesses**).

### Process containment

`server/internal/procgroup` contains stage launches by owner: a story or workstream on the server, an attempt on a runner. Agent launches and, under an owner, project commands and hooks start through `procgroup.Start`. Where user systemd scopes are usable each launch runs in its own transient scope named from the ops root and the owner; otherwise in its own process group.

- `KillOwner` is the one hard kill: each live launch's process group first, then the owner's scopes, plus the owner's cancelled contexts and a refusal of its later launches until `Forget`.
- Every stop of a runner attempt (cancel, pause, abandonment, a runner access change, the story leaving the runner, or the server no longer authorizing it) kills the owner before it joins, and a failed kill fails the stop.
- Every end of a runner attempt also kills its owner, so a process that a build, test or hook command leaves running dies with the stage that ran it; a hook cannot start something for a later stage to use.
- Nothing is kept after a launch exits, and no process start or systemctl call runs under the owners' lock.
- When a finished stage finds its checkout lock still held, it kills the processes holding the lock, records each on the workstream, and then takes the lock within the stage's deadline; a lock still held after that fails with `runner.workspace_exclusion` naming the holders.

## Connector Planning Inputs

The connector contract, each shipped connector's own behaviour (search, filters, intake defaults) and how to build one: [CONNECTORS.md](CONNECTORS.md). This section holds the server-side rules every connector's input passes through.

**One boundary.** `attachments.Prepare` is the single server boundary for typed references and `POST /plan/quick.references` selections. Providers return canonical references, connection and resource identities, and a per-file SHA-256 of the bytes they wrote. A selection is an expected identity, not permission to substitute a resource. `story_attachments` links are nonexclusive and unique per story, connector, connection and resource; prose edits never implicitly remove them.

**Captures.** `story_attachment_captures` binds a complete file manifest to the planning or editing `content_owner` (the owning Temporal execution's RunID). Capture runs before routing and refinement, outside a database transaction; publication checks the owner again inside `reqs.WithStory`. Every file must match its provider digest before any link or capture is published. Same-execution retries reuse captured bytes; a later owned execution may acquire a new capture while old evidence remains. Digests establish byte integrity, not remote authenticity or freshness. A connector's typed item projection is pinned with the capture as one more manifest entry (format `projection`), so no second store holds it.

**Linking at rest.** `attachments.Link` links one tracker story to a story outside planning: it resolves and validates the reference as `Prepare` does, then publishes one link and its capture inside `reqs.WithStory`, refused while a `content_owner` holds the story or the story already has a live link from that tracker. `attachments.Unlink` sets `unlinked_at` instead of deleting, so captures stay as evidence; every reader skips unlinked rows.

**Accounts.** Connector reads authenticate by the connector's `ACCOUNT_KIND`. A personal connector is read with a person's own account for the project's configured destination. A project connector is read only with the project's account, pinned to the project's configured destination, in solo and team mode.

**A tracker item's repository.** A connector may name the repository a change belongs in (`ItemProjection.target_repo_hint`). In a multi repo project every capture records the value as `tracker_target_repo`, matched exactly against `project_repos.name`. Until the story is first drafted or a person answers its repository question, a primary or active match becomes its `target_repo` and the planner is not asked (`pm.ApplyTrackerTargetRepo`); after that its target is never overwritten. Any other value (a typo, a renamed repo, a `reference` or `ignore` repo) is not a target: planning stops with the shared Diagnostic (`pm.UnknownTrackerTargetDiagnostic`) until a person corrects the item or the repos. A single repo project records nothing: its stories carry no target.

**Use in prompts.** Complete readable capture content is appended after planning prompt rendering, so source braces and HTML comments are not template syntax. Implementation delivers the latest capture of every live story attachment into its run directory, verifies the bytes, and grants those paths to the agent. Authored prompt text is never scanned or rewritten, and no connector cache or live account is read to assemble an implement prompt. Attachment listings expose recorded metadata and full-read URLs, never server file paths; a full read verifies the committed digest, and missing or changed evidence is an error, not an empty record.

**References in text.** `refs/refparse` is the single tokenizer. Connector declarations carry `reference_pattern`; built-ins declare patterns in `BuiltinTypes`. Only complete grammar matches at a word boundary are references. A planner run resolves references in the text a person wrote (`pm.PlanningReferenceText`), never in hashd's own rendered question text or framing. Unresolved items are aggregated in a Diagnostic before an agent is called. A failed refresh can use only the same story's verified stored capture, with a notice. A cache with no producer evidence cannot be promoted into a trusted planning capture.

**Search, lookup, preview and import.** `GET /connectors/search`, `POST /connectors/lookup`, `POST /connectors/preview` and the preview file read are authenticated operator reads, excluded from internal-agent token scope. Preview shares capture identity and file integrity validation and never exposes a cache path; it does not pin submission, because planning's fresh owned capture remains authoritative. Search results carry page-local `imports` marks from the hashd server (`reqs.LookupLiveImports`) for items already imported in the project; an unreadable lookup is reported as unavailable, never as nothing imported. `POST /suggestions/import` checks each item against the capabilities probe before its write transaction, which calls no tracker, then creates or refuses per item. An open or dismissed suggestion keeps its connector, connection and resource identity imported within its project, so dismissal still blocks another import. Neither dismissal nor restoration writes to the tracker.

### Tracker watches

A tracker watch keeps one person's own not-done work in one tracker flowing into hashd as that person's stories, each linked to its item. A watch belongs to one person, for one connector in one project (`connector_watches`, one row per owner).

- **Scans.** Each housekeeping sweep of the project starts one scan of every watch that is on and waits for none; there is no timer, schedule or setting of its own. Each watch's scan is one workflow per project, connector and owner (of a named watch, its name), run one at a time within the project, named watches first (**Lock topology**, **Watch scans run one project at a time**), so a scan still running at the next sweep is not started twice.
- **One read and skip rule.** `ReadConnectorWatch` is the one read: the preview shows what it returns and the scan calls it, so the two make the same tracker call and classify alike. It reads every page with no item cap; an incomplete read fails whole and no partial list is returned. The read writes nothing.
- **No second story.** Each pull-in re-checks the project-wide live-link and live-import rule in the transaction that creates the story, so an item linked or imported since the read, or by a concurrent or retried scan, gets no second story. Nothing is written to the tracker.
- **The owner's account only.** A watch reads its tracker only with its owner's own account for the connector's configured destination. Nothing falls back to the asker's account, the project's credentials or the host's. Every watch route reads and writes only the requester's own row.
- **Preview before on.** Every save as on is refused unless the stored last successful preview ran with exactly the filter being saved and read where the connector points now. The read, the decision and the write happen in one write transaction, and a save as on also holds the project lifecycle lock so no configuration write moves the destination meanwhile. Stopping a watch needs no preview and meets no refusal.
- **Records.** A scan whose tracker read succeeds replaces the watch's last-scan record; each failed item is recorded with its own Diagnostic. A failed scan is recorded as a durable `operation_result` and alerts its owner; the next scan without failure clears it.
- **One source for clients.** `GET /connectors/{name}/watch` serves everything a client renders (on or off, the owner and their account, the filter in force, the last preview and last scan, the warnings), so no client works any of it out.
- **Named project watches.** A project's own rules share the table and the routes: `connector_watches.name` is `''` for a personal watch, unique by its owner, and otherwise a named watch, unique by project, connector and name whoever holds it. The routes take the name as `watch`, and `GET /connectors/{name}/watches` lists them. A named watch stores its credential holder (`user_id`), whose account its scans read with, apart from its assignee (`assignee_id`), whose Suggestions or Stories it creates, and its intake (`create_stories`); each editor's preview is their own (`connector_watch_previews`), with the intake it ran for. Every member reads one; only a server administrator edits, turns off or removes it, and an edit makes the editor its holder, refused as a transfer until it names the holder it replaces. Its scan imports each item as an available Suggestion of its assignee through `reqs.ImportWatchSuggestions`, in one write with the rule's re-check and its last-scan entry, or with Story intake through the personal watch's `PullInWatchItem`, read with the holder's account and created, placed and planned as the assignee's. A Story it creates carries `human_approval_required` in its data, so autonomous mode takes no size offer of it after any planning or edit write (`Server.TakeSizeOffer`) and its draft waits for a person (WF.md, **Named-watch Stories stop for human approval**). Details: docs/CONNECTORS.md, **Named project watches**.
- **Web Settings.** A story-source connector's Settings page shows **My watch** (`GET /connectors/{name}/watch`, no name, the reader's own) and **Project watches** (`GET /connectors/{name}/watches`, every rule as the server reads it, for every member) in separate fragment slots, so neither's refresh replaces the other. The list keeps the rules in the server's order and each rule's scan record whole; an empty list and a failed read render differently, and a failed refresh keeps the list it had beside its Diagnostic. A rule's Turn off (the named PUT with only `enabled: false`) and Remove (the named DELETE) are offered to the solo user and a team server's administrator, from the server's mode and `/status` facts, whatever the holder's or reader's account state, since neither reads the tracker; the server's `requireWatchEditor` stays the authority, and each answer redraws only that rule. The same people get an editor per rule and a new-watch draft, each its own swap target and id scope: the shared filter form with the rule's assignee and intake (a new rule defaults to its creator and Suggestions, Stories offered explicitly; an existing rule keeps its own), previewed through the named preview with `create`, read with the editor's own account and kept as that editor's own preview of that rule. The answer redraws that editor alone, from a fresh named GET; a refusal keeps the draft and the editor's last successful preview. The preview is shown with where the connector points now, never as a destination the preview recorded. Each editor saves its draft on or off through the named PUT with its filter, `create` and, on a team server, `assign`; the server decides whether the editor's preview covers the save. A `connectors.watch.transfer` refusal is shown whole with a separate confirmation form carrying the refused save as sent and the refusal's `holder_id` as `transfer_from`, so only an explicit confirmation of that same edit transfers the holder and the editor's own form never sends it; cancelling sends nothing. A save that lands redraws the Project watches slot from a fresh list read (`HX-Retarget`, not out of band, so the saved draft is not refilled), the saved card from the PUT's answer and every other editor kept in place (`hx-preserve`). A named rule's work is never accepted, approved or implemented by hashd: Suggestions wait for acceptance and linked Stories stop for human approval after planning, autonomous operation included. docs/WEB.md, **Settings: tracker watches**.

## Suggestion Lifecycle

`POST /suggestions/{id}/transition` accepts `dismiss` (`available` to `dismissed`) and `restore` (`dismissed` to `available`), with an optional `reason`. A dismissed suggestion is not actionable and does not satisfy suggestion dependencies as completed work. Restoring re-evaluates the original dependencies and active-story coverage. A wait on a story is judged by the story prerequisite rule (`fsm.StoryPrerequisite`).

`reqs.TransitionSuggestionWithData` commits the state, the current dismissal (`suggestions.data.dismissal`: actor, timestamp, reason) and the `suggestion_changed` event in one transaction, publishing only after commit; a failed event write rolls back the whole decision. The actor is the authenticated identity, else the solo server owner, else explicitly unattributed; the creator's attribution never changes. Restoration removes only the current `dismissal` object, so earlier dismissal events remain. Claim and dismissal contend on the same suggestion state, so only one succeeds.

## Restart Holds And Action Availability

What a restart hold refuses and where each workflow family stops for it are in WF.md, "Restart holds". A hold refuses execution-changing verbs server-wide with a 409 Diagnostic (source `hold.restart`), independent of `available_actions`: the FSM still advertises what the state allows. Read endpoints, and heartbeat and release of a held artifact lock, are never refused.

The owners: route-level admission in each handler before its first side effect; the engine chokes for worker-originated and startup paths (`server/internal/api/restart_hold.go`); the hold store (`server/internal/holds`); the workflow boundary (`server/internal/temporal/workflows/hold_boundary.go`); the stop gate (`server/internal/cli/restart_wait.go`).

### The hold: storage, admission, boundary check, readiness and release

**The hold.** One row per owner kind and scope on the system database (`execution_holds`). A restart hold is server-wide and covers every workflow family in `server/internal/inflight/families.go`; a workstream pause names one workstream and covers only its marked stop points. The row carries the exact request that holds it (`request_id`) and the server boot that took it (`boot_id`). The hold routes accept solo-mode callers, team-mode owners and admins, and the host credential: a token the running server writes to its ops directory, readable only by the account that runs it, which the middleware confines to the stop gate's routes.

**Admission is race-free by one lock**, shared by both hold kinds. Every admitted request holds its read side until its engine call has returned, and taking the hold takes the write side: when `POST /restart-hold` returns, every request that passed admission has already started, and every later one is refused. Admission is always taken inside the project lifecycle lock, never around it.

**The boundary check.** At a boundary the workflow runs `HoldBoundaryCheck`, an activity that reads the committed hold rows without the admission lock, because an admitted request can be waiting for this very workflow to close. With a hold, it records an acknowledgement for this exact run (`execution_hold_acks`), then reads the holds again, so a release that took its snapshot just before cannot strand the run. The workflow then blocks on the release signal or cancellation, and checks again: a signal is a prompt to look, never permission. A run already parked at a human gate checks only when the hold-requested signal arrives. An unreadable check retries rather than proceeding past a hold it could not read. Each call site is its own `GetVersion` change, so a run started by an earlier build replays the boundaries it already passed unchanged.

**Readiness.** The stop gate decides readiness on every poll from two reads, `GET /inflight` and `GET /restart-hold`. The inventory is built from each project's entity scan, each project's visibility listing of the families, one server-wide listing of the families keyed to no project, and the detect start records. A row reads held only when every execution behind it has an acknowledgement matching its exact workflow ID and run ID; every other row is running. Nothing is inferred from a stage name, an age or an entity's other executions. The few rows that leave the board without an acknowledgement (an idle `implementing` workstream whose run an exact engine read reports closed, a dead merge) are named in `server/internal/inflight`. The stop goes ahead when this request's hold is still the one in force, nothing on the board is running, and nothing is unchecked. The inventory is all-or-error: when any read behind it fails, `/inflight` answers 503 `inflight.incomplete` with no board, and the gate stops nothing and keeps waiting. Work already stopped for a human is listed separately, never blocks, and is never touched.

**Detect starts.** A detect workflow ID hashes a repo path nothing else records, and the project may not be registered, so a detect start is recorded on the system database (`detect_dispatches`) before it is attempted and settled after, per attempt. A start whose outcome is unknown is listed as unchecked, so a plain restart does not reach readiness over it.

**Workflow epoch.** A release that cannot replay the histories an earlier one wrote raises the workflow epoch, and its upgrade moves the older store aside (CONTAINER.md, Upgrades). The move loses every open workflow except those the server re-creates from its own databases: a run parked at a human gate, PR watches and the housekeeping sweep. Anything else blocks the move, and the restart names each blocker with how to finish it and stops nothing.

**Release.** `DELETE /restart-hold` deletes the row only for the request named, so a late release from a cancelled request cannot delete a later request's hold. It then signals every acknowledged run by exact workflow and run ID. Release is repeatable: the acknowledgements, not the row, decide what is signalled, so a later release or the next startup re-delivers.

**Shutdown and startup.** The hold row survives the stop. A replacement server does not start held work before it is ready: held runs wait on a signal, hold rows still refuse admission, and startup auto-resume runs only after the startup release. Once the boot is ready (temporal client connected, worker started, its own API answering) it releases the holds taken by earlier boots, re-delivers to acknowledged runs, and records the outcome for `GET /restart-hold`. A boot that is not ready keeps the holds and says why; there is no retry loop. Work keeps its FSM and micro-commit or section position; nothing completed is repeated to resume. With the server's user service installed, the service is the supervisor that starts the whole stack again, and `hashd start`, `stop` and `restart` act through it. Those commands, `hashd backup restore` included, take one restart run lock first, so no start launches a server under a restore.

**Limits of this contract.**

- Families other than detect are found through the per-project visibility listing, so the board is only as current as that listing.
- An entity row with no open execution behind it can never read held, and a family with no modeled interior boundary (a PR-mode merge polling an open PR, a document lease a person holds) is ready only when closed. Each keeps a plain restart waiting; the way out is Ctrl-C or `--force`.
- A cancel can still leave a runner claim for the housekeeping sweep, so remove is refused under a hold rather than allowed to close a held run.
- Restart holds add no time bound of their own: the boundary check, the release signal and the command's requests reuse existing bounds.
- A reservation has no expiry and no lease: it stands until its holder or an administrator releases it, and a server restart does not end it.

### New-story placement preference

`runners.placement_preference` (system scope only; `shared`, `private` or `none`, default `none`) orders automatic placement of a new story or bug, and nothing else. The creation paths (`withStoryRunnerPlacement`, `withNamedStoryRunnerPlacement`, `withStoryRunnerPlacements` in `server/internal/api/story_runner_assign.go`) place with `placeNewStory`; `planningPlacement` and the run route place an existing unassigned story with `placeExistingStory`, and `chooseOperationRunner` never reads the preference. With a preference, `preferredRunnerTier` keeps, from the candidates `placementCandidates` already admitted by access and liveness, the private runners (`runnerAccessOf` level private) or the shared ones (Anyone, These projects and the local runner); when that subset is empty every candidate stays. Ranking is unchanged: the subset goes through `runnerLoads`, `lowestLoad` and `storyPlacementSnapshot.take`, so exact projected load, lower-ID ties, cross-project counts, capacity defaults and per-child counting in proposal order hold within the tier, and `writeAdmittedPlacements` re-admits the choice before the write. A named runner skips the preference. Set and reset:

```bash
hashd config set runners.placement_preference shared
hashd config reset runners.placement_preference
```

### Placement moves and pauses

Started-story placement moves (`POST /stories/{id}/runner`) take the shared decision path under both locks: restart holds, saved human edits and open worktree resets refuse. A story without a workstream uses the same endpoint and placement CAS, with no departure or teardown. The destination rebuilds from the branch and the placement epoch fences old-runner work; checkout state is never transported. Every completed micro-commit is published before its plan step is marked done, so runner loss or a move keeps completed progress without transferring local state.

A pause is a request addressed to the execution holding the workstream: its `request_id` is that execution's claim token, so a request whose execution ended stops nothing. At an edge the implementing step table marks `park` (WF.md, "Stopping at a seam") the boundary check answers `Stop` for the request (`server/internal/api/seam_stop.go`). The cycle writes its result as `stopped` with the micro-commit and next step, the request is settled, and the run closes and releases its claim and slot through the ordinary finish. Go is then the ordinary dispatch: it reads the stop while the workstream's command generation, placement and the commit's state are unchanged, and starts at the recorded step on the checkout as it is. A workstream pause does not cover the PR watch; the restart hold does.

A closed command occurrence whose original bindings still match may release its claim and record its failure. A superseded execution may record its own ending as history; it cannot release a replacement's claim, change current placement state or schedule a retry. A move retires earlier-placement run failures from current reads and preserves history, pending questions, review findings and human decisions.

### Runner waits and runner slots

What a person sees is in WF.md, "Restart holds". Both waits are computed at the boundary check, never stored as hold rows (`server/internal/api/runner_return_hold.go`, `runner_capacity_hold.go`); the slot store is `server/internal/runnerslots` on the system database, and the queue order is `server/internal/runnerqueue`.

**The wait for a runner.** After any boot, a run whose family puts work on its workstream's runner (`UsesRunner` in `server/internal/inflight/families.go`) is held at its boundary until that runner's event stream attaches on the server's version. That is the earliest point an offer can reach it. The runner's return releases every acknowledged run no other hold covers. There is no deadline: a runner that stays away keeps its runs `waiting`, never failed, and no other runner's runs wait for it. Moving the story to another runner asks its waiting runs to check again. The set of runners back lives in the server's memory, so every boot starts it empty.

**The wait for a runner slot.** A runner's capacity (`runners.capacity.<runner-id>`) limits ordinary work across every project placed on it. Work starts on a runner only through admission there, asked at a boundary, last, and only when no other hold covers the run.

- **Serialized admission.** Which queue entries could start is read inside the admission's own transaction, and a run left waiting is acknowledged in that same transaction, so work queued later never starts ahead of an earlier entry that could.
- **Queue order.** Two tiers: every workstream that has held a slot under its current placement waits ahead of every new placement. Within a tier the further-along story goes first, by stage group, then plan progress, then waiting time. No rank is stored.
- **The merge lock holder is exempt from capacity.** A merge or archive granted its project's merge lock is admitted to its runner at once whatever the load, and counts in that load. The project merge lock serializes every merge of the project, so a holder waiting for a slot would keep the lock idle while merges on free runners wait behind it. The cost is that a runner can be above capacity by one job per project whose lock holder runs on it. Only capacity is waived; restart holds and the wait for a runner still apply.
- **Pull request operations take a turn of their own.** PR create, push and reopen run no agent and take a one-at-a-time turn per runner beside ordinary capacity, in the order they began waiting (`TakesPRTurn`).
- **Ownership.** A workstream's slot, or its place in the queue, belongs to the execution that asked for it last. The slot goes back when the workflow that took it ends, on success, failure or cancellation; the exit names its own execution, so an earlier execution's exit gives back nothing. Housekeeping releases the slot of a workstream with no open run, so a dead worker leaks no capacity.
- **Boot reconciliation.** Before it admits anything, each boot reserves a slot for every stage a runner is already executing. Until that succeeds, nothing is admitted.
- **Capacity changes.** A config write that changes a runner's capacity runs that runner's dispatch pass, so a raise admits queued entries in order. Lowering it below the active load stops nothing.

**Waits free the slot.** A story waiting for a person, for the forge, or for its turn to merge occupies no slot and keeps its runner placement and its worktree. The writer that records the wait gives the slot back beside its write (the park at a human gate, a run blocked on a clarification, a merge-gate exit to `merge_test_failed`, a rebase's conflict, a merge's wait on its PR), and the runner's dispatch pass then starts the next work waiting. When the wait clears, the run asks for its slot at a boundary before it goes on, in the resume tier. A restart hold and the wait for a runner are not waits of the story's own: a run they hold keeps its slot. When one operation continues as another on the same story with no person in between, the slot passes to the successor with the claim.

**What the reads serve.** The runner reads serve each runner's `capacity`, its `active_load` (unclamped, so it can exceed capacity as above) and its `queue` in admission order, read from the same records the dispatch pass admits from, so no client recomputes the order. A read that fails serves an error in place of the three, never a partial queue. The workstream reads serve a slot wait as `capacity_wait` beside its reason. A workstream read that cannot read its runner's queue fails with a 503 rather than report queued work `running`. The refresh trigger is `runner_queue_changed`.

Go on a workstream whose work is queued for a slot, or whose run waits at a hold boundary with no hold left, dispatches nothing new: it delivers the release to that exact run and answers with the wait as its reason.

### Go's availability row

Go is one decision, `decideGo` (`server/internal/api/workstream_run_availability.go`), read by the `run` row and by the run route alike, so the row never offers what the route refuses. The route acts on the verdict: it dispatches, continues a rebase stopped on its conflict, or releases work that waits, starting nothing. The decision asks, in a fixed order, the caller's permission, queued work, the holds, the state's own `run` row and the run workflow's openness; an error in any probe refuses as unknown, never as running. An explicit `--run-anyway` overrides only the row's "nothing moves from here". Nothing on this path signals, dispatches, takes admission or fetches.

### Go beside Approve on a draft

A draft's `approve_and_start` capability row (`storyApproveAndStartAvailability`, `server/internal/api/story_approve.go`) offers Web and TUI a Go beside Approve. It reuses the approve row's own decision (`decideDraftApproval` accepts rather than parks) and evaluates `fsm.StoryAvailableActions` against the story as the approval would leave it (approved, its REQS narrowing written), with the story start's runner and license withholdings (`withholdStoryStart`). It is composed before the ownership filtering, which withholds it as it does the approval. It is a capability only: the client sends `POST /stories/{id}/approve`, then reads the story again, and sends `POST /stories/{id}/run` only when that read is approved and offers `start_impl`. The Web's continuation is `StartApprovedStory` (`web/internal/service/http_service_stories.go`), never the resume branch of `RunStory`. Go's outcome lands in the story head's Go region, beside the result region and outside its clearing. When a creation base branch is to be chosen, Go continues through the page's one run form: while it waits, the Go region carries the `go` field that form includes, so its submission (`RunStory` with `go`) reads again and starts through the same method, replacing only that wait. Any other head request empties the Go region. A draft keeping an open replanned workstream is not offered Go: its approved run only hands that lane back. While either choice's approval is in flight the TUI admits neither (`_approval_in_flight`). The TUI continues on the first story read started after the approval committed (`_continue_go`), through the same run validation and base-branch choice as G. Either way the approval stands when the second step does not happen, and both steps' warnings and any run refusal are shown whole.

### Reject and Feedback notes

The reject and feedback rows' notes are the one statement of what each does (WF.md, "Reject and Feedback say what they do before they are sent"). `withRejectScope` (`server/internal/api/workstream_action_labels.go`) reads `loadRejectFindingsScope`, the scope the findings read and the reject route already share, once for the available reject row's two scope facts: its `include_forge` default while PR threads are unresolved, and its note (merge-gate stop FIX, finished-plan FIX, PR-state FIX, or the retry of the next undone micro-commit). It runs after `withWorkstreamActionLabels`, so a note already there stands (Rework, the concerns park), and gives the PLAN_DEFECT row, whose label names its retry, none. `withWorkstreamActionLabels` also gives every available feedback row its guidance note and, at a standing verdict gate, appends `feedbackGateResolutionNote`. The Web reject form renders the note from the findings read's reject row (`RejectFindings.Note`) in place of its former generic lines; the guidance popover shows the row note as its only prompt. The TUI passes the row note into `PRRejectModal` (`action_note`) and appends the feedback row's note to `_open_ws_feedback`'s prompt.

### The human editor

A pause is the `pause` capability row (WF.md, "Workstream pauses"); it withholds no other row. The human editor's three writes are rows of the workstream table, each a self-loop:

| Row | Endpoint | Offered when |
|---|---|---|
| `human_edit_save` | `PUT /workstreams/{id}/files/content` | nothing runs on the story |
| `human_edit_discard` | `POST /workstreams/{id}/human-changes/discard` | the same, and a batch is saved |
| `human_edit_commit` | `POST /workstreams/{id}/commit` | the same, and a batch is saved |

Each route reads the workstream again and refuses a write its row does not offer now, and writes under the worktree's write lock (`lockWorktreeWrite`, per workstream), held from before the file is read through the rename or commit that replaces it. The lock is process-local, so the commit's workflow runs on the in-process worker.

**Saved edits refuse execution.** While `saved_human_edits` holds a row for a workstream, admission refuses its execution; discard and commit are the two ways out. A discard restores each file to its content from before its first save in the batch, by writing bytes: it never runs a git command, because restoring from the index would erase what the agent left unstaged.

**The commit is path-scoped, not edit-scoped.** It runs `git commit -- <paths>` and no `git add` (`server/internal/api/human_changes_commit.go`). Paths inside the batch are committed whole from the working tree, so work already in those files lands in the human's commit; the preview states that split per path, and asks git rather than comparing strings so path filters and line-ending settings cannot make it answer wrongly. A probe that cannot answer refuses. The commit marks no planned micro-commit done, releases no pause, resumes nothing and pushes nothing. It moves the branch, so a final review recorded before it no longer matches the tree it graded and the merge path refuses.

**Two identities.** The confirm token binds the preview to the commit: it covers HEAD and every flag the preview reported, and a stale one is refused. The retry token is the operation key of the commit's intent, and holds nothing the commit moves: the pause instance and the batch's saved versions.

**Retry is by the commit's record, never by content.** The commit is recorded as a `human_edit_commit` intent (`commitrecord`) before it is made; a retry reads that intent first and settles one left open from git by its exact parents and tree. A commit the intent names is checked against the branch before it is believed, since believing it clears the records that refuse execution. A crash leaves the intent open and execution still refused, and the next attempt finishes. The failure-window inventory is the typed table in [`server/internal/commitrecord/failure_window_inventory.go`](../server/internal/commitrecord/failure_window_inventory.go).

**The commit is managed execution.** The route dispatches a workflow (`temporal/workflows/human_commit.go`) and may wait on the result, but the wait never owns the operation. It is managed because commit hooks can run for minutes and a synchronous handler is invisible to the restart board, not for idempotency: the commit activity runs once, and an uncertain outcome is settled by reading the branch. Dispatch takes the project lifecycle lock and admission and releases both before the wait, so hooks never run under admission. A restart hold refuses the commit; the batch's own saved edits do not.

## PR Creation And Merge Actions

The states, the verbs offered at each and what a person sees are in WF.md. This section holds how the PR, rebase and merge paths are built and the rules they keep.

`create_pr` maps to the PR-create endpoint and workflow; `start_merge` maps to the merge endpoint and workflow. Creation stops at the PR lifecycle and never schedules a merge. PR push is the separate `pr_push` capability. Every surface reads eligibility from the rows `workstreamOperatorActions` serves (FSM eligibility plus the merge profile's PR prerequisite); no client checks a guard itself, and no client decides from a historical tag such as a past run's `failure_type`.

### Story rebase

| Action | Row | Endpoint |
|---|---|---|
| rebase | `start_rebase` (into `rebasing`) | `POST /workstreams/{id}/rebase` |
| AI resolve a rebase conflict | `rebase_resolve` | `POST /workstreams/{id}/rebase/resolve` |
| go on after a fix by hand | `rebase_continue` (the `run` row) | `POST /workstreams/{id}/run` |
| cancel a rebase | `rebase_cancel` | `POST /workstreams/{id}/rebase/cancel` |

The endpoint takes the project lifecycle lock and admission, moves the workstream into `rebasing` and dispatches `StoryRebaseWorkflow` (one per workstream) with the state it was admitted from and `base_sha`. The steps run on the runner that holds the story (`mergeflow.RunStoryRebase`, `RunStoryRebaseContinue`, `LandStoryRebase`, `UndoStoryRebase`):

- The story branch is rebased in its existing checkout with the original tip retained in refs. Uncommitted work is carried as one hashd-made WIP commit that is never pushed and is unwound after landing by a soft reset, so the work comes back with its files unchanged.
- A conflict leaves the stop in place and waits for a resolve (the agent) or a continue (the operator's fix).
- Landing is a lease push, and the workflow accepts it by atomically moving `base_sha`, taking the return edge and recording the result.
- Any ending but a landing runs undo on a disconnected context, which restores the pre-rebase tip with the work uncommitted. An ending proven not to have reached the rebase body returns the story without an undo.

### Final review currency

Landing work needs a current final review, with or without a PR: the `final_review_current` guard sits on `start_merge` and `create_pr`, and a PR's forge review and CI gates apply on top. "Current" has one definition, `review.FinalReviewCurrencyOf` (`server/internal/stages/review/currency.go`): the latest final review's state is `verdict`, and the change hash it recorded equals the change hash of the branch over its merge base now.

- The change hash leaves out context and line numbers, so a clean rebase keeps the review current and only a change to the story's own patch makes it stale.
- Two writers may link the reviewed patch to a changed one with an operation result (`automatic_rebase_recovery`) that the currency walk chains from the reviewed hash: a fully verified AI conflict resolution, and the merge gate's own changes (migration renumber, regeneration, whitespace fix, the verify phase's documentation commit). Any change between the approval and a link's entry hash breaks the chain. No client can record either link.
- A hash that is missing or cannot be computed is not current and refuses as "could not be read", never as "stale".
- Reconciling a landing the forge already made is the exception on `start_merge` (`fsm.MergeAlreadyLanded`): it admits without reading currency, and never declares the review current.

In `spec_mode repo` with PR merges, the merge gate's verify phase writes the story's SPEC update and REQS burn as one ordinary workstream commit (`merge_doc_update`) before the full test, so the PR carries it and the test runs on the tree containing it. Before any rebase, a `merge_doc_update` tip that would not apply cleanly is dropped and written again at the next merge gate.

### The merge route and admission

A merge has one route (`mergeflow.EffectiveMergeMode`): the PR route when the profile's `merge_mode` is `pr`, the request names `pr`, or the workstream has a linked PR, and otherwise the local branch tip. The admission row carries that route's dispatch refusal: no PR in a pr-mode project, unpublished local commits, and the forge's readiness as the PR watch last read it (`mergeflow.PRForgeReadinessRefusal`), which is the merge's own verdict on the stored `pr_watch` snapshot and never a forge call. The snapshot decides only when it is of the PR's current published head and its watch is running; otherwise the merge is admitted and judged live. Dispatch reads the profile again after its reload under the lifecycle lock.

- **The forge is read first.** The merge's begin reads the PR's status from the forge before final-review selection, auto-merge withdrawal, recovery, publication or merge work. A merged result goes to the external landing and locked archive with no rebase, tests, push or forge merge request. Closed and failed reads stop and restore the state the merge was admitted from.
- **The head must match.** The PR merge proceeds only when the forge-reported PR head equals the local committed branch tip, checked inside the locked activity immediately before the forge merge call (`mergeflow.MergeApprovedPRLocked`). Anything else, a failed read included, stops and returns the workstream to `pr_open` or `pr_approved`.
- **Publication is confirmed.** After a push, PR publication confirms its pinned commit with a live read of origin; a failed confirmation reports `push_unconfirmed` and does not advance state.
- **External merges.** When the PR check observes a forge-side merge, it records the landing and archives through the merging sub-FSM's `pr_merged_externally` edge, without running the local merge steps.
- **A `merged` workstream's merge row** is the self-transition `merged -> merged`, which re-runs the post-merge archive from its checkpoint.
- **Backend capabilities.** PR settings and the per-request strategy override are held to the forge backend's capability check ([FORGES.md](FORGES.md), section 5).

**Aborting a dead merge.** `hashd merge <ws> --abort` uses the same endpoint and runs the housekeeping sweep's dead-merge judgement and recovery (WF.md, **A dead merge**), leaving `merging` by the abort edge for the state the merge was admitted from. Its row is available only when that judgement reads the merge as dead. A queued merge waits for its turn without bound: the sweep's age failsafe skips an `acquire_lock` stamp while the merge's execution is running or cannot be read.

**The merge gate's exits.** AI resolve follows where the gate left the workstream: a rebase or conflict parks at `merge_conflicts`, a failed verification at `merge_test_failed`, and a rebase refused before it reached any file parks back at `active`. An automatic FIX moves the workstream to `implementing` by an internal edge in the same assignment-fenced transaction that binds the FIX, and the repaired workstream stays at `implementing` until it is verified, when one transaction keyed to the run's claim moves it to `ready_to_merge` or `pr_open`. Stops an agent's own output caused, and a suite the project's own `test_timeout` stopped, park for a person with the stop's Diagnostic recorded whole. WF.md's merge-gate section owns the shapes.

### Archive after a PR landing

Before source cleanup, the archive completes the PR landing evidence after its credentialed target fetch. In `spec_mode repo` it decides each artifact from that landing: SPEC is skipped when the landed source commit is the merge gate's documentation commit or the gate's documentation step completed on it; REQS is skipped only when the landed commit itself shows the story's text removed. When nothing remains to write, archival completes without committing or pushing. Any undelivered artifact, any landing that cannot be established, and every other merge mode or spec mode keep the post-merge writer.

Squash and merge identities are recovered from the forge when missing and recorded through the shared transformation writer; an interruption after storage reuses the record. These records are evidence of an already landed merge: a failure to record them keeps its Diagnostic and does not prevent story closure or source cleanup. A delivery over the call-report limit is sent as an undetermined failure, never as truncated evidence.

### Verification and the test verdict cache

What verifies a rebased tree is one policy on every path, `DecidePostRebaseCheck` ([WF: Post-rebase check](../WF.md)): a clean rebase of a tree with a recorded full pass runs the configured build alone; a resolved conflict over such a tree runs the build and then the fast check; with no proof, and in automatic recovery, the full command runs. In approved-PR chute verification a command that exits non-zero runs once more immediately on the same checkout; two failing exits stop at `merge_test_failed` with both failures recorded.

A project test command's verdict is recorded under the project's `gate-receipts/` directory, one file per key.

- **The key** is the git tree of everything the command could observe (tracked changes and non-ignored untracked files, written through a scratch index), the argv with its working directory, and the path and content digest of the executable. Workstream, branch, destination SHA, worktree path and timeout are not part of it. A fast-check verdict also carries the digest of the touched-file list it was handed and never matches a full-command lookup. A run with a project environment carries the environment's digest (names, types and versions, never a value); a key with a secret or credential entry is neither reused nor recorded. A checkout whose tree cannot name its content (converting attributes or settings, submodules) is keyed by its clean HEAD plus a fingerprint of every path on disk.
- **Recording.** A verdict is recorded only for a run that completed and left the key unchanged. Build commands are never cached.
- **Reuse.** Only a pass is reused, within seven days of recording and when its duration fits the reusing site's test timeout; a recorded fail never short-circuits a run. Every reuse records a `test_verdict_reused` timeline row, and a reuse whose row cannot be recorded is not a reuse: the command runs.
- **Proof across a rebase.** A narrowed post-rebase verification looks up its proof before the rebase: a full-command pass for the pre-rebase tree, a pass that recorded clean sync rebases alone carried to it, or, for the plan's last micro-commit, a full pass paired with a later fast-check pass keyed to exactly the judged tree. A rebase that was not a recorded clean sync rebase breaks the pairing.
- **Document-only exemption.** In the approved-PR chute alone, a clean rebase of a proven tree onto a target whose every change is a workflow-owned REQS or SPEC file is not verified again, and records a `post_rebase_check` row naming the retained proof. The rule is pinned per attempt from the workflow's recorded input, never from the runner's binary version.
- **Baseline-only failures.** A required-check failure whose every failing test the workstream's baseline recorded before the story parks with no judge or FIX and is offered to go-anyway, whose acceptance the next gate honours for exactly those failures at that revision ([WF: Merge-Gate Recovery Decision](../WF.md#merge-gate-recovery-decision)).
- **Baseline retries.** A plain Go at a named-failure baseline stop whose target has not moved reads the index through provisioning's own eligibility checks, past the workstream's failing source (`runflow.LookupCleanBaseline`). A clean pass is recorded as the inherited baseline source by `RecordProvisionBaseline`, clearing the failure evidence, in the same transaction as `override_baseline`; without one, the dispatch is refused with `dispatch.run.baseline_failed` and the evidence is kept. At a `baseline_unparsed` stop with an unmoved target, provisioning's `provision_baseline` read (`runflow.ReadProvisionContext`, given the assignment's run-anyway) withholds the recorded incomplete evidence a plain retry would re-run (`provisionRetryReruns`; Go anyway and `baseline.on_unparsed_failure: warn` keep it), reads the index past that source and inherits usable evidence there through `RecordProvisionBaseline`; with none, the same read names an earlier matching peer to wait on, on the first read and each reread, before the command runs ([WF: Workstream State Model](../WF.md#workstream-state-model)).
- **Retention.** A baseline commit association is kept while it matches an applicable branch's observed tip or an unfinished workstream's `base_sha`, or an unfinished workstream's records name its verdict; any undecidable case is kept. The housekeeping sweep evicts the rest under the verdict store's writer lock. Ending a story deletes the verdict files its workstream recorded unless something still names them. A missing or unreadable verdict file is a miss everywhere and fails nothing.
- **`hashd test`** writes the cache too: it computes the key before and after the run with the same key function and posts a completed run whose key did not change. The server attributes such a verdict only from records it holds.

## Standing Rulings

A ruling is an operator's standing dismissal of a finding, which reviewers are told not to raise again. Rulings are the entries of `workstreams.acknowledged_concerns` (`review.AcknowledgedConcern`), numbered `ACK-NNN` per workstream.

| Action | Endpoint | Command |
|---|---|---|
| Record a ruling | `POST /workstreams/{id}/acknowledged-concerns` | `hashd workstream acknowledge` |
| Record rulings with a reject | `POST /workstreams/{id}/reject` (`dismissals`) | `hashd reject --dismiss` |
| List the rulings | `GET /workstreams/{id}/acknowledged-concerns` | `hashd workstream acknowledged` |

- **Append-only, in every state.** A ruling names one recorded finding (an internal reference or a stored forge thread reference) or covers free text, with a required reason.
- **Self-contained.** A resolved reference copies the item's full text, class, file and principle into the entry, so the ruling does not depend on the review row and survives `replan` and `reset`, which delete those rows. Forge references read the stored findings ledger; they neither refresh the forge nor resolve threads.
- **One writer.** `runflow.AppendRuling` (`server/internal/runflow/rulings.go`) reads, dedupes, assigns the next id and saves in one write transaction, so overlapping writers land with distinct ids, and records a `ruling_recorded` timeline row in the same transaction. A ruling identical to a standing one writes nothing. The run workflow records through it too (the autonomous nit-only dismissal).
- **With a reject.** A reject's dismissals pass the same checks before the reject writes or signals anything: one that does not resolve refuses the whole reject. They are recorded before the reject's signal or dispatch, so a retry after a failed delivery finds them present; a reject that appends a FIX writes them in the FIX's own transaction. Feedback text and findings merely left out of a selection never record a ruling.

## Rejection Findings

**One selector.** `GET /workstreams/{id}/review/findings` returns source-labelled Markdown and whether rejection at the current gate creates a FIX. The same server selector supplies the default findings to rejection and to export; clients never choose a historical review or format forge threads. The read dispatches no workflow and resolves no forge thread.

**What a reject takes.** `POST /workstreams/{id}/reject` takes optional `findings` and source options. With none, it uses the latest applicable internal final review, and at `pr_open` and `pr_approved` also the PR's open forge threads and current changes-requested reviews. An explicit `findings` array replaces the whole selection, an empty one included, and never reads the forge. The source options only subtract from the gate's selection; `exclude_findings` subtracts named stored identities for this reject alone and records no ruling. Conflicting options are refused with a Diagnostic before auto-merge withdrawal or any other side effect. `feedback` is separate human guidance that takes precedence over findings; a FIX needs findings or guidance. At an open PR, empty final findings and guidance with explicit valid dismissals instead write only rulings through `recordRejectRulings`, returning `outcome: declines_recorded`. This includes manual dismissals without triage. The route decides this path under the lifecycle lock before auto-merge withdrawal, carrying the full selected findings and any unpublished-work warning through either outcome so a later forge change cannot change the decision, preserving the plan, stage and PR and dispatching no implementation; the CLI reports success without a run instruction. With no dismissals either, the submission still refuses. Findings or guidance keep the existing atomic FIX-and-rulings transaction; closed-PR Rework and merge-gate rejection keep their existing requirements.

**Forge findings and the PR head.** A default forge read that fails refuses the reject before any write. A default read withheld because local work is ahead of the reviewed head carries on without the forge findings and returns a warning; an explicit request for them refuses instead. The reject row carries `include_forge` as a selection default while the PR has unresolved threads; it is not a permission and not a count of findings.

When Reject loads forge findings, saved triage for the same PR at a different published head produces a stale-triage warning, including an examination with no recommendations. Current triage, another PR’s triage, and no saved examination do not produce that warning. The warning leaves manual Reject and source selection available and stays outside exported findings Markdown. CLI, Web, and TUI offer manual Triage findings again only when the server’s `available_actions` offers `pr_triage`; no retriage is automatic. Unpublished-work withholding remains separate and keeps its existing refusal for explicit forge selection.

**Editable triage defaults.** Recommendations apply only when the saved PR key and full published head SHA match the forge read, and only to unresolved discussions with matching stable forge thread IDs. Matching outdated threads are included; unmatched threads still use `currentForgeThread`, and internal findings and review-level requests keep their ordinary selection. A Fix default carries its complete guidance; a Decline default carries its complete reason. Web and TUI let the operator reverse, edit or omit each decision, and excluding the forge source excludes its decisions too. Closed-PR Rework and merge-gate rejection retain their existing contracts.

Readiness-exempt discussions retain ledger identities and their exemption so matched recommendations can submit Fix or Decline, including blank-root discussions. The ordinary open-ledger query excludes them, preserving manual Markdown folding and ordinary Reject selection.

`review/findings` returns these defaults as `triage_decisions`, keeping stable `thread_id` distinct from the dismissal's stored `finding_ref`. With matching defaults, `hashd review findings ID --include-forge` exports a JSON draft containing ordinary `findings` and editable `triage_decisions`. Edit a decision's `decision` (`fix` or `decline`) and `text`, or remove its entry, then pass the draft to `hashd reject ID --findings-file <file>` (or `-` for stdin). A recognizable triage JSON envelope with a parsing error is refused before submission, so malformed all-decline drafts cannot become FIX prose. Without matching defaults the export stays Markdown; ordinary Markdown replacement and `--dismiss` keep their existing meaning. Source flags and exclusions still work on the automatic selection.

Telegram retains ordinary current-thread and review-level selection, including
threads with saved recommendations, without triage controls or automatic dismissals.
Explicit triage decisions determine carried identities; equal evidence bodies do
not fold declined or omitted recommendations into the FIX. A loaded draft sends
`triage_submitted: true` even when every decision is omitted or the forge source
is excluded, preserving that distinction from ordinary Markdown replacement.
Forge source summaries count recommended unresolved discussions too.
Automatic Reject submits the matched default Declines as dismissals, atomically
with any FIX, including at completed-plan gates with explicit forge selection,
or through the existing declines-only outcome at PR gates.

Loading and editing create no rulings and dispatch no work. Only submitted declines become dismissals through `resolveRejectDismissals`; Fix decisions retain their thread identities, including outdated ones, through `foldedThreads`. The stored-evidence replacement path reads no forge. Mixed submissions append one FIX containing the final selected findings and guidance, with rulings and folded identities in the same transaction. Declines alone use the existing `declines_recorded` outcome, preserving the PR, stage and plan without starting implementation.

**The PR panel** is one server object, `presentation`, built by `/pr/threads` from its own read and the PR watch's latest snapshot. Reviews on an older commit, outdated threads and threads a reject carried into a FIX go to details; a carried thread is current again once its author reviews after the fold and leaves it unresolved, because a FIX is not proof of a fix. Hiding older evidence decides nothing: readiness and the merge guards judge as before.

**One decision.** The reject row and the reject endpoint are the table's `reject` row (`server/internal/fsm/workstream_fsm.json`), composed in `server/internal/api/workstream_reject_availability.go`. The route evaluates the same composed row twice: as its preflight, before a `forge_autocomplete` PR's auto-merge is withdrawn, and again under the lifecycle lock before feedback, rulings, a FIX, a gate signal or a reset. In a `forge_autocomplete` project the route takes the workstream's execution claim before the preflight and holds it through the decision, so no workflow can be dispatched in between.

**Reject at a merge-gate agent stop** appends one FIX built from `feedback` alone. The FIX, an expiring `rejecting` marker and both evidence rows are written in one transaction before the decision is delivered. While the marker stands a re-issued reject is refused; afterwards the evidence rows identify the pending FIX by id, so a reject with the same guidance delivers it rather than appending another, and one with different guidance is refused. A definitely refused signal restores the plan and clears the marker in one transaction.

**Story-side refusals.** Story forward actions share one check (`storyContentQuestionsRefusal`): pending blocking story questions refuse approval, splitting, an Arc proposal request, starting implementation and approving a ready Arc plan, and the served action rows use the same check. An implementing story takes direct content edits only until its workstream's first `breakdown` stamp, read in the edit's own write transaction; from then on its content changes only in planning, which `hashd replan` returns it to.

The adapter requirements for forge review feedback, a design that is unshipped, are in [FORGES.md](FORGES.md#7-review-feedback-adapter-contract).

## Public Interface Changes

CLI commands, subcommands, flags, and REST API patterns are public interfaces. Changing or adding them requires explicit maintainer agreement on naming, placement, and behavior before implementation.

Every `hashd` command must work non-interactively. Commands that prompt for confirmation need a non-interactive confirmation flag, and commands that ask for values need flags or arguments that provide those values in scripts.

## Event Bus And Durable Events

The server's in-process broker delivers live notifications through `/events/stream`. There is no external forwarder. Fan-out does not wait for slow consumers; full subscriber buffers drop frames. This SSE endpoint has no replay; clients recover state and recorded history through REST reads.

**The row is written before the frame.** FSM workstream and story transitions insert their `state_changed` / `story_changed` row in the CAS transaction that writes the status; a failed insert rolls the status back, and a refused or no-op transition writes nothing. The frame is published only after that transaction commits: by the transition when it owns the commit, otherwise through the caller's collector (`fsm.CollectTransitionPublication`). The project-scoped emitters whose frames can carry `attention` write the row first and publish only once it is written, so a client a frame wakes finds the row on its next read. A delivered frame does not by itself prove an event row: some frames record none.

**Side effects belong beside the transition.** Side effects that must happen as part of a transition belong in the Go server transition handler, next to the CAS write. They do not belong in a subscriber: subscribers can be down, race the transition, and require catch-up machinery.

**Not every insert is an event.** Output artifacts in `transcripts`, agent usage records and log files preserve evidence; storing them does not itself require an `events` row or a bus notification. If a live consumer needs to refresh when an artifact changes, publish a notification through the Go emitter; do not send output blobs over the bus.

**Standing rows.** Every standing row the server serves carries a `kind` from one closed list (`server/internal/standing`) and a `tier` the server picks from the kind (`fsm.AlertTierFor`, `server/internal/fsm/alert_tiers.go`), the only place the tiers' kinds and display durations are written. Clients never compute a tier. A producer whose kind depends on its input reads it from that package's named domain, so a value outside the domain produces no row rather than a new kind. The same package builds the condition vocabulary an automation may name: every failure-catalogue code and every standing kind, looked up by exact name.

**Automations.** A project's automations are read and written over REST (`server/internal/api/automations.go`); every write takes the project lifecycle lock and passes the config loader's validation. Writing them needs a server administrator, because an automation acts on each item as the item's owner, with the owner's own credentials. The engine (`server/internal/api/automations_engine.go`) runs in the server: an alert raise hands it the raised condition, and each housekeeping sweep hands it every workstream's active conditions, the only observation that may retry a deferred action. Its rules:

- A row matches only when its kind or its failure code equals the automation's `when`; nothing is inferred from a payload.
- One run of an action is open on an item at a time (one workflow per project, workstream and action), and a probe that cannot answer holds the action back.
- An automation acts at most once per unit: its condition on the item at the workstream's recorded head. A recorded outcome other than `deferred` or `waiting_on_owner` consumes the unit, and an unreadable record stops the decision rather than reading as nothing recorded.
- Before it dispatches, the engine asks whether the item's owner can act on the forge, through the same credential decision the run itself makes; no other user's or the server's credential is consulted. An owner who cannot act yet is recorded `waiting_on_owner`, a standing row that clears when the condition clears, the head moves, the run is dispatched or the workstream changes hands.
- An automation may not name a kind the engine itself raises. The engine never withdraws, suppresses or retires a condition.

Every run is recorded as one `automation_run` event (`server/internal/eventbus/emit_automation.go`) whose row and frame carry the same record; a record missing what its outcome names is refused, and nothing in it is truncated.

**Telegram.** The bot opens a project event stream and polls `GET /alerts` under each paired user's own credential, and sends server-marked `attention_toast` events and newly visible alerts privately. Before each send, `GET /telegram/delivery` resolves only that caller's bound private account and rechecks the project access policy. Unbound users receive nothing; there is no shared chat setting or fallback.

### Wire format

The broker carries the typed event struct directly, with no wire encoding, because the publisher and the SSE bridge are in the same process. When a frame reaches a client, the SSE bridge JSON-encodes the struct (`eventbus.EventJSON`, validated against the typed registry) and writes it to `/events/stream`. Clients decode it with `event_from_json`.

### Cross-language wire-format contract

The live contract is Go `json.Marshal` (the msg struct's json tags) against Python `event_from_json` (the msgspec Struct's `tag=` and field names). A field-tag typo on either side silently breaks every subscriber, so `server/internal/eventbus/contract_test.go` asserts every Python tag is in the Go registry, and `packages/hashd-client/tests/test_sse_event_subscriber.py` decodes SSE frames end to end.

Adding an event: define the Go msg struct with json tags, register its type string in `registeredEventTypes` (`server/internal/eventbus/decode.go`), and add the matching `BusEvent` Struct, with the same `tag=` and field names, to `bus_events.py`.

### Attention selection

Every event the server serves carries a boolean `attention`, computed on read from one selection in `server/internal/notify`; it is on the event list reads, on `GET /events/{id}` and on `/events/stream` frames, and it is never stored. An attention event that names a workstream or story also carries `attention_title`, the server-composed title. An attention frame whose event still raises an event toast carries `attention_toast`. An occurrence that raises an alert (WF.md "Alerts") is announced by the alert, so its event toast is retired: one problem, one alert. No surface keeps an event-type selection of its own.

The event reads take `attention=true` to serve only attention events, newest first. The filter is this selection applied on read, not a stored column. The walk is bounded: when it reaches its scan bound with rows left, the read fails with a Diagnostic naming the narrowing parameters, never a partial page. Older matches are paged by the `X-Hashd-Next-Cursor` header, and an unusable cursor gets a 400, never the newest page.

A toast announces an attention event; it is never the only route to the message. The event stays in the project's event reads, and the entity screen's standing records and `available_actions` are unchanged. Engine incidents are system-scoped and outside project history: an `engine_degraded` row is recorded only in the ops-root events store.

### State announcement withdrawal

`notify.FrameStateToast` serves live-only toast keys, tone, duration and withdrawal keys through `api/sse.go`. Clients do not infer departure from an operator press: committed state and condition events decide. See WF.md, **State announcement toasts**.

### Attention carriers

One row per class. An occurrence that records several events has one carrier; the third column names the events it records that are not selected, and the last whether its carriers still raise an event toast.


| Class | Carrying event | Not selected | Event toast |
|---|---|---|---|
| `run_stop` | `run_failed`; `run_closed_externally` with `notify=true`; `blocked` with a `run_id`, unless it is a review or plan park or waits on a clarification | | `run_closed_externally` only: a run closed in its outer leg, after it released its claim, leaves no standing error |
| `merge_stop` | `operation_result` with `operation=merge` and `outcome=failed` or `outcome=blocked` | a merge stop's `state_changed`, `blocked` and `merge_failed` | `operation_result` with `outcome=blocked` only, a notice that raises no alert |
| `archive_stop` | `blocked` with a `failure_event_id`, the engine janitor's needs-the-operator escalation of a post-merge archive failure, run or no run | | no |
| `publication_stop` | `operation_result` with `operation=pr_create` or `operation=pr_push` and `outcome=failed` or `outcome=declined` | | no |
| `awaiting_approval` | `state_changed` with `to_state=awaiting_human_review` from another state; `run_complete` with `status=ready_to_merge`, the final review's approve that opens the merge gate | a park's `review_needed` and `blocked`; a plan review pause's `blocked`; the runner's `state_changed` into ready_to_merge before the final review | `run_complete` only, the final review's approve; a park's blocked run raises an alert |
| `review_gate` | `state_changed` with `to_state=final_review_with_concerns` and `from_state=ready_to_merge` or `implementing` (a merge-gate repair's park); `final_review_concerns_raised`, recorded through the timeline when the workstream already sits at a PR state the concerns leave unchanged | the concerns' `review_needed` | yes: the concerns leave no standing error, so no alert carries them |
| `clarification` | `clarification_changed` with `status=pending` | the `blocked` exit of a run that waits on it | `clarification_changed` with `workstream_id` only: a workstream's question stands only while blocking, which the frame does not say |
| `arc_decision` | `arc_proposal_awaiting_decision`, recorded through the timeline | | no |
| `merged` | `state_changed` with `to_state=merged` from another state | the reconcile's `merge_reconciled` | yes, except a person's merge on the forge (`reason` is `eventbus.PersonForgeMergeReason`), which the `forge_merge` alert its archive raises announces |
| `implemented` | `story_changed` with `status=implemented` | | yes |
| `engine_degraded` | `engine_degraded` | | no |
| `refresh_failed` | `refresh_failed` | | no |

A `run_complete` is read by the status before any `; ` note.

### Toasts

A toast's tone comes from the tone contract in every client, with no local choice. A failed operator action takes its severity from the server's answer: `refused` (a 409: a guard or precondition declined the action) is a warning, and `failed` (any other error, an unreachable server included) is danger. An attention toast takes its tone from its event type, and `operation_result` from its outcome. Toast lifetime and stacking are each client's own; closing an event toast makes no request and changes no server state.

In solo and team mode, WatchApp startup and reconnect catch-up advance the serialized alert poll's cursor and record delivery identities silently, including deliveries accumulated while disconnected: neither individual nor summary toasts are created. Catch-up remains pending after failures or reads spanning connection changes, until a successful read applies within the current live connection; the initial connect does not invalidate an already successful startup baseline. Subsequent live alert deliveries announce locally for approximately 10 s, including critical alerts, bounded by earlier served expiry and lifecycle withdrawal. The app-wide alert stack holds at most three announcements across projects and system alerts. Overflow leaves at most two individuals and one summary counting additional deliveries, including the individual collapsed to make room, and directing operators to the Notification Center through `notifications`. The summary lasts approximately 10 s from creation; further overflow updates that same notification without restarting its countdown. Silent and collapsed deliveries enter `_alert_deliveries` immediately, with no queue or replay when capacity opens. Textual refresh and `_unnotify` release expired or closed announcement capacity while retaining delivery history. Closing, timing out or replacing a toast only releases its presentation; the server alert, Notification Center row and footer count stay unchanged. `_apply_alerts` refreshes a visible line without restarting its countdown and never reopens the same delivery after local removal. The Notification Center shows every authorized active alert with full served details and history; its explicit single and bulk dismissal controls write to the server. Browsing never moves the toast cursor. KeybindingFooter renders `alert_status_suffix` through its shared status role, with the viewer-wide active count and guidance to `notifications` in the command palette: hidden at zero, unknown before a successful read or after the latest read fails. Whole active reads, using the center's ActiveRead while open and app reads while closed, keep the count authoritative across authorized projects, system alerts and visibility changes, on polling, dismissal frames and reconnect. Read start times prevent older results from overwriting newer counts. Ordinary event and action-feedback toasts are excluded from alert capacity and keep their existing lifetimes. Other clients retain their alert contracts (WF.md, **Alerts**), including the Web toast's server dismissal on X or unhandled Escape.

## Health and readiness probes

`GET /livez` and `GET /readyz` are public in solo and team mode: the auth middleware admits them without checking any credential and attaches no identity. Both bypass synchronous access logging, so a stalled log write cannot push a response past its bound. The server serves only over TLS with HTTP/2, so a probe client verifies the certificate against the installation's CA (`$HASHD_OPS_ROOT/tls/ca.crt`) and never skips verification. `GET /health` is separate: it is the version and contract-metadata read for clients and the restart supervisor, and still requires a bearer token in team mode.

- **`GET /livez`** answers 200 while touching no dependency: the process is alive and serving.
- **`GET /readyz`** (`server/internal/api/readiness.go`) runs four bounded checks concurrently and answers 200 only when every one passes: the system database (a file-touching read); the project databases already open, never opening others; the workflow engine (frontend reachable and no open engine-health incident); and the ops root (writable, and above a fixed free-space floor).

`/readyz` deliberately does not check forges, trackers, connectors, LLM providers or unopened project databases, so an upstream outage or an inactive project does not take the server out of service. A failure answers 503 with each failed check's catalogued code and cause from the [Failure catalogue](#failure-catalogue) (`readiness.*`). Because the probe is unauthenticated, the body never includes raw error text, filesystem paths or project names; those go only to the server log. The container `HEALTHCHECK` probes `/readyz` and treats only 200 as healthy.

## Project visibility

In team mode, projects are open by default. A private project is visible only to its direct users, users in its assigned teams, and server owners and admins. Only owners and admins change visibility, grants or teams. Solo ignores visibility. Teams are named user lists; grants are managed from the project side, with no project roles or nested teams.

The system database stores visibility and membership beside user identity; a missing visibility row means open. `project_visibility.go` supplies the one read and delivery predicate and checks addressed requests before ownership or runner forwarding. An inaccessible project returns 404. Collection reads omit hidden projects; alerts are filtered on creation and on read, and event streams recheck delivery. Project-scoped chat and log streams stop writing after access is removed. Reads serve the choices and available methods through `ActionAvailability`; clients do not infer membership or roles. No visibility change alters repository credentials or forge permissions.

**Project activity.** `GET /projects/{name}/activity` is the project switchers' per-project figures, read once for each project `GET /projects` lists, which stays a plain list. Its handler checks `CanViewProject` itself before it opens the project's database, in both modes, beside the middleware's check, so a hidden project answers the same 404 as a missing one. The answer is `needs_you`, `running` and `failed`, each always present, a zero included, with optional `warnings` of whole Diagnostics. The counts come from the dashboard's own derivation without building a dashboard (`projectActivityCounts`): one `dashboardRuntimeStatuses` traversal over the unfiltered rows feeds the running stories as `GET /reports/active-stories` counts them now (`runningStories`), each workstream's attention, and the failed workstreams; `dashboardNeedsYou` then counts the caller's Needs you over those and the listed stories. `failed` is the distinct stories whose workstream reads `failed` or whose draft failed, a story with both counted once. Evidence that cannot be read refuses the read with a `project.activity` Diagnostic rather than serving a smaller count: the project database, the unread chat replies, the liveness of work that may be running, and the current-error inputs the dashboard's loader reads past, which this read collects (`listReadFailures`). A client then shows the project's activity as unavailable rather than zero and keeps the project selectable.

## Personal API token issuance

`POST /auth` accepts `personal: true` to issue a personal CLI/API token.
It trims and requires a nonblank description, resolves the acting person with
`personalOwner`, and inserts only while that user is active. Team members and
administrators issue for themselves; keyless solo requests use the server owner.
An unresolved person or inactive owner receives an actionable Diagnostic and no
credential. Issuance is server-wide and needs no project.

Only a successful creation returns the complete plaintext token, once; storage
holds its hash, owner and explicit `auth_tokens.personal` purpose. Sign-in
sessions, paired credentials and historical tokens remain nonpersonal. Telegram
cleanup excludes personal credentials even when their descriptions start with
`telegram: `. Omitting `personal`, or setting it false, preserves existing
unowned host issuance and its response.

`GET /auth?personal=true` uses the same owner resolution and returns only that
person's explicitly personal CLI/API tokens, even for administrators. Historical
credentials, sign-in sessions, paired credentials and unowned tokens stay out,
regardless of description. Each item contains its ID, description, creation time
and last successful use when available; neither plaintext tokens nor hashes are
returned. A successful empty list is `tokens: []`; a failed read returns an
actionable Diagnostic instead. Omitting `personal`, or setting it false, retains
existing administrative and device listing permissions.

`DELETE /auth/{id}?personal=true` resolves the same acting owner and deletes
only when the submitted ID, owner and explicit personal purpose match in one
statement. Administrators have no ownership override for personal selection.
Foreign, nonpersonal and missing IDs receive an actionable Diagnostic without
revoking any credential. A successful revocation removes the token from personal
listing and subsequent bearer authentication. Omitting `personal`, or setting it
false, retains existing administrative, host and device revocation permissions.

## User removal

`DELETE /users/{email}` (`server/internal/api/users.go`) removes a user, authorized by `serverAdministrator` (`server/internal/api/admin_guard.go`), the same check restart holds and central configuration use. An existing user is looked up by email ignoring case through one function (`UserByEmailFold`), because company sign-in matches that way and the column is unique only case-sensitively; more than one match is refused. The server owner cannot be removed. `PATCH /users/{email}` accepts either a `display_name` rename or a `role` change, independently. `hashd admin user rename` uses this configured-server route, requires a server administrator in both modes, and never opens a client database, including after failures. Renames trim and validate a non-empty unique name, permit owners and removed users, recheck authority in the write transaction, and update only `display_name` and `updated_at`, without role effects or role events. Role changes use the same authorization and lookup, refuse demoting the last active administrator, and record a `user_role_changed` row inside the write transaction. `GET /users` serves each row's offers in `available_actions`, so a client shows Remove, Reinvite and the role change only where the server would accept them. `GET /admin/users` is the administrative listing `hashd admin user list` reads from the configured server: guarded by `RequireServerAdministratorFor` in both modes (so a solo server with users left from a team-mode stint stays administrable), it returns every user who is not removed with the server's own `identity.UserState` and invitation expiry, and the seat usage `licenseReport` gives when the installed license verifies; `GET /users` keeps its own contract, empty in solo mode. The CLI opens no local database for the listing. `POST /users` adds an active non-owner (a member, or an administrator on request) with a one-time access token, under the same `RequireServerAdministratorFor` guard; the internal service token and the host credential stay outside it, since their scopes do not name it. It never creates the owner, who is provisioned on the server host before the listener starts. `hashd admin user add` has exactly these two paths. It resolves the target first (`resolveServerURL`, through `hashdServerEndpointFromURL`); only a request URL whose host this machine can bind (`hostIsLocalAddr`), with no server listening (`serverListening`: TCP connections must be refused both at that URL's own host and port and at the address this machine's server would listen on; any listener takes the add, whatever account or ops root it runs under, and any other probe answer refuses), lets it open the ops database, where `ownerbootstrap.ProvisionFirstOwner` checks for an empty users table and inserts the active owner in one write, so concurrent or later provisioning creates no second account. Any other outcome, including a target on another machine, an unresolvable one, or a database that already has a user, sends `POST /users`, and a failed request is the command's answer, never a reason to write locally. The installers (`setup.sh`, `dist/install.sh`) call it only for a fresh installation with no server database, before restart starts the new listener, through `provision_local_owner`, which pins the add to `--server http://127.0.0.1:0` (`OWNER_BOOTSTRAP_SERVER`). Port 0 is a local address no server can listen at, so the add skips the listener probe and writes the owner into the fresh root, while a previous installation being replaced keeps running until restart stops it and is never asked; if that root already has a user, the add is refused (`admin.user.add.owner_exists`) without a request, so neither installer ever creates an ordinary user on any server. `dist/install.sh` also skips provisioning when `remote_server_paired` finds `HASHD_SERVER_URL`'s host naming another machine. The running server's deployment mode decides licensing: on a team server `licenseLapsedRefusal` refuses the add while the license is lapsed and the verified license's seats limit it through `license.SeatsRefusal`; a solo server sets no limit. The caller's authority is checked again, and the case-insensitive email lookup, the insert, the seat count and the stored token hash all run in one `AuthQueries.Write` (`identity.ActiveUserParams`, `identity.InsertUserWithTokenIn`), so a concurrent demotion of the caller or two adds racing for the last seat cannot both succeed, and a refusal leaves no user or token. The token is returned only after the commit. Duplicate, ambiguous-email and removed-user refusals keep the shared account logic's Diagnostics, served as 409s. The CLI's email completion for the `hashd admin user` commands reads the same route, so its suggestions come from the configured server under the same authorization and are empty when the read fails or is refused; it never opens the ops database, and the host-local commands it completes for still run where they did.

`hashd admin user reset-key` always sends `POST /users/{email}/reset-key` to the configured server, with no offline exception. `RequireServerAdministratorFor` guards the operation; `credentialTargetWith` rechecks authority, resolves the email through `UserByEmailFold` and refuses removed users with invite guidance inside the same write transaction. Owner credentials additionally require `serverOwnerWith`, using transaction-bound queries because the database has one connection; in team mode an administrator cannot obtain the owner's credentials. Solo mode retains its implicit owner authority. Internal service and host credentials retain their existing scopes and cannot issue keys. The server replaces the key with `identity.GenerateSetupKey`, `identity.SetupKeyLifetime` and `SetUserSetupKey`, stores only the hash and expiry, and returns the plaintext once, after commit. Replacement invalidates the previous key; the existing `/setup` redemption burns the key when setting a password.

`hashd admin user token` routinely sends `POST /users/{email}/token`. It uses the same administrator and owner checks as reset-key, including rechecking authority and case-insensitive account resolution inside the write. `identity.IssueUserAuthToken` shares the transaction, active-account eligibility and credential storage with stopped-host recovery. Removed users receive invite guidance; invited users are refused with `admin.user.token.not_active`. `identity.MintAuthToken` and `StoreUserAuthToken` add an attributed hash without changing the account, prior credentials or certificate trust, and plaintext is released only after commit. REST authorization stays in the route's transaction-bound resolver; host recovery does not create an unauthenticated HTTP path or broaden internal/host credential scopes.

Token recovery requires successful effective-target resolution and endpoint selection, a local request host, verified process absence at both managed PID-file locations, and refused TCP connections at both request and bind addresses before opening storage. PID-file read errors, unresolved process identities and process-probe errors (including permission refusals) cannot authorize recovery. Unlike owner bootstrap, port zero never authorizes recovery. Remote targets, uncertain locality or probes and online refusals cannot fall back to local issuance. On the verified stopped server host, recovery requires no usable bearer token and can issue the owner's credential, but `db.OpenExistingServer` uses SQLite `mode=rw` on every connection and never creates a database, initializes a schema or adds a user. Other local administrative commands retain their own opening behavior.

`hashd admin user telegram <email>` uses `GET /users/{email}/telegram` to inspect
the binding or its absence, and `--clear` uses `DELETE /users/{email}/telegram`
on the same configured server. `RequireServerAdministratorFor` guards both
routes before account lookup or disclosure in team and solo modes; internal
service and host credential scopes exclude both. Shared account resolution
uses `UserByEmailFold` on the trimmed email, preserves stored spelling and
maps missing or conflicting accounts to the existing Diagnostics, including
conflicting accounts. Unlike credential issuance, inspection and revocation
permit owners and removed accounts. DELETE rechecks administrator authority
and resolves the target inside `AuthQueries.Write`, combining
`ClearUserTelegramIDByEmail` and `DeleteTelegramAuthTokensForUser` atomically.
It revokes residual Telegram tokens even without a binding and leaves other
credentials and users alone. It reports no binding only when there was no
prior binding and no tokens were revoked. The CLI preserves its output and revoked count, returns
account errors with exit code 2, and propagates whole server Diagnostics.
Configuration and transport failures fail without a local database retry.
Pairing remains self-service through `hashd connector telegram connect` and
the existing pairing routes; bot, Web and TUI workflows are unchanged.

**Removal is a soft delete.** The users row is kept with its id, email and display name and its status set to `removed`, so ids are never reused and every record of the person's work stays attributed to them. One transaction on the system database marks the user removed first, which takes the write lock, and then deletes their auth tokens, forge tokens, agent credentials and connector accounts, clears their password hash, setup key and Telegram binding, revokes their browser connections and revokes their sign-ins through the credential core's owner revocation. The revocation contacts no provider: hashd forgets the grants, it does not revoke them at the directory. Any failed write rolls the whole removal back. In-memory state, live browser sockets and pending pairing codes are dropped only after the commit.

**A removed user cannot sign in or be assigned work.** Every sign-in path requires an `active` user, and every credential writer checks the owner's status in its own statement, so a request authenticated before a removal stores nothing usable. The story owner write refuses a removed user inside its transaction. The user row and the owner column sit in different databases, so an in-process lock (`userRemovalMu`) orders the two: an owner write holds it shared from its status check through its commit, and removal holds it exclusively.

**Removal does not stop running work.** A run that started before removal re-creates no credential row. Open streams are not cut; the deleted token is refused when they reconnect. Items the user already owned keep that owner; removal reassigns nothing. A removed user is rendered everywhere as their display name followed by " (removed)", from one function (`ownerDisplay`).

**Inviting a removed user's email brings them back on their own row**, with their role and grants, as `pending` with a fresh setup key: removal deleted every way of signing in, so the person must redeem the new link. The lookup, the seat count, the deletion of any token minted in a race with removal and the status flip are one write under `userRemovalMu`. A user whose company sign-in the directory ended can be invited again, and the invitation keeps that refusal: the revoked binding stays, so they get no token until they sign in with that company account again. Refusing the invitation instead would lock the person out for good.

## Agent credentials and auth preflight

How a person signs an agent in, shared keys, sign-in modes and each agent's own configuration are in [AGENT_MANAGEMENT.md](AGENT_MANAGEMENT.md), **Authentication**. This section holds the rules the server and runners keep.

**One ladder.** Every launch picks its account by one ladder, on the server host and on any runner, in solo and team mode: the owner's (or requester's) own sign-in on the launching machine first, then the project key, then the team key, then the sign-in refusal (`server/internal/credinject`).

- On the owner rung a live registered credential wins over the harness login; a registration set to manual is treated as nothing registered. A sign-in probe that could not answer refuses at once and never falls through to a shared key; a dead registration or a signed-out login moves on to the shared rungs.
- A shared rung is skipped, never refused, when its key is missing or dead or the agent's API-key proxy form does not cover the launch's transports.
- A launch that names nobody is refused before it starts. A project-level run (detect, project describe) uses the credential of the person who asked for it.

**Runs act as the story owner.** Users register their own agent credentials, stored sealed in `agent_credentials` on the system database (`server/internal/agentcred`), and `credinject` injects them into agent subprocesses through the `agents.CredentialInjector` hook. Credential health lives on the row: the run classifier's auth family marks dead credentials, so the next dispatch fails fast pointing at re-registration. File-kind credentials materialize into refcounted per-user homes; plaintext exists only while runs hold a reference.

**Run homes.** Every supported agent is profiled (`agents.<name>.run_home` in `defaults.yaml`): each run starts from its own home under the one agent-homes store the server shares with its local runner, seeded with a `.gitconfig` holding only the project's git identity, and removed when the run ends and at server start. Nothing in the server user's home reaches the run: no agent config, plugins, skills or MCP servers, no `~/.gitconfig`, no `gh` login. A profiled run never uses the host's own agent login. The session files an agent needs to resume are kept in the owner's home across runs, and removed after `retention.agent_session_days` when that is set. No launch is refused over the repository's own agent settings: they apply as the agent itself decides.

**Personal API keys reach runs directly.** A selected Claude or Codex personal API key with `base_url` travels with that endpoint to local and remote launches in both modes; no forwarder opens. Claude retains `ANTHROPIC_API_KEY` (the forwarder's `ANTHROPIC_AUTH_TOKEN` is a different delivery). Codex retains `CODEX_API_KEY` and its existing owner/session home handling. The endpoint uses the shared URL normalization and declared `BasePath`: `/anthropic` reaches `/anthropic/v1/messages`, and either `/openai` or `/openai/v1` reaches `/openai/v1/responses`, preserving escaped prefixes. Declared API-key launch arguments pin the provider, API-key login and endpoint above Codex configuration. Registered launch environment and isolated homes prevent inherited credentials, endpoints and existing sign-ins from overriding the selection. A personal key without `base_url` keeps native launch behavior. Each launch reads one registration, so replacement or removal affects subsequent launches without mixing a previous key with a new endpoint.

A configured personal endpoint must support the proxy form's declared transports, even though delivery is direct: those declarations identify where its launch controls can enforce the selection. Codex custom endpoints currently support subprocess launches; app-server chat is refused with an actionable Diagnostic before the server releases the key to a runner, and local resolution applies the same check. This refusal preserves the selected owner credential instead of falling through to a shared key. Custom endpoints use the shared HTTP/HTTPS admission rules: choosing cleartext HTTP exposes the personal API key on the network to that gateway.

**Shared keys reach runs only by proxy.** A run on a shared key gets a loopback forwarder address and a placeholder key; every other declared credential variable is cleared and no owner credential file is materialized. Each request through the forwarder reads the shared key on the server and sends it upstream in the agent's declared API-key header form. The forwarder pins the rung its launch selected, and the server authorizes each request against that rung. An agent with no API-key proxy form, or a launch path its proxy cannot hold to the shared key, is never selected on a shared rung. Credential provenance records the project or the server; work ownership, cost, usage and lineage still identify the work owner.

**Sign-ins the server keeps.** A push sign-in is an agent's own login file registered as its subscription. Only the server refreshes it: at a launch, under one lock per owner and agent, on a temporary copy, re-sealing the result before it is used. The launch gets an access-only projection, never the refresh token, and nothing is written back. The housekeeping sweep keeps every stored push sign-in renewed whatever its mode (WF.md, the scheduled housekeeping sign-in refresh). A sign-in set to `proxy` reaches its runs through the same forwarder, so the runner holds no secret at all. A refresh is a sign-in-again refusal (`agent.needs_login`) only when the agent's own protocol refuses it or it leaves no usable sign-in; every other outcome is a retryable fault of the server or the provider. A refused server-kept sign-in stands as one critical `agent_sign_in` alert to its owner until a new sign-in, a successful renewal or removal; the refusal and its alert intent commit together, so a repeat refusal or a restart never raises it twice.

**Claude OAuth proxy gateways.** `hashd agents login claude --proxy --base-url <url>`
validates the actual subscription config (`delivery=proxy`) before starting
OAuth, then submits it through the existing credential PUT, which independently
validates both config and login file. Only a declared proxy subscription accepts
`base_url`; other subscription registrations refuse it. Registration replaces
the complete config, so omitting the endpoint clears it. Renewal and mode
mutations preserve it, but push, manual and auto never use it for inference.
The existing mode mutation deliberately retains config without reapplying
registration's delivery restriction.

`LocalStore.ProxyAccess` returns the access-only credential selected by
`PushAccess`, after its proxy-mode recheck. Each request uses that credential's
secret and config together; no launch-time endpoint is cached. An optional
endpoint goes through `agents.ParseProxyUpstream`, sharing shared-key path
handling without changing provider-specific shared-key authentication.
Escaped prefixes survive, trailing slashes are trimmed and the declared base
path is joined once: `/anthropic/` with `/v1/messages` reaches
`/anthropic/v1/messages`. OAuth headers, allowed paths, the credential ladder,
scope isolation and registered-environment withholding stay in force. Local
and remote launches in both deployment modes receive only the forwarder and
placeholder, with no gateway details in launch environments.

The gateway receives the OAuth access token for inference. Authorization and
renewal stay with the provider; the refresh credential remains on the server
after registration. HTTP exposes the access token and traffic in cleartext.
Endpoint detection and cost capture still classify the forwarder's effective
launch endpoint: model, usage and owner remain, native reported prices are
excluded with `custom_endpoint_provider_unresolved`, and an applicable rack-rate
proxy rule yields an estimate. Native and Bedrock accounting are unchanged.

**The pre-dispatch check.** Before dispatch the server answers the same ladder for a runner without contacting it (`credinject.Service.RunnerSignIn`): the owner rung is answered from the runner's stored login observation (`runners.login_observations`) instead of a probe. A recorded sign-out continues down the ladder exactly as a launch would and refuses only when nothing answers; with no record the verdict is undetermined and the runner's own preflight decides. `hashd run`, `hashd story edit` and `hashd story answer` ask it before anything is claimed or dispatched, and a refusal is a 409 carrying preflight's credential Diagnostic and the step that moves the story to another runner. `hashd status` reports the same verdict as warnings, from stored records only, and never refuses.

**Login observations.** A runner's login entry is written from every runner answer the server sees for it, and from the reading the runner delivers on the check-in that follows a sign-in or sign-out attempt, in the check-in's transaction. Every entry is dated by the runner's `observed_at`, and an older observation never replaces a newer one. A run's preflight refusal of the owner's own sign-in on a runner is recorded the same way, so the next dispatch for that owner and agent there is refused before it starts.

**Interactive sign-in on a runner** is an operator-approved exception to the Temporal rule: it cannot resume, so durability buys nothing. The attempt ends with its connection or a fixed deadline; a new press supersedes it. Partial login files stay in a temporary home and only a confirmed login is promoted. Only the caller can start or see their own sign-in challenge; administrator visibility grants no sign-in authority for another owner, and a provider account name is sent only to the login's own owner.

**Expiry.** A stored credential with a known expiry is assessed by one rule (`credinject.AssessExpiry`): in date until 90% of the interval from the registration's storage to its expiry has elapsed, close to expiry for the final 10%, expired after. Forge tokens and connector accounts use it; agent logins the server renews are skipped. Housekeeping raises one standing `credential_expiry` notice per registration and crossing (`server/internal/api/credential_expiry.go`). The crossing is recorded on the registration's own row in the alert's transaction, so a notice is raised once per crossing across sweeps and restarts whatever happens to the alert row. Every write that ends a registration retires its notice in its own transaction. Expiry notices write no `events` row (operator ruling, 2026-12-22): the alert row and the crossing receipt are the whole record.

**Preflight** asks the launch policy (`agents.CredentialCheck`), not the agent's own status command, which reads the host login. An agent with no reliable auth-status verb omits `verify_auth` rather than have hashd inspect private credential files.

**MCP servers.** hashd injects its own MCP servers and, when `mcp.project_servers` is on, the servers the repository's root `.mcp.json` defines at the story's pinned base commit; a refused read refuses the launch with no fallback to the working tree. Each attempt's transcript meta records what hashd delivered (`mcp_delivery`: names, origin, transport and env variable names, never values) and, separately, what the agent reported loading (`agent_profile`).

**Agent binaries.** hashd installs or updates an agent binary only on request (`hashd runner tool install|update`), as the runner's user without sudo, and never pins a version; otherwise it detects, reports and refuses with the install hint.

### Stage-agent resolution

`agents.EffectiveStageAgents` is the one stage-agent resolver. The runner's command build, credential injection, the run preflight, doctor's dependency probe and `GET /projects/{name}/stage-agents` all take their agent from its ladder, which reads the system and project layers on every call, so a stage or role write applies at the next stage launch without a restart. Six rungs are walked for the stage (its base stage for a resume stage) and its role, first match wins:

1. project `stage_agents.<stage>`
2. project `stage_agents.<role>`
3. system `stage_agents.<stage>`
4. system `stage_agents.<role>`
5. project `stage_agents.reviewer`, for `adjudicate` and `scope_adjudicate` only
6. system `stage_agents.reviewer`, for `adjudicate` and `scope_adjudicate` only

and the stage's `default_agent` after them. A matched entry naming an agent that is not in the registry, or that has no template for the stage's shape, keeps the stage on that entry: launch refuses it with a prelaunch Diagnostic (`stage.agent_undeclared`, `stage.shape`), and no other agent runs in its place.

The same resolution carries the stage's model and effort, from `stage_models` and `stage_effort` on the same rungs, bounded to the rungs at or above the one that chose the agent. So a stage pinned by its own entry ignores its role's entry, and an agent chosen by a project entry ignores system entries. A `stage_models` entry records the agent it was set for and applies only to that agent. `stages.<stage>.model` names a model for the stage's default agent only and never follows the stage to another agent. What the command launched with is what attribution, cost capture and credential injection see.

Every configurable stage is in exactly one of four roles (`roleStageMap`, `server/internal/agents/registry.go`): `planner`, `coder`, `reviewer` and `reviewer_adjudicator`. A role write stores the single `stage_agents.<role>` entry in its layer and touches no per-stage entry. Resetting a role agent also removes that layer's `stage_agents` entries for its stages; model and effort resets remove only their own entry.

Every stage or role write, at either scope, passes one validator inside the scope's config update, before anything is stored (`validateStageAgentWrite`; `validateStageValueWrite` for a model or effort). It resolves through the same ladder on the layers as the write leaves them, so the validator and the runner give one answer. It refuses an unknown stage, role or agent, an agent that is not active unless forced, an agent missing the shape of a stage the key covers, and a model or effort the launched command has no slot for. Model names are never checked against a provider.

### MCP tool declarations

A tool hashd gives its agents as an MCP server is declared once, as a `config.MCPTool` (`server/internal/config/mcp_tools.go`): its server name, the project setting that turns it on or off, the agent hooks that belong to it, the prompt templates that describe it, and a prompt variable. The declaration has three readers, and none of them decides on its own what goes with a tool:

- **The launcher** builds the tool's server definition with its declared hooks on it, so a server that is left out takes its hooks with it.
- **The prompt renderer** is handed the project's `mcp` settings by its caller and renders an off tool's sections as nothing. It reads no configuration itself.
- **The server** answers for the setting where a runner cannot read it.

The code graph (`config.CodeGraphTool`, setting `mcp.code_graph`, on by default) is the one tool declared. With it off, a launch has no `code` server and no grep redirect hook, a workstream's checkout is not indexed, and the code query routes refuse (409, `code.code_graph.off`). Each reader takes the setting as it stands when a stage starts; nothing is migrated when it changes. Injection of repository-declared MCP servers is controlled separately by `mcp.project_servers`. See docs/AGENT_MANAGEMENT.md.

AI stages read the project's configured trackers through the read-only connector tools on `hashd-tools`, which the launcher gives every stage that names a project. Those tools run on the server with the work owner's account; the agent's environment holds no connector or credential. A read-only run sees and calls only the tools declared read-only (docs/CONNECTORS.md, section 3).

### Agent error classification

The agent launcher (`agents.RunStageWithOptions`) classifies final agent output as `success`, `interrupted`, `api_rejection`, `context_exhausted`, `session_not_found`, the agent-auth family (not retried, resumable after re-auth), `usage_limit` (not retried), `transient` or `upstream_overloaded`. Two more are decided from evidence other than the output: `prelaunch_refused` (the runner refused the launch on configuration, so no agent ran) and `delivered_read_refused` (the harness's own permission layer refused to read an input the launch delivered, read from the harness's error records). Neither is ever retried, and each carries its Diagnostic whole to every consumer; a consumer asks the result for a read refusal before reading the output and before any fallback.

- **The classifier reads only the agent's own text.** Each agent declares the paths inside its JSON stdout events that carry tool traffic (`tool_output_fields`), which are dropped before classification and the retry decision, so a file the agent read, a command it ran or a test it wrote that quotes an error never decides the failure.
- **Structured error events decide before any prose pattern.** A provider error envelope routes by its status; prose patterns apply only to a stream that states no error event.
- **Only the transient and upstream family is retried.** The response envelope carries `classification` and `classification_message`; Python callers consume those fields and do not classify or retry themselves.
- **Provider context-rejection forms** belong in the shared classifier for every agent, not in one agent's branch.

#### Failure catalogue

`server/internal/failure` is the closed table of failure kinds. Each row is a stable code string, a class (`transient`: hashd retries it; `waiting`: it clears after an interval hashd does not retry within; `terminal`: it needs a human), a cause (one sentence naming what the received error establishes) and a policy naming the existing retry path. A policy names the path only; its counts and waits stay in the function it names. A row is `transient` exactly when it has a retry policy.

- `failure.Code` has an unexported field, so the table's rows are the only non-zero codes. Class, cause and policy are looked up from the code and never stored or passed in. Adding a kind means adding one row.
- A kind is classified only from the received error: its output, its HTTP status, the bound that fired. No cause speculates about the host, the network or remote load.
- On the wire a Diagnostic carries `failure_code` and `retry_after`. The originator classifies: `diagnostic.New` takes the code of the innermost coded Diagnostic in its cause chain, whatever a wrapper set. `failure_code` is not `kind` (the standing-record family) nor `failure_kind` (the agent classifier's own string); one record can carry all three. Python clients carry `failure_code` opaquely and hold no copy of the catalogue.
- Stage isolation has no failure code: when the ops-dir fence cannot be had, the stage runs unfenced and hashd says so (docs/AGENT_MANAGEMENT.md, **Ops-dir isolation**).

Known gap: for an agent other than claude or codex, overload text classifies `upstream_overloaded` but the ladder's retry check does not name it, so the attempt stops while its code reads `transient`. Classification and retry do not read the catalogue.

**Retry intents on the run row.** A failed run can record an intent to run again when something outside it changes. The intent is written in the outcome encoder's own transaction, so the failure and the intent roll back together, and each firing goes through one path (`RetryUsageLimit`): lifecycle lock, a check that the failed run is still current, a CAS from `scheduled` to `fired`, the dispatch, then a receipt.

| Trigger | Written for | Fired by |
|---|---|---|
| `sign_in` | a run that failed with `forge.needs_sign_in` | the owner's credential for that key becoming usable, from stored state only: the credential core's change hook, a stored forge token, or housekeeping |
| `available` | a runner stage that ended on the server's own 503 (`server.unavailable`) | each housekeeping sweep; the dispatched run is the check |

- A triggered intent is not fired while the failed run's own workflow is open, and it takes execution admission before its CAS, so a restart hold or a pause refuses before the attempt is spent and leaves it scheduled.
- hashd never retries a PR push, a merge or a PR create by itself (operator ruling, 2026-10-24): a failure publishing to the open PR writes no intent, and its record names the command to re-run.
- An operator action, a newer run or a closed workstream supersedes an intent. A logout or a user removal retires the owner's `sign_in` intents after its own commit; a retired intent is never dispatched or revived. The dispatch reads the owner's state at the moment of dispatch under `userRemovalMu`, so a logout never commits between the credential check and the CAS.

mergeflow maps its own outcomes onto `push.*` and `forge_write.*` rows; nothing that classifies or retries a push or a forge write reads them yet. The review judge's verdicts that name the wrong level of the authority hierarchy (`adjudicate.plan_defect`, `adjudicate.ac_conflict`, `adjudicate.ruling_defect`, `adjudicate.ruling_conflict`) are `terminal`: each needs a human's change to the level it names.

## Sign-in credentials

`server/internal/ssocred` is the provider-neutral sign-in credential core; Microsoft Entra ID is its only provider. Setting up a customer's own Entra app is in [INSTALL.md](INSTALL.md), and the permissions each Azure DevOps endpoint needs are in [the scope audit](AZURE_DEVOPS_SCOPES.md).

### App registration

Two system-only settings name the Entra app registration hashd signs people in through: `sso.entra.client_id` (a GUID, or the shipped placeholder) and `sso.entra.tenant` (a tenant ID, a domain name, or `organizations`; `common` and `consumers` are refused, because hashd does not sign in personal Microsoft accounts). `ssocred` owns the one grammar for both values; the settings write and the reader call the same functions. `ssocred.LoadRegistration` resolves them from the system config, never the project-merged config: the registration is the server's, shared by every owner and project. hashd never sends the placeholder to Entra: while it is in effect, and for a malformed value, the reader refuses with a Diagnostic naming the key. Who may write them is who may write any system configuration (`serverAdministrator`).

### Entra provider

The core reaches the identity provider through an unexported `provider` interface: silent token acquisition for (cache, account, tenant, resource), account enumeration and removal, and redemption of a completed interactive sign-in. Its one implementation wraps MSAL Go's public client; no exported identifier of `ssocred` names an MSAL type, and forge code never calls MSAL.

- **Callers name a `Resource`, never a scope.** Every acquisition for a resource requests exactly that resource's permissions: Code write for repositories (`ResourceAzureDevOps`), and Work write plus Code read for Boards (`ResourceAzureBoards`). There is no broad `user_impersonation` or `.default` request. A partial grant is refused, and an unknown resource is refused before MSAL is touched.
- **A client is built per operation** from the registration's authority, over a cache accessor bound to the owner's stored bytes; whatever MSAL exports is what the core persists. The provider refuses to build one from an unusable registration, so no request leaves the server.
- **A sign-in's code is redeemed in the organisation's own tenant**, whatever the tenant setting. An ID token naming any other tenant is refused and nothing is stored. Under a domain setting the provider resolves the domain to its tenant ID through Entra's own discovery; a failed lookup never admits a tenant.
- **`classifyEntra` is the one classification.** A decoded OAuth error (other than 429 or 5xx), a cache with nothing usable, undecodable cache bytes and partial grants are a `*Refusal` carrying a `Reason` and Entra's own error fields. Network errors, 429, 5xx and unreadable failures are infrastructure errors the activity retry policy retries. Neither keeps MSAL's HTTP call, whose request carries the refresh token or authorization code, nor any response body.
- **Every refusal explains itself.** Each refusal Diagnostic carries one sentence saying what is missing and who can fix it: the person signing in, an Entra administrator of their tenant, or the hashd server administrator. The credential reads serve the same sentence as `refusal_explanation`, so no client composes its own line.

Boards can select the owner's renewable Entra binding for its organisation, beside PAT and pasted-token methods. It acquires the current token through `ssocred.Core.Token` on every invocation under the core's owner lock, independently of housekeeping refresh. A removed or refused selected binding stops delivery before any fallback account. Credentials are handed only to the connector subprocess environment, stay out of Temporal inputs and results, and are redacted from connector output.

`server/internal/ssocred/entrafake` is a fake Entra for tests: a TLS server answering the tenant metadata, token and device-code endpoints with scripted answers and a request log. `ssocred.WithEntra(host, client)` passed to `NewCore` points the provider at it.

### Credential core

`ssocred.Core` is built once per process, from the system database, the shared cipher and the registration. An owner is a user id, or nil for the unowned owner; a credential key is an opaque string. It accepts a completed sign-in into the owner's cache and binds the key (`Accept`), binds a key to an account the owner already holds (`Bind`), removes a binding (`ClearKey`), reports each key redacted (`State`), returns an access token for a key (`Token`, see **Tokens**), runs sign-in attempts, and revokes an owner (`Revoke`).

**Records** (system database, beside `forge_tokens`):

- `sso_token_caches`: one MSAL token cache per (owner, provider), holding every account the owner signed in with across tenants. It is sealed under an AAD naming the owner and provider, so a cache copied to another owner's row fails to open. The row records the client id the cache was built with.
- `sso_credential_bindings`: one binding per (owner, credential key), naming the account and tenant the key uses. It holds no token.
- `sso_accounts`: one state per account, `usable` or `needs_sign_in`, with a `Reason` callers branch on.
- `sso_sign_ins`: one sign-in attempt per (owner, credential key), the current or latest. It never holds a token, code, PKCE verifier, state value or cache bytes.

An account is in the cache only while a binding uses it; replacing or removing a binding prunes it in the same transaction.

**Concurrency.** Each owner's writes take an in-process per-owner lock, and every cache write is a compare-and-swap on the row's id and version, so no write stores an older cache over a newer one or drops another key's entries. A lost compare-and-swap fails the operation. A redemption runs under the owner's lock, so it cannot race a renewal of the same cache. Nothing in the core logs, and neither its state nor its Diagnostics carry token material.

**The registration is re-checked.** `Accept` and `Bind` refuse while the registration is unusable, before anything is written or sent, and `Accept` resolves it again inside its write transaction and stores nothing when it changed during the sign-in. Both refuse a personal Microsoft account and a tenant the setting does not admit. `ClearKey` sends nothing to the provider and does not read the registration, so an owner can always remove a credential.

**Sign-in attempts.** A key holds at most one attempt: beginning one replaces the current one and ends the replaced attempt's work. Every later write is conditional on the attempt ID and on the attempt being in flight, so a replaced attempt's late write changes nothing and an outcome is final.

- **Secrets stay in server memory.** A browser sign-in's PKCE verifier and state are generated and held on the attempt, the redirect must be loopback, and the state is compared in constant time and spent once. A device-code sign-in's device code is held the same way. The verifier, state, code and device code never reach a record, a workflow input or a response.
- **The organisation's tenant is learned before anything reaches Entra**, from an unauthenticated read of the Azure DevOps organisation, and checked against the tenant setting. An unreadable answer is an infrastructure error, never read as "no tenant".
- **Held accounts are tried first.** Before either interactive flow, the owner's usable accounts in that tenant get a silent acquisition, most recent first; the first that serves is bound in one transaction. An account recorded `needs_sign_in` is not tried, and a transient failure stops rather than falling through to an interactive sign-in. The owner's lock is held per account, never across the run.
- **The steps run as Temporal work** (`server/internal/temporal/workflows/forge_sign_in.go`). Inputs, outputs and history carry the owner, key, attempt id and phase names, never a secret: each step names its attempt and the server reads the rest from the pending attempt. Only the tenant lookup retries; every other step is single-shot. Open sign-in executions are on the restart inventory, so a restart waits for them, and a restart that ends an attempt records it failed, telling its person to sign in again.
- **Three routes drive a sign-in** (`server/internal/api/forge_sign_ins.go`): begin, status and complete. Each answers synchronously and calls no external service; the caller follows the dispatched work with the status read. A host that is not Azure DevOps is refused before the registration is read, so it keeps the static-token login. Both POSTs take execution admission before their first write, so a restart hold refuses with the attempt unchanged. Records and pending attempts are keyed by owner, so a caller reads and completes only its own.

**Revocation is local.** `Revoke` deletes the owner's sealed cache, bindings, account records and attempt records on the caller's transaction, so it can join another write such as a user's removal. No request reaches the provider: the grants are forgotten, not revoked at Entra. In-memory state is dropped only after a successful commit. An operation that read the owner's cache before the commit loses its compare-and-swap and stores nothing.

**An unreadable cache** (it fails to open) is recorded on every account of its owner as `needs_sign_in` with `state_unreadable`; an accepted sign-in replaces it with a fresh cache.

#### One credential per key

An owner and credential key hold one credential: a static token in `forge_tokens` or an Entra binding, never both. Storing a static token replaces the key's binding, and a sign-in replaces a static token, each in one transaction. `DELETE /forge-tokens/{host}` removes whichever kind the key holds. None of this contacts the provider or reads the registration, so it works under the placeholder and with an unreadable cache.

`GET /forge-tokens` returns one redacted entry per key with its `source` (`static` or `entra`). A refused static token or a `needs_sign_in` account carries `sign_in_command`, so every surface offers the same recovery. `GET /projects/{name}/forge-credentials` is the same owner's state for each credential key the project's repositories use, the key derived from each repo's origin remote by the derivation forge operations use; a repo whose key cannot be derived is listed apart and does not fail the read. Neither read serves a token, writes anything, emits an event or contacts an external service: both take their Entra states from a projection that runs the core's own reconciliation in a transaction it always rolls back.

### Tokens

`Token(owner, key, resource)` has four results: an access token, which reaches only the in-process caller; `*NoBinding` (the key is bound to no account; nothing is contacted); `*Refusal` (the account needs a sign-in, with its `Reason` and the provider's code); and `*InfrastructureError` (anything else, with stored state untouched). Every error is or wraps a Diagnostic.

- **MSAL's own timing.** A valid cached access token is served with no request; otherwise MSAL redeems the refresh token. hashd sets no renewal margin, timer or retry. A changed cache and the account's `last_renewal_at` are written in one compare-and-swap transaction.
- **One renewal per owner.** `Token` runs under the owner's lock, so concurrent requests for one owner share one renewal; owners never wait on each other.
- **A refusal is recorded.** A `*Refusal` is recorded as needs-sign-in on the account, so every key bound to it refuses from then on without contacting the provider, until an accepted sign-in clears it. A renewal never clears it. Network failures, 429 and 5xx leave every stored row as it was.

The reasons (`Reason`): `grant_invalid`, `interaction_required`, `consent_required`, `scope_invalid`, `consent_or_configuration_required`, `no_cache_entry`, `refused`, `state_unreadable`, `client_id_changed` and `tenant_not_allowed`. The first seven are Entra's answers as `classifyEntra` reads them; the last three are the core's own checks.

**Client id change.** When the cache row's client id differs from the one in effect, the cache is never handed to MSAL and its accounts record `client_id_changed`. Every system config write that can change `sso.entra.client_id` records it on every owner in the same request: before publishing the file, so a failure to record refuses the write, and again after, for a sign-in that committed under the old value in between. `Accept` re-reads the registration inside its transaction, and the system database's one connection serializes that transaction with the record, so either `Accept` sees the new value and refuses or it commits first and the record covers its account.

**Tenant change.** A binding stays allowed when the tenant setting is `organizations`, equals its tenant ID, or equals the setting it was bound under; otherwise its account records `tenant_not_allowed`. The cache is never redirected to the new tenant.

### Company sign-in to hashd

A team server can let people sign in to hashd itself with their company account. Entra reuses the app registration above; Google Workspace uses its independent Web and desktop registrations. Both use the credential core and the same pending-login lifecycle, with no second token store. The routes are in `server/internal/api/login_sso.go`, the authorization and admission boundary in `server/internal/ssocred/login.go` and `login_google.go`. Turning it on, the settings and the Entra redirect URI are in [INSTALL.md](INSTALL.md).

`GET /auth/methods` reports `providers`, the ready, enabled browser providers,
and derives `sso_available` and `password` from that same list.
`sso.login.enabled` retains its Entra meaning; `sso.google.enabled` independently
enables Google and defaults to false. Preparing registrations does not enable
Google. Existing Entra installations need no reconfiguration. `POST /auth/sso/begin` accepts an optional `provider` alongside
`redirect_uri` and `client_challenge`. Omission selects the sole available
provider; with both ready, omission is ambiguous and requires a selection.
Unknown or unavailable selections are refused with an actionable
Diagnostic; there is no provider fallback. Device authorization remains
explicitly Entra-only.

The selected provider stays in the single-use pending state with its original
registration, redirect, nonce, PKCE verifier and client proof. Completion
consumes the state before rechecking the selected provider's availability and
registration, so disabling sign-in or changing its registration refuses the
completion and restoring configuration cannot revive it. The administrator's
trial sign-in checks readiness without requiring sign-in to be enabled.

**One readiness rule.** `Server.ssoLoginReady` says whether company sign-in can work: team mode, the credential store, the requested provider's usable registration, and `web.public_url`. Entra requires one directory; Google requires the independent Workspace prerequisites below. Each provider is checked on enablement and discovery, so Google works without Entra and either ready provider remains available when the other is unavailable. It is offered only while it is on and ready, every `/auth/sso/*` route refuses naming what is missing, and turning it on is refused with the same Diagnostic while it cannot work. Under `sso.login.password: owner_only`, non-owner password login and invitation redemption are refused while either provider is available; owner recovery and signed-in device pairing remain available.

**Who a sign-in is.** For Entra, only a member of the configured tenant is admitted; guests, accounts of other tenants and personal accounts are refused. A first Entra sign-in is matched to a user by its UPN against the user's email, ignoring case, and only to a user bound to no other account. The Entra `email` claim is never used: Entra neither verifies it nor stops a user from changing it, so matching on it would let one person sign in as another. A first Google claim requires signed verified email matching exactly one eligible existing user, ignoring case; after the stable binding lookup, email verification is no longer a claim requirement. Users are never created at sign-in: an admin invites the email first, and a pending invited user becomes active on their first company sign-in. The match binds the user to the account (`sso_login_bindings`, one binding per user, one user per account), and every later sign-in is matched by authenticated provider and stable account ID alone, never by name. The owner lock and write transaction recheck the first-claim match and current user eligibility before activation. Both binding uniqueness constraints remain enforced; an existing binding can only be refreshed or restored by the same provider and account. A competing identity is refused without changing the winning binding, credentials or bearer tokens, including when the binding is revoked.

**Independent Workspace preparation.** Team administrators configure separate
Web and desktop loopback OAuth registrations, accepted hosted domains, one
Workspace customer ID, a delegated service account and an impersonated
administrator under `sso.google`. The grammar and resolver live in
`ssocred/registration_google.go`; both configuration writes and readiness use
the same validation. Client secrets and service account JSON are sealed with
the existing server credential-store cipher, using the setting key as their
context. Replacement touches only that setting, with no account, binding or
token-cache writes and no Entra client-ID invalidation. The shared
`sso.login.password` policy is unchanged.

`Core.CheckLogin` and `Server.ssoLoginReady` assess the requested provider's
local prerequisites independently. `GET /config/show` for `sso.google` or
`sso.entra` includes a structured `setup_error` when setup is incomplete;
the administrator settings page renders it beside that provider. Workspace
readiness checks both registrations and redirects, sealed credentials,
hosted domains, customer identity and impersonated administrator. It does not
contact Google or prove delegated directory access. The exact Web redirect
must match `web.public_url` plus `/ui/login/sso/google/callback`.

Google browser authorization and admission use the existing provider-selection
routes and Google Web callback. Workspace configuration cannot disable a ready
Entra registration, and Google can be enabled with Entra disabled or unconfigured.
Direct secret reads refuse; section reads omit the secret
fields from every layer, and aggregate configuration reads omit them even for
administrators. The Google section is administrator-only. Web secret inputs
are replacement-only and remain empty after refusals; Diagnostics never echo
submitted Google credentials. Solo servers refuse Workspace setup. Operator
instructions, including domain-wide delegation, are in [INSTALL.md](INSTALL.md).

**The flows.**

- **Web browser.** The server issues the selected provider's authorization address (authorization code with PKCE, a state and a nonce) and holds the state in memory: bounded, single-use and expiring. hashd-web binds the state to the browser with a cookie and refuses a state the browser did not begin. The completion redeems the code, checks the nonce, the tenant and the account, and mints a bearer token as a password login does.
- **CLI browser.** `hashd login --sso` listens on a loopback port and sends, with the begin, the S256 challenge of a secret it keeps in memory. A state begun with a challenge completes only with that secret, and any other completion spends the state. Why: the completion is public, and the code and state travel in a localhost address another process or the browser's history can see; without the client's secret they would be enough for anyone to get that person's token. The CLI never asks for that address to be pasted back.
- **Device code.** A device code is phishable: anyone who is sent one and enters it signs its sender in as themselves. So it is off by default behind `sso.login.device_code`.

**Google admission.** `Core.BeginLogin` uses the Google Web client only when
the redirect equals both its configured redirect and `web.public_url` plus
`GoogleCallbackPath`. A client proof selects the desktop registration and
requires a validated dynamic loopback redirect. The pending state retains
the original registration, redirect, provider, nonce and PKCE verifier.
Completion consumes the state, checks readiness and client proof, and refuses
a changed registration or Web public URL before exchanging the code. It sends
the original redirect and PKCE verifier to Google's token endpoint.

The Google ID token must have a valid RS256 signature from Google's fixed
signing-certificate endpoint, an accepted Google issuer, the selected client
audience, an unexpired expiry, the original nonce and a nonempty stable `sub`.
Its signed `hd` must be explicitly configured. Signed email-verification
evidence is required for the first claim, not for returning stable bindings. Personal accounts and other hosted domains are refused.
Before returning an account, the core performs the same live delegated
Directory verification used for continued access, looking up that exact `sub`
and requiring the configured customer and explicit active status. A valid ID
token alone never proves membership. Failure or inconclusive evidence returns
no account. The result includes provider, stable subject, verified customer,
email and email-verification evidence for the claim boundary, with no per-user
Google token cache.
Initial sign-in errors omit raw provider responses and administrator remedies;
administrator settings and continued-access Diagnostics retain setup guidance.

The redemption is a synchronous call inside the request, before its one database write: a sign-in nobody waits for is simply begun again, so nothing in it needs to survive a disconnect.

**Identity cache.** The sign-in's MSAL cache is sealed and stored in `sso_token_caches` under its own provider name, apart from forge caches, so forge pruning never sees it. Entra retains the `entra_login` storage namespace. Activation, binding, bearer-token minting and required sealed-cache persistence share one transaction: a credential persistence failure rolls them all back, leaving the invitation available for another attempt. Authenticated providers requiring no per-user cache use the same claim transaction without writing a cache. Neither path changes forge or connector credentials.

**Deprovisioning.** The housekeeping sign-in refresh is the only clock: at each sweep, it verifies each active binding with that binding's provider. Entra renews the account with a claims challenge, so Entra itself answers; another provider never uses Entra's company cache. Both successful verification and revocation match the active binding's provider, stable account ID, user and version read before verification. A superseding sign-in makes the result stale: it changes no access and announces no revocation.

A confirmed directory loss ends access in one transaction: the binding is marked `revoked`, every bearer token and pending MCP authorization code of the user is deleted, setup keys and Slack links are cleared, browser connections are revoked, only the applicable per-user company cache is deleted, and `sso_login_revoked` is recorded in the system events store with the user, provider and reason. Shared directory credentials and forge caches stay. Any failed write rolls back all of these changes without publication or an administrator alert. After commit the event is published only to the system-alert recipients (administrators in team mode), pending pairing codes are discarded, browser sockets are disconnected and administrators are alerted with the actual provider and reason. A refusal that only asks for the person, and every infrastructure failure, end nothing.

A revoked binding then blocks every new bearer token for the user but the owner's, whichever path issues it: every token is an `auth_tokens` row, and `auth_tokens_sso_login_revoked_bi` refuses it. Existing owner recovery remains available. A password must not undo the directory's answer. The user row stays, so their work stays attributed, and a successful company sign-in with the same provider and stable account ID restores their binding and lifts the block. A person who only ever signs in with a password has no binding and is not checked against the directory.

Google membership uses the same `Core.VerifyLogin` entry point, binding store,
version-guarded verification/revocation writes and `signinrefresh` outcomes.
The reusable membership check resolves the independently sealed Google
registration, signs an RS256 service-account JWT bearer assertion with the
configured administrator as `sub`, and exchanges it at
`https://oauth2.googleapis.com/token`. Its only scope is
`https://www.googleapis.com/auth/admin.directory.user.readonly`. A Workspace
super administrator authorizes the service account's numeric client ID for
that exact scope in domain-wide delegation; the impersonated administrator
needs Users > Read privilege covering the bound users, not employee or
administrator refresh tokens. Enable Admin SDK API in the service account's
Cloud project. [INSTALL.md](INSTALL.md) describes setup and corrections.

The delegated token calls Directory `users.get` at
`https://admin.googleapis.com/admin/directory/v1/users/{stable-user-id}`.
Successful verification requires the returned ID to match, `customerId` to
match the configured and bound customer, and explicit false `suspended` and
`archived` values. Only that result advances `last_verified_at`. Confirmed
suspension, archive, Directory 404, or another returned customer yields the
separate `google_directory_loss` refusal: Entra's grant/consent classification
must never classify a Google OAuth error as employee loss. A configured
customer change, mismatched returned ID, missing evidence, malformed response,
401/403, OAuth `invalid_grant` or interaction requirement, and outages preserve
access and verification time. Token HTTP 429/5xx and transport failures remain
infrastructure outcomes with retry/connectivity guidance. Recognized OAuth
codes select safe, specific guidance: `unauthorized_client` calls for delegation
authorization, `invalid_grant` for correcting the service account assertion,
and `interaction_required` wraps the existing non-revoking interaction refusal.
That administrator-action refusal also goes through the existing durable
refresh-health reporting and administrator alerts, retaining its Diagnostic
without changing its refusal classification or revoking employee access.
Raw OAuth errors, descriptions and response bodies never enter Diagnostics.
Each binding reports its own provider Diagnostic
and the sweep continues. Diagnostics instruct administrators to repair
scope authorization, key/impersonation/clock, API enablement, user-read
privileges or connectivity, without including token bodies or credential errors.

Confirmed Google loss uses the existing transactional access revocation and
post-commit notifications. Administrator alerts identify Google Workspace and
its directory evidence. Only an Entra binding deletes the Entra login cache;
unrelated Entra, forge and connector credentials stay intact. Initial Google
admission reuses this membership check and changes no housekeeping schedule.

**Azure DevOps from company sign-in.** With `sso.login.azure_devops` on, a person's Azure DevOps credentials come from their company sign-in (`server/internal/api/company_credential.go`, `server/internal/ssocred/company.go`).

- *Made by the first operation that needs one, never by a read.* `makeCompanyCredential` runs where an operation resolves a credential and finds none, for an organisation whose tenant is the company sign-in's own. Reads ask `companyCredentialExpected`, which contacts nothing, so an organisation nobody has used yet is taken to be the company's until an operation finds otherwise.
- *An ordinary Entra binding with a source.* The Azure DevOps tokens, for Repos and for Boards, are acquired silently on a copy of the identity cache and stored in the person's forge cache, so the two caches stay apart and a refusal never touches the identity. `sso_credential_bindings.source` is `company_sign_in`. It renews in the forge sign-in refresh. A credential the person stores for the key replaces it; it never replaces one.
- *Boards.* A person who stored no Boards account for the destination is treated as having chosen the forge login there, while their company sign-in, or their own Entra binding in the same tenant, serves it.
- *Refusals.* The credential and the readiness check both need Repos and Boards, because one account serves them and its refusal stops both. Entra's refusal of either is recorded as the key's `needs_sign_in` state. Missing consent also raises one administrators' alert for the tenant, and the next sign-in, readiness check or sweep that succeeds restores the credentials. The readiness check runs only for the user a request names, never for the owner a request without one falls back to elsewhere.
- *Ending.* The transaction that ends a company sign-in (Deprovisioning, above) deletes every credential made from it and leaves the person's own. Turning the setting off keeps what was made; `DELETE /admin/company-credentials` removes it all, and is refused while the setting is on because the next operation would make it again. The write that stores a new one reads the setting again, so one being made during the removal is either removed or never stored.

### Forge credentials

This section is core's choice of credential. What a backend does with the one it is given: [FORGES.md](FORGES.md), section 8.

**One resolver.** `resolveForgeAuth` (`server/internal/api/forge_credentials.go`) is the one place that chooses a forge credential.

- **A bound key's binding is its only credential.** For a forge type with an Entra resource, the resolver first asks the core whether the item's owner has bound the credential key. If so, no CLI login, stored token, other key, other owner or unowned credential stands in for it, in solo and team alike.
- **Otherwise a workstream acts as its story owner.** A workstream's forge operation uses the story owner's stored token alone, so it acts as the same person as the workstream's git operations. The host's forge CLI login is never consulted for it: that login is whoever last signed in on the host. A workstream with no owner is refused rather than reading the unowned namespace.
- **Project-level operations** that belong to no workstream (project clone, the project feedback route, set-remote during onboarding) keep the older precedence: the CLI login then the stored token in solo, the stored token alone in team.
- **The resolution carries no token.** Each forge API call asks the core for one at the time of the call, so a long operation never carries a token past its expiry.

A refusal reaches REST as the core's needs-sign-in Diagnostic, wrapped to name the owner and the sign-in command for the key, with failure code `forge.needs_sign_in` and account identifiers only, never a token. A run's activity carries it as a non-retryable error, and the run's `run_failed` keeps the data whole, so the standing error names the owner, key, account and reason.

Every AI stage reads the project's forge through hashd-server as the run's owner; no forge credential reaches the agent's environment.

**Git network operations** against origin take the owner's stored credential, through one choice the server's own invocations and the runner credentials route share (`GitCredentialForOwner`). The URL's own transport picks it:

| Destination | Credential |
|---|---|
| SSH remote | the owner's SSH key for the URL's key, with the host key pinned when it was stored; never an HTTPS token or sign-in |
| HTTPS remote | the owner's sign-in when the key is bound, whose refusal is the answer; otherwise the owner's stored token |
| local filesystem path | none; the only case with no credential |
| plain `http://`, `git://`, or a URL naming no credential key | refused before git runs |

Every network destination needs an acting person: a nil owner is refused before any credential store is read, and nothing falls back to the host's git configuration.

- **The credential authenticates only the URL it was chosen for.** Each invocation's credential is chosen in its own checkout from the URL git will reach (`gitnet.SelectCredential`), and the git child runs fixed to that URL, so a destination changed after the choice is never reached with the credential.
- **The credential reaches git only through the child environment:** never argv, repository config, the remote URL or a file. Inherited credential helpers, askpass programs, URL credentials and extra headers are neutralised.
- **An SSH key never touches disk.** It is served from memory by a throwaway agent that only lists and signs, for the one invocation, with no host ssh configuration read, strict host key checking and a known_hosts holding only the pinned key. The host's agent, `~/.ssh` and `gh` login are never used.
- **Credentialed URLs are refused up front** through one shared check (`gitnet.RefuseCredentialedURLs`) at every route that takes a remote URL or a config value, showing the URL with its userinfo stripped.
- **A credential failure never runs git** and is never reported as git output or as a fetch, push or rebase verdict. An infrastructure error is retried within the invocation; a refusal leaves as a non-retryable error whose details carry the sign-in Diagnostic, ahead of any verdict a stage would make of another error. Forge calls in the merge and PR flows follow the same rule. A credential failure in a step after a merge landed stops that step and records it; the merge stands.

**SSH host keys** are pinned at `hashd forge login ssh` (trust on first use, fingerprint shown to the person). The private key is sealed to the owner, the credential key, the SSH host and the pinned host key, so none of those can change in the row without the key failing to open.

**Runners** get the same credentials through one call, `POST /runner/assignments/{id}/credentials`: a `git` request for a URL, a `forge` request for the assignment's origin, and an `mcp` request that names nothing, because a name or URL a runner sends is never a grant. For `mcp` the server reads the assignment's pinned `.mcp.json` itself and answers the granted headers, which the runner holds only in that attempt's proxy memory. From there git and forge code run on the runner exactly as on the server.

**Local projects** (a repository with no `origin`) use that repository on the hashd server as the runner's origin, under a logical locator that is never a public hostname or a filesystem path. Each git invocation goes through a loopback-only forwarder that relays over the runner's existing pinned connection, so git never handles the server's TLS or the runner secret. The transport (`/runner/git/{project}/{repository}`) checks the exact assigned project, repository, owner, placement and execution; default and REQS branches accept fast-forwards only, and a dirty configured checkout refuses the push rather than being overwritten.

**REQS publishing.** A REQS write, sync or clean-up that reaches a network origin runs under the binding of the person it acts for: the story's owner, the requesting user, or each owner group in turn for a sweep. The REQS checkout is shared, and one push sends every local commit origin lacks, whoever made it: earlier unpublished commits go along under the pushing writer's binding and keep their own author. No writer's commit contains another person's change, and REQS publishing never waits on another person's sign-in: a commit kept unpublished by one owner's refused binding is published by the next writer whose binding is usable. On a credential push failure the commit stays and is reported unpublished with its SHAs read from git. A clean-up refuses while the REQS file has uncommitted changes, which belong to someone else.

**Secret scanning.** Every hashd push scans all outgoing commits before publication, and the merge gate uses the same scanner over every commit since the merge base; a scanner failure refuses the push. The complete scan report crosses the runner boundary as an artifact installed only with an accepted result, so findings are read without a checkout; missing or incomplete evidence is never an empty successful scan. A standing Diagnostic names each finding by file, line, rule and commit, never its snippet. Accepting a finding commits only `.gitleaksignore` (or one allowlist entry in `.gitleaks.toml` for a whole-repository accept) on the story's branch through the shared commit-intent protocol, and changes no old verdict: the next scan establishes it. The accepted value is written only into that file and never into events, Diagnostics, commit messages or logs.

**Set-remote during onboarding** keeps its https-only check, its private-host check and a proxy-aware network guard: the guarded git child runs with every proxy variable removed and only the guard's proxy configured, so no second, unguarded route reaches git, and no failure falls back to a direct connection.

## State Model

Entity transitions validate the FSM and compare-and-swap the stored state; a mismatched state rejects the write. The canonical user-facing state model lives in `WF.md`.

Workstream display state is a combination of `stage` (the macro lifecycle state, stored as `status`), `runtime_status` (derived from execution records and workflow and agent liveness probes) and `runner_stage` (the active substage inside a running stage). Derived display fields such as `runtime_status`, transitional status and current errors are computed server-side so CLI, TUI, bot and future clients do not drift.

**One function answers a story's status.** `deriveStoryStatus`, then the waits in `storyStatusWaits` (`server/internal/api/story_status.go`), answers `runtime_status`, `waiting_reason` and the capacity wait, and the dashboard, the detail, the list, the snapshot, the in-flight list and chat all serve that answer. Each wait is read off the record the wait already keeps: the runner's return, the merge's turn in the merge queue, a merge's wait for the forge, the runner slot queue, and a story held in planning. The same answer decides the short label every read serves, whether work executes (`show_activity`) and whether the next steps are withheld. An input that cannot be read fails the read with a 503 rather than reporting the work running; the dashboard reads such a row `unknown` with its diagnostic. Gates read the status without the display-only waits.

### AI resolve

AI resolve is a requested rewrite of the PR's branch, so a person's review does not refuse it, while a failed or incomplete PR read does; every automatic push site stays review-protected. Dispatch captures where the resolve came from (a merge-gate origin or an unfinished FIX publication), and that origin decides where it returns: `implementing` for a runner origin, otherwise `pr_open` or `ready_to_merge`.

- **Every leg verifies the resolved tree before it pushes or records success:** the build at the tip, then the merge gate's own command, with any standing required checks.
- **A failed verification repairs nothing itself.** It exits through one function (`parkVerification`): no code-editing agent, no commit, no reset. It stores the failure as the durable evidence row and records it as the workstream's current merge-gate failure. Recovery then runs as its own activity, once, after re-reading that record and admitting the worktree against it.
- **Recovery follows the merge gate's ladder:** a FIX already bound and undone is handed off to; a recovery question already pending for the same failure stands; otherwise the base comparison and the adjudicator decide between one automatic FIX (consuming the story's allowance and binding the command and ruling in the same write) and a park. A failure that also fails on the base parks with that Diagnostic and opens no question. Other undecided failures open the `merge_gate_recovery` clarification.
- **A continuation is held like any boundary.** Before each dispatch of the run that continues after a resolve, the resolve stops at a hold boundary, so a restart neither resolves nor rolls back again. A continuation that is not confirmed started is recorded as its own `resolve_continuation` operation result naming what completed and was kept.
- **A push failure after a completed resolve is a publication failure,** not a verification failure or a conflict. It is classified by the shared push classifier, records that the resolution completed and its commits are kept locally unpublished, and resets nothing. One retry of the same leased push is allowed per entry to `resolving`, and only after the verification is re-run and the branch still holds the tested revision.
- **A workstream left at `resolving`** is landed by the rollback and by the stale-resolving self-heal from the records written since it entered: at `implementing` over a FIX handoff record, at `merge_test_failed` over a verification failure, and at the publication exit over a publication failure.

### Command obligations

A recorded command failure creates an obligation independent of repair retention. A completed passing execution of that exact argv after the same setup by hashd for the same workstream, ordered after the failure, pays it once; a go-anyway acceptance for exactly that execution's revision and failures also pays a test obligation. Later rebases do not revive a paid obligation, and another recorded failure renews only its own command. Configuration changes, skip flags, manual `hashd test`, base comparisons, other workstreams and incomplete outcomes cannot pay one. A scoped fast execution with matching fast-command provenance pays only its own exact argv and setup when the failed obligation was scoped or has no retained scope evidence, never a recorded unrestricted check or a different full command. An empty touched-file hash on a retained fast invocation means its handoff was missing; it does not make that obligation unrestricted. Known unrestricted failures replay without touched-file narrowing even when their argv becomes `fast_test_cmd`. Order comes from the server's durable execution order, never from runner clocks. Merge and FIX gates read the same outstanding-command projection, and required verification executes an unpaid command rather than borrowing an older cached pass.

Recorded fast commands identified by retained scoped provenance, or matching the repository's `fast_test_cmd` for older obligations without scope evidence, replay with a freshly computed touched-file handoff and their recorded argv and setup. Post-rebase verification includes branch changes and the base's changes since the pre-rebase fork point, including after AI conflict resolution. Recovery reruns and base comparisons retain that execution's scope. The actual command and scope remain in execution and verdict evidence separately from the configured gate's result; scoped passes never enter unrestricted pass reuse. An ordinary fast substitute retains its full-command fallback and records why it was used. If an exact fast command is owed and its handoff cannot be prepared, verification refuses before launch with an actionable Diagnostic and leaves the obligation outstanding: a different full command cannot pay it. Actual fast execution failures remain failures.

### Recovery questions and answers that run something

While a `merge_gate_recovery` question is pending, the guards refuse every add-commit edge and every run over a finished plan, since such a run would go to the merge gate and rule on the same failure again. Clients read the refused rows; they do not check the question themselves.

Two clarification kinds take an answer that runs something rather than one that is only saved. Both answer routes route by kind under the same lifecycle lock, admission and owner guard, so no route saves either answer without what it runs:

- **`merge_gate_recovery`.** The answer dispatches a workflow whose one stage, on the story's runner, generates the FIX from the human's ruling, admits the worktree, and in one transaction appends the FIX, consumes the allowance, binds the failure and ruling, and saves the answer. A refusal writes nothing. An answer generation reads as an explicit rerun with no change goes through the same admission and guarded write, which saves only the answer: no FIX, claim or binding, and the workstream stays at `merge_test_failed`, where the continuation's ordinary run re-runs final review and the full merge gate. An answer that directs no correction is recorded as declined: the question stays pending and nothing is consumed. While the workflow is open the workstream reads `running`, and no surface offers another answer.
- **`judge_cant_tell`.** The picked option's command selects an operator command's own server body: run, replan or close, each saving the answer with what it does. A refused command leaves the question pending.

The verdict-gate kinds (`plan_defect`, `ac_conflict`, `ruling_defect`, `ruling_conflict`) have no answer path: they record a review judge's verdict naming the level of the authority hierarchy it found wrong, are always non-blocking, and are settled by the gate's own verbs, approve and reject.

### Resolved landings

A resolved landing (an AI resolve or a story rebase that produced a rewritten branch) has one server-owned `resolved_landings` row. Its immutable facts bind the project, workstream, repository, branch, execution, runner and placement, the original and resolved tips, the original remote lease, the publication obligation and the return state. Git refs retain the objects; they do not certify publication. Events project the row for operators and never infer its state.

- **Publication is recorded, step by step:** `resolved`, `publishing`, then `published` on exact origin confirmation, `refused_base_moved`, `not_published` for a proven no-send, or `unconfirmed` for a lost outcome. A later no-send retry cannot cancel evidence of an earlier possible write, and equality with the old remote lease is not proof that no push happened.
- **Recovery never pushes.** It may confirm the exact published tip, finish a known landing, or restore a proven unpublished attempt.
- **Acceptance is one commit:** the base, the return transition, the ordinal and the standing operation result together.
- **A refused landing fixes one successor before dispatch,** through the ordinary run or rebase admission; no gate, lease or final-review guard is bypassed. A series permits ten automatic continuations; the next refusal keeps the resolved work and stops with the command to continue.
- **The transport is internal:** typed values on the existing stage-context and stage-run-evidence calls. Assignment and workflow facts supply authority; the runner supplies git evidence only.

### Current activity readers

[WF.md: FSM activity authority](../WF.md#fsm-activity-authority) describes the state and execution-ownership boundaries. The readers below use different liveness and outcome rules; no shared activity-result implementation is claimed here.

**The forge's reviewer, dated against head.** hashd's own reviewer is re-run every cycle, so its `request_changes` is always an answer about the commit at head and drives `changes_required` on its own. A forge's aggregate changes-requested state is not: it is derived from a past review event that no forge recomputes when new commits land. What drives the status is the freshness test the merge stop already ran (`mergeflow.ClassifyChangesRequested`). **At head** (a reviewer requested changes on the commit the PR points at now) reads exactly like the internal verdict. **Stale** and **undecidable** (the review read failed, or a backend cannot attach a commit to a review) drive neither status nor error: the stop stays a notice, visible and never red. The derived state needs no clearing rule of its own: the record it is read off is invalidated by a declared code change, and only the publishers that record an outcome row of their own declare one.

**Stale bot requests are evidence beside that test.** The same read dates every standing review row, so the classification also collects each changes-requested verdict a bot submitted on a commit other than the head (`mergeflow.StaleBotRequest`: the reviewer, the forge's own review identifier, the `review.bot_identities` label, the commit; a bot the status read confirmed on a field the verdict read cannot carry keeps that decision, `forge.InheritVerdictBotLabels`). One `ListReviewVerdicts` observation is shared: the pr_open check reads it once for the readiness evidence and the freshness classification, the PR watch poll reads it for its own evaluation -- a credential refusal there interrupts the poll like its other reads, and the poll's activity budget counts the verdict read (`prWatchPollReadCalls`) -- and a live `/pr/threads` read passes the rows its verdicts part took to the same evaluation, so the accounts cannot disagree. The evidence never re-decides anything: aggregate freshness precedence, human blockers, current and undated requests, approval requirements and independent thread blockers all stand as before. Its consequences are stated where each surface words them: a merge stop names every standing bot review beside whatever request the aggregate decided on, whatever freshness that was, and when they are the only stale requests standing, neither its steps nor the workflow reply offers a FIX -- the reply explains that dismissing those reviews on the forge, or resolving them another way there, clears the block, and hashd offers explicit dismissal for eligible stale bot requests on GitHub; the `hashd merge` preflight that judges the watch's snapshot refuses a bot-only standing request under its own source with the re-check alone, and the merge-time readiness refusal carries the same account; the watch's `changes_requested_undated` notice words the account and withholds its FIX entry only when the bots' requests are the only ones standing; the PR panel lists each request separately beside whichever review the aggregate decided on, and `stale_bot_requests` rides the readiness (`PRReadiness`) so `hashd show`, the Web and the TUI read the same account without deriving it.

Every standing stale bot request is also a distinct `PRPresentation.stale_bot_requests` row, visible outside folded details and separate from current blockers and approval evidence in `hashd show`, Web and TUI. The server supplies its display line with the reviewer, copyable forge review identifier, full reviewed and head SHAs, and separate unresolved and resolved thread counts. A null count means evidence is unavailable; zero means the complete read confirms none. Only a forge-supplied originating review association in the verdict identifier domain establishes ownership: matching authors, commits or timestamps does not. Missing ownership prevents complete counts; missing resolution evidence withholds counts, and an individual unknown resolution withholds its owner's counts. Counts include resolved and outdated threads before finding filters: outdated does not mean resolved, and resolution never changes review freshness. Unrelated historical reviews remain in details, and resolved or outdated finding details keep their existing filtering. The watch snapshot and live readiness read carry the same evidence; clients render the shared lines without classifying reviews or inferring counts.

Each stale bot row carries `dismissal_eligible` unchanged through classification, readiness and presentation. It is true only for a forge-confirmed bot changes request with nonblank review and reviewer identifiers and a known reviewed commit different from the known PR head, using the shared commit comparison (an abbreviated head match is current). Missing identifiers leave the evidence visible but unselectable. Selection is per request: other current, undated or stale requests, the aggregate verdict, and resolved, unresolved or unavailable thread counts never suppress a candidate. This read-only evidence flag grants no authorization and promises no execution availability; classification and presentation perform no dismissal.


**Triage findings.** The non-interactive `hashd pr triage <story> --project
<project>` posts to `/workstreams/{id}/pr/triage?project=<project>` and returns the
`flow_run_id` immediately. `pr_triage` in `available_actions` uses ownership and
shared PR execution admission: a nonterminal story, a confirmed open PR watch
observation, an online runner, no hold and no competing execution. Both deployment
modes use the story owner's forge credential. `DispatchPRTriage` starts the
`prtriage:{project}:{story}` singleton. Its Temporal liveness supplies running
status and concurrent-dispatch refusal without a marker or FSM stage change.
Restart and reservation holds apply before the assigned-runner whole stage.

Web PR detail offers **Triage findings** exactly when `available_actions` permits
`pr_triage`, including with no displayed findings. Its authenticated
`POST /ui/workstreams/{project}/{id}/pr/triage` dispatches the same workstream
operation without a forge refresh. The control lives outside timestamp-protected
PR evidence and review dismissal eligibility, so event-driven availability
withdraws it during execution while retaining inspected evidence. The existing
form response acknowledges dispatch only; ordinary detail events show progress,
completion and durable failures, and action refusals retain complete ordered
Diagnostics.

TUI PR detail maps uppercase `T` to **Triage findings**, labelled **Triage** on
the action bar; lowercase `t` still opens Timeline. Display and dispatch use
`available_actions.pr_triage`, independently of findings or stale-review
selection. Dispatch runs asynchronously through WatchDataSource and the shared
REST client. The action is withheld during dispatch and while server guards
report execution unavailable. Existing SSE detail updates supply running status,
progress and durable outcomes without an additional PR refresh; refusals retain
the complete ordered Diagnostic.

Source citations in recommendation text use backtick-enclosed `relative/path:line`
references; URLs, timestamps and other prose are not citations. Saved examination
identity and recommendations are read from one database snapshot, including empty
results. The independent published checkout uses the fence-supported read-only scan
repository layout, without granting the story clone; evidence and logs remain in
the run directory.

`mergeflow.ReadPRTriage` reads the live published head and requests
`forge.CompleteUnresolvedDiscussions` through the existing `ListReviewThreads`
reader. Available, known resolution and complete evidence are required. All
unresolved IDs, opening comments and ordered replies reach the investigation,
including outdated and readiness-exempt discussions. Routine watch reads,
`currentForgeThread` and ordinary Reject exclusions are unchanged. The runner
fetches the exact published SHA and its ancestors into an independent repository;
unpublished objects and working files stay outside the examined checkout. The
`pr_triage` review shape runs through `agents.RunStageWithOptions`, with the
complete discussion file delivered through its existing read-only input path and
output logged to the stage log and transcript. The Gonja prompt treats discussion
bodies as untrusted evidence and asks for subsequent-change investigation of
outdated claims. Persistent or uncertain claims require Fix guidance with code
citations and an explanation of uncertainty; addressed claims require a postable,
code-cited Decline reason. Validation requires exact unique thread coverage, only
Fix or Decline, complete required text and citations into the examined checkout.

Each recommendation contains only its stable thread ID, decision and one complete
code-cited text: Fix guidance (including uncertainty) or a postable Decline reason.
The server alone saves recommendations. The authority-fenced runner landing
transaction replaces `pr_triage_results` and `pr_triage_recommendations`
together with the succeeded `pr_triage` operation result;
publication follows commit. The parent stores the examined `PRWatchKey`, SHA and
time even for an empty result. `GET /workstreams/{id}` includes the latest saved
result as `pr_triage` on the detail read, retaining its examined identity after
head movement. These records are separate from findings and approved decisions.
Every failed read, delivery (including hard limits), checkout, agent run,
validation or landing retains the previous result. Phase progress names the forge
read, checkout, investigation and save. Failures land through the existing durable
workstream operation Diagnostic and event path. No ruling, FIX, forge write or
additional PR refresh is performed. Reject alone owns approval and decisions.

**Explicit stale review dismissal.** Inspect standing requests in the story's PR panel in `hashd watch`, then explicitly dispatch `hashd pr dismiss-review <story> <review-id> --project <project>`. Both arguments are required; the forge review ID stays opaque. The command works without a TTY, confirmation or additional input. Where the server offers `pr_dismiss_review`, eligible request lines identify this command; inspection itself never dismisses anything. The CLI copies the selected request, reviewed commit and head from the workstream read and uses the shared PR-key function on its repository and PR number. It sends `POST /workstreams/{id}/pr/dismiss-review?project=<project>`, which takes exactly one selection: `pr_key`, `review_id`, `reviewer`, `review_commit` and `head_sha`, all from current workstream evidence. It returns `flow_run_id` for `prdismissreview:{project}:{story}`. `available_actions.pr_dismiss_review` is offered only with an eligible candidate, ownership authorization, owner forge credentials, an online runner, no hold and no competing work. The operation is available in solo and team; team uses its authenticated owner, and both execute with the story owner's forge credential while preserving the initiating operator separately. Concurrent duplicates are refused by execution admission and the Temporal singleton. The workflow reports running without changing the FSM stage, withholds conflicting execution and emits progress. It observes restart and reservation holds before its whole stage on the runner.

Immediately before every dismissal write, including a credential or uncertain-write retry, the runner rereads the workstream's PR identity, the open PR's head and `ListReviewVerdicts`. The selected head, review id, reviewer and reviewed commit must still match and satisfy the shared per-request eligibility rules. Comment-only follow-ups preserve the standing request. Changed, superseded, dismissed, human, current or unverifiable targets are refused without writing. GitHub alone supports the write. Its generated reason names the revalidated reviewed commit and PR head. Every acknowledged or uncertain write requires positive dismissal confirmation from that exact review; absence from the current verdicts is insufficient, failed confirmation stops, and a retry revalidates again before sending. Unsupported backends, permission failures, refusals and unknown outcomes surface actionable Diagnostics and durable terminal operation results.

The CLI prints the server acknowledgement and workflow ID, which confirm dispatch only. Observe progress and the terminal outcome with `hashd show <story>` or `hashd watch`; refusals retain the complete server Diagnostic, including every help entry. The durable operation result records failure or confirmed success, the timeline audits confirmed dismissal, and the refreshed PR readiness shows any remaining blockers.

Only confirmed dismissal lands an authority-fenced transaction recording the review identity, initiating operator and exact reason in the durable timeline and succeeded `pr_dismiss_review` result; publication follows commit. It requests a fresh PR watch read, whose ordinary `EvaluateReadiness` and `PRWatchSnapshot` evaluation decides remaining blockers and merge eligibility. It changes no approval, thread, finding, final-review currency or independent merge requirement. Web PR detail also offers Dismiss this review beside each inspected eligible stale request, only while `available_actions` permits `pr_dismiss_review`. Ineligible rows stay visible; nullable resolved and unresolved thread counts never decide eligibility. Both solo and team send that row's original PR key, opaque review ID, reviewer, full reviewed commit and head SHA verbatim to the same endpoint. Inspection dispatches nothing; authorization, revalidation, audit wording and confirmation stay on the server. Availability updates independently when morph retains newer PR evidence across an older watch read, so controls are withheld during execution. The dispatch acknowledgement is not confirmation: only a succeeded `pr_dismiss_review` result confirms dismissal. Existing action refusals and durable standing failures retain their complete ordered Diagnostics. The ordinary event-driven detail refresh shows progress, outcomes, fresh readiness, remaining requests, independent blockers and available actions, without optimistic removal, polling or separate operation tracking. On TUI workstream detail, uppercase `V` (Dismiss stale bot review) opens a numbered list of eligible requests only, while `available_actions` permits `pr_dismiss_review` and dismissal is not pending. All requests remain visible in the PR panel. Choosing a number immediately dispatches that review; `Esc` cancels without dispatch. Numbering retains the captured eligible ordering across pages. Dispatch proceeds immediately with the captured review evidence; refreshed rows never retarget the chosen number. The server owns revalidation of the selection and action availability. Dispatch sends the captured PR key, opaque review ID, reviewer, full reviewed commit and head SHA verbatim through WatchDataSource and the shared REST client. During dispatch the control is withheld, then ordinary SSE refresh supplies current guards, progress, durable outcomes and readiness in place, retaining unrelated requests and blockers. Complete ordered Diagnostics remain available for refusals, failures and unconfirmed outcomes. Only a succeeded `pr_dismiss_review` result confirms dismissal; the acknowledgement never removes a request. There is no automatic dismissal.

**Publish liveness.** `pr create` and `pr push` run as their own workflows but never move the workstream into a stage of their own, so no macro stage carries their liveness. The read helpers probe the workflow directly and feed the answer to the derivation, where it outranks the review verdict and nothing above that: a real run failure or blocked verdict still beats a live push. Which probe fires follows each dispatch endpoint's own precondition, so the read cannot be blinder than the operation it reports. Unlike the active-operation probe this one fails closed: here the probe is the only evidence, so answering alive on a visibility error would paint every PR-stage workstream as running. A per-request memo makes the repeat question free.

**Live retries.** The same memoized probe decides the live-retry fold for standing operation faults (WF.md, **Stopped-operation records**): a fault whose own operation has an execution open that started after the fault's row is served as a notice with `retried_at`, and is counted nowhere a current error is.

**Story failure alerts follow the reduction.** A story operation's `failed` or `declined` alert and a run's `run_failed` alert (WF.md, **Alerts**) are raised without an expiry (`eventbus.AlertChange.StoryFailure`). Clients time an alert's toast by its served `expires_at`, so such a row is served with one computed from when it first showed (`visible_at`, so a raise the writer reached late still gets its whole toast) and its urgency's display duration (`alertToastEnd`) while the reads keep serving the row past it. Every `operation_result` of a story operation, and every frame carrying another fact the reduction retires on (`eventbus.storyFailureReconcileOf`: a timeline entry, which is how the archive records its completion, `state_changed`, `run_started`, `plan_changed`, a resolved `clarification_changed`), reconciles that story's unresolved failure alerts (`ListActiveStoryFailureAlerts`: a set condition, dismissed rows included) in the alert writer (`api.Server.storyFailureReconcileKeys`) against the reduction the standing surfaces read: `storyOperationResultSurfaces`, with `latestPlanningAttemptOnly`'s supersession, and the workstream's standing rows as its reads serve them (`workstreamStandingRows`), which add its failed run, a retried run's folded failure among the notices. A `story_changed`, and a workstream's removal or deletion once it commits (`reconcileStoryFailuresAfterDelete`: neither publishes a frame the reconcile follows afterwards), reconciles every story of its project holding one (`ListStoryFailureAlertSources`, `reconcileProjectStoryFailures`), since a story's failure can retire on another story's change: an Arc's dependents released, a related Arc settled. A standing row maps to the alert kind its raise used, a `runner_access_stop`'s placement included, as the reduction keeps one row per placement (`operationResultKey`). A kind with no standing row there has its key cleared and its condition ended in the alert's own transaction, a raise's own key included, and a raise writes only while its own occurrence (`AlertChange.Occurrence`: an operation result's record time, a run failure's run, a tracker note's current record) is one the reduction serves -- a run's failure stands as any row that states it (`runFailureRow`: its run row, a provisioning error, a failure event the run recorded) -- so a raise delivered after its failure resolved, or after a newer failure of the same kind, writes nothing and leaves the current occurrence's alert as it is; a change so marked clears nothing else, its own operation's key included. A fault folded under a live retry counts as standing, since the retry's outcome is the event that settles it. A story failure row's `raised_at` is its occurrence's record time (`AlertChange.OccurredAt`, the frame's timestamp), never when the writer reached it, so occurrences compare by record time however delayed the write: a raise merges into the key's active row only when that row records the same occurrence, as a repeated delivery's does; a row recorded earlier is an earlier failure, which `ClearAlertKey`'s `raised_before` ends as cleared, and the raise inserts and delivers a new row, so a retry failing again within the display duration is announced. The reconcile runs only on an event: a read never raises or clears, so a person's dismissal stays the row's first end, and a read error keeps every alert standing until the story's next event. The migration that adds it also ends the expiry of every story failure alert still showing as it runs, leaving expired and dismissed rows their ends. Both reads go through the partial index `alerts_story_failure`, which holds only unresolved story failure rows, and a story with none costs that one indexed read and no project database read.

**A failed story is named by its recorded explanation.** The server composes it; no client derives it. Its alert's title and message are the failure's recorded Diagnostic (its title, then its detail or explanation), which `presentAlert` serves rather than rebuilding the message from the title; a run failure's carries its reason, then the recorded failure's detail or explanation from the row's payload, the payload's own when its Diagnostic is cause-only (`runFailedExplanation`), since a hydrated failure's reason is only its title. The dashboard's Needs you reason names the explanation of the row that stands for the failure (`failureExplanation`: the first line of its detail or explanation, else of its recorded envelope's own, which a cause-only Diagnostic leaves its body in, else of its recorded cause, else its title, which a run failure recorded with no Diagnostic carries its reason in). A `draft_failed` story's is its standing planning attempt's (`draftFailureReason`, read only for `draft_failed` rows from `StoryOperationResultCurrentErrors`, the same rows the story's detail read serves); a workstream's is its first failure to fix among its rows as served, chosen apart from whatever claims the row, as `stopSummary` picks one. A `draft_failed` reason is the status label followed by it, else by its `failure_cause`; a failed workstream's is "Failed" followed by it (a run's "failed at <stage>" line reads as "at <stage>"), else by the stage it failed at. Whatever else claims the row -- a closed PR, questions, a gate, a block -- its reason is followed by it once (`withFailureReason`), its rank and actions unchanged. Needs you reads the story and its standing rows, never alerts, so dismissing the alert leaves the row. On the Web a story's alert links its subject, and its toast, to the story's page in its project (`alertSourceHref`), where the full Diagnostic and its recovery steps are served; a conversation's alert still opens the conversation.

**A story failure's Web toast is announced once per occurrence in a tab.** `Handler.Alerts` marks a story failure's toast with its `visible_at` (`failure_visible_at`; `storyFailureToast` tells it from the story's other normal-urgency notices, `forge_merge` and `flaky_test`, by its key's kind, since the REST alert carries no condition; a harness release notice, whose refreshes rewrite its standing row, is marked the same way). `static/events.js` keeps the `now` its polls last reached per tab and session in `sessionStorage` (`hd-alerts-cursor:<session scope>`) and raises a marked toast only when its `visible_at` is after it, before withdrawing anything: a fresh page's first poll still reads every active alert, but a failure the tab already announced, or a merged repeat of it, is not raised again or withdrawn while it shows; a new occurrence is a new row, visible later, and is. A served dismissal still withdraws by id. Expiry and following the toast's link (`ui_toast.templ`) close it locally (`toast.js` `close`); its X and an unhandled Escape keep `dismiss`, which posts the alert's dismissal so `alert_dismissed` takes it down in every tab.

**A publish is not agent work.** Broadening `running` reaches every consumer that reads it as "an agent is working on this", so the derivation ships two values and each consumer picks one:

- `runtime_status` is publish-inclusive. Read it for "is something happening": a spinner, a busy glyph, the status display line.
- `runtime_status_excluding_publish` is the same derivation with the publish input forced off. Read it for anything that hides an operator verb, suppresses `current_errors`, places a row under "needs you", or reports loop position. A publish produces no verdict, so it cannot stale a review, and it puts no loop in flight.

Both come from one derivation, so they agree except while a publish workflow is open.

**The same probe backs the affordance.** The `no_active_work` guard asks about a create wherever one can run, so a second `pr create` is not offered. The `pr_push` capability row reads unavailable with the reason while a push or a merge runs, and the endpoint refuses on that same row; the Temporal singleton stays the backstop for the race the row cannot see. The push carries the workstream's status at dispatch as `expected_status`, and its terminal transition is source-checked against it: a workstream that moved during the push is left where it is and the push records a failed outcome.

### Gate aging thresholds

The `gate_aging` setting holds the thresholds at which the age of an item waiting at a human gate reads amber, then red (`gate_aging.amber`, `gate_aging.red`). It is system-only: one set of thresholds applies server-wide. A write that would leave red not later than amber is refused inside the system config's locked update, so a refusal stores nothing. The setting is read on every call, so a change applies on the next read.

### Served gate age

The story detail, the workstream detail and snapshot, and the dashboard rows carry `gate_age_seconds` and `gate_aging_level`. A story and its workstream are one identity, so they serve one fact: the age of their longest-waiting open gate occurrence (`gate_occurrences`, WF.md **Gate age**), as wall-clock time from its start to the read. Each read takes the thresholds once and asks no workflow engine. List endpoints do not carry it.

The per-project housekeeping sweep records each crossing: for each open occurrence whose age has reached a level not yet recorded on it, one write marks the level on the row (a CAS that records nothing for an occurrence closed or marked since the read) and records a `gate_age_crossed` timeline event, published after commit. The sweep, not the bus frame, then writes each recorded crossing's reminder, and moves its mark only after the alert write succeeds, so a restart or a failed write leaves it due for the next sweep. The alert write inserts a receipt in the system database's own transaction and raises nothing when one exists, so a retry across the gap between the two databases' commits writes nothing twice. Each crossing is also posted as a story note to linked tracker items, keyed by occurrence and level; a failed note never counts as a sweep error.

## Story identity

A story's identity is its project-scoped, immutable `stories.number`; its textual ID is a label. The story's current type supplies the displayed prefix (`storytype.FormatID`), so `STORY-0004` and `BUG-0004` in one project name the same story when its number is 4.

1. **Project-scoped lookup by number.** `stories.number` is stored on every row and enforced by triggers: an insert must carry a number above the project's high-water mark, and no update may change it (`server/contracts/schema_project.sql`). The unique index on (project, number) makes it a lookup key.
2. **Cross-type uniqueness.** That index has no type column, so two rows of one project cannot share a number under any prefix, and a deleted story's number is never reissued.
3. **Relabelling by current type.** A retype writes only `type` and leaves the stored `id` with the prefix it was minted under. The current label is composed on read and served as `story_label`; nothing stores it.

### Story reference resolver

`storyref.Resolve` (`server/internal/storyref/storyref.go`) is the one server-side story reference resolver; it returns exactly one story. `ResolveMany` resolves a list such as `depends_on` in input order and fails as a whole on the first bad reference.

- **Accepted forms:** a known prefix, a dash and digits, and, where the argument accepts only stories, a bare positive number. Leading zeros never matter, and the prefix does not have to be the story's current one.
- **Lookup is by (project, number) only.** The resolver never strips a prefix, never falls back to the exact textual ID, never picks a nearest match and never reads another project's rows. A malformed reference and a refused bare number are refused before any lookup; a did-you-mean is advisory and never applied.
- **One admission identity.** Every server story entry point calls the resolver before any lookup, guard, lock or write, and a resolved request keys everything on the returned story's stored `id`: admission, FSM CAS, content ownership, planning claims, Temporal singleton IDs and stored links. So the alias forms of one story share one admission identity.
- **Workstream references** go through `storyref.ResolveWorkstream`: a story form resolves to the story and then to the workstream linked to that number, never to an exact workstream-ID lookup; any other reference is a legacy workstream ID. Every `/workstreams/{id}` handler and every workstream query or body parameter is rebound through it first, and the IDs a response echoes are the stored ones.
- **A workstream and its story are one identity.** A `POST /events` body naming both must name the workstream's own story, or it is refused before anything is written.
- **Clients** pass a story reference to the server as typed and show the served `story_label`. A view opened through an alias keys on the stored id the server returned, never the typed text.

### Story workflow identity transition

The seven story workflow-ID families (`plan:`, `edit:`, `plansplit:`, `arcproposal:`, `arcdecision:`, `storynote:`, `connectorevent:`) moved from the story's textual ID to its stored number without rewriting anything already in Temporal. **Dispatched operations and their visibility** has the mechanics.

- **New-form derivation.** Each family keeps its prefix and puts the story's stored number in plain decimal in the story segment. The number is read from the loaded story record, never from the text a caller supplied. Every dispatch starts the new form only; the parser reads both forms back.
- **Both-forms dispatch check.** Every story-family start first describes the same operation's legacy-form ID. An open legacy execution refuses the start as a same-ID conflict would, and a describe that fails other than not-found refuses rather than starts. For `storynote:` and `connectorevent:` a closed legacy execution of the same occurrence refuses too, so an occurrence documented before the move is never documented again.
- **Nothing recorded is rewritten.** Histories, in-flight workflow IDs, persisted inputs and stored `flow_run_id` values stay as written; a legacy execution runs to its close under its legacy ID.
- **Retirement is deferred.** The legacy builders and both-forms checks stay until a separately agreed change retires them, and only once, for every project and each of the seven prefixes, Temporal visibility within retention lists no execution whose story segment is not all digits. Ownership of a listed ID is read from the execution's own recorded input, never from the ID's text, and an execution whose input cannot be read fails the check: it errs toward keeping the legacy form.

## Story content ownership

**Quick-plan PR selection.** `POST /plan/quick` accepts optional `pr_ref` for features and bugs. A PR number (decimal or `#number`) or forge URL requires an unambiguous repository: multi-repository projects must name `repo`. The queued story retains the requested reference before dispatch. Planning confirms the PR using the story owner's forge and Git credentials: it must be open, have an authoritatively same-repository head and a source branch advertised by origin, and have no repository-scoped workstream association (including retained closed associations). Unverifiable eligibility stops planning through its existing durable failure and retry path; creation still acknowledges the filed story and dispatched workflow.

The TUI's feature and bug forms share `PlanningInputModal`; `ctrl+p` opens `PRSelectionModal` for direct decimal numbers, `#number` and forge PR URLs without a lookup. The same picker also searches open PRs through `GET /forge/prs`, with the resolved project, the selected repository, `state=open` and the operator's search text. Every returned match shows its number, title, source branch and target branch. When `more` is true, narrow the search to reach additional matches. Selecting a result binds its reference to the searched repository for submission. Direct entry remains available independently, including off-list references. Editing the search invalidates old results; obsolete responses cannot replace the current list. Search refusal and picker cancellation dispatch no planning and preserve the draft and previous selection. In solo and team modes, search refusals show the complete Diagnostic and all recovery steps in server order. This interaction is separate from connector references. `WatchDataSource.story_repos(include_single=True)` supplies repositories that take work, retaining the implicit single repository while omitting its selector. A known repository is required to offer PR selection, and a repository change clears the selection. Cancellation keeps the previous selection; blank submission clears it. The form captures the repository and reference together, locks them with the other inputs during submission, and `server_client.plan_quick` sends `pr_ref` and its `repo` through the existing endpoint only when selected. Without a PR, ordinary repository defaults remain intact. Refusals retain the draft and selections and render through the shared Diagnostic helpers; successful submission preserves the server acknowledgement and warnings and the existing event-driven refresh. Selection requests adoption; only server confirmation establishes eligibility.

The Web's shared `quickCreatePopovers` / `planQuickPanel` / `planQuickForm` path exposes optional direct PR entry for features and bugs on Plan and Stories, using `PlanChoices` and `planRepoOptions` for repository selection. Decimal numbers, `#numbers` and forge URLs pass through `QuickCreate` as nonempty `pr_ref` to the existing `/plan/quick` contract, without local parsing or a search prerequisite. Repository changes clear the PR input; the multi-repository chooser still defaults to primary, a single repository stays implicit, and no PR preserves ordinary defaults. The existing `hdForm` lifecycle retains inputs on refusal and clears the PR after creation, preserving complete refusal Diagnostics and ordered recovery guidance, creation acknowledgements and every warning, along with feedback, references, runner and prerequisites. Both deployment modes use this path; eligibility, confirmation and subsequent planning failures stay with the server and existing story diagnostic paths. The same field offers authenticated open-PR search through `GET /forge/prs`, scoped to the resolved project and repository, including the sole repository when no chooser is shown. Results show number, title and source and target branches, and announce additional matches when `more` is true. Direct entry remains available outside the results. Search, selection and cancellation never dispatch planning. Each form discards superseded responses and invalidates PR input, searched selection and outstanding results when its repository changes, including during live form refresh. A searched selection submits its repository binding; `QuickCreate` refuses a target mismatch before dispatch and sends the matching repository explicitly. Search refusals retain complete Diagnostics and recovery steps in server order in both deployment modes.

`hashd plan story TITLE --pr 42` and `hashd plan bug TITLE --pr '#42'` expose direct adoption without a prompt; a forge URL is accepted by either command. Their shared CLI caller forwards `pr_ref` unchanged only when `--pr` was supplied, together with existing repository, runner, feedback and dependency choices. Repository validation and eligibility remain server-owned. The caller uses `postMutationWholeRefusal` to retain complete structured refusal evidence and recovery guidance, prints the creation acknowledgement, and renders returned warning Diagnostics. `hashd show <story>` displays the confirmed PR number, URL, repository and both branches before a workstream exists; `--json` forwards `selected_pr` whole. Both include the server-provided `default_base_branch` when present. Run uses that field for its new-workstream base presentation without copying a displayed default into `base_branch`: an omitted override stays omitted, while an explicit `--base` (including one equal to the default) is forwarded for server validation.

The TUI Plan accept path uses the same `PRSelectionModal` for all actionable suggestions, including tracker imports and watches. `WatchDataSource` shares the repository lookup behind `story_repos`, retaining primary status to resolve the suggestion's `target_repo` or the project's primary with the existing single-repository fallback; an arbitrary active repository is not a default. Reads run off the UI thread. The accept callback keeps the captured suggestion ID through SSE refreshes and picker completion. Immediately before dispatch, after asynchronous repository reads, it reloads suggestions off the UI thread even for explicit blank submission, then repeats availability and visibility checks by ID and revalidates the repository; reordering preserves the target, while a removed, hidden or rerouted suggestion or changed default produces an explained refusal. The Python `plan_claim` client forwards `pr_ref` and `expected_repo` together through the existing authenticated `POST /plan/claim`. Its transaction guard compares the expectation with the server-resolved repository and refuses stale scope without filing; the expectation cannot override routing. Explicit blank submission omits both fields, and cancellation or search refusal dispatches nothing. If PR scope cannot be resolved, the full refusal offers an explicit create-without-PR action; it never claims automatically. Opening another screen cancels pending claim selection so a delayed repository lookup cannot overlay a newer interaction. Claim acknowledgements, all warnings and complete ordered Diagnostics remain visible. PR adoption is requested pending server confirmation; ownership, eligibility, tracker handling and claim transaction semantics are unchanged.

Plan's normal refresh and submission validation share a read generation assigned on the UI thread. An overtaken normal refresh completes its coalescing bookkeeping without rendering; overtaken submission validation rereads before changing the model or dispatching. Thus neither path can overwrite a newer snapshot's rows or shortcuts.

Claiming a suggestion also accepts a direct PR reference: `hashd plan claim S-7 --pr 42`, `--pr '#42'` or `--pr <forge-URL>` works without a terminal. The CLI resolves the suggestion label or actionable position first, forwards `pr_ref` to `POST /plan/claim`, preserves the claim acknowledgement and planning-monitor guidance, and renders warnings and complete refusal Diagnostics. The server binds the request to the suggestion's target repository, or the existing claim default (the project's primary), including imported and watched suggestions; there is no claim repository override. One exclusive claim transaction files the credential-safe request and repository together with the source suggestion, origin, tracker reference and planning inputs. Tracker refresh and planner proposals cannot redirect that repository, even before confirmation.

At a terminal, `hashd plan claim <position|S-id> --pr pick` resolves the suggestion first and retains its ID throughout search and submission, even if actionable positions renumber. It reuses the quick-plan picker: search `GET /forge/prs` in the suggestion's target repository, or the existing claim default (the project's primary, with the picker's single-repository fallback), display matches, then enter a direct PR number, `#number` or forge URL, including an off-list reference. After selection, a claim using the default repository checks that default again and refuses without claiming if it changed while the picker was open; retry with the stable suggestion label to search the new default. The claim submits the resolved suggestion ID, project, direct `pr_ref` and searched repository as `expected_repo`. The claim transaction requires that expectation to equal its current repository and refuses a mismatch without filing; the expectation never overrides the claim repository. Repository enforcement and confirmation remain server-owned. Cancellation, search refusal or failed selection sends no claim. Without a terminal, selection stops before claiming and directs the operator to `--pr <number>` or `--pr <forge-URL>`; claim has no `--repo` override.

Web story detail treats `selected_pr` from the existing authenticated story read as its confirmation boundary across quick planning, suggestion claims and story edits, in both solo and team modes. The refreshed header shows the confirmed PR number linked to its URL, repository, source branch and target branch before Run, independently of action availability. Requested references, claim acknowledgements and unsettled edits do not establish confirmation. Existing story refreshes retain the server-confirmed selection through failed edits and keep planning and edit Diagnostics visible; no additional request or client-side selection state is used.

Web Run explains that implementation continues on the confirmed source branch against the fixed target and offers no editable base for an adopted story. `HTTPService.RunStory` and `StartApprovedStory` use their existing fresh authenticated story reads to omit `base_branch` whenever `selected_pr` is confirmed, including an earlier base choice submitted after confirmation. `StartApprovedStory` still requires an offered `start_impl`, but skips the base-choice wait for adopted stories. Ordinary default and override behavior and workstream resume remain unchanged. The server owns admission, available actions, provisioning and branch enforcement. Both Run paths return `view.StoryStart` with the acknowledgement and every warning; the existing story result renderers retain complete ordered refusal Diagnostics and Go's approval outcome and warnings through start success or failure.

Claim recovery has three outcomes: a refusal before filing writes nothing; a dispatch failure uses `RevertClaimedSuggestionStory` to remove the placeholder and restore the suggestion for another claim; once dispatch succeeds, a confirmation failure keeps the claimed suggestion and story with their request and uses ordinary story planning retry. Dispatch starts only after commit. Dispatched planning shares quick planning's owner-scoped forge and Git confirmation and complete PR evidence path; `selected_pr` remains absent until confirmation. Confirmed identity and branches survive planning, refinement, edits, retries, dependency waits and approval, and Run uses the same admission and existing-PR handoff described below. The PR is supplemental evidence of satisfied and outstanding work; suggestion requirements and operator decisions remain authoritative. Omitting `--pr` preserves ordinary claiming.

Both quick-plan commands also accept `--pr pick` at a terminal. The picker uses `--repo` when supplied, otherwise the project's primary repository (or its single-repository fallback), and carries that same repository into `/plan/quick`. It prompts for search text and calls `GET /forge/prs` with `project`, `repo`, `state=open` and `search`. Results identify each PR by number, title, source and target branches; `more` discloses additional matches and suggests a narrower search. Enter a direct number, `#number` or forge URL, including a reference outside the displayed results. Submission follows the direct-reference path and retains server-side eligibility confirmation. Without a terminal, `--pr pick` refuses before prompting or making requests and directs scripts to `--pr <number>` or `--pr <forge-URL>` with `--repo <name>` for multi-repository projects.

Adopted-story initial planning and subsequent refinement receive the complete existing changes relative to the confirmed PR target branch, even when it differs from the repository default. Server preparation reads the selected PR as the story owner and recovers every omitted diff section with complete per-file forge reads. It discards the first diff to establish both comparison revisions before collecting evidence, then verifies the confirmed target identity and both revisions through a final metadata read. A source push, retarget or target-side comparison revision change during collection refuses planning. The comparison is supplemental starting-state evidence, separate from operator instructions: original requirements and operator decisions remain authoritative, satisfied work is distinguished from outstanding work, and unrelated PR changes imply no new requirements. Retry, interrupted-session resume and cold fallback carry the same complete evidence. An unreadable comparison, inconsistent per-file read, prompt override that omits or alters evidence, or runner input exceeding its hard transfer bound stops the affected stage explicitly through existing planning failure reporting; no partial comparison reaches the planner. Ordinary forge reads retain their existing limits and summaries.

`hashd story edit STORY-001 --pr 42` (also `'#42'` or a forge URL) dispatches a PR-only edit without requiring feedback; `-f` may add feedback, including a local file whose full contents are sent. `--pr pick` requires a terminal and reuses the quick-plan search in the story's resolved repository, submitting `pr_ref` with `expected_repository`. This optional edit-endpoint guard must equal the story's current resolved repository under the admission lock; a mismatch refuses before reservation or dispatch and asks the operator to retry with `--pr pick` against the current repository or supply its direct PR reference. It never overrides the repository. Direct references work without a terminal. Eligibility, authorization and PR confirmation remain server-owned, and complete structured refusals and recovery guidance reach the CLI. Feedback-only edits retain their behavior; with neither feedback nor `--pr`, the command displays open questions without dispatching.

In `hashd watch` story detail, AI edit is available when either `start_edit` or the independent `adopt_pr` action is offered. When attachment is offered, the shared PR picker searches open PRs in the story read’s resolved `target_repo_status` repository and also accepts a decimal number, `#number` or forge URL without a search match. A selection proceeds to optional operator feedback; leaving the picker blank proceeds to feedback-only editing, which still requires `start_edit` and nonempty text. Cancellation or a refused search dispatches nothing. Before submitting, watch rereads the story and rechecks the applicable verb, the selection’s repository and any outstanding edit; a failed or missing read, changed or unavailable repository, lost permission or pending edit withholds attachment. The authenticated edit request sends `pr_ref` and `expected_repository` together with only operator-supplied feedback; feedback-only payloads are unchanged. The picker holds a request, never a confirmed selection: acknowledgement does not change `selected_pr`. SSE-driven story refresh shows the server-confirmed selection after settlement in both solo and team modes. Replacement and detachment are not offered.

Watch story detail renders the server-confirmed `selected_pr` repository, canonical number, URL and source/target branches with the existing header fields and design roles, explaining Go's continuation on the source against the mandatory target. `action_run_story` bypasses base editing for that selection; `_validate_run_dispatch` permits the confirmed handoff without a creation base while retaining VerbGate and other admission guards. Approval and base submission use their existing authenticated fresh reads and SSE refresh; `_dispatch_run_story` drops any earlier base override once adoption is confirmed, using the existing no-override client request. Failed refreshed admission dispatches nothing. Ordinary base editing and workstream resume remain unchanged in solo and team modes. Run refusals use the shared complete Diagnostic renderer, preserving title, body and recovery order. The server remains responsible for confirmation and mandatory branch enforcement.

The Web story detail AI editor is offered when either `start_edit` or the independent `adopt_pr` action is available. Feedback-only submission requires `start_edit` and nonempty feedback; PR-only and combined submissions require `adopt_pr` and accept decimal numbers, `#numbers` and forge URLs. The existing PR picker searches the healthy resolved `target_repo_status` repository and submits a searched selection as `pr_ref` with `expected_repository` through the authenticated story edit endpoint. Searching, selecting and cancelling never submit an edit. Search results include the PR title, branches and an indication of additional matches. Direct entry replaces a searched selection and clears its repository binding. Live refresh synchronizes both permissions and repository scope; a changed or unavailable repository clears the PR draft and outstanding search. Closing the editor cancels its search while preserving feedback and PR drafts. Superseded or cancelled responses cannot restore results or selections. The server checks the selected repository under its existing admission lock and refuses a mismatch before dispatch, without treating it as an override. Refusals retain drafts and complete ordered Diagnostics; dispatch retains its acknowledgement, every warning and event-driven refresh in solo and team modes. Dispatch requests adoption; only server settlement confirms `selected_pr`. The Arc source editor remains feedback-only.

Existing stories can adopt through `POST /stories/{id}/edit` with `pr_ref` and optional `feedback`. The independent `adopt_pr` action is offered only to an authorized operator on a Pending or Draft story with no prior workstream (retained transition history keeps a removed workstream ineligible); ordinary feedback edits, clarification answers, workstream replans and reset cannot introduce a selection. Admission binds the proposal to the story's repository registration ID, checkout path and credential-free origin, takes the same project lifecycle lock as Run, and reserves `editing` with a transactional workstream check. If Run wins, adoption is refused; if the edit wins, Run is refused until the story is eligible again. The proposal stays outside `selected_pr` and the stored plan until successful settlement.

The assigned editor receives authoritative story inputs, source links, clarification history, any feedback, and the complete revision-stable PR comparison confirmed with the story owner's credentials. Tracker routing cannot redirect the proposal. A deleted, re-registered, relocated or repointed repository refuses preparation, REQS apply or settlement, preserving the previous plan and selection. Before syncing, committing or pushing REQS, apply rechecks the binding and holds the project lifecycle lock through the write. Supported origin changes share that lock with admission, confirmation and settlement. Preparation, apply and settlement refuse lock contention so cancellation can join them while holding that lock. The successful attempt's server-confirmed identity travels with its result; the owner-guarded settlement checks again for workstreams and the admitted repository registration and origin and applies that identity and the revised content in one transaction, publishing after commit. Failure, cancellation, failed dispatch and stale-edit recovery retain the previous plan and selection together. A Pending edit returns to its prerequisite wait with the applied selection; dependency release replans from that content, including when prerequisites finished during the edit. The existing confirmed-selection reads and first-Run handoff remain unchanged.

Execution uses the workstream's existing PR number, source branch and target fields. `runflow.laneHasUnmergedCode` shares the required comparison read with implementation, via `mergeflow.ReadWorkstreamChanges` and the pinned-range/effective-base machinery. PR-bearing first breakdowns and subsequent full/partial replans receive the full changed-file inventory and binary-capable patch against the resolved workstream target, including retained tracked edits. Ordinary and FIX implementation, retries and interrupted-session resumes reread the comparison after branch changes. Breakdown's existing stray-write cleanup preserves edits already present before a full replan. Evidence stays separate from the accepted plan, requirements, directives and operator rulings: it identifies satisfied and remaining work without adding scope. These required reads bypass `BoundSection` and `InlineDiff`; other consumers retain those summaries. Missing pins, unreadable required comparisons, prompt overrides that omit evidence and hard input delivery limits fail explicitly before an agent runs.

Breakdown carries empty-answer eligibility separately from commit numbering. A first PR-bearing breakdown can return `[]` at numbering 001 and follows the existing full-replan no-changes result: supervised/gatekeeper waits for the operator; autonomous closes with no changes needed. Ordinary first breakdowns still reject empty answers. Partial replans still continue to final review when their retained prefix is the entire plan.

A PR recorded before the first Run follows the ordinary open-PR publication path in `runner_outer.go`: `RunnerPRFoldPublishPrepare` carries the owning run and tested head into `RunPRPush` and `PublishPRBranch`. Reconciliation reads that same association; target resolution remains `reqs.WorkstreamTargetBranch` over `ws.BaseBranch`, rather than the repository default. Publication retains the number, URL and source branch, so existing feedback, unresolved threads and subsequent readiness and merge reads stay on the same PR. Tested-head validation, publication ownership guards and reconciliation apply unchanged. `rewriteAllowed` and `rewriteAllowedLive` remain authoritative for reviews present at adoption and those arriving before an automatic rewrite. The merge gate calls `RewriteDecisionFor` before rebasing a linked PR's checkout, including a verification-phase rebase after its target advances; refusal blocks without rewriting the reviewed head. Retained commits are ordinary workstream-owned changes; cancel and reset keep their existing lifecycle handlers, fork-point checks and rewrite protections.


The confirmed number, URL and branches live in dedicated story columns, with `target_repo` as their fixed repository scope. Confirmation writes under the drafting execution's content ownership and publishes `story_changed` after commit. Retries recheck the canonical number and URL in both forge reads and refuse identity or branch changes rather than reinterpret the requested reference, including when a repository name has been re-registered. Content writers and repository recovery refuse repository changes for any requested selection; tracker and planner routing cannot redirect it. A broken selected repository must be restored rather than replaced through story repository recovery, which is withheld from available actions. Clarification, edits, prerequisite waits and approval preserve these columns. `GET /stories/{id}` exposes `selected_pr` only after confirmation, containing `requested_ref`, `repository`, `number`, `url`, `source_branch` and `target_branch`. Omitting `pr_ref` preserves ordinary planning. The eligibility operation is shared with subsequent Run admission; provisioning an existing PR-bearing workstream belongs to execution.

Web suggestion acceptance in the Suggestions list and Tech tree offers the shared optional Existing PR picker in both solo and team mode. The form retains the original suggestion ID, never its actionable position, and searches the served target repository or the project's primary when unset; it offers no repository override. Drafts are isolated by surface, suggestion and effective repository. Reordering and live refresh preserve matching drafts; changing identity discards selections and results, and superseded searches cannot populate the new form. Search, selection and cancellation send no claim; cancellation keeps the current entry. Direct decimal numbers, `#number` and forge URLs require no search, and manual edits clear the searched binding. Explicit Accept sends `pr_ref` and, only for a searched selection, `expected_repo` to the authenticated claim endpoint. Clearing the entry omits both. The server retains ordinary and tracker provenance and planning inputs, refuses repository mismatches and confirms eligibility during dispatched planning. The Web retains the claim acknowledgement and every warning, complete refusal Diagnostics and applicable correction inputs, and distinguishes refusal from an unconfirmed write outcome. Claim acknowledgement confirms filing, not PR eligibility or adoption confirmation.

**Adopted PR Run admission.** `runStoryRoute` dispatches the shared confirmation operation through `DispatchStoryPRAdmission` (`storypr:{project}:{story number}`), following the existing dispatch/wait admission boundary. Network reads happen outside the workstream claim transaction, as the story owner. The workflow emits progress and records a full `story_pr_admission` operation result on the story even if the requester disconnects. Story reads show the check in flight and withhold Run while it is open; a disconnected waiter creates no workstream and can retry after the check finishes. The shared workflow-close observer publishes the refresh after closure and is rearmed on restart. Cancellation records its own Diagnostic and retains the cancelled workflow outcome. Revalidation refuses changed repository/PR identity or branches, a closed or fork PR, an unconfirmed source owner, a missing live origin branch or an existing association.

The confirmed target outranks delivery choices and repository defaults in `default_base_branch` and Run presentation; an explicit different Run base is refused. Adopted stories bypass generated branch naming. Inside the existing serialized claim write, `GetRepositoryPRWorkstream` rechecks exclusivity by project, repository and PR number, including closed associations; the shared branch ownership check also refuses a source already held in that repository, even by a different PR. Another repository may use the same number and source branch name. `InsertWorkstream` and `RecordWorkstreamPRLink` record source branch, target base, number and URL atomically with the story link and implementing transition. A failed claim leaves none of those writes. The committed PR-bearing row is the durable boundary handed to run dispatch; provisioning consumes its source and target through the shared runner path (see **Runner Architecture: Decided Direction**).

**Responsibility is not content ownership.** Who is responsible for a story is stored only in `stories.user_id`. Workstreams have no stored owner: the `workstream_read` view supplies the story's owner to shared reads. There is one assignment route, `/stories/{id}/assign`, which writes the owner and records `story_changed` in the same transaction; a story-owner change advances the linked workstream's command generation, invalidating pending command authority, and never changes a content lease. Content ownership, below, is which execution may write a story's content right now.

**The rule every writer follows.**

- **One door for a write transaction.** `reqs.WithStory` reserves SQLite's writer before loading the story and joins existing transactions through `db.Queries.Write`, the only place a write transaction begins: it takes the write lock at BEGIN and refuses a database still busy after the wait with a 503.
- **Shared writers.** Story content writers use `reqs.WithStory`, `MutateStoryContent` or `TransitionStoryContent` and identify their owning FSM stage or transition. Eligibility is checked inside the write, never as a separate check followed by an unconditional write, and never under a local lock of the writer's own.
- **Planner results validate the acquiring execution** as well as the stage: `content_owner` is the Temporal execution that acquired the story, and a stage exit revokes it. An acquisition that moves the story into `drafting` or `editing` records its pre-entry status in the same write, so every exit can return it there.
- **Never hold a database transaction across an agent call.** Cancellation and permission to persist are separate.
- **Planner artifact writes carry the content owner** through the REQS apply boundary and its write-interval marker. Connector planning input passes through `attachments.Prepare` under the same owner.

These are ownership checks, not story version history or negotiation with a stale client screen. Snapshot comparison is conservative and can refuse after bookkeeping changes. A planner result with no matching owner is refused; running old workers that write unconditionally beside this contract is not supported. The ownership lifetimes are in WF.md.

**The participating writers.** Each row names the function that enforces the rule for that writer; the detail is in the function.

| Writer | Enforced by |
|---|---|
| REQS and SPEC writers under `spec_mode` | `config.SpecModeRefusal` at every save, docs run and discovery, from the project's resolved mode, never from whether a file exists |
| REST field and criteria edits | `api.MutateStoryContent`, `reqs.StoryContentLocked`; authorization and eligibility inside the mutation |
| Planner and edit acquisition and results | `reqs.AcquireStoryContent`, `pm.finishStory` / `failStory`, checked against the acquiring execution |
| Tracker target repository | `pm.ApplyTrackerTargetRepo`, one write checked against the planning or edit execution |
| Forced acceptance | `acceptStory`: every precondition re-read inside the same transaction as the CAS and its event |
| Retry, dependency release, timeout, failed dispatch | `TransitionStoryContent` on the inspected row; housekeeping rechecks expiry inside its mutation |
| Repository routing and workstream claim | `mutations_story_run.go`: snapshot check, linkage and FSM transition commit before cleanup or dispatch |
| Split application | `applyPlanSplitProposalTx`: the source snapshot and the proposal's server-stamped source hash, rechecked in the write |
| Arc proposal operation and its verbs (request, cancel, discard, revise, retry, answer, approve, apply) | `server/internal/reqs/arc_proposal.go`: every write inside `reqs.WithStory`, every move through `fsm.TransitionStory`, admission resolved inside the write under the operation's own fence, with no caller-supplied version |
| Arc review-time source edit | the ordinary edit writers, admitted for a held story by the one held-story rule |
| Arc type change | `retypeToArc`, only by an Arc proposal's approval, inside the split apply's transaction |
| Arc completion | the generic story transition, its guards evaluated inside the write after the writer reservation, so a child inserted concurrently is seen |
| Size offer | `storySizeOffer` decides the offer from the action's own refusal, so the offer and the route agree |
| Dependency edit | `decideDependencyEdit`, decided again on the write's own read, so a preview is advisory |
| Story closure and abandonment | the reference is verified before anything changes; `abandonStory` is one function whose steps are each safe to repeat |
| AC amendment | `ApplyAmendment`: proposal, source hash, stage and workstream link under one write reservation |
| Operator cancel of a planner call | `reqs.CancelStoryContent`, only after the run is confirmed closed |
| Planner REQS apply | `ApplyPlanningAnnotationsDetailed` under the REQS lock; `content_applying` links its git interval to the FSM CAS |
| Planner sequencing turn | one more agent call in the drafting or editing session; its result is written under the same ownership check |
| Planner suggestions and deferred work | written in the result's own transaction after the ownership check, events published after commit |
| Browser classification | `browser.Classify` saves once, checking the story's stage and association after the model call; no reservation spans the call |
| Story creation | `allocateStoryNumbers` is the only source of story numbers; each creator allocates and inserts in one transaction |
| Archive story completion | `markStoryImplemented`, one reserved write for completion, timestamp and event |

**Arcs.** An Arc is never implemented, so it has no workstream and its abandonment involves no lifecycle lock. Abandonment and child admission take the same writer reservation: an admitted child blocks abandonment, and an abandoned Arc refuses admission. Completion alone never qualifies an Arc for abandonment. An arc-type source cannot be split (`reqs.CheckArcBreakdown`, checked inside the write): only the Arc proposal operation, whose source is not yet an Arc, plans an Arc's children.

### Story numbers

Every story has one number: the one its id carries. The grammar is `storytype.ParseNumber`'s, and the database applies the same function, registered on hashd's connections as `story_number(id)`, so SQL has no grammar of its own. A connection without it (the `sqlite3` shell) cannot write a story row.

- **Stored and immutable.** `stories.number` holds the number. Triggers refuse an id that carries none and any write that would change it, and the unique index on (project, number) refuses a second story with the same number in a project, whatever its type or zero padding. Retyping keeps both id and number.
- **One mark per project.** `story_number_marks.high_water` is the highest number ever inserted in the project, shared by every type. It is raised in the inserting transaction, so a rolled-back insert leaves it where it was, and no delete lowers it. `allocateStoryNumbers` takes the writer reservation on the mark, then hands out mark+1 onward.
- **No reissue.** An insert at or below the mark is refused. That covers an explicit id and the number of a deleted story.

### Story workstream ownership

An ordinary story has no workstream before its claim and exactly one implementation workstream after it. The workstream is the story's execution detail, not a sibling of it. An Arc never executes and owns none; each Arc child is an ordinary story under the same rule. A closed workstream kept after close or abandon keeps its story link: it is the story's single ended implementation, and reopening the story restores the link.

- **Claim.** The story run inserts the workstream and links it in one transaction, and refuses to link a story whose other workstream row still exists.
- **Storage.** A unique index admits one workstream per (project, story number), terminal rows included, so every alias of a story, before and after a retype, is one owner.
- **Archive.** The archive finishes a story only through its sole workstream linked both ways; any other shape is refused before the story's requirements are burned or it is marked implemented.
- **Upgrade.** A migration that would break either index refuses the database, lists every conflict and changes nothing: hashd chooses no winner and deletes, merges or relinks nothing.

Direction: ownership is enforced now. Consolidating story and execution reads and commands, and then retiring redundant workstream persistence and identity, are later steps, each only after its own reviewed change.

## Agent Attempts

**The implementation checkpoint.** `runflow.RunImplementStage` persists HEAD, the checked-out ref and the micro-commit ID in the private `implementation_checkpoint` row before each agent launch. It is the only pending git baseline, independent of sessions, runs and the story fork point. Preflight and activity retries reconcile it before going on: only a linear unpublished advance on that ref is accepted, and it is soft-reset to the captured HEAD, keeping the index and working files. The checkpoint clears only after that succeeds. An authorized reset or replan clears it after its git reset succeeds; a partial breakdown never does.

**Sign-in failures** capture the invocation's selected owner, runner and provider account before probes or completion callbacks can change the login. The provider identity comes only from the agent's declared `login_identity` reader; an unreadable identity is unknown, never the hashd owner's email. Credential-read infrastructure errors remain errors, not completed attempts.

**Context rejections** are classified in `agents.ClassifyAgentResult` for all agents from shared provider error forms. No prompt content is trimmed to make it fit.

**Retiring the merge-gate repair.** A full `hashd reset`, a `hashd replan` and `hashd reject --reset` retire the story's merge-gate repair record in a transaction after their successful git reset and guarded plan write. The whole row is archived in one `merge_gate_repair_retired` timeline entry, atomically with its deletion, so the next gate resolves the current commands and a new failure can claim one automatic FIX. Every other discard of an attempt's records is binding-only: it detaches the FIX and keeps the commands, the failure evidence and the spent allowance. Changed, skipped, absent or unparseable configuration cannot drop an unpaid check.

**Replan** and its partial form are one route and one handler (`POST /workstreams/{id}/replan`, with `from_commit` for the partial form), closing the run before the reset and leaving a full replan's regeneration to the operator's next run ([WF: Plan regeneration](../WF.md#plan-regeneration-reset--replan--reject)).

- The replan verb's own replan clears the workstream's rulings and directives, supersedes every pending workstream clarification and returns the story to `draft` in the approved-replan record's transaction. While the story stands in a state in which no workstream may run, the workstream is held, and the accepted story's run starts it, rewriting the plan's story-derived head first.
- A partial replan rewinds to its boundary rather than the base branch's head, and in one transaction records the boundary and discards the records of the boundary and every later commit: reviews and commit failures of the kept commits stay, every final review goes, and transcripts are never deleted. `from_commit` must be selectable (a done commit or the first not done), checked before the close and again on the re-read row after it.
- A standing PLAN_DEFECT gate ([WF: The PLAN_DEFECT gate](../WF.md#the-plan_defect-gate-re-plan-or-retry)) offers only replan and reject. One predicate (`reqs.ParkedPlanDefect`) decides both the withheld rows and the routes' refusals, and the routes refuse again inside their write transaction. The same read serves `replan_convergence` once the workstream has reached its limit of approved replans.
- The client confirms against the workstream the snapshot returned, not the reference as typed, so a story whose implementation link moves while the confirmation waits cannot redirect the discard.

**Checkpoint reset** records its discard through the runner's existing evidence path before rewinding: the complete reachability difference between the checkpoint and the backup's original tip. The runner never touches the database; the server fences each write and admits only the assigned target. A recording failure prevents the rewind, completion requires an observed rewind, and a retry already at the target does not confirm the original rewind. `reject --reset` writes the repair's retirement, its receipt, the checkpoint deletion and the backup receipt in one fenced transaction, and moves only the completed commit intents of the pending micro-commit to `did_not_survive`, following proven rewrite links only. A failure to write either receipt rolls everything back.

**Recovery of unpublished work** needs no remote access when HEAD is unchanged. Otherwise it checks advertised refs at every configured destination and fetches missing objects once per destination, preserving refs and configuration. Shallow or unavailable ancestry refuses recovery. The guarantee covers advertised snapshots, not past publication through hidden or deleted refs.

## Discovery Failure Records

Discovery save failures carry the existing `Diagnostic` from suggestion validation through the workflow into `discovery_failed.data.diagnostic`; `data.error` remains a short status summary. The emitter records before publishing. Rejected batches preserve the prior suggestions. No second diagnostic store or discovery lifecycle is added.

## Externally Closed Runs

An execution the engine terminates, or closes at an engine-level time limit, runs no workflow exit code, so its run gets no closing outcome from the run workflow. The housekeeping sweep's reconciliation pass (`server/internal/api/run_close_reconcile.go`) closes such a run with `run_closed_externally` only on the engine's conclusive account of the execution chain its `run_started` row recorded. It is timeline-only: it changes no workstream state, claim, run row or recovery behavior, and an inconclusive evaluation records nothing and waits for the next sweep. The engine janitor runs the same evaluation before it deletes a workstream's `run:` histories, and skips those deletes when any evaluation is inconclusive, so evidence is not deleted before it is read. The evidence rule is in [WF](../WF.md#run-close).

## Source Ownership

- `server/`: Go server, CLI, state, Temporal workflows, and agent execution.
- `web/`: Go web client.
- `packages/`: Python client library, TUI, Telegram bot, and connectors.
- `prompts/`, `schemas/`: agent instructions and output contracts.
- `dist/`, `scripts/`: packaging and build tooling.

Regenerate downstream contracts with `cd server && task generate`; never edit generated files. Authored sources include SQL, Go types, and Python msgspec types.

## Runtime Storage

Runtime paths under the server's configured operations root:

| Path | Contents |
|------|----------|
| `hashd.db` | Shared identity and credentials |
| `projects/<project>/hashd.db` | Structured project state |
| `projects/<project>/config.yaml` | Project configuration |
| `projects/<project>/directives.md` | Project directives |
| `worktrees/<project>/<workstream>/` | Product worktrees |
| `runs/<project>/<run>/` | Implementation logs and transcripts |
| `projects/<project>/runs/` | Planning logs and transcripts |

Project directives live under the operations root, never in the project's repository, and are supplied by the server to every runner; workstream directives are stored with the workstream. Operator clients obtain state through the server. Runtime data stays out of source control.

## Canonical Parsers

Plan parsing and plan markdown mutation are Go-canonical in `server/internal/plan`; duration parsing is Go-canonical in `server/internal/duration`. Python consumers call the REST shim (`POST /plan/parse`). Never add parsing regexes or mutation logic elsewhere: extend the Go package and its fixture, and expose it over REST if a client needs it.

## Source Checkpoints

`sourcecheckpoint.Save` owns the `skip --discard` patch backup. It preserves staged and unstaged source separately, including binary and non-ignored untracked files, without changing the story branch. A private artifact directory holds the two patches, a versioned manifest with the exact HEAD, reconstructed tree IDs and digests, and, when commits need transferring, a bundle of HEAD's history beyond the workstream's recorded base. Remote-tracking refs are never used to guess what a receiver has.

Capture proves both patch layers against the quiescent source and verifies the bundle before returning; a capture failure prevents the discard. `sourcecheckpoint.Verify` checks digests, prerequisites and both reconstructed trees in a private scratch repository, without changing the destination.

This is a source artifact contract, not a handoff or FSM acceptance endpoint. Callers own quiescence, provenance and retention. It carries no harness state, ignored untracked files or submodule contents, and no checkpoint branch or ref is pushed to the forge.

## Runner Registry

Adding, changing and revoking runners from the operator's side: [REMOTE.md](REMOTE.md) and [ADD_RUNNER.md](ADD_RUNNER.md).

`/runners` and `hashd runner add/list/show/remove` manage execution identities. Additional remote runners are a Team feature; Solo has one local runner. The system database owns `runners` and `runner_grants`; they are not runs, holds, agent credentials or project databases. Public administration and private runner calls are separate API authorities.

**Identity and credential.** Server startup provisions the stable `local` identity and replaces its private, memory-held credential; the public create route cannot select it. Local and remote credentials use the same scoped authentication and the same check-in handler, loopback included. Creation issues a revocable credential once, committed atomically with the record, its initial grants and a lifecycle event; only its hash is stored, and reads and events expose neither. A lost credential is replaced by a fresh join link, which keeps the runner ID, grants and placements. A runner principal has only its server-resolved ID: it never becomes an operator or agent principal, and its admitted routes are the private runner endpoints, which refuse ordinary operator tokens. Revocation and owner removal are checked again in the check-in write. No claim in a check-in can grant permission.

**Access level.** Every runner has exactly one effective access level, which says whose work it takes. Nothing stores the level: it is derived from the runner's ownership and its grant rows (`runnerAccessOf`).

| Level | What it is | Runs |
|---|---|---|
| Private | a personal runner | only its owner's work, from any project |
| Anyone | a shared runner with no grant rows | any project's work |
| These projects | a shared runner with grant rows | only the work of exactly those projects |

The local runner uses the same model, defaults to Anyone and is never Private.

- **One rule, asked twice.** Work for project P with recorded owner O is eligible on a runner when O is set, O can view P under the existing project access, and the level admits it. Placement and every runner-side execution check apply the same rule and answer one refusal Diagnostic, which names the runner, its level and the work's project, never the runner's other projects. Being the runner's owner or a server administrator never widens the level, and runner access never grants project access.
- **Access changes govern new placements only.** An execution check whose assignment continues its work's current stored placement skips the level alone, so queued and running work, and its retried and recovered successors on that placement, finish on the runner after a draining change. Everything else still applies to it. Merged work is never closed or left: the archive after a merge continues there.
- **Changing access** (`PATCH /runners/{id}/access`) happens in one write transaction on the system database: the runner and its grants are re-read, the result is validated, and the ownership and grant rows are replaced. A Private runner may be changed only by its owner; a shared runner requires a server administrator.
- **`no_drain`.** In the same transaction, each placed workstream the updated level refuses is fenced by an event keyed to the runner and placement epoch, which ends its continuation once the change commits without needing anything from the runner; a move bumps the epoch and clears the fence. After commit each stopped workstream receives a durable `run_failed` Diagnostic and a workflow cancels the runner-owning work still bound to the fenced placement. The story and its work remain intact.
- **Reads.** Runner reads serve each remote runner's level, its private owner and the project set the reader can view, with `projects_withheld` set when some are hidden and never their names or count. `GET /network` advertises the runner management actions through `ActionAvailability`, with `choices` for the selections the caller may pick; the choice and availability predicates live beside the resolver (`server/internal/api/runner_access.go`), so the read and the mutation handlers share one authorization decision.

**Observations are not proof.** Version, OS, architecture, capabilities and last contact are observations, not proof of capability or an online/offline inference. The server reports exact version compatibility; no stale-contact timeout is invented. Registry changes record `runner_changed` in the system events store and publish after commit; a check-in, and an assignment's offer, start and accepted result, publish it and leave no row. Scheduling facts (`capacity`, `active_load`, `queue`) are served as described under **Runner waits and runner slots**.

**Fleet maintenance preview.** `GET /runners/maintenance/preview` is a read-only server administrator operation (the Solo user in Solo; an active owner or admin in Team). Owning a runner alone grants no access. `FleetMaintenancePreview` groups the server installation, marked `operator_maintained`, with its local runner and keeps each remote runner as a distinct machine, even when names match or no maintenance is eligible. It shares Network's authenticated device and runner enumeration inside the authorization read snapshot, including offline and revoked runner evidence. Visible devices remain pairing evidence, without an inferred client installation or association to a runner machine. The preview offers no device management actions.

Runner work observations are read through `SetRunnerSlots` after that snapshot closes: capacity, active load and the complete visible queue retain admission's semantics. Restricted project work is omitted with `queue_withheld`; unavailable observations carry the complete `slots_error` Diagnostic instead of an empty or partial queue. Administrators currently see private projects under the existing project visibility decision. Runner evidence keeps its own observation timestamps and stale flags; `observed_at` dates the preview, not a fresh machine check. Reading it changes no runner permissions, scheduling or maintenance state and dispatches no work. Its evidence grants no execution authority: subsequent maintenance operations must recheck applicable decisions at execution time.

**Release catch-up on check-in.** Work runs only on the server's release: a check-in whose version is not compatible gets no assignments or ownership answers, and still has its stage journal taken in, its settlements acknowledged and its post-commit `runner_changed` published. Instead it carries `release_match`, the same `buildstamp.DecideMatch` decision `GET /status` gives a client, evaluated afresh from the runner's current authenticated standing (the runner principal and the revocation guard in the check-in write), the `upgrade.auto_match` policy as read now, the reported build and the release the server runs now. Outstanding manual maintenance, once Fleet records it (STORY-1288/1289), authorizes only its intended runner on the exact release it was authorized from toward the server's current release, and never a client; none is recorded today, so only the policy authorizes. The runner trusts nothing in a reply before its identity: the first identification must name a valid server and an unrevoked runner, and a pinned connection must name the same ones, before the reply's decision is exposed or `ErrVersionMismatch` reported. An identity refusal carries no decision. After identity validation, the runner validates and durably acknowledges the journal settlement receipts before returning `ErrVersionMismatch`; invalid receipts remain unacknowledged. On startup in Solo and Team, a trusted incompatible identification pins the server and runner identity without reading the journal, then opens that identity's journal and reconciles it through the same check-in path before stopping. No ordinary work stream, assignments, ownership answers or note bindings are admitted by this settlement path. Certificate, credential, identity and revocation refusals retain precedence. The authorization decision is not stored: the runner checks in again immediately before replacing itself, and replaces itself only while that recheck is still authorized for the same starting build and exact target. Live check-in continues to pass `Manual: nil`; durable manual authorization storage and its withdrawal/completion lifecycle are deferred to STORY-1288/1289, with no Fleet requests created here. `ManualMaintenance.applies` requires an identified runner and exact runner/build/target scope; it grants no client consent and never enters `GET /status`. Runner replacement protection below drains and settles admitted work before any replacement permission; ordinary compatible attachment remains required.

**The local runner** is a child process, `hashd internal runner-local`, which the server starts through the `localrunner` supervisor. It reaches the server only through the runner check-in and event-stream routes, with the local credential, as a remote runner does; the credential arrives once on stdin, and it inherits neither the store key nor a forge credential. Like any runner it keeps its journal, agent homes, clones and checkouts under its own root, `<ops>-runner`, beside the server's ops dir and never in it, so no checkout's ancestor lies inside the closed ops dir. It carries the server's own fence, so the server's ops dir stays closed to every command it starts through a fence. It runs in its own process group and dies with the server. There is no restart policy: a child that exits starts again with the server. Local and remote runners use the same connection loop: a dropped stream or transient check-in failure reconnects within the running process, and a credential, release, identity or trust refusal stops it.

**Settling the stage journal.** Before each check-in the runner settles what its stage journal still holds unsettled (`runnerconnect/stage_journal.go`), reading each assignment's state, never its input. An attempt the server closed that never started here is dropped. An attempt that did start and whose holder ended before recording a cleanup is settled by proof that its processes are gone: a reboot, or on the same boot a later runner process that kills the attempt owner's systemd scope units and finds its exclusions free. A process death alone does not prove a workspace is free, so an attempt without such proof waits for its stage deadline or a reboot.

**Protected replacement reporting.** Authenticated runner check-ins carry the minimal `upgrade_replacement` snapshot: `phase` (`draining`, `replacing`, `awaiting_compatible_return`, `verified`, `failed`), separate intended, installed and observed running builds, and a recovery Diagnostic. The Diagnostic retains failed phase, complete installer output (stdout and stderr, warnings included) and restoration outcome; the detached runner coordinator restores the retained runnable installation when verification or compatible return fails. Rechecking authorization on restart retains failed replacement evidence, even for a changed server target, until an authorized retry reaches the installer. Authorized runner reads return that evidence while offline and after server restart. Changed evidence is recorded transactionally with the credential CAS in the existing operation-indexed `runner_changed` events (`runner_replacement`, targeted by runner ID); recipient-filtered publication follows commit. Unchanged heartbeats add no operation history. Installation assessments, refusals and ephemeral release authorization remain independent.

**Shared client replacement.** CLI and TUI matching and manual remote upgrade enter this same coordinator for a proven paired runner user service sharing the effective installation and operations root. The client retains its installation lock through journal custody, settlement, installation and live return confirmation or restoration. It waits for the old runner to drain, release its journal and exit before stopping the service; a saved credential does not establish a live process's identity, so any remaining runner process refuses before service stop. The installer and restoration mutation gates recheck the saved pairing, required service ownership and effective tools destination, and client-initiated recovery continues to require the original user service. Client consent is rechecked independently at the installer gate, alongside fresh runner authorization. An interrupted client preparation carries no durable authorization: before mutation, runner-only recovery retires it and asks the client to retry with fresh consent. After mutation the existing handoff confirms return or restores the retained build. Continuation and replay decisions remain with the existing client callers, which resume eligible unsubmitted work only after verified completion. Separately installed clients stay eligible; competing owners, unverifiable pairing and unavailable protection retain `upgrade.runner_service` recovery. No server upgrade, new endpoint or public command is introduced.

The runner keeps one private `replacement.json` snapshot and `replacement.json.log` beside its journal, under its pinned server/runner identity. Progress is saved before delivery and replacement stops if delivery fails. Check-in retries retained evidence after restart within the bounded runner envelope; oversized evidence fails delivery explicitly with a Diagnostic and remains complete in the private snapshot and log; recovery check-ins report the delivery failure and local evidence paths without replaying the oversized Diagnostic; only a replacement recovered by a new runner process is reported as interrupted. Protection, installation-lock, installer-log and initial report-delivery failures retain their failed phase and complete recovery Diagnostic, including structured check-in refusals. After verified installation, a report-delivery failure retains `awaiting_compatible_return` with its delivery Diagnostic so a restarted runner can retry and establish verified return. An interrupted installer stays outstanding with its complete available output. Installed evidence follows the existing installation verification, never installer exit alone. Only a fresh authenticated compatible heartbeat on this runner's live stream, matching intended and installed builds, records `verified`. Ordinary attachment, `runner_returned`, matching historical observations and offline installation do not establish that outcome. A disconnect clears live `version_confirmed` without erasing a previously verified outcome. Reporting completes no outstanding Fleet maintenance request and stores no authorization.

**Recoverable runner replacement.** After `Connection.PrepareReplacement` drains and settles admitted work, `runRunner` writes a private `replacement-handoff.json` beside the pinned journal. Only after its runtime and journal close does it launch `hashd internal runner-replace <handoff-path>` through `procgroup.InOwnScope` and `run.Background`. The initiating process waits for the coordinator entrypoint to acknowledge execution after independent scope creation before exiting; spawning systemd-run alone does not establish that handoff. A retained coordinator executable survives package removal. The existing installation lock carries a durable operation reservation across that handoff and interruptions; other installers refuse while it is outstanding. The coordinator reuses `upgradeToServerReleaseAs` with that lock, retains the installation and tools before mutation, and revalidates the exact authenticated authorization after retention at the installer's mutation gate. Authorization remains ephemeral and `Manual: nil` remains deferred to STORY-1288/1289. Coordinator check-ins set `replacement_coordinator` on the existing authenticated contract: they retain credential, identity, revocation and journal-settlement checks, evaluate authorization against the starting build, preserve the actual runner's registry observations, and neither heartbeat nor establish live return confirmation.

The existing user's service is stopped and started through `usersvc.Stop/Start`, addressed through its existing registration. Registration, saved PATH/environment, storage and pairing are preserved. A runner without a matching user service restarts through the existing tracked process startup, bypassing any service registered against a different installation. The coordinator releases journal custody before successor startup but keeps installation protection until authenticated compatible return or restoration. The successor owns an independent admission hold until its live heartbeat confirms installed evidence under `version_confirmed` rules after journal reconciliation. Compatible attachment releases only the mismatch hold; neither release removes another operation's hold.

Ordinary startup resumes pending compatible-return coordination before entering the runner loop, so a healthy successor can confirm return and release the reservation without exiting. Shutdown does not relaunch that operation; late launch failures cannot overwrite its verified evidence. Recovery delivery and service-discovery failures retain the current phase and prior installation/restoration Diagnostics. An unmutated prepared handoff whose authenticated decision names another target is saved as superseded with its refusal evidence; only its reservation is released, and ordinary service or supervisor startup obtains a fresh decision. The retained build directory is synced before the handoff publishes its paths and allows mutation. Recovery checks actual installed executables and saved authenticated observations. It does not rerun completed installers, acknowledged restoration steps or historically verified replacements. Failed verification or return restores the retained installation, tools, launcher and receipt; each completed filesystem restoration is durably recorded. The private `restored_starting`, `verified_starting` and `superseded_starting` phases let the successor enter its runtime and keep coordinator recovery and its reservation pending until startup succeeds. Failure and restoration Diagnostics retain complete installer output and related reports. Journals, queued work, completed results and pairing are never restored from snapshots, and no database migration is reversed. Operator recovery uses the existing runner user service or supervisor with its saved environment, guided by the handoff and installer-log paths in the recovery Diagnostic; the internal coordinator is not an operator command. If package removal left the installed binary absent, the supervisor can invoke the retained `replacement-handoff.json.hashd` with the supported `runner start --foreground` operation and the same saved environment; that entrypoint resumes coordination directly. The carrier is copied, synced and atomically published before reservation, and the initiating process is recorded with the same boot/start identity as runner pidfiles. Restoration rechecks authenticated confirmation before stopping and again after the candidate stops, then repeats live ownership and journal settlement checks under the installation lock before mutation. Before restoring files, the coordinator reconciles authenticated server evidence even when the successor lost its heartbeat reply. The original return or startup Diagnostic is synced in the private handoff before restoration begins and reused after interruption. Stop failures remain outstanding with durable restoration Diagnostics. A restored report names the verified previous installation and keeps displaced candidate evidence in its Diagnostic. Pending coordination and restoration do not establish verified return. Failures before mutation retain retryable preparation rather than restoration. Retention alone does not establish displacement: final authorization refusal leaves preparation retryable. An already-installed target without retained paths stays awaiting compatible return after startup failure. Recovery of a restoring handoff with authenticated confirmation completes service startup before settling the operation. Reservation cleanup requires a successfully synced terminal handoff. Failed service restarts after supersession or authenticated confirmation preserve the historical installation outcome and the full startup Diagnostic in both the handoff and replacement report; operators recover through the existing service or supervisor. Restored incompatible runners reconcile but remain barred from ordinary work and do not automatically repeat the failed exact target; fresh authorization for a later exact target permits a new operation. Shared server installations remain an operator-only upgrade boundary in both deployment modes. This host-local operation creates no Fleet requests and introduces no reporting surface beyond the existing check-in, runner reads and runner_changed events.

**Installation assessment on trusted check-in.** In both modes, CLI runner startup wires `assessUpgradeInstallation` into `runnerconnect.Connection` only after trusted identification. Subsequent check-ins report `upgrade_installation`: resolved executable, operations root, receipt, assessed build, exact server target, observation time, protected-replacement support and the full refusal Diagnostic, including related evidence and manual recovery. Assessment runs no installer, takes no replacement lock and performs no draining. It resolves the existing aliases, receipts, installer destinations and service/process ownership rules; it does not duplicate them. The protected runner may own its own service and process, but never another runner or a server sharing the installation. Client-only replacement keeps the existing runner guards.

The credential CAS and report recording share the check-in transaction. Substantive report changes use the existing `runner_changed` event and runner index (`runner_id`, NULL `agent`); agent-tool reports continue to use their named-agent scope. Only the newest indexed report is decoded on runner reads, as for agent-tool operation results. Complete Diagnostics stay in that event, and publication uses the existing recipient restriction after commit. No new schema or migration is needed. Repeated identical reports retain the recorded observation, and offline or revoked reads retain it as historical evidence; its target can become stale after a server upgrade. Omitted reports retain the last-known assessment, or record unsupported status if none exists; replacement authorization always requires applicable support in the current check-in. A report for another peer build or server target cannot establish support. Invalid incomplete reports roll back the check-in. `buildstamp.DecideMatch` still owns release eligibility and consent; host support is an additional prerequisite on an authorized decision. The decision remains ephemeral. Equivalent builds require no replacement. Journal settlement, incompatible assignment restrictions, administrator policy and installer consent remain unchanged.

Runner reads distinguish build comparison (`version_compatible`) from live
confirmation (`version_confirmed`). Confirmation requires both the exact
server build and a connected runner stream; disconnect, revocation or server
restart removes confirmation without changing the registry's last running
version or the indexed installation evidence. An offline registration is waiting
for check-in and compatible attachment. `observations_stale`, `connection_state`
and `last_seen_at` describe that wait, including a registration that has never
reported. The complete historical assessment, warnings, refusals and recovery
remain available under the existing visibility and event recipient rules. An
installer result never writes a running version or supplies confirmation.
Waiting is per runner: it neither counts as an upgraded runner nor gates an
independent installation. Returning runners use the authenticated check-in's
current policy, publication lookup and fresh host eligibility evaluation; saved
refusals are evidence, never saved authorization. Legacy or externally managed
installations retain manual recovery through their original installer and
supervisor. Installer consent and operator-only server upgrades still apply;
durable manual authorization remains deferred to STORY-1288/1289.

### A runner's saved service PATH

A remote runner reports, with each setup observation, the PATH its user-service registration saves, read from the registration alone with no entry checked. The server serves it only to a reader who may manage the runner and drops it for everyone else. No other saved variable crosses the connection. Entries are checked only on request, for a manager, through one forwarded read. An edit is previewed and then saved with `confirm`, which is the resulting PATH the preview showed: the runner calculates the edit again and saves it only while it results in exactly that PATH, so an edit saved in between never makes it save a PATH nobody was shown. The runner owns every rule; the server forwards outside any transaction and rechecks the caller's right while the runner answers. A runner that does not answer is a 503 that claims no save.

### Running a registered runner

The commands are in [ADD_RUNNER.md](ADD_RUNNER.md). The rules behind them:

- **The connect link** is one-time and expires. Connect exchanges its grant at `POST /auth/session` over the trusted TLS connection, atomically replacing the grant hash with the runner credential hash; a connect grant cannot authenticate a runner request and carries no operator authority. The link is the approved exception to the no-credential-in-argv rule; session credentials are never command-line arguments or environment variables.
- **The saved connection is the runner's only credential.** With none saved, `runner start` refuses. A flag, environment variable or cached configuration that selects a server other than the paired one is refused before anything starts.
- **Start, stop and the service** act on the runner's own machine and do not go through REST. The runner's pidfile records its start time and boot, so a record from another boot, or a pid another process holds, reads as no runner. The user-service pieces live in `server/internal/usersvc`, which takes a service description and knows nothing of the runner; its preflight refuses, before anything is written, what needs an administrator.
- **One runtime.** The foreground runner uses the same connection, journal, dispatcher and managed stage runtime as the server's local runner.
- **Timers are asked for, not sent.** An assignment carries no timer settings. When a stage starts, its first read (`stage-context`, purpose `dispatch`) answers the project's timers as they are then; the stage keeps them until it ends, and neither side stores them.

### What a runner holds

Under its root a runner keeps a clone per person, project and repository, a checkout per story and, in its state directory, each story's workspace state, run directories and retained consoles. The keys are hashes, so each item gets a note where it is created (`runnerworkspace.Note`) naming its project and its story or origin. Notes are written atomically, and an item with no readable note is never deleted.

**The ownership exchange.** The runner owns the open stories placed on it and the stories whose archive is unfinished, and deletes what it holds of any other. On each connection a per-connection worker names every story its notes name in the check-in's `holds`, and the server (`server/internal/api/runner_ownership.go`) answers each, project by project under a try-lock of the project lifecycle:

- `owned`;
- `not_owned`, with the exact bindings of the runner's copies and whether the story moved to another runner or is finished;
- `unknown` (a held lifecycle lock, a workstream with a live execution, or any failed read), which keeps the items.

For a `not_owned` story the runner takes every checkout exclusion without waiting, stops the story's attempts, and removes each checkout under its exact binding, then its branch unless the close kept it. A moved story keeps everything else. A finished story's departure also fences the story in the dispatcher until the departure ends. What the runner could not delete, and the changes a removal discarded, are kept on disk until a check-in delivers them as cleanup reports; a failed write of those records fails the check-in, so the runner sends them again.

The same exchange covers clones (removed only when their source is gone and no checkout is registered in them), code-map indexes and the delivered files of chat conversations, each named by its note and answered `owned`, `not_owned` or `unknown` the same way.

**When it runs.** On each connection, and again when the event stream sends an `ownership` frame, never on an assignments frame: every check-in publishes `runner_changed`, so an exchange per snapshot would set off the next one without end. The frame is published only once the change is complete and the project lifecycle lock is released: for the runner a story moved off, for a closed story's runner, and for every connected runner once a project is removed or a repository row is deleted. The verb never waits for the runner and nothing is retried; a runner that misses the frame gets a fresh answer when it connects.

## Runner Architecture: Decided Direction

This is the current execution topology. Implementation, test, review, merge gate and PR work, and with them provisioning, breakdown, commit, rebase, conflict resolution, docs updates, story refinement and editing, splitting, Arc proposals, criterion returns and amendment derivation, execute in a separate local or remote runner process, through the same execution code and API boundary, while the server retains workflow authority. Discovery, build-system detection and project description are orchestrated by the server and are not runner stages of a story: for a registered project their agents launch on one runner chosen for the requester, as story-less agent stage calls, and for the add-project wizard they launch on the server unless the wizard names a runner (**Project-describe map-reduce (project add)**). Chat runs each turn on a runner as a story-less agent stage. Solo has one local runner; remote runners are a Team feature. A same-UID local runner is a code boundary, **not a security boundary**. What hashd does when a runner drops out or comes back, and how to connect one: [REMOTE.md](REMOTE.md#runner-guide).

Planning work on a runner uses the same offer, start and receipt lifecycle as any whole stage, with a story-content claim and a placement. The runner prepares detached source views and runs the agents; the server validates and applies the answer. A runner loss cancels the exact planning execution, found by its workflow ID and matched by its placement, and records a retryable story failure when the cancellation wins.

### Authority, placement and checkpoints

Only the server transitions story and workstream state, through Temporal and the FSM. Runners report facts. A recovery checkpoint is a real pushed commit whose remote SHA the server confirms before accepting it with the corresponding FSM transition. Push and database acceptance are not one transaction: recovery reconciles a pushed but unaccepted commit against its recorded attempt.

**Placement is one routing fact:** `(work kind, work ID) -> (runner ID, epoch)`. A story's runner is assigned in the insert that creates the story, chosen for the story's owner from the connected, compatible runners that admit the project's work, and kept through close, reopen and workstream replacement unless explicitly moved. Jobs, requests and results carry the epoch. An explicit move increments it, fences old-holder acceptance and restarts from the last pushed checkpoint. The current placement is also the work's authority to continue on its runner when that runner's access no longer admits it (**Runner Registry**). The server retains accepted SHAs, lineage, verdicts and evidence, not a replica of runner paths, PIDs, indexes or live worktree state.

**The move decides.** The story read serves the eligible runners as `runner_choices`, each with the move's own refusal when it is not usable now, and clients send one move (`POST /stories/{id}/runner`). Whether the story is at a stage boundary is decided only by the move. A move from an offline runner is not held by an attempt that runner still lists: the placement change raises the epoch past the attempt, so a result it later sends is refused as fenced, and nothing is sent to the absent runner. A move asks for confirmation before discarding known unpublished work. A story at `rebasing` is refused: until the rebase lands, the rebased branch exists only in the checkout on its current runner.

**Source.** The runner owns its clone and worktrees and pushes each real micro-commit with an explicit expected-SHA lease, so work branches appear before their PR. hashd neither waits for nor reads customer CI on these pre-PR pushes: its own test stage and merge gate decide. There are no WIP commits of uncommitted stage work, hidden checkpoint refs or server-side checkpoint bundles; a failure before a checkpoint abandons that attempt. A git lease protects a ref from an unexpected overwrite; it is not an epoch fence or proof of FSM acceptance.

For a workstream already linked to a PR, the dispatched provisioning body calls
`runflow.PrepareProvisionWorkstream` to read the recorded source and resolved
target from origin through `runnerworkspace.CurrentOriginCommit`. It reuses the
owner-bound private-ref fetch and commit verification; it requires origin and
never falls back to a local or tracking ref. Initial `base_sha` is the merge base
of those verified commits, using the fork-point calculation shared with reset.
`ProvisionWorkspaceContinuation.CheckoutSHA` carries the source head separately
from that comparison base into `Held.Prepare`. Under the existing story hold and
repository lifecycle lock, preparation creates the local branch at that head
or reattaches the existing checkout, preserving subsequent work. A conflicting
local branch is refused, except for the unused default branch left at the
clone's detached HEAD, which may advance to the verified source head. Git refuses
that update if another checkout holds the branch. PR provisioning bypasses
`claimBranchOnOrigin`, preserving the recorded source and PR identity without a
remote write. Retries keep a recorded base while still reading both origin refs;
required-ref failures use the existing provisioning Diagnostic and Run retry
path. Assignment checks, setup and baseline handling remain on the shared local
and remote runner path in both deployment modes. PR baseline provenance retains
the actual tested source commit when the checkout is clean, independently of
the comparison base. Established local baseline evidence remains reusable;
shared fork-point verdicts and peer waits cannot substitute for source tests.
PR source runs are excluded from baseline-producing peers as well. Baseline
recovery does not compare the current target tip to a PR's fork point or rebase
its source: target movement cannot clear source failures. Named failures keep
the explicit acceptance gate; unparsed retries dispatch provisioning with the
source history and comparison base intact.
`stageProvisionWrite` retains that execution as workstream baseline evidence
without publishing a target test result, including when setup's untracked files
leave `TestedCommit` empty.

### Interrupted resolve undo

The resolve workflow restores interrupted work only with its exact execution claim and original runner placement. The runner checks its own recorded capture steps, HEAD, branch and original commit before aborting. The transition back to `merge_conflicts` and the claim's release commit together; an unconfirmed restore keeps the claim. An ended-run backstop requires an affirmative exact-run closure from Temporal, and both paths require the original runner connected and compatible. After a lost start reply, ownership is recovered only from an exact match of the claim fingerprint kept in the workflow's memo; missing or mismatched evidence leaves ownership held.

### Execution ownership


| Work | Runner | Server |
|---|---|---|
| Provision, setup, detection | Clone/worktree, tool checks, existing setup hook, baseline commands | Placement, configuration, admission/readiness records |
| Planning, chat, breakdown, implementation | Every agent, code intelligence, repository prompt context | Story/plan/turn records, scope claims, approvals |
| Build, test, review, final review, judge | Commands and every review agent, evidence collection | Final verdicts/findings/confidence and currency checks |
| Commit, rebase, conflict resolution, merge gate | Git operations, validation, pushes | Commit intent/lineage, confirmed source and FSM acceptance |
| Merge, archive, managed documents | Required Git operations, docs agents, publication, workspace cleanup | Forge REST operations, API-authoritative document claims, merge/archive records |

REQS and SPEC edits still enter through the central API; runners do not independently accept claims or write the server database. Filesystem checks in FSM guards are admitted runner facts, not git commands inside a database transaction. Agent callbacks use scoped job credentials, not a broad server token. Logs, transcripts, costs and final results return to the server's existing records; intermediate agent frames remain observation, never a replacement final verdict. The server retains a narrow forge REST credential for PR operations and remote SHA confirmation, and runs no git, `gh` or `az` CLI for them.

### The same read API, forwarded

The diff, changes, blob and file operations share one handler implementation (`workreads.Register`), which the runner executes against its worktree. The server authorizes and forwards the same method, path, query and body; there is no translated second API. Uncommitted views require the owning runner. An unassigned story is answered from its recorded commits in the server's repository without a checkout.

- **The request rides the runner's event stream** as a frame carrying ID, placement epoch, method, path, query, headers and body, minus the caller's credentials and hop-by-hop headers, so no operator or agent token reaches a runner. The runner replays it into the same in-process handler and posts the answer back under that ID.
- **The server checks the answer before writing anything to the caller:** it must come from that runner, and the work must still be placed on it at the sent epoch; otherwise the answer is dropped and the caller gets a 409.
- **No eligible online runner means "not available", with the reason.** The server keeps no saved diff or file responses and has no stale-response fallback or bare mirror. The offline marker on every surface derives from one server field; clients do not infer availability from contact timestamps. Offline mutations are refused and offer an explicit move; there is no durable queue of pending mutation intents.
- **The runner initiates the connection,** using its runner credential and the hashd CA saved at pairing. There is no direct server-to-runner connection and no second forwarding protocol. The contract is request and response only.

### Liveness and versions

Connection loss does not change placement. Stories wait, visibly offline; a partitioned runner may keep working. Its results count if placement has not moved; the epoch rejects them if it has. There is no automatic reassignment, grace timer or runner self-fence. A Run's stage keeps running through an outage; merges outside a Run, planning sections and amendment derivation stop on runner loss. A call a stage makes while the runner knows it is disconnected waits for the next connection and is then sent once; a call already sent when the connection fails is not sent again.

The runner reconnects on one fixed schedule, reset by a successful connection; a credential rejection or a release-version mismatch stops reconnection with a diagnostic. Dead connections are detected by Go's default TCP keepalive; there is no application heartbeat or detection timer of hashd's own.

Server, runner and clients must use the **same release version**. A mismatch names which side needs updating. There is no separate protocol number, N-1 compatibility window, retained legacy fields or capability negotiation.

**Runner replacement protection.** A trusted incompatible check-in takes a standing replacement hold on `runnerconnect.Dispatcher` before processing settlement receipts or reporting the mismatch, regardless of whether `release_match` authorizes replacement. Assigned whole stages (`launchArm`) and forwarded agent stages (`serveAgentStage`) share its mutex-protected admission counter with harness maintenance. Replacement holds release independently of one another and of harness holds; connection-scoped harness release never removes replacement protection. Admitted stages keep their original build, deadlines, server calls and execution-specific cancellation. Forwarded admission lasts through response upload, handler completion and process-owner release; assigned admission includes ordinary result delivery and cleanup. Heartbeat and ownership mismatch exits are deferred while admitted stages use the existing open stream, before stream cancellation, request shutdown or dispatcher shutdown can interrupt them. Other trust failures and actual disconnects retain their existing behavior; no incompatible attachment or disconnected-draining contract is introduced.

`Connection.PrepareReplacement` takes its own hold, awaits draining and performs a fresh authenticated check-in with journal settlement. Any journal problem, undelivered result or unsettled execution withholds replacement permission with a complete Diagnostic and recovery guidance. An authenticated upload refusal confirming the caller is gone withdraws only that execution, waits for its handler and owner release, and does not latch a delivery failure against later replacement. Uncertain delivery still withholds permission. Fresh check-in credential and certificate refusals retain their complete Diagnostic and the CLI's existing trust recovery. At the installer gate the runner first sends its freshly assessed installation through that authenticated check-in, so an installation refusal reaches durable reporting before a local ownership guard can return. The server evaluates consent under the credential CAS and records the complete `upgrade_installation.replacement_refusal` through the existing indexed installation event and post-commit recipient-filtered publication. This refusal is historical evidence, never saved permission; host support and its own `diagnostic` remain separate. An omitted host assessment retains the last observation but withholds fresh permission with an explicit unsupported-assessment refusal. Supplied `replacement_refusal` is ignored: only the authenticated server decision owns it. Identical reports and refusals add no heartbeat history, while a changed policy or installation retains the new complete recovery even for an offline reader. No additional table or migration is needed. The CLI consumes this runner decision, including applicable outstanding maintenance authorization, and rechecks protection and authorization for the same exact target at the existing installer's gate. Installation ownership, release eligibility and service guards in `upgrade.go` remain authoritative; protection is no override for an installation shared with a running service. A refusal leaves the standing mismatch hold intact until compatible attachment or process exit. Cluster upgrades drain and upgrade the cluster together (docs/REMOTE.md, "Upgrade a server and its runners").

Compatible return goes through `Connection.connect`: journal settlement precedes attachment, and only an opened compatible stream releases that connection's standing mismatch hold. Check-in alone, including one followed by a failed attachment, cannot reopen admission. The dispatcher binds its latest saved listing to the opened stream and reconsiders it; independent replacement holds and harness maintenance still gate new stages. Server-side runner-return releases continue through the existing hold gate, so failed releases retry on reconnect and remaining restart holds keep queued work held. Finished-result delivery retains its separate connection lifetime and retries through `Attempts.deliverWholeResult`, preserving execution identity, artifact evidence, lost-acknowledgment reconciliation and durable fencing. A delivery attached to a lost stream waits for compatible return; if its earlier upload is still exiting, its join reconsiders the newer listing. Completed stages never execute again. Saved result redelivery does not hold stage draining open, while an unconfirmed result or settlement continues to refuse replacement. Assignment owners remain authoritative for settlement and exactly-once result consumption.

### Public Web URL

`web.public_url` is hashd's public Web URL: where people reach the Web UI, apart from the address hashd-web listens on. It is a system-only setting, validated as an absolute http(s) URL with no query, fragment or credentials. Links hashd writes into other systems (a tracker story's link, a Slack alert's link) are built from it as-is. While it is localhost or a loopback address no link is written.

### Runner transfer bound

`runners.transfer_max_bytes` is one system-only operator value that bounds the agent transfers between a runner and the server, in both directions, and nothing else. It is read at server startup, so a change needs a restart. Zero never means unbounded: an unset bound refuses.

| Transfer | Direction | Over the bound |
|---|---|---|
| Agent assignment offer (the encoded stage input, prompt included) | server to runner | the offer is refused and nothing is stored |
| Agent evidence files | server to runner | the launch is refused, never truncated |
| Agent record delivery (one invocation's transcript and attempt facts) | runner to server | 413; nothing is kept |
| Agent result body | runner to server | 413; nothing is recorded |

One value bounds all four, so evidence a runner is given fits under the bound its records and result are held to. Each check covers only its own body: an offer that passed near the bound can still leave a record that is refused. Non-agent results, artifacts and live output have their own limits (a fixed small limit, and the per-slot size the server chooses at offer time), unrelated to this value.

### Price overrides

Cost capture, its records and its report contract: [design/cost-capture.md](design/cost-capture.md). `pricing.overrides` is a system-only setting holding exact per-model contracted token rates, with optional fast-mode rates and an optional `regional_uplift` (a multiplier by reported processing location), applied before the built-in price catalogue; a matched part is priced from the contract's own terms only, never the catalogue's premiums. Reads and writes are restricted to server administrators. It is the one list key `PUT /config` accepts, validated as a whole and replacing any stored list, because a remote administrator cannot edit the server host's file.

### Local-proxy rack rates

Endpoint classification follows the effective launch environment and declared launch arguments (including Codex's `openai_base_url` override), not the presence of a registered `base_url`. Direct personal API-key and Claude OAuth-proxy gateway calls retain their model, tokens and owner attribution, but clear the native billing provider and discard the harness's native reported price with `custom_endpoint_provider_unresolved`. Runner capture carries the same costrecord endpoint evidence to server-side pricing; credential delivery and shared-key forwarding remain distinct. Native endpoints and Bedrock retain their existing accounting.

`pricing.rack_rate_proxies` is a system-only sibling of `pricing.overrides`. Each entry names a proxy (a Codex `model_provider` id or an exact base URL), an optional `agent` on a `base_url` entry (the call's recorded agent, matched exactly, so harnesses sharing one URL are priced apart: one unqualified entry per URL, or one entry per agent), and the first-party provider whose catalogue rates apply. A call through a listed proxy keeps its model and tokens and is priced from the catalogue as an estimate, never as a reported figure; a call through an unlisted proxy stays unpriced with its reason.

### Lost resumes with no use

One rule (`agents.recordedCall`) decides whether a call is recorded, before a local write and before a runner sends its attempt: a resume that lost its session (`session_not_found`) with every token counter, raw total, part counter and reported or selected dollar absent or zero records no agent call and no cost rows. Any other evidence keeps it, and its transcript, attempts and logs are kept either way. Deferred recording applies the rule to a stage's last capture alone, the one the stage's classification describes. A reported figure is an ordinary reported call whatever basis it was stored with; a reported $0 is a known $0.

### Unpriced reasons

Every reason the pricing code records is one of a closed set of kinds with typed arguments (`server/internal/agents/cost_reasons.go`), formatted into text once where the capture builds the record. A kind that existed before keeps its stored text, so historical rows group as before.

### Cost makeup

Every served cost figure carries a `makeup` the server decides once: three buckets, `reported` (the agent's amounts), `estimated` (calls at list rates, partial ones included) and `no_rate` (unpriced, partial, not-captured and unreadable calls, with their reasons), which overlap on partial calls and are never summed. Its `lines` are the plain summary, each call once: reported, estimated (complete calls) and incomplete, with the partial calls' dollars once as the incomplete line's known subtotal. The approximate mark is set by `estimated` or `no_rate` calls, never by reported calls alone. Web Reports, TUI Reports, `hashd cost` and `hashd show --stats` render the served mark and lines verbatim.

## Project Commands And Build Side Effects

**Command occurrences.** The project-side `commandcursor` store records a runner command's immutable reservation and consumption receipt. Consumption and an optional owning-workflow FSM exit share one project database transaction; runner authorization and evidence acceptance remain in the system database ([the assignment contract](design/runner-assignment-contract.md)).

- **What ends a running stage's authority.** A running stage's result counts unless its story was cancelled, reset, replanned, rejected, closed or reopened, its requirements were edited, a merge or resolve started, or its PR was merged or closed on the forge. A cancellation is recorded against the exact execution before the engine call; each of the others advances the workstream's command generation in its own write. The workstream's status and the branch head are not part of ownership: a result that depends on the head is judged where it is used.
- **A displaced stage is told why.** A whole stage whose workstream's generation, branch or placement moved while it ran has its result refused with a Diagnostic naming the change and the retry step, and its owning workflow is woken to read that refusal instead of waiting for the stage's deadline. A late result is evidence only, and replay of a consumed receipt adds no transition or event.
- **A stage with no record ends failed, not pending.** When a runner reports an attempt whose assignment the server no longer has, the server verifies the report against its own records (the runner's identity, the project and workstream, the run claim, the placement) and wakes the owning workflow, which ends the stage on that fact.

**Request retry.** A runner request is sent again exactly when the server's Diagnostic answering it carries a transient catalogue code (`runner.request_not_applied`), which the server stamps only where it refused the whole request before applying any of it. No HTTP status or source string takes part, and an answer with no server Diagnostic is not replayed. This is whole-request retry on the existing reconnect schedule, not resumable upload.

**Result delivery.** A finished stage's artifacts and its result envelope are saved in the runner's journal, with a canonical digest, before the first upload. Delivery then uploads the saved bytes and submits the saved envelope; it never reconstructs them. The dispatcher retries on the reconnect schedule and recovers pending entries after a reconnect or runner restart without executing stage code. An identical accepted result recovers its receipt, and only a verified durable acceptance releases the local copies. Execution fences remain authoritative: a fenced result keeps its evidence and its refusal.

**Execution settlement.** Whole-stage settlement uses the runner journal and the check-in. Before the start call, a custody record binds the execution reference, a launch nonce, the process incarnation, the machine, the journal's filesystem identity and the boot. The start receipt is persisted before the workspace is entered, and an ambiguous response is reconciled without executing again. A cleanup observation is written only after the invocation returns through all cleanup. The server validates every binding under the authenticated runner identity and writes an append-only settlement; assignment outcomes and command cursors are untouched. Settling an attempt whose holder died needs proof (**Runner Registry**, settling the stage journal): unreadable platform identity, copied state or a failed kill refuses settlement with a Diagnostic, and no PID scan, new deadline or stage retry is introduced.

**One entry point for project commands.** Every project command (build, test, fast check, merge-gate and post-rebase verification, required checks, the baseline) runs through `mergeflow.RunProjectCommand`, which delegates process execution to `commandexec.Run` and collects evidence before applying cleanup.

**Side-effect policy.** A repo's `build_side_effects` policy (`restore`, `clean`, `ignore`: worktree-relative git pathspec globs on the repository row) is applied after each run from a status taken before it. A tracked `restore` path the command changed from clean is restored to HEAD; an untracked `clean` path it created is removed; a `restore` path already dirty before the command is never touched and is reported. What the policy did is one `build_side_effects` timeline row. `mergeflow.StageWorktree` is the one staging function and never stages a policy path; an edited `restore` path parks the human commit gate in every autonomy mode.

**Setup artifacts.** Paths a setup hook newly leaves untracked are recorded in that worktree's own git metadata, so a sibling or rebuilt checkout cannot inherit old ownership. Repair admission, dirty checks and staging exclude them only while untracked. A missing receipt exempts nothing, and no repository ignore file is edited.

**The project environment.** Every agent stage, project command, workspace hook and browser app launch runs with the project environment: one table, `project_env`, read for a launch by one function (`projectenv.Store.Resolve`), which resolves the scope's entries (the project's, with the target repo's over them by name) for the work owner. The `/projects/{name}/env` routes are the table's only writers. A runner's stage asks the server once and holds the answer for that stage. A worker started without a resolver binds a source that refuses, so a launch never runs without its entries.

- Secret and credential values reach a child as environment values or, for an as-file entry, as the path of a read-only file written for that one launch and removed when it ends.
- Every secret and credential value is replaced by `[REDACTED]` in a project command's and a hook's output and evidence, including a value split across writes; an agent's output is not scrubbed.
- An environment that cannot be had refuses the launch before anything starts, with a Diagnostic that reaches the work's durable failure record.
- The environment's digest keys the launch's verdict (**Verification and the test verdict cache**) and is carried with a failed run into its re-run and comparisons, which each run only under the same digest.

## Logging And Transcripts

The Go agent runner captures stdout and stderr in stage logs and writes attempt blobs containing the prompt, output and execution metadata. `agent_calls` stores agent and model, timing, reported token usage, an immutable calculated cost snapshot, and the person the call acted for; for a call a remote runner ran, that person is the owner the server issued with the assignment, never one the runner reports. Cost collection and pricing provenance are in [Cost Capture](design/cost-capture.md). Log, blob and agent-call persistence failures warn rather than guarantee capture. Agent prompts use stdin, not prompt-sized command-line arguments.

Story and run transcript entries use the `transcripts` table, separate from `events`. Entries written through `transcriptstore` retain bounded inline content and a full-content blob. The server exposes transcript and event reads over REST.

**Paged reads.** `GET /stories/{id}/transcripts` returns the whole array unless a paging parameter is named. Pages use the shared read-only pool and one snapshot, and select entries by indexed key before loading their evidence. Cursors keep the stored `(created_at, id)` order, and a separate insertion-ID cursor catches late timestamps. Deletes, corrections and run-log retirement invalidate held cursors and return the newest page with `reset=true`.

**Run directories are deleted when a story ends.** When a story closes (implemented or abandoned), the run directories of its workstreams are deleted, by the close or by the periodic sweep, deciding by story state only. The one file kept is a transcript blob whose row holds its content shortened: it is the only full copy.

- **The retirement record comes first.** Before the first file goes, the pruner writes the run's `run_logs_retired` event row. That record governs every server read of the run's directory, over whatever files an interrupted prune left: a retired run's read reports its Diagnostic (source `run.logs_retired`, naming the story, its closing state and the retirement date, never a path) instead of a bare not-found.
- **The close-time prune is best-effort.** It runs after the closing transition commits and after the closing operation is done with the directories. A failure or a skip is logged and never fails, undoes or delays the transition; the sweep finishes what it leaves. After a merge it runs as its own activity once the archive succeeds.
- **The sweep** is a leg of every housekeeping sweep, visits a bounded window of closed stories' workstreams per pass, and hands each to the same pruner. It never touches an open story's runs, a workstream with a workflow in flight (an unreadable liveness counts as in flight), or a directory no run names.
- **Served records are rewritten on read.** Where a served standing record or gate cites a path under a retired run's directory, the server replaces it with the retirement fact; the stored record keeps its path. Transcript rows are served whole with `logs_retired` beside them.

**Archived transcripts can expire by age.** `retention.archived_transcript_days` set above zero adds a housekeeping leg that deletes the transcript rows of terminal stories that ended more than that many days ago, except rows a lineage capture links or another open story cites. Per story it takes the project lifecycle lock and admission, re-checks the story's state under them, and deletes the rows in one write whose condition repeats that state, so a story reopened in between keeps its rows. Blobs are removed only after that write commits. Story, workstream, run, event and lineage rows and the cost rows stay, so cost is unchanged. Story-less rows never expire.

## Reporting

The shared reporting design, including the durable records reports draw on, is in [docs/design/reporting/README.md](design/reporting/README.md). Report times are stored as epoch nanoseconds ([implementation.md](design/reporting/implementation.md#epoch-cutover-indexes-and-retirements)).

### Lifecycle records

Lifecycle instants use nullable INTEGER epoch nanoseconds. A NULL endpoint means no recorded instant, not zero or the time a reader asked. A story's start is its first owned planning-slot acquisition and survives retries; terminal story transitions stamp its end, and a nonterminal transition clears it.

`microcommits` records each planned or FIX item independently of the Markdown plan, which remains the authored specification. The plan's accepted write and the item's membership and completion records share one database transaction (`RecordWorkstreamPlanCAS`). An ordinary edit retains identity; an explicit replan retires its replaced tail and reuses no retired row, even when an authored commit label repeats. Plan-carrying FSM transitions check external guards before their write transaction; recording lifecycle facts must not move those checks under the database write lock.

`stage_executions` keeps occupancy endpoints and runner process endpoints as separate columns on the occurrence. Agent accounting remains in `agent_calls`, attributed by a nullable `stage_execution_id` rather than duplicated totals. Parent and child stage intervals overlap and must not be summed as disjoint work. No historical duration is inferred from update timestamps: an execution whose start is unknown records its accepted end without inventing an earlier instant.

### Activity report facts

Activity and workstream stage reports read event headers plus `event_activity_facts`, one child row for each `stage_changed`, `command_consumed` and `run_closed_externally` event. Event payloads remain the full evidence for detail reads; report queries neither fetch nor parse them. `db.Queries.RecordEvent` stores the event and its facts atomically, using the same decoder for typed and generic event writers. An observed cursor on a fact is an immutable evidence snapshot, not an authority link, so deleting the cursor does not change a historical report.

### Recorded line counts

Line counts are recorded at two points: per micro-commit when the commit stage lands its commit (`microcommit_lines`), and per story when the merge archive moves it to implemented, in the same story-content write that stamps `implemented_at`. Reports' lines figure comes only from these stored values: the Reports read runs no git.

## Traces

Each hashd process records spans of its own operations with the OpenTelemetry Go SDK (`server/internal/tracing`): it writes them to local trace files, and sends them off the machine only to an OTLP collector the operator sets.

What is spanned, each at its one chokepoint: HTTP requests (and the forwarded reads a runner answers), agent stages, configured build and test commands, SQL statements, git subprocesses, forge operations, and Temporal client calls and activities. Event streams are not spanned.

- **Span names are bounded operation names,** never raw paths, arguments or SQL text, so a summary groups them meaningfully. A failed span's cause is the whole error the traced call returns, with that call's own credential redaction, and never a command's console.
- **Trace files are NDJSON,** one span per line: the server's under `<ops>/traces/`, a runner's under its own storage root. Each process rotates a bounded set of files; the oldest file is the only loss.
- **Every span is recorded, but not every span is kept:** a failed span, a slow span and a span carrying an event are always kept; any other is kept by a fixed sampling of its span id. A kept span is handed to the file writer through a queue, so a traced call never waits on the file.
- **A warning or error logged with a span's context** becomes an event on that span; the record is still logged exactly as before.
- **One summary.** `GET /traces/summary` reads the server's and the local runner's trace files and groups spans by name by default, unchanged for CLI, Web and TUI consumers in solo and team modes. `hashd trace summary --runner <id-or-unique-name>` sends the optional `runner` query parameter to read only that visible runner's trace files, rotated files included. Every explicit selection, including local, uses the runner's forwarding stream and returns the complete summary on demand. Unknown or hidden, ambiguous, revoked, blank or disconnected selections are refused with a Diagnostic; read or incomplete-delivery failures never fall back to combined or partial figures.

### OTLP export

Three system settings name the OTLP HTTP endpoints hashd exports its own telemetry to, one each for traces, metrics and logs. Each is unset by default, and an unset signal is sent nowhere. The server reads them once at start, so a change applies when hashd restarts.

- The trace export carries the spans the trace files keep, by the same keep rule, so the collector and the files agree. The metrics export carries per-span-name counts and durations from every span that ends, so they are exact rather than sampled; no Go runtime, host or library metric is sent. The logs export carries the process's log lines.
- The local runner exports through the server's settings, handed to it on the child's stdin after the credential, never in its environment or argv, so no agent or command it launches sees them. Remote runners export nothing.
- `OTEL_EXPORTER_OTLP_*` environment variables never enable, redirect or reconfigure export: the exporters post to the configured URL exactly as written and never follow a redirect.
- A collector that is slow or down never slows a traced call or grows the process's memory without limit: each signal's export holds a bounded backlog. What cannot be delivered is dropped, never retried, and reported in the process's log. The local trace files are written the same whether export is on, off or failing.

## Resource monitor

`GET /diagnostics/resources/stream` (`api/resources_stream.go`) is a server-sent events stream of what hashd's own processes on the server's machine cost, one sample per second. It is on neither the internal token's allowlist nor a run token's scope, so a spawned agent cannot read it.

- **Watch-only and in memory.** The sampler (`server/internal/resmon`) runs inside hashd-server, with no helper process, and only while at least one stream is open. Samples are kept in memory only: no database row, no event, no bus publish, no file. The last hour of samples backs `GET /diagnostics/resources/timeline`; reading the timeline starts no sampling, so stretches nobody watched are gaps, and a restart starts the history over.
- **Four groups.** The hashd server, Temporal, the runner and the running stories. The first three are process trees under three roots, and each process counts with its nearest root ancestor. The stories group is every process whose cgroup is a `procgroup` launch scope of one of this install's running owners; membership follows the process's own cgroup, not its ancestors', so a process counts with its story even after it has left the tree it was launched in. Without systemd user scopes there is no stories group, and those processes count with the tree they descend from.
- **Null is unknown.** Every figure is nullable: a group's figure is null when any of its processes' counters could not be read, a total is null when any group's is, and a "while observed" figure stays null for the rest of the run once any contribution to it was unknown. None is ever written as 0 or a partial sum.
- **A process is its pid and start time,** so a new process at an old pid gets neither the old one's readings nor its children's. An exited process's CPU and I/O are taken to be with its nearest measured ancestor still alive, so a tool that exits between samples counts once. A process group killed whole can leave an interval reading low or unknown; this is a limit of the kernel's accounting, accepted by the design.
- **Each frame also carries** the state of the machine itself (`host`: load, pressure, free disk on the ops root, thermal state, with no threshold of hashd's own), the sampler's report on its own work (`collection`), the live process tree (`processes`) and what each hashd operation read and wrote (`application_io`, counted in memory at the chokepoints the trace spans use, independent of span sampling).
- **A runner's machine.** `?runner=<runner id>` streams that runner's machine in the same frames. The runner samples itself only while the server asks, and the server asks only while someone watches that runner. Nothing is persisted for a runner's figures, and the asks are not traced.

The Web and the TUI show the stream under Settings > Diagnostics and hold it open only while the section is visible. The TUI's shared Diagnostics screen (Settings and `/auth`) opens on the server each time; `m` offers the server and every viewer-visible non-local runner, including disconnected runners, in a paged keyboard choice. Runner-list failures leave the server usable and show the complete Diagnostic. A built-in runner startup failure appears on the server choice and in the report; when the local runner is not listed, the production doctor supplies it.

Changing machines closes the previous stream and clears Resource monitor, Host and collection, Live processes and Application I/O together, preserving scroll position. Only the active stream may update those sections. Runner frames omit absent server and Temporal groups; a disconnected runner shows its last-seen time (or never), and a failed read shows its complete Diagnostic instead of figures. Healthy samples on the same stream restore the figures. A refusal, transport failure or clean stream termination clears the figures without reconnecting or falling back; machine selection remains available. Unmounting closes the active stream.

The TUI report, Traces and OpenTelemetry export stay server-scoped. Its Resource timeline is server-only: a notice replaces it while viewing a runner, late reads cannot overwrite that notice or a newer selection, and returning to the server reads the timeline again. Live selection is session-local and does not add runner history.

## Diagnostics

User-facing errors use the structured Diagnostic shape on both the Go and Python sides: a clear title, an optional cause, the subsystem source, and concrete next steps. The grammar is in [ERROR_GRAMMAR.md](ERROR_GRAMMAR.md). Do not introduce parallel user-visible error formats, and do not teach a client to search `data`: extend the Diagnostic construction path.

**The originating Diagnostic travels whole.** A failure keeps its originating Diagnostic from where it happened to where it is stored and read: across the runner boundary, across Temporal activities and into the durable record. A wrapper adds facts or recovery steps to a copy; it does not replace the title or infer control from the message. Independent failures keep the first Diagnostic and append the others to its `related` list.

**One codec across Temporal.** `internal/temporal/diagnosticcodec` owns the versioned application-error details codec. Diagnostic content and control evidence (retry class, cancellation, ownership, runner loss) are separate envelope fields: application types, retryability and cancellation keep their own semantics and are never inferred from a Diagnostic's title. A missing Diagnostic on a migrated failure family is an explicit `hashd.untyped_failure` bug, and malformed versioned details are a `hashd.diagnostic_encoding` bug; neither silently degrades to a generic stage failure. Evidence crosses activity hops through a numeric-preserving JSON decoder, so integers do not round. Historical detail layouts remain readable.

**A client's undecodable answer** is reported as a client/server build mismatch; a body that ended early or did not arrive in time is reported as a connection failure whose outcome is unknown.

### Planner Temporal failures

Criterion returns dispatch the existing `edit:{project}:{number}` workflow with
`AgentStage = pm_criterion_return`; ordinary edits use `pm_edit`.
`EditInput` and `PMSectionInput` carry this invocation identity separately from
`EditStage`, the story lifecycle state. The selected stage controls assigned-runner
sign-in, credentials, timeouts, assignment and answer lookup, sequencing, killed
session recovery and replacement attempts. Resume calls use its `_resume` variant;
`agents.RunStageWithOptions` retains ownership of live records, events, logs,
transcripts, attempt provenance, usage and cost on local and remote runners.
Reservation, approval, recorded criterion outcomes and the merge fallback remain
owned by the existing edit and merge paths.

Planning and edit attempts use the shared codec. The planner's application-error types still control timeout, retryability, ownership loss and the REQS write interval. The workflow carries the decoded Diagnostic into the failure input, and PM finalization writes it unchanged to the canonical operation record, with registered story retry, edit and show templates appended as recovery.

### Archive failure transport

An archive's stopping outcome carries its originating Diagnostic through the shared runner error shape and codec. Archive retry class, the captured-output reference and the already-recorded marker are separate metadata. `MergeStopParams.Diagnostic` is authoritative when present and is stored under the canonical `diagnostic` key; row identity, retry class and retirement metadata stay outside it.

**Where the archive writes.** The archive updates SPEC on the branch the work landed on, unless `spec_repo` names a repository, in which case SPEC is delivered separately to that repository's default branch, and it writes REQS on the REQS repository's default branch. The server resolves both destinations once and sends them to the runner with where each came from; a runner's own config read never supplies them. A missing branch fails with a typed Diagnostic naming the repository, the branch, its source and the setting to change. A separately delivered SPEC can go by pull request (`spec_delivery`), on a deterministic story branch that hashd replaces only while every commit on it is a SPEC update it recorded. The checkpoint names what is owed but authorizes nothing: if `spec_repo` changes after registration, the archive stops before acquiring any destination or its credentials, and resumes without generating SPEC again once the setting is restored.

**Local completion before delivery.** `mergeflow.runArchiveWorkstream` finishes the archive locally before it delivers documentation: SPEC is generated and checkpointed, REQS is burned, each destination is committed, and then the story is finalized and the implementation worktree removed, each step checkpointed in the archive state so a replay resumes. Delivery follows. A conflicting prepared commit is regenerated inside the lock, once per destination. A delivery failure returns its Diagnostic and keeps the prepared worktrees, commit records and refs; the `completed` archive event is recorded only after delivery, so an outstanding publication stays an archive-failure stop (WF.md, **Unfinished archive**).

### Resolve and Arc failure transport

Resolve runner stops and Arc planning and decision faults carry their originating Diagnostic through the same shapes and codec. The resolve rollback snapshots the Diagnostic before its side effects and records it canonically in the operation result. Arc failure, decision and source-edit records have dedicated Diagnostic columns served by one validated reader; a present invalid value logs an error and is omitted, and the reader never repairs it or invents a fallback. `CurrentErrors` selects the effective attempt by the existing Arc rule: a failed revision replaces the target's errors, and cancelling the revision restores them.

### Proposal continuation failures

Arc automatic approval and plan-split stage failures carry service failures through the shared codec and record the source Diagnostic after the existing retries are exhausted. If recording also fails, the workflow returns the original Diagnostic with the write fault as related content. A failed automatic acceptance does not undo the stored proposal or turn it into a retried planning attempt.

### Size-offer continuation failures

A completed planning or edit result remains successful when taking its size offer fails. The take and its record are separate activities, so retrying the writer never repeats an action that may have consumed the offer. An Arc request that reserved the offer but failed, was unconfirmed or was cancelled is a failed outcome whose reservation still means "do not retry the take".

### Arc child-release Diagnostics

The approved Arc operation stores each child's Diagnostic beside its release status. A repeated release keeps an earlier failure while the child still stands failed; a later released, waiting or draft verdict clears it. Release results are collected in one activity and recorded in another, so Temporal history retains the collected result before a record write retries. A release failure never rolls back an approved Arc. Each failed child projects as its own standing record, with a `record_id` keeping two children distinct even when their wording is identical.

### Planning-dispatch failure records

A `draft_failed` story retains its own standing error and its retry, edit and close actions, and does not gate planning for other stories. The dependency handoff records the originating Diagnostic on the child as a story-scoped planning operation result. The existing markers still own control: a proven dispatch refusal moves the child to `draft_failed`, an already-running planner records no failure, and an unconfirmed start leaves the child where it is and records the uncertainty.

### Durable Diagnostics

An existing `runs.data.diagnostic` is the originating Diagnostic, not a source of three strings for a replacement. Run identity, standing kind and timestamps stay on the surrounding record.

- **Advice that does not apply is withheld on read.** A human-gate park writes its run row before transitioning the workstream. If that transition did not land, the read withholds the recorded help and next steps; the durable original is not modified.
- **An invalid stored Diagnostic** logs an error with its run ID and is omitted from that read. It does not become a synthesized error, borrow an older event, or trigger a repair.
- **Emitters reject unencodable payloads** before inserting or publishing. They never record a partial failure by dropping caller data.

### Recovery command templates

The failure catalogue's `internal/failure/next_steps.go` owns the registered CLI command templates. Command paths and flag names are fixed; placeholders supply values only, and values never contain credentials. A missing required value displays a quoted `<parameter>` for the operator to fill in; it is not a dispatchable action.

Error sites supply a template key and named values to `diagnostic.WithNextSteps`; the catalogue generates the shell-quoted command and its wording. A contract test validates every template against the real command tree. `Diagnostic.Data.next_steps` stores the ordered invocations, each associated with its generated entry in `Help`, and an error states how its own steps relate (a sequence, a choice, a command with a note). The Go CLI, the Python CLI, the TUI and the Web render the same layout from the same fields. Advice does not grant execution permission: an action still goes through the normal endpoint and FSM guards.

### Diagnostic regression ratchet

The production-Go guard in `internal/diagnostic/ratchet_test.go` rejects new error-flattening, filtered-Diagnostic and handwritten command-help sites. Its legacy inventory is a multiset of exact expression fingerprints, so line shifts do not matter and an additional identical occurrence still counts as new. Removed sites must be pruned so their old allowances cannot admit a regression. No blanket exception covers a type, function or package. It is a syntax guard that supplements the failure matrix (`tests/fixtures/failures/README.md`).

### Diagnostic records

`fsm.CurrentError` embeds `diagnostic.Diagnostic`. `detail` is the recorded reason and `explanation` a distinct underlying report; `help` is recorded advice, `facts` is server-composed supporting evidence, and `output_tail` holds captured output separately. `output_transcript_id` names an existing transcript record; it is neither a copied blob nor a URL. An invalid reference or a failed capture is explicit evidence status, never an empty successful lookup. Supporting facts come from recorded fields, independently of authored prose.

The family constructors and `normalizeCurrentError` (`server/internal/api/current_errors.go`, `current_error_diagnostic.go`) own the interpretation of historical payloads. `current_errors` versus `current_notices` remains the authoritative fault and notice split. Full `GET /events/{id}` reads add the `diagnostic` through the same adapter and carry the whole stored content; snapshot reads apply their presentation bounds.


| Producer family | Durable authority | Current selection | Rendering |
|---|---|---|---|
| Review findings | Review decision, findings, review/run/microcommit IDs | Latest applicable review and FSM gate | Dedicated review surfaces; normalized standing content |
| Clarifications | Question, context, urgency, answer state | Pending blocking clarification and FSM state | Existing answer controls; normalized content |
| Provision/baseline failures | Workstream provisioning fields | Provisioning FSM state | Existing dedicated views; normalized content |
| Run/stage/deadline failures | Run row and failure events; transcript evidence | Current run and FSM; existing timeout-row dedupe | Dedicated run view; typed standing diagnostic |
| Operation outcomes | `EmitOperationResult` event and existing evidence | Shared per-operation selection and retirement rules | Existing operation-record panels and standing lists |
| Story operation outcomes | Planning/edit/split events | Story-scoped existing selector | Story faults; linked-workstream composition stays unchanged |
| Synchronous refusals | `diagnostic.New/Errorf` through `apiErrForDiag` | Request outcome, not automatically a standing record | Existing Huma `errors[].value` Diagnostic |

CLI, TUI, Web and Telegram share diagnostic meaning; escaping, layout and transport-specific summaries are presentation.

**Operator controls come from server rows.** Workstream command controls consume the rows built by `workstreamOperatorActions` and `withRunAvailability`; clients render those decisions and labels. Internal FSM transitions do not advertise operator actions. Availability permits an attempt: required inputs, credentials, live repository checks and a race after the read may still refuse it. Tests vary server rows across every canonical state and compare endpoint acceptance with the rows.

- At `final_review_with_concerns` the decisions are Merge anyway, Reject (carry the concerns into a FIX) and Approve. Approve dispatches a run continuation carrying the approved review, which enters the merge gate with no fix commit and no second final-review call. While any finding is open the row carries a confirmation, and a confirmed approve records one ruling per open finding as the continuation's first write, so the approval survives a handler that fails after the dispatch.
- While a PR watch's closed-PR condition stands, Rework, Close the story, Abandon, Replan and Reset are the only available decisions. The accepted decision retires the condition in its own transaction and keeps the historical closure evidence.
- Open on a closed workstream moves it back to `active` in one write, clearing close metadata and advancing the command generation, without creating or inspecting a server checkout.

### Git subprocess failure reporting

A failed `git` invocation reports **both** streams and keeps the **last 32KB** of the combined output, discarding whatever comes before that. State it that way in code and comments ("keep the last 32KB", not "truncate from the front/end", which reads both ways).

- **Keep both streams.** A failure path that reads only one keeps the wrong half about half the time: tools split arbitrarily between stdout and stderr.
- **Bound the combined output at the tail.** The reason a build failed is at the bottom: the failing phase, the compiler line, the rejected ref.

This is scoped to git subprocesses. Agent output has its own rule: all of it logged, never swallowed, always through a log path.

**A fetch that lost the tracking ref's lock is run again.** Every worktree of a runner's managed clone shares the remote-tracking refs, so a story fetching its base can collide with another writer of that ref. `mergeflow.RunRemoteGitOn`, which every network git call goes through, runs a fetch or pull that failed with exactly git's "cannot lock ref" again under the shared backoff. A fetch is idempotent, and the race fails a pull in its fetch, before anything is merged or rebased.

### Standing-record command lists

A surface that renders standing records offers one command list, not two: the records' recorded `help` first, in record order, then the state-derived next steps (`hashd show` composes them in `server/internal/cli/show.go`).

- **Recorded entries stand as written.** They are never reworded, reordered within their record, or dropped for length: a deadline raise command, usage-limit guidance and an agent re-authentication step are what the operator types. A command the records already offered is not repeated by the state-derived half; matching is on the command text alone, so the record's description stands.
- **Composition adds advice, never a verb.** Availability stays with the FSM `available_actions` guards.
- **While work is in flight the records' help is not offered.** A record is the last attempt's outcome and nothing retires it at dispatch, so its command is the operation already running. The server serves the answer once, as the snapshot's `work_in_flight` and `steps_withheld`, following `runtime_status` after the waits are read; a probe that cannot answer counts as in flight. The records still render.
- **A row says what it is not showing.** A record that recorded no help, or whose help is withheld, or that carries more than the row prints, names the existing read of the whole record, `hashd show <id> --project <name> --details`, never invented recovery advice and never a path on the server's filesystem. The project is always named, because an omitted one resolves differently in another shell.

The merge gate's base-red stop is built once (`mergeflow.MergeGateBaseRedDiagnostic`) and reaches every surface through this standing-record path, rendering each recorded go-anyway refusal without re-evaluating eligibility.

### Action refusals

An action refusal renders the full Diagnostic on every surface: title, body and every help line, in server order.

**An unavailable offer is not a refusal.** When an `available_actions` row is withheld, a client does not offer the control and prints no "withheld" line in its place: the verb is hidden, or an existing disabled control keeps the row's reason. A refusal is the server's answer to a press the operator actually made, including one whose offer changed after the page rendered, and it renders whole.

A failure body is the server's words only when it decodes as the hashd envelope. Anything else (a proxy's text, its HTML page or its own JSON) reads as an unreadable response naming its HTTP status and is never echoed. A request that got no response keeps the caller's own wording, because its outcome is unknown.

## Reviews And Concerns

Per-commit reviews are cumulative across runs. Final review lookups pull the latest record. Per-commit reviewer concerns form a single-shot workstream-level pool for the first final review; once consumed, the pool stays consumed for the workstream's lifetime.

A final-review concerns verdict at `ready_to_merge` parks at `final_review_with_concerns` for the operator in gatekeeper and supervised modes. In autonomous mode the concerns step (`runflow.HandleFinalReviewConcerns`) decides among three outcomes (WF.md, **Phase 3: Final Branch Review**, has the full order):

- **An automatic FIX round,** when a finding is minor or major, the workstream is under its round limit, and the verdict is not the same set the preceding round already folded. The round appends through the same writer as an operator's reject, with the same default findings selection, so the two cannot drift, and its timeline rows are written in the FIX's transaction: those rows are the count. Operator rejects neither count nor reset the rounds.
- **A park,** otherwise, with a timeline row carrying the complete reason.
- **Dismissal,** when every finding is a nit or suggestion: one `auto_dismiss` ruling per finding, authored by hashd, in one transaction that first rechecks the stage, the plan and the latest review, and the run proceeds as an approve. No round is counted.

### QA evidence reports

The optional `qa_verification` step (`workflow.qa_verification`, off by default; WF.md, **QA verification**) runs after the merge gate verified an approved branch and before the run is announced ready to merge. It is an outer-leg runner stage (`fsm.RunnerStageQAVerification`, in `OuterLegRunnerStages`) whose work is the final-review whole stage in its QA mode (`RunnerFinalReviewInput.QAVerification` -> `review.RunQAVerificationStage`), so placement, owner credentials, final review's agent settings and deadline, transcripts, cancellation, diagnostics and recovery are final review's; `stagetimeout.RunnerStageBound` maps the stamp to `final_review`. The run carries the setting from its dispatch (`WorkstreamRunInput.QAVerification`), so a run dispatched without it, and every recorded history, schedules no step.

The report is part of the reviewer's output schema: the review parse validates it (`qaVerificationScope.accept`) against the story's criteria by id and recorded text, the approval and the verified revision, and refuses unknown fields; an incomplete report is repaired in the same session within the output-repair budget, then fails the step. Only a complete report is saved, whole, in the nullable `reviews.verification` column of the final review it applies to (`review.SaveReviewVerificationTx`, the runner's `verification` form of the stage-review write, which re-checks the schema and the stage's story). `reviews.data` is never touched, the column carries `json:"-"` on `db.Review` so no raw row exposes it, and a failed step leaves an earlier report as it was. An unmet criterion is persisted as a final review with concerns, its outcome row and the report in one transaction (`PersistFinalReviewTx`, publishing after commit), and the leg takes it through the concerns step above. The step's transcripts are `qa_verification_prompt` and `qa_verification_response` under the `qa_verification` label, admitted by the runner write allowlist. A run that failed at `qa_verification` leaves merge admitted and also admits `hashd run` (`needs_final_review_or_merge_gate`).

The report's history scope is `review.LoadQAHistory`: the server reads the story's records in one snapshot -- story and workstream Activity (`ListStoryEvents` with `ListWorkstreamEventsSince`, once each, without `stage_changed`), intent versions, intent captures with their links and the latest planning application, the linked tracker captures' saved files (read through `attachments.Manifest`/`ReadFile`, never refreshed), review rounds superseded ones included, complete clarification records, human gate decision transcripts, the executed chat actions of the sessions targeting the story, its workstream or its clarifications (`ListStoryChatSessions`; op, label, detail, params, outcome, result and time, with the session and message they came from -- never the chat's messages, attachments, connector reads or unexecuted proposals, which stay private to the chat), linked saved prompts checked against their digests, applied captures recorded under another story of the project, workstream guidance, PR review threads, recorded commits, commit transformations with their origins, results and links, and the parent Arc's problem and criteria -- each record whole under a `<source>:<id>` ref the report cites, and a runner asks for it through the `qa_history` stage-context purpose of an assigned final review. A history read that fails fails the step with nothing saved; the whole prompt is held to the reviewer's input limit, never excerpted. Validation (`qaVerificationScope.acceptHistory`) requires a non-empty `changes` reconciliation whose sources are history refs or assessed decisions, an assessed decision for every guidance row and PR thread, a superseded decision's replacement, and the Arc's scope exactly for an Arc's child.

A saved report reaches clients only as the optional `verification` field of `ReviewDetail`, on the existing review reads: `GET /reviews/{id}` and the workstream snapshot's selected `review` (`readSnapshotReview`), both through `withReviewVerification`; there is no endpoint of its own. The field is omitted while `workflow.qa_verification` is off or no report is saved, and the project read's access check (`projectVisibilityMiddleware` on the `project` parameter) is the review read's own, in solo and team mode alike. The report names the revision, scope and decisions it assessed, and `verification_stale` marks one that does not describe the workstream now: the review is not the workstream's latest final review, a runner stage is stamped, a decision changed since the step ran (`review.QADecisionInputsDigest`, over the final reviewer's directives at every level, the acknowledged concerns, the story's and workstream's clarifications, and the story's executed chat actions, guidance rows and PR threads whole, differs from the digest `review.LoadQAHistory` took in the step's history snapshot and the step saved beside the report as `review.QAStoredVerification`), the content differs from the change hash the step assessed (the branch's now, `review.BranchChangeHashNow`, or at `merged` the landing's recorded `landed_change_hash`; a verified recovery keeps the approval current across changed content, and currency is not read at `merged`), the latest run did not end its end game (`passed`, or `all_complete` at a concerns park, with no failed stage -- so a failed or interrupted `qa_verification` step that kept the earlier report, or a failed post-rebase merge test, leaves it stale), or the final-review currency answer is not positively current (unreadable and unapplied answers included; at `merged` the landed verdict's report stays its own unless what landed differs). Neither the digest nor the change hash is published. `reviewDetailFromRow` leaves the report out, so `CurrentErrorsFromReview` and other diagnostic consumers of the shared mapping never carry it.

The Web shows the report from the workstream snapshot it already reads: `reviewView` carries the served `verification` and `verification_stale` into `WorkstreamReviewView`, the Review tab offers the QA Evidence Report link only while that field is present, and `GET /ui/workstreams/{project}/{id}/qa-report` (`WorkstreamQAReport`) renders the same read on its own authenticated page, so the Web adds no access rule of its own and a reader the server withholds the report from sees neither the link nor the report. The page leads with the applicability (stale or current), the verified revision and scope and every outstanding human check linked to its criterion, then each criterion's fulfillment, inspection and evidence with outcome and provenance and the decisions whose scope names it, then the reconciliation, every decision and an Arc child's contribution boundary, all whole. Publishing it outside hashd is not part of this view.

The QA evidence PR comment (`workflow.qa_verification_pr_comment`, default true, needs `workflow.qa_verification`; WF.md, **QA evidence PR comment**) is `review.QAEvidenceComment`, a deterministic Markdown summary rendered directly from the saved `QAVerificationReport`, which was scrubbed before it was saved: the verified revision, the story's id and stored title, the saved scope, an Arc child's Arc by id and stored title (`review.QAEvidenceScope`, read by `currentQAEvidence` through `review.LoadQAArc`) with the saved parent scope and contribution, the applying decisions, and each criterion by id and text with each piece of evidence (kind, named test, recorded outcome, the inspection for review-only evidence, any other revision) and each outstanding human check with its instruction and reason; a changed report at the same review and revision renders a new body. `api.Server.PublishQAEvidenceComment` is its one publisher: it gates on `workflow.qa_verification`, then on the PR setting and a recorded PR, or for a cycle on the tracker setting, and on the workstream's latest final review carrying a report that `savedVerification` -- the applicability `withReviewVerification` shows reads with -- finds not stale, and, for a cycle-bound call (`QAEvidenceCycle`), that review id and verified revision. It resolves the owner's forge through `ForgeFor` and posts through `mergeflow.PostQAEvidenceComment`: `HasPRComment` first (an identical body is skipped, an unreadable read withholds the write), then `postPRComment`, whose unknown outcomes are verified before any resend; each ending records a `pr_qa_evidence` operation_result (`failed` as the destination's warning with `comment_body`, `withdrawn` once confirmed) carrying `evidence_key`, the PR number and body digest (`mergeflow.PRQAEvidenceKey`), by which `operationResultKey` and `ListLatestWorkstreamOperationResultsForProject` group it. Both triggers run it as their workflow's last step (`publishQAEvidence`: the `RunnerPublishQAEvidence` activity under its forge bound, retried on the infrastructure policy since the presence read and the notes' occurrence make a repeat safe), after `finishWorkstreamExecution` has given back the runner slot and execution claim, outside any transaction: `PRCreateWorkflow`, after a successful publish (versioned `qaEvidencePRCreateChange`, review id 0, so the runner's milestone request never waits on it), and the run's approve leg, which after `clearStage` schedules it (versioned `qaEvidenceCommentChange`) with the review id the `qa_verification` step returned and the gate's head. A read that fails, and the tracker side's preparation or recording failure, is the activity's error, so the retry takes another attempt while the PR comment still goes out; the activity never fails its workflow, and when its retries end without an answer `RunnerRecordQAEvidencePublicationFailure` records the unresolved publication for the destinations the settings implicate -- the PR warning row keyed as a delivered one whenever the PR setting is on and the report and PR still read (never over the confirmation a completed attempt already recorded under that key, a confirmed destination being settled, so a disabled destination never gains a warning its confirmation cannot retire), and the story's tracker notes by what the occurrence's workflow shows, never by what a destination can take now -- never started (every destination not sent, a withheld one with its own refusal), failed or a probe that cannot tell (not confirmed, with every wording the note may carry, `storyNoteWordings`), or running or completed (nothing: it owns its deliveries, and the withheld ones were recorded before it was dispatched) -- each destination at most once beside the story's outstanding notes, so no fallback warning is manufactured; the report's present eligibility gates nothing, since what the reads say now does not say what the failed attempts wrote: over a report they can no longer name, or a config they cannot read, the unresolved publication is the PR's own `pr_qa_evidence` row naming the PR when there is one, and otherwise a `pr_qa_evidence` warning on the story keyed by that publication, which its standing surfaces show, each saying what to check and never a retryable note without a destination. Neither acquires merge serialization or changes an outcome. A `pr_qa_evidence` warning is an independent record in `OperationResultSurfacesFromLatestRows`: a later success of another operation does not sweep it, nor does another summary's confirmation; only the same summary's confirmed delivery on the same PR does. Tracker notes go to every opted-in linked item of a tracker: one on a connector in `storyTrackerInventory`, or one a capture records as a tracker item whatever its connector declares now -- a `tracker-link:` capture or a planning capture pinning a tracker `ItemProjection` (`qaEvidenceNotes`, the one selection dispatch, ordinary deliveries and QA retries share); one whose connector cannot take a comment is recorded as not sent with its destination and reason.

The QA evidence tracker notes (`workflow.qa_verification_tracker_comment`, default false, needs `workflow.qa_verification`; WF.md, **QA evidence tracker notes**) take the same body from the same publisher, for a cycle-bound call only and independently of the PR: `PublishQAEvidenceComment` hands it to `api.Server.DocumentQAEvidence` before any forge call. That is deliberately not `DocumentStoryMilestone`: `NoteQAEvidence` is not a milestone or `outbound_notes.events` kind (not in `DefaultStoryNoteKinds`), so neither the Slack channel post nor the connector events see it. `qaEvidenceNotes` narrows the live attachments (`ListStoryAttachments`) to linked tracker items and `PlanQAEvidenceNotes` keeps those whose subscription `permitsQAEvidence` -- enabled, and an omitted or nonempty `events` selection, not `wants`, since the project-wide setting is the authorization. `writableNotes` is not applied: each planned item goes to the notes workflow through the shared `dispatchStoryNotes`, so the host's write gate and the connector answer for an item that cannot take a comment, and `RecordStoryNoteFailures` records each that falls short with its destination and reason. A dispatch that fails is recorded the same way for every planned item, since no workflow will: not sent for `startStoryWorkflow`'s own refusals, which start nothing, and not confirmed, with every wording it may carry, for any other start failure, which may have started it. The withheld items are recorded before anything is dispatched, and an attempt that finds the occurrence's notes workflow running or completed leaves it to that workflow; one that ended otherwise, or a probe that cannot tell, records each planned note not confirmed -- a destination that cannot take a comment now included, with its present refusal -- and dispatches nothing. A preparation failure that leaves no destination even nameable -- the story or its attachments unreadable -- and a failure to record what fell short are returned to the publisher as the publication activity's error, so its retry and, when they persist, the unresolved-publication record speak, while the PR comment still goes out. A tracker list, the notes settings or the captures that cannot be read send nothing, since sending to every attachment could reach one that is no tracker; each live attachment whose subscription permits QA evidence is recorded not sent, naming what could not be read. An ordinary queued delivery and a retry of any QA evidence note re-check its destination at send time (`qaEvidenceSendRefusal`, in `DeliverStoryNote` and `retryStoryNote` before any account or check, the retry alone also guarding its own occurrence's running workflow): it writes only to an item `qaEvidenceNotes` still selects and finds able to take a comment, with `workflow.qa_verification` and `workflow.qa_verification_tracker_comment` still on and a body equal to the summary of the workstream's current, not stale report (`currentQAEvidence`, which the publisher shares). Otherwise, or when any of it cannot be read, it is withheld with nothing checked or written; other kinds' deliveries and retries are unchanged. The author is the workstream's owner, and delivery keeps the notes' own account and destination rules (`StoryNoteHost`). The occurrence is the review id, revision and body digest (`qaEvidence.occurrence`), so the workflow ID refuses a repeat of the same report and a later cycle's changed evidence is sent.

### Stored transcript viewers

The Web Transcript tab and the TUI transcript panel are two views of the same recorded history and evolve together. Both read the server's story transcript pages and single-entry endpoint, keep a bounded window of rows, and fetch older and newer pages at its edges; the window bounds rendering, not history. `GET /transcripts/{id}` resolves the blob on the server and returns complete content. A missing or unreadable blob is an explicit error, never a preview posing as complete content, and a read failure is shown apart from an empty history. The viewers show persisted entries; they are not a live provider-stream protocol.

### Chat context and evidence

**The server launches no chat agent.** Each turn's attempt is a story-less agent stage call on a runner (`api/chat_runner.go`, `runnerconnect/agent_stage_chat.go`). A chat turn takes no runner slot, no workstream execution claim and no code map, and a chat never places a story.

- **Where a turn runs.** The server chooses the runner when the message is sent, before it is written. A conversation whose context story is placed runs on the story's runner and holds only while the story stays there. Any other turn goes back to the runner its agent session was saved on, while that runner is connected and admits the sender; otherwise it runs on the local runner, else on a runner the ordinary choice picks, else it is refused.
- **Sessions resume only where they were saved.** The session is saved with its runner and working directory, and the runner launches nothing when it would read another directory, so the turn falls back to a fresh prompt.
- **A fresh prompt** carries the last question and its reply whole, and as much earlier history as the configured budget allows, each message whole and in order. Where it leaves messages out it says how many and which, and the agent reads them with `read_conversation`. Nothing is trimmed to fit a limit: a launch over the delivery limit is refused whole.
- **Files.** A turn's own files travel whole and are recorded under the server's delivery root, by name and copy hash, before the call is forwarded; an attempt whose files cannot be recorded is refused. Earlier messages' files travel by reference: the runner names its kept copy, and when it does not hold one the agent fetches the recorded copy for that turn, refusing bytes that do not match the hash. A copy is written once and never replaced, so turns of one conversation running at once never move each other's files. A deleted conversation's copies on runners go through the ownership exchange.
- **What the agent reads.** When the context story's workstream is placed on that runner, the agent reads its checkout, uncommitted files included, taking no lock. Otherwise it reads the sender's chat view: one detached checkout per person, project and repository, brought to the default branch's current commit at the start of each turn. The chat launch shape writes nothing, and the fence's read-only containment applies.
- **Read tools.** The read-only hashd tools use the call's run token, scoped to the context story when there is one, else the project. `read_conversation` is bound to the turn's own conversation at launch, never by the agent.
- **Records.** Each launch of a turn keeps one record under the conversation's delivery root: the prompt sent, each output line as it arrived, and the ending. The calls it made are recorded, priced, against the context story and the credential the launch ran on, whatever the turn's outcome.

`api/chat.go` assembles the current story, criteria and workstream orientation from the existing runtime-status inputs and does not eagerly load the execution timeline. A user turn's stored `content` holds a server-added readable prefix and the authored text, with `literal_prefix_bytes` marking the boundary: display reads serve only the text after it, while the prompt, history rebuild, search and `read_conversation` use the whole stored content. A future content rewrite must preserve or recompute the boundary. Operator-confirmed actions keep the ordinary server access and dispatch guards.

### Web planning projection

The Plan page reads the project's tech tree through the Web's authenticated client. The service preserves authored content and raw references and does not resolve dependencies. An empty cache and a read failure are distinct. Storage and lifecycle remain owned by the server's tech-tree and discovery machinery.

### Review feedback classification (current implementation design)

This work is unshipped and held for the decisions listed in [FORGES.md](FORGES.md#7-review-feedback-adapter-contract); its finding-disposition contract is in [WF.md](../WF.md#low-touch-finding-disposition-fix-completion-is-authoritative). Classification is a registered, configurable model invocation through the existing agent execution machinery, with a shipped prompt, validated structured output and normal usage accounting. It organizes supplied feedback without repository tools or a second code review, and adds no FSM transition. Its latency goal is a target to measure, not a deadline: no hard timeout, kill, automatic retry or model fallback enforces it.

## Runtime topology and repository ownership

hashd uses **Temporal** for workflow orchestration:

| Component | Purpose |
|-----------|---------|
| **temporald sidecar** | Runs the pinned temporal-server that coordinates workflows and persists their state |
| **In-server worker** | hashd-server hosts the Temporal SDK worker that executes workflows and activities |
| **Workflow-ID singletons** | One workflow per unit of work (`run:{project}:{ws}`, `plan:{project}:{number}`, `merge:{project}:{ws}`, ...); a duplicate dispatch fails instead of double-running |
| **Human-gate signal** | Parks the run workflow for human input; approve and reject resume it |

Workflows run asynchronously: `hashd run` dispatches the run workflow and returns. The canonical model of a workstream's runtime position is in [Workstream State Model](../WF.md#workstream-state-model).

### Workstream target branch

Every step that acts on a workstream's base reads one resolved target, `reqs.ResolveWorkstreamTarget` (`server/internal/reqs/repo_resolve.go`); the semantics, validation and the failure on a missing branch are in WF.md, **The workstream's target branch**. A guard test holds the sites that read a repo default or a recorded `base_branch` on purpose, each with its reason.

A base is chosen only when an approved story creates a new workstream. `GET /stories/{id}` exposes the effective default as `default_base_branch`, by the same resolution `POST /stories/{id}/run` uses: the story's own Run choice, else the delivery target a split assigned it, else the target repo's configured default. A named `base_branch` outranks all three. `base_branch` is fixed at creation, so resumes offer no choice, and no story write retargets an existing workstream. Provisioning owns the git validation; the synchronous run endpoint launches no git.

The story reads also report the run-target repository itself: `target_repo_status` on `GET /stories/{id}` and `GET /stories/{ref}/show` (`Server.storyTargetRepoStatus`) resolves the target exactly as `POST /stories/{id}/run` does, so the read and the run agree. `healthy` names the repository a run would record, `broken` carries the run's routing refusal whole, and `unread` carries an operational read failure; the field never fails the read it decorates, and an Arc carries none.

`POST /stories/{id}/repo` (`hashd story repo set <story> <repo>`) records the requested repository as the story's `target_repo` and nothing else, with its `story_changed` event recorded in the same transaction and published after the commit. The `repo_set` row is offered, with the eligible destinations as its `choices`, exactly where the mutation's admission (`storyRepoSetAdmission`) accepts it: an `approved`, `implementing` or `draft_failed` story (`storyRepoSetServes`), not an Arc, whose target reports `broken`, with at least one eligible destination; ownership withholds it like every other verb. When the run uses the story's linked workstream, only that workstream's effective repository is eligible. The mutation re-decides admission on a read-only load, so a refused recovery writes nothing: a missing destination is a 400, an unregistered, reference or ignored destination a 409 naming the routable repositories, and a stale read is refused with its current reason. The run's target-repository refusals name the command when an eligible destination exists. Clients offer the repair from the row alone: the Web story action bar's repo picker and the TUI story-detail palette entry (no key of its own) list exactly the row's `choices`, and successful warnings render whole.

### Repo Ownership

**The server owns each project's repository at a canonical path** (`<ops>/repos/<name>`): a local add links the operator's repository there, and a remote add (a clone, a bundle or a new empty repository) produces a server-side clone. Every agent run and git operation resolves through this path, so a client never needs to know a repo's real location; repo-scoped flows pass a repo **name**, not a client-computed path, and work the same in local and team mode.

- **A client never touches a landed repository.** Once a remote add has landed its repositories, `hashd project add` runs no git or shell command against the server's path and reads no file there. A bare path given to a server on another machine is a folder on that server: the add reads nothing at it locally.
- **Git identity.** When a repository lands in a project, the server writes the project's git identity as the repo-local `user.name` and `user.email` wherever they are missing, and creates an empty initial commit when the repository has none.
- **Registered first.** A project from a clone, a new repository or a bundle is registered first: the project directory, its database with no repository rows, and its config. Its repositories are then added from their sources, each landing in its folder and getting its row once it has landed; a refusal after the landing removes it. A registration that fails part way is removed again. The same registration again carries on while the setup has not finished, keeping each repository already there and refusing a project that holds a repository the add does not ask for. Planning in a project with no repository is refused before the planner runs.
- **Removal deletes only what hashd created.** `repo_origin` on the project config records `linked`, `ingested` or `adopted`: remove unlinks a linked repository's link (never its target), deletes an ingested one, and preserves an adopted directory. Runners are then told what they own may have changed, and their ownership exchange removes the project's clones and code maps. The server keeps no record of removed projects.
- **Repository actions come from rows.** The repository reads advertise add, the status changes (make primary, make active, make reference, stop using) and edit through `ActionAvailability`, computed from `server/internal/fsm/repo_fsm.json` (`fsm.RepoAvailableActions`), and clients send each status change with the row's served `destination`. "Stop using" is withheld while an unfinished workstream targets the repository.

**Growing a single repo project.** Adding a repository adds its row (`server/internal/api/repos_handlers.go`) under the project lifecycle lock. Work may run meanwhile. A failed write removes a clone's landing. The existing primary row stays where it is. A repository inside the root checkout is excluded in that checkout's local `info/exclude`, never in a tracked `.gitignore`. A story records its repository from filing on (`reqs.FileOnRepository`): the one named for it, else the primary. Only the answer to the planner's proposal moves it (`pm.SettleRepositoryProposal`, `Server.answerRepositoryProposal`), or its acceptance in an autonomous project. Its workstream records the same one. A workstream from before that rule may record none and works in the row at `.`, whichever repository is primary.

**Returning to one repository.** A hard removal or a prune runs under the same lock. A repository that a story in progress will merge into is not removed or pruned. The primary keeps its row wherever it sits, and stays the planning, runner and execution checkout on its own branch. Verdicts, observations, landings and retention name a repository by its row, so growth and removal never change a surviving repository's identity. A retained story still targeting a removed repository is refused at run and in planning rather than worked in the survivor.

**Removal impact and consent.** Removal impact is opt-in on the existing repository reads, with no route of its own: `GET /projects/{name}/repos/{repoName}?include=removal_impact` answers `removal_impact` (consulted by `hashd project repo remove`, soft and `--hard`, and `set-status <name> ignore`), and `GET /projects/{name}/repos?include=prune_impact` answers `prune_candidates` from the prune's own classification (`pruneCandidates`), each candidate's impact then read from its repository read. The impact lists every story whose run target names the repository: recorded target first, then the tracker item. A read or classification failure fails the answer whole, so a client collects consent on the complete impact or not at all. With any story affected the CLI prints each repository's story IDs and complete titles with the targeting consequence and requires explicit confirmation (`confirmRepoImpact`); a non-interactive refusal names the confirming command with the resolved project and, for a hard removal, `--hard --expected-updated-at`. `-y`/`--yes` on `remove`, `prune` and `set-status <name> ignore` is client-side only and bypasses no server protection: no REST force parameter exists, and the removal mutations are unchanged.

Stop using (destination `ignore`) first reads the repository's `removal_impact`; with stories affected the Web panel and the TUI's `ConfirmModal` show every story ID and complete title and send nothing without confirmation, a failed read sends nothing, and an empty impact sends at once.

---

## Workflow records and artifacts

| File / Column | Location | Purpose |
|---------------|----------|---------|
| `workstreams.plan` | `hashd.db` | Micro-commit definitions (markdown) |
| `workstreams.touched_files` | `hashd.db` | Files changed in branch (newline-separated) |
| `workstreams.directives` | `hashd.db` | Workstream-specific directives (markdown) |
| `logs/` | `workstreams/<id>/` | Agent stdout/stderr logs |
| `hashd.db` | `projects/<project>/` | All workstream metadata, stories, events, runs, reviews, etc. |

### Relational lifecycle facts

The lifecycle tables are described under **Reporting**, *Lifecycle records*. What the reads serve:

- Story reads expose `started_at`, `ended_at` and `terminal` (from `fsm.IsTerminalStoryStatus`), so clients tell an unfinished story from a terminal one with an unrecorded end without keeping their own state set. A null end does not establish liveness.
- `stage_executions` records occupancy at existing owned boundaries: story stages by their content owner, runner stages by their claim or their unique command cursor. Reservation starts whole-stage occupancy and consumption or final cursor closure ends it; inner substage writes carry the whole stage's row as their parent. Occupancy stamps and their records commit together. A late result may add process evidence after occupancy closed; it cannot reopen occupancy.
- All of these timestamps are nullable epoch nanoseconds, and NULL means unknown. `ended_by_ns` is a recorded upper bound for an unknown end, never an exact timestamp. Historical coverage from before the native records is best effort, and original events remain intact.
- `GET /reports/story-stages` and `GET /reports/active-stories` read these occupancy rows by story number with indexed queries, unioning overlapping spans per story. Neither pairs events or maps historical records through current workstreams. An unknown end is not proof of a running story.

---

### Project-describe map-reduce (project add)

`hashd project add --suggest` describes a whole project, every repo of a multi repo project, as one server-orchestrated map-reduce, so the CLI stays a thin dispatch-and-await client. It posts `/projects/describe` and awaits one aggregate `pm_describe_project_completed` event. The workflow describes the primary repo first (its summary frames the others), fans the rest out in parallel, reduces them into the project description through a synthesis pass, then analyzes tech. Per-step failures become warnings and never abort the run. Each step reports its own progress under its own describe ID with `parent_describe_id` set to the run's.

```mermaid
flowchart TD
    add["hashd project add --suggest"] -->|POST /projects/describe| wf["PMDescribeProjectWorkflow<br/>pmdescribeproject:{project}"]
    wf --> primary["describe primary repo"]
    primary -->|primary_context| fan{"fan out<br/>(errgroup, cap 8)"}
    fan --> r1["describe repo A"]
    fan --> r2["describe repo B"]
    fan --> rN["describe repo N"]
    r1 & r2 & rN --> synth["synthesis reduce<br/>-> project description"]
    synth --> tech["analyze tech"]
    tech --> done["emit pm_describe_project_completed<br/>(repo descriptions + project description + tech + warnings)"]
    done -->|SSE| add
    primary & r1 & r2 & rN & synth & tech -.->|"per step: pm_describe_started /<br/>pm_describe_file_read / pm_describe_completed"| add
```

A single repo project skips the map-reduce: one description pass plus tech. The per-repo and synthesis prompts are the same `pm_describe` stage parameterized ([Agent Contract](AGENT_MANAGEMENT.md#agent-contract)).

**Where the agents launch.**

- **A registered project's suggestions** (`project describe --suggest`, `project tech --suggest`, `repo edit --suggest`) run on one runner chosen for the requester before dispatch, as story-less agent stage calls on the requester's clones at each repository's default branch. The CLI sends the repo name; the server resolves the path. Such a call's stage input never rides its request frame: the runner fetches it once, whole, and a second fetch is refused.
- **The add-project wizard** launches its steps on the server unless it names a runner. With a runner, the paths are absolute paths on that runner: the runner checks them and the steps read them in place, with no clone, project database or project config, so the server reads nothing at them. The server checks the runner's scan answer and renders each prompt from its own templates.
- **Naming a path on a runner before its project is registered** is admitted for a Private runner's owner, anybody for an Anyone runner, and a server administrator for a These projects runner. `hashd project add <path> --runner <runner>` runs the whole add on that runner under the same admission, as the person, with a run token that lives only while the relayed request is pending. If the relay ends without the add's exit status, a confirmed runner disconnection is reported apart from an unreadable answer from a connected runner.

## Sync endpoint safety and cross-host serialization

### Why a sync endpoint orders side effect before CAS

FSM safety for synchronous endpoints: external side effects first, then the atomic CAS database write. That ordering is safe **only** when the side effect is idempotent, and the requirement is load-bearing rather than stylistic.

A crash between the side effect and the CAS leaves the database unchanged, so the retry passes the same check at the top and performs the side effect again. Two concurrent requests behave the same way: both pass the check, both act, one CAS wins. Idempotent checks at the top are what make crash-retry survivable.

An operation whose side effect cannot be made idempotent does not belong on a sync endpoint. It belongs in a workflow, where the retry is Temporal's to reason about rather than the caller's.

Two request-bound side effects follow from this. A repository add with a clone URL clones inside its request, optionally streaming git's progress as server-sent events; the clone is bound to the request, so a client that disconnects ends git and the failed clone's directory is removed. A runner's service PATH edit saves only while it still results in the confirmed PATH, so a retried save refuses rather than applying twice.

### Lock topology

Cross-host workflow serialization uses Temporal workflow-ID singletons; a local file lock does not provide it. Prefer FSM transitions over workflow singletons for per-workstream serialization: the FSM is synchronous, per-workstream and works on every surface. Singletons are for cross-workstream or cross-project exclusivity. WF.md has the singleton families and what each section holds.

- **Planning and edit sections** acquire `pm:{project}` and then `reqs-lock:{project}`; document editors acquire the artifact singleton. `pm:{project}` does not wait: a cancelled caller returns at once.
- **Housekeeping is the exception worth knowing.** It acquires only `pm:{project}`, and its REQS cleanup uses the local `reqslock` file lock rather than `reqs-lock:{project}`, so it gains no cross-host exclusion against artifact-lock holders. That file lock separately fences physical REQS and git writes, including surviving git children through an inherited descriptor; preserve that fence.
- **The merge lock.** Exclusion between every merge and archive of a project is solely the `mergelock:{project}` singleton. Merge attempts and archives wait for it in a durable first-in, first-out queue (`mergequeue:{project}`), enqueued once per admission and deduplicated by workflow, run and admission number. The wait is event-driven, with no elapsed limit, and the queue resumes after a restart. Work waiting in line gives its runner slot back and asks for it again at the grant.
- **A queued attempt and a hold.** A hold signal and a grant are each a prompt to look. Under a hold, a queued PR merge or archive withdraws from the queue, gives its runner slot back, acknowledges the hold, and re-enqueues at the tail once released; a direct local merge acknowledges at its boundary and keeps its grant. A late grant to a withdrawn admission is not taken.
- **Cancel.** `mergelock:{project}` is acquired so that a plain cancel releases it only when the locked activity ends, and the merge undoes its admission only after the lock child has closed. A forced cancel releases the lock without waiting. A cancel while queued withdraws and starts no section.
- **The archive prepares outside the locks.** An archive generates and checkpoints SPEC outside the merge lock and the artifact locks, releasing the shared clone locks before it launches the docs agent, so concurrent merges sharing a clone never stall behind the agent. The locked pass then reuses that preparation, burns REQS, commits, and regenerates inside the lock at most once per destination on a conflict. A pushing direct merge settles its code publication before releasing the merge lock, so no later direct merge can overtake an unpublished landing.
- **Watch scans run one project at a time.** Each housekeeping sweep starts `connectorwatchscans:{project}`, which scans the project's watches that are on one after another, in the sweep's listed order -- every named project watch, across connectors and holders, before any personal watch -- each as a child under that watch's own `connectorwatchscan:{project}:{connector}:{owner}` ID, `{owner}` being `@{name}` for a named watch, so its ID survives a change of credential holder. A sweep while it runs is refused and is not an error; projects do not wait for each other. A watch whose scan fails has reported its own failure, and the next watch is scanned. While any scan of one of the project's watches is open, including one an earlier server started on its own, the sweep starts no project scan, so no two of a project's watches are scanned at once.
- **Old executions keep their rules.** Each of these behaviours is selected by a workflow version marker at attempt entry and carried through continuations, so an attempt started before a change replays its recorded commands.

**Runner admission is the cross-project exclusion that is not a singleton.** A runner's slots are shared by every project placed on it, so they live on the system database (`server/internal/runnerslots`), and every write to them (an admission, a dispatch pass, a release, a capacity change) runs in one serialized write transaction there. Two admissions cannot take one free slot, and none decides on a capacity already replaced. A release that may race a later execution names the execution it is for, so it never frees a slot that execution took over.

## Workstream execution admission

`api/workstream_execution.go` acquires `workstreams.execution_claim` with a compare-and-set before a competing dispatch. The shared dispatcher carries the request's claim into its Temporal execution. Request cleanup and each workflow root's own clear are conditional on the stored claim, so neither can release a later owner's claim. A closed owner is retired by the liveness of the exact execution the claim names, never by the latest run of a shared workflow ID. Availability reads the same claim refusal as admission; clients make no liveness decision.

The housekeeping sweep checks runs that never entered a first substage against the existing dispatch settlement bound. Its progress check and command-cancellation fence commit together; it records a run failure and closes the exact Temporal execution before releasing ownership. There is no new timer or setting.

## Workflow visibility and dispatch inventory

A macro state is not atomic. `runner_stages` supplies timeout policy; it is not itself the sub-FSM transition contract. The JSON definitions of the substage machines and their enforcement levels are in [WF](../WF.md#substage-sub-fsm).

| Macro state | Internal sequence | Where the order lives |
|---|---|---|
| `implementing` | preflight, breakdown, select, clarification_check, concern_triage, implement, test, review, qa_gate, commit | `runner_cycle.go` control flow |
| `merging` | acquire_lock, checkout, merge_attempt, pre_merge_tests, post_rebase_test, finalize / push_branch, create_pr, pr_merge, await_pr_approval | `workflows/merge.go`, `mergeflow/begin.go` |
| `provisioning` | resolve_base_sha, worktree_create, setup_hook, plan_generate, baseline_tests | `runflow/provision.go` |
| `resolving` | not a vocabulary: see "interpolated" below | `mergeflow/resolve.go` |

`RunData.StageOrder` is the stages in the order the run entered them: an observed breadcrumb, not a contract anything is checked against.

#### Pseudo-stages

Values that reach the `stage` field without belonging to its vocabulary:

- **Emitted but undeclared.** `breakdown`, `concern_triage`, `implement` and `review` are emitted as substages and have no `runner_stages` entry, so no housekeeping failsafe derives a bound for them. `implement` and `review` are the two longest-running things hashd does.
- **Retired status words.** `starting` and `stopped` described a lifecycle edge, not work, and are no longer written. The window between a run's claim and its first substage holds a null stamp: it is busy by the live claim (see [The busy guard](../WF.md#the-busy-guard-structural-verb-lock)) and has no substage timeout, so the sweep's substage failsafe passes over it. A run that never enters a first substage is caught separately, against the dispatch settlement bound (**Workstream execution admission**).
- **Interpolated prose.** `mergeflow/resolve.go` narrates its progress with composed text such as `resolve: rebasing onto <branch>`. Its cardinality is unbounded: no closed vocabulary can hold these and no consumer can key on them.

#### Silent phases -- work that should be a stage and is not

Only a handful of files emit `stage_changed`. Work elsewhere runs unannounced, including work that takes minutes: the rebase and hook-running push of `pr push` and `pr create`, the pre-merge fetch and rebase, the build-ownership probe, and the merge gate's rebase and regeneration. These are stages in every sense except declaration: bounded units of work with a beginning, an end, and a failure mode an operator needs to see.

### Dispatched operations and their visibility

A dispatched operation is fire-and-forget on the wire but must never be fire-and-forget to the operator. The starters are the `Dispatch*` functions under `server/internal/temporal/` (`grep -rn "^func Dispatch" server/internal/temporal/` lists them; they span many files). "Reports in-flight" means the entity's state or `runtime_status` shows work is happening while the workflow runs.

| Operation | Entity | Reports in-flight |
|---|---|---|
| `DispatchWorkstreamRun` | workstream | yes: the run's claim; `waiting` with the runner's load while it waits for a slot |
| `DispatchMerge` | workstream | yes: transitional state; `acquire_lock` while queued for the merge lock |
| `DispatchResolve` | workstream | yes: transitional state |
| `DispatchAddCommit` | workstream | yes: transitional state |
| `DispatchStoryRebase` | workstream | yes: `runtime_status` probe; every verb on the workstream is refused while it runs |
| `DispatchRecoveryAnswer` | workstream | yes: `runtime_status` probe |
| `DispatchAutomation` | workstream | yes: `runtime_status` probe, at every stage |
| `DispatchPRWatch` | workstream | yes: a standing observer; each poll is recorded on the PR's watch row |
| `DispatchHumanCommit` | workstream | partial: the commit action reads "already running" |
| `DispatchPRTriage` | workstream | yes: `prtriage:{project}:{story}` liveness; conflicting actions withheld, phase progress and durable outcomes |
| `DispatchPRCreate`, `DispatchPRPush` | workstream | no stage of their own; see [Current activity readers](#current-activity-readers) |
| `DispatchScopeAdjudicate` | workstream | no; its own read reports `running` or the refusal |
| `DispatchStoredReferenceCheck` | workstream | no, deliberately: it is advisory and its run already reads `running` |
| `DispatchPlanning`, `DispatchEdit` | story | yes: the story's stage |
| `DispatchArcProposal`, `DispatchArcDecision` | story | yes: the operation's phase and runtime on the story reads |
| `DispatchTrackerLink`, `DispatchDeliveryPreview`, `DispatchStoryNoteRetry` | story | yes: the story read serves the pending operation |
| `DispatchStoryPRAdmission` | story | yes: the story read reports work in flight and withholds Run while the PR check runs |
| `DispatchPlanSplit` | story | no; the story's split is withheld while one is open |
| `DispatchAcAmendmentDerive`, `DispatchAcAmendmentApply` | story | no |
| `DispatchStoryNotes`, `DispatchConnectorEvents`, `DispatchSlackChannelPost` | story | no: the story's stage does not move; each delivery records its own outcome |
| `DispatchDiscovery` | project | yes: `/plan/status` |
| `DispatchPMDescribe` | project | partial |
| `DispatchDirectivesEdit` | project | its started and completed event pair |
| `DispatchDetect`, `DispatchPMDescribeProject` | project | no; progress rides their own started, file-read and completed events |
| `DispatchDocs`, `DispatchRepoBranch`, `DispatchLandingEvidence` | project | no |
| `DispatchConnectorWatchScan` | project, then each tracker watch | yes: `scan_running` on the watch read, for the one watch whose scan is running |
| `DispatchScanClone` | one person's copy of one address, before any project exists | no: the request that started it waits, and a repeated one joins the same run |
| `DispatchForgeSignIn`, `DispatchForgeSignInRedeem` | credential key | yes: the attempt's phase |
| `DispatchAgentTool` | runner agent tool | yes: the runner read |

The rows that report nothing are two different situations. Project-scoped operations have no FSM state to report into: a project is not an entity with a status. They are still visible to the system through the project flow listing. Entity-scoped operations that report nothing are the worse case: the entity exists, has a status field, and stays silent, so an operator reads a workstream that looks idle while a workflow runs against it. Those are the rows to fix first.

**Liveness does not have to be remembered at each dispatch site.** Workflow IDs are deterministic singletons, so describing the workflow answers "is an operation in flight for this entity" without any marker. Every hand-set transitional state is a cache of that, and a call site that forgets to write one is invisible.

**An unsettled dispatch is ownership uncertainty, not a failed read.** Reads succeed and serve it as transitional `starting`; available actions and admission withhold competing actions until the dispatch settles. Real probe failures still fail reads.

**A continuation keeps its story held and its runner slot.** When an operation continues as another on the same story with no person in between, the claim and the slot move to the successor before its start. A definitely refused start puts both back on the predecessor; an unconfirmed one leaves both with the successor.

**New-form derivation of story workflow IDs.** See **Story workflow identity transition** for the rule. Mechanically: the `*NumberWorkflowID` builders put the stored number in the story segment, every start goes through `startStoryWorkflow` (`server/internal/temporal/story_workflow_id.go`), which describes the legacy form first, and cancel, liveness, in-flight, housekeeping and janitor reads address whichever form is open.

**Cancel.** `POST /flow-runs/{id}/cancel` takes an optional `force`. Without it, a merge, resolve or run cancel waits for the running git or stage work, and the response says a stop was requested. With it, the lock and admission are released at once. `POST /stories/{id}/cancel` on a drafting or editing story closes the story's planner run only while the story still admits it, and restores the story only after that close is confirmed.

Ctrl-C in `hashd project add`, `project describe`, `project tech`, `repo edit --suggest` and `directives ai-edit` stops the investigations that command started, a dispatch answered during the interrupt included, and waits for each stop's answer. Each dispatch returns the exact execution it started (`flow_execution_id`, or `flow_execution_ids` beside `flow_run_ids`); the stop names it as `{"execution_id": ...}` on this route, which cancels only that execution and answers once it has closed, never touching a later one under the same reusable ID.

**Archive re-runs.** The engine janitor's archive re-run is a merge dispatch of a `merged` workstream through the same request path as `hashd merge`, so every admission, gating, singleton and failure-reporting rule applies. It decides while holding the project lifecycle lock with archive liveness confirmed closed, and records one receipt per attempt so a forge landing is not re-dispatched twice.

**The stored-reference check.** Once per run, each stored reference the story reads is checked against its tracker item's current change value and recorded as one `stored_references_checked` event (WF.md, **Stored-reference notice**). It runs beside the run's begin, never in it: the run's outcome, stage, status and available actions do not depend on it, and a start failure is recorded as "could not be checked", never guessed.

### Which arrows a client can pull

**Ownership.** In Team mode, `canChange` is the ownership decision: unassigned stories are open, and a linked workstream inherits its story's owner. The ownership middleware runs it after authentication and before any mutation handler. Ownership filters the served action list: a non-owner can read the rows and their refusal, but none is available. The owner entries (`storyOwnerActions`) are the exception, open to anyone, with two refusals of their own, each decided again inside the owner write (`writeStoryOwner`) so a stale offer cannot bypass it: unassign while the work is in flight (`refuseUnassign`), and a change to another owner while the story is `queued` or `drafting` (`refuseOwnerChangeWhilePlanning`), because the planning placement carries the owner it captured into the runner claim. The second is planning-only and ends with planning; its refusal names the recovery: wait, or Cancel, assign, then Reopen or Retry.

**Offers without their own FSM edge.** Story and workstream action lists also carry endpoint capabilities for offers that have no FSM edge of their own, such as retrying story planning, editing a story or its criteria, closing a story, taking or making a split, answering a bundle or one question, and dismissing or retrying tracker notes. Each is a served row with its endpoint, and clients take the offer from the row.

**Questions.** A story's question read and its linked workstream's question read return the same combined set of pending questions, in one order. Clients look up the exact clarification ID; an absent row grants no offer. Answers that run something, addressed by clarification ID, delegate to the existing entity answer handlers, keeping ownership, execution admission, the lifecycle lock and each operation's own transaction:

| Kind | Operation |
|---|---|
| `breakdown_proposal` | apply the split, reject it, or dispatch a revised split; an Arc-shaped one goes through the Arc request |
| `repository_proposal` | move the story or keep it, and plan it again |
| `breakdown_refused` | proceed through breakdown preparation and run dispatch, or record the hold |
| `requirements_conflict` | dispatch the amendment deriver with the resolved ruling |
| `ac_edit_proposal` | dispatch the apply, or close the proposal |
| `judge_cant_tell` | run the selected operator command |
| `merge_gate_recovery` | the recovery-answer workflow |
| `plan_defect`, `ac_conflict`, `ruling_defect`, `ruling_conflict` | none: verdict-gate records are not answered |

An unsupported selection gets an action refusal with a command the operator can use, before any answer is written. A bundle that mixes a decision with other questions is refused before saving any part.

**Triggers with no client.** `available_actions` advertises a state's triggers with their guard results, but nothing asserts the inverse, that an advertised trigger has a client that can dispatch it. These are system-only and correctly have none:


| Trigger | Emitter |
|---|---|
| `all_commits_done` | runner cycle |
| `final_review_concerns` | final-review stage |
| `merge_gate_fix_verified` | the outer leg, once a merge-gate repair is verified (`RunnerRecordRepairReadiness`) |
| `merge_aborted`, `merge_aborted_to_pr_open`, `merge_aborted_to_pr_approved`, `merge_success`, `push_for_pr` | merge flow; the `merge_aborted*` edges also by dead-merge recovery (housekeeping, `hashd merge --abort`) |
| `resolve_failed` | ai-resolve |
| `rebase_conflict` | **the merge gate, and only the merge gate** (`runflow/mergegate_driver.go:325`) |
| `github_merged` | the merge landing, on the forge's own merge (`api/runners/runner_stage_merge_landing.go`) |
| `resolve_test_failed` | ai-resolve, when its verification fails (`mergeflow/resolve.go`) |

`rebase_conflict` is emitted from one site, the merge gate; no publish path emits it. A real conflict detected by `pr push` or `pr create` leaves the workstream where it was, correctly refused and with nowhere to go, and merge-for-PR moves to `ready_to_merge`, where no resolver is offered either. Those are the known dead ends.

### Adding a New Modality

When adding a new interface (web, WhatsApp, etc.):

1. Offer each decision from the server's `available_actions`
2. Surface review context at every human gate
3. Default to direct merge; offer PR as opt-in action

## Standing-record evidence and rendering

**Classing a new record.** An emitter sets `invalidated_by: code_change` in the row's data when the reason is an answer about one specific commit (a forge verdict, a check run) and leaves it unset when new commits cannot invalidate the reason, such as a PR closed without merging. The merge fault writers (`mergeflow.FailMerge`, `RecordMergeError`) read the forge snapshot the leg decided on rather than the wording of its reason. A merge that stopped on a dirty main, a missing worktree or an unreachable forge answered about the repository, not about a commit, and is just as true after the next push.

**A failure started again.** A standing operation fault whose own operation has an execution open that started after the row is served folded, as a notice with `retried_at`, and counted nowhere a current error is; the next read with no such execution serves it as an error again. The rule: WF.md **Stopped-operation records**, and **Publish liveness** above.

**What the reads serve.** Standing operation results separate a concise report from its evidence. Composers keep full authored diagnostics in `explanation` and real subprocess output in `output_tail`. Summarizing a report must not discard its diagnostic, its cleanup consequences or its recovery instructions.

- Routine workstream, list, snapshot and story reads serve bounded copies (`mergeflow.MaxStopReasonChars`); membership and the error and notice routing do not change. Each row's `event_id` identifies its durable evidence, and explicit detail reads retrieve that event without reselecting historical faults; a failed retrieval is disclosed.
- Terminal escapes are stripped server-side before summaries are formed and operation results are published.
- **Rendered is not the same as standing.** A client may hold back a record whose own operation is running again right now, because it is the last attempt's answer to a question being asked again. Every other standing record renders in every state. A client prints each record once and whole, in the server's order, and composes no wording of its own: the park's `run_blocked` row, for example, is written once by the server (`runflow.ReviewParkRecord`) and is the whole explanation on every surface.

**Story-rebase outcomes.** The `story_rebase` operation results that stand, as WF.md **Rebase** lists them:

| Outcome | Error or notice | Replaced or retired by |
|---|---|---|
| Landing (`succeeded`, carrying the landing's facts) | notice: the base it landed onto, whether it was pushed, whether carried work was restored, each generated file kept from the base | a newer `story_rebase` row other than a publication's confirmation; a newer declared code change |
| Returned rebase that was refused, failed, unresolved or interrupted (`failed`) | error: why it stopped, that the story is back as it was before the rebase, and the command to rebase again | a newer `story_rebase` row; a newer `succeeded` row of any operation |
| Returned cancel (`cancelled`) | notice | a newer `story_rebase` row; never another operation's success, which sweeps faults only |
| Discarded on a placement move (`discarded`) | notice: the resolved commit and the runner it was on | as the cancel |
| Conflict waiting (`failed`) | error: the conflict and how to take it on | a newer `story_rebase` row |
| Undo failed, landing not recorded, or return refused (`failed`, story kept at `rebasing`) | error, with `hashd cancel <story>`, which runs the step again | a newer `story_rebase` row; a newer `succeeded` row of any operation |
| Continuing after the base moved (`continuing`) | notice | a newer `story_rebase` row; a newer declared code change |
| Base-moved limit, unstarted or unlanded stop (`failed`) | error | a newer `story_rebase` row; a newer `succeeded` row of any operation |

The return of an unlanded rebase is written in the leave's own transaction: it records again the stop that ended the rebase, so the stop stands at the state the story returned to. It tells records about the rebasing stage from the stop by their typed source, never by title. A publication's confirmation is recorded when another operation's publication fulfills a series' refusals; it is never shown as an outcome of its own, and the newest-per-operation readers pass over it so the landing keeps its place.

**A judge that could not run.** When an implement-loop judge's agent call fails (a classified failure, a kill at the stage's timeout, or a prelaunch refusal), the run ends `failed` and its `run_failed` record is the judge's failed stop, composed once (`runflow.newJudgeFailure`): the title names the judge and the call failure's own reason, and `failure_code` is the call's catalogue code. The judge call's output and whole report are recorded as a transcript row named by `output_transcript_id`; a row that could not be written is recorded as `output_unrecorded`. A plain Go and a triggered retry resume such a stop at its judge while the failed run is still current. A stop whose work was superseded is retired from state the superseding write itself changes (a later command generation, or a micro-commit no longer pending with the recorded title); the record itself is kept.

## Commit and merge rejection evidence

#### Commit rejection carryover (a refusal the next run is told about)

A refused commit (a pre-commit hook, an `index.lock` collision that outlasted the retry budget, a failed index read, workflow-owned artifacts staged) leaves the implementer's work in the worktree. The stage records `work_uncommitted` and the run fails on `commit`, unless the refusal selects the automatic repair described under Recognized lint refusals.

- **One evidence record.** The whole capture, both streams, is written once, to the `commit_output` transcript row for that run. The activity result and the run failure payload carry `output_transcript_id`; the stage note and the events carry git's report bounded at its capture point (the last 32KB) and link to that record for the rest. A write that does not land says so (`output_unrecorded`) rather than leaving the absence to read as "nothing was captured".
- **What is and is not scrubbed.** URL admission and transcript protection are separate. A credential hashd injects stays out of the capture structurally: git's Authorization rides the child's environment or a loopback forwarder, never a URL or the command line. Project-environment secret values are scrubbed from command output by exact value. A credential a hook or the command prints itself is outside those protections and is captured as printed, and an agent's output is never scrubbed.
- **The merge failure route keeps one too.** Every failure through the shared merge fault writers and the post-rebase test failure writes its capture whole, once, to a `merge_output` transcript row (`mergeflow/evidence.go`); so does the PR-mode pre-merge conflict, so one conflict does not keep its output on the local path and drop it on the PR path. The durable records beside it name that one record with `output_transcript_id` and keep only a bounded tail, because a rejected push or a pre-push build prints its cause at the bottom. Every record that names the evidence by id also carries, in its `help`, the read that serves it whole. A run id is never invented to reach a route; when the evidence write did not land, the step says there is no record to read.
- **Carryover.** The next run that selects the same micro-commit gets the newest unresolved rejection in its implement prompt, on a fresh prompt and on a resumed session alike, because the session ended before git refused and cannot know the reason otherwise. The entry carries git's whole report, read from the stored capture; a record that is gone, damaged or mismatched fails the attempt rather than launching an implementer that cannot see why git refused. Entries scoped to another micro-commit are never carried.
- **A stage kill is not a refusal.** A commit stage killed at its deadline before any leg reached a verdict records `deadline_unjudged`: the row names nothing an implementer can resolve, and the carryover skips it.
- **Refusals the implementer cannot clear** carry an `operator_action` sentence. The implementer verifies whether the obstruction still stands and reports `blocked` rather than removing a lock, editing a workflow-owned file or bypassing a hook.
- **Retirement.** A `context_superseded_at` stamp on the run row says the failure is answered; the original outcome and its evidence are never rewritten. The commit landing retires that micro-commit's rows. `hashd reset`, `hashd replan` and the partial-breakdown splice retire every one the workstream carries, because each regenerates micro-commit ids from the same sequence, so an id that reappears names different work.

#### Recognized lint refusals (golangci-lint)

`server/internal/runflow/commitlint.go` recognizes one kind of commit refusal: a capture whose only failure is findings in a complete golangci-lint v2 text report. It is a deterministic parser, not a model call, registry or setting, and it fails closed: every line of the capture must be accounted for, or the refusal is unrecognized and keeps the manual path. Its fixtures, each with recorded provenance, live in `tests/fixtures/commit_lint/`.

- **Supported.** The v2 text report closed by its issue summary, whose per-linter counts must match the findings. Summary-less reports, every other output format and arbitrary hook scripts are not supported.
- **The benign list.** Each allowed wrapper line is an exact line shape with variable parts only at fixed positions. A shell error a hook prints is never a benign line.
- **The decision** is made once, in the commit stage, after the capture is written and read back, and is stored as `lint_recognition` with every finding. Operator text and any later routing read that record, never the capture. A finding list that does not fit the delivery budget is stored as unrecognized.
- **What the operator sees.** A recognized decision replaces the generic record with a title naming the lint block, an explanation listing every finding in report order, and a retry step. That text is derived from the decision alone; no capture line, a hook's `--no-verify` advice included, becomes a next step.
- **Automatic repair.** An eligible recognized refusal spends the micro-commit's one automatic repair, recorded on the run row, and the same run re-enters implement; the repaired diff passes test, review and the human-gate decision again before it can commit. Once it is spent, a later refusal of that micro-commit fails on `commit` saying the repair was already used.

Adding a format or tool:

1. Obtain a complete, provenance-labelled report from the real tool.
2. Define how the report's completion is established and how every line of output is accounted for.
3. Add positive fixtures plus truncated, mixed and tool-error negative fixtures.
4. Exercise the real hook-to-capture-to-handoff integration.
5. Keep the single stored decision and the one-repair allowance.

Adding a tool must not add another recovery loop or a client-side parser.
